import { GamingLeagueView } from "@/features/mobimedical/gaming/components/gaming-league-view";
import { getGamingHubForSession } from "@/features/mobimedical/gaming/gaming-repository";
import { requireAcademyUser } from "@/lib/auth/central-auth";

export default async function GamingLeaguePage() {
  const session = await requireAcademyUser();
  const data = await getGamingHubForSession(session);
  return <GamingLeagueView data={data} />;
}
