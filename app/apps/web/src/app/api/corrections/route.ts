import { getClientIp, jsonResponse, requirePermission, submitCorrection } from "@absensi/auth";

import { assertWorkspaceWriteLimit, handleRouteError } from "@/lib/api";
import { parseCorrectionSubmit } from "@/lib/correction-form";

export const dynamic = "force-dynamic";

export async function POST(request: Request): Promise<Response> {
  try {
    const { ctx } = await requirePermission(request, "workspace.read");
    await assertWorkspaceWriteLimit(ctx.userId, "correction.submit");
    const payload = await parseCorrectionSubmit(request);
    const result = await submitCorrection({
      ctx,
      attendanceLogId: payload.attendanceLogId,
      requestType: payload.requestType,
      requestedTimestamp: payload.requestedTimestamp,
      reason: payload.reason,
      idempotencyKey: request.headers.get("idempotency-key"),
      proof: payload.proof,
      ip: getClientIp(request),
      userAgent: request.headers.get("user-agent"),
    });
    return jsonResponse(result, 201);
  } catch (error) {
    return handleRouteError(error);
  }
}
