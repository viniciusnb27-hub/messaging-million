import { z } from "zod";
import { requireAcademyUser } from "@/lib/auth/central-auth";
import { canAccessMobiMedicalGaming } from "@/features/mobimedical/gaming/access";
import { applyGameMissionAction } from "@/features/mobimedical/gaming/gaming-repository";
import { checkRateLimit, getClientIp, rateLimitResponse } from "@/lib/security/rate-limit";
import { validateRequestOrigin } from "@/lib/security/request-guard";

export const runtime = "nodejs";

const actionSchema = z.object({
  idempotencyKey: z.string().trim().min(12).max(120),
  action: z.discriminatedUnion("type", [
    z.object({ type: z.literal("inspect"), clueId: z.string().trim().min(1).max(80) }),
    z.object({ type: z.literal("dialogue"), actionId: z.string().trim().min(1).max(80) }),
    z.object({ type: z.literal("free_response"), message: z.string().trim().min(3).max(600) }),
    z.object({ type: z.literal("complete") }),
  ]),
}).strict();

export async function POST(request: Request, context: { params: Promise<{ sessionId: string }> }) {
  const originError = validateRequestOrigin(request);
  if (originError) return originError;

  const session = await requireAcademyUser();
  if (!canAccessMobiMedicalGaming(session)) {
    return Response.json({ error: "Gaming não está liberado para este usuário." }, { status: 403 });
  }
  const rate = await checkRateLimit(`gaming:action:${session.user.id}:${getClientIp(request)}`, 60, 10 * 60 * 1000);
  if (!rate.allowed) return rateLimitResponse(rate.resetAt);

  const parsed = actionSchema.safeParse(await request.json().catch(() => null));
  if (!parsed.success) return Response.json({ error: "Ação de missão inválida." }, { status: 400 });
  const { sessionId } = await context.params;
  if (!z.string().uuid().safeParse(sessionId).success && !sessionId.startsWith("memory-")) {
    return Response.json({ error: "Sessão de missão inválida." }, { status: 400 });
  }
  try {
    const result = await applyGameMissionAction(session, sessionId, parsed.data.action, parsed.data.idempotencyKey);
    return Response.json(result);
  } catch (error) {
    return Response.json({ error: error instanceof Error ? error.message : "Não foi possível salvar a ação." }, { status: 400 });
  }
}
