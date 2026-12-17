import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";

function read(path) {
  return readFileSync(new URL(`../src/app/${path}`, import.meta.url), "utf8");
}

test("Data Karyawan: role admin dikecualikan hanya pada daftar karyawan", () => {
  const page = read("workspaces/[id]/members/page.tsx");
  const api = read("api/workspaces/[id]/members/route.ts");
  const adminPage = read("workspaces/[id]/settings/admin-accounts/page.tsx");

  assert.match(page, /excludeAdminRoles:\s*true/);
  assert.match(api, /excludeAdminRoles:\s*true/);
  assert.match(page, /offset/);
  assert.match(page, /Berikutnya/);
  assert.match(page, /Sebelumnya/);
  assert.match(adminPage, /listAdminAccounts/);
});
