import { notFound, redirect } from "next/navigation";
import { MissionResultView } from "@/features/mobimedical/gaming/components/mission-result-view";
import { getGameSessionForSession } from "@/features/mobimedical/gaming/gaming-repository";
import { requireAcademyUser } from "@/lib/auth/central-auth";

export default async function GamingMissionResultPage({
  params,
  searchParams,
}: {
  params: Promise<{ missionId: string }>;
  searchParams: Promise<{ session?: string }>;
}) {
  const academySession = await requireAcademyUser();
  const [{ missionId }, { session }] = await Promise.all([params, searchParams]);
  if (!session) redirect(`/app/gaming/missoes/${missionId}`);
  const gameSession = await getGameSessionForSession(academySession, session);
  if (!gameSession || gameSession.missionExternalId !== missionId) notFound();
  if (gameSession.status !== "completed") redirect(`/app/gaming/missoes/${missionId}/jogar`);
  return <MissionResultView gameSession={gameSession} />;
}
