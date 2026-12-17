import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";

function read(path) {
  return readFileSync(new URL(`../src/app/${path}`, import.meta.url), "utf8");
}

test("kelola admin: halaman khusus owner dan form tambah akun admin", () => {
  const page = read("workspaces/[id]/settings/admin-accounts/page.tsx");
  const forms = readFileSync(
    new URL("../src/components/phase-c-forms.tsx", import.meta.url),
    "utf8",
  );
  const sidebar = read("workspaces/[id]/workspace-sidebar.tsx");

  assert.match(page, /requirePagePermission\("workspace\.manage"\)/);
  assert.match(page, /listAdminAccounts/);
  assert.match(page, /Kelola Admin/);
  assert.match(
    sidebar,
    /slug: "settings\/admin-accounts", label: "Akun Admin", permission: "workspace\.manage"/,
  );

  assert.match(forms, /Tambah akun admin baru/);
  assert.match(forms, /\/api\/workspaces\/\$\{workspaceId\}\/admin-accounts/);
  assert.match(forms, /minLength=\{12\}/);
  assert.match(forms, /WORKSPACE_OWNER/);
  assert.match(forms, /WORKSPACE_ADMIN/);
  assert.match(forms, /role="alert"/);
  assert.match(forms, /role="status"/);
  assert.match(forms, /Menambah…/);
  assert.match(forms, /promoteExisting: true/);
  assert.match(forms, /ALREADY_MEMBER/);
});
