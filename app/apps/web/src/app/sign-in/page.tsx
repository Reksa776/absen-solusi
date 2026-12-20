import { sessionCookieName, validateSession } from "@absensi/auth";
import { cookies } from "next/headers";
import { redirect } from "next/navigation";

import { SignInForm } from "./sign-in-form";
import { BrandMark } from "@/components/brand-mark";
import { apkInfo } from "@/lib/mobile-release";

export const dynamic = "force-dynamic";

export default async function SignInPage() {
  const token = (await cookies()).get(sessionCookieName())?.value;
  if (token && (await validateSession(token))) redirect("/");
  const hasAndroidRelease = apkInfo() !== null;

  return (
    <main className="auth-shell">
      <section className="auth-form">
        <div className="auth-card">
          <div className="site-mark-mobile">
            <BrandMark />
            <div className="site-brand-copy">
              <strong>Solusi Sejalan</strong>
              <span>Portal Absensi &amp; Kunjungan</span>
            </div>
          </div>
          <h1 className="auth-heading">Masuk Akun</h1>
          <p className="auth-sub">Gunakan akun workspace Anda untuk melanjutkan.</p>
          <SignInForm />
          <p className="auth-note">
            Akses web khusus Admin/HR. Karyawan melakukan absensi melalui aplikasi
            Android.
          </p>
          {hasAndroidRelease ? (
            <a
              className="btn btn--secondary btn--block"
              href="/api/mobile/apk/latest"
              download
              style={{ marginTop: "0.75rem" }}
            >
              Unduh aplikasi Android terbaru
            </a>
          ) : null}
        </div>
      </section>
    </main>
  );
}
