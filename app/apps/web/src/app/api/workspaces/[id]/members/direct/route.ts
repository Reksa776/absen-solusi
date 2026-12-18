import {
  directAddMember,
  getClientIp,
  HttpError,
  jsonResponse,
  readJsonBody,
  requirePermission,
} from "@absensi/auth";

import { assertWorkspaceWriteLimit, handleRouteError } from "@/lib/api";

export const dynamic = "force-dynamic";

function requiredRawString(
  body: Record<string, unknown>,
  field: string,
  maxLength: number,
): string {
  const value = body[field];
  if (typeof value !== "string" || value.length === 0) {
    throw new HttpError(400, "INVALID_INPUT", `Field ${field} wajib diisi`);
  }
  if (value.length > maxLength) {
    throw new HttpError(400, "INVALID_INPUT", `Field ${field} terlalu panjang`);
  }
  return value;
}

function optionalId(
  body: Record<string, unknown>,
  field: string,
): string | null {
  const value = body[field];
  if (value === undefined || value === null || value === "") return null;
  if (typeof value !== "string") {
    throw new HttpError(400, "INVALID_INPUT", `Field ${field} tidak valid`);
  }
  return value.trim();
}

function optionalText(
  body: Record<string, unknown>,
  field: string,
  maxLength: number,
): string | null {
  const value = body[field];
  if (value === undefined || value === null || value === "") return null;
  if (typeof value !== "string" || value.length > maxLength) {
    throw new HttpError(400, "INVALID_INPUT", `Field ${field} tidak valid`);
  }
  return value.trim() || null;
}

function optionalDate(body: Record<string, unknown>, field: string): Date | null {
  const value = body[field];
  if (value === undefined || value === null || value === "") return null;
  if (typeof value !== "string" || !/^\d{4}-\d{2}-\d{2}$/.test(value)) {
    throw new HttpError(400, "INVALID_INPUT", `Field ${field} tidak valid`);
  }
  const date = new Date(`${value}T00:00:00.000Z`);
  if (Number.isNaN(date.getTime()) || date.toISOString().slice(0, 10) !== value) {
    throw new HttpError(400, "INVALID_INPUT", `Field ${field} tidak valid`);
  }
  return date;
}

function optionalNumber(
  body: Record<string, unknown>,
  field: string,
  max: number,
  integer = false,
): number | null {
  const value = body[field];
  if (value === undefined || value === null || value === "") return null;
  const parsed = typeof value === "number" ? value : Number(value);
  if (
    !Number.isFinite(parsed) ||
    parsed < 0 ||
    parsed > max ||
    (integer && !Number.isInteger(parsed))
  ) {
    throw new HttpError(400, "INVALID_INPUT", `Field ${field} tidak valid`);
  }
  return parsed;
}

function employeeProfile(value: unknown) {
  if (typeof value !== "object" || value === null || Array.isArray(value)) {
    throw new HttpError(400, "INVALID_INPUT", "Data profil karyawan tidak valid");
  }
  const profile = value as Record<string, unknown>;
  return {
    employeeNumber: requiredRawString(profile, "employeeNumber", 80).trim(),
    birthPlace: optionalText(profile, "birthPlace", 160),
    birthDate: optionalDate(profile, "birthDate"),
    gender: requiredRawString(profile, "gender", 20),
    bloodType: optionalText(profile, "bloodType", 5),
    maritalStatus: optionalText(profile, "maritalStatus", 30),
    religion: optionalText(profile, "religion", 40),
    motherName: optionalText(profile, "motherName", 160),
    identityType: optionalText(profile, "identityType", 40),
    identityNumber: optionalText(profile, "identityNumber", 80),
    identityAddress: optionalText(profile, "identityAddress", 5000),
    identityProvince: optionalText(profile, "identityProvince", 100),
    identityCity: optionalText(profile, "identityCity", 120),
    domicileAddress: optionalText(profile, "domicileAddress", 5000),
    domicileProvince: optionalText(profile, "domicileProvince", 100),
    domicileCity: optionalText(profile, "domicileCity", 120),
    phone: optionalText(profile, "phone", 40),
    timeZone: optionalText(profile, "timeZone", 64) ?? "Asia/Jakarta",
    notes: optionalText(profile, "notes", 10000),
    educationLevel: optionalText(profile, "educationLevel", 40),
    educationMajor: optionalText(profile, "educationMajor", 160),
    educationInstitution: optionalText(profile, "educationInstitution", 200),
    graduationYear: optionalNumber(profile, "graduationYear", 2200, true),
    employmentType: optionalText(profile, "employmentType", 40),
    leaveAccrualStartDate: optionalDate(profile, "leaveAccrualStartDate"),
    leaveBalance: optionalNumber(profile, "leaveBalance", 3650),
    leaveEndsAt: optionalDate(profile, "leaveEndsAt"),
  };
}

export async function POST(
  request: Request,
  context: { params: Promise<{ id: string }> },
): Promise<Response> {
  try {
    const { ctx } = await requirePermission(request, "member.invite");
    await assertWorkspaceWriteLimit(ctx.userId, "workspace.member");
    const { id } = await context.params;
    const body = await readJsonBody(request);
    const result = await directAddMember({
      ctx,
      workspaceId: id,
      name: requiredRawString(body, "name", 120),
      email: requiredRawString(body, "email", 255),
      password: requiredRawString(body, "password", 128),
      status: typeof body.status === "string" ? body.status : undefined,
      joinedAt: optionalDate(body, "joinedAt"),
      officeId: optionalId(body, "officeId"),
      divisionId: optionalId(body, "divisionId"),
      positionId: optionalId(body, "positionId"),
      profile: employeeProfile(body.profile),
      shiftId: optionalId(body, "shiftId"),
      ip: getClientIp(request),
      userAgent: request.headers.get("user-agent"),
    });
    return jsonResponse(result, 201);
  } catch (error) {
    return handleRouteError(error);
  }
}
