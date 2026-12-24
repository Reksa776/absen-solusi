import Link from "next/link";
import { redirect } from "next/navigation";

import { getAttendancePeriodSummary } from "@absensi/auth";

import { requirePagePermission } from "@/lib/page-auth";
import {
  datePartsAtTimeZone,
  DEFAULT_TIME_ZONE,
  timeZoneLabel,
} from "@/lib/time-zone";
import { PrintButton } from "./print-button";

export const dynamic = "force-dynamic";

function day(value: Date): string {
  return value.toISOString().slice(0, 10);
}

function validDay(value: string | undefined): value is string {
  return value !== undefined && /^\d{4}-\d{2}-\d{2}$/.test(value);
}

function DateCount({ count, dates }: { count: number; dates: readonly string[] }) {
  return (
    <details className="attendance-date-count">
      <summary className="num">{count}</summary>
      {dates.length ? (
        <ul>{dates.map((date, index) => <li key={`${date}-${index}`}>{date}</li>)}</ul>
      ) : <span className="cell-sub">Tidak ada tanggal</span>}
    </details>
  );
}

export default async function AttendanceSummaryPage({
  params,
  searchParams,
}: {
  params: Promise<{ id: string }>;
  searchParams: Promise<{ startDate?: string; endDate?: string }>;
}) {
  const { id } = await params;
  const query = await searchParams;
  const { ctx } = await requirePagePermission("attendance.read");
  if (!ctx || ctx.tenantId !== id) redirect("/workspaces?error=forbidden");
  const { year: localYear, month: localMonth, day: localDay } =
    datePartsAtTimeZone();
  const localToday = `${localYear}-${String(localMonth).padStart(2, "0")}-${String(localDay).padStart(2, "0")}`;
  const now = new Date(`${localToday}T12:00:00.000Z`);
  const monthStart = new Date(Date.UTC(localYear, localMonth - 1, 1));
  const startDate = validDay(query.startDate)
    ? query.startDate
    : `${localYear}-${String(localMonth).padStart(2, "0")}-01`;
  const endDate = validDay(query.endDate) ? query.endDate : localToday;
  const summary = await getAttendancePeriodSummary({
    ctx,
    workspaceId: id,
    startDate,
    endDate,
  });
  const previousMonthEnd = new Date(monthStart.getTime() - 86_400_000);
  const previousMonthStart = new Date(
    Date.UTC(previousMonthEnd.getUTCFullYear(), previousMonthEnd.getUTCMonth(), 1),
  );
  const currentQuery = `startDate=${startDate}&endDate=${endDate}`;

  const metrics = [
    ["Hadir", summary.totals.presentDays, "hari", [] as string[]],
    ["Tepat waktu", summary.totals.onTimeDays, "hari", [] as string[]],
    ["Terlambat", summary.totals.lateMinutes, "menit", [] as string[]],
    ["Pulang cepat", summary.totals.earlyLeaveDays, "hari", [] as string[]],
    ["Izin", summary.totals.permitDays, "hari", [...new Set(summary.members.flatMap((member) => member.detailDates.permit))]],
    ["Cuti", summary.totals.leaveDays, "hari", [...new Set(summary.members.flatMap((member) => member.detailDates.leave))]],
    ["WFH", summary.totals.wfhDays, "hari", [...new Set(summary.members.flatMap((member) => member.detailDates.wfh))]],
    ["WFC", summary.totals.wfcDays, "hari", [...new Set(summary.members.flatMap((member) => member.detailDates.wfc))]],
    ["Luar kota", summary.totals.outOfTownDays, "hari", [...new Set(summary.members.flatMap((member) => member.detailDates.outOfTown))]],
    ["Alpa", summary.totals.absentDays, "hari", [...new Set(summary.members.flatMap((member) => member.detailDates.absent))]],
    ["Kunjungan client", summary.totals.clientVisitCount, "kunjungan", [...new Set(summary.members.flatMap((member) => member.detailDates.clientVisits))]],
  ] as const;

  return (
    <main className="page">
      <div className="page-head">
        <div>
          <p className="eyebrow">Rekap kehadiran</p>
          <h1 className="page-title">Ringkasan kehadiran</h1>
          <p className="page-subtitle">
            Periode <span className="mono">{summary.startDate}</span> sampai{" "}
            <span className="mono">{summary.endDate}</span> ·{" "}
            <span className="num">{summary.members.length}</span> karyawan aktif · zona waktu{" "}
            {timeZoneLabel(summary.timezone ?? DEFAULT_TIME_ZONE)}.
          </p>
        </div>
        <div className="btn-row">
          <a
            href={`/api/workspaces/${id}/attendance/summary/export.xlsx?${currentQuery}`}
            className="btn btn--secondary"
          >
            Download Excel (.xlsx)
          </a>
          <PrintButton />
        </div>
      </div>

      <div className="kpi-grid">
        {metrics.map(([label, value, unit, dates]) => (
          <div className="kpi" key={label}>
            <div className="kpi-label">{label}</div>
            {dates.length > 0 || ["Izin", "Cuti", "WFH", "WFC", "Luar kota", "Alpa", "Kunjungan client"].includes(label) ? (
              <div className="kpi-value"><DateCount count={value} dates={dates} /></div>
            ) : <div className="kpi-value num">{value}</div>}
            <div className="kpi-foot">{unit}</div>
          </div>
        ))}
      </div>

      <form method="get" className="toolbar toolbar--wrap">
        <label className="field">
          Dari tanggal
          <input type="date" name="startDate" defaultValue={startDate} className="mono" />
        </label>
        <label className="field">
          Sampai tanggal
          <input type="date" name="endDate" defaultValue={endDate} className="mono" />
        </label>
        <button type="submit" className="btn btn--primary">
          Tampilkan periode
        </button>
        <Link
          href={`/workspaces/${id}/attendance/summary?startDate=${day(monthStart)}&endDate=${day(now)}`}
          className="btn btn--secondary"
        >
          Bulan ini
        </Link>
        <Link
          href={`/workspaces/${id}/attendance/summary?startDate=${day(previousMonthStart)}&endDate=${day(previousMonthEnd)}`}
          className="btn btn--secondary"
        >
          Bulan lalu
        </Link>
      </form>

      <div className="table-wrap">
        <div className="table-head">
          <div>
            <h2 className="section-title">Rekap per karyawan</h2>
            <p className="section-note">
              Klik angka izin, cuti, WFH, WFC, luar kota, alpa, atau kunjungan untuk melihat tanggalnya.{" "}
              <Link href={`/workspaces/${id}/client-visits/logs`}>Buka riwayat kunjungan client</Link>.
            </p>
          </div>
        </div>
        <div className="table-scroll">
          <table className="data">
            <thead>
              <tr>
                {["Karyawan", "Hadir", "Tepat waktu", "Terlambat", "Pulang cepat", "Izin", "Cuti", "WFH", "WFC", "Luar kota", "Alpa", "Kunjungan client"].map(
                  (label) => (
                    <th key={label}>{label}</th>
                  ),
                )}
              </tr>
            </thead>
            <tbody>
              {summary.members.map((member) => (
                <tr key={member.memberId}>
                  <td>
                    <span className="cell-title">{member.name}</span>
                    <span className="cell-sub">{member.divisionName ?? "Tanpa divisi"}</span>
                  </td>
                  <td className="num">{member.presentDays}</td>
                  <td className="num">{member.onTimeDays}</td>
                  <td className="num">{member.lateMinutes} m</td>
                  <td className="num">{member.earlyLeaveDays}</td>
                  <td><DateCount count={member.permitDays} dates={member.detailDates.permit} /></td>
                  <td><DateCount count={member.leaveDays} dates={member.detailDates.leave} /></td>
                  <td><DateCount count={member.wfhDays} dates={member.detailDates.wfh} /></td>
                  <td><DateCount count={member.wfcDays} dates={member.detailDates.wfc} /></td>
                  <td><DateCount count={member.outOfTownDays} dates={member.detailDates.outOfTown} /></td>
                  <td><DateCount count={member.absentDays} dates={member.detailDates.absent} /></td>
                  <td><DateCount count={member.clientVisitCount} dates={member.detailDates.clientVisits} /></td>
                </tr>
              ))}
              {summary.members.length === 0 ? (
                <tr>
                  <td colSpan={12} className="empty">
                    Belum ada karyawan aktif pada periode ini.
                  </td>
                </tr>
              ) : null}
            </tbody>
          </table>
        </div>
      </div>
    </main>
  );
}
