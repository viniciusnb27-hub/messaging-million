import { z } from "zod";
import { evaluateSimulation, getActiveAiModelName } from "@/lib/ai/service";
import { requireAcademyUser } from "@/lib/auth/central-auth";
import {
  getSimulationTranscriptForStoredSession,
  logAiGenerationForSession,
  saveSimulationEvaluationForStoredSession,
} from "@/lib/repositories/academy-repository";
import { checkRateLimit, getClientIp, rateLimitResponse } from "@/lib/security/rate-limit";
import { validateRequestOrigin } from "@/lib/security/request-guard";

export const runtime = "nodejs";

const requestSchema = z.object({
  transcript: z.string().min(1).max(12_000).optional(),
  sessionId: z.string().uuid().optional(),
}).refine((data) => Boolean(data.sessionId || data.transcript), {
  message: "Informe uma sessao salva ou um transcript para avaliacao.",
});

export async function POST(request: Request) {
  const originError = validateRequestOrigin(request);
  if (originError) return originError;

  const session = await requireAcademyUser();
  const rate = await checkRateLimit(`ai:evaluate:${session.user.id}:${getClientIp(request)}`, 20, 10 * 60 * 1000);
  if (!rate.allowed) return rateLimitResponse(rate.resetAt);

  const body = await request.json();
  const parsed = requestSchema.safeParse(body);

  if (!parsed.success) {
    return Response.json({ error: parsed.error.flatten() }, { status: 400 });
  }

  try {
    const transcript = parsed.data.sessionId
      ? await getSimulationTranscriptForStoredSession(session, parsed.data.sessionId)
      : parsed.data.transcript ?? "";
    const report = await evaluateSimulation(transcript);
    if (parsed.data.sessionId) {
      await saveSimulationEvaluationForStoredSession(session, parsed.data.sessionId, report);
    }
    await logAiGenerationForSession(session, {
      feature: "evaluate-simulation",
      sessionId: parsed.data.sessionId,
      model: getActiveAiModelName(),
      status: "success",
      metadata: { persisted: Boolean(parsed.data.sessionId), score: report.score_total },
    });
    return Response.json({ ...report, persisted: Boolean(parsed.data.sessionId) });
  } catch (error) {
    await logAiGenerationForSession(session, {
      feature: "evaluate-simulation",
      sessionId: parsed.data.sessionId,
      model: getActiveAiModelName(),
      status: "error",
      errorMessage: parsed.data.sessionId ? "simulation_evaluation_error" : "simulation_preview_error",
      metadata: { persisted: Boolean(parsed.data.sessionId) },
    });
    return Response.json(
      { error: error instanceof Error ? error.message : "Nao foi possivel avaliar a simulacao." },
      { status: 503 }
    );
  }
}
