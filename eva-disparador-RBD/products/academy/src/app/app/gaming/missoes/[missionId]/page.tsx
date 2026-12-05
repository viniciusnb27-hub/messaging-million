import { notFound } from "next/navigation";
import { MissionBriefingView } from "@/features/mobimedical/gaming/components/gaming-views";
import { getPublishedGameMission } from "@/features/mobimedical/gaming/gaming-repository";
import { requireAcademyUser } from "@/lib/auth/central-auth";

export default async function GamingMissionPage({ params }: { params: Promise<{ missionId: string }> }) {
  const session = await requireAcademyUser();
  const { missionId } = await params;
  const mission = await getPublishedGameMission(session, missionId);
  if (!mission) notFound();
  return <MissionBriefingView mission={mission} />;
}
