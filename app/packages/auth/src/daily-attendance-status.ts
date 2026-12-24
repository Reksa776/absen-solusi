import { randomUUID } from "node:crypto";
import { isUuid, withTenant, writeAudit, type TenantContext } from "@absensi/database";
import { getAttendancePeriodSummary } from "./attendance-period.js";
import { HttpError } from "./http.js";
import { createLeaveRequestByAdmin } from "./leave.js";
import { parseReportDay } from "./reports.js";
import { createWorkPermitByAdmin } from "./work-permits.js";
import { assertWorkspaceReadClaim } from "./workspaces.js";

export async function recordDailyAttendanceStatus(input: {
  ctx: TenantContext; workspaceId: string; body: Record<string, unknown>;
  ip?: string | null; userAgent?: string | null;
}): Promise<void> {
  assertWorkspaceReadClaim(input.ctx, input.workspaceId);
  if (!input.ctx.permissions.includes("correction.review")) throw new HttpError(403, "FORBIDDEN", "Permission tidak mencukupi");
  const memberId = input.body.memberId;
  const date = typeof input.body.date === "string" ? input.body.date : "";
  const workDate = parseReportDay(date, "date");
  if (typeof memberId !== "string" || !isUuid(memberId)) throw new HttpError(400, "INVALID_MEMBER", "Karyawan tidak valid");
  const status = input.body.status;
  if (status === "CLEAR") {
    await withTenant(input.ctx, (db) => db.$transaction(async (tx) => {
      const removed = await tx.attendanceAbsenceMark.deleteMany({ where: { memberId, workDate } });
      if (!removed.count) throw new HttpError(404, "MARK_NOT_FOUND", "Catatan alpa tidak ditemukan");
      await writeAudit({ tenantId: input.ctx.tenantId, actorType: "USER", actorUserId: input.ctx.userId,
        actorMemberId: input.ctx.memberId, action: "attendance.absence_clear", resourceType: "member", resourceId: memberId,
        metadata: { date }, ip: input.ip ?? null, userAgent: input.userAgent ?? null }, tx);
    }));
    return;
  }
  if (!["SAKIT", "IZIN", "ALPA", "CUTI"].includes(String(status))) throw new HttpError(400, "INVALID_STATUS", "Status tidak valid");
  const reason = typeof input.body.reason === "string" ? input.body.reason.trim() : "";
  if (reason.length < 10 || reason.length > 1000) throw new HttpError(400, "INVALID_REASON", "Catatan minimal 10 dan maksimal 1000 karakter");
  const summary = await getAttendancePeriodSummary({ ctx: input.ctx, workspaceId: input.workspaceId, memberId, startDate: date, endDate: date });
  const member = summary.members[0];
  if (!member || member.absentDays !== 1 || member.detailDates.markedAbsent.length) {
    throw new HttpError(409, "DAY_NOT_UNRECORDED", "Hari ini sudah memiliki status atau bukan hari kerja yang dapat dicatat.");
  }
  if (status === "SAKIT" || status === "IZIN") {
    await createWorkPermitByAdmin({ ...input, body: { memberId, permitType: status === "SAKIT" ? "SAKIT" : "IZIN_PRIBADI",
      startDate: date, endDate: date, reason, status: "APPROVED" } });
    return;
  }
  if (status === "CUTI") {
    await createLeaveRequestByAdmin({ ...input, body: { memberId, leaveType: input.body.leaveType ?? "CUTI_TAHUNAN",
      startDate: date, endDate: date, reason, status: "APPROVED" } });
    return;
  }
  await withTenant(input.ctx, (db) => db.$transaction(async (tx) => {
    const mark = await tx.attendanceAbsenceMark.create({ data: { id: randomUUID(), tenantId: input.ctx.tenantId,
      memberId, workDate, reason, recordedByMemberId: input.ctx.memberId } });
    await writeAudit({ tenantId: input.ctx.tenantId, actorType: "USER", actorUserId: input.ctx.userId,
      actorMemberId: input.ctx.memberId, action: "attendance.absence_mark", resourceType: "attendance_absence_mark",
      resourceId: mark.id, metadata: { memberId, date }, ip: input.ip ?? null, userAgent: input.userAgent ?? null }, tx);
  }));
}
