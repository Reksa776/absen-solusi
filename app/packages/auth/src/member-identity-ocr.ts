import { detectWorkPlanImageMimeType } from "./work-plan-image-parser.js";
import { HttpError } from "./http.js";

export function parseIdentityCardText(text: string): Record<string, string> {
  const lines = text.toUpperCase().split(/\r?\n/).map((line) => line.trim()).filter(Boolean);
  const value = (label: RegExp) => {
    const index = lines.findIndex((line) => label.test(line));
    if (index < 0) return "";
    const line = lines[index] ?? "";
    return line.replace(label, "").replace(/^[\s:;|.]+/, "").trim() || "";
  };
  const result: Record<string, string> = {};
  const nik = value(/^N[I1]K\b/).replace(/\s/g, "").match(/\d{16}/)?.[0];
  if (nik) { result.identityNumber = nik; result.identityType = "KTP"; }
  const name = value(/^NAMA\b/);
  if (name) result.name = name.slice(0, 120);
  const birth = value(/^TEMPAT\s*[/,.-]?\s*(?:TGL|TANGGAL)\s*LAHIR\b/);
  const birthMatch = birth.match(/^(.*?)[,\s]+(\d{2})[-/.](\d{2})[-/.](\d{4})$/);
  if (birthMatch) {
    result.birthPlace = (birthMatch[1] ?? "").trim();
    const date = `${birthMatch[4]}-${birthMatch[3]}-${birthMatch[2]}`;
    const parsed = new Date(`${date}T00:00:00Z`);
    if (!Number.isNaN(parsed.getTime()) && parsed.toISOString().slice(0, 10) === date) result.birthDate = date;
  }
  const gender = value(/^JENIS\s*KELAMIN\b/);
  if (/PEREMPUAN|WANITA/.test(gender)) result.gender = "FEMALE";
  else if (/LAKI/.test(gender)) result.gender = "MALE";
  const blood = value(/^GOL(?:ONGAN)?\.?\s*DARAH\b/).match(/\b(AB|A|B|O)\b/)?.[1];
  if (blood) result.bloodType = blood;
  const religion = value(/^AGAMA\b/);
  const religions: Record<string, string> = { ISLAM: "Islam", KRISTEN: "Kristen", KATOLIK: "Katolik", HINDU: "Hindu", BUDDHA: "Buddha", KONGHUCU: "Konghucu" };
  if (religions[religion]) result.religion = religions[religion];
  const marital = value(/^STATUS\s*PERKAWINAN\b/);
  const statuses: Record<string, string> = { "BELUM KAWIN": "Belum menikah", KAWIN: "Menikah", "CERAI HIDUP": "Cerai hidup", "CERAI MATI": "Cerai mati" };
  if (statuses[marital]) result.maritalStatus = statuses[marital];
  const address = value(/^ALAMAT\b/);
  if (address) result.identityAddress = address.slice(0, 5000);
  const province = value(/^PROVINSI\b/);
  if (province) result.identityProvince = province.slice(0, 100);
  const city = value(/^(?:KABUPATEN|KOTA)\b/);
  if (city) result.identityCity = city.slice(0, 120);
  return result;
}

export async function extractMemberIdentity(image: Buffer): Promise<Record<string, string>> {
  if (image.length > 5 * 1024 * 1024 || !detectWorkPlanImageMimeType(image)) {
    throw new HttpError(400, "INVALID_IMAGE", "Unggah gambar JPG, PNG, atau WebP maksimal 5 MB.");
  }
  let worker: Awaited<ReturnType<typeof import("tesseract.js").createWorker>> | undefined;
  try {
    const { createWorker } = await import("tesseract.js");
    worker = await createWorker(["ind", "eng"], 1, { logger: () => {}, errorHandler: () => {} });
    const { data } = await worker.recognize(image);
    return parseIdentityCardText(data.text);
  } catch {
    throw new HttpError(503, "OCR_UNAVAILABLE", "Pembacaan KTP gagal. Coba gambar yang lebih jelas atau isi manual.");
  } finally { if (worker) await worker.terminate(); }
}
