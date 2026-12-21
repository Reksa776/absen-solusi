"use client";

import Link from "next/link";
import { useCallback, useEffect, useRef, useState } from "react";

import type { InAppNotificationSummary } from "@absensi/auth";
import { formatWibDateTime } from "@/lib/time-format";

const CSRF_COOKIE = "aos_csrf";

function readCookie(name: string): string {
  const match = document.cookie.match(new RegExp(`(?:^|; )${name}=([^;]*)`));
  return match?.[1] ? decodeURIComponent(match[1]) : "";
}

async function csrfToken(): Promise<string> {
  const current = readCookie(CSRF_COOKIE);
  if (current) return current;
  const response = await fetch("/api/auth/csrf", { credentials: "same-origin" });
  const body = (await response.json()) as { csrfToken?: string };
  if (!body.csrfToken) throw new Error("CSRF token tidak tersedia");
  return body.csrfToken;
}

export function NotificationDropdown({
  workspaceId,
  initialNotifications,
  initialUnreadCount,
}: {
  workspaceId: string;
  initialNotifications: InAppNotificationSummary[];
  initialUnreadCount: number;
}) {
  const [open, setOpen] = useState(false);
  const [notifications, setNotifications] = useState(initialNotifications);
  const [unreadCount, setUnreadCount] = useState(initialUnreadCount);
  const [busyId, setBusyId] = useState<string | null>(null);
  const [error, setError] = useState<string | null>(null);
  const rootRef = useRef<HTMLDivElement>(null);

  const refresh = useCallback(async (): Promise<void> => {
    try {
      const response = await fetch("/api/notifications/me?limit=5", {
        cache: "no-store",
        credentials: "same-origin",
      });
      if (!response.ok) return;
      const result = (await response.json()) as {
        notifications?: InAppNotificationSummary[];
        unreadCount?: number;
      };
      setNotifications(result.notifications ?? []);
      setUnreadCount(result.unreadCount ?? 0);
    } catch {
      // Keep the most recent notifications already shown.
    }
  }, []);

  useEffect(() => {
    function onPointerDown(event: PointerEvent) {
      if (!rootRef.current?.contains(event.target as Node)) setOpen(false);
    }
    function onKeyDown(event: KeyboardEvent) {
      if (event.key === "Escape") setOpen(false);
    }
    document.addEventListener("pointerdown", onPointerDown);
    document.addEventListener("keydown", onKeyDown);
    return () => {
      document.removeEventListener("pointerdown", onPointerDown);
      document.removeEventListener("keydown", onKeyDown);
    };
  }, []);

  useEffect(() => {
    if (open) void refresh();
  }, [open, refresh]);

  useEffect(() => {
    const poll = () => {
      if (document.visibilityState === "visible") void refresh();
    };
    const timer = window.setInterval(poll, 30_000);
    document.addEventListener("visibilitychange", poll);
    return () => {
      window.clearInterval(timer);
      document.removeEventListener("visibilitychange", poll);
    };
  }, [refresh]);

  async function markRead(id: string): Promise<void> {
    setBusyId(id);
    setError(null);
    try {
      const response = await fetch(`/api/notifications/${id}/read`, {
        method: "PATCH",
        credentials: "same-origin",
        headers: { "x-csrf-token": await csrfToken() },
      });
      if (!response.ok) throw new Error("Notifikasi gagal ditandai dibaca.");
      setNotifications((items) => items.map((item) => item.id === id ? { ...item, isRead: true } : item));
      setUnreadCount((count) => Math.max(0, count - 1));
    } catch (cause) {
      setError(cause instanceof Error ? cause.message : "Aksi notifikasi gagal.");
    } finally {
      setBusyId(null);
    }
  }

  async function markAllRead(): Promise<void> {
    setBusyId("all");
    setError(null);
    try {
      const response = await fetch("/api/notifications/read-all", {
        method: "POST",
        credentials: "same-origin",
        headers: { "x-csrf-token": await csrfToken() },
      });
      if (!response.ok) throw new Error("Notifikasi gagal ditandai dibaca.");
      setNotifications((items) => items.map((item) => ({ ...item, isRead: true })));
      setUnreadCount(0);
    } catch (cause) {
      setError(cause instanceof Error ? cause.message : "Aksi notifikasi gagal.");
    } finally {
      setBusyId(null);
    }
  }

  return (
    <div className="notification-dropdown" ref={rootRef}>
      <button
        type="button"
        aria-label={`Notifikasi, ${unreadCount} belum dibaca`}
        aria-expanded={open}
        aria-controls="header-notification-panel"
        className="icon-link"
        onClick={() => setOpen((value) => !value)}
      >
        <svg aria-hidden="true" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="1.8" strokeLinecap="round" strokeLinejoin="round">
          <path d="M18 8a6 6 0 1 0-12 0c0 7-3 8-3 8h18s-3-1-3-8" />
          <path d="M13.7 20a2 2 0 0 1-3.4 0" />
        </svg>
        {unreadCount > 0 ? <span className="badge-count" aria-hidden="true">{unreadCount}</span> : null}
      </button>
      {open ? (
        <section id="header-notification-panel" className="notification-dropdown-panel" aria-label="Notifikasi terbaru">
          <header className="notification-dropdown-head">
            <div>
              <strong>Notifikasi</strong>
              <span>{unreadCount} belum dibaca</span>
            </div>
            <button type="button" className="btn btn--ghost btn--sm" disabled={busyId !== null || unreadCount === 0} onClick={() => void markAllRead()}>
              Tandai semua dibaca
            </button>
          </header>
          {error ? <p className="notification-dropdown-error" role="alert">{error}</p> : null}
          {notifications.length === 0 ? (
            <p className="notification-dropdown-empty">Belum ada notifikasi.</p>
          ) : (
            <ul className="notification-dropdown-list">
              {notifications.map((item) => (
                <li key={item.id} className={`notification-dropdown-item${item.isRead ? "" : " notification-dropdown-item--unread"}`}>
                  <div className="notification-dropdown-item-head">
                    <strong>{item.title}</strong>
                    <time>{formatWibDateTime(item.createdAt)}</time>
                  </div>
                  <p>{item.body}</p>
                  <div className="notification-dropdown-actions">
                    {item.linkUrl ? <Link href={item.linkUrl} onClick={() => { if (!item.isRead) void markRead(item.id); setOpen(false); }}>Buka detail</Link> : null}
                    {!item.isRead ? (
                      <button type="button" disabled={busyId !== null} onClick={() => void markRead(item.id)}>
                        Tandai dibaca
                      </button>
                    ) : <span>Dibaca</span>}
                  </div>
                </li>
              ))}
            </ul>
          )}
          <Link className="notification-dropdown-footer" href={`/workspaces/${workspaceId}/notifications`} onClick={() => setOpen(false)}>
            Buka kotak masuk lengkap
          </Link>
        </section>
      ) : null}
    </div>
  );
}
