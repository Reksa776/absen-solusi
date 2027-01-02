import { createHash, randomUUID } from "node:crypto";
import { mkdir, writeFile } from "node:fs/promises";
import { join } from "node:path";

import { withTenant, writeAudit, type TenantContext } from "@absensi/database";

import { assertAttendanceDevice, type DeviceIdentity } from "./devices.js";
import { HttpError } from "./http.js";
import {
  createWorkPatternRuleIndex,
  evaluateAttendanceSchedule,
  isOvernightPattern,
  isScheduledWorkday,
  timeToMinutes,
  workPatternRuleFor,
  zonedMinutesOfDay,
} from "./work-pattern-schedule.js";
import {
  addDaysToDayKey,
  dayKeyToDate,
  zonedDateKey,
} from "./zoned-day.js";
import {
  parseWorkPlanItemTitles,
  upsertWorkPlanRecord,
  type RemoteWorkMode,
} from "./work-plans.js";

export const ACCURACY_THRESHOLD_METERS = 100;
export const MAX_PHOTO_BYTES = 5 * 1024 * 1024;
export const MAX_SPEED_KMH = 200;
/** Toleransi selisih jam perangkat ke depan; lebih dari ini ditolak. */
export const CLIENT_TIMESTAMP_FUTURE_TOLERANCE_MS = 5 * 60_000;
/** Batas umur antrean offline yang masih diterima. */
export const CLIENT_TIMESTAMP_MAX_AGE_MS = 7 * 24 * 60 * 60_000;
/** Selisih kecil ke depan tetap disimpan tetapi ditandai suspicious. */
export const CLIENT_TIMESTAMP_SKEW_FLAG_MS = 2 * 60_000;
/** Sesi check-in terbuka H sebelumnya boleh ditutup sampai 48 jam (H+1). */
export const OPEN_SESSION_MAX_HOURS = 48;
/** Foto hanya disajikan lewat endpoint ber-otorisasi, bukan direktori publik. */
export const ATTENDANCE_PHOTO_URL_PREFIX = "/api/attendance/";

export function haversineMeters(
  lat1: number,
  lon1: number,
  lat2: number,
  lon2: number,
): number {
  const radius = 6_371_000;
  const rad = (value: number) => (value * Math.PI) / 180;
  const dLat = rad(lat2 - lat1);
  const dLon = rad(lon2 - lon1);
  const a =
    Math.sin(dLat / 2) ** 2 +
    Math.cos(rad(lat1)) * Math.cos(rad(lat2)) * Math.sin(dLon / 2) ** 2;
  return 2 * radius * Math.asin(Math.sqrt(a));
}

export type AttendancePhoto = { bytes: Uint8Array; filename: string; contentType: string };
export type AttendanceType = "CHECK_IN" | "CHECK_OUT";

type EventTimeRow = {
  id: string;
  timestampServer: Date;
  clientCapturedAt: Date | null;
};

/** Urutan kejadian memakai waktu perangkat bila ada, lalu waktu server. */
function eventTimeMs(row: EventTimeRow): number {
  return (row.clientCapturedAt ?? row.timestampServer).getTime();
}

function latestByEventTime<T extends EventTimeRow>(rows: readonly T[]): T | null {
  let latest: T | null = null;
  for (const row of rows) {
    if (!latest) {
      latest = row;
      continue;
    }
    const diff = eventTimeMs(row) - eventTimeMs(latest);
    if (diff > 0 || (diff === 0 && row.id > latest.id)) latest = row;
  }
  return latest;
}

export type RecordAttendanceInput = {
  ctx: TenantContext;
  type: AttendanceType;
  latitude: number;
  longitude: number;
  accuracyMeters: number;
  isMockLocation: boolean;
  deviceInfo?: string | null;
  deviceIdentity?: DeviceIdentity | null;
  workMode?: "OFFICE" | "WFO" | "WFH" | "WFC" | "OUT_OF_TOWN";
  locationNote?: string | null;
  workPlanItems?: unknown;
  outOfTownReason?: string | null;
  notes?: string | null;
  faceVerified?: boolean;
  photo: AttendancePhoto;
  ip?: string | null;
  userAgent?: string | null;
  idempotencyKey?: string | null;
  /** Waktu asli saat tap absen di perangkat (sudah/akan divalidasi). */
  clientCapturedAt?: Date | null;
  now?: Date;
};

export type AttendanceResult = {
  id: string;
  type: AttendanceType;
  timestampServer: string;
  /** Waktu penerimaan server (sama dengan timestampServer) untuk audit trail. */
  serverReceivedAt?: string;
  clientCapturedAt?: string | null;
  distanceMeters: number;
  accuracyMeters: number;
  isSuspicious: boolean;
  photoUrl: string;
  workMode?: "OFFICE" | "WFH" | "WFC" | "OUT_OF_TOWN";
  locationNote?: string | null;
  workPlanId?: string | null;
  workDate?: string;
  outOfRadius?: boolean;
  approvalStatus?: "PENDING" | "APPROVED" | "REJECTED";
  outOfTownReason?: string | null;
  notes?: string | null;
  faceVerified?: boolean;
  attendanceStatus?: "ON_TIME" | "LATE" | "EARLY_LEAVE" | "OFF_DAY";
  lateMinutes?: number;
  earlyLeaveMinutes?: number;
  workPatternId?: string | null;
  workPatternName?: string | null;
  scheduledStart?: string | null;
  scheduledEnd?: string | null;
  isWorkday?: boolean | null;
};

type AttendanceReplayRow = {
  id: string;
  type: string;
  timestampServer: Date;
  clientCapturedAt: Date | null;
  distanceMeters: number;
  accuracyMeters: number;
  isSuspicious: boolean;
  photoUrl: string;
  workMode: string;
  locationNote: string | null;
  workDate: Date;
  outOfRadius: boolean;
  approvalStatus: string;
  outOfTownReason: string | null;
};

function toReplayResult(replay: AttendanceReplayRow): AttendanceResult {
  return {
    id: replay.id,
    type: replay.type as AttendanceType,
    timestampServer: replay.timestampServer.toISOString(),
    serverReceivedAt: replay.timestampServer.toISOString(),
    clientCapturedAt: replay.clientCapturedAt?.toISOString() ?? null,
    distanceMeters: replay.distanceMeters,
    accuracyMeters: replay.accuracyMeters,
    isSuspicious: replay.isSuspicious,
    photoUrl: replay.photoUrl,
    workMode: replay.workMode as "OFFICE" | "WFH" | "WFC" | "OUT_OF_TOWN",
    locationNote: replay.locationNote,
    workDate: replay.workDate.toISOString().slice(0, 10),
    outOfRadius: replay.outOfRadius,
    approvalStatus: replay.approvalStatus as "PENDING" | "APPROVED" | "REJECTED",
    outOfTownReason: replay.outOfTownReason,
  };
}

function assertCoordinate(value: number, label: string, min: number, max: number): void {
  if (!Number.isFinite(value) || value < min || value > max) {
    throw new HttpError(400, "INVALID_COORDINATE", `${label} tidak valid`);
  }
}

function detectPhotoContentType(bytes: Uint8Array): string | null {
  if (bytes.byteLength >= 3 && bytes[0] === 0xff && bytes[1] === 0xd8 && bytes[2] === 0xff) {
    return "image/jpeg";
  }
  if (
    bytes.byteLength >= 8 &&
    bytes[0] === 0x89 &&
    bytes[1] === 0x50 &&
    bytes[2] === 0x4e &&
    bytes[3] === 0x47 &&
    bytes[4] === 0x0d &&
    bytes[5] === 0x0a &&
    bytes[6] === 0x1a &&
    bytes[7] === 0x0a
  ) {
    return "image/png";
  }
  if (
    bytes.byteLength >= 12 &&
    bytes[0] === 0x52 &&
    bytes[1] === 0x49 &&
    bytes[2] === 0x46 &&
    bytes[3] === 0x46 &&
    bytes[8] === 0x57 &&
    bytes[9] === 0x45 &&
    bytes[10] === 0x42 &&
    bytes[11] === 0x50
  ) {
    return "image/webp";
  }
  return null;
}

async function storePhoto(
  input: AttendancePhoto,
  attendanceId: string,
): Promise<{ url: string; hash: string; path: string }> {
  if (input.bytes.byteLength === 0 || input.bytes.byteLength > MAX_PHOTO_BYTES) {
    throw new HttpError(400, "INVALID_PHOTO", "Foto wajib dan maksimal 5 MB");
  }
  // Tipe konten dari klien dapat dipalsukan; validasi dari magic bytes.
  if (!detectPhotoContentType(input.bytes)) {
    throw new HttpError(400, "INVALID_PHOTO", "Foto harus JPEG, PNG, atau WebP");
  }
  const dir = process.env.ATTENDANCE_PHOTO_DIR ?? join(/*turbopackIgnore: true*/ process.cwd(), "storage", "attendance");
  await mkdir(/*turbopackIgnore: true*/ dir, { recursive: true, mode: 0o700 });
  // Nama file = id absensi; tipe konten dideteksi dari magic bytes saat dibaca.
  const path = join(/*turbopackIgnore: true*/ dir, attendanceId);
  await writeFile(/*turbopackIgnore: true*/ path, input.bytes, { mode: 0o600 });
  return {
    url: `${ATTENDANCE_PHOTO_URL_PREFIX}${attendanceId}/photo`,
    hash: createHash("sha256").update(input.bytes).digest("hex"),
    path,
  };
}

export async function recordAttendance(input: RecordAttendanceInput): Promise<AttendanceResult> {
  assertCoordinate(input.latitude, "latitude", -90, 90);
  assertCoordinate(input.longitude, "longitude", -180, 180);
  if (!Number.isFinite(input.accuracyMeters) || input.accuracyMeters <= 0) {
    throw new HttpError(400, "INVALID_ACCURACY", "accuracy_meters tidak valid");
  }
  if (input.isMockLocation) {
    throw new HttpError(403, "MOCK_LOCATION_DETECTED", "Mock location terdeteksi");
  }
  if (input.accuracyMeters > ACCURACY_THRESHOLD_METERS) {
    throw new HttpError(400, "ACCURACY_TOO_LOW", "Akurasi GPS terlalu rendah");
  }
  const isOutOfTown = input.workMode === "OUT_OF_TOWN";
  const outOfTownReason = (input.outOfTownReason ?? "").trim();
  if (isOutOfTown && (outOfTownReason.length < 10 || outOfTownReason.length > 500)) {
    throw new HttpError(400, "INVALID_OUT_OF_TOWN_REASON", "Alasan dinas luar kota 10–500 karakter");
  }
  const explicitRemote: RemoteWorkMode | null =
    input.workMode === "WFH" || input.workMode === "WFC" ? input.workMode : null;
  const locationNote = (input.locationNote ?? "").trim();
  if (locationNote.length > 255) {
    throw new HttpError(400, "INVALID_LOCATION_NOTE", "Lokasi kerja maksimal 255 karakter");
  }
  const workPlanItems = parseWorkPlanItemTitles(input.workPlanItems, {
    required: false,
  });
  if (input.type === "CHECK_IN" && explicitRemote && workPlanItems.length === 0) {
    throw new HttpError(
      400,
      "WORK_PLAN_REQUIRED",
      "Rencana kerja minimal 1 tugas untuk WFH atau WFC",
    );
  }
  const now = input.now ?? new Date();
  let clientCapturedAt: Date | null = null;
  if (input.clientCapturedAt !== undefined && input.clientCapturedAt !== null) {
    if (
      !(input.clientCapturedAt instanceof Date) ||
      Number.isNaN(input.clientCapturedAt.getTime())
    ) {
      throw new HttpError(
        400,
        "INVALID_CLIENT_TIMESTAMP",
        "Waktu absensi dari perangkat tidak valid",
      );
    }
    const skewMs = input.clientCapturedAt.getTime() - now.getTime();
    if (skewMs > CLIENT_TIMESTAMP_FUTURE_TOLERANCE_MS) {
      throw new HttpError(
        400,
        "INVALID_CLIENT_TIMESTAMP",
        "Waktu absensi dari perangkat berada di masa depan",
      );
    }
    if (-skewMs > CLIENT_TIMESTAMP_MAX_AGE_MS) {
      throw new HttpError(
        400,
        "CLIENT_TIMESTAMP_TOO_OLD",
        "Waktu absensi dari perangkat terlalu lama",
      );
    }
    clientCapturedAt = new Date(input.clientCapturedAt.getTime());
  }
  const eventTime = clientCapturedAt ?? now;
  const clientSkewMs = clientCapturedAt ? clientCapturedAt.getTime() - now.getTime() : 0;
  await assertAttendanceDevice({
    ctx: input.ctx,
    identity: input.deviceIdentity ?? null,
    ip: input.ip ?? null,
    userAgent: input.userAgent ?? null,
  });

  const attendanceId = randomUUID();
  const stored = await storePhoto(input.photo, attendanceId);
  let committed = false;
  try {
    return await withTenant(input.ctx, async (db) => {
      // Kunci baris member agar check-in/check-out berurutan per karyawan
      // dan dua permintaan bersamaan tidak bisa sama-sama lolos.
      await db.workspaceMember.updateMany({
        where: { id: input.ctx.memberId },
        data: { updatedAt: new Date() },
      });
      if (input.idempotencyKey) {
        const replay = await db.attendanceLog.findFirst({
          where: { memberId: input.ctx.memberId, idempotencyKey: input.idempotencyKey },
        });
        if (replay) {
          if (replay.type !== input.type) {
            throw new HttpError(
              409,
              "IDEMPOTENCY_CONFLICT",
              "Idempotency-Key sudah dipakai untuk tipe absensi lain",
            );
          }
          return toReplayResult(replay);
        }
      }
      const member = await db.workspaceMember.findFirst({
        where: { id: input.ctx.memberId },
        select: { officeLocationId: true },
      });
      const offices = await db.officeLocation.findMany({
        where: { isActive: true },
        orderBy: [{ createdAt: "asc" }, { id: "asc" }],
      });
      const attendanceSetting = await db.attendanceSetting.findFirst();
      const radiusPolicy = attendanceSetting?.gpsRadiusPolicy ?? "STRICT";
      const patternAssignment = await db.workPatternAssignment.findFirst({
        where: { memberId: input.ctx.memberId },
        include: { workPattern: { include: { days: true } } },
      });
      const assignedOffice = member?.officeLocationId
        ? offices.find((row) => row.id === member.officeLocationId)
        : undefined;
      const officeTimezone = assignedOffice?.timezone ?? offices[0]?.timezone ?? "UTC";
      // Pola Kerja karyawan adalah sumber utama timezone; fallback ke kantor.
      const timezone = patternAssignment?.workPattern.timezone ?? officeTimezone;
      // Semua kalkulasi hari/jadwal memakai waktu kejadian asli (client
      // captured bila ada) agar sinkronisasi offline tidak salah workDate.
      const localMinutes = zonedMinutesOfDay(eventTime, timezone);
      const todayKey = zonedDateKey(eventTime, timezone);
      const today = dayKeyToDate(todayKey);
      const yesterday = dayKeyToDate(addDaysToDayKey(todayKey, -1));
      const patternIndex = createWorkPatternRuleIndex(
        patternAssignment
          ? [
              {
                memberId: input.ctx.memberId,
                workPattern: patternAssignment.workPattern,
              },
            ]
          : [],
      );
      const yesterdayRule = workPatternRuleFor(patternIndex, input.ctx.memberId, yesterday);
      // Check-out pagi H+1 tetap milik sesi Pola Kerja yang dimulai H.
      let workDate =
        yesterdayRule &&
        yesterdayRule.isWorkday &&
        isOvernightPattern(yesterdayRule.startTime, yesterdayRule.endTime) &&
        localMinutes < timeToMinutes(yesterdayRule.endTime)
          ? yesterday
          : today;
      // Fallback lintas hari tanpa Pola Kerja overnight: bila sesi check-in
      // masih terbuka (<= 24 jam) pada workDate sebelumnya, check-out menutup
      // sesi itu sehingga workDate tidak terpotong ke hari berikutnya.
      if (input.type === "CHECK_OUT") {
        const rowsForWorkDate = await db.attendanceLog.findMany({
          where: { memberId: input.ctx.memberId, workDate },
          select: { id: true, type: true, timestampServer: true, clientCapturedAt: true },
        });
        const latestForWorkDate = latestByEventTime(rowsForWorkDate);
        if (!latestForWorkDate || latestForWorkDate.type !== "CHECK_IN") {
          const allRows = await db.attendanceLog.findMany({
            where: { memberId: input.ctx.memberId },
            select: {
              id: true,
              type: true,
              workDate: true,
              timestampServer: true,
              clientCapturedAt: true,
            },
          });
          const latestOverall = latestByEventTime(allRows);
          if (latestOverall && latestOverall.type === "CHECK_IN") {
            const latestEvent = latestOverall.clientCapturedAt ?? latestOverall.timestampServer;
            const elapsed = eventTime.getTime() - latestEvent.getTime();
            if (
              elapsed >= 0 &&
              elapsed <= OPEN_SESSION_MAX_HOURS * 3_600_000 &&
              latestOverall.workDate.getTime() < workDate.getTime()
            ) {
              workDate = latestOverall.workDate;
            }
          }
        }
      }

      const remoteRequest = await db.wfhRequest.findFirst({
        where: {
          memberId: input.ctx.memberId,
          date: workDate,
          status: "APPROVED",
        },
        select: { id: true, workMode: true, locationNote: true },
      });
      // Pengajuan yang disetujui menentukan mode remote; klien baru boleh
      // mengirim WFH/WFC langsung dan tetap menunggu persetujuan admin bila
      // belum ada pengajuan yang disetujui.
      const remoteMode: RemoteWorkMode | null =
        explicitRemote ??
        (remoteRequest
          ? remoteRequest.workMode === "WFC"
            ? "WFC"
            : "WFH"
          : null);
      const effectiveLocationNote = locationNote || (remoteRequest?.locationNote ?? "").trim();
      if (remoteMode === "WFC" && !effectiveLocationNote && input.type === "CHECK_IN") {
        throw new HttpError(
          400,
          "LOCATION_REQUIRED",
          "Nama cafe/coworking/lokasi kerja wajib diisi untuk WFC",
        );
      }
      let office: { id: string; latitude: number; longitude: number; radiusMeters: number } | null =
        null;
      let distance = 0;
      const workMode: "OFFICE" | "WFH" | "WFC" | "OUT_OF_TOWN" = isOutOfTown
        ? "OUT_OF_TOWN"
        : remoteMode ?? "OFFICE";
      if (isOutOfTown || remoteMode) {
        // Dinas luar kota dan WFH/WFC tetap mencatat kantor terdekat untuk
        // audit jarak, tetapi tidak diblokir oleh geofence.
        const candidates = member?.officeLocationId
          ? offices.filter((row) => row.id === member.officeLocationId)
          : offices;
        let best: { office: (typeof offices)[number]; distance: number } | null = null;
        for (const candidate of candidates) {
          const candidateDistance = haversineMeters(
            input.latitude,
            input.longitude,
            candidate.latitude,
            candidate.longitude,
          );
          if (!best || candidateDistance < best.distance) {
            best = { office: candidate, distance: candidateDistance };
          }
        }
        office = best?.office ?? null;
        distance = best?.distance ?? 0;
      } else {
        if (offices.length === 0) {
          throw new HttpError(409, "OFFICE_NOT_CONFIGURED", "Lokasi kantor belum aktif");
        }

        if (member?.officeLocationId) {
          office = offices.find((row) => row.id === member.officeLocationId) ?? null;
          if (!office) {
            throw new HttpError(
              403,
              "OFFICE_ASSIGNMENT_INACTIVE",
              "Kantor yang ditugaskan tidak aktif",
            );
          }
          distance = haversineMeters(
            input.latitude,
            input.longitude,
            office.latitude,
            office.longitude,
          );
          if (distance > office.radiusMeters && radiusPolicy === "STRICT") {
            throw new HttpError(403, "GEOFENCE_VIOLATION", "Anda berada di luar radius kantor");
          }
        } else {
          // Tanpa penugasan: pilih titik terdekat. Di luar radius hanya
          // ditolak saat kebijakan STRICT; FLAG menandai untuk approval.
          let best: { office: (typeof offices)[number]; distance: number } | null = null;
          for (const candidate of offices) {
            const candidateDistance = haversineMeters(
              input.latitude,
              input.longitude,
              candidate.latitude,
              candidate.longitude,
            );
            if (
              candidateDistance <= candidate.radiusMeters &&
              (!best || candidateDistance < best.distance)
            ) {
              best = { office: candidate, distance: candidateDistance };
            }
          }
          if (!best && radiusPolicy !== "STRICT") {
            for (const candidate of offices) {
              const candidateDistance = haversineMeters(
                input.latitude,
                input.longitude,
                candidate.latitude,
                candidate.longitude,
              );
              if (!best || candidateDistance < best.distance) {
                best = { office: candidate, distance: candidateDistance };
              }
            }
          }
          if (!best) {
            throw new HttpError(403, "GEOFENCE_VIOLATION", "Anda berada di luar radius kantor");
          }
          office = best.office;
          distance = best.distance;
        }
      }
      const outOfRadius = isOutOfTown
        ? true
        : remoteMode
          ? false
          : office
            ? distance > office.radiusMeters
            : false;
      const approvalStatus =
        isOutOfTown ||
        (outOfRadius && radiusPolicy === "FLAG") ||
        (remoteMode !== null && !remoteRequest)
          ? "PENDING"
          : "APPROVED";

      const selectedOffice = office ? offices.find((row) => row.id === office?.id) ?? null : null;
      const scheduleRule = workPatternRuleFor(patternIndex, input.ctx.memberId, workDate);
      const scheduleTimezone =
        scheduleRule?.timezone ?? selectedOffice?.timezone ?? timezone;
      const fallbackWorkday =
        !scheduleRule &&
        selectedOffice !== null &&
        isScheduledWorkday(null, workDate.getUTCDay());
      const fallbackLateMinutes =
        input.type === "CHECK_IN" && fallbackWorkday && selectedOffice
          ? Math.max(
              0,
              zonedMinutesOfDay(eventTime, scheduleTimezone) -
                timeToMinutes(selectedOffice.workStart) -
                (attendanceSetting?.defaultLateToleranceMinutes ?? 15),
            )
          : 0;
      const scheduleEvaluation = scheduleRule
        ? evaluateAttendanceSchedule({
            type: input.type,
            at: eventTime,
            rule: scheduleRule,
            timezone: scheduleTimezone,
          })
        : {
            status: fallbackWorkday
              ? fallbackLateMinutes > 0
                ? ("LATE" as const)
                : ("ON_TIME" as const)
              : ("OFF_DAY" as const),
            lateMinutes: fallbackLateMinutes,
            earlyLeaveMinutes: 0,
          };

      const startTime = scheduleRule?.startTime ?? selectedOffice?.workStart;
      const endTime = scheduleRule?.endTime ?? selectedOffice?.workEnd;
      const isWorkday = scheduleRule ? scheduleRule.isWorkday : startTime !== undefined;
      if (startTime && endTime && isWorkday) {
        const localNow = zonedMinutesOfDay(eventTime, scheduleTimezone);
        const startMinute = timeToMinutes(startTime);
        const endMinuteRaw = timeToMinutes(endTime);
        const endMinute = endMinuteRaw <= startMinute ? endMinuteRaw + 1440 : endMinuteRaw;
        const adjustedNow =
          endMinute > 1440 && localNow < startMinute ? localNow + 1440 : localNow;
        const earliestCheckInMinutes =
          scheduleRule?.earliestCheckInMinutes ?? attendanceSetting?.earliestCheckInMinutes;
        if (
          input.type === "CHECK_IN" &&
          earliestCheckInMinutes !== undefined &&
          localNow < startMinute - earliestCheckInMinutes
        ) {
          throw new HttpError(
            403,
            "CHECK_IN_TOO_EARLY",
            "Batas awal check-in belum tercapai",
          );
        }
        if (
          input.type === "CHECK_OUT" &&
          attendanceSetting &&
          adjustedNow > endMinute + attendanceSetting.maxCheckOutMinutes
        ) {
          throw new HttpError(
            403,
            "CHECK_OUT_WINDOW_CLOSED",
            "Batas waktu check-out sudah berakhir",
          );
        }
      }
      const notes = (input.notes ?? "").trim();
      if (notes.length > 500) {
        throw new HttpError(400, "INVALID_NOTES", "Catatan presensi maksimal 500 karakter");
      }

      const previousRows = await db.attendanceLog.findMany({
        where: { memberId: input.ctx.memberId },
        select: {
          id: true,
          type: true,
          workDate: true,
          timestampServer: true,
          clientCapturedAt: true,
          latitude: true,
          longitude: true,
        },
      });
      const previous = latestByEventTime(previousRows);
      const suspiciousReasons: string[] = [];
      if (input.accuracyMeters < 1) suspiciousReasons.push("accuracy_too_perfect");
      if (clientCapturedAt) {
        if (clientSkewMs > CLIENT_TIMESTAMP_SKEW_FLAG_MS) {
          suspiciousReasons.push("client_timestamp_future");
        }
        if (-clientSkewMs > 24 * 3_600_000) {
          suspiciousReasons.push("delayed_offline_sync");
        }
      }
      if (previous) {
        const previousEvent = previous.clientCapturedAt ?? previous.timestampServer;
        const elapsedHours = (eventTime.getTime() - previousEvent.getTime()) / 3_600_000;
        if (elapsedHours > 0) {
          const speed = haversineMeters(
            previous.latitude,
            previous.longitude,
            input.latitude,
            input.longitude,
          ) / 1000 / elapsedHours;
          if (speed > MAX_SPEED_KMH) suspiciousReasons.push("unrealistic_speed");
        }
        if (previous.latitude === input.latitude && previous.longitude === input.longitude) {
          suspiciousReasons.push("identical_coordinates");
        }
      }

      // Satu sesi pada satu workDate: check-in ditolak bila sesi terakhir
      // masih terbuka, check-out hanya boleh menutup sesi CHECK_IN terakhir.
      // Urutan memakai waktu kejadian agar sinkronisasi offline terlambat
      // tidak membalik sesi terakhir.
      const workDateRows = await db.attendanceLog.findMany({
        where: { memberId: input.ctx.memberId, workDate },
        select: { id: true, type: true, timestampServer: true, clientCapturedAt: true },
      });
      const latest = latestByEventTime(workDateRows);
      if (input.type === "CHECK_IN" && latest?.type === "CHECK_IN") {
        throw new HttpError(
          409,
          "ALREADY_CHECKED_IN",
          "Masih ada sesi check-in yang belum check-out",
        );
      }
      // Hari berganti tidak otomatis membuka sesi check-in baru: selama sesi
      // CHECK_IN H sebelumnya masih terbuka dalam window shift, arahkan untuk
      // menyelesaikan CHECK_OUT sesi tersebut lebih dulu.
      if (input.type === "CHECK_IN" && previous?.type === "CHECK_IN") {
        const previousEvent = previous.clientCapturedAt ?? previous.timestampServer;
        const elapsed = eventTime.getTime() - previousEvent.getTime();
        if (
          elapsed >= 0 &&
          elapsed <= OPEN_SESSION_MAX_HOURS * 3_600_000 &&
          previous.workDate.getTime() < workDate.getTime()
        ) {
          throw new HttpError(
            409,
            "OPEN_SESSION_CHECKOUT_REQUIRED",
            "Masih ada sesi check-in kemarin yang belum check-out. Selesaikan Presensi Keluar terlebih dahulu.",
          );
        }
      }
      if (input.type === "CHECK_OUT" && (!latest || latest.type !== "CHECK_IN")) {
        throw new HttpError(409, "NOT_CHECKED_IN", "Belum check-in untuk sesi ini");
      }

      try {
        const created = await db.attendanceLog.create({
          data: {
            id: attendanceId,
            tenantId: input.ctx.tenantId,
            memberId: input.ctx.memberId,
            workDate,
            type: input.type,
            timestampServer: now,
            clientCapturedAt,
            latitude: input.latitude,
            longitude: input.longitude,
            accuracyMeters: input.accuracyMeters,
            distanceMeters: distance,
            // WFH/WFC tidak terikat kantor; koordinat tetap dicatat untuk audit.
            officeLocationId: remoteMode ? null : (office?.id ?? null),
            workMode,
            locationNote: effectiveLocationNote || null,
            outOfRadius,
            outOfTownReason: isOutOfTown ? outOfTownReason : null,
            notes: notes || null,
            faceVerified: Boolean(input.faceVerified),
            approvalStatus,
            isMockLocation: false,
            isSuspicious: suspiciousReasons.length > 0,
            photoUrl: stored.url,
            photoHash: stored.hash,
            idempotencyKey: input.idempotencyKey ?? null,
            deviceInfo: input.deviceInfo?.slice(0, 255) ?? null,
            deviceName: input.deviceIdentity?.deviceName.slice(0, 120) ?? null,
            deviceId: input.deviceIdentity?.deviceId.slice(0, 128) ?? null,
            deviceModel: input.deviceIdentity?.deviceModel?.slice(0, 120) ?? null,
            deviceManufacturer:
              input.deviceIdentity?.deviceManufacturer?.slice(0, 120) ?? null,
            userAgent: input.userAgent?.slice(0, 255) ?? null,
          },
        });
        // Rencana kerja WFH/WFC disimpan bersama check-in agar to-do list
        // langsung tampil di beranda dan panel admin.
        let workPlanId: string | null = null;
        if (input.type === "CHECK_IN" && remoteMode) {
          const plan = await upsertWorkPlanRecord(db, {
            tenantId: input.ctx.tenantId,
            memberId: input.ctx.memberId,
            date: workDate,
            workMode: remoteMode,
            locationNote: effectiveLocationNote || null,
            attendanceId: created.id,
            requestId: remoteRequest?.id ?? null,
            items: workPlanItems.length > 0 ? workPlanItems : null,
          });
          workPlanId = plan.id;
        }
        await writeAudit(
          {
            tenantId: input.ctx.tenantId,
            actorType: "USER",
            actorUserId: input.ctx.userId,
            actorMemberId: input.ctx.memberId,
            action: input.type === "CHECK_IN" ? "attendance.check_in" : "attendance.check_out",
            resourceType: "attendance",
            resourceId: created.id,
            metadata: {
              distance_meters: distance,
              accuracy_meters: input.accuracyMeters,
              office_id: office?.id ?? null,
              work_mode: workMode,
              location_note: effectiveLocationNote || null,
              ...(isOutOfTown || remoteMode
                ? { out_of_radius: outOfRadius, approval_status: approvalStatus }
                : {}),
              wfh_request_id: remoteRequest?.id ?? null,
              work_plan_items: workPlanItems.length,
              work_pattern_id: scheduleRule?.workPatternId ?? null,
              attendance_status: scheduleEvaluation.status,
              late_minutes: scheduleEvaluation.lateMinutes,
              early_leave_minutes: scheduleEvaluation.earlyLeaveMinutes,
              suspicious_reasons: suspiciousReasons,
              offline_synced: input.deviceInfo?.trim() === "offline-queue",
              client_captured_at: clientCapturedAt?.toISOString() ?? null,
              server_received_at: now.toISOString(),
              client_timestamp_skew_seconds: clientCapturedAt
                ? Math.round(clientSkewMs / 1000)
                : null,
            },
            ip: input.ip ?? null,
            userAgent: input.userAgent ?? null,
          },
          db as never,
        );
        committed = true;
        return {
          id: created.id,
          type: input.type,
          timestampServer: now.toISOString(),
          serverReceivedAt: now.toISOString(),
          clientCapturedAt: clientCapturedAt?.toISOString() ?? null,
          distanceMeters: distance,
          accuracyMeters: input.accuracyMeters,
          isSuspicious: suspiciousReasons.length > 0,
          photoUrl: stored.url,
          workMode,
          locationNote: effectiveLocationNote || null,
          workPlanId,
          workDate: workDate.toISOString().slice(0, 10),
          outOfRadius,
          approvalStatus: approvalStatus as "PENDING" | "APPROVED",
          outOfTownReason: isOutOfTown ? outOfTownReason : null,
          notes: notes || null,
          faceVerified: Boolean(input.faceVerified),
          attendanceStatus: scheduleEvaluation.status,
          lateMinutes: scheduleEvaluation.lateMinutes,
          earlyLeaveMinutes: scheduleEvaluation.earlyLeaveMinutes,
          workPatternId: scheduleRule?.workPatternId ?? null,
          workPatternName: scheduleRule?.workPatternName ?? null,
          scheduledStart: scheduleRule?.startTime ?? null,
          scheduledEnd: scheduleRule?.endTime ?? null,
          isWorkday: scheduleRule ? scheduleRule.isWorkday : null,
        };
      } catch (error) {
        if (
          typeof error === "object" &&
          error !== null &&
          "code" in error &&
          (error as { code?: unknown }).code === "P2002"
        ) {
          const meta = (error as { meta?: { target?: unknown } }).meta;
          const target = Array.isArray(meta?.target)
            ? meta.target.map(String).join(",")
            : typeof meta?.target === "string"
              ? meta.target
              : "";
          if (target.toLowerCase().includes("idempotency")) {
            throw new HttpError(
              409,
              "IDEMPOTENCY_CONFLICT",
              "Idempotency-Key sudah dipakai untuk permintaan lain",
            );
          }
          throw new HttpError(
            409,
            input.type === "CHECK_IN" ? "ALREADY_CHECKED_IN" : "ALREADY_CHECKED_OUT",
            "Absensi hari ini sudah tercatat",
          );
        }
        throw error;
      }
    });
  } finally {
    if (!committed) {
      const { unlink } = await import("node:fs/promises");
      await unlink(stored.path).catch(() => undefined);
    }
  }
}

export async function listActiveOffices(ctx: TenantContext) {
  return withTenant(ctx, (db) =>
    db.officeLocation.findMany({
      where: { isActive: true },
      orderBy: [{ createdAt: "asc" }, { id: "asc" }],
      select: {
        id: true,
        name: true,
        address: true,
        latitude: true,
        longitude: true,
        radiusMeters: true,
        timezone: true,
        workStart: true,
        workEnd: true,
        isActive: true,
      },
    }),
  );
}

/** Kompatibilitas: kantor pertama; klien multi-lokasi memakai listActiveOffices. */
export async function getActiveOffice(ctx: TenantContext) {
  return (await listActiveOffices(ctx))[0] ?? null;
}

export async function listMyAttendance(input: {
  ctx: TenantContext;
  from?: string | undefined;
  to?: string | undefined;
}) {
  return withTenant(input.ctx, async (db) => {
    const [rows, member, offices, attendanceSetting, patternAssignment] = await Promise.all([
      db.attendanceLog.findMany({
        where: {
          memberId: input.ctx.memberId,
          ...(input.from || input.to
            ? {
                workDate: {
                  ...(input.from ? { gte: new Date(`${input.from}T00:00:00Z`) } : {}),
                  ...(input.to ? { lte: new Date(`${input.to}T00:00:00Z`) } : {}),
                },
              }
            : {}),
        },
        orderBy: { timestampServer: "desc" },
      }),
      db.workspaceMember.findFirst({
        where: { id: input.ctx.memberId },
        select: { officeLocationId: true },
      }),
      db.officeLocation.findMany({
        where: { isActive: true },
        orderBy: [{ createdAt: "asc" }, { id: "asc" }],
      }),
      db.attendanceSetting.findFirst(),
      db.workPatternAssignment.findFirst({
        where: { memberId: input.ctx.memberId },
        include: { workPattern: { include: { days: true } } },
      }),
    ]);
    const office = (member?.officeLocationId
      ? offices.find((row) => row.id === member.officeLocationId)
      : null) ?? offices[0] ?? null;
    const patternIndex = createWorkPatternRuleIndex(
      patternAssignment
        ? [{ memberId: input.ctx.memberId, workPattern: patternAssignment.workPattern }]
        : [],
    );
    // Terbaru di atas menurut waktu kejadian (clientCapturedAt ?? timestampServer).
    return [...rows].sort((left, right) => {
      const diff = eventTimeMs(right) - eventTimeMs(left);
      if (diff !== 0) return diff;
      const serverDiff = right.timestampServer.getTime() - left.timestampServer.getTime();
      if (serverDiff !== 0) return serverDiff;
      return right.id.localeCompare(left.id);
    }).map((row) => {
      const eventTime = row.clientCapturedAt ?? row.timestampServer;
      const rule = workPatternRuleFor(patternIndex, input.ctx.memberId, row.workDate);
      const timezone = rule?.timezone ?? office?.timezone ?? "UTC";
      const scheduledWorkday = rule
        ? rule.isWorkday
        : Boolean(office) && isScheduledWorkday(null, row.workDate.getUTCDay());
      const lateMinutes =
        row.type !== "CHECK_IN" || !scheduledWorkday
          ? 0
          : rule
            ? evaluateAttendanceSchedule({ type: "CHECK_IN", at: eventTime, rule, timezone })
                .lateMinutes
            : office
              ? Math.max(
                  0,
                  zonedMinutesOfDay(eventTime, timezone) -
                    timeToMinutes(office.workStart) -
                    (attendanceSetting?.defaultLateToleranceMinutes ?? 15),
                )
              : 0;
      return {
        ...row,
        attendanceStatus: !scheduledWorkday
          ? "OFF_DAY"
          : lateMinutes > 0
            ? "LATE"
            : "ON_TIME",
        lateMinutes,
        earlyLeaveMinutes: 0,
        workPatternId: rule?.workPatternId ?? null,
      };
    });
  });
}

/**
 * Ringkasan status presensi mobile: riwayat + sesi terbuka lintas hari
 * (check-in kemarin yang belum check-out dalam window 48 jam).
 */
export async function getMyAttendanceOverview(input: {
  ctx: TenantContext;
  from?: string | undefined;
  to?: string | undefined;
}) {
  const attendance = await listMyAttendance(input);
  const office = await getActiveOffice(input.ctx);
  const timezone = office?.timezone ?? "UTC";
  const now = new Date();
  const todayKey = zonedDateKey(now, timezone);
  const lastAttendance = attendance[0] ?? null;
  let openSession: (typeof attendance)[number] | null = null;
  if (lastAttendance && lastAttendance.type === "CHECK_IN") {
    const eventTime = lastAttendance.clientCapturedAt ?? lastAttendance.timestampServer;
    const elapsed = now.getTime() - eventTime.getTime();
    const sameWorkDate =
      lastAttendance.workDate.toISOString().slice(0, 10) === todayKey;
    const withinWindow =
      elapsed >= 0 && elapsed <= OPEN_SESSION_MAX_HOURS * 3_600_000;
    if (sameWorkDate || withinWindow) openSession = lastAttendance;
  }
  return {
    attendance,
    openSession,
    lastAttendance,
    requiresCheckout: openSession !== null,
    timezone,
    serverTime: now.toISOString(),
  };
}

export async function listWorkspaceAttendance(input: {
  ctx: TenantContext;
  workspaceId: string;
  date?: string | undefined;
  memberId?: string | undefined;
}) {
  if (input.workspaceId !== input.ctx.tenantId) {
    throw new HttpError(403, "WORKSPACE_NOT_FOUND", "Workspace tidak ditemukan");
  }
  return withTenant(input.ctx, (db) =>
    db.attendanceLog.findMany({
      where: {
        ...(input.memberId ? { memberId: input.memberId } : {}),
        ...(input.date
          ? { workDate: new Date(`${input.date}T00:00:00Z`) }
          : {}),
      },
      orderBy: { timestampServer: "desc" },
    }),
  );
}
