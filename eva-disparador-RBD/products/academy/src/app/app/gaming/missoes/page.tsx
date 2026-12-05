import { GamingMapView } from "@/features/mobimedical/gaming/components/gaming-views";
import { getGamingHubForSession } from "@/features/mobimedical/gaming/gaming-repository";
import { requireAcademyUser } from "@/lib/auth/central-auth";

export default async function GamingMissionsPage() {
  const session = await requireAcademyUser();
  const data = await getGamingHubForSession(session);
  return <GamingMapView data={data} />;
}
