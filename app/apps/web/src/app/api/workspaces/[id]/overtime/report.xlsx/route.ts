import ExcelJS from "exceljs";
import { getOvertimeReport, requirePermission } from "@absensi/auth";
import { handleRouteError } from "@/lib/api";

export const dynamic = "force-dynamic";
export const runtime = "nodejs";

export async function GET(request: Request, context: { params: Promise<{ id: string }> }): Promise<Response> {
  try {
    const { ctx } = await requirePermission(request, "correction.review");
    const { id } = await context.params;
    const query = new URL(request.url).searchParams;
    const from = query.get("from") ?? "";
    const to = query.get("to") ?? "";
    const rows = await getOvertimeReport({ ctx, workspaceId: id, from, to, status: query.get("status") || undefined });
    const workbook = new ExcelJS.Workbook();
    const sheet = workbook.addWorksheet("Laporan lembur");
    sheet.columns = [
      { header: "Karyawan", key: "name", width: 28 }, { header: "Divisi", key: "division", width: 25 },
      { header: "Tanggal", key: "date", width: 14 }, { header: "Mulai", key: "start", width: 12 },
      { header: "Selesai", key: "end", width: 12 }, { header: "Menit", key: "minutes", width: 12 },
      { header: "Status", key: "status", width: 16 }, { header: "Alasan", key: "reason", width: 55 },
    ];
    sheet.getRow(1).font = { bold: true };
    for (const row of rows) sheet.addRow({ name: row.memberName, division: row.divisionName ?? "", date: row.date,
      start: row.startTime, end: row.endTime, minutes: row.durationMinutes, status: row.status, reason: row.reason });
    sheet.views = [{ state: "frozen", ySplit: 1 }];
    const buffer = await workbook.xlsx.writeBuffer();
    return new Response(new Uint8Array(buffer), { headers: {
      "content-type": "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
      "content-disposition": `attachment; filename="lembur-${from}-${to}.xlsx"`, "cache-control": "private, no-store",
    } });
  } catch (error) { return handleRouteError(error); }
}
