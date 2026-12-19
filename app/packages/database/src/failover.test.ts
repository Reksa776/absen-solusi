import assert from "node:assert/strict";
import test from "node:test";

import { isDatabaseWritable } from "./client.js";
import type { PrismaClient } from "./generated/prisma/client.js";

function clientWith(value: number | bigint): PrismaClient {
  return { $queryRaw: async () => [{ readOnly: value }] } as unknown as PrismaClient;
}

test("hanya database yang writable dapat dipilih", async () => {
  assert.equal(await isDatabaseWritable(clientWith(0)), true);
  assert.equal(await isDatabaseWritable(clientWith(0n)), true);
  assert.equal(await isDatabaseWritable(clientWith(1)), false);
  const unavailable = {
    $queryRaw: async () => { throw new Error("offline"); },
  } as unknown as PrismaClient;
  assert.equal(await isDatabaseWritable(unavailable), false);
});
