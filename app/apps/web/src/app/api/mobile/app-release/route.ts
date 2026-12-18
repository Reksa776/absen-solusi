import { jsonResponse } from "@absensi/auth";

import { readReleaseManifest } from "@/lib/mobile-release";

export const dynamic = "force-dynamic";
export const runtime = "nodejs";

export async function GET(): Promise<Response> {
  const manifest = await readReleaseManifest();
  const response = jsonResponse(manifest);
  response.headers.set("cache-control", "no-store");
  return response;
}
