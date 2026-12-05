import { SimulationDetailView } from "@/components/yatta/views";

export default async function SimulationPage({
  params,
}: {
  params: Promise<{ simulationId: string }>;
}) {
  const { simulationId } = await params;
  return <SimulationDetailView simulationId={simulationId} />;
}
