import { extractMemberIdentity, jsonResponse, requirePermission } from "@absensi/auth";
import { assertWorkspaceWriteLimit, handleRouteError } from "@/lib/api";

export const dynamic = "force-dynamic";
export const runtime = "nodejs";

export async function POST(request: Request, context: { params: Promise<{ id: string }> }): Promise<Response> {
  try {
    const { ctx } = await requirePermission(request, "member.invite");
    const { id } = await context.params;
    if (id !== ctx.tenantId) return jsonResponse({ error: { message: "Workspace tidak sesuai." } }, 403);
    await assertWorkspaceWriteLimit(ctx.userId, "workspace.member");
    const form = await request.formData();
    const image = form.get("image");
    if (!(image instanceof File) || image.size > 5 * 1024 * 1024) {
      return jsonResponse({ error: { message: "Unggah gambar KTP maksimal 5 MB." } }, 400);
    }
    return jsonResponse({ fields: await extractMemberIdentity(Buffer.from(await image.arrayBuffer())) });
  } catch (error) { return handleRouteError(error); }
}
