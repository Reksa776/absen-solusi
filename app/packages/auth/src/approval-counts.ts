import { withTenant, type TenantContext } from "@absensi/database";

import { assertWorkspaceReadClaim } from "./workspaces.js";

export type PendingApprovalCounts = {
  attendance: number;
  overtime: number;
  permits: number;
  leave: number;
};

/** Counts currently pending requests for the approval sections shown in nav. */
export async function getPendingApprovalCounts(input: {
  ctx: TenantContext;
  workspaceId: string;
}): Promise<PendingApprovalCounts> {
  assertWorkspaceReadClaim(input.ctx, input.workspaceId);
  const counts: PendingApprovalCounts = {
    attendance: 0,
    overtime: 0,
    permits: 0,
    leave: 0,
  };
  if (!input.ctx.permissions.includes("correction.review")) return counts;

  return withTenant(input.ctx, async (db) => {
    const [corrections, attendance, wfh, overtime, permits, leave] = await Promise.all([
      db.correctionRequest.count({ where: { tenantId: input.workspaceId, status: "PENDING" } }),
      db.attendanceLog.count({ where: { tenantId: input.workspaceId, approvalStatus: "PENDING" } }),
      db.wfhRequest.count({ where: { tenantId: input.workspaceId, status: "PENDING" } }),
      db.overtimeRequest.count({ where: { tenantId: input.workspaceId, status: "PENDING" } }),
      db.workPermit.count({ where: { tenantId: input.workspaceId, status: "PENDING" } }),
      db.leaveRequest.count({ where: { tenantId: input.workspaceId, status: "PENDING" } }),
    ]);
    counts.attendance = corrections + attendance + wfh;
    counts.overtime = overtime;
    counts.permits = permits;
    counts.leave = leave;
    return counts;
  });
}
