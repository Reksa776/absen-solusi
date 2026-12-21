import Link from "next/link";
import { notFound, redirect } from "next/navigation";

import { getMemberEmployee, HttpError, listDivisions, listOffices, listPositions, listWorkspaceMembers } from "@absensi/auth";

import { requirePagePermission } from "@/lib/page-auth";
import { MemberCreateForm } from "../../new/member-create-form";

export const dynamic = "force-dynamic";

export default async function EditMemberPage({
  params,
}: {
  params: Promise<{ id: string; memberId: string }>;
}) {
  const { id, memberId } = await params;
  const { ctx } = await requirePagePermission("member.manage");
  if (!ctx || ctx.tenantId !== id) redirect("/workspaces?error=forbidden");
  const member = await getMemberEmployee({ ctx, workspaceId: id, memberId }).catch((error: unknown) => {
    if (error instanceof HttpError && (error.status === 404 || error.status === 403)) notFound();
    throw error;
  });
  const canAssignOffice = ctx.permissions.includes("office.manage");
  const [divisions, positions, offices, memberRows] = await Promise.all([
    listDivisions({ ctx, workspaceId: id }),
    listPositions({ ctx, workspaceId: id }),
    canAssignOffice ? listOffices({ ctx, workspaceId: id }) : Promise.resolve([]),
    listWorkspaceMembers({ ctx, workspaceId: id, limit: 100 }),
  ]);
  const profile = member.employeeProfile;
  const initialValues: Record<string, string> = {};
  if (profile) {
    const { id: _id, tenantId: _tenantId, memberId: _memberId, createdAt: _createdAt, updatedAt: _updatedAt, ...fields } = profile;
    for (const [key, value] of Object.entries(fields)) {
      initialValues[key] = value instanceof Date ? value.toISOString().slice(0, 10) : String(value ?? "");
    }
  }
  Object.assign(initialValues, {
    name: member.user.name,
    email: member.user.email,
    status: member.status,
    joinedAt: member.joinedAt?.toISOString().slice(0, 10) ?? "",
    divisionId: member.divisionId ?? "",
    positionId: member.positionId ?? "",
    officeId: member.officeLocationId ?? "",
    leaderMemberIds: member.leaderAssignments.map((item) => item.leaderMemberId).join(","),
  });

  return (
    <main className="page page--narrow">
      <div className="page-head">
        <div>
          <p className="eyebrow">Kelola karyawan</p>
          <h1 className="page-title">Edit karyawan</h1>
          <p className="page-subtitle">Perbarui identitas, pendidikan, dan data kepegawaian {member.user.name}.</p>
        </div>
        <Link className="btn btn--secondary" href={`/workspaces/${id}/members`}>Kembali ke karyawan</Link>
      </div>
      <MemberCreateForm
        workspaceId={id}
        memberId={memberId}
        initialValues={initialValues}
        initialPhotoUrl={member.photoUrl}
        divisions={divisions.filter((item) => item.isActive || item.id === member.divisionId)
          .map((item) => ({ id: item.id, name: item.name }))}
        positions={positions.filter((item) => item.isActive || item.id === member.positionId)
          .map((item) => ({ id: item.id, name: item.name, divisionId: item.divisionId, divisionName: item.divisionName }))}
        offices={offices.filter((item) => item.isActive || item.id === member.officeLocationId)
          .map((item) => ({ id: item.id, name: item.name }))}
        leaders={memberRows.members
          .filter((item) => item.status === "ACTIVE" && item.id !== memberId)
          .map((item) => ({ id: item.id, name: item.user.name }))}
        canManageOrganization
        canAssignOffice={canAssignOffice}
      />
    </main>
  );
}
