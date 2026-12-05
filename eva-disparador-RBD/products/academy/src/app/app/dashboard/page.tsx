import { DashboardView } from "@/components/yatta/views";

export default async function DashboardPage({ searchParams }: { searchParams: Promise<{ gaming?: string }> }) {
  const { gaming } = await searchParams;
  return <DashboardView gamingUnavailable={gaming === "unavailable"} />;
}
