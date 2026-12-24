import Link from "next/link";
import { redirect } from "next/navigation";
import { getOvertimeReport } from "@absensi/auth";
import { requirePagePermission } from "@/lib/page-auth";
import { dateKeyAtTimeZone } from "@/lib/time-zone";

export const dynamic = "force-dynamic";

export default async function OvertimeReportPage({ params, searchParams }: {
  params: Promise<{ id: string }>; searchParams: Promise<{ from?: string; to?: string; status?: string }>;
}) {
  const { id } = await params;
  const query = await searchParams;
  const { ctx } = await requirePagePermission("correction.review");
  if (!ctx || ctx.tenantId !== id) redirect("/workspaces?error=forbidden");
  const today = dateKeyAtTimeZone();
  const from = query.from || `${today.slice(0, 7)}-01`;
  const to = query.to || today;
  const status = query.status && query.status !== "ALL" ? query.status : undefined;
  const rows = await getOvertimeReport({ ctx, workspaceId: id, from, to, status });
  const minutes = rows.filter((row) => row.status === "APPROVED").reduce((sum, row) => sum + row.durationMinutes, 0);
  const qs = new URLSearchParams({ from, to, ...(status ? { status } : {}) });
  return <main className="page">
    <div className="page-head"><div><p className="eyebrow">Lembur</p><h1 className="page-title">Laporan lembur</h1>
      <p className="page-subtitle">{rows.length} pengajuan · {minutes} menit lembur disetujui pada periode ini.</p></div>
      <div className="btn-row"><Link className="btn btn--secondary" href={`/workspaces/${id}/overtime`}>Data dan edit lembur</Link>
        <a className="btn btn--primary" href={`/api/workspaces/${id}/overtime/report.xlsx?${qs}`}>Download Excel</a></div>
    </div>
    <form method="get" className="toolbar toolbar--wrap">
      <label className="field">Dari<input type="date" name="from" defaultValue={from} required /></label>
      <label className="field">Sampai<input type="date" name="to" defaultValue={to} required /></label>
      <label className="field">Status<select name="status" defaultValue={status ?? "ALL"}>
        <option value="ALL">Semua</option><option value="APPROVED">Disetujui</option><option value="PENDING">Menunggu</option><option value="REJECTED">Ditolak</option>
      </select></label><button className="btn btn--primary">Tampilkan</button>
    </form>
    <div className="table-wrap"><div className="table-scroll"><table className="data">
      <thead><tr>{["Karyawan", "Divisi", "Tanggal", "Jam", "Menit", "Status", "Alasan"].map((label) => <th key={label}>{label}</th>)}</tr></thead>
      <tbody>{rows.map((row) => <tr key={row.id}><td>{row.memberName}</td><td>{row.divisionName ?? "—"}</td>
        <td className="mono">{row.date}</td><td className="mono">{row.startTime}–{row.endTime}</td><td className="num">{row.durationMinutes}</td>
        <td>{row.status === "APPROVED" ? "Disetujui" : row.status === "REJECTED" ? "Ditolak" : "Menunggu"}</td><td>{row.reason}</td></tr>)}
        {!rows.length ? <tr><td colSpan={7} className="empty">Tidak ada data lembur pada periode ini.</td></tr> : null}</tbody>
    </table></div></div>
  </main>;
}
