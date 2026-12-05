import { z } from "zod";
import { canAccessMobiMedicalGaming } from "@/features/mobimedical/gaming/access";
import { submitGamePracticeAnswer } from "@/features/mobimedical/gaming/gaming-repository";
import { requireAcademyUser } from "@/lib/auth/central-auth";
import { checkRateLimit, getClientIp, rateLimitResponse } from "@/lib/security/rate-limit";
import { validateRequestOrigin } from "@/lib/security/request-guard";

export const runtime = "nodejs";

const practiceAnswerSchema = z.object({
  challengeId: z.string().trim().min(1).max(100),
  choiceId: z.string().trim().min(1).max(100),
}).strict();

export async function POST(request: Request) {
  const originError = validateRequestOrigin(request);
  if (originError) return originError;
  const session = await requireAcademyUser();
  if (!canAccessMobiMedicalGaming(session)) {
    return Response.json({ error: "Gaming não está liberado para este usuário." }, { status: 403 });
  }
  const rate = await checkRateLimit(`gaming:practice:${session.user.id}:${getClientIp(request)}`, 80, 10 * 60 * 1000);
  if (!rate.allowed) return rateLimitResponse(rate.resetAt);
  const parsed = practiceAnswerSchema.safeParse(await request.json().catch(() => null));
  if (!parsed.success) return Response.json({ error: "Resposta de prática inválida." }, { status: 400 });
  try {
    const result = await submitGamePracticeAnswer(session, parsed.data.challengeId, parsed.data.choiceId);
    return Response.json({ result });
  } catch (error) {
    return Response.json({ error: error instanceof Error ? error.message : "Não foi possível registrar a prática." }, { status: 400 });
  }
}
