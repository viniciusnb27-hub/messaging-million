import { MissionPlayView } from "@/features/mobimedical/gaming/components/mission-play-view";
import { getGamingHubForSession } from "@/features/mobimedical/gaming/gaming-repository";
import { requireAcademyUser } from "@/lib/auth/central-auth";
import type { GameDifficulty } from "@/features/mobimedical/gaming/types";

export default async function GamingMissionPlayPage({
  params,
  searchParams,
}: {
  params: Promise<{ missionId: string }>;
  searchParams: Promise<{ difficulty?: string }>;
}) {
  const session = await requireAcademyUser();
  const [{ missionId }, { difficulty }, data] = await Promise.all([params, searchParams, getGamingHubForSession(session)]);
  const selectedDifficulty: GameDifficulty = difficulty === "consultant" ? "consultant" : "guided";
  return <MissionPlayView missionId={missionId} difficulty={selectedDifficulty} profile={data.profile} />;
}
