/**
 * Helper tanggal kalender mengikuti timezone kantor/pola kerja. Nilai tanggal
 * disimpan sebagai tengah malam UTC dari tanggal lokal (workDate), sehingga
 * perhitungan tidak boleh memakai getUTC* dari instant mentah.
 */

function zonedParts(date: Date, timeZone: string): {
  year: number;
  month: number;
  day: number;
  hour: number;
  minute: number;
  second: number;
} {
  try {
    const parts = new Intl.DateTimeFormat("en-GB", {
      timeZone,
      hour12: false,
      year: "numeric",
      month: "2-digit",
      day: "2-digit",
      hour: "2-digit",
      minute: "2-digit",
      second: "2-digit",
    }).formatToParts(date);
    const value = (type: string) => Number(parts.find((part) => part.type === type)?.value ?? "0");
    return {
      year: value("year"),
      month: value("month"),
      day: value("day"),
      hour: value("hour") % 24,
      minute: value("minute"),
      second: value("second"),
    };
  } catch {
    // Timezone tidak valid: fallback ke UTC agar tidak melempar 500.
    return {
      year: date.getUTCFullYear(),
      month: date.getUTCMonth() + 1,
      day: date.getUTCDate(),
      hour: date.getUTCHours(),
      minute: date.getUTCMinutes(),
      second: date.getUTCSeconds(),
    };
  }
}

function pad2(value: number): string {
  return String(value).padStart(2, "0");
}

/** Tanggal lokal `YYYY-MM-DD` pada timezone tertentu untuk instant UTC. */
export function zonedDateKey(instant: Date, timeZone: string): string {
  const parts = zonedParts(instant, timeZone);
  return `${parts.year}-${pad2(parts.month)}-${pad2(parts.day)}`;
}

/** Ubah kunci tanggal lokal menjadi Date tengah malam UTC (representasi workDate). */
export function dayKeyToDate(dayKey: string): Date {
  return new Date(`${dayKey}T00:00:00.000Z`);
}

export function addDaysToDayKey(dayKey: string, days: number): string {
  const date = dayKeyToDate(dayKey);
  date.setUTCDate(date.getUTCDate() + days);
  return date.toISOString().slice(0, 10);
}

/** Selisih hari kalender: laterKey - earlierKey. */
export function dayKeyDiff(laterKey: string, earlierKey: string): number {
  return Math.round(
    (dayKeyToDate(laterKey).getTime() - dayKeyToDate(earlierKey).getTime()) / 86_400_000,
  );
}

/**
 * Instant UTC untuk pukul 00:00 waktu lokal pada tanggal dan timezone tertentu.
 * Dipakai untuk batas bulan (kuota revisi) mengikuti kalender kantor.
 */
export function zonedStartOfDayUtc(dayKey: string, timeZone: string): Date {
  const [year, month, day] = dayKey.split("-").map(Number);
  const localMidnightAsUtc = Date.UTC(year ?? 1970, (month ?? 1) - 1, day ?? 1);
  const parts = zonedParts(new Date(localMidnightAsUtc), timeZone);
  const offset =
    Date.UTC(parts.year, parts.month - 1, parts.day, parts.hour, parts.minute, parts.second) -
    localMidnightAsUtc;
  let result = new Date(localMidnightAsUtc - offset);
  // Koreksi sekali untuk transisi DST di sekitar tengah malam lokal.
  for (let attempt = 0; attempt < 2; attempt += 1) {
    if (zonedDateKey(result, timeZone) === dayKey) break;
    result = new Date(result.getTime() + (zonedDateKey(result, timeZone) < dayKey ? 3_600_000 : -3_600_000));
  }
  return result;
}
