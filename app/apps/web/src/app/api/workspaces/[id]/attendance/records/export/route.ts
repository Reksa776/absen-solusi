import {
  exportAttendanceRecordsCsv,
  getClientIp,
  requirePermission,
} from "@absensi/auth";

import { handleRouteError } from "@/lib/api";

export const dynamic = "force-dynamic";

export async function GET(
  request: Request,
  context: { params: Promise<{ id: string }> },
): Promise<Response> {
  try {
    const { ctx } = await requirePermission(request, "attendance.read");
    const { id } = await context.params;
    const url = new URL(request.url);
    const result = await exportAttendanceRecordsCsv({
      ctx,
      workspaceId: id,
      date: url.searchParams.get("date") ?? undefined,
      from: url.searchParams.get("from") ?? undefined,
      to: url.searchParams.get("to") ?? undefined,
      type: url.searchParams.get("type") ?? undefined,
      approvalStatus: url.searchParams.get("approvalStatus") ?? undefined,
      workMode: url.searchParams.get("workMode") ?? undefined,
      memberId: url.searchParams.get("memberId") ?? undefined,
      ip: getClientIp(request),
      userAgent: request.headers.get("user-agent"),
    });
    return new Response(result.csv, {
      headers: {
        "content-type": "text/csv; charset=utf-8",
        "content-disposition": `attachment; filename="${result.filename}"`,
        "cache-control": "private, no-store",
        "x-content-type-options": "nosniff",
      },
    });
  } catch (error) {
    return handleRouteError(error);
  }
}
