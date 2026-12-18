import Link from "next/link";
import { redirect } from "next/navigation";

import { ANALYTICS_RANGES, getAnalyticsDashboard } from "@absensi/auth";

import { requirePagePermission } from "@/lib/page-auth";
import { timeZoneLabel } from "@/lib/time-zone";

export const dynamic = "force-dynamic";

const RANGE_OPTIONS = [
  { value: "today", label: "Hari ini" },
  { value: "7d", label: "7 hari terakhir" },
  { value: "30d", label: "30 hari terakhir" },
  { value: "month", label: "Bulan berjalan" },
] as const;

type RangeValue = (typeof ANALYTICS_RANGES)[number];

const DATE_FORMAT = new Intl.DateTimeFormat("id-ID", {
  day: "numeric",
  month: "long",
  year: "numeric",
  timeZone: "UTC",
});

const SHORT_DATE_FORMAT = new Intl.DateTimeFormat("id-ID", {
  day: "numeric",
  month: "short",
  timeZone: "UTC",
});

function dateLabel(dayKey: string): string {
  return DATE_FORMAT.format(new Date(`${dayKey}T00:00:00.000Z`));
}

function shortDateLabel(dayKey: string): string {
  return SHORT_DATE_FORMAT.format(new Date(`${dayKey}T00:00:00.000Z`));
}

function pad2(value: number): string {
  return String(value).padStart(2, "0");
}

type KpiCard = {
  label: string;
  value: number | string;
  hint: string;
  bar?: number;
  tone?: "yellow" | "red";
};

export default async function AnalyticsPage({
  params,
  searchParams,
}: {
  params: Promise<{ id: string }>;
  searchParams: Promise<{ range?: string }>;
}) {
  const { id } = await params;
  const query = await searchParams;
  const { ctx } = await requirePagePermission("attendance.read");
  if (!ctx || ctx.tenantId !== id) redirect("/workspaces?error=forbidden");

  const rawRange = query.range?.trim();
  const range: RangeValue =
    RANGE_OPTIONS.find((option) => option.value === rawRange)?.value ?? "7d";
  const data = await getAnalyticsDashboard({
    ctx,
    workspaceId: id,
    range,
  });

  const scheduled = Math.max(1, data.scheduledDays);
  const presentBase = Math.max(1, data.presentDays);
  const pct = (value: number, base: number) =>
    Math.min(100, Math.round((value / base) * 100));
  const hasData =
    data.presentDays +
      data.absentDays +
      data.leaveDays +
      data.permitDays +
      data.wfhDays +
      data.wfcDays >
    0;
  const maxDayTotal = Math.max(
    1,
    ...data.trend.map(
      (day) => day.hadir + day.terlambat + day.izinCuti + day.alpa,
    ),
  );
  const trendHasData = data.trend.some(
    (day) => day.hadir + day.terlambat + day.izinCuti + day.alpa > 0,
  );
  const maxHour = Math.max(1, ...data.hours.map((bucket) => bucket.count));

  const cards: KpiCard[] = [
    {
      label: "Total kehadiran",
      value: data.presentDays,
      hint: `${data.totalCheckIns} check-in · ${data.totalMembers} member aktif`,
      bar: pct(data.presentDays, Math.max(1, data.scheduledDays)),
    },
    {
      label: "Tingkat kehadiran",
      value: `${data.attendanceRate}%`,
      hint: `${data.presentDays} dari ${data.scheduledDays} hari terjadwal`,
      bar: data.attendanceRate,
    },
    {
      label: "Terlambat",
      value: data.lateCount,
      hint: `Rata-rata ${data.averageLateMinutes} menit`,
      bar: pct(data.lateCount, presentBase),
      ...(data.lateCount > 0 ? { tone: "yellow" as const } : {}),
    },
    {
      label: "Tidak hadir",
      value: data.absentDays,
      hint: "Alpa / tidak hadir",
      bar: pct(data.absentDays, scheduled),
      ...(data.absentDays > 0 ? { tone: "red" as const } : {}),
    },
    {
      label: "Cuti",
      value: data.leaveDays,
      hint: "cuti disetujui",
    },
    {
      label: "Izin / sakit",
      value: data.permitDays,
      hint: "izin disetujui",
    },
    {
      label: "WFH / WFC",
      value: `${data.wfhDays} / ${data.wfcDays}`,
      hint: "hari WFH / WFC",
    },
    {
      label: "Anomali waktu",
      value: data.anomaly.flaggedSync,
      hint: `${data.anomaly.delayedOfflineSync} sync tertunda · ${data.anomaly.clientTimestampFuture} waktu maju`,
      ...(data.anomaly.flaggedSync > 0 ? { tone: "yellow" as const } : {}),
    },
  ];

  return (
    <main className="page">
      <div className="page-head">
        <div>
          <p className="eyebrow">Analitik kehadiran</p>
          <h1 className="page-title">Dashboard Analytic</h1>
          <p className="page-subtitle">
            Periode {dateLabel(data.startDate)} – {dateLabel(data.endDate)} · Zona
            waktu {timeZoneLabel(data.timezone)} · Waktu kejadian memakai waktu perangkat
            (fallback waktu server)
          </p>
        </div>
        <div className="btn-row">
          <Link
            href={`/workspaces/${id}/reports`}
            className="btn btn--secondary"
          >
            Rekap bulanan
          </Link>
          <Link
            href={`/workspaces/${id}/attendance`}
            className="btn btn--primary"
          >
            Kehadiran harian
          </Link>
        </div>
      </div>

      <nav aria-label="Filter periode analitik" className="analytics-filter">
        <span className="muted" style={{ fontSize: "0.78rem", fontWeight: 600 }}>
          Periode
        </span>
        {RANGE_OPTIONS.map((option) => {
          const active = option.value === data.range;
          return (
            <Link
              key={option.value}
              href={`/workspaces/${id}/analytics?range=${option.value}`}
              className={`btn btn--sm ${active ? "btn--primary" : "btn--secondary"}`}
              aria-current={active ? "page" : undefined}
            >
              {option.label}
            </Link>
          );
        })}
      </nav>

      {!hasData ? (
        <section className="analytics-card analytics-empty">
          <strong>Belum ada data kehadiran pada periode ini</strong>
          <p className="muted" style={{ margin: "0 0 1rem" }}>
            Coba pilih periode lain atau periksa apakah data kehadiran sudah
            tercatat untuk workspace ini.
          </p>
          <Link
            href={`/workspaces/${id}/attendance`}
            className="btn btn--secondary btn--sm"
          >
            Lihat kehadiran harian
          </Link>
        </section>
      ) : (
        <>
          <section className="kpi-grid" aria-label="Ringkasan analitik">
            {cards.map((card) => (
              <article key={card.label} className="kpi">
                <div className="kpi-label">{card.label}</div>
                <div className="kpi-value">{card.value}</div>
                {card.bar === undefined ? null : (
                  <div
                    className={`kpi-bar${card.tone ? ` kpi-bar--${card.tone}` : ""}`}
                    aria-hidden="true"
                  >
                    <span style={{ width: `${card.bar}%` }} />
                  </div>
                )}
                <div className="kpi-foot">{card.hint}</div>
              </article>
            ))}
          </section>

          <section
            className="analytics-card analytics-card--wide"
            aria-label="Tren kehadiran harian"
          >
            <div className="analytics-card-head">
              <div>
                <h2 className="section-title">Tren kehadiran harian</h2>
                <p className="section-note">
                  Hadir, terlambat, izin/cuti/WFH, dan alpa per hari
                </p>
              </div>
              <div className="analytics-legend" aria-label="Legenda tren">
                <span>
                  <i className="analytics-dot analytics-dot--hadir" aria-hidden="true" />
                  Hadir
                </span>
                <span>
                  <i
                    className="analytics-dot analytics-dot--terlambat"
                    aria-hidden="true"
                  />
                  Terlambat
                </span>
                <span>
                  <i className="analytics-dot analytics-dot--izin" aria-hidden="true" />
                  Izin/Cuti/WFH
                </span>
                <span>
                  <i className="analytics-dot analytics-dot--alpa" aria-hidden="true" />
                  Alpa
                </span>
              </div>
            </div>
            {!trendHasData ? (
              <p className="empty">Belum ada data tren pada periode ini.</p>
            ) : (
              <div className="trend-scroll">
                <div
                  className="trend-chart"
                  style={{
                    gridTemplateColumns: `repeat(${data.trend.length}, minmax(1.15rem, 1fr))`,
                  }}
                >
                  {data.trend.map((day) => {
                    const total =
                      day.hadir + day.terlambat + day.izinCuti + day.alpa;
                    const label = `${shortDateLabel(day.date)}: ${day.hadir} hadir, ${day.terlambat} terlambat, ${day.izinCuti} izin/cuti/WFH, ${day.alpa} alpa`;
                    return (
                      <div key={day.date} className="trend-day" title={label}>
                        <div
                          className="trend-bar"
                          role="img"
                          aria-label={label}
                        >
                          {day.hadir > 0 ? (
                            <span
                              className="trend-seg trend-seg--hadir"
                              style={{
                                height: `${(day.hadir / maxDayTotal) * 100}%`,
                              }}
                            />
                          ) : null}
                          {day.terlambat > 0 ? (
                            <span
                              className="trend-seg trend-seg--terlambat"
                              style={{
                                height: `${(day.terlambat / maxDayTotal) * 100}%`,
                              }}
                            />
                          ) : null}
                          {day.izinCuti > 0 ? (
                            <span
                              className="trend-seg trend-seg--izin"
                              style={{
                                height: `${(day.izinCuti / maxDayTotal) * 100}%`,
                              }}
                            />
                          ) : null}
                          {day.alpa > 0 ? (
                            <span
                              className="trend-seg trend-seg--alpa"
                              style={{
                                height: `${(day.alpa / maxDayTotal) * 100}%`,
                              }}
                            />
                          ) : null}
                        </div>
                        <span className="trend-label" aria-hidden="true">
                          {total > 0 ? day.date.slice(8) : "·"}
                        </span>
                      </div>
                    );
                  })}
                </div>
              </div>
            )}
          </section>

          <div className="analytics-grid">
            <section
              className="analytics-card"
              aria-label="Distribusi jam check-in"
            >
              <div className="analytics-card-head">
                <div>
                  <h2 className="section-title">Distribusi jam check-in</h2>
                  <p className="section-note">
                    Jumlah check-in per jam ({timeZoneLabel(data.timezone)})
                  </p>
                </div>
              </div>
              {data.totalCheckIns === 0 ? (
                <p className="empty">Belum ada check-in pada periode ini.</p>
              ) : (
                <div className="trend-scroll">
                  <div className="hour-chart">
                    {data.hours.map((bucket) => {
                      const label = `${pad2(bucket.hour)}:00 — ${bucket.count} check-in`;
                      return (
                        <div
                          key={bucket.hour}
                          className="hour-col"
                          role="img"
                          aria-label={label}
                          title={label}
                        >
                          <div className="hour-bar-wrap">
                            <span
                              className="hour-bar"
                              style={{
                                height:
                                  bucket.count > 0
                                    ? `${Math.max(4, (bucket.count / maxHour) * 100)}%`
                                    : "0%",
                              }}
                            />
                          </div>
                          <span className="hour-label" aria-hidden="true">
                            {bucket.hour % 3 === 0 ? pad2(bucket.hour) : ""}
                          </span>
                        </div>
                      );
                    })}
                  </div>
                </div>
              )}
            </section>

            <section
              className="analytics-card"
              aria-label="Ringkasan per divisi"
            >
              <div className="analytics-card-head">
                <div>
                  <h2 className="section-title">Ringkasan per divisi</h2>
                  <p className="section-note">
                    Kehadiran dan keterlambatan tiap divisi
                  </p>
                </div>
              </div>
              <div className="table-scroll">
                <table className="data">
                  <thead>
                    <tr>
                      {[
                        "Divisi",
                        "Member",
                        "Hadir",
                        "Tepat waktu",
                        "Terlambat",
                        "Alpa",
                        "Cuti/Izin",
                        "WFH/WFC",
                      ].map((label) => (
                        <th key={label}>{label}</th>
                      ))}
                    </tr>
                  </thead>
                  <tbody>
                    {data.divisions.length === 0 ? (
                      <tr>
                        <td colSpan={8} className="empty">
                          Belum ada data divisi.
                        </td>
                      </tr>
                    ) : null}
                    {data.divisions.map((row) => (
                      <tr key={row.divisionName}>
                        <td>
                          <span className="cell-title">
                            {row.divisionName}
                          </span>
                        </td>
                        <td className="mono nowrap">{row.memberCount}</td>
                        <td className="mono nowrap">{row.presentDays}</td>
                        <td className="mono nowrap">{row.onTimeDays}</td>
                        <td className="mono nowrap">{row.lateMinutes} menit</td>
                        <td className="mono nowrap">{row.absentDays}</td>
                        <td className="mono nowrap">{row.leaveDays}</td>
                        <td className="mono nowrap">{row.remoteDays}</td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            </section>
          </div>
        </>
      )}
    </main>
  );
}
