import { withTenant, type TenantContext } from "@absensi/database";

import { getAttendancePeriodSummary } from "./attendance-period.js";
import { HttpError } from "./http.js";
import { lateToleranceMinutes, zonedMinutes } from "./reports.js";
import {
  createWorkPatternRuleIndex,
  isScheduledWorkday,
  lateMinutesForWorkPattern,
  timeToMinutes,
  workPatternRuleFor,
  type WorkPatternRule,
} from "./work-pattern-schedule.js";
import { assertWorkspaceReadClaim } from "./workspaces.js";
import { addDaysToDayKey, dayKeyToDate, zonedDateKey } from "./zoned-day.js";

export const ANALYTICS_RANGES = ["today", "7d", "30d", "month"] as const;
export type AnalyticsRange = (typeof ANALYTICS_RANGES)[number];

export type AnalyticsTrendDay = {
  date: string;
  /** Hadir tepat waktu (tidak terlambat). */
  hadir: number;
  /** Hadir tetapi terlambat. */
  terlambat: number;
  /** Cuti, izin/sakit, atau WFH/WFC yang disetujui tanpa check-in. */
  izinCuti: number;
  /** Alpa / tidak hadir pada hari terjadwal. */
  alpa: number;
};

export type AnalyticsHourBucket = { hour: number; count: number };

export type AnalyticsDivisionRow = {
  divisionName: string;
  memberCount: number;
  presentDays: number;
  onTimeDays: number;
  lateMinutes: number;
  absentDays: number;
  leaveDays: number;
  remoteDays: number;
};

export type AnalyticsDashboard = {
  range: AnalyticsRange;
  startDate: string;
  endDate: string;
  timezone: string;
  totalMembers: number;
  scheduledDays: number;
  totalCheckIns: number;
  presentDays: number;
  attendanceRate: number;
  lateCount: number;
  lateMinutes: number;
  averageLateMinutes: number;
  absentDays: number;
  leaveDays: number;
  permitDays: number;
  wfhDays: number;
  wfcDays: number;
  anomaly: {
    delayedOfflineSync: number;
    clientTimestampFuture: number;
    suspiciousTotal: number;
    flaggedSync: number;
  };
  trend: AnalyticsTrendDay[];
  hours: AnalyticsHourBucket[];
  divisions: AnalyticsDivisionRow[];
};

function assertRange(value: string): AnalyticsRange {
  if (!(ANALYTICS_RANGES as readonly string[]).includes(value)) {
    throw new HttpError(400, "INVALID_RANGE", "Filter periode tidak valid");
  }
  return value as AnalyticsRange;
}

function dayKey(value: Date): string {
  return value.toISOString().slice(0, 10);
}

function resolveRange(
  range: AnalyticsRange,
  todayKey: string,
): { startDate: string; endDate: string } {
  switch (range) {
    case "today":
      return { startDate: todayKey, endDate: todayKey };
    case "month":
      return { startDate: `${todayKey.slice(0, 7)}-01`, endDate: todayKey };
    case "30d":
      return { startDate: addDaysToDayKey(todayKey, -29), endDate: todayKey };
    case "7d":
    default:
      return { startDate: addDaysToDayKey(todayKey, -6), endDate: todayKey };
  }
}

function addDateKeys(
  target: Set<string>,
  start: Date,
  end: Date,
  from: Date,
  to: Date,
): void {
  const first = start.getTime() < from.getTime() ? from : start;
  const last = end.getTime() > to.getTime() ? to : end;
  for (
    let cursor = first;
    cursor.getTime() <= last.getTime();
    cursor = new Date(cursor.getTime() + 86_400_000)
  ) {
    target.add(dayKey(cursor));
  }
}

function parseMetadata(metadata: unknown): Record<string, unknown> | null {
  let value = metadata;
  if (typeof value === "string") {
    try {
      value = JSON.parse(value) as unknown;
    } catch {
      return null;
    }
  }
  if (!value || typeof value !== "object" || Array.isArray(value)) return null;
  return value as Record<string, unknown>;
}

function lateMinutes(
  checkIn: Date,
  rule: WorkPatternRule | null,
  office: { timezone: string; workStart: string } | null,
): number {
  if (rule) return lateMinutesForWorkPattern(checkIn, rule, rule.timezone);
  if (!office) return 0;
  return Math.max(
    0,
    zonedMinutes(checkIn, office.timezone) -
      timeToMinutes(office.workStart) -
      lateToleranceMinutes(),
  );
}

/**
 * Ringkasan analitik kehadiran untuk dashboard. Semua waktu kejadian memakai
 * `clientCapturedAt ?? timestampServer` agar konsisten dengan absensi offline
 * dan shift malam. Rentang dibatasi preset aman (maks. 31 hari) dan tenant
 * selalu berasal dari ctx.
 */
export async function getAnalyticsDashboard(input: {
  ctx: TenantContext;
  workspaceId: string;
  range?: string | undefined;
  now?: Date | undefined;
}): Promise<AnalyticsDashboard> {
  if (
    !input.ctx.permissions.includes("attendance.read") &&
    !input.ctx.permissions.includes("member.manage")
  ) {
    throw new HttpError(403, "FORBIDDEN", "Permission tidak mencukupi");
  }
  assertWorkspaceReadClaim(input.ctx, input.workspaceId);
  const range = assertRange(input.range ?? "7d");
  const now = input.now ?? new Date();

  const office = await withTenant(input.ctx, (db) =>
    db.officeLocation.findFirst({
      where: { isActive: true },
      orderBy: [{ createdAt: "asc" }, { id: "asc" }],
      select: { timezone: true, workStart: true },
    }),
  );
  const timezone = office?.timezone ?? "UTC";
  const { startDate, endDate } = resolveRange(range, zonedDateKey(now, timezone));
  const rangeStart = dayKeyToDate(startDate);
  const rangeEnd = dayKeyToDate(endDate);
  const rangeEndExclusive = dayKeyToDate(addDaysToDayKey(endDate, 1));

  const [period, detail] = await Promise.all([
    getAttendancePeriodSummary({
      ctx: input.ctx,
      workspaceId: input.workspaceId,
      startDate,
      endDate,
      now,
    }),
    withTenant(input.ctx, async (db) => {
      const [logs, holidays, patternAssignments, leaves, remote, permits] =
        await Promise.all([
          db.attendanceLog.findMany({
            where: {
              workDate: { gte: rangeStart, lt: rangeEndExclusive },
              type: { in: ["CHECK_IN", "CHECK_OUT"] },
            },
            orderBy: [{ timestampServer: "asc" }, { id: "asc" }],
            select: {
              id: true,
              memberId: true,
              type: true,
              workDate: true,
              timestampServer: true,
              clientCapturedAt: true,
              isSuspicious: true,
            },
          }),
          db.workspaceHoliday.findMany({
            where: { date: { gte: rangeStart, lt: rangeEndExclusive } },
            select: { date: true },
          }),
          db.workPatternAssignment.findMany({
            include: { workPattern: { include: { days: true } } },
          }),
          db.leaveRequest.findMany({
            where: {
              status: "APPROVED",
              startDate: { lte: rangeEnd },
              endDate: { gte: rangeStart },
            },
            select: { memberId: true, startDate: true, endDate: true },
          }),
          db.wfhRequest.findMany({
            where: {
              status: "APPROVED",
              date: { gte: rangeStart, lt: rangeEndExclusive },
            },
            select: { memberId: true, date: true, workMode: true },
          }),
          db.workPermit.findMany({
            where: {
              status: "APPROVED",
              startDate: { lte: rangeEnd },
              endDate: { gte: rangeStart },
            },
            select: { memberId: true, startDate: true, endDate: true },
          }),
        ]);
      const suspiciousIds = logs
        .filter((log) => log.isSuspicious)
        .map((log) => log.id);
      const auditRows =
        suspiciousIds.length === 0
          ? []
          : await db.auditLog.findMany({
              where: {
                resourceId: { in: suspiciousIds },
                action: { in: ["attendance.check_in", "attendance.check_out"] },
              },
              select: { resourceId: true, metadata: true },
            });
      return {
        logs,
        holidays,
        patternAssignments,
        leaves,
        remote,
        permits,
        suspiciousIds,
        auditRows,
      };
    }),
  ]);

  const patternIndex = createWorkPatternRuleIndex(detail.patternAssignments);
  const holidayDates = new Set(detail.holidays.map((row) => dayKey(row.date)));

  const leaveByMember = new Map<string, Set<string>>();
  for (const row of detail.leaves) {
    const keys = leaveByMember.get(row.memberId) ?? new Set<string>();
    addDateKeys(keys, row.startDate, row.endDate, rangeStart, rangeEnd);
    leaveByMember.set(row.memberId, keys);
  }
  const permitByMember = new Map<string, Set<string>>();
  for (const row of detail.permits) {
    const keys = permitByMember.get(row.memberId) ?? new Set<string>();
    addDateKeys(keys, row.startDate, row.endDate, rangeStart, rangeEnd);
    permitByMember.set(row.memberId, keys);
  }
  const remoteByMember = new Map<string, Map<string, string>>();
  for (const row of detail.remote) {
    const days = remoteByMember.get(row.memberId) ?? new Map<string, string>();
    days.set(dayKey(row.date), row.workMode === "WFC" ? "WFC" : "WFH");
    remoteByMember.set(row.memberId, days);
  }

  const firstCheckIn = new Map<string, Date>();
  const hourCounts = new Array<number>(24).fill(0);
  let totalCheckIns = 0;
  for (const log of detail.logs) {
    if (log.type !== "CHECK_IN") continue;
    totalCheckIns += 1;
    const at = log.clientCapturedAt ?? log.timestampServer;
    const key = `${log.memberId}:${dayKey(log.workDate)}`;
    const existing = firstCheckIn.get(key);
    if (!existing || at.getTime() < existing.getTime()) firstCheckIn.set(key, at);
    const hour = Math.floor(zonedMinutes(at, timezone) / 60) % 24;
    hourCounts[hour] = (hourCounts[hour] ?? 0) + 1;
  }

  const dates: string[] = [];
  for (
    let cursor = startDate;
    cursor <= endDate;
    cursor = addDaysToDayKey(cursor, 1)
  ) {
    dates.push(cursor);
  }
  const trend: AnalyticsTrendDay[] = dates.map((date) => ({
    date,
    hadir: 0,
    terlambat: 0,
    izinCuti: 0,
    alpa: 0,
  }));
  const trendByDate = new Map(trend.map((day) => [day.date, day]));

  let lateCount = 0;
  let lateMinutesTotal = 0;
  for (const date of dates) {
    const dateValue = dayKeyToDate(date);
    const weekday = dateValue.getUTCDay();
    const dayRow = trendByDate.get(date);
    if (!dayRow) continue;
    for (const member of period.members) {
      const key = `${member.memberId}:${date}`;
      const checkIn = firstCheckIn.get(key);
      const rule = workPatternRuleFor(patternIndex, member.memberId, dateValue);
      if (checkIn) {
        const late = lateMinutes(checkIn, rule, office);
        if (late > 0) {
          dayRow.terlambat += 1;
          lateCount += 1;
          lateMinutesTotal += late;
        } else {
          dayRow.hadir += 1;
        }
        continue;
      }
      if (!isScheduledWorkday(rule, weekday) || holidayDates.has(date)) continue;
      const hasLeave = leaveByMember.get(member.memberId)?.has(date) === true;
      const hasPermit = permitByMember.get(member.memberId)?.has(date) === true;
      const hasRemote = remoteByMember.get(member.memberId)?.has(date) === true;
      if (hasLeave || hasPermit || hasRemote) dayRow.izinCuti += 1;
      else dayRow.alpa += 1;
    }
  }

  const delayedIds = new Set<string>();
  const futureIds = new Set<string>();
  for (const row of detail.auditRows) {
    const meta = parseMetadata(row.metadata);
    if (!meta || !Array.isArray(meta.suspicious_reasons)) continue;
    const reasons = meta.suspicious_reasons.filter(
      (reason): reason is string => typeof reason === "string",
    );
    if (!row.resourceId) continue;
    if (reasons.includes("delayed_offline_sync")) delayedIds.add(row.resourceId);
    if (reasons.includes("client_timestamp_future")) futureIds.add(row.resourceId);
  }
  const flaggedSync = new Set([...delayedIds, ...futureIds]).size;

  const scheduledDays = period.members.reduce(
    (total, member) => total + member.scheduledDays,
    0,
  );
  const presentDays = period.totals.presentDays;
  const attendanceRate =
    scheduledDays > 0
      ? Math.min(100, Math.round((presentDays / scheduledDays) * 100))
      : 0;
  const averageLateMinutes =
    lateCount > 0 ? Math.round(lateMinutesTotal / lateCount) : 0;

  const divisionMap = new Map<string, AnalyticsDivisionRow>();
  for (const member of period.members) {
    const divisionName = member.divisionName ?? "Tanpa divisi";
    const row =
      divisionMap.get(divisionName) ?? {
        divisionName,
        memberCount: 0,
        presentDays: 0,
        onTimeDays: 0,
        lateMinutes: 0,
        absentDays: 0,
        leaveDays: 0,
        remoteDays: 0,
      };
    row.memberCount += 1;
    row.presentDays += member.presentDays;
    row.onTimeDays += member.onTimeDays;
    row.lateMinutes += member.lateMinutes;
    row.absentDays += member.absentDays;
    row.leaveDays += member.leaveDays + member.permitDays;
    row.remoteDays += member.wfhDays + member.wfcDays;
    divisionMap.set(divisionName, row);
  }
  const divisions = [...divisionMap.values()].sort(
    (left, right) =>
      right.presentDays - left.presentDays ||
      left.divisionName.localeCompare(right.divisionName),
  );

  return {
    range,
    startDate,
    endDate,
    timezone,
    totalMembers: period.members.length,
    scheduledDays,
    totalCheckIns,
    presentDays,
    attendanceRate,
    lateCount,
    lateMinutes: lateMinutesTotal,
    averageLateMinutes,
    absentDays: period.totals.absentDays,
    leaveDays: period.totals.leaveDays,
    permitDays: period.totals.permitDays,
    wfhDays: period.totals.wfhDays,
    wfcDays: period.totals.wfcDays,
    anomaly: {
      delayedOfflineSync: delayedIds.size,
      clientTimestampFuture: futureIds.size,
      suspiciousTotal: detail.suspiciousIds.length,
      flaggedSync,
    },
    trend,
    hours: hourCounts.map((count, hour) => ({ hour, count })),
    divisions,
  };
}
