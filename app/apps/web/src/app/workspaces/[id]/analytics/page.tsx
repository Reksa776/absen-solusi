import { redirect } from "next/navigation";

export default async function AnalyticsRedirect({
  params,
  searchParams,
}: {
  params: Promise<{ id: string }>;
  searchParams: Promise<{ range?: string }>;
}) {
  const [{ id }, query] = await Promise.all([params, searchParams]);
  const suffix = query.range ? `?range=${encodeURIComponent(query.range)}` : "";
  redirect(`/workspaces/${id}/dashboard${suffix}`);
}
