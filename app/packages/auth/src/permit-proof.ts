import { createHash, randomUUID } from "node:crypto";
import { mkdir, readFile, writeFile } from "node:fs/promises";
import { basename, join, resolve } from "node:path";

import { isUuid, systemDb, withTenant, type TenantContext } from "@absensi/database";

import { HttpError } from "./http.js";

export const MAX_PERMIT_PROOF_BYTES = 5 * 1024 * 1024;
const CONTENT_TYPES: Record<string, { extension: string; mime: string }> = {
  "image/jpeg": { extension: "jpg", mime: "image/jpeg" },
  "image/png": { extension: "png", mime: "image/png" },
  "image/webp": { extension: "webp", mime: "image/webp" },
  "application/pdf": { extension: "pdf", mime: "application/pdf" },
};
const FILE_PATTERN = /^[0-9a-f-]{36}\.(jpg|png|webp|pdf)$/;

export type PermitProofInput = {
  bytes: Uint8Array;
  contentType: string;
  filename: string;
};

export type PermitProofFile = {
  bytes: Uint8Array;
  contentType: string;
  filename: string;
};

export function permitProofDirectory(): string {
  return process.env.PERMIT_PROOF_DIR ?? join(/*turbopackIgnore: true*/ process.cwd(), "storage", "permits");
}

function detectProof(bytes: Uint8Array): { extension: string; mime: string } | null {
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
  if (bytes.length >= 5 && bytes[0] === 0x25 && bytes[1] === 0x50 && bytes[2] === 0x44 && bytes[3] === 0x46 && bytes[4] === 0x2d) {
    return CONTENT_TYPES["application/pdf"] ?? null;
  }
  return null;
}

function validContentType(value: string): { extension: string; mime: string } {
  const normalized = value.toLowerCase().split(";")[0]?.trim() ?? "";
  const type = CONTENT_TYPES[normalized];
  if (!type) {
    throw new HttpError(
      400,
      "INVALID_PROOF",
      "Bukti izin harus berupa JPEG, PNG, WebP, atau PDF",
    );
  }
  return type;
}

export async function storePermitProof(
  id: string,
  proof: PermitProofInput,
): Promise<{ proofHash: string; proofFileName: string; proofContentType: string }> {
  if (proof.bytes.byteLength === 0 || proof.bytes.byteLength > MAX_PERMIT_PROOF_BYTES) {
    throw new HttpError(400, "INVALID_PROOF", "Bukti izin maksimal 5 MB");
  }
  validContentType(proof.contentType);
  const type = detectProof(proof.bytes);
  if (!type) {
    throw new HttpError(
      400,
      "INVALID_PROOF",
      "Isi bukti izin bukan JPEG, PNG, WebP, atau PDF yang valid",
    );
  }
  const filename = `${id}.${type.extension}`;
  const directory = resolve(/*turbopackIgnore: true*/ permitProofDirectory());
  await mkdir(/*turbopackIgnore: true*/ directory, { recursive: true, mode: 0o700 });
  await writeFile(
    /*turbopackIgnore: true*/ join(/*turbopackIgnore: true*/ directory, filename),
    proof.bytes,
    { mode: 0o600 },
  );
  return {
    proofHash: createHash("sha256").update(proof.bytes).digest("hex"),
    proofFileName: filename,
    proofContentType: type.mime,
  };
}

/**
 * Bukti hanya dapat dibaca oleh pemilik izin atau reviewer tenant yang sama.
 * Nama file berasal dari kolom proof_file_name yang sudah divalidasi pola.
 */
export async function readPermitProof(input: {
  ctx: TenantContext;
  permitId: string;
}): Promise<PermitProofFile> {
  if (!isUuid(input.permitId)) {
    throw new HttpError(404, "PERMIT_NOT_FOUND", "Izin kerja tidak ditemukan");
  }
  const record = await withTenant(input.ctx, (db) =>
    db.workPermit.findFirst({
      where: { id: input.permitId },
      select: {
        memberId: true,
        proofFileName: true,
        proofContentType: true,
      },
    }),
  );
  if (!record) {
    const exists = await systemDb().workPermit.findUnique({
      where: { id: input.permitId },
      select: { id: true },
    });
    if (exists) {
      throw new HttpError(403, "PROOF_FORBIDDEN", "Bukti tidak dapat diakses");
    }
    throw new HttpError(404, "PERMIT_NOT_FOUND", "Izin kerja tidak ditemukan");
  }

  const canReview =
    input.ctx.permissions.includes("correction.review") ||
    input.ctx.permissions.includes("member.manage") ||
    input.ctx.roleKeys.includes("WORKSPACE_OWNER") ||
    input.ctx.roleKeys.includes("WORKSPACE_ADMIN") ||
    input.ctx.roleKeys.includes("HR");
  if (record.memberId !== input.ctx.memberId && !canReview) {
    throw new HttpError(403, "PROOF_FORBIDDEN", "Bukti tidak dapat diakses");
  }
  if (!record.proofFileName || !FILE_PATTERN.test(record.proofFileName)) {
    throw new HttpError(404, "PROOF_NOT_FOUND", "Bukti tidak ditemukan");
  }

  const directory = resolve(/*turbopackIgnore: true*/ permitProofDirectory());
  const path = resolve(
    /*turbopackIgnore: true*/ join(/*turbopackIgnore: true*/ directory, basename(record.proofFileName)),
  );
  if (!path.startsWith(`${directory}/`)) {
    throw new HttpError(404, "PROOF_NOT_FOUND", "Bukti tidak ditemukan");
  }
  const extension = record.proofFileName.slice(record.proofFileName.lastIndexOf(".") + 1);
  const mime =
    record.proofContentType ??
    CONTENT_TYPES[`image/${extension}`]?.mime ??
    (extension === "pdf" ? "application/pdf" : "application/octet-stream");
  try {
    return {
      bytes: await readFile(/*turbopackIgnore: true*/ path),
      contentType: mime,
      filename: record.proofFileName,
    };
  } catch {
    throw new HttpError(404, "PROOF_NOT_FOUND", "Bukti tidak ditemukan");
  }
}

export function newPermitId(): string {
  return randomUUID();
}
