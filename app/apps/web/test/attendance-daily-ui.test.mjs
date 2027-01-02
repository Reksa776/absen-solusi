import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";

function read(path) {
  return readFileSync(new URL(`../src/app/${path}`, import.meta.url), "utf8");
}

test("kehadiran harian: quick filter status, counter, dan break down API sinkron", () => {
  const page = read("workspaces/[id]/attendance/page.tsx");
  const route = read("api/workspaces/[id]/attendance/route.ts");
  const auth = readFileSync(
    new URL("../../../packages/auth/src/daily-attendance.ts", import.meta.url),
    "utf8",
  );

  assert.match(page, /getDailyAttendanceOverview/);
  assert.match(page, /quick-tabs/);
  for (const label of ["Semua", "Hadir", "Tidak Masuk / Belum Absen", "Cuti", "Izin", "Libur"]) {
    assert.match(page, new RegExp(`label: "${label}"`));
  }
  assert.match(page, /quick-tab-count/);
  assert.match(page, /breakdown\.present/);
  assert.match(page, /breakdown\.checkedOutCount/);
  assert.match(page, /breakdown\.absent/);
  assert.match(page, /breakdown\.leave/);
  assert.match(page, /breakdown\.permission/);
  assert.match(page, /breakdown\.holiday/);

  assert.match(route, /getDailyAttendanceOverview/);
  assert.match(route, /breakdown: overview\.breakdown/);
  assert.match(route, /workMode: url\.searchParams\.get\("workMode"\)/);

  for (const key of ["present", "absent", "leave", "permission", "holiday", "checkedOutCount"]) {
    assert.match(auth, new RegExp(`${key}: 0`));
  }
});

test("kehadiran harian: kolom masuk/keluar rapi dan badge status non-presensi", () => {
  const page = read("workspaces/[id]/attendance/page.tsx");
  const detail = read("workspaces/[id]/attendance/attendance-detail.tsx");
  const statusAction = read("workspaces/[id]/attendance/status-action.tsx");

  assert.match(page, /Lokasi masuk/);
  assert.match(page, /Lokasi keluar/);
  assert.match(page, /workModeBadgeClass\(checkIn\.workMode\)/);
  assert.match(page, /workModeBadgeClass\(checkOut\.workMode\)/);
  assert.match(page, /Telat \{lateDuration\(checkIn\.lateSeconds\)\}/);
  assert.match(page, /badge badge--blue">Cuti/);
  assert.match(page, /badge badge--violet/);
  assert.match(page, /badge badge--neutral">Libur/);
  assert.match(page, /Belum keluar/);
  assert.match(page, /AttendanceDetail/);
  assert.match(page, /AttendanceStatusAction/);
  assert.match(detail, /Lihat Detail/);
  assert.match(statusAction, /Catat status/);
});
