import AnalyticsDashboard from "./analytics-dashboard";

export const dynamic = "force-dynamic";

export default function DashboardPage({
  params,
  searchParams,
}: {
  params: Promise<{ id: string }>;
  searchParams: Promise<{ range?: string }>;
}) {
  return <AnalyticsDashboard params={params} searchParams={searchParams} />;
}
