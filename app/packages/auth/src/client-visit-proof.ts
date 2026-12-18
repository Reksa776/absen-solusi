import { createHash } from "node:crypto";
import { mkdir, readFile, writeFile } from "node:fs/promises";
import { basename, join, resolve } from "node:path";

import { isUuid, withTenant, type TenantContext, systemDb } from "@absensi/database";

import { HttpError } from "./http.js";

export const MAX_CLIENT_VISIT_PHOTO_BYTES = 5 * 1024 * 1024;

const CONTENT_TYPES: Record<string, { extension: string; mime: string }> = {
  "image/jpeg": { extension: "jpg", mime: "image/jpeg" },
  "image/png": { extension: "png", mime: "image/png" },
  "image/webp": { extension: "webp", mime: "image/webp" },
};
const FILE_PATTERN = /^[0-9a-f-]{36}\.(jpg|png|webp)$/;

export type ClientVisitPhotoInput = {
  bytes: Uint8Array;
  contentType: string;
  filename: string;
};

export type ClientVisitPhotoFile = {
  bytes: Uint8Array;
  contentType: string;
  filename: string;
};

export function clientVisitPhotoDirectory(): string {
  return (
    process.env.CLIENT_VISIT_PHOTO_DIR ??
    join(/*turbopackIgnore: true*/ process.cwd(), "storage", "client-visits")
  );
}

function detectImage(bytes: Uint8Array): { extension: string; mime: string } | null {
  if (bytes.length >= 3 && bytes[0] === 0xff && bytes[1] === 0xd8 && bytes[2] === 0xff) {
    return CONTENT_TYPES["image/jpeg"] ?? null;
  }
  if (
    bytes.length >= 8 &&
    bytes[0] === 0x89 &&
    bytes[1] === 0x50 &&
    bytes[2] === 0x4e &&
    bytes[3] === 0x47 &&
    bytes[4] === 0x0d &&
    bytes[5] === 0x0a &&
    bytes[6] === 0x1a &&
    bytes[7] === 0x0a
  ) {
    return CONTENT_TYPES["image/png"] ?? null;
  }
  if (
    bytes.length >= 12 &&
    bytes[0] === 0x52 &&
    bytes[1] === 0x49 &&
    bytes[2] === 0x46 &&
    bytes[3] === 0x46 &&
    bytes[8] === 0x57 &&
    bytes[9] === 0x45 &&
    bytes[10] === 0x42 &&
    bytes[11] === 0x50
  ) {
    return CONTENT_TYPES["image/webp"] ?? null;
  }
  return null;
}

function validContentType(value: string): { extension: string; mime: string } {
  const normalized = value.toLowerCase().split(";")[0]?.trim() ?? "";
  const type = CONTENT_TYPES[normalized];
  if (!type) {
    throw new HttpError(
      400,
      "INVALID_CLIENT_VISIT_PHOTO",
      "Foto kunjungan harus berupa JPEG, PNG, atau WebP",
    );
  }
  return type;
}

export async function storeClientVisitPhoto(
  logId: string,
  photo: ClientVisitPhotoInput,
): Promise<{ photoHash: string; photoFileName: string; photoContentType: string }> {
  if (
    photo.bytes.byteLength === 0 ||
    photo.bytes.byteLength > MAX_CLIENT_VISIT_PHOTO_BYTES
  ) {
    throw new HttpError(
      400,
      "INVALID_CLIENT_VISIT_PHOTO",
      "Foto kunjungan maksimal 5 MB",
    );
  }
  validContentType(photo.contentType);
  // Magic bytes tetap menjadi sumber kebenaran agar file non-gambar ditolak.
  const type = detectImage(photo.bytes);
  if (!type) {
    throw new HttpError(
      400,
      "INVALID_CLIENT_VISIT_PHOTO",
      "Isi foto kunjungan bukan JPEG, PNG, atau WebP yang valid",
    );
  }
  const fileName = `${logId}.${type.extension}`;
  const directory = resolve(/*turbopackIgnore: true*/ clientVisitPhotoDirectory());
  await mkdir(/*turbopackIgnore: true*/ directory, { recursive: true, mode: 0o700 });
  await writeFile(
    /*turbopackIgnore: true*/ join(/*turbopackIgnore: true*/ directory, fileName),
    photo.bytes,
    { mode: 0o600 },
  );
  return {
    photoHash: createHash("sha256").update(photo.bytes).digest("hex"),
    photoFileName: fileName,
    photoContentType: type.mime,
  };
}

export async function readClientVisitPhoto(input: {
  ctx: TenantContext;
  logId: string;
}): Promise<ClientVisitPhotoFile> {
  if (!isUuid(input.logId)) {
    throw new HttpError(404, "CLIENT_VISIT_NOT_FOUND", "Kunjungan tidak ditemukan");
  }
  const record = await withTenant(input.ctx, (db) =>
    db.clientVisitLog.findFirst({
      where: { id: input.logId },
      select: {
        memberId: true,
        photoFileName: true,
        photoContentType: true,
      },
    }),
  );
  if (!record) {
    const exists = await systemDb().clientVisitLog.findUnique({
      where: { id: input.logId },
      select: { id: true },
    });
    if (exists) {
      throw new HttpError(403, "CLIENT_VISIT_PHOTO_FORBIDDEN", "Foto tidak dapat diakses");
    }
    throw new HttpError(404, "CLIENT_VISIT_NOT_FOUND", "Kunjungan tidak ditemukan");
  }
  const canReview =
    input.ctx.permissions.includes("attendance.read") ||
    input.ctx.permissions.includes("member.manage") ||
    input.ctx.roleKeys.includes("WORKSPACE_OWNER") ||
    input.ctx.roleKeys.includes("WORKSPACE_ADMIN");
  if (record.memberId !== input.ctx.memberId && !canReview) {
    throw new HttpError(403, "CLIENT_VISIT_PHOTO_FORBIDDEN", "Foto tidak dapat diakses");
  }
  if (!record.photoFileName || !FILE_PATTERN.test(record.photoFileName)) {
    throw new HttpError(404, "CLIENT_VISIT_PHOTO_NOT_FOUND", "Foto tidak ditemukan");
  }
  const directory = resolve(/*turbopackIgnore: true*/ clientVisitPhotoDirectory());
  const path = resolve(
    /*turbopackIgnore: true*/ join(/*turbopackIgnore: true*/ directory, basename(record.photoFileName)),
  );
  if (!path.startsWith(`${directory}/`)) {
    throw new HttpError(404, "CLIENT_VISIT_PHOTO_NOT_FOUND", "Foto tidak ditemukan");
  }
  try {
    return {
      bytes: await readFile(/*turbopackIgnore: true*/ path),
      contentType: record.photoContentType ?? "application/octet-stream",
      filename: record.photoFileName,
    };
  } catch {
    throw new HttpError(404, "CLIENT_VISIT_PHOTO_NOT_FOUND", "Foto tidak ditemukan");
  }
}
