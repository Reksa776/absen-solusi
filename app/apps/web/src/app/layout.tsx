import type { Metadata } from "next";
import type { ReactNode } from "react";

import { SessionKeepAlive } from "@/components/session-keepalive";

import "./globals.css";

export const metadata: Metadata = {
  title: "Solusi Sejalan | Portal Absensi & Kunjungan",
  description: "Portal kehadiran dan kunjungan karyawan Solusi Sejalan",
};

export default function RootLayout({ children }: { children: ReactNode }) {
  return (
    <html lang="id">
      <head>
        <link
          rel="preload"
          href="/fonts/plus-jakarta-sans-latin.woff2"
          as="font"
          type="font/woff2"
          crossOrigin="anonymous"
        />
        <link
          rel="preload"
          href="/fonts/inter-latin.woff2"
          as="font"
          type="font/woff2"
          crossOrigin="anonymous"
        />
      </head>
      <body>
        <SessionKeepAlive />
        {children}
      </body>
    </html>
  );
}
