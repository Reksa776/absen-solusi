import {
  directAddMember,
  getClientIp,
  jsonResponse,
  readJsonBody,
  requirePermission,
} from "@absensi/auth";

import { assertWorkspaceWriteLimit, handleRouteError } from "@/lib/api";
import { employeeProfile, optionalDate, optionalId, requiredRawString } from "@/lib/employee-profile-input";

export const dynamic = "force-dynamic";

export async function POST(
  request: Request,
  context: { params: Promise<{ id: string }> },
): Promise<Response> {
  try {
    const { ctx } = await requirePermission(request, "member.invite");
    await assertWorkspaceWriteLimit(ctx.userId, "workspace.member");
    const { id } = await context.params;
    const body = await readJsonBody(request);
    const result = await directAddMember({
      ctx,
      workspaceId: id,
      name: requiredRawString(body, "name", 120),
      email: requiredRawString(body, "email", 255),
      password: requiredRawString(body, "password", 128),
      status: typeof body.status === "string" ? body.status : undefined,
      joinedAt: optionalDate(body, "joinedAt"),
      officeId: optionalId(body, "officeId"),
      divisionId: optionalId(body, "divisionId"),
      positionId: optionalId(body, "positionId"),
      profile: employeeProfile(body.profile),
      shiftId: optionalId(body, "shiftId"),
      ip: getClientIp(request),
      userAgent: request.headers.get("user-agent"),
    });
    return jsonResponse(result, 201);
  } catch (error) {
    return handleRouteError(error);
  }
}
