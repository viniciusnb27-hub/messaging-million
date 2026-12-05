import { z } from "zod";
import { archiveGameMissionVersion, publishGameMissionDraft } from "@/features/mobimedical/gaming/gaming-admin-repository";
import { getAcademySession } from "@/lib/auth/central-auth";
import { checkRateLimit, getClientIp, rateLimitResponse } from "@/lib/security/rate-limit";
import { validateRequestOrigin } from "@/lib/security/request-guard";

export const runtime = "nodejs";

export async function POST(request: Request, context: { params: Promise<{ missionId: string; action: string }> }) {
  const originError = validateRequestOrigin(request);
  if (originError) return originError;
  const session = await getAcademySession();
  if (!session) return Response.json({ error: "Sessão necessária." }, { status: 401 });
  if (!session.access.isRootAdmin) return Response.json({ error: "Somente root admin pode publicar ou arquivar missões." }, { status: 403 });
  const rate = await checkRateLimit(`gaming:admin:${session.user.id}:${getClientIp(request)}`, 30, 10 * 60 * 1000);
  if (!rate.allowed) return rateLimitResponse(rate.resetAt);
  const { missionId, action } = await context.params;
  if (!z.string().uuid().safeParse(missionId).success || !["publish", "archive"].includes(action)) {
    return Response.json({ error: "Ação de missão inválida." }, { status: 400 });
  }
  try {
    const version = action === "publish"
      ? await publishGameMissionDraft(session.user.id, missionId)
      : await archiveGameMissionVersion(session.user.id, missionId);
    return Response.json({ version });
  } catch (error) {
    return Response.json({ error: error instanceof Error ? error.message : "Não foi possível concluir a ação." }, { status: 400 });
  }
}
