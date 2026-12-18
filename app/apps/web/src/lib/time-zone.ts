export const DEFAULT_TIME_ZONE = "Asia/Jakarta";

export function datePartsAtTimeZone(
  value: Date = new Date(),
  timeZone = DEFAULT_TIME_ZONE,
): { year: number; month: number; day: number } {
  const parts = new Intl.DateTimeFormat("en-CA", {
    timeZone,
    year: "numeric",
    month: "2-digit",
    day: "2-digit",
  }).formatToParts(value);
  const part = (type: "year" | "month" | "day") =>
    Number(parts.find((item) => item.type === type)?.value);
  return { year: part("year"), month: part("month"), day: part("day") };
}

export function dateKeyAtTimeZone(
  value: Date = new Date(),
  timeZone = DEFAULT_TIME_ZONE,
): string {
  const { year, month, day } = datePartsAtTimeZone(value, timeZone);
  return `${year}-${String(month).padStart(2, "0")}-${String(day).padStart(2, "0")}`;
}

export function timeZoneLabel(timeZone?: string | null): string {
  switch (timeZone) {
    case "Asia/Jakarta":
      return "WIB";
    case "Asia/Makassar":
      return "WITA";
    case "Asia/Jayapura":
      return "WIT";
    default:
      return timeZone?.trim() || "WIB";
  }
}
