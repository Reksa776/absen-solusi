import { redirect } from "next/navigation";
import { listAdminAccounts } from "@absensi/auth";
import { requirePagePermission } from "@/lib/page-auth";
import { AdminRoleManager } from "@/components/phase-c-forms";

export const dynamic = "force-dynamic";

export default async function AdminAccountsPage({ params }: { params: Promise<{ id: string }> }) {
  const { id } = await params;
  const { ctx } = await requirePagePermission("workspace.manage");
  if (!ctx || ctx.tenantId !== id) redirect("/workspaces?error=forbidden");
  const result = await listAdminAccounts({ ctx, workspaceId: id });
  return (
    <main className="page">
      <div className="page-head">
        <div>
          <p className="eyebrow">Pengaturan</p>
          <h1 className="page-title">Kelola Admin</h1>
          <p className="page-subtitle">
            Tambah akun admin baru dan atur role admin workspace. Khusus Workspace Owner; semua perubahan dicatat pada audit log.
          </p>
        </div>
        <a className="btn btn--secondary" href={`/workspaces/${id}/members`}>Kelola karyawan</a>
      </div>
      <AdminRoleManager workspaceId={id} accounts={result.accounts} currentMemberId={ctx.memberId} />
    </main>
  );
}
