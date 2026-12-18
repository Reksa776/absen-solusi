import { redirect } from "next/navigation";

import {
  listDivisions,
  listOffices,
  listPositions,
  listWorkspaceMembers,
  MEMBER_LIST_DEFAULT_LIMIT,
} from "@absensi/auth";

import { requirePagePermission } from "@/lib/page-auth";
import { MemberAdmin } from "./member-admin";

export const dynamic = "force-dynamic";

const PAGE_SIZE = MEMBER_LIST_DEFAULT_LIMIT;

function parseOffset(raw: string | undefined): number {
  if (!raw) return 0;
  const value = Number(raw);
  if (!Number.isInteger(value) || value < 0) return 0;
  return value;
}

export default async function MembersPage({
  params,
  searchParams,
}: {
  params: Promise<{ id: string }>;
  searchParams: Promise<{ offset?: string; created?: string; updated?: string }>;
}) {
  const { id } = await params;
  const query = await searchParams;
  const offset = parseOffset(query.offset);
  const { ctx, workspaces } = await requirePagePermission("member.read");
  if (!ctx || ctx.tenantId !== id) redirect("/workspaces?error=forbidden");
  const workspaceName = workspaces.find((workspace) => workspace.id === id)?.name ?? "Workspace";
  const result = await listWorkspaceMembers({
    ctx,
    workspaceId: id,
    limit: PAGE_SIZE,
    offset,
    excludeAdminRoles: true,
  });
  const total = result.pagination.total;
  const totalPages = Math.max(1, Math.ceil(total / PAGE_SIZE));
  const currentPage = Math.floor(offset / PAGE_SIZE) + 1;
  const canAssignOffice = ctx.permissions.includes("office.manage");
  const canManageOrganization = ctx.permissions.includes("member.manage");
  const offices = canAssignOffice
    ? (await listOffices({ ctx, workspaceId: id })).map((office) => ({
        id: office.id,
        name: office.name,
      }))
    : [];
  const divisions = canManageOrganization
    ? (await listDivisions({ ctx, workspaceId: id }))
        .filter((division) => division.isActive)
        .map((division) => ({ id: division.id, name: division.name }))
    : [];
  const positions = canManageOrganization
    ? (await listPositions({ ctx, workspaceId: id }))
        .filter((position) => position.isActive)
        .map((position) => ({
          id: position.id,
          name: position.name,
          divisionName: position.divisionName,
        }))
    : [];

  return (
    <main className="page">
      <div className="page-head">
        <div>
          <p className="eyebrow">People operations</p>
          <h1 className="page-title">Karyawan</h1>
          <p className="page-subtitle">
            {total} karyawan · Workspace: {workspaceName} · role Anda:{" "}
            {ctx.roleKeys.join(", ") || "—"}
          </p>
        </div>
        {ctx.permissions.includes("member.invite") ? (
          <a className="btn btn--primary" href={`/workspaces/${id}/members/new`}>
            Tambah karyawan
          </a>
        ) : null}
      </div>
      {query.created === "1" ? (
        <p role="status" className="notice">Akun karyawan berhasil dibuat.</p>
      ) : null}
      {query.updated === "1" ? <p role="status" className="notice">Data karyawan berhasil diperbarui.</p> : null}
      <MemberAdmin
        workspaceId={id}
        currentMemberId={ctx.memberId}
        members={result.members}
        offices={offices}
        divisions={divisions}
        positions={positions}
        canInvite={false}
        canAssignOffice={canAssignOffice}
        canManageOrganization={canManageOrganization}
        canResetPassword={ctx.permissions.includes("member.manage")}
      />
      {total > 0 ? (
        <nav className="btn-row" aria-label="Pagination Data Karyawan" style={{ marginTop: "1rem" }}>
          {offset > 0 ? (
            <a
              className="btn btn--secondary btn--sm"
              href={`/workspaces/${id}/members?offset=${Math.max(0, offset - PAGE_SIZE)}`}
            >
              Sebelumnya
            </a>
          ) : null}
          <span className="section-note">
            Halaman {currentPage} dari {totalPages} · menampilkan {result.members.length} dari {total} karyawan
          </span>
          {offset + PAGE_SIZE < total ? (
            <a
              className="btn btn--secondary btn--sm"
              href={`/workspaces/${id}/members?offset=${offset + PAGE_SIZE}`}
            >
              Berikutnya
            </a>
          ) : null}
        </nav>
      ) : null}
    </main>
  );
}
