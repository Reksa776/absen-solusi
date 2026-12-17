/**
 * Helper CSV aman: kutip karakter khusus dan netralkan formula injection
 * (=, +, -, @, tab, CR) agar spreadsheet tidak mengeksekusi isi sel.
 */
export function csvCell(value: unknown): string {
  if (value === null || value === undefined) return "";
  if (typeof value === "number") {
    return Number.isFinite(value) ? String(value) : "";
  }
  if (typeof value === "boolean") return value ? "true" : "false";
  let text = String(value);
  if (/^[=+\-@\t\r]/.test(text)) {
    text = `'${text}`;
  }
  return /[",\r\n]/.test(text) ? `"${text.replaceAll('"', '""')}"` : text;
}

export function csvRow(values: readonly unknown[]): string {
  return values.map(csvCell).join(",");
}

export function csvDocument(header: string, rows: readonly string[]): string {
  return `${[header, ...rows].join("\r\n")}\r\n`;
}
