"use client";

import { useRouter } from "next/navigation";
import { useRef, useState, type FormEvent } from "react";

export function AttendanceStatusAction({ workspaceId, memberId, name, date, marked }: {
  workspaceId: string; memberId: string; name: string; date: string; marked: boolean;
}) {
  const router = useRouter();
  const dialog = useRef<HTMLDialogElement>(null);
  const [status, setStatus] = useState("");
  const [error, setError] = useState("");
  const [busy, setBusy] = useState(false);

  async function save(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    const form = new FormData(event.currentTarget);
    setBusy(true); setError("");
    try {
      const csrf = await fetch("/api/auth/csrf", { credentials: "same-origin" });
      const token = ((await csrf.json()) as { csrfToken?: string }).csrfToken;
      if (!token) throw new Error("Token formulir tidak tersedia.");
      const response = await fetch(`/api/workspaces/${workspaceId}/attendance/status`, {
        method: "POST", credentials: "same-origin", headers: { "content-type": "application/json", "x-csrf-token": token },
        body: JSON.stringify({ memberId, date, status: marked ? "CLEAR" : status, reason: form.get("reason"), leaveType: form.get("leaveType") }),
      });
      const body = (await response.json().catch(() => ({}))) as { error?: { message?: string } };
      if (!response.ok) throw new Error(body.error?.message ?? "Status gagal disimpan.");
      dialog.current?.close(); setStatus(""); router.refresh();
    } catch (cause) { setError(cause instanceof Error ? cause.message : "Status gagal disimpan."); }
    finally { setBusy(false); }
  }

  return <>
    <button type="button" className="btn btn--secondary btn--sm" onClick={() => { setError(""); dialog.current?.showModal(); }}>
      {marked ? "Hapus tanda alpa" : "Catat status"}
    </button>
    <dialog ref={dialog} className="form-card">
      <form onSubmit={(event) => void save(event)}>
        <h2 className="section-title">{marked ? "Hapus tanda alpa" : "Catat status kehadiran"}</h2>
        <p className="section-note">{name} · {date}</p>
        {!marked ? <>
          <label className="field">Status *
            <select value={status} required onChange={(event) => setStatus(event.target.value)}>
              <option value="">Pilih status</option>
              <option value="SAKIT">Sakit</option><option value="IZIN">Izin</option>
              <option value="ALPA">Alpa</option><option value="CUTI">Cuti</option>
            </select>
          </label>
          {status === "CUTI" ? <label className="field">Jenis cuti
            <select name="leaveType" defaultValue="CUTI_TAHUNAN">
              <option value="CUTI_TAHUNAN">Cuti tahunan</option><option value="CUTI_MELAHIRKAN">Cuti melahirkan</option>
              <option value="CUTI_KHUSUS">Cuti khusus</option><option value="LAINNYA">Lainnya</option>
            </select>
          </label> : null}
          <label className="field">Alasan *<textarea name="reason" required minLength={10} maxLength={1000} rows={3} /></label>
        </> : <p>Catatan alpa untuk tanggal ini akan dihapus.</p>}
        {error ? <p role="alert" className="alert">{error}</p> : null}
        <div className="btn-row">
          <button className="btn btn--primary" disabled={busy}>Simpan</button>
          <button type="button" className="btn btn--secondary" onClick={() => dialog.current?.close()}>Batal</button>
        </div>
      </form>
    </dialog>
  </>;
}
