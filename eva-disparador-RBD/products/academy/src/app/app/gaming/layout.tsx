import { redirect } from "next/navigation";
import { requireAcademyUser } from "@/lib/auth/central-auth";
import { canAccessMobiMedicalGaming } from "@/features/mobimedical/gaming/access";

export default async function GamingLayout({ children }: { children: React.ReactNode }) {
  const session = await requireAcademyUser();
  if (!canAccessMobiMedicalGaming(session)) redirect("/app/dashboard?gaming=unavailable");
  return children;
}
