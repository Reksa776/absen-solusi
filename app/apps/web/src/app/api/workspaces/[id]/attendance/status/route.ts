import { getClientIp, jsonResponse, readJsonBody, recordDailyAttendanceStatus, requirePermission } from "@absensi/auth";
import { handleRouteError } from "@/lib/api";

export const dynamic = "force-dynamic";
export async function POST(request: Request, context: { params: Promise<{ id: string }> }): Promise<Response> {
  try {
    const { ctx } = await requirePermission(request, "correction.review");
    const { id } = await context.params;
    await recordDailyAttendanceStatus({ ctx, workspaceId: id, body: await readJsonBody(request),
      ip: getClientIp(request), userAgent: request.headers.get("user-agent") });
    return jsonResponse({ ok: true });
  } catch (error) { return handleRouteError(error); }
}
