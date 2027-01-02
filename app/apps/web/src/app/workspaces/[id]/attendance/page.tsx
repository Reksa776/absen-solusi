import Link from "next/link";
import { redirect } from "next/navigation";

import {
  DAILY_ATTENDANCE_STATUSES,
  getDailyAttendanceOverview,
  listWorkspaceMembers,
  type DailyAttendanceMember,
  type DailyAttendanceStatus,
} from "@absensi/auth";

import {
  workModeBadgeClass,
  workModeLabel,
} from "@/components/work-plan-panel";
import { requirePagePermission } from "@/lib/page-auth";
import { dateKeyAtTimeZone } from "@/lib/time-zone";
import { AttendanceDetail } from "./attendance-detail";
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

function approvalLabel(value: string): string {
  if (value === "APPROVED") return "Disetujui";
  if (value === "REJECTED") return "Ditolak";
  return "Menunggu";
}

function statusBadge(row: DailyAttendanceMember, date: string, today: string) {
  if (row.status === "PRESENT") {
    if (!row.checkIn && row.remoteMode) {
      return (
        <span className={row.remoteMode === "WFH" ? "badge badge--green" : "badge badge--yellow"}>
          {row.remoteMode}
        </span>
      );
    }
    if (row.checkIn && row.checkIn.lateSeconds > 0) {
      return <span className="badge badge--yellow">Terlambat</span>;
    }
    return <span className="badge badge--green">Hadir</span>;
  }
  if (row.status === "LEAVE") {
    return <span className="badge badge--blue">Cuti</span>;
  }
  if (row.status === "PERMISSION") {
    return (
      <span className="badge badge--violet">
        {row.leaveKind === "SICK" ? "Sakit" : "Izin"}
      </span>
    );
  }
  if (row.status === "ABSENT") {
    if (row.markedAbsent) return <span className="badge badge--red">Alpa</span>;
    return (
      <span className={date === today ? "badge badge--yellow" : "badge badge--red"}>
        {date === today ? "Belum absen" : "Tidak Masuk"}
      </span>
    );
  }
  return <span className="badge badge--neutral">Libur</span>;
}

export default async function DailyAttendancePage({
  params,
  searchParams,
}: {
  params: Promise<{ id: string }>;
  searchParams: Promise<{
    date?: string;
    memberId?: string;
    workMode?: string;
    status?: string;
  }>;
}) {
  const { id } = await params;
  const query = await searchParams;
  const { ctx } = await requirePagePermission("attendance.read");
  if (!ctx || ctx.tenantId !== id) redirect("/workspaces?error=forbidden");
  const requestedDate = query.date || dateKeyAtTimeZone();
  const [overview, members] = await Promise.all([
    getDailyAttendanceOverview({
      ctx,
      workspaceId: id,
      date: requestedDate,
      memberId: query.memberId || undefined,
      workMode: query.workMode || undefined,
    }),
    ctx.permissions.includes("member.read")
      ? listWorkspaceMembers({ ctx, workspaceId: id, limit: 100 })
      : Promise.resolve({ members: [] }),
  ]);

  const timeZone = overview.timezone;
  const today = dateKeyAtTimeZone(new Date(), timeZone);
  const requestedStatus = (query.status ?? "").trim().toUpperCase();
  const activeStatus = (DAILY_ATTENDANCE_STATUSES as readonly string[]).includes(
    requestedStatus,
  )
    ? (requestedStatus as DailyAttendanceStatus)
    : "";
  const emailById = new Map(
    members.members.map((member) => [member.id, member.user.email]),
  );
  const rows = overview.members.map((row) => ({
    ...row,
    memberEmail: row.memberEmail || emailById.get(row.memberId) || "",
  }));
  const visibleRows = activeStatus
    ? rows.filter((row) => row.status === activeStatus)
    : rows;
  const { breakdown } = overview;
  const tabs: { key: DailyAttendanceStatus | ""; label: string; count: number }[] = [
    { key: "", label: "Semua", count: rows.length },
    { key: "PRESENT", label: "Hadir", count: breakdown.present },
    { key: "ABSENT", label: "Tidak Masuk / Belum Absen", count: breakdown.absent },
    { key: "LEAVE", label: "Cuti", count: breakdown.leave },
    { key: "PERMISSION", label: "Izin", count: breakdown.permission },
    { key: "HOLIDAY", label: "Libur", count: breakdown.holiday },
  ];

  function statusHref(status: DailyAttendanceStatus | "") {
    const params = new URLSearchParams();
    params.set("date", overview.date);
    if (query.workMode) params.set("workMode", query.workMode);
    if (query.memberId) params.set("memberId", query.memberId);
    if (status) params.set("status", status);
    return `?${params.toString()}`;
  }

  return (
    <main className="page">
      <div className="page-head">
        <div>
          <p className="eyebrow">Kehadiran</p>
          <h1 className="page-title">Kehadiran harian</h1>
          <p className="page-subtitle">
            <span className="num">{breakdown.present}</span> hadir ·{" "}
            <span className="num">{breakdown.checkedOutCount}</span> pulang ·{" "}
            <span className="num">{breakdown.absent}</span> tidak masuk ·{" "}
            <span className="num">{breakdown.leave}</span> cuti ·{" "}
            <span className="num">{breakdown.permission}</span> izin ·{" "}
            <span className="num">{breakdown.holiday}</span> libur pada {overview.date}.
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
          <input type="date" name="date" defaultValue={overview.date} className="mono" />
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
        {activeStatus ? <input type="hidden" name="status" value={activeStatus} /> : null}
        <button type="submit" className="btn btn--primary">
          Tampilkan
        </button>
      </form>

      <nav className="quick-tabs" aria-label="Filter status kehadiran">
        {tabs.map((tab) => (
          <Link
            key={tab.key || "ALL"}
            href={statusHref(tab.key)}
            className={`quick-tab${activeStatus === tab.key ? " quick-tab--active" : ""}`}
            aria-current={activeStatus === tab.key ? "page" : undefined}
          >
            <span>{tab.label}</span>
            <span className="quick-tab-count num">{tab.count}</span>
          </Link>
        ))}
      </nav>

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
                {["Karyawan", "Masuk", "Keluar", "Status", "Aksi"].map((label) => (
                  <th key={label}>{label}</th>
                ))}
              </tr>
            </thead>
            <tbody>
              {visibleRows.length === 0 ? (
                <tr>
                  <td colSpan={5} className="empty">
                    Belum ada presensi pada tanggal ini.
                  </td>
                </tr>
              ) : null}
              {visibleRows.map((row) => {
                const checkIn = row.checkIn;
                const checkOut = row.checkOut;
                const approvalRecord = checkIn ?? checkOut;
                return (
                  <tr key={row.memberId}>
                    <td>
                      <span className="cell-title">{row.memberName}</span>
                      <span className="cell-sub">{row.divisionName ?? row.memberEmail}</span>
                    </td>
                    <td className="att-cell">
                      {checkIn ? (
                        <>
                          <div className="att-time-row">
                            <span className="att-time">
                              {time(
                                checkIn.clientCapturedAt ?? checkIn.timestampServer,
                                timeZone,
                              )}
                            </span>
                            {checkIn.lateSeconds > 0 ? (
                              <span
                                className="badge badge--yellow"
                                title={`Terlambat ${lateDuration(checkIn.lateSeconds)}`}
                              >
                                Telat {lateDuration(checkIn.lateSeconds)}
                              </span>
                            ) : null}
                          </div>
                          <div className="att-badges">
                            <span className={workModeBadgeClass(checkIn.workMode)}>
                              {workModeLabel(checkIn.workMode)}
                            </span>
                          </div>
                          <div className="att-meta">
                            <span className="att-meta-label">Lokasi masuk</span>
                            <span className="att-meta-value">
                              {checkIn.officeName ?? "Tanpa kantor"} ·{" "}
                              {Math.round(checkIn.distanceMeters)} m
                            </span>
                            {checkIn.locationNote ? (
                              <span className="att-meta-note">{checkIn.locationNote}</span>
                            ) : null}
                          </div>
                        </>
                      ) : (
                        <span className="muted">—</span>
                      )}
                    </td>
                    <td className="att-cell">
                      {checkOut ? (
                        <>
                          <div className="att-time-row">
                            <span className="att-time">
                              {time(
                                checkOut.clientCapturedAt ?? checkOut.timestampServer,
                                timeZone,
                              )}
                            </span>
                          </div>
                          <div className="att-badges">
                            <span className={workModeBadgeClass(checkOut.workMode)}>
                              {workModeLabel(checkOut.workMode)}
                            </span>
                          </div>
                          <div className="att-meta">
                            <span className="att-meta-label">Lokasi keluar</span>
                            <span className="att-meta-value">
                              {checkOut.officeName ?? "Tanpa kantor"} ·{" "}
                              {Math.round(checkOut.distanceMeters)} m
                            </span>
                            {checkOut.locationNote ? (
                              <span className="att-meta-note">{checkOut.locationNote}</span>
                            ) : null}
                          </div>
                        </>
                      ) : checkIn ? (
                        <span className="badge badge--neutral">Belum keluar</span>
                      ) : (
                        <span className="muted">—</span>
                      )}
                    </td>
                    <td className="att-cell">
                      <div className="att-badges">{statusBadge(row, overview.date, today)}</div>
                      {row.status === "PRESENT" && approvalRecord ? (
                        <span className="cell-sub">
                          Persetujuan: {approvalLabel(approvalRecord.approvalStatus)}
                        </span>
                      ) : null}
                      {row.status === "PRESENT" && !checkIn && row.remoteMode ? (
                        <span className="cell-sub">Izin kerja disetujui</span>
                      ) : null}
                    </td>
                    <td>
                      {checkIn || checkOut ? (
                        <AttendanceDetail
                          group={{
                            memberId: row.memberId,
                            memberName: row.memberName,
                            memberEmail: row.memberEmail,
                            divisionName: row.divisionName,
                            checkIn,
                            checkOut,
                          }}
                        />
                      ) : ctx.permissions.includes("correction.review") &&
                        row.status === "ABSENT" ? (
                        <AttendanceStatusAction
                          workspaceId={id}
                          memberId={row.memberId}
                          name={row.memberName}
                          date={overview.date}
                          marked={row.markedAbsent}
                        />
                      ) : (
                        "—"
                      )}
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
