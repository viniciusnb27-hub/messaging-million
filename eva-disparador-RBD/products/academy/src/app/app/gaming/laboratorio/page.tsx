import { GamingPracticeView } from "@/features/mobimedical/gaming/components/practice-mode-view";
import { getGamingHubForSession } from "@/features/mobimedical/gaming/gaming-repository";
import { requireAcademyUser } from "@/lib/auth/central-auth";

export default async function GamingLaboratoryPage() {
  const session = await requireAcademyUser();
  const data = await getGamingHubForSession(session);
  return <GamingPracticeView mode="laboratory" initialCompleted={data.practiceStats.laboratory.completed} />;
}
