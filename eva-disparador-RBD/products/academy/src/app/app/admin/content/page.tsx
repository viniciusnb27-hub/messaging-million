import { AdminContentView } from "@/components/yatta/views";
import { GamingMissionAdminPanel } from "@/features/mobimedical/gaming/components/gaming-mission-admin-panel";
import { getGameAnalyticsSummary, listGameMissionVersions } from "@/features/mobimedical/gaming/gaming-admin-repository";
import { requireAcademyAdmin } from "@/lib/auth/central-auth";

export default async function AdminContentPage() {
  const session = await requireAcademyAdmin();
  const [versions, analytics] = await Promise.all([listGameMissionVersions(), getGameAnalyticsSummary()]);
  return <div className="grid gap-10"><GamingMissionAdminPanel versions={versions} canPublish={session.access.isRootAdmin} analytics={analytics} /><AdminContentView /></div>;
}
