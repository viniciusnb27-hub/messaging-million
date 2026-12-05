import { requireAcademyUser } from "@/lib/auth/central-auth";
import { canAccessMobiMedicalGaming } from "@/features/mobimedical/gaming/access";
import { getGamingHubForSession } from "@/features/mobimedical/gaming/gaming-repository";

export const runtime = "nodejs";

export async function GET() {
  const session = await requireAcademyUser();
  if (!canAccessMobiMedicalGaming(session)) {
    return Response.json({ error: "Gaming não está liberado para este usuário." }, { status: 403 });
  }
  return Response.json(await getGamingHubForSession(session));
}
