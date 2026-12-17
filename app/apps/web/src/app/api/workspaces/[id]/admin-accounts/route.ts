import {
  createAdminAccount,
  getClientIp,
  HttpError,
  jsonResponse,
  listAdminAccounts,
  readJsonBody,
  requirePermission,
} from "@absensi/auth";

import { assertWorkspaceWriteLimit, handleRouteError } from "@/lib/api";

export const dynamic = "force-dynamic";

function requiredRawString(
  body: Record<string, unknown>,
  field: string,
  maxLength: number,
): string {
  const value = body[field];
  if (typeof value !== "string" || value.length === 0) {
    throw new HttpError(400, "INVALID_INPUT", `Field ${field} wajib diisi`);
  }
  if (value.length > maxLength) {
    throw new HttpError(400, "INVALID_INPUT", `Field ${field} terlalu panjang`);
  }
  return value;
}

function optionalRawString(
  body: Record<string, unknown>,
  field: string,
  maxLength: number,
): string | undefined {
  const value = body[field];
  if (value === undefined || value === null) return undefined;
  if (typeof value !== "string") {
    throw new HttpError(400, "INVALID_INPUT", `Field ${field} tidak valid`);
  }
  if (value.length > maxLength) {
    throw new HttpError(400, "INVALID_INPUT", `Field ${field} terlalu panjang`);
  }
  return value;
}

export async function GET(
  request: Request,
  context: { params: Promise<{ id: string }> },
): Promise<Response> {
  try {
    const { ctx } = await requirePermission(request, "workspace.manage");
    const { id } = await context.params;
    const result = await listAdminAccounts({ ctx, workspaceId: id });
    return jsonResponse(result);
  } catch (error) {
    return handleRouteError(error);
  }
}

export async function POST(
  request: Request,
  context: { params: Promise<{ id: string }> },
): Promise<Response> {
  try {
    const { ctx } = await requirePermission(request, "workspace.manage");
    await assertWorkspaceWriteLimit(ctx.userId, "workspace.member");
    const { id } = await context.params;
    const body = await readJsonBody(request);
    const promoteExisting = body.promoteExisting === true;
    const result = await createAdminAccount({
      ctx,
      workspaceId: id,
      name: promoteExisting
        ? optionalRawString(body, "name", 120)
        : requiredRawString(body, "name", 120),
      email: requiredRawString(body, "email", 255),
      password: promoteExisting
        ? optionalRawString(body, "password", 128)
        : requiredRawString(body, "password", 128),
      role: requiredRawString(body, "role", 40),
      promoteExisting,
      ip: getClientIp(request),
      userAgent: request.headers.get("user-agent"),
    });
    return jsonResponse(result, result.created ? 201 : 200);
  } catch (error) {
    return handleRouteError(error);
  }
}
