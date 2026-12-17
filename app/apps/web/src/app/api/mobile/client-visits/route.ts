import {
  getClientIp,
  jsonResponse,
  listMyClientVisits,
  recordAdHocClientVisit,
  requirePermission,
} from "@absensi/auth";
import { handleRouteError } from "@/lib/api";
import { clientCapturedAtField } from "@/lib/attendance-form";

export const dynamic = "force-dynamic";

export async function GET(request: Request): Promise<Response> {
  try {
    const { ctx } = await requirePermission(request, "workspace.read");
    return jsonResponse(
      await listMyClientVisits({
        ctx,
        date: new URL(request.url).searchParams.get("date") ?? undefined,
      }),
    );
  } catch (error) {
    return handleRouteError(error);
  }
}

export async function POST(request: Request): Promise<Response> {
  try {
    const { ctx } = await requirePermission(request, "workspace.read");
    const form = await request.formData();
    const idempotencyKey =
      request.headers.get("idempotency-key") ??
      (typeof form.get("idempotency_key") === "string"
        ? String(form.get("idempotency_key"))
        : null);
    const file = form.get("photo");
    const photo =
      file instanceof File && file.size > 0
        ? {
            bytes: new Uint8Array(await file.arrayBuffer()),
            contentType: file.type,
            filename: file.name,
          }
        : undefined;
    return jsonResponse(
      await recordAdHocClientVisit({
        ctx,
        clientName: form.get("clientName"),
        latitude: form.get("latitude"),
        longitude: form.get("longitude"),
        accuracyMeters: form.get("accuracy_meters"),
        notes: form.get("notes"),
        address: form.get("address") ?? undefined,
        clientCapturedAt: clientCapturedAtField(form),
        idempotencyKey,
        photo,
        ip: getClientIp(request),
        userAgent: request.headers.get("user-agent"),
      }),
      201,
    );
  } catch (error) {
    return handleRouteError(error);
  }
}
