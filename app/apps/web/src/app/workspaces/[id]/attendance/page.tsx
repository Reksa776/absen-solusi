import Link from "next/link";
import { redirect } from "next/navigation";

import { getAttendancePeriodSummary, listAttendanceRecords, listWorkspaceMembers } from "@absensi/auth";

import {
  workModeBadgeClass,
  workModeLabel,
} from "@/components/work-plan-panel";
import { requirePagePermission } from "@/lib/page-auth";
import { dateKeyAtTimeZone } from "@/lib/time-zone";
import { AttendanceDetail, type AttendanceDetailGroup } from "./attendance-detail";
import { AttendanceStatusAction } from "./status-action";

export const dynamic = "force-dynamic";

function time(value: string, timeZone: string): string {
  return new Intl.DateTimeFormat("id-ID", {
    timeZone,
    hour: "2-digit",
    minute: "2-digit",
    hour12: false,
  }).format(new Date(value));
}

function lateDuration(totalSeconds: number): string {
  const hours = Math.floor(totalSeconds / 3600);
  const minutes = Math.floor((totalSeconds % 3600) / 60);
  const seconds = totalSeconds % 60;
  return [
    ...(hours > 0 ? [`${hours} jam`] : []),
    ...(minutes > 0 ? [`${minutes} menit`] : []),
    ...(seconds > 0 || (hours === 0 && minutes === 0) ? [`${seconds} detik`] : []),
  ].join(" ");
}

export default async function DailyAttendancePage({
  params,
  searchParams,
}: {
  params: Promise<{ id: string }>;
  searchParams: Promise<{ date?: string; memberId?: string; workMode?: string }>;
}) {
  const { id } = await params;
  const query = await searchParams;
  const { ctx } = await requirePagePermission("attendance.read");
  if (!ctx || ctx.tenantId !== id) redirect("/workspaces?error=forbidden");
  const date = query.date || dateKeyAtTimeZone();
  const [records, members, daySummary] = await Promise.all([
    listAttendanceRecords({
      ctx,
      workspaceId: id,
      date,
      memberId: query.memberId || undefined,
      workMode: query.workMode || undefined,
      limit: 500,
    }),
    ctx.permissions.includes("member.read")
      ? listWorkspaceMembers({ ctx, workspaceId: id, limit: 100 })
      : Promise.resolve({ members: [] }),
    getAttendancePeriodSummary({ ctx, workspaceId: id, startDate: date, endDate: date }),
  ]);

  const groups = new Map<string, AttendanceDetailGroup>();
  for (const row of records) {
    const group =
      groups.get(row.memberId) ??
      ({
        memberId: row.memberId,
        memberName: row.memberName,
        memberEmail: row.memberEmail,
        divisionName: row.divisionName,
        checkIn: null,
        checkOut: null,
      } satisfies AttendanceDetailGroup);
    if (row.type === "CHECK_IN" && !group.checkIn) group.checkIn = row;
    if (row.type === "CHECK_OUT" && !group.checkOut) group.checkOut = row;
    groups.set(row.memberId, group);
  }
  const today = dateKeyAtTimeZone(new Date(), daySummary.timezone ?? "Asia/Jakarta");
  const summaries = new Map(daySummary.members.map((member) => [member.memberId, member]));
  const emailById = new Map(members.members.map((member) => [member.id, member.user.email]));
  const rows = (query.workMode
    ? [...groups.values()]
    : daySummary.members.map((member) => groups.get(member.memberId) ?? ({
        memberId: member.memberId,
        memberName: member.name,
        memberEmail: emailById.get(member.memberId) ?? "",
        divisionName: member.divisionName,
        checkIn: null,
        checkOut: null,
      } satisfies AttendanceDetailGroup)))
    .filter((row) => !query.memberId || row.memberId === query.memberId);
  const checkedIn = rows.filter((row) => row.checkIn !== null).length;
  const checkedOut = rows.filter((row) => row.checkOut !== null).length;

  return (
    <main className="page">
      <div className="page-head">
        <div>
          <p className="eyebrow">Kehadiran</p>
          <h1 className="page-title">Kehadiran harian</h1>
          <p className="page-subtitle">
            <span className="num">{checkedIn}</span> masuk ·{" "}
            <span className="num">{checkedOut}</span> pulang ·{" "}
            <span className="num">{rows.filter((row) => !row.checkIn && (summaries.get(row.memberId)?.absentDays ?? 0) > 0).length}</span> belum absen pada {date}.
          </p>
        </div>
        <div className="btn-row">
          <Link href={`/workspaces/${id}/attendance/notes`} className="btn btn--secondary">
            Rekap catatan
          </Link>
          <Link href={`/workspaces/${id}/attendance/summary`} className="btn btn--primary">
            Ringkasan periode
          </Link>
        </div>
      </div>

      <form method="get" className="toolbar">
        <label className="field">
          Tanggal
          <input type="date" name="date" defaultValue={date} className="mono" />
        </label>
        <label className="field">
          Mode kerja
          <select name="workMode" defaultValue={query.workMode ?? ""}>
            <option value="">Semua mode</option>
            <option value="WFO">WFO (kantor)</option>
            <option value="WFH">WFH (rumah)</option>
            <option value="WFC">WFC (cafe/remote)</option>
            <option value="OUT_OF_TOWN">Luar kota</option>
          </select>
        </label>
        {members.members.length > 0 ? (
          <label className="field">
            Karyawan
            <select name="memberId" defaultValue={query.memberId ?? ""}>
              <option value="">Semua karyawan</option>
              {members.members.map((member) => (
                <option key={member.id} value={member.id}>
                  {member.user.name}
                </option>
              ))}
            </select>
          </label>
        ) : null}
        <button type="submit" className="btn btn--primary">
          Tampilkan
        </button>
      </form>

      <div className="table-wrap">
        <div className="table-head">
          <div>
            <h2 className="section-title">Presensi karyawan</h2>
            <p className="section-note">
              Klik Lihat Detail untuk selfie masuk/pulang, GPS, peta, dan perangkat.
            </p>
          </div>
        </div>
        <div className="table-scroll">
          <table className="data">
            <thead>
              <tr>
                {["Karyawan", "Masuk", "Pulang", "Lokasi masuk", "Mode", "Status", "Aksi"].map(
                  (label) => (
                    <th key={label}>{label}</th>
                  ),
                )}
              </tr>
            </thead>
            <tbody>
              {rows.length === 0 ? (
                <tr>
                  <td colSpan={7} className="empty">
                    Belum ada presensi pada tanggal ini.
                  </td>
                </tr>
              ) : null}
              {rows.map((row) => {
                const primary = row.checkIn ?? row.checkOut;
                return (
                  <tr key={row.memberId}>
                    <td>
                      <span className="cell-title">{row.memberName}</span>
                      <span className="cell-sub">{row.divisionName ?? row.memberEmail}</span>
                    </td>
                    <td className="mono nowrap">
                      {row.checkIn ? (
                        <>
                          <span className="cell-title mono">
                            {time(row.checkIn.clientCapturedAt ?? row.checkIn.timestampServer, daySummary.timezone ?? "Asia/Jakarta")}
                          </span>
                          {row.checkIn.lateSeconds > 0 ? (
                            <span className="cell-sub">
                              <span
                                className="badge badge--yellow"
                                title={`Terlambat ${lateDuration(row.checkIn.lateSeconds)}`}
                              >
                                Telat {lateDuration(row.checkIn.lateSeconds)}
                              </span>
                            </span>
                          ) : null}
                        </>
                      ) : "—"}
                    </td>
                    <td className="mono nowrap">{row.checkOut ? time(row.checkOut.clientCapturedAt ?? row.checkOut.timestampServer, daySummary.timezone ?? "Asia/Jakarta") : "—"}</td>
                    <td>
                      <span className="cell-title">{primary?.officeName ?? "Tanpa kantor"}</span>
                      <span className="cell-sub mono">
                        {primary ? `${Math.round(primary.distanceMeters)} m` : "—"}
                      </span>
                    </td>
                    <td>
                      {primary ? (
                        <>
                          <span className={workModeBadgeClass(primary.workMode)}>
                            {workModeLabel(primary.workMode)}
                          </span>
                          {primary.locationNote ? (
                            <span className="cell-sub">{primary.locationNote}</span>
                          ) : null}
                        </>
                      ) : (
                        <span className="muted">—</span>
                      )}
                    </td>
                    <td>
                      <span
                        className={
                          primary?.approvalStatus === "APPROVED"
                            ? "badge badge--green"
                            : primary?.approvalStatus === "REJECTED"
                              ? "badge badge--red"
                              : primary ? "badge badge--yellow" : "badge badge--neutral"
                        }
                      >
                        {primary
                          ? primary.approvalStatus === "APPROVED"
                            ? "Disetujui"
                            : primary.approvalStatus === "REJECTED"
                              ? "Ditolak"
                              : "Menunggu"
                          : summaries.get(row.memberId)?.detailDates.sick.length
                            ? "Sakit"
                            : summaries.get(row.memberId)?.detailDates.markedAbsent.length
                              ? "Alpa"
                              : summaries.get(row.memberId)?.leaveDays
                            ? "Cuti"
                            : summaries.get(row.memberId)?.permitDays
                              ? "Izin"
                              : summaries.get(row.memberId)?.wfhDays
                                ? "WFH"
                                : summaries.get(row.memberId)?.wfcDays
                                  ? "WFC"
                                  : summaries.get(row.memberId)?.outOfTownDays
                                    ? "Luar kota"
                                    : summaries.get(row.memberId)?.absentDays
                                      ? date === today ? "Belum absen" : "Alpa"
                                      : "Libur"}
                      </span>
                    </td>
                    <td>
                      {primary ? <AttendanceDetail group={row} /> :
                        ctx.permissions.includes("correction.review") && summaries.get(row.memberId)?.absentDays ? (
                          <AttendanceStatusAction workspaceId={id} memberId={row.memberId} name={row.memberName} date={date}
                            marked={Boolean(summaries.get(row.memberId)?.detailDates.markedAbsent.length)} />
                        ) : "—"}
                    </td>
                  </tr>
                );
              })}
            </tbody>
          </table>
        </div>
      </div>
    </main>
  );
}
