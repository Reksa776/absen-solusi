import {
  assignMemberLeader,
  getClientIp,
  jsonResponse,
  readJsonBody,
  requirePermission,
} from "@absensi/auth";

import { assertWorkspaceWriteLimit, handleRouteError } from "@/lib/api";

export const dynamic = "force-dynamic";

export async function PATCH(
  request: Request,
  context: { params: Promise<{ id: string; memberId: string }> },
): Promise<Response> {
  try {
    const { ctx } = await requirePermission(request, "member.manage");
    const { id, memberId } = await context.params;
    await assertWorkspaceWriteLimit(ctx.userId, "workspace.organization");
    const body = await readJsonBody(request);
    if (!Array.isArray(body.leaderMemberIds) || body.leaderMemberIds.some((value) => typeof value !== "string")) {
      return jsonResponse({ error: { code: "INVALID_INPUT", message: "Daftar atasan tidak valid" } }, 400);
    }
    return jsonResponse(await assignMemberLeader({
      ctx,
      workspaceId: id,
      memberId,
      leaderMemberIds: body.leaderMemberIds,
      ip: getClientIp(request),
      userAgent: request.headers.get("user-agent"),
    }));
  } catch (error) {
    return handleRouteError(error);
  }
}
