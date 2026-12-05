import { GamingRewardsView } from "@/features/mobimedical/gaming/components/gaming-rewards-view";
import { getGamingHubForSession } from "@/features/mobimedical/gaming/gaming-repository";
import { requireAcademyUser } from "@/lib/auth/central-auth";

export default async function GamingRewardsPage() {
  const session = await requireAcademyUser();
  const data = await getGamingHubForSession(session);
  return <GamingRewardsView achievements={data.achievements} />;
}
