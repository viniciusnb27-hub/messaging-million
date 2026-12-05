import { SimulationReportView } from "@/components/yatta/views";

export default async function SimulationReportPage({
  params,
}: {
  params: Promise<{ simulationId: string }>;
}) {
  const { simulationId } = await params;
  return <SimulationReportView simulationId={simulationId} />;
}
