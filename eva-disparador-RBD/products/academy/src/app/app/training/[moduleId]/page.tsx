import { ModuleView } from "@/components/yatta/views";

export default async function TrainingModulePage({
  params,
}: {
  params: Promise<{ moduleId: string }>;
}) {
  const { moduleId } = await params;
  return <ModuleView moduleId={moduleId} />;
}
