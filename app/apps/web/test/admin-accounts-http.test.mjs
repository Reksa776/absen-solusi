import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { randomInt, randomUUID } from "node:crypto";
import { join } from "node:path";
import test, { after, before } from "node:test";

import { verifyPassword } from "@absensi/auth";
import {
  adminClient,
  resetDatabase,
  seedMember,
  seedTenant,
} from "../../../packages/auth/dist/test-support.js";

const root = new URL("../../../", import.meta.url).pathname;

let db;
let server;
let baseUrl;
let tenantA;
let tenantB;
let employee;

async function waitForReady() {
  const deadline = Date.now() + 40_000;
  while (Date.now() < deadline) {
    try {
      const response = await fetch(`${baseUrl}/api/health/ready`, {
        headers: { connection: "close" },
      });
      if (response.status === 200) return;
    } catch {
      // server belum listen
    }
    await new Promise((resolve) => setTimeout(resolve, 250));
  }
  throw new Error("Next server tidak siap dalam 40 detik");
}

async function send(path, token, method = "GET", body) {
  const response = await fetch(`${baseUrl}${path}`, {
    method,
    headers: {
      authorization: `Bearer ${token}`,
      ...(body === undefined ? {} : { "content-type": "application/json" }),
      connection: "close",
    },
    ...(body === undefined ? {} : { body: JSON.stringify(body) }),
  });
  return { response, body: await response.json().catch(() => ({})) };
}

before(async () => {
  db = adminClient();
  await resetDatabase(db);
  tenantA = await seedTenant(db, { name: "Admin Accounts A" });
  tenantB = await seedTenant(db, { name: "Admin Accounts B" });
  employee = await seedMember(db, tenantA.tenantId, tenantA.roles.EMPLOYEE);

  const port = 4450 + randomInt(80);
  baseUrl = `http://127.0.0.1:${port}`;
  server = spawn(join(root, "node_modules", ".bin", "next"), ["start", "-p", String(port)], {
    cwd: join(root, "apps", "web"),
    env: {
      ...process.env,
      NODE_ENV: "production",
      S1_RATE_LIMITER: "memory",
    },
    stdio: ["ignore", "pipe", "pipe"],
    detached: true,
  });
  server.stdout.on("data", (chunk) => process.stderr.write(chunk));
  server.stderr.on("data", (chunk) => process.stderr.write(chunk));
  await waitForReady();
});

after(async () => {
  if (server?.pid) {
    try {
      process.kill(-server.pid, "SIGTERM");
    } catch {
      // sudah berhenti
    }
    await new Promise((resolve) => setTimeout(resolve, 500));
    try {
      process.kill(-server.pid, "SIGKILL");
    } catch {
      // sudah berhenti
    }
    server.stdout?.destroy();
    server.stderr?.destroy();
  }
  if (db) await db.$disconnect();
});

test("admin accounts: owner-only, validasi, hash Argon2id, audit, dan isolasi tenant", async () => {
  const url = `/api/workspaces/${tenantA.tenantId}/admin-accounts`;
  const email = `admin-baru-${randomUUID()}@test.local`;
  const password = "PasswordKuat123!";

  const listOwner = await send(url, tenantA.ownerToken);
  assert.equal(listOwner.response.status, 200, JSON.stringify(listOwner.body));
  assert.ok(
    listOwner.body.accounts.some((account) =>
      account.roleKeys.includes("WORKSPACE_OWNER"),
    ),
  );

  const listEmployee = await send(url, employee.token);
  assert.equal(listEmployee.response.status, 403);

  const listForeign = await send(url, tenantB.ownerToken);
  assert.equal(listForeign.response.status, 403);

  const created = await send(url, tenantA.ownerToken, "POST", {
    name: "Admin Baru",
    email,
    password,
    role: "WORKSPACE_ADMIN",
  });
  assert.equal(created.response.status, 201, JSON.stringify(created.body));
  assert.equal(created.body.created, true);
  assert.equal(created.body.roleKey, "WORKSPACE_ADMIN");
  assert.deepEqual(created.body.roleKeys, ["WORKSPACE_ADMIN"]);

  const stored = await db.user.findUnique({ where: { email } });
  assert.ok(stored);
  assert.match(stored.passwordHash, /^\$argon2id\$/);
  assert.equal(await verifyPassword(stored.passwordHash, password), true);

  const membership = await db.workspaceMember.findUnique({
    where: { tenantId_userId: { tenantId: tenantA.tenantId, userId: stored.id } },
    include: { roles: { include: { role: true } } },
  });
  assert.equal(membership?.status, "ACTIVE");
  assert.deepEqual(
    membership?.roles.map((assignment) => assignment.role.key),
    ["WORKSPACE_ADMIN"],
  );

  const audit = await db.auditLog.findFirst({
    where: {
      tenantId: tenantA.tenantId,
      action: "admin_account.create",
      resourceId: created.body.memberId,
    },
  });
  assert.ok(audit);
  assert.equal(audit.metadata.email, email);
  assert.equal(audit.metadata.password, undefined);

  const duplicate = await send(url, tenantA.ownerToken, "POST", {
    name: "Admin Duplikat",
    email,
    password,
    role: "WORKSPACE_ADMIN",
  });
  assert.equal(duplicate.response.status, 409);
  assert.equal(duplicate.body.error.code, "EMAIL_ALREADY_EXISTS");

  const shortPassword = await send(url, tenantA.ownerToken, "POST", {
    name: "Admin Pendek",
    email: `pendek-${randomUUID()}@test.local`,
    password: "pendek",
    role: "WORKSPACE_ADMIN",
  });
  assert.equal(shortPassword.response.status, 400);
  assert.equal(shortPassword.body.error.code, "INVALID_PASSWORD");

  const invalidRole = await send(url, tenantA.ownerToken, "POST", {
    name: "Admin Salah Role",
    email: `salah-${randomUUID()}@test.local`,
    password,
    role: "EMPLOYEE",
  });
  assert.equal(invalidRole.response.status, 400);
  assert.equal(invalidRole.body.error.code, "INVALID_ROLE");

  const employeeCreate = await send(url, employee.token, "POST", {
    name: "Admin Liar",
    email: `liar-${randomUUID()}@test.local`,
    password,
    role: "WORKSPACE_ADMIN",
  });
  assert.equal(employeeCreate.response.status, 403);

  const foreignCreate = await send(url, tenantB.ownerToken, "POST", {
    name: "Admin Asing",
    email: `asing-${randomUUID()}@test.local`,
    password,
    role: "WORKSPACE_ADMIN",
  });
  assert.equal(foreignCreate.response.status, 404);

  const existingMember = await send(url, tenantA.ownerToken, "POST", {
    name: "Promosi Tanpa Opsi",
    email: employee.email,
    password,
    role: "HR",
  });
  assert.equal(existingMember.response.status, 409);
  assert.equal(existingMember.body.error.code, "ALREADY_MEMBER");

  const promoted = await send(url, tenantA.ownerToken, "POST", {
    email: employee.email,
    role: "HR",
    promoteExisting: true,
  });
  assert.equal(promoted.response.status, 200, JSON.stringify(promoted.body));
  assert.equal(promoted.body.promoted, true);
  assert.equal(promoted.body.memberId, employee.memberId);

  const promotedRoles = await db.memberRole.findMany({
    where: { tenantId: tenantA.tenantId, memberId: employee.memberId },
    include: { role: true },
  });
  assert.deepEqual(
    promotedRoles.map((assignment) => assignment.role.key),
    ["HR"],
  );
  assert.ok(
    await db.auditLog.findFirst({
      where: {
        tenantId: tenantA.tenantId,
        action: "admin_account.promote",
        resourceId: employee.memberId,
      },
    }),
  );

  const listAfter = await send(url, tenantA.ownerToken);
  assert.equal(listAfter.response.status, 200);
  assert.ok(
    listAfter.body.accounts.some(
      (account) => account.email === employee.email && account.roleKeys.includes("HR"),
    ),
  );
  assert.ok(
    listAfter.body.accounts.some((account) => account.email === email),
  );

  const oldSession = await send("/api/auth/me", employee.token);
  assert.equal(oldSession.response.status, 401);
});
