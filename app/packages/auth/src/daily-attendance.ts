import { isUuid, withTenant, type TenantContext } from "@absensi/database";

import { getAttendancePeriodSummary } from "./attendance-period.js";
import {
  listAttendanceRecords,
  type AttendanceRecordSummary,
} from "./attendance-records.js";
import { HttpError } from "./http.js";
import { parseReportDay } from "./reports.js";
import { assertWorkspaceReadClaim } from "./workspaces.js";
import { zonedDateKey } from "./zoned-day.js";

export const DAILY_ATTENDANCE_STATUSES = [
  "PRESENT",
  "ABSENT",
  "LEAVE",
  "PERMISSION",
  "HOLIDAY",
] as const;

export type DailyAttendanceStatus = (typeof DAILY_ATTENDANCE_STATUSES)[number];
export type DailyAttendanceLeaveKind = "LEAVE" | "PERMIT" | "SICK" | null;

export type DailyAttendanceBreakdown = {
  present: number;
  absent: number;
  leave: number;
  permission: number;
  holiday: number;
  checkedOutCount: number;
};

export type DailyAttendanceMember = {
  memberId: string;
  memberName: string;
  memberEmail: string;
  divisionName: string | null;
  status: DailyAttendanceStatus;
  leaveKind: DailyAttendanceLeaveKind;
  remoteMode: "WFH" | "WFC" | null;
  markedAbsent: boolean;
  checkIn: AttendanceRecordSummary | null;
  checkOut: AttendanceRecordSummary | null;
};

export type DailyAttendanceOverview = {
  date: string;
  timezone: string;
  breakdown: DailyAttendanceBreakdown;
  members: DailyAttendanceMember[];
  attendance: AttendanceRecordSummary[];
};

export type DailyAttendanceInput = {
  ctx: TenantContext;
  workspaceId: string;
  date?: string | undefined;
  memberId?: string | undefined;
  workMode?: string | undefined;
  now?: Date | undefined;
};

type AttendanceGroup = {
  checkIn: AttendanceRecordSummary | null;
  checkOut: AttendanceRecordSummary | null;
};

/**
 * Ringkasan kehadiran satu hari untuk halaman Kehadiran harian dan API.
 * Status baris saling eksklusif: PRESENT, ABSENT, LEAVE, PERMISSION, HOLIDAY.
 * WFH/WFC yang disetujui tanpa check-in dihitung hadir (remoteMode terisi).
 */
export async function getDailyAttendanceOverview(
  input: DailyAttendanceInput,
): Promise<DailyAttendanceOverview> {
  assertWorkspaceReadClaim(input.ctx, input.workspaceId);
  if (input.memberId && !isUuid(input.memberId)) {
    throw new HttpError(400, "INVALID_MEMBER", "Parameter memberId tidak valid");
  }

  let dateKey: string;
  if (input.date) {
    parseReportDay(input.date, "date");
    dateKey = input.date;
  } else {
    const office = await withTenant(input.ctx, (db) =>
      db.officeLocation.findFirst({
        where: { isActive: true },
        orderBy: [{ createdAt: "asc" }, { id: "asc" }],
        select: { timezone: true },
      }),
    );
    dateKey = zonedDateKey(input.now ?? new Date(), office?.timezone ?? "UTC");
  }

  const [records, summary] = await Promise.all([
    listAttendanceRecords({
      ctx: input.ctx,
      workspaceId: input.workspaceId,
      date: dateKey,
      memberId: input.memberId || undefined,
      workMode: input.workMode || undefined,
      limit: 500,
    }),
    getAttendancePeriodSummary({
      ctx: input.ctx,
      workspaceId: input.workspaceId,
      startDate: dateKey,
      endDate: dateKey,
      memberId: input.memberId || undefined,
      now: input.now,
    }),
  ]);

  const groups = new Map<string, AttendanceGroup>();
  for (const row of records) {
    const group =
      groups.get(row.memberId) ?? { checkIn: null, checkOut: null };
    if (row.type === "CHECK_IN" && !group.checkIn) group.checkIn = row;
    if (row.type === "CHECK_OUT" && !group.checkOut) group.checkOut = row;
    groups.set(row.memberId, group);
  }

  const summaryByMember = new Map(
    summary.members.map((member) => [member.memberId, member]),
  );

  const members: DailyAttendanceMember[] = [];
  const seen = new Set<string>();

  if (input.workMode) {
    // Filter mode kerja berlaku pada baris presensi yang cocok saja.
    for (const [memberId, group] of groups) {
      const record = group.checkIn ?? group.checkOut;
      members.push({
        memberId,
        memberName: record?.memberName ?? "",
        memberEmail: record?.memberEmail ?? "",
        divisionName: record?.divisionName ?? null,
        status: "PRESENT",
        leaveKind: null,
        remoteMode: null,
        markedAbsent: false,
        checkIn: group.checkIn,
        checkOut: group.checkOut,
      });
      seen.add(memberId);
    }
  } else {
    for (const member of summary.members) {
      const group = groups.get(member.memberId);
      const hasAttendance = Boolean(group?.checkIn || group?.checkOut);
      let status: DailyAttendanceStatus = "HOLIDAY";
      let leaveKind: DailyAttendanceLeaveKind = null;
      let remoteMode: "WFH" | "WFC" | null = null;
      let markedAbsent = false;

      if (hasAttendance) {
        status = "PRESENT";
      } else if (member.leaveDays > 0) {
        status = "LEAVE";
        leaveKind = "LEAVE";
      } else if (member.permitDays > 0) {
        status = "PERMISSION";
        leaveKind = member.detailDates.sick.includes(dateKey) ? "SICK" : "PERMIT";
      } else if (member.absentDays > 0) {
        status = "ABSENT";
        markedAbsent = member.detailDates.markedAbsent.includes(dateKey);
      } else if (member.wfhDays > 0) {
        status = "PRESENT";
        remoteMode = "WFH";
      } else if (member.wfcDays > 0) {
        status = "PRESENT";
        remoteMode = "WFC";
      }

      const record = group?.checkIn ?? group?.checkOut;
      members.push({
        memberId: member.memberId,
        memberName: member.name,
        memberEmail: record?.memberEmail ?? "",
        divisionName: member.divisionName ?? record?.divisionName ?? null,
        status,
        leaveKind,
        remoteMode,
        markedAbsent,
        checkIn: group?.checkIn ?? null,
        checkOut: group?.checkOut ?? null,
      });
      seen.add(member.memberId);
    }
    // Jaga agar presensi anggota di luar ringkasan tetap tampil.
    for (const [memberId, group] of groups) {
      if (seen.has(memberId)) continue;
      const record = group.checkIn ?? group.checkOut;
      members.push({
        memberId,
        memberName: record?.memberName ?? "",
        memberEmail: record?.memberEmail ?? "",
        divisionName: record?.divisionName ?? null,
        status: "PRESENT",
        leaveKind: null,
        remoteMode: null,
        markedAbsent: false,
        checkIn: group.checkIn,
        checkOut: group.checkOut,
      });
    }
  }

  const breakdown: DailyAttendanceBreakdown = {
    present: 0,
    absent: 0,
    leave: 0,
    permission: 0,
    holiday: 0,
    checkedOutCount: 0,
  };
  for (const member of members) {
    if (member.status === "PRESENT") breakdown.present += 1;
    else if (member.status === "ABSENT") breakdown.absent += 1;
    else if (member.status === "LEAVE") breakdown.leave += 1;
    else if (member.status === "PERMISSION") breakdown.permission += 1;
    else breakdown.holiday += 1;
    if (member.checkOut) breakdown.checkedOutCount += 1;
  }

  return {
    date: dateKey,
    timezone: summary.timezone ?? "Asia/Jakarta",
    breakdown,
    members,
    attendance: records,
  };
}
