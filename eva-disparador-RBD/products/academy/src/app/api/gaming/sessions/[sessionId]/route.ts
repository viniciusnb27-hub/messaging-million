import { z } from "zod";
import { requireAcademyUser } from "@/lib/auth/central-auth";
import { canAccessMobiMedicalGaming } from "@/features/mobimedical/gaming/access";
import { getGameSessionForSession } from "@/features/mobimedical/gaming/gaming-repository";

export const runtime = "nodejs";

export async function GET(_request: Request, context: { params: Promise<{ sessionId: string }> }) {
  const session = await requireAcademyUser();
  if (!canAccessMobiMedicalGaming(session)) {
    return Response.json({ error: "Gaming não está liberado para este usuário." }, { status: 403 });
  }
  const { sessionId } = await context.params;
  if (!z.string().uuid().safeParse(sessionId).success) {
    return Response.json({ error: "Sessão de missão inválida." }, { status: 400 });
  }
  const gameSession = await getGameSessionForSession(session, sessionId);
  if (!gameSession) return Response.json({ error: "Sessão de jogo não encontrada." }, { status: 404 });
  return Response.json({ session: gameSession });
}
