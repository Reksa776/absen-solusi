import { getDailyAttendanceOverview, jsonResponse, requirePermission } from "@absensi/auth";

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
    const overview = await getDailyAttendanceOverview({
      ctx,
      workspaceId: id,
      date: url.searchParams.get("date") ?? undefined,
      memberId: url.searchParams.get("memberId") ?? undefined,
      workMode: url.searchParams.get("workMode") ?? undefined,
    });
    return jsonResponse({
      date: overview.date,
      timezone: overview.timezone,
      breakdown: overview.breakdown,
      members: overview.members,
      attendance: overview.attendance,
    });
  } catch (error) {
    return handleRouteError(error);
  }
}
