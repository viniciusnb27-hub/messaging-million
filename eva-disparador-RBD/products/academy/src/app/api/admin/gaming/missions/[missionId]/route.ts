import { z } from "zod";
import { updateGameMissionDraft } from "@/features/mobimedical/gaming/gaming-admin-repository";
import { getAcademySession } from "@/lib/auth/central-auth";
import { checkRateLimit, getClientIp, rateLimitResponse } from "@/lib/security/rate-limit";
import { validateRequestOrigin } from "@/lib/security/request-guard";

export const runtime = "nodejs";

const updateSchema = z.object({ definition: z.unknown() }).strict();

export async function PATCH(request: Request, context: { params: Promise<{ missionId: string }> }) {
  const originError = validateRequestOrigin(request);
  if (originError) return originError;
  const session = await getAcademySession();
  if (!session) return Response.json({ error: "Sessão necessária." }, { status: 401 });
  if (!session.access.isRootAdmin) return Response.json({ error: "Somente root admin pode editar missões." }, { status: 403 });
  const rate = await checkRateLimit(`gaming:admin:${session.user.id}:${getClientIp(request)}`, 30, 10 * 60 * 1000);
  if (!rate.allowed) return rateLimitResponse(rate.resetAt);
  const { missionId } = await context.params;
  if (!z.string().uuid().safeParse(missionId).success) return Response.json({ error: "Missão inválida." }, { status: 400 });
  const parsed = updateSchema.safeParse(await request.json().catch(() => null));
  if (!parsed.success) return Response.json({ error: "Definição de missão inválida." }, { status: 400 });
  try {
    const version = await updateGameMissionDraft(session.user.id, missionId, parsed.data.definition);
    return Response.json({ version });
  } catch (error) {
    return Response.json({ error: error instanceof Error ? error.message : "Não foi possível salvar o rascunho." }, { status: 400 });
  }
}
