/**
 * Seed / reset dua akun percobaan lokal:
 *   - Admin : admin.dev@local.test  (WORKSPACE_OWNER)
 *   - User  : user.dev@local.test   (EMPLOYEE)
 *
 * Idempotent: aman dijalankan berulang. Bila email sudah ada, password,
 * status, membership, role, dan sesi lama di-reset ke kondisi dev yang bersih.
 *
 * Jalankan dari folder app/:
 *   npm run seed:dev-users
 *   # atau: node scripts/seed-dev-users.ts
 *
 * Password dapat dioverride lewat env SEED_DEV_PASSWORD (minimal 12 karakter).
 * Script menolak berjalan saat NODE_ENV=production.
 */
import { randomUUID } from "node:crypto";

import { hashPassword } from "@absensi/auth";
import {
  assertCatalogSeeded,
  disconnectPrisma,
  RbacProvisioningError,
  systemDb,
  type Prisma,
} from "@absensi/database";
import {
  ROLE_KEYS,
  ROLE_LABELS,
  ROLE_PERMISSIONS,
  type RoleKey,
} from "@absensi/permissions";

const WORKSPACE_SLUG = "dev-workspace";
const WORKSPACE_NAME = "Dev Workspace";
const DEFAULT_PASSWORD = "LocalDev2026!";

type DevAccount = {
  label: string;
  email: string;
  name: string;
  role: RoleKey;
};

const DEV_ACCOUNTS: readonly DevAccount[] = [
  {
    label: "Admin",
    email: "admin.dev@local.test",
    name: "Admin Dev",
    role: "WORKSPACE_OWNER",
  },
  {
    label: "User Biasa",
    email: "user.dev@local.test",
    name: "User Dev",
    role: "EMPLOYEE",
  },
];

/**
 * Pastikan 8 role default workspace ada beserta permission-nya sesuai matriks
 * @absensi/permissions. Role yang sudah ada disinkronkan, bukan diduplikasi.
 */
async function ensureWorkspaceRoles(
  tx: Prisma.TransactionClient,
  tenantId: string,
): Promise<Record<RoleKey, string>> {
  const existing = await tx.role.findMany({ where: { tenantId } });
  const byKey = new Map(existing.map((role) => [role.key, role]));
  const roleIds = {} as Record<RoleKey, string>;

  for (const key of ROLE_KEYS) {
    const current = byKey.get(key);
    const roleId = current?.id ?? randomUUID();
    roleIds[key] = roleId;

    if (!current) {
      await tx.role.create({
        data: {
          id: roleId,
          tenantId,
          key,
          name: ROLE_LABELS[key],
          isSystem: true,
        },
      });
    } else if (current.name !== ROLE_LABELS[key] || !current.isSystem) {
      await tx.role.update({
        where: { tenantId_id: { tenantId, id: roleId } },
        data: { name: ROLE_LABELS[key], isSystem: true },
      });
    }

    const permissions = [...ROLE_PERMISSIONS[key]];
    for (const permissionKey of permissions) {
      await tx.rolePermission.upsert({
        where: {
          tenantId_roleId_permissionKey: { tenantId, roleId, permissionKey },
        },
        create: { tenantId, roleId, permissionKey },
        update: {},
      });
    }
    await tx.rolePermission.deleteMany({
      where: { tenantId, roleId, permissionKey: { notIn: permissions } },
    });
  }

  return roleIds;
}

async function seedDevUsers(): Promise<void> {
  if (process.env.NODE_ENV === "production") {
    throw new Error("seed-dev-users tidak boleh dijalankan dengan NODE_ENV=production");
  }

  const password = process.env.SEED_DEV_PASSWORD ?? DEFAULT_PASSWORD;
  const accounts = await Promise.all(
    DEV_ACCOUNTS.map(async (account) => ({
      ...account,
      passwordHash: await hashPassword(password),
    })),
  );
  const now = new Date();

  // SYSTEM: provisioning dev platform-level (user, workspace, role, membership).
  const db = systemDb();

  const result = await db.$transaction(async (tx) => {
    await assertCatalogSeeded(tx);

    let workspace = await tx.workspace.findUnique({
      where: { slug: WORKSPACE_SLUG },
    });
    if (!workspace) {
      workspace = await tx.workspace.create({
        data: {
          id: randomUUID(),
          name: WORKSPACE_NAME,
          slug: WORKSPACE_SLUG,
          status: "ACTIVE",
        },
      });
    } else if (workspace.name !== WORKSPACE_NAME || workspace.status !== "ACTIVE") {
      workspace = await tx.workspace.update({
        where: { id: workspace.id },
        data: { name: WORKSPACE_NAME, status: "ACTIVE" },
      });
    }

    const roleIds = await ensureWorkspaceRoles(tx, workspace.id);
    const seeded: Array<{
      label: string;
      email: string;
      name: string;
      role: RoleKey;
      userId: string;
      memberId: string;
    }> = [];

    for (const account of accounts) {
      const existingUser = await tx.user.findUnique({
        where: { email: account.email },
      });
      let userId: string;

      if (existingUser) {
        userId = existingUser.id;
        await tx.user.update({
          where: { id: userId },
          data: {
            passwordHash: account.passwordHash,
            name: account.name,
            status: "ACTIVE",
            twoFactorSecret: null,
            twoFactorEnabled: false,
            twoFactorBackupCodesHash: [],
          },
        });
        // Password di-reset: cabut sesi lama milik akun dev ini.
        await tx.session.updateMany({
          where: { userId, revokedAt: null },
          data: { revokedAt: now },
        });
      } else {
        userId = randomUUID();
        await tx.user.create({
          data: {
            id: userId,
            email: account.email,
            passwordHash: account.passwordHash,
            name: account.name,
            status: "ACTIVE",
            twoFactorEnabled: false,
          },
        });
      }

      const existingMember = await tx.workspaceMember.findUnique({
        where: { tenantId_userId: { tenantId: workspace.id, userId } },
      });
      let memberId: string;

      if (existingMember) {
        memberId = existingMember.id;
        await tx.workspaceMember.update({
          where: { tenantId_id: { tenantId: workspace.id, id: memberId } },
          data: {
            status: "ACTIVE",
            joinedAt: existingMember.joinedAt ?? now,
          },
        });
      } else {
        memberId = randomUUID();
        await tx.workspaceMember.create({
          data: {
            id: memberId,
            tenantId: workspace.id,
            userId,
            status: "ACTIVE",
            joinedAt: now,
          },
        });
      }

      const roleId = roleIds[account.role];
      await tx.memberRole.deleteMany({
        where: {
          tenantId: workspace.id,
          memberId,
          roleId: { not: roleId },
        },
      });
      await tx.memberRole.upsert({
        where: {
          tenantId_memberId_roleId: {
            tenantId: workspace.id,
            memberId,
            roleId,
          },
        },
        create: { tenantId: workspace.id, memberId, roleId },
        update: {},
      });

      seeded.push({
        label: account.label,
        email: account.email,
        name: account.name,
        role: account.role,
        userId,
        memberId,
      });
    }

    return {
      workspaceId: workspace.id,
      workspaceName: workspace.name,
      workspaceSlug: workspace.slug,
      accounts: seeded,
    };
  });

  console.log("\nSeed user percobaan selesai.");
  console.log(
    `Workspace : ${result.workspaceName} (slug: ${result.workspaceSlug}, id: ${result.workspaceId})`,
  );
  console.log(`Password  : ${password}`);
  console.log("");
  for (const account of result.accounts) {
    console.log(`[${account.label}] ${account.name}`);
    console.log(`  Email    : ${account.email}`);
    console.log(`  Role     : ${account.role}`);
    console.log(`  User ID  : ${account.userId}`);
    console.log(`  Member ID: ${account.memberId}`);
  }
  console.log("");
  console.log("Akun dapat langsung dipakai login di aplikasi web dan mobile.");
}

seedDevUsers()
  .catch((error: unknown) => {
    if (error instanceof RbacProvisioningError) {
      console.error(
        "Katalog permission belum lengkap di database. Jalankan migrasi dulu: " +
          "npm run migrate:deploy --workspace @absensi/database",
      );
    } else if (error instanceof Error) {
      console.error(error.message);
    } else {
      console.error(error);
    }
    process.exitCode = 1;
  })
  .finally(async () => {
    await disconnectPrisma();
  });
