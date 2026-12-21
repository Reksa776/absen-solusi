"use client";

import { usePathname } from "next/navigation";
import { useEffect, useState, type ReactNode } from "react";

import { WorkspaceBreadcrumb, WorkspaceSidebar } from "./workspace-sidebar";
import type { PendingApprovalCounts } from "@absensi/auth";
import type { InAppNotificationSummary } from "@absensi/auth";
import { NotificationDropdown } from "./notification-dropdown";

/**
 * Kerangka workspace: sidebar tetap di desktop, drawer ber-overlay di layar
 * kecil. Menutup drawer otomatis setiap kali rute berubah.
 */
export function WorkspaceShell({
  workspaceId,
  workspaceName,
  logoUrl,
  permissions,
  userEmail,
  unreadCount,
  notifications,
  pendingApprovals,
  todayLabel,
  children,
}: {
  workspaceId: string;
  workspaceName: string;
  logoUrl?: string | null;
  permissions: readonly string[];
  userEmail: string;
  unreadCount: number;
  notifications: InAppNotificationSummary[];
  pendingApprovals: PendingApprovalCounts;
  todayLabel: string;
  children: ReactNode;
}) {
  const pathname = usePathname();
  const [open, setOpen] = useState(false);
  const [counts, setCounts] = useState(pendingApprovals);

  useEffect(() => {
    setCounts(pendingApprovals);
  }, [pendingApprovals]);

  useEffect(() => {
    let active = true;
    async function refreshCounts() {
      if (document.visibilityState !== "visible") return;
      try {
        const response = await fetch(`/api/workspaces/${workspaceId}/approval-counts`, {
          cache: "no-store",
          credentials: "same-origin",
        });
        if (response.ok && active) setCounts((await response.json()) as PendingApprovalCounts);
      } catch {
        // Keep the last known counts until the next refresh.
      }
    }
    const timer = window.setInterval(() => void refreshCounts(), 30_000);
    const onVisible = () => void refreshCounts();
    document.addEventListener("visibilitychange", onVisible);
    return () => {
      active = false;
      window.clearInterval(timer);
      document.removeEventListener("visibilitychange", onVisible);
    };
  }, [workspaceId]);

  useEffect(() => {
    setOpen(false);
  }, [pathname]);

  useEffect(() => {
    if (!open) return;
    function onKey(event: KeyboardEvent) {
      if (event.key === "Escape") setOpen(false);
    }
    window.addEventListener("keydown", onKey);
    return () => window.removeEventListener("keydown", onKey);
  }, [open]);

  return (
    <div className="app-shell">
      <WorkspaceSidebar
        workspaceId={workspaceId}
        workspaceName={workspaceName}
        logoUrl={logoUrl}
        permissions={permissions}
        userEmail={userEmail}
        pendingApprovals={counts}
        open={open}
        onClose={() => setOpen(false)}
      />
      {open ? (
        <button
          type="button"
          className="sidebar-backdrop"
          aria-label="Tutup menu navigasi"
          onClick={() => setOpen(false)}
        />
      ) : null}
      <div className="shell-main">
        <header className="topbar">
          <div className="topbar-start">
            <button
              type="button"
              className="menu-toggle"
              aria-label="Buka menu navigasi"
              aria-expanded={open}
              aria-controls="workspace-sidebar"
              onClick={() => setOpen(true)}
            >
              <svg
                aria-hidden="true"
                viewBox="0 0 24 24"
                fill="none"
                stroke="currentColor"
                strokeWidth="1.8"
                strokeLinecap="round"
              >
                <path d="M4 7h16M4 12h16M4 17h16" />
              </svg>
            </button>
            <WorkspaceBreadcrumb workspaceId={workspaceId} />
          </div>
          <div className="topbar-meta">
            <span className="date-pill">
              <strong>Hari ini</strong>
              {todayLabel}
            </span>
            <NotificationDropdown
              workspaceId={workspaceId}
              initialNotifications={notifications}
              initialUnreadCount={unreadCount}
            />
          </div>
        </header>
        {children}
      </div>
    </div>
  );
}
