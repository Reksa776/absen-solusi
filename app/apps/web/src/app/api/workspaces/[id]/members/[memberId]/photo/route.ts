import { getClientIp, jsonResponse, readProfilePhoto, requirePermission, setMemberProfilePhoto } from "@absensi/auth";

import { handleRouteError } from "@/lib/api";

export const dynamic = "force-dynamic";

export async function GET(
  request: Request,
  context: { params: Promise<{ id: string; memberId: string }> },
): Promise<Response> {
  try {
    const { ctx } = await requirePermission(request, "workspace.read");
    const { id, memberId } = await context.params;
    const photo = await readProfilePhoto({ ctx, workspaceId: id, memberId });
    return new Response(Buffer.from(photo.bytes), {
      headers: {
        "content-type": photo.contentType,
        "cache-control": "private, no-store",
        "x-content-type-options": "nosniff",
      },
    });
  } catch (error) {
    return handleRouteError(error);
  }
}

export async function POST(
  request: Request,
  context: { params: Promise<{ id: string; memberId: string }> },
): Promise<Response> {
  try {
    const { ctx } = await requirePermission(request, "member.manage");
    const { id, memberId } = await context.params;
    const form = await request.formData();
    const photo = form.get("photo");
    if (!(photo instanceof File)) {
      return jsonResponse({ error: { code: "INVALID_PROFILE_PHOTO", message: "Foto wajib diunggah" } }, 400);
    }
    return jsonResponse(await setMemberProfilePhoto({
      ctx,
      workspaceId: id,
      memberId,
      photo: {
        bytes: new Uint8Array(await photo.arrayBuffer()),
        filename: photo.name,
        contentType: photo.type,
      },
      ip: getClientIp(request),
      userAgent: request.headers.get("user-agent"),
    }));
  } catch (error) {
    return handleRouteError(error);
  }
}
