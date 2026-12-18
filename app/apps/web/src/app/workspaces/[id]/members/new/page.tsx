import Link from "next/link";
import { redirect } from "next/navigation";

import { listDivisions, listOffices, listPositions } from "@absensi/auth";

import { requirePagePermission } from "@/lib/page-auth";
import { MemberCreateForm } from "./member-create-form";

export const dynamic = "force-dynamic";

export default async function NewMemberPage({
  params,
}: {
  params: Promise<{ id: string }>;
}) {
  const { id } = await params;
  const { ctx } = await requirePagePermission("member.invite");
  if (!ctx || ctx.tenantId !== id) redirect("/workspaces?error=forbidden");

  const canManageOrganization = ctx.permissions.includes("member.manage");
  const canAssignOffice = ctx.permissions.includes("office.manage");
  const [divisionRows, positionRows, officeRows] = await Promise.all([
    canManageOrganization ? listDivisions({ ctx, workspaceId: id }) : Promise.resolve([]),
    canManageOrganization ? listPositions({ ctx, workspaceId: id }) : Promise.resolve([]),
    canAssignOffice ? listOffices({ ctx, workspaceId: id }) : Promise.resolve([]),
  ]);

  return (
    <main className="page page--narrow">
      <div className="page-head">
        <div>
          <p className="eyebrow">Kelola karyawan</p>
          <h1 className="page-title">Tambah akun karyawan</h1>
          <p className="page-subtitle">
            Isi identitas, data pekerjaan, dan akun masuk aplikasi karyawan.
          </p>
        </div>
        <Link className="btn btn--secondary" href={`/workspaces/${id}/members`}>
          Kembali ke karyawan
        </Link>
      </div>
      <MemberCreateForm
        workspaceId={id}
        divisions={divisionRows
          .filter((item) => item.isActive)
          .map((item) => ({ id: item.id, name: item.name }))}
        positions={positionRows
          .filter((item) => item.isActive)
          .map((item) => ({
            id: item.id,
            name: item.name,
            divisionId: item.divisionId,
            divisionName: item.divisionName,
          }))}
        offices={officeRows
          .filter((item) => item.isActive)
          .map((item) => ({ id: item.id, name: item.name }))}
        canManageOrganization={canManageOrganization}
        canAssignOffice={canAssignOffice}
      />
    </main>
  );
}
