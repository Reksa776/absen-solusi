import { createHash } from "node:crypto";
import { existsSync, statSync } from "node:fs";
import { mkdir, readFile, rename, writeFile } from "node:fs/promises";
import { dirname, isAbsolute, join, resolve } from "node:path";

export type MobileReleaseVersion = {
  latestVersion: string;
  buildNumber: number;
  forceUpdate: boolean;
  changelog: string;
  downloadUrl: string;
};

export type MobileReleaseManifest = MobileReleaseVersion & {
  versionName: string;
  versionCode: number;
  apkUrl: string;
  sha256: string | null;
  releaseNotes: string;
};

export const APK_FILENAME = "absensi-mobile.apk";
export const VERSION_FILENAME = "version.json";

export const DEFAULT_MOBILE_VERSION: MobileReleaseVersion = {
  latestVersion: "1.0.0",
  buildNumber: 1,
  forceUpdate: false,
  changelog: "",
  downloadUrl: "",
};

/**
 * Cari root monorepo (folder yang berisi `package.json` dan `apps/`).
 * Dipakai agar path relatif seperti `storage/releases` di `.env` selalu
 * dihitung dari root proyek, bukan dari cwd proses (mis. `apps/web`).
 */
function findProjectRoot(start: string = process.cwd()): string {
  let current = resolve(start);
  for (let depth = 0; depth < 8; depth += 1) {
    if (
      existsSync(join(current, "package.json")) &&
      existsSync(join(current, "apps"))
    ) {
      return current;
    }
    const parent = dirname(current);
    if (parent === current) break;
    current = parent;
  }
  return resolve(start);
}

function hasReleaseFiles(directory: string): boolean {
  return (
    existsSync(join(directory, VERSION_FILENAME)) ||
    existsSync(join(directory, APK_FILENAME))
  );
}

function pickReleaseDirectory(candidates: string[]): string {
  const unique = [...new Set(candidates)];
  return (
    unique.find((candidate) => hasReleaseFiles(candidate)) ??
    unique.find((candidate) => existsSync(candidate)) ??
    (unique[0] as string)
  );
}

/**
 * Folder rilis: MOBILE_RELEASE_DIR bila diset, jika tidak `storage/releases`
 * di root proyek. Path relatif di-resolve terhadap root proyek, cwd, dan root
 * repo; kandidat yang benar-benar berisi version.json/APK dipilih lebih dulu.
 */
export function releaseDirectory(): string {
  const cwd = resolve(process.cwd());
  const projectRoot = findProjectRoot(cwd);
  const roots = [projectRoot, cwd, resolve(projectRoot, "..")];
  const configured = process.env.MOBILE_RELEASE_DIR?.trim();
  if (configured) {
    if (isAbsolute(configured)) return resolve(configured);
    return pickReleaseDirectory(roots.map((root) => resolve(root, configured)));
  }
  return pickReleaseDirectory(
    roots.flatMap((root) => [
      join(root, "storage", "releases"),
      resolve(root, "..", "..", "storage", "releases"),
    ]),
  );
}

export function versionFilePath(): string {
  return join(releaseDirectory(), VERSION_FILENAME);
}

export function apkFilePath(): string {
  return join(releaseDirectory(), APK_FILENAME);
}

function text(value: unknown, fallback: string): string {
  return typeof value === "string" ? value : fallback;
}

/** Metadata dari klien/berkas selalu dinormalisasi agar endpoint stabil. */
export function normalizeMobileVersion(raw: unknown): MobileReleaseVersion {
  if (raw === null || typeof raw !== "object") {
    return { ...DEFAULT_MOBILE_VERSION };
  }
  const value = raw as Record<string, unknown>;
  const latest = text(value.latestVersion, "").trim();
  const parsedBuild =
    typeof value.buildNumber === "number"
      ? value.buildNumber
      : Number(text(value.buildNumber, ""));
  return {
    latestVersion: /^\d+(\.\d+){0,3}$/.test(latest)
      ? latest
      : DEFAULT_MOBILE_VERSION.latestVersion,
    buildNumber:
      Number.isInteger(parsedBuild) && parsedBuild > 0
        ? parsedBuild
        : DEFAULT_MOBILE_VERSION.buildNumber,
    forceUpdate: value.forceUpdate === true,
    changelog: text(value.changelog, "").slice(0, 4000),
    downloadUrl: text(value.downloadUrl, "").trim(),
  };
}

export async function readMobileVersion(): Promise<MobileReleaseVersion> {
  try {
    const content = await readFile(versionFilePath(), "utf8");
    return normalizeMobileVersion(JSON.parse(content));
  } catch {
    return { ...DEFAULT_MOBILE_VERSION };
  }
}

/** SHA-256 berkas APK yang tersimpan; null bila APK belum diunggah. */
export async function apkSha256(): Promise<string | null> {
  try {
    const bytes = await readFile(apkFilePath());
    return createHash("sha256").update(bytes).digest("hex");
  } catch {
    return null;
  }
}

/** Metadata rilis untuk aplikasi Android (mendukung nama field versi baru). */
export async function readReleaseManifest(): Promise<MobileReleaseManifest> {
  const version = await readMobileVersion();
  return {
    ...version,
    versionName: version.latestVersion,
    versionCode: version.buildNumber,
    apkUrl: version.downloadUrl || "/api/mobile/apk/latest",
    sha256: await apkSha256(),
    releaseNotes: version.changelog,
  };
}

export async function writeMobileVersion(
  input: MobileReleaseVersion,
): Promise<MobileReleaseVersion> {
  const version = normalizeMobileVersion(input);
  await mkdir(releaseDirectory(), { recursive: true });
  const target = versionFilePath();
  const temporary = `${target}.tmp`;
  await writeFile(temporary, JSON.stringify(version, null, 2), "utf8");
  await rename(temporary, target);
  return version;
}

export function apkInfo(): { size: number; updatedAt: Date } | null {
  try {
    const stats = statSync(apkFilePath());
    return stats.isFile() ? { size: stats.size, updatedAt: stats.mtime } : null;
  } catch {
    return null;
  }
}

export async function storeApk(bytes: Uint8Array): Promise<{ size: number }> {
  await mkdir(releaseDirectory(), { recursive: true });
  const target = apkFilePath();
  const temporary = `${target}.tmp`;
  await writeFile(temporary, bytes);
  await rename(temporary, target);
  return { size: bytes.byteLength };
}
