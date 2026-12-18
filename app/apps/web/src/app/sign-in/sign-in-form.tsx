"use client";

import { useRouter } from "next/navigation";
import { useState, type FormEvent } from "react";

const CSRF_COOKIE = "aos_csrf";

function readCookie(name: string): string | null {
  const match = document.cookie.match(new RegExp(`(?:^|; )${name}=([^;]*)`));
  return match ? decodeURIComponent(match[1] ?? "") : null;
}

async function ensureCsrfToken(): Promise<string> {
  const existing = readCookie(CSRF_COOKIE);
  if (existing) return existing;
  const response = await fetch("/api/auth/csrf", { credentials: "same-origin" });
  const body = (await response.json()) as { csrfToken?: string };
  if (!body.csrfToken) throw new Error("Gagal memperoleh token CSRF");
  return body.csrfToken;
}

export function SignInForm() {
  const router = useRouter();
  const [email, setEmail] = useState("");
  const [password, setPassword] = useState("");
  const [showPassword, setShowPassword] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);
  const [challengeToken, setChallengeToken] = useState<string | null>(null);
  const [code, setCode] = useState("");

  async function onSubmit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    setBusy(true);
    setError(null);
    try {
      const csrfToken = await ensureCsrfToken();
      const response = await fetch("/api/auth/login", {
        method: "POST",
        credentials: "same-origin",
        headers: { "content-type": "application/json", "x-csrf-token": csrfToken },
        body: JSON.stringify({ email, password }),
      });
      const body = (await response.json()) as {
        error?: { message?: string };
        requiresTwoFactor?: boolean;
        challengeToken?: string;
        redirectTo?: string | null;
      };
      if (response.status === 202 && body.requiresTwoFactor && body.challengeToken) {
        setChallengeToken(body.challengeToken);
        setCode("");
        return;
      }
      if (!response.ok) {
        setError(body.error?.message ?? "Gagal masuk");
        return;
      }
      router.replace(body.redirectTo ?? "/");
      router.refresh();
    } catch {
      setError("Tidak dapat menghubungi server");
    } finally {
      setBusy(false);
    }
  }

  async function onVerify(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (!challengeToken) return;
    setBusy(true);
    setError(null);
    try {
      const csrfToken = await ensureCsrfToken();
      const response = await fetch("/api/auth/login/2fa", {
        method: "POST",
        credentials: "same-origin",
        headers: { "content-type": "application/json", "x-csrf-token": csrfToken },
        body: JSON.stringify({ challengeToken, code }),
      });
      const body = (await response.json()) as {
        error?: { message?: string };
        redirectTo?: string | null;
      };
      if (!response.ok) {
        setError(body.error?.message ?? "Kode 2FA tidak valid");
        return;
      }
      router.replace(body.redirectTo ?? "/");
      router.refresh();
    } catch {
      setError("Tidak dapat menghubungi server");
    } finally {
      setBusy(false);
    }
  }

  if (challengeToken) {
    return (
      <form onSubmit={onVerify} className="auth-form-grid">
        <p className="auth-inline-hint">
          Masukkan kode 6 digit dari aplikasi authenticator, atau salah satu backup code.
        </p>
        <label className="field">
          Kode 2FA
          <input
            autoComplete="one-time-code"
            inputMode="numeric"
            required
            value={code}
            onChange={(event) => setCode(event.target.value)}
          />
        </label>
        {error ? (
          <p role="alert" className="alert" style={{ margin: 0 }}>
            {error}
          </p>
        ) : null}
        <button type="submit" className="btn btn--primary btn--block" disabled={busy}>
          {busy ? "Memverifikasi…" : "Verifikasi 2FA"}
        </button>
        <button
          type="button"
          className="btn btn--secondary btn--block"
          onClick={() => {
            setChallengeToken(null);
            setCode("");
            setError(null);
          }}
        >
          Kembali
        </button>
      </form>
    );
  }

  return (
    <form onSubmit={onSubmit} className="auth-form-grid">
      <label className="field">
        Email
        <input
          type="email"
          autoComplete="username"
          required
          value={email}
          onChange={(event) => setEmail(event.target.value)}
        />
      </label>
      <label className="field">
        Password
        <span className="password-field">
          <input
            type={showPassword ? "text" : "password"}
            autoComplete="current-password"
            required
            value={password}
            onChange={(event) => setPassword(event.target.value)}
          />
          <button
            type="button"
            className="password-toggle"
            aria-label={showPassword ? "Sembunyikan password" : "Tampilkan password"}
            aria-pressed={showPassword}
            onClick={() => setShowPassword((current) => !current)}
          >
            {showPassword ? (
              <svg aria-hidden="true" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="1.8" strokeLinecap="round" strokeLinejoin="round">
                <path d="M3 3l18 18M10.6 10.6a2 2 0 0 0 2.8 2.8M9.9 5.2A10.9 10.9 0 0 1 12 5c5.3 0 8.5 5 9 7-.2.8-.9 2-2 3.2M6.2 6.2C3.9 7.7 2.4 10.2 2 12c.5 2 3.7 7 10 7 1 0 2-.2 2.8-.5" />
              </svg>
            ) : (
              <svg aria-hidden="true" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="1.8" strokeLinecap="round" strokeLinejoin="round">
                <path d="M2 12s3.5-7 10-7 10 7 10 7-3.5 7-10 7S2 12 2 12Z" />
                <circle cx="12" cy="12" r="2.5" />
              </svg>
            )}
          </button>
        </span>
      </label>
      {error ? (
        <p role="alert" className="alert" style={{ margin: 0 }}>
          {error}
        </p>
      ) : null}
      <button type="submit" className="btn btn--primary btn--block" disabled={busy}>
        {busy ? "Memproses…" : "Masuk"}
      </button>
    </form>
  );
}
