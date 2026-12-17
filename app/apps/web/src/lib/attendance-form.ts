import { HttpError, MAX_PHOTO_BYTES, type AttendancePhoto, type AttendanceType } from "@absensi/auth";

export function numberField(form: FormData, key: string): number {
  const raw = form.get(key);
  const value = typeof raw === "string" ? Number(raw) : Number.NaN;
  return value;
}

export async function photoField(form: FormData): Promise<AttendancePhoto> {
  const file = form.get("photo");
  if (!(file instanceof File) || file.size === 0) {
    throw new HttpError(400, "INVALID_PHOTO", "Foto wajib dikirim sebagai multipart field photo");
  }
  if (file.size > MAX_PHOTO_BYTES) {
    throw new HttpError(400, "INVALID_PHOTO", "Foto maksimal 5 MB");
  }
  return {
    bytes: new Uint8Array(await file.arrayBuffer()),
    filename: file.name || "photo.jpg",
    contentType: file.type,
  };
}

export function attendanceType(path: string): AttendanceType {
  return path.endsWith("check-out") ? "CHECK_OUT" : "CHECK_IN";
}

/** Parse client_captured_at ISO-8601 dari multipart; kosong berarti null. */
export function clientCapturedAtField(form: FormData): Date | null {
  const raw = form.get("client_captured_at");
  if (raw === null || raw === undefined) return null;
  const text = String(raw).trim();
  if (!text) return null;
  const parsed = new Date(text);
  if (Number.isNaN(parsed.getTime())) {
    throw new HttpError(
      400,
      "INVALID_CLIENT_TIMESTAMP",
      "Format client_captured_at tidak valid (harus ISO-8601)",
    );
  }
  return parsed;
}
