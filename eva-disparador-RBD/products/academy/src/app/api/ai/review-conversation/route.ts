import { z } from "zod";
import { evaluateSimulation, getActiveAiModelName } from "@/lib/ai/service";
import { requireAcademyUser } from "@/lib/auth/central-auth";
import { logAiGenerationForSession, saveConversationReviewForSession } from "@/lib/repositories/academy-repository";
import { detectComplianceRisks } from "@/lib/rules/scoring";
import { checkRateLimit, getClientIp, rateLimitResponse } from "@/lib/security/rate-limit";
import { validateRequestOrigin } from "@/lib/security/request-guard";

export const runtime = "nodejs";

const requestSchema = z.object({
  conversationText: z.string().min(1).max(12_000),
});

export async function POST(request: Request) {
  const originError = validateRequestOrigin(request);
  if (originError) return originError;

  const session = await requireAcademyUser();
  const rate = await checkRateLimit(`ai:review:${session.user.id}:${getClientIp(request)}`, 20, 10 * 60 * 1000);
  if (!rate.allowed) return rateLimitResponse(rate.resetAt);

  const body = await request.json();
  const parsed = requestSchema.safeParse(body);

  if (!parsed.success) {
    return Response.json({ error: parsed.error.flatten() }, { status: 400 });
  }

  try {
    const report = await evaluateSimulation(parsed.data.conversationText);
    const complianceFindings = detectComplianceRisks(parsed.data.conversationText);
    await saveConversationReviewForSession(session, parsed.data.conversationText, report);
    await logAiGenerationForSession(session, {
      feature: "review-conversation",
      model: getActiveAiModelName(),
      status: "success",
      metadata: { score: report.score_total, complianceFindings: complianceFindings.length },
    });

    return Response.json({
      ...report,
      complianceFindings,
      suggested_response:
        "Reconheça a dúvida, explique o limite com linguagem segura e conduza para diagnóstico antes de preço.",
    });
  } catch (error) {
    await logAiGenerationForSession(session, {
      feature: "review-conversation",
      model: getActiveAiModelName(),
      status: "error",
      errorMessage: "conversation_review_error",
    });
    return Response.json(
      { error: error instanceof Error ? error.message : "Não foi possível revisar a conversa." },
      { status: 503 }
    );
  }
}
