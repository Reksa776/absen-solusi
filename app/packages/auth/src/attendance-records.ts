import {
  isUuid,
  withTenant,
  writeAudit,
  type Prisma,
  type TenantContext,
} from "@absensi/database";
import { ADMIN_ROLE_KEYS } from "@absensi/permissions";

import { csvDocument, csvRow } from "./csv.js";
import { HttpError } from "./http.js";
import { createInAppNotification } from "./inbox.js";
import { reviewOutOfTownAttendance } from "./attendance-review.js";
import { assertWorkspaceReadClaim } from "./workspaces.js";
import {
  createWorkPatternRuleIndex,
  isOvernightPattern,
  isScheduledWorkday,
  timeToMinutes,
  workPatternRuleFor,
  zonedMinutesOfDay,
} from "./work-pattern-schedule.js";

const DAY_PATTERN = /^\d{4}-\d{2}-\d{2}$/;
const RECORD_TYPES = ["CHECK_IN", "CHECK_OUT"] as const;
const APPROVAL_STATUSES = ["PENDING", "APPROVED", "REJECTED"] as const;
const WORK_MODE_FILTERS = ["OFFICE", "WFO", "WFH", "WFC", "OUT_OF_TOWN"] as const;

export type AttendanceRecordSummary = {
  id: string;
  memberId: string;
  memberName: string;
  memberEmail: string;
  divisionName: string | null;
  type: string;
  workDate: string;
  timestampServer: string;
  serverReceivedAt: string;
  clientCapturedAt: string | null;
  latitude: number;
  longitude: number;
  accuracyMeters: number;
  distanceMeters: number;
  officeName: string | null;
  workMode: string;
  locationNote: string | null;
  workPlan: {
    id: string;
    workMode: string;
    locationNote: string | null;
    planAttachmentUrl: string | null;
    summaryNote: string | null;
    items: {
      id: string;
      title: string;
      isCompleted: boolean;
      completedAt: string | null;
      sortOrder: number;
    }[];
    completedCount: number;
    totalCount: number;
  } | null;
  outOfRadius: boolean;
  outOfTownReason: string | null;
  approvalStatus: string;
  isSuspicious: boolean;
  isCorrection: boolean;
  photoUrl: string;
  notes: string | null;
  faceVerified: boolean;
  deviceInfo: string | null;
  userAgent: string | null;
  rejectionReason: string | null;
  lateSeconds: number;
};

const RECORD_INCLUDE = {
  member: {
    include: {
      user: { select: { name: true, email: true } },
      division: { select: { name: true } },
    },
  },
  office: { select: { name: true, timezone: true, workStart: true } },
  workPlan: {
    include: {
      items: { orderBy: [{ sortOrder: "asc" }, { createdAt: "asc" }] },
    },
  },
} satisfies Prisma.AttendanceLogInclude;

function assertRead(ctx: TenantContext): void {
  if (!ctx.permissions.includes("attendance.read") && !ctx.permissions.includes("member.manage")) {
    throw new HttpError(403, "FORBIDDEN", "Permission tidak mencukupi");
  }
}

function assertReview(ctx: TenantContext): void {
  if (!ctx.permissions.includes("correction.review")) {
    throw new HttpError(403, "FORBIDDEN", "Permission tidak mencukupi");
  }
}

function day(value: unknown, field: string): Date | undefined {
  if (value === undefined || value === null || value === "") return undefined;
  if (typeof value !== "string" || !DAY_PATTERN.test(value)) {
    throw new HttpError(400, "INVALID_DATE", `${field} harus berformat YYYY-MM-DD`);
  }
  const parsed = new Date(`${value}T00:00:00.000Z`);
  if (Number.isNaN(parsed.getTime())) {
    throw new HttpError(400, "INVALID_DATE", `${field} tidak valid`);
  }
  return parsed;
}

function filterValue<T extends readonly string[]>(
  value: string | undefined,
  allowed: T,
  field: string,
): string | undefined {
  if (!value) return undefined;
  const normalized = value.trim().toUpperCase();
  if (!allowed.includes(normalized)) {
    throw new HttpError(400, "INVALID_FILTER", `${field} tidak valid`);
  }
  return normalized;
}

type AttendanceRecordRow = Prisma.AttendanceLogGetPayload<{
  include: typeof RECORD_INCLUDE;
}>;

function toRecord(row: AttendanceRecordRow): AttendanceRecordSummary {
  return {
    id: row.id,
    memberId: row.memberId,
    memberName: row.member.user.name,
    memberEmail: row.member.user.email,
    divisionName: row.member.division?.name ?? null,
    type: row.type,
    workDate: row.workDate.toISOString().slice(0, 10),
    timestampServer: row.timestampServer.toISOString(),
    serverReceivedAt: row.timestampServer.toISOString(),
    clientCapturedAt: row.clientCapturedAt?.toISOString() ?? null,
    latitude: row.latitude,
    longitude: row.longitude,
    accuracyMeters: row.accuracyMeters,
    distanceMeters: row.distanceMeters,
    officeName: row.office?.name ?? null,
    workMode: row.workMode,
    locationNote: row.locationNote,
    workPlan: row.workPlan
      ? {
          id: row.workPlan.id,
          workMode: row.workPlan.workMode,
          locationNote: row.workPlan.locationNote,
          planAttachmentUrl: row.workPlan.planAttachmentUrl,
          summaryNote: row.workPlan.summaryNote,
          items: row.workPlan.items.map((item) => ({
            id: item.id,
            title: item.title,
            isCompleted: item.isCompleted,
            completedAt: item.completedAt ? item.completedAt.toISOString() : null,
            sortOrder: item.sortOrder,
          })),
          completedCount: row.workPlan.items.filter((item) => item.isCompleted)
            .length,
          totalCount: row.workPlan.items.length,
        }
      : null,
    outOfRadius: row.outOfRadius,
    outOfTownReason: row.outOfTownReason,
    approvalStatus: row.approvalStatus,
    isSuspicious: row.isSuspicious,
    isCorrection: row.isCorrection,
    photoUrl: row.photoUrl,
    notes: row.notes,
    faceVerified: row.faceVerified,
    deviceInfo: row.deviceInfo,
    userAgent: row.userAgent,
    rejectionReason: row.rejectionReason,
    lateSeconds: 0,
  };
}

function zonedSecondsOfDay(date: Date, timeZone: string): number {
  const parts = new Intl.DateTimeFormat("en-GB", {
    timeZone,
    hourCycle: "h23",
    hour: "2-digit",
    minute: "2-digit",
    second: "2-digit",
  }).formatToParts(date);
  const hour = Number(parts.find((part) => part.type === "hour")?.value ?? "0");
  const minute = Number(parts.find((part) => part.type === "minute")?.value ?? "0");
  const second = Number(parts.find((part) => part.type === "second")?.value ?? "0");
  return hour * 3600 + minute * 60 + second;
}

type AttendanceRecordFilters = {
  ctx: TenantContext;
  workspaceId: string;
  date?: string | undefined;
  from?: string | undefined;
  to?: string | undefined;
  type?: string | undefined;
  approvalStatus?: string | undefined;
  workMode?: string | undefined;
  memberId?: string | undefined;
};

function recordWhere(input: AttendanceRecordFilters): Prisma.AttendanceLogWhereInput {
  assertRead(input.ctx);
  assertWorkspaceReadClaim(input.ctx, input.workspaceId);
  const date = day(input.date, "Tanggal");
  const from = day(input.from, "Dari tanggal");
  const to = day(input.to, "Sampai tanggal");
  const type = filterValue(input.type, RECORD_TYPES, "Tipe presensi");
  const approvalStatus = filterValue(input.approvalStatus, APPROVAL_STATUSES, "Status approval");
  const workModeFilter = filterValue(input.workMode, WORK_MODE_FILTERS, "Mode kerja");
  if (input.memberId && !isUuid(input.memberId)) {
    throw new HttpError(400, "INVALID_MEMBER", "Karyawan tidak valid");
  }
  return {
    member: { roles: { none: { role: { key: { in: [...ADMIN_ROLE_KEYS] } } } } },
    ...(date ? { workDate: date } : {}),
    ...(from || to
      ? {
          workDate: {
            ...(from ? { gte: from } : {}),
            ...(to ? { lte: to } : {}),
          },
        }
      : {}),
    ...(type ? { type } : {}),
    ...(approvalStatus ? { approvalStatus } : {}),
    ...(workModeFilter
      ? workModeFilter === "WFO"
        ? { workMode: "OFFICE" }
        : { workMode: workModeFilter }
      : {}),
    ...(input.memberId ? { memberId: input.memberId } : {}),
  };
}

export async function listAttendanceRecords(input: {
  ctx: TenantContext;
  workspaceId: string;
  date?: string | undefined;
  from?: string | undefined;
  to?: string | undefined;
  type?: string | undefined;
  approvalStatus?: string | undefined;
  workMode?: string | undefined;
  memberId?: string | undefined;
  limit?: number | undefined;
}): Promise<AttendanceRecordSummary[]> {
  const where = recordWhere(input);
  const limit = Math.min(Math.max(Number(input.limit ?? 200), 1), 500);
  const { rows, assignments, attendanceSetting } = await withTenant(input.ctx, async (db) => {
    const [attendanceRows, patternAssignments, setting] = await Promise.all([
      db.attendanceLog.findMany({
        where,
        include: RECORD_INCLUDE,
        orderBy: [{ timestampServer: "desc" }, { id: "desc" }],
        take: limit,
      }),
      db.workPatternAssignment.findMany({
        include: { workPattern: { include: { days: true } } },
      }),
      db.attendanceSetting.findFirst(),
    ]);
    return { rows: attendanceRows, assignments: patternAssignments, attendanceSetting: setting };
  });
  const patternIndex = createWorkPatternRuleIndex(
    assignments.map((assignment) => ({
      memberId: assignment.memberId,
      workPattern: assignment.workPattern,
    })),
  );
  return rows.map((row) => {
    const summary = toRecord(row);
    if (row.type !== "CHECK_IN") return summary;
    const eventTime = row.clientCapturedAt ?? row.timestampServer;
    const rule = workPatternRuleFor(patternIndex, row.memberId, row.workDate);
    const timezone = rule?.timezone ?? row.office?.timezone ?? "UTC";
    const isWorkday = rule
      ? rule.isWorkday
      : Boolean(row.office) && isScheduledWorkday(null, row.workDate.getUTCDay());
    if (!isWorkday) return summary;
    let lateSeconds = 0;
    if (rule) {
      let actualSeconds = zonedSecondsOfDay(eventTime, timezone);
      if (
        isOvernightPattern(rule.startTime, rule.endTime) &&
        actualSeconds < timeToMinutes(rule.endTime) * 60
      ) {
        actualSeconds += 24 * 60 * 60;
      }
      lateSeconds = Math.max(
        0,
        actualSeconds - (timeToMinutes(rule.startTime) + rule.lateToleranceMinutes) * 60,
      );
    } else if (row.office) {
      lateSeconds = Math.max(
        0,
        zonedMinutesOfDay(eventTime, timezone) * 60 +
          new Date(eventTime).getUTCSeconds() -
          (timeToMinutes(row.office.workStart) +
            (attendanceSetting?.defaultLateToleranceMinutes ?? 15)) *
            60,
      );
    }
    return { ...summary, lateSeconds };
  });
}

export function attendanceRecordsToCsv(rows: AttendanceRecordSummary[]): string {
  const header = [
    "work_date",
    "timestamp_server",
    "server_received_at",
    "client_captured_at",
    "member_name",
    "member_email",
    "division",
    "type",
    "work_mode",
    "latitude",
    "longitude",
    "accuracy_meters",
    "distance_meters",
    "office",
    "out_of_radius",
    "approval_status",
    "face_verified",
    "device",
    "notes",
    "photo_url",
  ].join(",");
  const lines = rows.map((row) =>
    csvRow([
      row.workDate,
      row.timestampServer,
      row.serverReceivedAt,
      row.clientCapturedAt,
      row.memberName,
      row.memberEmail,
      row.divisionName,
      row.type,
      row.workMode,
      row.latitude.toFixed(6),
      row.longitude.toFixed(6),
      row.accuracyMeters,
      row.distanceMeters,
      row.officeName,
      row.outOfRadius,
      row.approvalStatus,
      row.faceVerified,
      row.deviceInfo,
      row.notes,
      row.photoUrl,
    ]),
  );
  return csvDocument(header, lines);
}

/**
 * Export seluruh baris yang cocok filter tanpa batas 500 diam-diam. Data
 * dibaca per halaman skip agar lengkap dan audit `report.export` dicatat.
 */
export async function exportAttendanceRecordsCsv(input: AttendanceRecordFilters & {
  ip?: string | null;
  userAgent?: string | null;
}): Promise<{ filename: string; csv: string; rowCount: number }> {
  const where = recordWhere(input);
  const rows = await withTenant(input.ctx, async (db) => {
    const all: AttendanceRecordSummary[] = [];
    const pageSize = 500;
    for (;;) {
      const batch = await db.attendanceLog.findMany({
        where,
        include: RECORD_INCLUDE,
        orderBy: [{ timestampServer: "desc" }, { id: "desc" }],
        skip: all.length,
        take: pageSize,
      });
      all.push(...batch.map(toRecord));
      if (batch.length < pageSize) break;
    }
    return all;
  });
  const csv = attendanceRecordsToCsv(rows);
  const rowCount = rows.length;
  await withTenant(input.ctx, async (db) => {
    await writeAudit(
      {
        tenantId: input.ctx.tenantId,
        actorType: "USER",
        actorUserId: input.ctx.userId,
        actorMemberId: input.ctx.memberId,
        action: "report.export",
        resourceType: "report",
        resourceId: input.workspaceId,
        metadata: {
          report: "attendance_records",
          from: input.from ?? null,
          to: input.to ?? null,
          date: input.date ?? null,
          format: "csv",
          rowCount,
          resourceId: input.workspaceId,
        },
        ip: input.ip ?? null,
        userAgent: input.userAgent ?? null,
      },
      db as never,
    );
  });
  const stamp = new Date().toISOString().slice(0, 10);
  return { filename: `rekap-presensi-${stamp}.csv`, csv, rowCount };
}

export async function listAttendanceApprovals(input: {
  ctx: TenantContext;
  workspaceId: string;
}): Promise<AttendanceRecordSummary[]> {
  assertReview(input.ctx);
  assertWorkspaceReadClaim(input.ctx, input.workspaceId);
  const rows = await withTenant(input.ctx, (db) =>
    db.attendanceLog.findMany({
      where: { approvalStatus: "PENDING", workMode: { not: "OUT_OF_TOWN" } },
      include: RECORD_INCLUDE,
      orderBy: [{ timestampServer: "asc" }, { id: "asc" }],
      take: 200,
    }),
  );
  return rows.map(toRecord);
}

export async function reviewAttendanceRecord(input: {
  ctx: TenantContext;
  workspaceId: string;
  attendanceId: string;
  action: string;
  rejectionReason?: string | undefined;
  ip?: string | null;
  userAgent?: string | null;
  now?: Date;
}): Promise<AttendanceRecordSummary> {
  assertReview(input.ctx);
  assertWorkspaceReadClaim(input.ctx, input.workspaceId);
  if (!isUuid(input.attendanceId)) {
    throw new HttpError(404, "ATTENDANCE_NOT_FOUND", "Presensi tidak ditemukan");
  }
  const action = input.action.trim().toUpperCase();
  if (action !== "APPROVE" && action !== "REJECT") {
    throw new HttpError(400, "INVALID_ACTION", "Action harus APPROVE atau REJECT");
  }
  const reason = (input.rejectionReason ?? "").trim();
  if (action === "REJECT" && (reason.length < 5 || reason.length > 500)) {
    throw new HttpError(400, "INVALID_REJECTION_REASON", "Alasan penolakan 5-500 karakter");
  }
  const existing = await withTenant(input.ctx, (db) =>
    db.attendanceLog.findFirst({ where: { id: input.attendanceId } }),
  );
  if (!existing) {
    throw new HttpError(404, "ATTENDANCE_NOT_FOUND", "Presensi tidak ditemukan");
  }
  if (existing.approvalStatus !== "PENDING") {
    throw new HttpError(409, "ALREADY_REVIEWED", "Presensi sudah direview");
  }
  if (existing.workMode === "OUT_OF_TOWN") {
    const reviewed = await reviewOutOfTownAttendance({
      ctx: input.ctx,
      workspaceId: input.workspaceId,
      attendanceId: input.attendanceId,
      action,
      rejectionReason: reason,
      ip: input.ip ?? null,
      userAgent: input.userAgent ?? null,
      now: input.now ?? new Date(),
    });
    const row = await withTenant(input.ctx, (db) =>
      db.attendanceLog.findFirstOrThrow({
        where: { id: reviewed.id },
        include: RECORD_INCLUDE,
      }),
    );
    return toRecord(row);
  }

  const now = input.now ?? new Date();
  const row = await withTenant(input.ctx, (db) =>
    db.$transaction(async (tx) => {
      const updatedRows = await tx.attendanceLog.updateMany({
        where: {
          id: existing.id,
          tenantId: input.ctx.tenantId,
          approvalStatus: "PENDING",
        },
        data: {
          approvalStatus: action === "APPROVE" ? "APPROVED" : "REJECTED",
          reviewedByMemberId: input.ctx.memberId,
          reviewedAt: now,
          rejectionReason: action === "REJECT" ? reason : null,
        },
      });
      if (updatedRows.count !== 1) {
        throw new HttpError(409, "ALREADY_REVIEWED", "Presensi sudah direview");
      }
      const saved = await tx.attendanceLog.findFirstOrThrow({
        where: { id: existing.id },
        include: RECORD_INCLUDE,
      });
      await createInAppNotification(tx, {
        tenantId: input.ctx.tenantId,
        memberId: existing.memberId,
        type: action === "APPROVE" ? "ATTENDANCE_APPROVED" : "ATTENDANCE_REJECTED",
        title: action === "APPROVE" ? "Presensi disetujui" : "Presensi ditolak",
        body:
          action === "APPROVE"
            ? "Presensi Anda sudah diverifikasi atasan."
            : "Presensi Anda ditolak. Buka rekap presensi untuk melihat alasannya.",
        linkUrl: `/workspaces/${input.ctx.tenantId}/attendance/notes`,
      });
      await writeAudit(
        {
          tenantId: input.ctx.tenantId,
          actorType: "USER",
          actorUserId: input.ctx.userId,
          actorMemberId: input.ctx.memberId,
          action: action === "APPROVE" ? "attendance.approve" : "attendance.reject",
          resourceType: "attendance",
          resourceId: existing.id,
          metadata: {
            memberId: existing.memberId,
            workMode: existing.workMode,
            outOfRadius: existing.outOfRadius,
            ...(action === "REJECT" ? { reasonLength: reason.length } : {}),
          },
          ip: input.ip ?? null,
          userAgent: input.userAgent ?? null,
        },
        tx,
      );
      return saved;
    }),
  );
  return toRecord(row);
}
