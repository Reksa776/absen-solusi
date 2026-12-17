/**
 * Seed / reset dua akun percobaan lokal:
 *   - Admin : role WORKSPACE_OWNER
 *   - User  : role EMPLOYEE
 *
 * Mode interaktif (TTY): script meminta nama, email, dan password (minimal 12
 * karakter, input disembunyikan) untuk masing-masing akun, lalu nama & slug
 * workspace (default ke workspace yang sudah ada atau `dev-workspace`).
 *
 * Mode non-interaktif (mis. pipa/CI) atau override lewat environment variable:
 *   SEED_ADMIN_NAME, SEED_ADMIN_EMAIL, SEED_ADMIN_PASSWORD
 *   SEED_USER_NAME, SEED_USER_EMAIL, SEED_USER_PASSWORD
 *   SEED_WORKSPACE_NAME, SEED_WORKSPACE_SLUG
 *   SEED_DEV_PASSWORD (fallback lama untuk kedua password)
 * Bila env tidak diisi dan stdin bukan TTY, script memakai akun default dev.
 *
 * Idempotent: aman dijalankan berulang. Bila email sudah ada, password,
 * status, membership, role, dan sesi lama di-reset ke kondisi dev yang bersih.
 *
 * Jalankan dari folder app/:
 *   npm run seed:dev-users
 *   # atau: node scripts/seed-dev-users.ts
 *
 * Script menolak berjalan saat NODE_ENV=production kecuali flag `--allow-prod`
 * diberikan secara eksplisit.
 */
import { randomUUID } from "node:crypto";
import { createInterface } from "node:readline/promises";
import { Writable } from "node:stream";

import {
  assertEmail,
  assertName,
  assertPasswordPolicy,
  hashPassword,
  PASSWORD_MIN_LENGTH,
} from "@absensi/auth";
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

const DEFAULT_WORKSPACE_SLUG = "dev-workspace";
const DEFAULT_WORKSPACE_NAME = "Dev Workspace";
const WORKSPACE_SLUG_MAX_LENGTH = 80;
const WORKSPACE_SLUG_PATTERN = /^[a-z0-9]+(?:-[a-z0-9]+)*$/;
const DEFAULT_PASSWORD = "LocalDev2026!";

const ACCOUNT_DEFAULTS = {
  admin: {
    label: "Admin",
    role: "WORKSPACE_OWNER" as RoleKey,
    name: "Admin Dev",
    email: "admin.dev@local.test",
  },
  user: {
    label: "User Biasa",
    role: "EMPLOYEE" as RoleKey,
    name: "User Dev",
    email: "user.dev@local.test",
  },
} as const;

type Prompt = {
  ask(question: string): Promise<string>;
  askHidden(question: string): Promise<string>;
  close(): void;
};

type SeedAccount = {
  label: string;
  email: string;
  name: string;
  password: string;
  role: RoleKey;
};

/**
 * Interface readline dengan output yang bisa dimatikan sementara agar input
 * password tidak ter-echo ke terminal.
 */
function createPrompt(): Prompt {
  let muted = false;
  const output = new Writable({
    write(chunk: Buffer | string, _encoding: BufferEncoding, callback: (error?: Error | null) => void) {
      if (!muted) process.stdout.write(chunk);
      callback();
    },
  }) as Writable & { isTTY?: boolean; columns?: number };
  output.isTTY = true;
  output.columns = process.stdout.columns ?? 80;

  const rl = createInterface({
    input: process.stdin,
    output,
    terminal: true,
  });

  return {
    async ask(question: string): Promise<string> {
      const answer = await rl.question(`${question}: `);
      return answer.trim();
    },
    async askHidden(question: string): Promise<string> {
      process.stdout.write(`${question}: `);
      muted = true;
      try {
        const answer = await rl.question("");
        process.stdout.write("\n");
        return answer;
      } finally {
        muted = false;
      }
    },
    close(): void {
      rl.close();
    },
  };
}

function envValue(name: string): string | undefined {
  const value = process.env[name]?.trim();
  return value ? value : undefined;
}

function readEnvPassword(name: string): string | undefined {
  const value = process.env[name];
  return value ? value : undefined;
}

function validateSlug(value: string): string {
  const slug = value.trim().toLowerCase();
  if (
    slug.length < 1 ||
    slug.length > WORKSPACE_SLUG_MAX_LENGTH ||
    !WORKSPACE_SLUG_PATTERN.test(slug)
  ) {
    throw new Error(
      `Slug workspace harus 1–${WORKSPACE_SLUG_MAX_LENGTH} karakter, hanya huruf kecil, angka, dan tanda hubung`,
    );
  }
  return slug;
}

function validatePassword(value: string): string {
  assertPasswordPolicy(value);
  return value;
}

async function askValidated(
  label: string,
  ask: () => Promise<string>,
  validate: (value: string) => string,
): Promise<string> {
  for (;;) {
    const value = await ask();
    try {
      return validate(value);
    } catch (error) {
      const reason = error instanceof Error ? error.message : String(error);
      console.error(`  ${label} tidak valid: ${reason}`);
    }
  }
}

async function askWithDefault(
  prompt: Prompt,
  question: string,
  fallback: string,
): Promise<string> {
  const answer = await prompt.ask(`${question} [${fallback}]`);
  return answer === "" ? fallback : answer;
}

async function resolveAccount(options: {
  prompt: Prompt | null;
  label: string;
  role: RoleKey;
  envName: string;
  envEmail: string;
  envPassword: string;
  defaultName: string;
  defaultEmail: string;
}): Promise<SeedAccount> {
  const {
    prompt,
    label,
    role,
    envName,
    envEmail,
    envPassword,
    defaultName,
    defaultEmail,
  } = options;

  const nameOverride = envValue(envName);
  const emailOverride = envValue(envEmail);
  const passwordOverride =
    readEnvPassword(envPassword) ?? readEnvPassword("SEED_DEV_PASSWORD");

  let name: string;
  let email: string;
  let password: string;

  if (prompt) {
    name = nameOverride
      ? assertName(nameOverride)
      : await askValidated(
          `nama ${label}`,
          () => askWithDefault(prompt, `Nama ${label}`, defaultName),
          assertName,
        );
    email = emailOverride
      ? assertEmail(emailOverride)
      : await askValidated(
          `email ${label}`,
          () => askWithDefault(prompt, `Email ${label}`, defaultEmail),
          assertEmail,
        );
    if (passwordOverride) {
      password = validatePassword(passwordOverride);
    } else {
      console.log(
        `Password ${label}: minimal ${PASSWORD_MIN_LENGTH} karakter (input disembunyikan).`,
      );
      password = await askValidated(
        `password ${label}`,
        () => prompt.askHidden(`Password ${label}`),
        validatePassword,
      );
    }
  } else {
    name = assertName(nameOverride ?? defaultName);
    email = assertEmail(emailOverride ?? defaultEmail);
    password = validatePassword(passwordOverride ?? DEFAULT_PASSWORD);
  }

  return { label, role, name, email, password };
}

async function resolveWorkspace(
  prompt: Prompt | null,
  existing: { name: string; slug: string } | null,
): Promise<{ name: string; slug: string }> {
  const defaultName = existing?.name ?? DEFAULT_WORKSPACE_NAME;
  const defaultSlug = existing?.slug ?? DEFAULT_WORKSPACE_SLUG;
  const nameOverride = envValue("SEED_WORKSPACE_NAME");
  const slugOverride = envValue("SEED_WORKSPACE_SLUG");

  if (!prompt) {
    return {
      name: assertName(nameOverride ?? defaultName),
      slug: validateSlug(slugOverride ?? defaultSlug),
    };
  }

  const name = nameOverride
    ? assertName(nameOverride)
    : await askValidated(
        "nama workspace",
        () => askWithDefault(prompt, "Nama workspace", defaultName),
        assertName,
      );
  const slug = slugOverride
    ? validateSlug(slugOverride)
    : await askValidated(
        "slug workspace",
        () =>
          askWithDefault(
            prompt,
            "Slug workspace (huruf kecil, angka, tanda hubung)",
            defaultSlug,
          ),
        validateSlug,
      );

  return { name, slug };
}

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
  const allowProd = process.argv.includes("--allow-prod");
  if (process.env.NODE_ENV === "production" && !allowProd) {
    throw new Error(
      "seed-dev-users tidak boleh dijalankan dengan NODE_ENV=production (gunakan --allow-prod untuk memaksa)",
    );
  }
  if (process.env.NODE_ENV === "production") {
    console.warn("PERINGATAN: menjalankan seed-dev-users di production dengan --allow-prod.");
  }

  const interactive = Boolean(process.stdin.isTTY && process.stdout.isTTY);
  const prompt = interactive ? createPrompt() : null;

  try {
    // SYSTEM: provisioning dev platform-level (user, workspace, role, membership).
    const db = systemDb();

    const existingWorkspace =
      (await db.workspace.findUnique({ where: { slug: DEFAULT_WORKSPACE_SLUG } })) ??
      (await db.workspace.findFirst({ orderBy: { createdAt: "asc" } }));

    const admin = await resolveAccount({
      prompt,
      label: ACCOUNT_DEFAULTS.admin.label,
      role: ACCOUNT_DEFAULTS.admin.role,
      envName: "SEED_ADMIN_NAME",
      envEmail: "SEED_ADMIN_EMAIL",
      envPassword: "SEED_ADMIN_PASSWORD",
      defaultName: ACCOUNT_DEFAULTS.admin.name,
      defaultEmail: ACCOUNT_DEFAULTS.admin.email,
    });
    const user = await resolveAccount({
      prompt,
      label: ACCOUNT_DEFAULTS.user.label,
      role: ACCOUNT_DEFAULTS.user.role,
      envName: "SEED_USER_NAME",
      envEmail: "SEED_USER_EMAIL",
      envPassword: "SEED_USER_PASSWORD",
      defaultName: ACCOUNT_DEFAULTS.user.name,
      defaultEmail: ACCOUNT_DEFAULTS.user.email,
    });
    const workspaceInput = await resolveWorkspace(prompt, existingWorkspace);

    const accounts = await Promise.all(
      [admin, user].map(async (account) => ({
        ...account,
        passwordHash: await hashPassword(account.password),
      })),
    );
    const now = new Date();

    const result = await db.$transaction(async (tx) => {
      await assertCatalogSeeded(tx);

      let workspace = await tx.workspace.findUnique({
        where: { slug: workspaceInput.slug },
      });
      if (!workspace) {
        workspace = await tx.workspace.create({
          data: {
            id: randomUUID(),
            name: workspaceInput.name,
            slug: workspaceInput.slug,
            status: "ACTIVE",
          },
        });
      } else if (workspace.name !== workspaceInput.name || workspace.status !== "ACTIVE") {
        workspace = await tx.workspace.update({
          where: { id: workspace.id },
          data: { name: workspaceInput.name, status: "ACTIVE" },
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
          // Password di-reset: cabut sesi lama milik akun ini.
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
    console.log("Password  : tidak ditampilkan (gunakan password yang diinput/di-env)");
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
  } finally {
    prompt?.close();
  }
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
