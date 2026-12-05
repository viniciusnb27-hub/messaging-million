import { GamingSettingsView } from "@/features/mobimedical/gaming/components/gaming-settings-view";
import { getGamingHubForSession } from "@/features/mobimedical/gaming/gaming-repository";
import { requireAcademyUser } from "@/lib/auth/central-auth";

export default async function GamingSettingsPage() {
  const session = await requireAcademyUser();
  const data = await getGamingHubForSession(session);
  return <GamingSettingsView profile={data.profile} />;
}
