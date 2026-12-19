export async function register() {
  // Server produksi memakai server.mjs. Jalankan juga saat next dev.
  if (process.env.NEXT_RUNTIME === "nodejs" && process.env.NODE_ENV === "development") {
    const { initializeDatabase } = await import("@absensi/database");
    await initializeDatabase();
  }
}
