import "./env.js";

import { PrismaMariaDb } from "@prisma/adapter-mariadb";

import { PrismaClient } from "./generated/prisma/client.js";

export type AppPrismaClient = PrismaClient;

/**
 * Client runtime memakai akun aplikasi (APP_DATABASE_URL) yang grant-nya
 * dibatasi per tabel: audit_logs hanya SELECT + INSERT.
 */
export function createPrismaClient(databaseUrl?: string): PrismaClient {
  const url = databaseUrl ?? process.env.APP_DATABASE_URL ?? process.env.DATABASE_URL;
  if (!url) {
    throw new Error("APP_DATABASE_URL atau DATABASE_URL wajib diisi");
  }
  const adapter = new PrismaMariaDb(url);
  return new PrismaClient({ adapter });
}

let cached: PrismaClient | undefined;
let monitor: ReturnType<typeof setInterval> | undefined;
let initialization: Promise<void> | undefined;
let checking = false;
let usingStandby = false;
let retired: PrismaClient | undefined;

function failoverUrl(): string | undefined {
  if (process.env.DATABASE_FAILOVER_ENABLED !== "true") return undefined;
  const url = process.env.APP_DATABASE_URL
    ? process.env.APP_DATABASE_FAILOVER_URL
    : process.env.DATABASE_FAILOVER_URL;
  if (!url) throw new Error("URL database failover wajib diisi saat failover diaktifkan");
  return url;
}

export async function isDatabaseWritable(client: PrismaClient): Promise<boolean> {
  try {
    const rows = await client.$queryRaw<Array<{ readOnly: number | bigint }>>`
      SELECT @@global.read_only AS readOnly
    `;
    return rows[0]?.readOnly === 0 || rows[0]?.readOnly === 0n;
  } catch {
    return false;
  }
}

async function checkFailover(url: string): Promise<void> {
  if (checking || usingStandby) return;
  checking = true;
  try {
    const primary = systemDb();
    if (await isDatabaseWritable(primary)) return;
    const standby = createPrismaClient(url);
    if (!(await isDatabaseWritable(standby))) {
      await standby.$disconnect().catch(() => undefined);
      return;
    }
    // Operasi yang sedang berjalan tetap memakai koneksi asal. Tidak ada
    // pengulangan transaksi karena hasil commit sebelumnya bisa tidak diketahui.
    cached = standby;
    usingStandby = true;
    retired = primary;
    console.warn("[database] Beralih ke database cadangan yang writable.");
  } finally {
    checking = false;
  }
}

/**
 * Aktifkan hanya bila replikasi dan fencing/promosi dikelola di luar aplikasi.
 * Setelah berpindah, proses tidak kembali otomatis ke primary yang mungkin tertinggal.
 */
export function initializeDatabase(): Promise<void> {
  if (initialization) return initialization;
  initialization = (async () => {
    const url = failoverUrl();
    if (!url) return;
    await checkFailover(url);
    if (!(await isDatabaseWritable(systemDb()))) {
      throw new Error("Tidak ada database writable yang tersedia");
    }
    monitor = setInterval(() => {
      void checkFailover(url).catch(() => {
        console.warn("[database] Pemeriksaan failover gagal.");
      });
    }, 10_000);
    monitor.unref();
  })().catch((error: unknown) => {
    initialization = undefined;
    throw error;
  });
  return initialization;
}

/**
 * SYSTEM: klien unscoped untuk langkah platform-level (bootstrap user,
 * provisioning workspace yang belum punya tenant, audit writer, test admin).
 * Setiap call site wajib menandai alasannya dengan komentar SYSTEM:.
 */
export function systemDb(): PrismaClient {
  cached ??= createPrismaClient();
  return cached;
}

export async function disconnectPrisma(): Promise<void> {
  if (monitor) clearInterval(monitor);
  monitor = undefined;
  initialization = undefined;
  usingStandby = false;
  if (retired) await retired.$disconnect();
  retired = undefined;
  if (!cached) return;
  await cached.$disconnect();
  cached = undefined;
}
