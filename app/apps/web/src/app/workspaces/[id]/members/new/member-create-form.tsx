"use client";

import { useRouter } from "next/navigation";
import { useState, type FormEvent } from "react";

const CSRF_COOKIE = "aos_csrf";
const PASSWORD_MIN_LENGTH = 12;
const PROVINCES = [
  "Aceh", "Sumatera Utara", "Sumatera Barat", "Riau", "Kepulauan Riau",
  "Jambi", "Sumatera Selatan", "Kepulauan Bangka Belitung", "Bengkulu", "Lampung",
  "DKI Jakarta", "Jawa Barat", "Banten", "Jawa Tengah", "DI Yogyakarta", "Jawa Timur",
  "Bali", "Nusa Tenggara Barat", "Nusa Tenggara Timur", "Kalimantan Barat",
  "Kalimantan Tengah", "Kalimantan Selatan", "Kalimantan Timur", "Kalimantan Utara",
  "Sulawesi Utara", "Gorontalo", "Sulawesi Tengah", "Sulawesi Barat",
  "Sulawesi Selatan", "Sulawesi Tenggara", "Maluku", "Maluku Utara",
  "Papua", "Papua Barat", "Papua Selatan", "Papua Tengah", "Papua Pegunungan", "Papua Barat Daya",
];

type FormValues = Record<string, string>;
type DivisionOption = { id: string; name: string };
type PositionOption = {
  id: string;
  name: string;
  divisionId: string | null;
  divisionName: string | null;
};
type OfficeOption = { id: string; name: string };
type LeaderOption = { id: string; name: string };

const INITIAL: FormValues = {
  name: "", email: "", password: "", confirmPassword: "", status: "ACTIVE",
  birthPlace: "", birthDate: "", gender: "", bloodType: "", maritalStatus: "",
  religion: "", motherName: "", identityType: "", identityNumber: "",
  identityAddress: "", identityProvince: "", identityCity: "", domicileAddress: "",
  domicileProvince: "", domicileCity: "", phone: "", timeZone: "Asia/Jakarta", notes: "",
  educationLevel: "", educationMajor: "", educationInstitution: "", graduationYear: "",
  employeeNumber: "", employmentType: "", joinedAt: "", leaveAccrualStartDate: "",
  leaveBalance: "", leaveEndsAt: "", divisionId: "", positionId: "", officeId: "",
};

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

export function MemberCreateForm({
  workspaceId,
  memberId,
  initialValues,
  initialPhotoUrl,
  divisions,
  positions,
  offices,
  leaders = [],
  canManageOrganization,
  canAssignOffice,
}: {
  workspaceId: string;
  memberId?: string;
  initialValues?: Record<string, string>;
  initialPhotoUrl?: string | null;
  divisions: DivisionOption[];
  positions: PositionOption[];
  offices: OfficeOption[];
  leaders?: LeaderOption[];
  canManageOrganization: boolean;
  canAssignOffice: boolean;
}) {
  const router = useRouter();
  const [form, setForm] = useState<FormValues>(() => ({ ...INITIAL, ...initialValues }));
  const [photoFile, setPhotoFile] = useState<File | null>(null);
  const [photoPreviewUrl, setPhotoPreviewUrl] = useState(initialPhotoUrl ?? null);
  const [leaderPickerValue, setLeaderPickerValue] = useState("");
  const editing = Boolean(memberId);
  const [sameAddress, setSameAddress] = useState(false);
  const [busy, setBusy] = useState(false);
  const [readingIdentity, setReadingIdentity] = useState(false);
  const [identityNotice, setIdentityNotice] = useState<string | null>(null);
  const [error, setError] = useState<string | null>(null);

  function set(field: string, value: string) {
    setForm((current) => ({ ...current, [field]: value }));
  }

  async function readIdentity(file: File) {
    setIdentityNotice(null);
    if (file.size > 5 * 1024 * 1024) {
      setIdentityNotice("Gambar KTP maksimal 5 MB.");
      return;
    }
    setReadingIdentity(true);
    try {
      const token = await csrfToken();
      const data = new FormData();
      data.set("image", file);
      const response = await fetch(`/api/workspaces/${workspaceId}/members/identity/ocr`, {
        method: "POST", credentials: "same-origin", headers: { "x-csrf-token": token }, body: data,
      });
      const body = (await response.json().catch(() => ({}))) as { fields?: Record<string, string>; error?: { message?: string } };
      if (!response.ok) throw new Error(body.error?.message ?? "KTP gagal dibaca.");
      const fields = body.fields ?? {};
      setForm((current) => ({ ...current, ...fields }));
      setIdentityNotice(Object.keys(fields).length
        ? "Data KTP terisi. Periksa kembali setiap kolom sebelum menyimpan."
        : "Teks KTP belum terbaca. Coba gambar yang lebih jelas atau isi manual.");
    } catch (cause) {
      setIdentityNotice(cause instanceof Error ? cause.message : "KTP gagal dibaca.");
    } finally { setReadingIdentity(false); }
  }

  function field(
    name: string,
    label: string,
    type = "text",
    required = false,
    hint?: string,
  ) {
    return (
      <label className="field" key={name}>
        {label}{required ? " *" : ""}
        <input
          type={type}
          required={required}
          value={form[name] ?? ""}
          onChange={(event) => set(name, event.target.value)}
          autoComplete={name === "email" ? "email" : name === "password" ? "new-password" : undefined}
        />
        {hint ? <small className="field-hint">{hint}</small> : null}
      </label>
    );
  }

  function select(
    name: string,
    label: string,
    options: Array<{ value: string; label: string }>,
    required = false,
  ) {
    return (
      <label className="field" key={name}>
        {label}{required ? " *" : ""}
        <select
          required={required}
          value={form[name] ?? ""}
          onChange={(event) => set(name, event.target.value)}
        >
          <option value="">Pilih {label.toLowerCase()}</option>
          {options.map((option) => (
            <option key={option.value} value={option.value}>{option.label}</option>
          ))}
        </select>
      </label>
    );
  }

  function address(name: string, label: string) {
    return (
      <label className="field field--wide" key={name}>
        {label}
        <textarea rows={2} value={form[name] ?? ""} onChange={(event) => set(name, event.target.value)} />
      </label>
    );
  }

  async function submit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    setError(null);
    const password = form.password ?? "";
    const confirmPassword = form.confirmPassword ?? "";
    if ((!editing || password || confirmPassword) && password.length < PASSWORD_MIN_LENGTH) {
      setError(`Kata sandi minimal ${PASSWORD_MIN_LENGTH} karakter.`);
      return;
    }
    if (password !== confirmPassword) {
      setError("Ulang kata sandi belum sama.");
      return;
    }
    if (editing && password && form.status !== "ACTIVE") {
      setError("Aktifkan akun sebelum mereset kata sandi.");
      return;
    }

    setBusy(true);
    try {
      const token = await csrfToken();
      const response = await fetch(
        editing
          ? `/api/workspaces/${workspaceId}/members/${memberId}/employee`
          : `/api/workspaces/${workspaceId}/members/direct`, {
        method: editing ? "PATCH" : "POST",
        credentials: "same-origin",
        headers: { "content-type": "application/json", "x-csrf-token": token },
        body: JSON.stringify({
          name: form.name,
          email: form.email,
          password,
          status: form.status,
          inactiveReason: form.inactiveReason || undefined,
          inactiveNote: form.inactiveNote || undefined,
          joinedAt: form.joinedAt || null,
          ...(canAssignOffice ? { officeLocationId: form.officeId || null, officeId: form.officeId || null } : {}),
          ...(canManageOrganization ? { divisionId: form.divisionId || null, positionId: form.positionId || null } : {}),
          profile: {
            employeeNumber: form.employeeNumber,
            birthPlace: form.birthPlace,
            birthDate: form.birthDate || null,
            gender: form.gender,
            bloodType: form.bloodType,
            maritalStatus: form.maritalStatus,
            religion: form.religion,
            motherName: form.motherName,
            identityType: form.identityType,
            identityNumber: form.identityNumber,
            identityAddress: form.identityAddress,
            identityProvince: form.identityProvince,
            identityCity: form.identityCity,
            domicileAddress: form.domicileAddress,
            domicileProvince: form.domicileProvince,
            domicileCity: form.domicileCity,
            phone: form.phone,
            timeZone: form.timeZone,
            notes: form.notes,
            educationLevel: form.educationLevel,
            educationMajor: form.educationMajor,
            educationInstitution: form.educationInstitution,
            graduationYear: form.graduationYear || null,
            employmentType: form.employmentType,
            leaveAccrualStartDate: form.leaveAccrualStartDate || null,
            leaveBalance: form.leaveBalance || null,
            leaveEndsAt: form.leaveEndsAt || null,
          },
        }),
      });
      const body = (await response.json().catch(() => ({}))) as {
        error?: { message?: string };
        memberId?: string;
      };
      if (!response.ok) throw new Error(body.error?.message ?? "Data karyawan gagal disimpan.");
      const savedMemberId = editing ? memberId : body.memberId;
      if (editing && savedMemberId && "leaderMemberIds" in form) {
        const leaderMemberIds = (form.leaderMemberIds ?? "")
          .split(",")
          .map((id) => id.trim())
          .filter(Boolean);
        const leaderResponse = await fetch(
          `/api/workspaces/${workspaceId}/members/${savedMemberId}/leaders`,
          {
            method: "PATCH",
            credentials: "same-origin",
            headers: { "content-type": "application/json", "x-csrf-token": token },
            body: JSON.stringify({ leaderMemberIds }),
          },
        );
        const leaderBody = (await leaderResponse.json().catch(() => ({}))) as { error?: { message?: string } };
        if (!leaderResponse.ok) throw new Error(`Data karyawan tersimpan, tetapi penetapan atasan gagal: ${leaderBody.error?.message ?? "coba lagi"}`);
      }
      if (photoFile) {
        if (!savedMemberId) throw new Error("Data tersimpan, tetapi ID karyawan untuk foto tidak ditemukan.");
        const photoData = new FormData();
        photoData.set("photo", photoFile);
        const photoResponse = await fetch(
          `/api/workspaces/${workspaceId}/members/${savedMemberId}/photo`,
          {
            method: "POST",
            credentials: "same-origin",
            headers: { "x-csrf-token": token },
            body: photoData,
          },
        );
        const photoBody = (await photoResponse.json().catch(() => ({}))) as {
          error?: { message?: string };
        };
        if (!photoResponse.ok) {
          throw new Error(`Data karyawan tersimpan, tetapi foto gagal diunggah: ${photoBody.error?.message ?? "coba lagi"}`);
        }
      }
      if (editing && password) {
        const reset = await fetch(`/api/workspaces/${workspaceId}/members/${memberId}/password`, {
          method: "PATCH",
          credentials: "same-origin",
          headers: { "content-type": "application/json", "x-csrf-token": token },
          body: JSON.stringify({ password }),
        });
        const resetBody = (await reset.json().catch(() => ({}))) as { error?: { message?: string } };
        if (!reset.ok) throw new Error(`Data karyawan tersimpan. Kata sandi gagal diubah: ${resetBody.error?.message ?? "coba lagi"}`);
      }
      router.push(`/workspaces/${workspaceId}/members?${editing ? "updated" : "created"}=1`);
      router.refresh();
    } catch (cause) {
      setError(cause instanceof Error ? cause.message : "Tidak dapat menghubungi server.");
    } finally {
      setBusy(false);
    }
  }

  const positionsForDivision = positions.filter(
    (position) => !form.divisionId || !position.divisionId || position.divisionId === form.divisionId,
  );

  return (
    <form className="employee-create" onSubmit={(event) => void submit(event)}>
      <section className="form-card employee-create-section">
        <header className="employee-section-head">
          <span className="employee-section-icon" aria-hidden="true">Foto</span>
          <div><h2 className="section-title">Foto profil</h2><p className="section-note">Pilih foto JPEG, PNG, atau WebP maksimal 5 MB. Foto yang diunggah admin langsung aktif.</p></div>
        </header>
        <div className="form-grid" style={{ alignItems: "center" }}>
          <div style={{ display: "flex", alignItems: "center", gap: "1rem" }}>
            {photoPreviewUrl ? (
              <img src={photoPreviewUrl} alt="Pratinjau foto profil karyawan" width={88} height={88} style={{ borderRadius: "50%", objectFit: "cover", border: "1px solid var(--line, #dce4e1)" }} />
            ) : (
              <div aria-label="Belum ada foto profil" style={{ width: 88, height: 88, borderRadius: "50%", display: "grid", placeItems: "center", color: "var(--muted)", background: "var(--surface-muted, #f1f5f3)", border: "1px solid var(--line, #dce4e1)" }}>Belum ada foto</div>
            )}
            <label className="field">Pilih foto<input type="file" accept="image/jpeg,image/png,image/webp" onChange={(event) => {
              const file = event.target.files?.[0] ?? null;
              setPhotoFile(file);
              if (photoPreviewUrl?.startsWith("blob:")) URL.revokeObjectURL(photoPreviewUrl);
              setPhotoPreviewUrl(file ? URL.createObjectURL(file) : initialPhotoUrl ?? null);
            }} disabled={busy} /></label>
          </div>
        </div>
      </section>
      <section className="form-card employee-create-section">
        <header className="employee-section-head">
          <span className="employee-section-icon" aria-hidden="true">01</span>
          <div><h2 className="section-title">Data pribadi</h2><p className="section-note">Identitas dasar karyawan</p></div>
        </header>
        {!editing ? (
          <div className="form-grid">
            <label className="field field--wide">Isi dari foto KTP
              <input type="file" accept="image/jpeg,image/png,image/webp" disabled={busy || readingIdentity} onChange={(event) => {
                const file = event.target.files?.[0];
                if (file) void readIdentity(file);
                event.target.value = "";
              }} />
              <small className="field-hint">JPG, PNG, atau WebP hingga 5 MB. Foto dipakai untuk membaca kolom dan tidak disimpan.</small>
            </label>
            {readingIdentity ? <p role="status">Membaca KTP…</p> : null}
            {identityNotice ? <p role="status">{identityNotice}</p> : null}
          </div>
        ) : null}
        <div className="form-grid">
          {field("name", "Nama lengkap", "text", true)}
          {field("birthPlace", "Tempat lahir")}
          {field("birthDate", "Tanggal lahir", "date")}
          {select("gender", "Jenis kelamin", [
            { value: "MALE", label: "Laki-laki" }, { value: "FEMALE", label: "Perempuan" },
          ], true)}
          {select("bloodType", "Golongan darah", ["A", "B", "AB", "O"].map((value) => ({ value, label: value })))}
          {select("maritalStatus", "Status perkawinan", [
            "Belum menikah", "Menikah", "Cerai hidup", "Cerai mati",
          ].map((value) => ({ value, label: value })))}
          {select("religion", "Agama", [
            "Islam", "Kristen", "Katolik", "Hindu", "Buddha", "Konghucu", "Lainnya",
          ].map((value) => ({ value, label: value })))}
          {field("motherName", "Nama ibu kandung")}
          {select("identityType", "Jenis identitas", [
            "KTP", "SIM", "Paspor", "KITAS", "Lainnya",
          ].map((value) => ({ value, label: value })))}
          {field("identityNumber", "Nomor identitas")}
          {address("identityAddress", "Alamat KTP")}
          {field("identityProvince", "Provinsi KTP", "text", false, "Contoh: Jawa Barat")}
          {field("identityCity", "Kabupaten / kota KTP")}
          {address("domicileAddress", "Alamat domisili")}
          <label className="field field--check field--wide">
            <input
              type="checkbox"
              checked={sameAddress}
              onChange={(event) => {
                const checked = event.target.checked;
                setSameAddress(checked);
                if (checked) {
                  setForm((current) => ({
                    ...current,
                    domicileAddress: current.identityAddress ?? "",
                    domicileProvince: current.identityProvince ?? "",
                    domicileCity: current.identityCity ?? "",
                  }));
                }
              }}
            />
            Sama dengan alamat KTP
          </label>
          {field("domicileProvince", "Provinsi domisili")}
          {field("domicileCity", "Kabupaten / kota domisili")}
          {field("phone", "Nomor telepon", "tel")}
          {select("timeZone", "Zona waktu", [
            { value: "Asia/Jakarta", label: "WIB (UTC+7)" },
            { value: "Asia/Makassar", label: "WITA (UTC+8)" },
            { value: "Asia/Jayapura", label: "WIT (UTC+9)" },
          ], true)}
          <label className="field field--wide">Catatan<textarea rows={3} value={form.notes} onChange={(event) => set("notes", event.target.value)} /></label>
        </div>
      </section>

      <section className="form-card employee-create-section">
        <header className="employee-section-head">
          <span className="employee-section-icon" aria-hidden="true">02</span>
          <div><h2 className="section-title">Pendidikan terakhir</h2><p className="section-note">Riwayat pendidikan karyawan</p></div>
        </header>
        <div className="form-grid">
          {select("educationLevel", "Jenjang pendidikan", ["SD", "SMP", "SMA / SMK", "D1", "D2", "D3", "D4", "S1", "S2", "S3"].map((value) => ({ value, label: value })))}
          {field("educationMajor", "Jurusan")}
          {field("educationInstitution", "Nama institusi pendidikan")}
          {field("graduationYear", "Tahun lulus", "number")}
        </div>
      </section>

      <section className="form-card employee-create-section">
        <header className="employee-section-head">
          <span className="employee-section-icon" aria-hidden="true">03</span>
          <div><h2 className="section-title">Kepegawaian</h2><p className="section-note">Nomor induk, penempatan, dan cuti</p></div>
        </header>
        <div className="form-grid">
          {field("employeeNumber", "Nomor induk karyawan", "text", true)}
          {select("employmentType", "Status kerja", [
            "Tetap", "Kontrak", "Paruh waktu", "Magang", "Freelance",
          ].map((value) => ({ value, label: value })))}
          {canManageOrganization ? select("positionId", "Jabatan", positionsForDivision.map((item) => ({ value: item.id, label: item.name })) ) : null}
          {canManageOrganization ? select("divisionId", "Divisi", divisions.map((item) => ({ value: item.id, label: item.name }))) : null}
          {editing && canManageOrganization ? (
            <fieldset className="field" style={{ border: 0, padding: 0, margin: 0 }}>
              <legend>Atasan yang memantau</legend>
              <small className="field-hint">Pilih satu atau beberapa atasan langsung.</small>
              <select
                aria-label="Tambah atasan pemantau"
                value={leaderPickerValue}
                disabled={busy || leaders.length === 0}
                onChange={(event) => {
                  const id = event.target.value;
                  if (id) {
                    const current = new Set((form.leaderMemberIds ?? "").split(",").filter(Boolean));
                    current.add(id);
                    set("leaderMemberIds", [...current].join(","));
                  }
                  setLeaderPickerValue("");
                }}
              >
                <option value="">{leaders.length ? "Pilih atasan untuk ditambahkan" : "Belum ada karyawan aktif lain"}</option>
                {leaders
                  .filter((leader) => !(form.leaderMemberIds ?? "").split(",").includes(leader.id))
                  .map((leader) => <option key={leader.id} value={leader.id}>{leader.name}</option>)}
              </select>
              <div style={{ display: "flex", flexWrap: "wrap", gap: "0.5rem", marginTop: "0.6rem" }}>
                {(form.leaderMemberIds ?? "").split(",").filter(Boolean).map((id) => {
                  const leader = leaders.find((item) => item.id === id);
                  if (!leader) return null;
                  return (
                    <span key={id} style={{ display: "inline-flex", alignItems: "center", gap: "0.4rem", border: "1px solid var(--line, #dce4e1)", borderRadius: 999, padding: "0.3rem 0.55rem" }}>
                      {leader.name}
                      <button
                        type="button"
                        aria-label={`Hapus ${leader.name} dari daftar atasan`}
                        disabled={busy}
                        onClick={() => set("leaderMemberIds", (form.leaderMemberIds ?? "").split(",").filter((item) => item && item !== id).join(","))}
                        style={{ border: 0, background: "transparent", cursor: "pointer", padding: 0, lineHeight: 1 }}
                      >×</button>
                    </span>
                  );
                })}
              </div>
            </fieldset>
          ) : null}
          {canAssignOffice ? select("officeId", "Lokasi kehadiran", offices.map((item) => ({ value: item.id, label: item.name }))) : null}
          {field("joinedAt", "Tanggal mulai bekerja", "date")}
          {select("status", "Status akun", [
            { value: "ACTIVE", label: "Aktif" }, { value: "INACTIVE", label: "Nonaktif" },
          ], true)}
          {editing && form.status === "INACTIVE" && initialValues?.status !== "INACTIVE" ? (
            <>
              {select("inactiveReason", "Alasan nonaktif", [
                { value: "RESIGN", label: "Mengundurkan diri" }, { value: "CONTRACT_END", label: "Kontrak berakhir" },
                { value: "TERMINATION", label: "Pemutusan hubungan kerja" }, { value: "RETIREMENT", label: "Pensiun" },
                { value: "OTHER", label: "Lainnya" },
              ], true)}
              {field("inactiveNote", "Catatan nonaktif", "text", form.inactiveReason === "OTHER")}
            </>
          ) : null}
          {field("leaveAccrualStartDate", "Tanggal mulai mendapat cuti", "date")}
          {field("leaveBalance", "Sisa cuti (hari)", "number")}
          {field("leaveEndsAt", "Tanggal cuti berakhir", "date")}
        </div>
      </section>

      <section className="form-card employee-create-section">
        <header className="employee-section-head">
          <span className="employee-section-icon" aria-hidden="true">04</span>
          <div><h2 className="section-title">Akun masuk aplikasi mobile</h2><p className="section-note">{editing ? "Isi kata sandi hanya jika ingin meresetnya. Perubahan email mengakhiri sesi lama." : "Email dan kata sandi awal untuk karyawan"}</p></div>
        </header>
        <div className="form-grid">
          {field("email", "Email", "email", true)}
          {field("password", editing ? "Kata sandi baru" : "Kata sandi", "password", !editing, `Minimal ${PASSWORD_MIN_LENGTH} karakter`)}
          {field("confirmPassword", "Ulang kata sandi", "password", !editing)}
        </div>
      </section>

      {error ? <p role="alert" className="alert">{error}</p> : null}
      <div className="employee-form-actions">
        <button type="submit" className="btn btn--primary" disabled={busy}>
          {busy ? "Menyimpan…" : editing ? "Simpan perubahan" : "Buat akun karyawan"}
        </button>
        {editing ? null : <span className="section-note">Karyawan dibuat dengan role standar karyawan.</span>}
      </div>
      <datalist id="employee-provinces">
        {PROVINCES.map((province) => <option value={province} key={province} />)}
      </datalist>
    </form>
  );
}
