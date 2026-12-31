import { createHash, randomUUID } from "node:crypto";
import { mkdir, unlink, writeFile } from "node:fs/promises";
import { join } from "node:path";

import {
  isUuid,
  withTenant,
  writeAudit,
  type Prisma,
  type TenantContext,
} from "@absensi/database";

import { assertApprovalActor, resolveApprovalStep } from "./approvals.js";
import { HttpError } from "./http.js";
import { createInAppNotification, notifyWorkspaceApprovers } from "./inbox.js";
import { logger } from "./logger.js";
import { sendPushNotificationToMember, sendPushNotificationToUser } from "./push-notifications.js";
import { assertWorkspaceReadClaim } from "./workspaces.js";
import {
  dayKeyDiff,
  dayKeyToDate,
  zonedDateKey,
  zonedStartOfDayUtc,
} from "./zoned-day.js";

export const REVISION_WINDOW_DAYS_DEFAULT = 7;
/** 0 berarti tanpa batas bulanan (validasi akhir lewat approval admin). */
export const REVISION_MONTHLY_LIMIT_DEFAULT = 0;
export const CORRECTION_REASON_MIN_LENGTH = 10;
export const CORRECTION_REASON_MAX_LENGTH = 1000;
export const MAX_PROOF_BYTES = 5 * 1024 * 1024;
export const CORRECTION_LIST_DEFAULT_LIMIT = 50;
export const CORRECTION_LIST_MAX_LIMIT = 100;
/** Bukti tidak pernah disajikan dari direktori publik; akses lewat API. */
export const PROOF_URL_PREFIX = "/uploads/proofs/";

export const CORRECTION_TYPES = ["CHECK_IN", "CHECK_OUT"] as const;
export const CORRECTION_STATUSES = ["PENDING", "APPROVED", "REJECTED"] as const;

export type CorrectionType = (typeof CORRECTION_TYPES)[number];
export type CorrectionStatus = (typeof CORRECTION_STATUSES)[number];

export type CorrectionProof = {
  bytes: Uint8Array;
  filename: string;
  contentType: string;
};

function positiveEnvInt(name: string, fallback: number): number {
  const parsed = Number(process.env[name] ?? "");
  return Number.isInteger(parsed) && parsed > 0 ? parsed : fallback;
}

function nonNegativeEnvInt(name: string, fallback: number): number {
  const raw = process.env[name];
  if (raw === undefined || raw.trim() === "") return fallback;
  const parsed = Number(raw);
  return Number.isInteger(parsed) && parsed >= 0 ? parsed : fallback;
}

/** Dibaca per request agar konfigurasi env dapat diubah tanpa restart modul. */
export function revisionWindowDays(): number {
  return positiveEnvInt("REVISION_WINDOW_DAYS", REVISION_WINDOW_DAYS_DEFAULT);
}

/**
 * Batas pengajuan per member per bulan. Nilai 0 berarti tidak terbatas;
 * pengajuan tetap melewati approval admin.
 */
export function revisionMonthlyLimit(): number {
  return nonNegativeEnvInt("REVISION_MONTHLY_LIMIT", REVISION_MONTHLY_LIMIT_DEFAULT);
}

/**
 * Bolehkan lebih dari satu revisi aktif (PENDING/APPROVED) untuk absensi
 * yang sama. Default true agar tidak memblokir pengajuan; set
 * ALLOW_MULTIPLE_ACTIVE_CORRECTIONS=false untuk mengaktifkan guard 409.
 */
export function allowMultipleActiveCorrections(): boolean {
  const raw = (process.env.ALLOW_MULTIPLE_ACTIVE_CORRECTIONS ?? "").trim().toLowerCase();
  if (["0", "false", "no", "off"].includes(raw)) return false;
  return true;
}

function addDaysToKey(dayKey: string, days: number): string {
  const date = new Date(`${dayKey}T00:00:00.000Z`);
  date.setUTCDate(date.getUTCDate() + days);
  return date.toISOString().slice(0, 10);
}

/** Rentang bulan berjalan dalam timezone member untuk hitungan kuota. */
function monthWindow(todayKey: string, timezone: string): { monthStart: Date; monthEnd: Date } {
  const [yearPart, monthPart] = todayKey.slice(0, 7).split("-").map(Number);
  const year = yearPart ?? 1970;
  const month = monthPart ?? 1;
  const monthStart = zonedStartOfDayUtc(
    `${year}-${String(month).padStart(2, "0")}-01`,
    timezone,
  );
  const nextMonthKey =
    month === 12
      ? `${year + 1}-01-01`
      : `${year}-${String(month + 1).padStart(2, "0")}-01`;
  return { monthStart, monthEnd: zonedStartOfDayUtc(nextMonthKey, timezone) };
}
function parseRequestedTimestamp(value: string | Date): Date {
  const date = value instanceof Date ? value : new Date(value);
  if (Number.isNaN(date.getTime())) {
    throw new HttpError(400, "INVALID_TIMESTAMP", "Timestamp revisi tidak valid");
  }
  return date;
}

async function memberTimezone(
  db: Pick<
    Prisma.TransactionClient,
    "officeLocation" | "workPatternAssignment" | "workspaceMember"
  >,
  memberId: string,
): Promise<string> {
  const [assignment, member] = await Promise.all([
    db.workPatternAssignment.findFirst({
      where: { memberId },
      include: { workPattern: { select: { timezone: true } } },
    }),
    db.workspaceMember.findFirst({
      where: { id: memberId },
      select: { officeLocationId: true },
    }),
  ]);
  let officeTimezone: string | null = null;
  if (member?.officeLocationId) {
    const office = await db.officeLocation.findFirst({
      where: { id: member.officeLocationId, isActive: true },
      select: { timezone: true },
    });
    officeTimezone = office?.timezone ?? null;
  }
  if (!officeTimezone) {
    const office = await db.officeLocation.findFirst({
      where: { isActive: true },
      orderBy: [{ createdAt: "asc" }, { id: "asc" }],
      select: { timezone: true },
    });
    officeTimezone = office?.timezone ?? null;
  }
  return assignment?.workPattern.timezone ?? officeTimezone ?? "Asia/Jakarta";
}

function normalizeReason(value: string): string {
  const reason = value.trim();
  if (reason.length < CORRECTION_REASON_MIN_LENGTH) {
    throw new HttpError(
      400,
      "ALASAN_TOO_SHORT",
      `Alasan revisi minimal ${CORRECTION_REASON_MIN_LENGTH} karakter`,
    );
  }
  if (reason.length > CORRECTION_REASON_MAX_LENGTH) {
    throw new HttpError(400, "ALASAN_TOO_LONG", "Alasan revisi terlalu panjang");
  }
  return reason;
}

function normalizeRequestType(value: string): CorrectionType {
  if ((CORRECTION_TYPES as readonly string[]).includes(value)) {
    return value as CorrectionType;
  }
  throw new HttpError(400, "INVALID_REQUEST_TYPE", "Tipe revisi harus CHECK_IN atau CHECK_OUT");
}

export function normalizeStatus(value: string | undefined | null): CorrectionStatus | undefined {
  const status = value?.trim();
  if (!status) return undefined;
  if ((CORRECTION_STATUSES as readonly string[]).includes(status)) {
    return status as CorrectionStatus;
  }
  throw new HttpError(400, "INVALID_STATUS", "Status revisi tidak valid");
}

function parseDay(value: string, label: string): Date {
  if (!/^\d{4}-\d{2}-\d{2}$/.test(value)) {
    throw new HttpError(400, "INVALID_DATE", `Parameter ${label} harus berformat YYYY-MM-DD`);
  }
  const date = new Date(`${value}T00:00:00.000Z`);
  if (Number.isNaN(date.getTime())) {
    throw new HttpError(400, "INVALID_DATE", `Parameter ${label} tidak valid`);
  }
  return date;
}

function timestampRange(from?: string | undefined, to?: string | undefined) {
  if (!from && !to) return undefined;
  const start = from ? parseDay(from, "from") : undefined;
  const end = to ? new Date(parseDay(to, "to").getTime() + 86_399_999) : undefined;
  if (start && end && start.getTime() > end.getTime()) {
    throw new HttpError(400, "INVALID_DATE_RANGE", "Rentang tanggal tidak valid");
  }
  return {
    ...(start ? { gte: start } : {}),
    ...(end ? { lte: end } : {}),
  };
}

/** Bukti tidak pernah disajikan dari direktori publik; akses lewat API. */
export function proofDirectory(env: NodeJS.ProcessEnv = process.env): string {
  return env.ATTENDANCE_PROOF_DIR ?? join(process.cwd(), "storage", "proofs");
}

function detectProofExtension(bytes: Uint8Array): string | null {
  if (bytes.length >= 3 && bytes[0] === 0xff && bytes[1] === 0xd8 && bytes[2] === 0xff) {
    return ".jpg";
  }
  if (
    bytes.length >= 8 &&
    bytes[0] === 0x89 &&
    bytes[1] === 0x50 &&
    bytes[2] === 0x4e &&
    bytes[3] === 0x47 &&
    bytes[4] === 0x0d &&
    bytes[5] === 0x0a &&
    bytes[6] === 0x1a &&
    bytes[7] === 0x0a
  ) {
    return ".png";
  }
  if (
    bytes.length >= 12 &&
    bytes[0] === 0x52 &&
    bytes[1] === 0x49 &&
    bytes[2] === 0x46 &&
    bytes[3] === 0x46 &&
    bytes[8] === 0x57 &&
    bytes[9] === 0x45 &&
    bytes[10] === 0x42 &&
    bytes[11] === 0x50
  ) {
    return ".webp";
  }
  if (
    bytes.length >= 5 &&
    bytes[0] === 0x25 &&
    bytes[1] === 0x50 &&
    bytes[2] === 0x44 &&
    bytes[3] === 0x46 &&
    bytes[4] === 0x2d
  ) {
    return ".pdf";
  }
  return null;
}

async function storeProof(proof: CorrectionProof): Promise<{ url: string; hash: string; path: string }> {
  if (proof.bytes.byteLength === 0 || proof.bytes.byteLength > MAX_PROOF_BYTES) {
    throw new HttpError(400, "INVALID_PROOF", "Bukti wajib dan maksimal 5 MB");
  }
  const allowed: Record<string, string> = {
    "image/jpeg": ".jpg",
    "image/png": ".png",
    "image/webp": ".webp",
    "application/pdf": ".pdf",
  };
  const contentType = proof.contentType.split(";")[0]?.trim().toLowerCase() ?? "";
  if (!allowed[contentType]) {
    throw new HttpError(400, "INVALID_PROOF", "Bukti harus JPEG, PNG, WebP, atau PDF");
  }
  const extension = detectProofExtension(proof.bytes);
  if (!extension) {
    throw new HttpError(400, "INVALID_PROOF", "Isi bukti bukan JPEG, PNG, WebP, atau PDF yang valid");
  }
  const dir = proofDirectory();
  await mkdir(dir, { recursive: true, mode: 0o700 });
  const filename = `${randomUUID()}${extension}`;
  const path = join(dir, filename);
  await writeFile(path, proof.bytes, { mode: 0o600 });
  return {
    url: `${PROOF_URL_PREFIX}${filename}`,
    hash: createHash("sha256").update(proof.bytes).digest("hex"),
    path,
  };
}

type CorrectionRow = {
  id: string;
  tenantId: string;
  memberId: string;
  attendanceLogId: string | null;
  requestType: string;
  requestedTimestamp: Date;
  originalTimestamp: Date | null;
  reason: string;
  proofUrl: string | null;
  status: string;
  reviewedByMemberId: string | null;
  reviewedAt: Date | null;
  rejectionReason: string | null;
  createdAt: Date;
  updatedAt: Date;
};

export type CorrectionSummary = {
  id: string;
  memberId: string;
  attendanceLogId: string | null;
  requestType: CorrectionType;
  requestedTimestamp: string;
  originalTimestamp: string | null;
  reason: string;
  proofUrl: string | null;
  status: CorrectionStatus;
  reviewedByMemberId: string | null;
  reviewedAt: string | null;
  rejectionReason: string | null;
  createdAt: string;
  updatedAt: string;
};

function toSummary(row: CorrectionRow): CorrectionSummary {
  return {
    id: row.id,
    memberId: row.memberId,
    attendanceLogId: row.attendanceLogId,
    requestType: row.requestType as CorrectionType,
    requestedTimestamp: row.requestedTimestamp.toISOString(),
    originalTimestamp: row.originalTimestamp ? row.originalTimestamp.toISOString() : null,
    reason: row.reason,
    proofUrl: row.proofUrl,
    status: row.status as CorrectionStatus,
    reviewedByMemberId: row.reviewedByMemberId,
    reviewedAt: row.reviewedAt ? row.reviewedAt.toISOString() : null,
    rejectionReason: row.rejectionReason,
    createdAt: row.createdAt.toISOString(),
    updatedAt: row.updatedAt.toISOString(),
  };
}

type MemberRef = { id: string; user: { id: string; name: string; email: string } };

export type CorrectionAdminSummary = CorrectionSummary & {
  member: { id: string; name: string; email: string };
  reviewer: { id: string; name: string; email: string } | null;
};

function toAdminSummary(row: CorrectionRow & {
  member?: MemberRef | null;
  reviewer?: MemberRef | null;
}): CorrectionAdminSummary {
  return {
    ...toSummary(row),
    member: row.member
      ? {
          id: row.member.id,
          name: row.member.user.name,
          email: row.member.user.email,
        }
      : { id: row.memberId, name: "", email: "" },
    reviewer: row.reviewer
      ? {
          id: row.reviewer.id,
          name: row.reviewer.user.name,
          email: row.reviewer.user.email,
        }
      : null,
  };
}

const MEMBER_INCLUDE = {
  member: { include: { user: { select: { id: true, name: true, email: true } } } },
  reviewer: { include: { user: { select: { id: true, name: true, email: true } } } },
} as const;

export type SubmitCorrectionInput = {
  ctx: TenantContext;
  attendanceLogId?: string | null;
  requestType: string;
  requestedTimestamp: string | Date;
  reason: string;
  idempotencyKey?: string | null;
  proof?: CorrectionProof | null;
  ip?: string | null;
  userAgent?: string | null;
  now?: Date;
};

/**
 * Karyawan mengajukan revisi. Validasi window/frekuensi/timestamp dilakukan di
 * server; bukti disimpan di filesystem dan DB hanya menyimpan URL + SHA-256.
 */
export async function submitCorrection(
  input: SubmitCorrectionInput,
): Promise<CorrectionSummary> {
  const correctionId = input.idempotencyKey ?? randomUUID();
  if (!isUuid(correctionId)) {
    throw new HttpError(400, "INVALID_IDEMPOTENCY_KEY", "Kunci pengajuan tidak valid");
  }
  const replay = await withTenant(input.ctx, (db) =>
    db.correctionRequest.findFirst({ where: { id: correctionId } }),
  );
  if (replay) {
    if (replay.memberId !== input.ctx.memberId) {
      throw new HttpError(409, "IDEMPOTENCY_CONFLICT", "Kunci pengajuan sudah digunakan");
    }
    return toSummary(replay);
  }
  const now = input.now ?? new Date();
  const requestType = normalizeRequestType(input.requestType);
  const requestedTimestamp = parseRequestedTimestamp(input.requestedTimestamp);
  const reason = normalizeReason(input.reason);

  if (requestedTimestamp.getTime() > now.getTime()) {
    throw new HttpError(400, "FUTURE_TIMESTAMP", "Timestamp revisi tidak boleh di masa depan");
  }
  if (input.attendanceLogId && !isUuid(input.attendanceLogId)) {
    throw new HttpError(403, "ATTENDANCE_LOG_FORBIDDEN", "Absensi tidak dapat direvisi");
  }

  const stored = input.proof ? await storeProof(input.proof) : null;
  let committed = false;
  try {
    const result = await withTenant(input.ctx, (db) =>
      db.$transaction(async (tx) => {
        // Kunci baris member agar dua pengajuan bersamaan tidak dapat
        // melewati pemeriksaan kuota/duplikat secara paralel.
        const locked = await tx.$queryRaw<Array<{ id: string }>>`
          SELECT id FROM workspace_members
          WHERE id = ${input.ctx.memberId} AND tenant_id = ${input.ctx.tenantId}
          FOR UPDATE
        `;
        if (locked.length !== 1) {
          throw new HttpError(403, "FORBIDDEN", "Permission tidak mencukupi");
        }
        const replayInside = await tx.correctionRequest.findFirst({
          where: { id: correctionId },
        });
        if (replayInside) {
          if (replayInside.memberId !== input.ctx.memberId) {
            throw new HttpError(409, "IDEMPOTENCY_CONFLICT", "Kunci pengajuan sudah digunakan");
          }
          return toSummary(replayInside);
        }
        const timezone = await memberTimezone(tx, input.ctx.memberId);
        const requestedDayKey = zonedDateKey(requestedTimestamp, timezone);
        const todayKey = zonedDateKey(now, timezone);
        const windowDays = revisionWindowDays();
        if (dayKeyDiff(todayKey, requestedDayKey) > windowDays) {
          throw new HttpError(
            400,
            "WINDOW_EXCEEDED",
            `Revisi hanya dapat diajukan maksimal ${windowDays} hari ke belakang`,
          );
        }
        const monthLimit = revisionMonthlyLimit();
        if (monthLimit > 0) {
          const { monthStart, monthEnd } = monthWindow(todayKey, timezone);
          const submittedThisMonth = await tx.correctionRequest.count({
            where: {
              memberId: input.ctx.memberId,
              createdAt: { gte: monthStart, lt: monthEnd },
            },
          });
          if (submittedThisMonth >= monthLimit) {
            throw new HttpError(
              400,
              "REVISION_LIMIT_EXCEEDED",
              "Batas pengajuan revisi bulan ini sudah tercapai",
            );
          }
        }
        // Periode yang payroll-nya sudah difinalkan/dibayar bersifat terkunci.
        const requestedYear = Number(requestedDayKey.slice(0, 4));
        const requestedMonth = Number(requestedDayKey.slice(5, 7));
        const lockedPayroll = await tx.payrollRun.findFirst({
          where: {
            periodYear: requestedYear,
            periodMonth: requestedMonth,
            status: { in: ["FINALIZED", "PAID"] },
          },
          select: { status: true },
        });
        if (lockedPayroll) {
          throw new HttpError(
            409,
            "PAYROLL_PERIOD_LOCKED",
            `Periode ${requestedDayKey.slice(0, 7)} sudah dikunci karena payroll ${
              lockedPayroll.status === "PAID" ? "sudah dibayar" : "sudah difinalkan"
            }`,
          );
        }
        // Guard duplikat per absensi/tanggal bersifat opsional lewat
        // ALLOW_MULTIPLE_ACTIVE_CORRECTIONS=false.
        if (!allowMultipleActiveCorrections()) {
          const dayStart = zonedStartOfDayUtc(requestedDayKey, timezone);
          const dayEnd = zonedStartOfDayUtc(addDaysToKey(requestedDayKey, 1), timezone);
          const duplicate = await tx.correctionRequest.findFirst({
            where: {
              memberId: input.ctx.memberId,
              requestType,
              status: { in: ["PENDING", "APPROVED"] },
              ...(input.attendanceLogId
                ? { attendanceLogId: input.attendanceLogId }
                : { requestedTimestamp: { gte: dayStart, lt: dayEnd } }),
            },
            select: { status: true },
          });
          if (duplicate) {
            throw new HttpError(
              409,
              "REVISION_ALREADY_EXISTS",
              duplicate.status === "APPROVED"
                ? "Absensi ini sudah direvisi dan disetujui"
                : "Masih ada pengajuan revisi yang menunggu persetujuan untuk absensi ini",
            );
          }
        }
        let originalTimestamp: Date | null = null;
        if (!input.attendanceLogId) {
          // Revisi yang menyasar absensi yang sudah ada wajib menunjuk log tersebut,
          // agar approve tidak menimpa baris yang salah.
          const existing = await tx.attendanceLog.findFirst({
            where: {
              memberId: input.ctx.memberId,
              workDate: dayKeyToDate(requestedDayKey),
              type: requestType,
            },
            select: { id: true },
          });
          if (existing) {
            throw new HttpError(
              400,
              "ATTENDANCE_LOG_REQUIRED",
              "Sertakan attendanceLogId untuk absensi yang sudah tercatat",
            );
          }
        }
        if (input.attendanceLogId) {
          const log = await tx.attendanceLog.findFirst({
            where: { id: input.attendanceLogId },
          });
          if (!log || log.memberId !== input.ctx.memberId) {
            throw new HttpError(403, "ATTENDANCE_LOG_FORBIDDEN", "Absensi tidak dapat direvisi");
          }
          if (log.type !== requestType) {
            throw new HttpError(
              400,
              "REQUEST_TYPE_MISMATCH",
              "Tipe revisi tidak sesuai dengan absensi yang dipilih",
            );
          }
          originalTimestamp = log.timestampServer;
        }

        let created;
        try {
          created = await tx.correctionRequest.create({
            data: {
              id: correctionId,
              tenantId: input.ctx.tenantId,
              memberId: input.ctx.memberId,
              attendanceLogId: input.attendanceLogId ?? null,
              requestType,
              requestedTimestamp,
              originalTimestamp,
              reason,
              proofUrl: stored?.url ?? null,
              proofHash: stored?.hash ?? null,
              status: "PENDING",
            },
          });
        } catch (error) {
          if (isPrismaUniqueError(error)) {
            const existing = await tx.correctionRequest.findFirst({
              where: { id: correctionId },
            });
            if (existing && existing.memberId === input.ctx.memberId) {
              return toSummary(existing);
            }
            throw new HttpError(409, "IDEMPOTENCY_CONFLICT", "Kunci pengajuan sudah digunakan");
          }
          throw error;
        }

        await writeAudit(
          {
            tenantId: input.ctx.tenantId,
            actorType: "USER",
            actorUserId: input.ctx.userId,
            actorMemberId: input.ctx.memberId,
            action: "correction.request",
            resourceType: "correction",
            resourceId: created.id,
            // Alasan dan isi bukti tidak pernah masuk metadata audit.
            metadata: {
              requestType,
              requestedTimestamp: requestedTimestamp.toISOString(),
              hasProof: stored !== null,
            },
            ip: input.ip ?? null,
            userAgent: input.userAgent ?? null,
          },
          tx as never,
        );

        committed = true;
        return toSummary(created);
      }),
    );
    if (result.status === "PENDING") {
      try {
        const approverUserIds = await withTenant(input.ctx, (db) =>
          db.$transaction((tx) =>
            notifyWorkspaceApprovers(tx, {
              tenantId: input.ctx.tenantId,
              excludeMemberId: input.ctx.memberId,
              type: "CORRECTION_REQUESTED",
              title: "Pengajuan revisi kehadiran baru",
              body: `${requestType === "CHECK_IN" ? "Revisi jam masuk" : "Revisi jam pulang"} diajukan untuk ${requestedTimestamp.toISOString().slice(0, 10)}.`,
              linkUrl: `/workspaces/${input.ctx.tenantId}/corrections`,
            }),
          ),
        );
        await Promise.all(approverUserIds.map((userId) => sendPushNotificationToUser(userId, {
          title: "Pengajuan revisi kehadiran baru",
          body: `${requestType === "CHECK_IN" ? "Revisi jam masuk" : "Revisi jam pulang"} diajukan untuk ${requestedTimestamp.toISOString().slice(0, 10)}.`,
          data: {
            type: "correction_requested",
            correctionId: correctionId,
            linkUrl: `/workspaces/${input.ctx.tenantId}/corrections`,
          },
        })));
      } catch (error) {
        logger.error("Failed to notify approvers about attendance correction", {
          tenantId: input.ctx.tenantId,
          correctionId,
          error,
        });
      }
    }
    return result;
  } finally {
    if (stored && !committed) {
      await unlink(stored.path).catch(() => undefined);
    }
  }
}

export type CorrectionQuota = {
  monthlyLimit: number;
  usedThisMonth: number;
  remainingThisMonth: number;
  windowDays: number;
  unlimited: boolean;
};

/** Kuota revisi member untuk bulan berjalan; dipakai UI dan validasi server. */
export async function getCorrectionQuota(input: {
  ctx: TenantContext;
  now?: Date;
}): Promise<CorrectionQuota> {
  const now = input.now ?? new Date();
  return withTenant(input.ctx, async (db) => {
    const timezone = await memberTimezone(db, input.ctx.memberId);
    const todayKey = zonedDateKey(now, timezone);
    const { monthStart, monthEnd } = monthWindow(todayKey, timezone);
    const monthlyLimit = revisionMonthlyLimit();
    const usedThisMonth = await db.correctionRequest.count({
      where: {
        memberId: input.ctx.memberId,
        createdAt: { gte: monthStart, lt: monthEnd },
      },
    });
    const unlimited = monthlyLimit === 0;
    return {
      monthlyLimit,
      usedThisMonth,
      remainingThisMonth: unlimited ? 0 : Math.max(0, monthlyLimit - usedThisMonth),
      windowDays: revisionWindowDays(),
      unlimited,
    };
  });
}

export async function listMyCorrections(input: {
  ctx: TenantContext;
  status?: string | undefined;
  from?: string | undefined;
  to?: string | undefined;
}): Promise<CorrectionSummary[]> {
  const status = normalizeStatus(input.status);
  const range = timestampRange(input.from, input.to);
  const rows = await withTenant(input.ctx, (db) =>
    db.correctionRequest.findMany({
      where: {
        memberId: input.ctx.memberId,
        ...(status ? { status } : {}),
        ...(range ? { requestedTimestamp: range } : {}),
      },
      orderBy: [{ createdAt: "desc" }, { id: "desc" }],
      take: 200,
    }),
  );
  return rows.map(toSummary);
}

function pageValue(value: number | undefined, fallback: number, min: number, max: number): number {
  if (value === undefined) return fallback;
  if (!Number.isInteger(value) || value < min || value > max) {
    throw new HttpError(400, "INVALID_PAGINATION", "Parameter pagination tidak valid");
  }
  return value;
}

export type ListWorkspaceCorrectionsInput = {
  ctx: TenantContext;
  workspaceId: string;
  status?: string | undefined;
  memberId?: string | undefined;
  from?: string | undefined;
  to?: string | undefined;
  limit?: number | undefined;
  offset?: number | undefined;
};

export type ListWorkspaceCorrectionsResult = {
  corrections: CorrectionAdminSummary[];
  pagination: { limit: number; offset: number; total: number };
};

/**
 * Antrian admin. `:workspaceId` hanya klaim; filter tenant berasal dari ctx.
 * Workspace asing dan tidak ada menghasilkan 403 identik.
 */
export async function listWorkspaceCorrections(
  input: ListWorkspaceCorrectionsInput,
): Promise<ListWorkspaceCorrectionsResult> {
  assertWorkspaceReadClaim(input.ctx, input.workspaceId);
  const status = normalizeStatus(input.status);
  if (input.memberId && !isUuid(input.memberId)) {
    throw new HttpError(400, "INVALID_MEMBER", "Parameter memberId tidak valid");
  }
  const range = timestampRange(input.from, input.to);
  const limit = pageValue(
    input.limit,
    CORRECTION_LIST_DEFAULT_LIMIT,
    1,
    CORRECTION_LIST_MAX_LIMIT,
  );
  const offset = pageValue(input.offset, 0, 0, Number.MAX_SAFE_INTEGER);

  return withTenant(input.ctx, async (db) => {
    const where = {
      ...(status ? { status } : {}),
      ...(input.memberId ? { memberId: input.memberId } : {}),
      ...(range ? { requestedTimestamp: range } : {}),
    };
    const total = await db.correctionRequest.count({ where });
    const rows = await db.correctionRequest.findMany({
      where,
      include: MEMBER_INCLUDE,
      orderBy: [{ createdAt: "desc" }, { id: "desc" }],
      take: limit,
      skip: offset,
    });
    return {
      corrections: rows.map(toAdminSummary),
      pagination: { limit, offset, total },
    };
  });
}

export async function getWorkspaceCorrection(input: {
  ctx: TenantContext;
  workspaceId: string;
  correctionId: string;
}): Promise<CorrectionAdminSummary> {
  assertWorkspaceReadClaim(input.ctx, input.workspaceId);
  if (!isUuid(input.correctionId)) {
    throw new HttpError(404, "CORRECTION_NOT_FOUND", "Revisi tidak ditemukan");
  }
  const row = await withTenant(input.ctx, (db) =>
    db.correctionRequest.findFirst({
      where: { id: input.correctionId },
      include: MEMBER_INCLUDE,
    }),
  );
  if (!row) {
    throw new HttpError(404, "CORRECTION_NOT_FOUND", "Revisi tidak ditemukan");
  }
  return toAdminSummary(row);
}

export type ReviewCorrectionInput = {
  ctx: TenantContext;
  correctionId: string;
  action: string;
  rejectionReason?: string | undefined;
  ip?: string | null;
  userAgent?: string | null;
  now?: Date;
};

function isPrismaUniqueError(error: unknown): boolean {
  return (
    typeof error === "object" &&
    error !== null &&
    "code" in error &&
    (error as { code?: unknown }).code === "P2002"
  );
}

async function createCorrectionAttendanceLog(
  tx: Prisma.TransactionClient,
  input: {
    ctx: TenantContext;
    correctionId: string;
    memberId: string;
    requestType: CorrectionType;
    requestedTimestamp: Date;
    workDate: Date;
  },
): Promise<string> {
  const office = await tx.officeLocation.findFirst({
    where: { tenantId: input.ctx.tenantId, isActive: true },
    orderBy: { createdAt: "asc" },
  });
  const id = randomUUID();
  try {
    await tx.attendanceLog.create({
      data: {
        id,
        tenantId: input.ctx.tenantId,
        memberId: input.memberId,
        workDate: input.workDate,
        type: input.requestType,
        timestampServer: input.requestedTimestamp,
        latitude: office?.latitude ?? 0,
        longitude: office?.longitude ?? 0,
        accuracyMeters: 0,
        distanceMeters: 0,
        isMockLocation: false,
        isSuspicious: false,
        isCorrection: true,
        photoUrl: "",
        photoHash: "",
        deviceInfo: `correction:${input.correctionId}`.slice(0, 255),
      },
    });
  } catch (error) {
    if (isPrismaUniqueError(error)) {
      throw new HttpError(
        409,
        "ATTENDANCE_CONFLICT",
        "Absensi untuk tanggal dan tipe tersebut sudah ada",
      );
    }
    throw error;
  }
  return id;
}

/**
 * Approve/reject hanya untuk status PENDING. Approve memperbarui attendance_logs
 * dan menulis audit {from, to} dalam transaksi yang sama.
 */
function canFallbackReview(ctx: TenantContext): boolean {
  return (
    ctx.permissions.includes("correction.review") ||
    ctx.roleKeys.includes("WORKSPACE_OWNER") ||
    ctx.roleKeys.includes("WORKSPACE_ADMIN")
  );
}

function assertFallbackReview(ctx: TenantContext): void {
  if (!canFallbackReview(ctx)) {
    throw new HttpError(403, "FORBIDDEN", "Permission tidak mencukupi");
  }
}

export async function reviewCorrection(input: ReviewCorrectionInput): Promise<CorrectionSummary> {
  if (input.action !== "approve" && input.action !== "reject") {
    throw new HttpError(400, "INVALID_ACTION", "Action harus approve atau reject");
  }
  const rejectReason = (input.rejectionReason ?? "").trim();
  if (input.action === "reject") {
    if (rejectReason.length === 0) {
      throw new HttpError(400, "REJECTION_REASON_REQUIRED", "Alasan penolakan wajib diisi");
    }
    if (rejectReason.length < CORRECTION_REASON_MIN_LENGTH) {
      throw new HttpError(
        400,
        "REJECTION_REASON_TOO_SHORT",
        `Alasan penolakan minimal ${CORRECTION_REASON_MIN_LENGTH} karakter`,
      );
    }
    if (rejectReason.length > CORRECTION_REASON_MAX_LENGTH) {
      throw new HttpError(400, "REJECTION_REASON_TOO_LONG", "Alasan penolakan terlalu panjang");
    }
  }

  const now = input.now ?? new Date();
  const summary = await withTenant(input.ctx, async (db) =>
    db.$transaction(async (tx) => {
      const correction = await tx.correctionRequest.findFirst({
        where: { id: input.correctionId, tenantId: input.ctx.tenantId },
      });
      if (!correction) {
        // Karyawan tanpa hak review tidak boleh bisa membedakan revisi asing
        // dari revisi yang tidak ada. Admin/HR tetap mendapat kode yang identik.
        if (!canFallbackReview(input.ctx)) {
          throw new HttpError(403, "FORBIDDEN", "Permission tidak mencukupi");
        }
        throw new HttpError(403, "CORRECTION_FORBIDDEN", "Revisi tidak dapat diproses");
      }
      if (correction.status !== "PENDING") {
        throw new HttpError(409, "ALREADY_REVIEWED", "Revisi sudah diproses");
      }
      const timezone = await memberTimezone(tx, correction.memberId);
      const requestedDayKey = zonedDateKey(correction.requestedTimestamp, timezone);
      const requestedWorkDate = dayKeyToDate(requestedDayKey);

      if (input.action === "approve") {
        const lockedPayroll = await tx.payrollRun.findFirst({
          where: {
            periodYear: Number(requestedDayKey.slice(0, 4)),
            periodMonth: Number(requestedDayKey.slice(5, 7)),
            status: { in: ["FINALIZED", "PAID"] },
          },
          select: { status: true },
        });
        if (lockedPayroll) {
          throw new HttpError(
            409,
            "PAYROLL_PERIOD_LOCKED",
            `Periode ${requestedDayKey.slice(0, 7)} sudah dikunci karena payroll ${
              lockedPayroll.status === "PAID" ? "sudah dibayar" : "sudah difinalkan"
            }`,
          );
        }
      }

      const requestType = correction.requestType as CorrectionType;
      const reviewedAt = now;
      const resolved = await resolveApprovalStep(
        tx,
        input.ctx.tenantId,
        "CORRECTION",
        correction.currentApprovalLevel,
      );
      if (resolved?.step) {
        assertApprovalActor({ ctx: input.ctx, step: resolved.step });
      } else {
        assertFallbackReview(input.ctx);
      }
      const finalApproval =
        input.action === "approve" &&
        (!resolved?.step || resolved.step.level === resolved.totalSteps);
      const nextLevel = resolved?.step
        ? resolved.step.level
        : correction.currentApprovalLevel;
      let attendanceLogId = correction.attendanceLogId;

      if (finalApproval) {
        if (correction.attendanceLogId) {
          const existing = await tx.attendanceLog.findFirst({
            where: { id: correction.attendanceLogId, tenantId: input.ctx.tenantId },
          });
          if (existing) {
            try {
              await tx.attendanceLog.update({
                where: {
                  tenantId_id: {
                    tenantId: input.ctx.tenantId,
                    id: existing.id,
                  },
                },
                data: {
                  timestampServer: correction.requestedTimestamp,
                  workDate: requestedWorkDate,
                },
              });
            } catch (error) {
              if (isPrismaUniqueError(error)) {
                throw new HttpError(
                  409,
                  "ATTENDANCE_CONFLICT",
                  "Absensi untuk tanggal dan tipe tersebut sudah ada",
                );
              }
              throw error;
            }
            attendanceLogId = existing.id;
          } else {
            // Log lama sudah tidak ada; buat log koreksi baru alih-alih menunjuk baris hilang.
            attendanceLogId = null;
          }
        }
        if (!attendanceLogId) {
          attendanceLogId = await createCorrectionAttendanceLog(tx, {
            ctx: input.ctx,
            correctionId: correction.id,
            memberId: correction.memberId,
            requestType,
            requestedTimestamp: correction.requestedTimestamp,
            workDate: requestedWorkDate,
          });
        }
      }

      const updated = await tx.correctionRequest.updateMany({
        where: {
          id: correction.id,
          tenantId: input.ctx.tenantId,
          status: "PENDING",
          currentApprovalLevel: correction.currentApprovalLevel,
        },
        data:
          input.action === "approve"
            ? {
                status: finalApproval ? "APPROVED" : "PENDING",
                currentApprovalLevel: nextLevel,
                reviewedByMemberId: input.ctx.memberId,
                reviewedAt,
                rejectionReason: null,
              }
            : {
                status: "REJECTED",
                currentApprovalLevel: nextLevel,
                reviewedByMemberId: input.ctx.memberId,
                reviewedAt,
                rejectionReason: rejectReason,
              },
      });
      if (updated.count !== 1) {
        throw new HttpError(409, "ALREADY_REVIEWED", "Revisi sudah diproses");
      }

      const revisionDate = correction.requestedTimestamp.toISOString().slice(0, 10);
      await createInAppNotification(tx, {
        tenantId: input.ctx.tenantId,
        memberId: correction.memberId,
        type:
          input.action === "approve"
            ? finalApproval
              ? "CORRECTION_APPROVED"
              : "CORRECTION_NEXT_APPROVAL"
            : "CORRECTION_REJECTED",
        title:
          input.action === "approve"
            ? finalApproval
              ? `Revisi ${revisionDate} disetujui`
              : `Revisi ${revisionDate} disetujui, menunggu level berikutnya`
            : `Revisi ${revisionDate} ditolak`,
        body:
          input.action === "approve"
            ? finalApproval
              ? `Revisi kehadiran tanggal ${revisionDate} disetujui. Data kehadiran Anda sudah diperbarui.`
              : `Revisi kehadiran tanggal ${revisionDate} disetujui pada level ini dan diteruskan ke approver berikutnya.`
            : `Revisi kehadiran tanggal ${revisionDate} ditolak. Catatan admin: ${rejectReason}`,
        linkUrl: `/workspaces/${input.ctx.tenantId}/corrections/${correction.id}`,
      });

      await writeAudit(
        {
          tenantId: input.ctx.tenantId,
          actorType: "USER",
          actorUserId: input.ctx.userId,
          actorMemberId: input.ctx.memberId,
          action: input.action === "approve" ? "correction.approve" : "correction.reject",
          resourceType: "correction",
          resourceId: correction.id,
          metadata:
            input.action === "approve"
              ? {
                  from: correction.originalTimestamp
                    ? correction.originalTimestamp.toISOString()
                    : null,
                  to: correction.requestedTimestamp.toISOString(),
                  attendanceLogId,
                }
              : {
                  // Isi alasan penolakan tidak masuk audit mentah.
                  reason_length: rejectReason.length,
                  hasReason: true,
                },
          ip: input.ip ?? null,
          userAgent: input.userAgent ?? null,
        },
        tx,
      );

      const row = await tx.correctionRequest.findFirst({
        where: { id: correction.id, tenantId: input.ctx.tenantId },
      });
      if (!row) {
        throw new HttpError(409, "CORRECTION_CHANGED", "Revisi berubah; muat ulang data");
      }
      return toSummary(row);
    }),
  );

  const revisionDate = summary.requestedTimestamp.slice(0, 10);
  const forwarded = summary.status === "PENDING";
  const approved = input.action === "approve";
  await sendPushNotificationToMember({
    ctx: input.ctx,
    memberId: summary.memberId,
    message: {
      title: approved
        ? forwarded
          ? `Revisi ${revisionDate} menunggu level berikutnya`
          : `Revisi ${revisionDate} disetujui`
        : `Revisi ${revisionDate} ditolak`,
      body: approved
        ? forwarded
          ? "Revisi kehadiran Anda disetujui pada level ini dan diteruskan ke approver berikutnya."
          : "Revisi kehadiran Anda disetujui. Data kehadiran sudah diperbarui."
        : "Revisi kehadiran Anda ditolak. Buka aplikasi untuk melihat catatan admin.",
      data: {
        type: "correction_result",
        correctionId: summary.id,
        status: summary.status,
      },
    },
  });
  return summary;
}
