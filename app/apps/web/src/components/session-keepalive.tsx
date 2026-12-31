"use client";

import { useEffect } from "react";

const CSRF_COOKIE = "aos_csrf";
const REFRESH_INTERVAL_MS = 6 * 60 * 60 * 1000;

function readCookie(name: string): string | null {
  const match = document.cookie.match(new RegExp(`(?:^|; )${name}=([^;]*)`));
  return match ? decodeURIComponent(match[1] ?? "") : null;
}

/**
 * Silent renewal sesi web: memanggil /api/auth/refresh secara berkala dan
 * saat tab kembali aktif. Tidak pernah memaksa logout; bila server tidak
 * dapat dijangkau, sesi lokal dibiarkan apa adanya.
 */
export function SessionKeepAlive() {
  useEffect(() => {
    let lastRefresh = Date.now();

    async function refresh() {
      const token = readCookie(CSRF_COOKIE);
      if (!token) return;
      try {
        const response = await fetch("/api/auth/refresh", {
          method: "POST",
          credentials: "same-origin",
          cache: "no-store",
          headers: { "x-csrf-token": token },
        });
        if (response.ok) lastRefresh = Date.now();
      } catch {
        // Gangguan jaringan: jangan hapus sesi, coba lagi nanti.
      }
    }

    void refresh();
    const timer = window.setInterval(() => void refresh(), REFRESH_INTERVAL_MS);
    const onVisible = () => {
      if (document.visibilityState !== "visible") return;
      if (Date.now() - lastRefresh >= REFRESH_INTERVAL_MS) void refresh();
    };
    document.addEventListener("visibilitychange", onVisible);
    return () => {
      window.clearInterval(timer);
      document.removeEventListener("visibilitychange", onVisible);
    };
  }, []);

  return null;
}
