import {
  getClientIp,
  jsonResponse,
  readJsonBody,
  requirePermission,
  updateMemberEmployee,
} from "@absensi/auth";

import { assertWorkspaceWriteLimit, handleRouteError } from "@/lib/api";
import { employeeProfile, optionalDate } from "@/lib/employee-profile-input";

export const dynamic = "force-dynamic";

function optionalId(body: Record<string, unknown>, field: string): string | null | undefined {
  if (!(field in body)) return undefined;
  const value = body[field];
  if (value === null || value === "") return null;
  if (typeof value !== "string") return undefined;
  return value.trim();
}

export async function PATCH(
  request: Request,
  context: { params: Promise<{ id: string; memberId: string }> },
): Promise<Response> {
  try {
    const { ctx } = await requirePermission(request, "member.manage");
    const { id, memberId } = await context.params;
    await assertWorkspaceWriteLimit(ctx.userId, "workspace.member");
    const body = await readJsonBody(request);
    const result = await updateMemberEmployee({
      ctx,
      workspaceId: id,
      memberId,
      name: typeof body.name === "string" ? body.name : undefined,
      email: typeof body.email === "string" ? body.email : undefined,
      status: typeof body.status === "string" ? body.status : undefined,
      inactiveReason: typeof body.inactiveReason === "string" ? body.inactiveReason : undefined,
      inactiveNote: typeof body.inactiveNote === "string" ? body.inactiveNote : undefined,
      officeLocationId: optionalId(body, "officeLocationId"),
      divisionId: optionalId(body, "divisionId"),
      positionId: optionalId(body, "positionId"),
      joinedAt: "joinedAt" in body ? optionalDate(body, "joinedAt") : undefined,
      profile: "profile" in body ? employeeProfile(body.profile) : undefined,
      ip: getClientIp(request),
      userAgent: request.headers.get("user-agent"),
    });
    return jsonResponse(result);
  } catch (error) {
    if (typeof error === "object" && error !== null && "code" in error && error.code === "P2002") {
      return jsonResponse({ error: { code: "DUPLICATE_VALUE", message: "Email atau nomor induk karyawan sudah digunakan." } }, 409);
    }
    return handleRouteError(error);
  }
}
