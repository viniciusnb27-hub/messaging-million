import { AppShell } from "@/components/yatta/app-shell";
import { requireAcademyUser, sellerFromAcademySession } from "@/lib/auth/central-auth";
import { canAccessMobiMedicalGaming } from "@/features/mobimedical/gaming/access";

export default async function AuthenticatedLayout({ children }: { children: React.ReactNode }) {
  const session = await requireAcademyUser();
  const seller = await sellerFromAcademySession(session);
  return <AppShell seller={seller} gamingEnabled={canAccessMobiMedicalGaming(session)}>{children}</AppShell>;
}
