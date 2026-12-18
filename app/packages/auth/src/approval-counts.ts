import { withTenant, type TenantContext } from "@absensi/database";

import { assertWorkspaceReadClaim } from "./workspaces.js";

/** Keys match the sidebar routes for approval queues. */
export type PendingApprovalCounts = Partial<Record<string, number>>;

export async function getPendingApprovalCounts(input: {
  ctx: TenantContext;
  workspaceId: string;
}): Promise<PendingApprovalCounts> {
  assertWorkspaceReadClaim(input.ctx, input.workspaceId);
  const counts: PendingApprovalCounts = {};
  const canReview = input.ctx.permissions.includes("correction.review");
  const canReviewDevices = canReview || input.ctx.permissions.includes("member.manage") ||
    input.ctx.roleKeys.includes("WORKSPACE_OWNER") || input.ctx.roleKeys.includes("WORKSPACE_ADMIN");
  if (!canReview && !canReviewDevices) return counts;

  return withTenant(input.ctx, async (db) => {
    const tenantId = input.workspaceId;
    if (canReview) {
      const [outside, attendance, corrections, wfh, photos, overtime, permits, leave] = await Promise.all([
        db.attendanceLog.count({ where: { tenantId, workMode: "OUT_OF_TOWN", approvalStatus: "PENDING" } }),
        db.attendanceLog.count({ where: { tenantId, workMode: { not: "OUT_OF_TOWN" }, approvalStatus: "PENDING" } }),
        db.correctionRequest.count({ where: { tenantId, status: "PENDING" } }),
        db.wfhRequest.count({ where: { tenantId, status: "PENDING" } }),
        db.workspaceMember.count({ where: { tenantId, status: "ACTIVE", photoStatus: "PENDING" } }),
        db.overtimeRequest.count({ where: { tenantId, status: "PENDING" } }),
        db.workPermit.count({ where: { tenantId, status: "PENDING" } }),
        db.leaveRequest.count({ where: { tenantId, status: "PENDING" } }),
      ]);
      counts["attendance-review"] = outside;
      counts["attendance/approvals"] = attendance;
      counts.corrections = corrections;
      counts.wfh = wfh;
      counts["profile-photos"] = photos;
      counts.overtime = overtime;
      counts["permits/review"] = permits;
      counts.leave = leave;
    }
    if (canReviewDevices && input.ctx.permissions.includes("member.read")) {
      counts.devices = await db.memberDevice.count({ where: { tenantId, status: "PENDING" } });
    }
    return counts;
  });
}
