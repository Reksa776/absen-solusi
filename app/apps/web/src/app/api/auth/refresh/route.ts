import {
  jsonResponse,
  renewSession,
  requireApiSession,
  sessionCookie,
} from "@absensi/auth";

import { appendSetCookies, handleRouteError } from "@/lib/api";

export const dynamic = "force-dynamic";

/**
 * Perpanjang sesi aktif (sliding). Tidak mengganti token; cookie web
 * di-set ulang dengan Max-Age baru agar browser tidak logout karena waktu.
 */
export async function POST(request: Request): Promise<Response> {
  try {
    const { token, mode } = await requireApiSession(request);
    const renewed = await renewSession(token);
    if (!renewed) {
      return jsonResponse(
        { error: { code: "UNAUTHENTICATED", message: "Sesi tidak valid" } },
        401,
      );
    }
    const response = jsonResponse({
      ok: true,
      token: mode === "bearer" ? token : undefined,
      expiresAt: renewed.expiresAt.toISOString(),
    });
    if (mode === "cookie") appendSetCookies(response, [sessionCookie(token)]);
    return response;
  } catch (error) {
    return handleRouteError(error);
  }
}
