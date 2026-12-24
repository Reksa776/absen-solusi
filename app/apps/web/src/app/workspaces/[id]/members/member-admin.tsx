"use client";

import Link from "next/link";
import { useRouter } from "next/navigation";
import { useEffect, useRef, useState, type FormEvent } from "react";

const CSRF_COOKIE = "aos_csrf";
const PASSWORD_MIN_LENGTH = 12;

function readCookie(name: string): string | null {
  const match = document.cookie.match(new RegExp(`(?:^|; )${name}=([^;]*)`));
  return match ? decodeURIComponent(match[1] ?? "") : null;
}

async function csrfToken(): Promise<string> {
  const existing = readCookie(CSRF_COOKIE);
  if (existing) return existing;
  const response = await fetch("/api/auth/csrf", { credentials: "same-origin" });
  const body = (await response.json()) as { csrfToken?: string };
  if (!body.csrfToken) throw new Error("CSRF token tidak tersedia");
  return body.csrfToken;
}

type Member = {
  id: string;
  photoUrl: string | null;
  status: string;
  inactiveReason: string | null;
  inactiveNote: string | null;
  inactiveAt: string | null;
  joinedAt: string | null;
  officeLocationId: string | null;
  divisionId: string | null;
  positionId: string | null;
  divisionName: string | null;
  positionName: string | null;
  user: { id: string; name: string; email: string };
  roleKeys: string[];
};

const EXIT_REASONS = [
  ["RESIGN", "Mengundurkan diri"], ["CONTRACT_END", "Kontrak berakhir"],
  ["TERMINATION", "Pemutusan hubungan kerja"], ["RETIREMENT", "Pensiun"], ["OTHER", "Lainnya"],
] as const;

type OfficeOption = { id: string; name: string };
type DivisionOption = { id: string; name: string };
type PositionOption = { id: string; name: string; divisionName: string | null };

export function MemberAdmin({
  workspaceId,
  currentMemberId,
  members,
  offices,
  divisions,
  positions,
  canInvite,
  canAssignOffice,
  canManageOrganization,
  canResetPassword,
}: {
  workspaceId: string;
  currentMemberId: string | null;
  members: Member[];
  offices: OfficeOption[];
  divisions: DivisionOption[];
  positions: PositionOption[];
  canInvite: boolean;
  canAssignOffice: boolean;
  canManageOrganization: boolean;
  canResetPassword: boolean;
}) {
  const router = useRouter();
  const [name, setName] = useState("");
  const [email, setEmail] = useState("");
  const [password, setPassword] = useState("");
  const [status, setStatus] = useState<"ACTIVE" | "INACTIVE">("ACTIVE");
  const [officeId, setOfficeId] = useState("");
  const [divisionId, setDivisionId] = useState("");
  const [positionId, setPositionId] = useState("");
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [notice, setNotice] = useState<string | null>(null);
  const [query, setQuery] = useState("");
  const [divisionFilter, setDivisionFilter] = useState("");
  const [positionFilter, setPositionFilter] = useState("");
  const [exitMember, setExitMember] = useState<Member | null>(null);
  const [exitReason, setExitReason] = useState("");
  const [exitNote, setExitNote] = useState("");
  const exitDialog = useRef<HTMLDialogElement>(null);
  useEffect(() => {
    if (exitMember && !exitDialog.current?.open) exitDialog.current?.showModal();
  }, [exitMember]);

  const normalizedQuery = query.trim().toLowerCase();
  const visibleMembers = members.filter((member) => {
    if (divisionFilter && member.divisionId !== divisionFilter) return false;
    if (positionFilter && member.positionId !== positionFilter) return false;
    if (!normalizedQuery) return true;
    return (
      member.user.name.toLowerCase().includes(normalizedQuery) ||
      member.user.email.toLowerCase().includes(normalizedQuery)
    );
  });

  async function requestJson(url: string, method: "POST" | "PATCH", payload: unknown) {
    setBusy(true);
    setError(null);
    setNotice(null);
    try {
      const token = await csrfToken();
      const response = await fetch(url, {
        method,
        credentials: "same-origin",
        headers: { "content-type": "application/json", "x-csrf-token": token },
        body: JSON.stringify(payload),
      });
      const body = (await response.json()) as { error?: { message?: string } };
      if (!response.ok) {
        setError(body.error?.message ?? "Permintaan gagal");
        return false;
      }
      return true;
    } catch {
      setError("Tidak dapat menghubungi server");
      return false;
    } finally {
      setBusy(false);
    }
  }

  async function addEmployee(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    const ok = await requestJson(`/api/workspaces/${workspaceId}/members/direct`, "POST", {
      name,
      email,
      password,
      status,
      officeId: officeId || null,
      divisionId: divisionId || null,
      positionId: positionId || null,
    });
    if (ok) {
      setName("");
      setEmail("");
      setPassword("");
      setStatus("ACTIVE");
      setOfficeId("");
      setDivisionId("");
      setPositionId("");
      setNotice(
        "Karyawan berhasil ditambahkan dengan role karyawan standar dan dapat langsung login.",
      );
      router.refresh();
    }
  }

  async function resetPassword(member: Member) {
    const nextPassword = window.prompt(
      `Password baru untuk ${member.user.email} (minimal ${PASSWORD_MIN_LENGTH} karakter):`,
    );
    if (nextPassword === null) return;
    if (nextPassword.length < PASSWORD_MIN_LENGTH) {
      setError(`Password minimal ${PASSWORD_MIN_LENGTH} karakter`);
      return;
    }
    const ok = await requestJson(
      `/api/workspaces/${workspaceId}/members/${member.id}/password`,
      "PATCH",
      { password: nextPassword },
    );
    if (ok) {
      setNotice(`Password ${member.user.email} berhasil direset. Semua sesi lama dicabut.`);
    }
  }

  async function changeStatus(member: Member) {
    if (member.status === "ACTIVE") {
      setExitReason(""); setExitNote(""); setExitMember(member); return;
    }
    const next = "ACTIVE";
    if (!window.confirm(`Aktifkan ${member.user.name}? Riwayat karyawan tetap tersimpan.`)) return;
    const ok = await requestJson(`/api/workspaces/${workspaceId}/members/${member.id}/employee`, "PATCH", { status: next });
    if (ok) {
      setNotice("Karyawan diaktifkan kembali.");
      router.refresh();
    }
  }

  async function deactivate(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (!exitMember) return;
    const ok = await requestJson(`/api/workspaces/${workspaceId}/members/${exitMember.id}/employee`, "PATCH", {
      status: "INACTIVE", inactiveReason: exitReason, inactiveNote: exitNote,
    });
    if (ok) {
      exitDialog.current?.close(); setExitMember(null);
      setNotice("Karyawan dinonaktifkan. Riwayat tetap tersimpan."); router.refresh();
    }
  }

  return (
    <section>
      {exitMember ? <dialog ref={exitDialog} onCancel={() => setExitMember(null)} className="form-card">
        <form onSubmit={(event) => void deactivate(event)}>
          <h2 className="section-title">Nonaktifkan karyawan</h2>
          <p className="section-note">Riwayat {exitMember.user.name} tetap tersimpan.</p>
          <label className="field">Alasan nonaktif *
            <select required value={exitReason} onChange={(event) => setExitReason(event.target.value)}>
              <option value="">Pilih alasan</option>
              {EXIT_REASONS.map(([value, label]) => <option key={value} value={value}>{label}</option>)}
            </select>
          </label>
          <label className="field">Catatan
            <textarea value={exitNote} onChange={(event) => setExitNote(event.target.value)} maxLength={500} required={exitReason === "OTHER"} />
          </label>
          {error ? <p role="alert" className="alert">{error}</p> : null}
          <div className="btn-row">
            <button className="btn btn--danger" disabled={busy}>Nonaktifkan</button>
            <button type="button" className="btn btn--secondary" onClick={() => { exitDialog.current?.close(); setExitMember(null); }}>Batal</button>
          </div>
        </form>
      </dialog> : null}
      {canInvite ? (
        <form onSubmit={addEmployee} aria-label="Tambah Karyawan Langsung" className="form-card">
          <div className="card-head" style={{ padding: "0 0 0.85rem", borderBottom: "none" }}>
            <div>
              <h2 className="section-title">Tambah Karyawan Langsung</h2>
              <p className="section-note">
                Akun aktif tanpa undangan email. Role otomatis karyawan standar.
              </p>
            </div>
          </div>
          <div className="form-grid">
            <label className="field">
              Nama
              <input required value={name} onChange={(event) => setName(event.target.value)} />
            </label>
            <label className="field">
              Email
              <input
                type="email"
                required
                value={email}
                onChange={(event) => setEmail(event.target.value)}
              />
            </label>
            <label className="field">
              Password awal
              <input
                type="password"
                autoComplete="new-password"
                required
                minLength={PASSWORD_MIN_LENGTH}
                value={password}
                onChange={(event) => setPassword(event.target.value)}
              />
            </label>
            <label className="field">
              Status
              <select
                value={status}
                onChange={(event) => setStatus(event.target.value as "ACTIVE" | "INACTIVE")}
              >
                <option value="ACTIVE">Aktif</option>
                <option value="INACTIVE">Nonaktif</option>
              </select>
            </label>
            {canManageOrganization ? (
              <label className="field">
                Divisi
                <select value={divisionId} onChange={(event) => setDivisionId(event.target.value)}>
                  <option value="">Tanpa divisi</option>
                  {divisions.map((division) => (
                    <option key={division.id} value={division.id}>
                      {division.name}
                    </option>
                  ))}
                </select>
              </label>
            ) : null}
            {canManageOrganization ? (
              <label className="field">
                Jabatan
                <select value={positionId} onChange={(event) => setPositionId(event.target.value)}>
                  <option value="">Tanpa jabatan</option>
                  {positions.map((position) => (
                    <option key={position.id} value={position.id}>
                      {position.divisionName
                        ? `${position.name} · ${position.divisionName}`
                        : position.name}
                    </option>
                  ))}
                </select>
              </label>
            ) : null}
            {canAssignOffice ? (
              <label className="field">
                Lokasi kehadiran
                <select value={officeId} onChange={(event) => setOfficeId(event.target.value)}>
                  <option value="">Semua kantor aktif</option>
                  {offices.map((office) => (
                    <option key={office.id} value={office.id}>
                      {office.name}
                    </option>
                  ))}
                </select>
              </label>
            ) : null}
            <div>
              <button type="submit" className="btn btn--primary" disabled={busy}>
                {busy ? "Memproses…" : "Tambah Karyawan"}
              </button>
            </div>
          </div>
        </form>
      ) : null}

      {error ? (
        <p role="alert" className="alert">
          {error}
        </p>
      ) : null}
      {notice ? (
        <p role="status" className="notice">
          {notice}
        </p>
      ) : null}

      <div className="toolbar" aria-label="Filter karyawan">
        <label className="field" style={{ minWidth: "12rem" }}>
          Cari karyawan
          <input
            value={query}
            onChange={(event) => setQuery(event.target.value)}
            placeholder="Nama atau email"
          />
        </label>
        {canManageOrganization ? (
          <label className="field">
            Filter divisi
            <select
              value={divisionFilter}
              onChange={(event) => setDivisionFilter(event.target.value)}
            >
              <option value="">Semua divisi</option>
              {divisions.map((division) => (
                <option key={division.id} value={division.id}>
                  {division.name}
                </option>
              ))}
            </select>
          </label>
        ) : null}
        {canManageOrganization ? (
          <label className="field">
            Filter jabatan
            <select
              value={positionFilter}
              onChange={(event) => setPositionFilter(event.target.value)}
            >
              <option value="">Semua jabatan</option>
              {positions.map((position) => (
                <option key={position.id} value={position.id}>
                  {position.name}
                </option>
              ))}
            </select>
          </label>
        ) : null}
      </div>

      <div className="table-wrap">
        <div className="table-head">
          <div>
            <h2 className="section-title">Daftar karyawan</h2>
            <p className="section-note">
              <span className="num">{visibleMembers.length}</span> dari{" "}
              <span className="num">{members.length}</span> akun pada halaman ini
            </p>
          </div>
        </div>
        <div className="table-scroll">
          <table className="data">
            <thead>
              <tr>
                <th>Nama</th>
                <th>Email</th>
                <th>Status</th>
                {canManageOrganization ? <th>Divisi</th> : null}
                {canManageOrganization ? <th>Jabatan</th> : null}
                {canAssignOffice ? <th>Lokasi</th> : null}
                {canResetPassword || canManageOrganization || canAssignOffice ? (
                  <th>Aksi</th>
                ) : null}
              </tr>
            </thead>
            <tbody>
              {visibleMembers.length === 0 ? (
                <tr>
                  <td colSpan={7} className="empty">
                    Tidak ada karyawan yang cocok dengan filter.
                  </td>
                </tr>
              ) : null}
              {visibleMembers.map((member) => (
                <tr key={member.id}>
                  <td>
                    <span style={{ display: "inline-flex", alignItems: "center", gap: "0.65rem" }}>
                      {member.photoUrl ? (
                        <img src={member.photoUrl} alt="" width={38} height={38} style={{ borderRadius: "50%", objectFit: "cover" }} />
                      ) : (
                        <span aria-hidden="true" style={{ width: 38, height: 38, borderRadius: "50%", display: "grid", placeItems: "center", color: "var(--green-800, #087443)", background: "var(--green-100, #dcfce8)", fontWeight: 700 }}>
                          {member.user.name.trim().slice(0, 1).toUpperCase() || "K"}
                        </span>
                      )}
                      <span className="cell-title">{member.user.name}</span>
                    </span>
                    {member.status === "INACTIVE" && member.inactiveReason ? (
                      <span className="cell-sub">{EXIT_REASONS.find(([key]) => key === member.inactiveReason)?.[1] ?? member.inactiveReason}</span>
                    ) : null}
                  </td>
                  <td className="muted">{member.user.email}</td>
                  <td>
                    <span
                      className={
                        member.status === "ACTIVE" ? "badge badge--green" : "badge badge--neutral"
                      }
                    >
                      {member.status === "ACTIVE" ? "Aktif" : "Nonaktif"}
                    </span>
                  </td>
                  {canManageOrganization ? <td>{member.divisionName ?? "—"}</td> : null}
                  {canManageOrganization ? <td>{member.positionName ?? "—"}</td> : null}
                  {canAssignOffice ? (
                    <td>
                      {offices.find((office) => office.id === member.officeLocationId)?.name ??
                        "Semua kantor"}
                    </td>
                  ) : null}
                  {canResetPassword || canManageOrganization || canAssignOffice ? (
                    <td>
                      <div className="btn-row">
                        {member.id !== currentMemberId &&
                        canManageOrganization ? (
                          <Link
                            className="btn btn--secondary btn--sm"
                            href={`/workspaces/${workspaceId}/members/${member.id}/edit`}
                          >
                            Edit
                          </Link>
                        ) : null}
                        {canManageOrganization && member.id !== currentMemberId ? (
                          <button type="button" className="btn btn--secondary btn--sm" disabled={busy} onClick={() => void changeStatus(member)}>
                            {member.status === "ACTIVE" ? "Nonaktifkan" : "Aktifkan"}
                          </button>
                        ) : null}
                        {canResetPassword &&
                        member.status === "ACTIVE" &&
                        member.id !== currentMemberId ? (
                          <button
                            type="button"
                            className="btn btn--secondary btn--sm"
                            onClick={() => resetPassword(member)}
                            disabled={busy}
                          >
                            Reset Password
                          </button>
                        ) : null}
                      </div>
                    </td>
                  ) : null}
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      </div>
    </section>
  );
}
