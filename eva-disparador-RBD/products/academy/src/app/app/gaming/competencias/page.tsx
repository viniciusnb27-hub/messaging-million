import { GamingCompetenciesView } from "@/features/mobimedical/gaming/components/gaming-views";
import { requireAcademyUser } from "@/lib/auth/central-auth";
import { getGamingHubForSession } from "@/features/mobimedical/gaming/gaming-repository";

export default async function GamingCompetenciesPage() {
  const session = await requireAcademyUser();
  const data = await getGamingHubForSession(session);
  return <GamingCompetenciesView data={data} />;
}
