import { randomUUID } from "node:crypto";

import {
  systemDb,
  withTenant,
  writeAudit,
  type TenantContext,
} from "@absensi/database";
import {
  ADMIN_ROLE_KEYS,
  isRoleKey,
  ROLE_LABELS,
  type RoleKey,
} from "@absensi/permissions";

import { HttpError } from "./http.js";
import { hashPassword } from "./password.js";
import { revokeAllSessionsForUser } from "./session.js";
import { assertEmail, assertName } from "./users.js";
import { assertWorkspaceClaim, assertWorkspaceReadClaim } from "./workspaces.js";

export { ADMIN_ROLE_KEYS };

export const ADMIN_ROLE_OPTIONS: ReadonlyArray<{ key: RoleKey; label: string }> =
  ADMIN_ROLE_KEYS.map((key) => ({ key, label: ROLE_LABELS[key] }));

function assertAdminManager(ctx: TenantContext): void {
  if (
    !ctx.permissions.includes("workspace.manage") ||
    !ctx.roleKeys.includes("WORKSPACE_OWNER")
  ) {
    throw new HttpError(
      403,
      "FORBIDDEN",
      "Hanya Workspace Owner yang dapat mengelola akun admin",
    );
  }
}

function assertAdminRole(value: string): RoleKey {
  if (!isRoleKey(value) || !ADMIN_ROLE_KEYS.includes(value)) {
    throw new HttpError(
      400,
      "INVALID_ROLE",
      `Role admin harus salah satu dari: ${ADMIN_ROLE_KEYS.join(", ")}`,
    );
  }
  return value;
}

function isUniqueEmailError(error: unknown): boolean {
  return (
    typeof error === "object" &&
    error !== null &&
    "code" in error &&
    (error as { code?: unknown }).code === "P2002"
  );
}

export type AdminAccountSummary = {
  memberId: string;
  userId: string;
  name: string;
  email: string;
  status: string;
  roleKeys: RoleKey[];
  joinedAt: string | null;
};

export type ListAdminAccountsInput = {
  ctx: TenantContext;
  workspaceId: string;
};

export type ListAdminAccountsResult = {
  accounts: AdminAccountSummary[];
};

/**
 * Daftar akun admin aktif di workspace. Hanya owner; seluruh query berjalan
 * lewat withTenant sehingga filter tenant_id tidak bisa dilewati.
 */
export async function listAdminAccounts(
  input: ListAdminAccountsInput,
): Promise<ListAdminAccountsResult> {
  assertWorkspaceReadClaim(input.ctx, input.workspaceId);
  assertAdminManager(input.ctx);

  return withTenant(input.ctx, async (db) => {
    const rows = await db.workspaceMember.findMany({
      where: {
        status: "ACTIVE",
        roles: {
          some: { role: { key: { in: [...ADMIN_ROLE_KEYS] } } },
        },
      },
      include: {
        user: { select: { id: true, name: true, email: true } },
        roles: { include: { role: { select: { key: true } } } },
      },
      orderBy: [{ createdAt: "asc" }, { id: "asc" }],
    });

    return {
      accounts: rows.map((row) => ({
        memberId: row.id,
        userId: row.user.id,
        name: row.user.name,
        email: row.user.email,
        status: row.status,
        roleKeys: row.roles
          .map((assignment) => assignment.role.key)
          .filter((key): key is RoleKey =>
            ADMIN_ROLE_KEYS.includes(key as RoleKey),
          )
          .sort(),
        joinedAt: row.joinedAt ? row.joinedAt.toISOString() : null,
      })),
    };
  });
}

export type CreateAdminAccountInput = {
  ctx: TenantContext;
  workspaceId: string;
  name?: string | undefined;
  email: string;
  password?: string | undefined;
  role: string;
  promoteExisting?: boolean | undefined;
  ip?: string | null | undefined;
  userAgent?: string | null | undefined;
};

export type CreateAdminAccountResult = {
  created: boolean;
  promoted: boolean;
  memberId: string;
  userId: string;
  name: string;
  email: string;
  roleKey: RoleKey;
  roleKeys: RoleKey[];
};

/**
 * Tambah akun admin langsung (tanpa undangan). Bila email sudah menjadi
 * member workspace ini dan `promoteExisting` true, akun dipromosikan ke role
 * admin yang diminta tanpa membuat user baru.
 */
export async function createAdminAccount(
  input: CreateAdminAccountInput,
): Promise<CreateAdminAccountResult> {
  assertWorkspaceClaim(input.ctx, input.workspaceId);
  assertAdminManager(input.ctx);
  const email = assertEmail(input.email);
  const roleKey = assertAdminRole(input.role);
  const promoteExisting = input.promoteExisting === true;

  // SYSTEM: users adalah tabel platform-level tanpa tenant_id. Pengecekan
  // duplikasi email harus lintas tenant.
  const existingUser = await systemDb().user.findUnique({
    where: { email },
    select: { id: true, name: true, status: true },
  });

  if (existingUser) {
    return promoteExistingAdminAccount({
      ctx: input.ctx,
      email,
      userId: existingUser.id,
      name: existingUser.name,
      roleKey,
      promoteExisting,
      ip: input.ip,
      userAgent: input.userAgent,
    });
  }

  const name = assertName(input.name ?? "");
  const passwordHash = await hashPassword(input.password ?? "");
  const userId = randomUUID();
  const memberId = randomUUID();
  const now = new Date();

  try {
    // User global + membership tenant ditulis atomik dalam satu transaksi.
    // Operasi tenant-scoped selalu memakai tenantId eksplisit dari ctx.
    const result = await systemDb().$transaction(async (tx) => {
      const role = await tx.role.findFirst({
        where: { tenantId: input.ctx.tenantId, key: roleKey },
      });
      if (!role) {
        throw new HttpError(
          409,
          "ROLE_NOT_PROVISIONED",
          "Role admin tidak tersedia di workspace ini",
        );
      }

      const duplicate = await tx.user.findUnique({ where: { email } });
      if (duplicate) {
        throw new HttpError(
          409,
          "EMAIL_ALREADY_EXISTS",
          "Email sudah terdaftar. Gunakan email lain.",
        );
      }

      await tx.user.create({
        data: {
          id: userId,
          email,
          passwordHash,
          name,
          status: "ACTIVE",
        },
      });
      await tx.workspaceMember.create({
        data: {
          id: memberId,
          tenantId: input.ctx.tenantId,
          userId,
          status: "ACTIVE",
          joinedAt: now,
        },
      });
      await tx.memberRole.create({
        data: {
          tenantId: input.ctx.tenantId,
          memberId,
          roleId: role.id,
        },
      });

      await writeAudit(
        {
          tenantId: input.ctx.tenantId,
          actorType: "USER",
          actorUserId: input.ctx.userId,
          actorMemberId: input.ctx.memberId,
          action: "admin_account.create",
          resourceType: "member",
          resourceId: memberId,
          metadata: { email, name, roleKey },
          ip: input.ip ?? null,
          userAgent: input.userAgent ?? null,
        },
        tx,
      );

      return { memberId, userId };
    });

    return {
      created: true,
      promoted: false,
      memberId: result.memberId,
      userId: result.userId,
      name,
      email,
      roleKey,
      roleKeys: [roleKey],
    };
  } catch (error) {
    if (error instanceof HttpError) throw error;
    if (isUniqueEmailError(error)) {
      throw new HttpError(
        409,
        "EMAIL_ALREADY_EXISTS",
        "Email sudah terdaftar. Gunakan email lain.",
      );
    }
    throw error;
  }
}

async function promoteExistingAdminAccount(input: {
  ctx: TenantContext;
  email: string;
  userId: string;
  name: string;
  roleKey: RoleKey;
  promoteExisting: boolean;
  ip?: string | null | undefined;
  userAgent?: string | null | undefined;
}): Promise<CreateAdminAccountResult> {
  // SYSTEM: membership dicari berdasarkan userId + tenantId eksplisit sebelum
  // transaksi denganTenant; tidak ada data tenant lain yang dibaca.
  const membership = await systemDb().workspaceMember.findUnique({
    where: {
      tenantId_userId: { tenantId: input.ctx.tenantId, userId: input.userId },
    },
    include: {
      roles: { include: { role: { select: { key: true } } } },
    },
  });

  if (!membership) {
    throw new HttpError(
      409,
      "EMAIL_ALREADY_EXISTS",
      "Email sudah terdaftar di platform. Gunakan email lain.",
    );
  }

  const currentRoleKeys = membership.roles
    .map((assignment) => assignment.role.key)
    .sort();

  if (!input.promoteExisting) {
    throw new HttpError(
      409,
      membership.status === "ACTIVE" ? "ALREADY_MEMBER" : "EMAIL_ALREADY_EXISTS",
      membership.status === "ACTIVE"
        ? "Email sudah menjadi member workspace ini. Aktifkan opsi promosi role untuk menjadikannya admin."
        : "Email sudah terdaftar di workspace ini. Aktifkan opsi promosi role untuk mengaktifkan kembali sebagai admin.",
    );
  }

  if (
    membership.status === "ACTIVE" &&
    currentRoleKeys.length === 1 &&
    currentRoleKeys[0] === input.roleKey
  ) {
    throw new HttpError(
      409,
      "ALREADY_ADMIN",
      `Akun sudah memiliki role ${ROLE_LABELS[input.roleKey]} di workspace ini`,
    );
  }

  if (
    currentRoleKeys.includes("WORKSPACE_OWNER") &&
    input.roleKey !== "WORKSPACE_OWNER"
  ) {
    throw new HttpError(
      409,
      "OWNER_PROTECTED",
      "Role Workspace Owner tidak dapat diturunkan dari halaman ini",
    );
  }

  const outcome = await withTenant(input.ctx, async (db) =>
    db.$transaction(async (tx) => {
      const role = await tx.role.findFirst({ where: { key: input.roleKey } });
      if (!role) {
        throw new HttpError(
          409,
          "ROLE_NOT_PROVISIONED",
          "Role admin tidak tersedia di workspace ini",
        );
      }

      const target = await tx.workspaceMember.findFirst({
        where: { id: membership.id },
        include: {
          roles: { include: { role: { select: { key: true } } } },
        },
      });
      if (!target) {
        throw new HttpError(404, "MEMBER_NOT_FOUND", "Member tidak ditemukan");
      }

      const fromIds = target.roles.map((assignment) => assignment.roleId).sort();
      const fromKeys = target.roles
        .map((assignment) => assignment.role.key)
        .sort();

      if (
        fromKeys.includes("WORKSPACE_OWNER") &&
        input.roleKey !== "WORKSPACE_OWNER"
      ) {
        throw new HttpError(
          409,
          "OWNER_PROTECTED",
          "Role Workspace Owner tidak dapat diturunkan dari halaman ini",
        );
      }
      if (
        target.status === "ACTIVE" &&
        fromIds.length === 1 &&
        fromIds[0] === role.id
      ) {
        throw new HttpError(
          409,
          "ALREADY_ADMIN",
          `Akun sudah memiliki role ${ROLE_LABELS[input.roleKey]} di workspace ini`,
        );
      }

      await tx.workspaceMember.update({
        where: { tenantId_id: { tenantId: input.ctx.tenantId, id: target.id } },
        data: {
          status: "ACTIVE",
          joinedAt: target.joinedAt ?? new Date(),
        },
      });
      await tx.memberRole.upsert({
        where: {
          tenantId_memberId_roleId: {
            tenantId: input.ctx.tenantId,
            memberId: target.id,
            roleId: role.id,
          },
        },
        create: {
          tenantId: input.ctx.tenantId,
          memberId: target.id,
          roleId: role.id,
        },
        update: {},
      });
      const removeIds = fromIds.filter((roleId) => roleId !== role.id);
      if (removeIds.length > 0) {
        await tx.memberRole.deleteMany({
          where: { memberId: target.id, roleId: { in: removeIds } },
        });
      }

      await writeAudit(
        {
          tenantId: input.ctx.tenantId,
          actorType: "USER",
          actorUserId: input.ctx.userId,
          actorMemberId: input.ctx.memberId,
          action: "admin_account.promote",
          resourceType: "member",
          resourceId: target.id,
          metadata: {
            email: input.email,
            from: fromKeys,
            to: input.roleKey,
          },
          ip: input.ip ?? null,
          userAgent: input.userAgent ?? null,
        },
        tx,
      );

      return { memberId: target.id };
    }),
  );

  // Privilege berubah: sesi lama target harus login ulang.
  await revokeAllSessionsForUser(input.userId);

  return {
    created: false,
    promoted: true,
    memberId: outcome.memberId,
    userId: input.userId,
    name: input.name,
    email: input.email,
    roleKey: input.roleKey,
    roleKeys: [input.roleKey],
  };
}
