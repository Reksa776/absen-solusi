import { randomUUID } from "node:crypto";

import { isUuid, withTenant, writeAudit, type TenantContext } from "@absensi/database";

import { assertApprovalActor, resolveApprovalStep } from "./approvals.js";
import { HttpError } from "./http.js";
import { createInAppNotification, notifyWorkspaceApprovers } from "./inbox.js";
import { sendPushNotificationToMember, sendPushNotificationToUser } from "./push-notifications.js";
import { parseReportDay, startOfUtcDay } from "./reports.js";
import { assertWorkspaceReadClaim } from "./workspaces.js";

export const OVERTIME_REASON_MIN_LENGTH = 10;
export const OVERTIME_REASON_MAX_LENGTH = 1000;
export const REQUEST_STATUSES = ["PENDING", "APPROVED", "REJECTED"] as const;
export type RequestStatus = (typeof REQUEST_STATUSES)[number];
const TIME_PATTERN = /^([01]\d|2[0-3]):[0-5]\d$/;

export type OvertimeSummary = {
  id: string;
  memberId: string;
  memberName: string;
  date: string;
  startTime: string;
  endTime: string;
  durationMinutes: number;
  reason: string;
  status: string;
  reviewedAt: string | null;
  rejectionReason: string | null;
  createdAt: string;
};

function assertReview(ctx: TenantContext): void {
  if (!ctx.permissions.includes("correction.review")) {
    throw new HttpError(403, "FORBIDDEN", "Permission tidak mencukupi");
  }
}

function parseTime(value: unknown, field: string): string {
  if (typeof value !== "string" || !TIME_PATTERN.test(value.trim())) {
    throw new HttpError(400, "INVALID_TIME", `Field ${field} harus berformat HH:MM`);
  }
  return value.trim();
}

function minutes(value: string): number {
  return Number(value.slice(0, 2)) * 60 + Number(value.slice(3, 5));
}

export function parseStatus(value: string | undefined): string | undefined {
  if (value === undefined || value.trim() === "") return undefined;
  const status = value.trim().toUpperCase();
  if (!(REQUEST_STATUSES as readonly string[]).includes(status)) {
    throw new HttpError(400, "INVALID_STATUS", "Status tidak valid");
  }
  return status;
}

function toSummary(row: {
  id: string;
  memberId: string;
  date: Date;
  startTime: string;
  endTime: string;
  durationMinutes: number;
  reason: string;
  status: string;
  reviewedAt: Date | null;
  rejectionReason: string | null;
  createdAt: Date;
  member: { user: { name: string } };
}): OvertimeSummary {
  return {
    id: row.id,
    memberId: row.memberId,
    memberName: row.member.user.name,
    date: row.date.toISOString().slice(0, 10),
    startTime: row.startTime,
    endTime: row.endTime,
    durationMinutes: row.durationMinutes,
    reason: row.reason,
    status: row.status,
    reviewedAt: row.reviewedAt ? row.reviewedAt.toISOString() : null,
    rejectionReason: row.rejectionReason,
    createdAt: row.createdAt.toISOString(),
  };
}

export async function submitOvertime(input: {
  ctx: TenantContext;
  body: Record<string, unknown>;
  idempotencyKey?: string | null;
  ip?: string | null;
  userAgent?: string | null;
  now?: Date;
}): Promise<OvertimeSummary> {
  const requestId = input.idempotencyKey ?? randomUUID();
  if (!isUuid(requestId)) {
    throw new HttpError(400, "INVALID_IDEMPOTENCY_KEY", "Kunci pengajuan tidak valid");
  }
  const replay = await withTenant(input.ctx, (db) =>
    db.overtimeRequest.findFirst({
      where: { id: requestId },
      include: { member: { include: { user: { select: { name: true } } } } },
    }),
  );
  if (replay) {
    if (replay.memberId !== input.ctx.memberId) {
      throw new HttpError(409, "IDEMPOTENCY_CONFLICT", "Kunci pengajuan sudah digunakan");
    }
    return toSummary(replay);
  }
  const date = parseReportDay(
    typeof input.body.date === "string" ? input.body.date : "",
    "date",
  );
  if (date.getTime() > startOfUtcDay(input.now ?? new Date()).getTime()) {
    throw new HttpError(400, "INVALID_DATE", "Lembur tidak boleh di masa depan");
  }
  const startTime = parseTime(input.body.startTime, "startTime");
  const endTime = parseTime(input.body.endTime, "endTime");
  const durationMinutes = minutes(endTime) - minutes(startTime);
  if (durationMinutes <= 0 || durationMinutes > 12 * 60) {
    throw new HttpError(400, "INVALID_DURATION", "Durasi lembur 1-720 menit");
  }
  const reason =
    typeof input.body.reason === "string" ? input.body.reason.trim() : "";
  if (reason.length < OVERTIME_REASON_MIN_LENGTH || reason.length > OVERTIME_REASON_MAX_LENGTH) {
    throw new HttpError(
      400,
      "INVALID_REASON",
      `Alasan lembur ${OVERTIME_REASON_MIN_LENGTH}-${OVERTIME_REASON_MAX_LENGTH} karakter`,
    );
  }

  const { created, approverUserIds } = await withTenant(input.ctx, (db) =>
    db.$transaction(async (tx) => {
      const pending = await tx.overtimeRequest.findFirst({
        where: { memberId: input.ctx.memberId, date, status: "PENDING" },
        select: { id: true },
      });
      if (pending) {
        throw new HttpError(409, "OVERTIME_PENDING", "Sudah ada pengajuan lembur pending");
      }
      const row = await tx.overtimeRequest.create({
        data: {
          id: requestId,
          tenantId: input.ctx.tenantId,
          memberId: input.ctx.memberId,
          date,
          startTime,
          endTime,
          durationMinutes,
          reason,
        },
        include: { member: { include: { user: { select: { name: true } } } } },
      });
      const approverUserIds = await notifyWorkspaceApprovers(tx, {
        tenantId: input.ctx.tenantId,
        excludeMemberId: input.ctx.memberId,
        type: "OVERTIME_REQUESTED",
        title: "Pengajuan lembur baru",
        body: `${row.member.user.name} mengajukan lembur tanggal ${date.toISOString().slice(0, 10)}.`,
        linkUrl: `/workspaces/${input.ctx.tenantId}/overtime`,
      });
      await writeAudit(
        {
          tenantId: input.ctx.tenantId,
          actorType: "USER",
          actorUserId: input.ctx.userId,
          actorMemberId: input.ctx.memberId,
          action: "overtime.request",
          resourceType: "overtime_request",
          resourceId: row.id,
          metadata: { date: date.toISOString().slice(0, 10), durationMinutes },
          ip: input.ip ?? null,
          userAgent: input.userAgent ?? null,
        },
        tx,
      );
      return { created: row, approverUserIds };
    }),
  );
  await Promise.all(approverUserIds.map((userId) => sendPushNotificationToUser(userId, {
    title: "Pengajuan lembur baru",
    body: `${created.member.user.name} mengajukan lembur tanggal ${date.toISOString().slice(0, 10)}.`,
    data: { type: "overtime_requested", requestId: created.id, linkUrl: `/workspaces/${input.ctx.tenantId}/overtime` },
  })));
  return toSummary(created);
}

export async function listMyOvertime(input: {
  ctx: TenantContext;
  status?: string | undefined;
}): Promise<OvertimeSummary[]> {
  const status = parseStatus(input.status);
  const rows = await withTenant(input.ctx, (db) =>
    db.overtimeRequest.findMany({
      where: { memberId: input.ctx.memberId, ...(status ? { status } : {}) },
      include: { member: { include: { user: { select: { name: true } } } } },
      orderBy: [{ date: "desc" }, { createdAt: "desc" }],
    }),
  );
  return rows.map(toSummary);
}

export async function listWorkspaceOvertime(input: {
  ctx: TenantContext;
  workspaceId: string;
  status?: string | undefined;
  memberId?: string | undefined;
}): Promise<OvertimeSummary[]> {
  assertReview(input.ctx);
  assertWorkspaceReadClaim(input.ctx, input.workspaceId);
  if (input.memberId && !isUuid(input.memberId)) {
    throw new HttpError(400, "INVALID_MEMBER", "Member tidak valid");
  }
  const status = parseStatus(input.status);
  const rows = await withTenant(input.ctx, (db) =>
    db.overtimeRequest.findMany({
      where: {
        ...(status ? { status } : {}),
        ...(input.memberId ? { memberId: input.memberId } : {}),
      },
      include: { member: { include: { user: { select: { name: true } } } } },
      orderBy: [{ createdAt: "asc" }, { id: "asc" }],
      take: 100,
    }),
  );
  return rows.map(toSummary);
}

export async function getOvertimeReport(input: {
  ctx: TenantContext; workspaceId: string; from: string; to: string; status?: string | undefined;
}): Promise<Array<OvertimeSummary & { divisionName: string | null }>> {
  assertReview(input.ctx);
  assertWorkspaceReadClaim(input.ctx, input.workspaceId);
  const from = parseReportDay(input.from, "from");
  const to = parseReportDay(input.to, "to");
  if (from > to || to.getTime() - from.getTime() > 365 * 86_400_000) {
    throw new HttpError(400, "INVALID_DATE_RANGE", "Rentang laporan maksimal 366 hari dan tanggal harus berurutan.");
  }
  const status = parseStatus(input.status);
  const rows = await withTenant(input.ctx, (db) => db.overtimeRequest.findMany({
    where: { date: { gte: from, lte: to }, ...(status ? { status } : {}) },
    include: { member: { include: { user: { select: { name: true } }, division: { select: { name: true } } } } },
    orderBy: [{ date: "desc" }, { createdAt: "desc" }, { id: "asc" }],
  }));
  return rows.map((row) => ({ ...toSummary(row), divisionName: row.member.division?.name ?? null }));
}

export async function editOvertime(input: {
  ctx: TenantContext;
  overtimeId: string;
  body: Record<string, unknown>;
  ip?: string | null;
  userAgent?: string | null;
}): Promise<OvertimeSummary> {
  assertReview(input.ctx);
  if (!isUuid(input.overtimeId)) throw new HttpError(400, "INVALID_REQUEST", "Pengajuan lembur tidak valid");
  const date = parseReportDay(typeof input.body.date === "string" ? input.body.date : "", "date");
  if (date.getTime() > startOfUtcDay(new Date()).getTime()) {
    throw new HttpError(400, "INVALID_DATE", "Lembur tidak boleh di masa depan");
  }
  const startTime = parseTime(input.body.startTime, "startTime");
  const endTime = parseTime(input.body.endTime, "endTime");
  const durationMinutes = minutes(endTime) - minutes(startTime);
  if (durationMinutes <= 0 || durationMinutes > 720) throw new HttpError(400, "INVALID_DURATION", "Durasi lembur 1-720 menit");
  const reason = typeof input.body.reason === "string" ? input.body.reason.trim() : "";
  if (reason.length < OVERTIME_REASON_MIN_LENGTH || reason.length > OVERTIME_REASON_MAX_LENGTH) {
    throw new HttpError(400, "INVALID_REASON", "Alasan lembur 10-1000 karakter");
  }
  const row = await withTenant(input.ctx, (db) => db.$transaction(async (tx) => {
    const existing = await tx.overtimeRequest.findFirst({ where: { id: input.overtimeId } });
    if (!existing) throw new HttpError(404, "OVERTIME_NOT_FOUND", "Pengajuan lembur tidak ditemukan");
    if (existing.status !== "PENDING" && existing.status !== "APPROVED") {
      throw new HttpError(409, "INVALID_STATUS", "Lembur yang ditolak tidak dapat diedit");
    }
    if (existing.status === "PENDING") {
      const resolved = await resolveApprovalStep(tx, input.ctx.tenantId, "OVERTIME", existing.currentApprovalLevel);
      if (resolved?.step) assertApprovalActor({ ctx: input.ctx, step: resolved.step });
    } else {
      const periods = [existing.date, date].map((day) => ({
        periodYear: day.getUTCFullYear(), periodMonth: day.getUTCMonth() + 1,
      }));
      const payroll = await tx.payrollRun.findFirst({ where: { OR: periods }, select: { id: true } });
      if (payroll) throw new HttpError(409, "PAYROLL_EXISTS", "Periode sudah memiliki payroll. Selesaikan penyesuaian payroll sebelum mengubah lembur.");
    }
    const changed = await tx.overtimeRequest.updateMany({
      where: { id: existing.id, status: existing.status, currentApprovalLevel: existing.currentApprovalLevel },
      data: { date, startTime, endTime, durationMinutes, reason },
    });
    if (changed.count !== 1) throw new HttpError(409, "ALREADY_REVIEWED", "Pengajuan sudah direview");
    await writeAudit({
      tenantId: input.ctx.tenantId, actorType: "USER", actorUserId: input.ctx.userId,
      actorMemberId: input.ctx.memberId, action: "overtime.edit", resourceType: "overtime_request",
      resourceId: existing.id, metadata: { date: input.body.date, durationMinutes },
      ip: input.ip ?? null, userAgent: input.userAgent ?? null,
    }, tx);
    return tx.overtimeRequest.findFirstOrThrow({
      where: { id: existing.id }, include: { member: { include: { user: { select: { name: true } } } } },
    });
  }));
  return toSummary(row);
}

export async function reviewOvertime(input: {
  ctx: TenantContext;
  overtimeId: string;
  action: string;
  rejectionReason?: string | undefined;
  ip?: string | null;
  userAgent?: string | null;
  now?: Date;
}): Promise<OvertimeSummary> {
  if (!isUuid(input.overtimeId)) {
    throw new HttpError(400, "INVALID_REQUEST", "Pengajuan lembur tidak valid");
  }
  const action = input.action.trim().toUpperCase();
  if (action !== "APPROVE" && action !== "REJECT") {
    throw new HttpError(400, "INVALID_ACTION", "Action harus APPROVE atau REJECT");
  }
  const rejectionReason =
    typeof input.rejectionReason === "string" ? input.rejectionReason.trim() : "";
  if (action === "REJECT" && rejectionReason.length < 5) {
    throw new HttpError(400, "INVALID_REJECTION_REASON", "Alasan penolakan wajib diisi");
  }

  const updated = await withTenant(input.ctx, (db) =>
    db.$transaction(async (tx) => {
      const existing = await tx.overtimeRequest.findFirst({
        where: { id: input.overtimeId },
        include: { member: { include: { user: { select: { name: true } } } } },
      });
      if (!existing) {
        throw new HttpError(404, "OVERTIME_NOT_FOUND", "Pengajuan lembur tidak ditemukan");
      }
      if (existing.status !== "PENDING") {
        throw new HttpError(409, "ALREADY_REVIEWED", "Pengajuan sudah direview");
      }
      const resolved = await resolveApprovalStep(
        tx,
        input.ctx.tenantId,
        "OVERTIME",
        existing.currentApprovalLevel,
      );
      if (resolved?.step) {
        assertApprovalActor({ ctx: input.ctx, step: resolved.step });
      } else {
        assertReview(input.ctx);
      }
      const nextLevel = resolved?.step
        ? resolved.step.level
        : resolved?.totalSteps ?? existing.currentApprovalLevel;
      const intermediate =
        action === "APPROVE" &&
        resolved?.step !== undefined &&
        resolved?.step !== null &&
        resolved.step.level < resolved.totalSteps;
      const updatedRows = await tx.overtimeRequest.updateMany({
        where: {
          id: existing.id,
          tenantId: input.ctx.tenantId,
          status: "PENDING",
          currentApprovalLevel: existing.currentApprovalLevel,
        },
        data: {
          status:
            action === "APPROVE"
              ? intermediate
                ? "PENDING"
                : "APPROVED"
              : "REJECTED",
          currentApprovalLevel: nextLevel,
          reviewedByMemberId: input.ctx.memberId,
          reviewedAt: input.now ?? new Date(),
          rejectionReason: action === "REJECT" ? rejectionReason : null,
        },
      });
      if (updatedRows.count !== 1) {
        throw new HttpError(409, "ALREADY_REVIEWED", "Pengajuan sudah direview");
      }
      const row = await tx.overtimeRequest.findFirstOrThrow({
        where: { id: existing.id },
        include: { member: { include: { user: { select: { name: true } } } } },
      });
      const overtimeDate = existing.date.toISOString().slice(0, 10);
      await createInAppNotification(tx, {
        tenantId: input.ctx.tenantId,
        memberId: existing.memberId,
        type:
          action === "APPROVE"
            ? intermediate
              ? "OVERTIME_NEXT_APPROVAL"
              : "OVERTIME_APPROVED"
            : "OVERTIME_REJECTED",
        title:
          action === "APPROVE"
            ? intermediate
              ? `Lembur ${overtimeDate} menunggu level berikutnya`
              : `Lembur ${overtimeDate} disetujui`
            : `Lembur ${overtimeDate} ditolak`,
        body:
          action === "APPROVE"
            ? intermediate
              ? `Pengajuan lembur tanggal ${overtimeDate} diteruskan ke approver berikutnya.`
              : `Pengajuan lembur tanggal ${overtimeDate} (${existing.startTime}-${existing.endTime}) disetujui.`
            : `Pengajuan lembur tanggal ${overtimeDate} ditolak. Catatan admin: ${rejectionReason}`,
        linkUrl: `/workspaces/${input.ctx.tenantId}/overtime`,
      });

      await writeAudit(
        {
          tenantId: input.ctx.tenantId,
          actorType: "USER",
          actorUserId: input.ctx.userId,
          actorMemberId: input.ctx.memberId,
          action: action === "APPROVE" ? "overtime.approve" : "overtime.reject",
          resourceType: "overtime_request",
          resourceId: existing.id,
          metadata: {
            memberId: existing.memberId,
            status: row.status,
            approvalLevel: nextLevel,
            finalApproval: !intermediate,
            ...(action === "REJECT" ? { rejectionReason } : {}),
          },
          ip: input.ip ?? null,
          userAgent: input.userAgent ?? null,
        },
        tx,
      );
      return row;
    }),
  );

  const summary = toSummary(updated);
  const forwarded = summary.status === "PENDING";
  const approved = action === "APPROVE";
  await sendPushNotificationToMember({
    ctx: input.ctx,
    memberId: summary.memberId,
    message: {
      title: approved
        ? forwarded
          ? `Lembur ${summary.date} menunggu level berikutnya`
          : `Lembur ${summary.date} disetujui`
        : `Lembur ${summary.date} ditolak`,
      body: approved
        ? forwarded
          ? "Pengajuan lembur Anda diteruskan ke approver berikutnya."
          : `Pengajuan lembur ${summary.startTime}-${summary.endTime} disetujui.`
        : "Pengajuan lembur Anda ditolak. Buka aplikasi untuk melihat catatan admin.",
      data: {
        type: "overtime_result",
        overtimeId: summary.id,
        status: summary.status,
      },
    },
  });
  return summary;
}
