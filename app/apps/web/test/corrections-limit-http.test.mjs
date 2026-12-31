import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { randomInt, randomUUID } from "node:crypto";
import { join } from "node:path";
import test, { after, before } from "node:test";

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
let tenant;
let employee;
let logId;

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

async function submit(token, body, idempotencyKey) {
  const response = await fetch(`${baseUrl}/api/corrections`, {
    method: "POST",
    headers: {
      authorization: `Bearer ${token}`,
      "content-type": "application/json",
      ...(idempotencyKey ? { "idempotency-key": idempotencyKey } : {}),
      connection: "close",
    },
    body: JSON.stringify(body),
  });
  return { response, body: await response.json() };
}

async function getQuota(token) {
  const response = await fetch(`${baseUrl}/api/corrections/quota`, {
    headers: { authorization: `Bearer ${token}`, connection: "close" },
  });
  return { response, body: await response.json() };
}

function validBody(overrides = {}) {
  return {
    requestType: "CHECK_IN",
    requestedTimestamp: "2026-11-18T02:00:00.000Z",
    reason: "Lupa check-in karena jaringan kantor terputus",
    ...overrides,
  };
}

before(async () => {
  db = adminClient();
  await resetDatabase(db);
  tenant = await seedTenant(db, { name: "Correction Limit" });
  employee = await seedMember(db, tenant.tenantId, tenant.roles.EMPLOYEE);
  logId = randomUUID();
  await db.attendanceLog.create({
    data: {
      id: logId,
      tenantId: tenant.tenantId,
      memberId: employee.memberId,
      workDate: new Date("2026-11-18T00:00:00.000Z"),
      type: "CHECK_IN",
      timestampServer: new Date("2026-11-18T01:00:00.000Z"),
      latitude: -6.2,
      longitude: 106.8,
      accuracyMeters: 5,
      distanceMeters: 0,
      isMockLocation: false,
      photoUrl: "",
      photoHash: "",
    },
  });

  const port = 4400 + randomInt(400);
  baseUrl = `http://127.0.0.1:${port}`;
  server = spawn(join(root, "node_modules", ".bin", "next"), ["start", "-p", String(port)], {
    cwd: join(root, "apps", "web"),
    env: {
      ...process.env,
      NODE_ENV: "production",
      S1_RATE_LIMITER: "memory",
      REVISION_MONTHLY_LIMIT: "3",
      REVISION_WINDOW_DAYS: "3650",
      ALLOW_MULTIPLE_ACTIVE_CORRECTIONS: "false",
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
    await new Promise((resolve) => setTimeout(resolve, 1000));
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

test("C-LIM-1: log wajib attendanceLogId, duplikat aktif ditolak, dan kuota bulanan ditegakkan", async () => {
  const missingLog = await submit(employee.token, validBody());
  assert.equal(missingLog.response.status, 400);
  assert.equal(missingLog.body.error.code, "ATTENDANCE_LOG_REQUIRED");
  assert.equal(
    await db.correctionRequest.count({ where: { memberId: employee.memberId } }),
    0,
  );

  const created = await submit(employee.token, validBody({ attendanceLogId: logId }));
  assert.equal(created.response.status, 201);
  assert.equal(created.body.attendanceLogId, logId);

  const duplicate = await submit(
    employee.token,
    validBody({
      attendanceLogId: logId,
      requestedTimestamp: "2026-11-18T03:00:00.000Z",
      reason: "Pengajuan revisi kedua untuk absensi yang sama",
    }),
  );
  assert.equal(duplicate.response.status, 409);
  assert.equal(duplicate.body.error.code, "REVISION_ALREADY_EXISTS");
  assert.equal(
    await db.correctionRequest.count({ where: { memberId: employee.memberId } }),
    1,
  );

  const second = await submit(
    employee.token,
    validBody({
      requestedTimestamp: "2026-11-17T02:00:00.000Z",
      reason: "Pengajuan revisi kedua pada bulan yang sama",
    }),
  );
  assert.equal(second.response.status, 201);

  const third = await submit(
    employee.token,
    validBody({
      requestedTimestamp: "2026-11-16T02:00:00.000Z",
      reason: "Pengajuan revisi ketiga pada bulan yang sama",
    }),
  );
  assert.equal(third.response.status, 201);

  const overLimit = await submit(
    employee.token,
    validBody({
      requestedTimestamp: "2026-11-15T02:00:00.000Z",
      reason: "Pengajuan revisi keempat pada bulan yang sama",
    }),
  );
  assert.equal(overLimit.response.status, 400);
  assert.equal(overLimit.body.error.code, "REVISION_LIMIT_EXCEEDED");
  assert.equal(
    await db.correctionRequest.count({ where: { memberId: employee.memberId } }),
    3,
  );
});

test("C-LIM-2: submit bersamaan tidak dapat melewati kuota bulanan", async () => {
  const racer = await seedMember(db, tenant.tenantId, tenant.roles.EMPLOYEE);
  const results = await Promise.all(
    [1, 2, 3, 4, 5].map((index) =>
      submit(
        racer.token,
        validBody({
          requestedTimestamp: `2026-11-0${index}T02:00:00.000Z`,
          reason: `Pengajuan bersamaan nomor ${index} untuk uji balapan`,
        }),
        randomUUID(),
      ),
    ),
  );
  const created = results.filter((row) => row.response.status === 201);
  const rejected = results.filter((row) => row.response.status === 400);
  assert.equal(created.length, 3, JSON.stringify(results.map((row) => row.body)));
  assert.equal(rejected.length, 2);
  assert.equal(
    rejected.every((row) => row.body.error.code === "REVISION_LIMIT_EXCEEDED"),
    true,
  );
  assert.equal(
    await db.correctionRequest.count({ where: { memberId: racer.memberId } }),
    3,
  );
});

test("C-LIM-3: submit ganda dengan idempotency key sama menghasilkan satu baris", async () => {
  const idem = await seedMember(db, tenant.tenantId, tenant.roles.EMPLOYEE);
  const key = randomUUID();
  const body = validBody({
    requestedTimestamp: "2026-11-12T02:00:00.000Z",
    reason: "Pengajuan ganda dengan kunci idempotensi yang sama",
  });
  const [first, second] = await Promise.all([
    submit(idem.token, body, key),
    submit(idem.token, body, key),
  ]);
  assert.equal(first.response.status, 201, JSON.stringify(first.body));
  assert.equal(second.response.status, 201, JSON.stringify(second.body));
  assert.equal(first.body.id, key);
  assert.equal(second.body.id, key);
  assert.equal(
    await db.correctionRequest.count({ where: { memberId: idem.memberId } }),
    1,
  );
});

test("C-LIM-4: periode payroll FINALIZED mengunci pengajuan revisi", async () => {
  const locked = await seedMember(db, tenant.tenantId, tenant.roles.EMPLOYEE);
  await db.payrollRun.create({
    data: {
      id: randomUUID(),
      tenantId: tenant.tenantId,
      periodYear: 2026,
      periodMonth: 10,
      status: "FINALIZED",
      generatedByMemberId: tenant.ownerMemberId,
    },
  });
  const result = await submit(
    locked.token,
    validBody({
      requestedTimestamp: "2026-10-15T02:00:00.000Z",
      reason: "Pengajuan revisi pada periode payroll yang sudah final",
    }),
  );
  assert.equal(result.response.status, 409);
  assert.equal(result.body.error.code, "PAYROLL_PERIOD_LOCKED");
  assert.equal(
    await db.correctionRequest.count({ where: { memberId: locked.memberId } }),
    0,
  );
});

test("C-LIM-5: endpoint kuota mengembalikan sisa kuota bulanan member", async () => {
  const quotaMember = await seedMember(db, tenant.tenantId, tenant.roles.EMPLOYEE);
  const initial = await getQuota(quotaMember.token);
  assert.equal(initial.response.status, 200);
  assert.deepEqual(initial.body, {
    monthlyLimit: 3,
    usedThisMonth: 0,
    remainingThisMonth: 3,
    windowDays: 3650,
    unlimited: false,
  });

  const created = await submit(
    quotaMember.token,
    validBody({
      requestedTimestamp: "2026-11-11T02:00:00.000Z",
      reason: "Pengajuan untuk memeriksa pengurangan sisa kuota",
    }),
  );
  assert.equal(created.response.status, 201);

  const after = await getQuota(quotaMember.token);
  assert.equal(after.response.status, 200);
  assert.equal(after.body.usedThisMonth, 1);
  assert.equal(after.body.remainingThisMonth, 2);
});
