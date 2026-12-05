import { z } from "zod";
import { getActiveAiModelName, trainSeller } from "@/lib/ai/service";
import { requireAcademyUser } from "@/lib/auth/central-auth";
import { logAiGenerationForSession } from "@/lib/repositories/academy-repository";
import { checkRateLimit, getClientIp, rateLimitResponse } from "@/lib/security/rate-limit";
import { validateRequestOrigin } from "@/lib/security/request-guard";

export const runtime = "nodejs";

const requestSchema = z.object({
  input: z.string().min(1).max(8_000),
});

export async function POST(request: Request) {
  const originError = validateRequestOrigin(request);
  if (originError) return originError;

  const session = await requireAcademyUser();
  const rate = await checkRateLimit(`ai:train:${session.user.id}:${getClientIp(request)}`, 20, 10 * 60 * 1000);
  if (!rate.allowed) return rateLimitResponse(rate.resetAt);

  const body = await request.json();
  const parsed = requestSchema.safeParse(body);

  if (!parsed.success) {
    return Response.json({ error: parsed.error.flatten() }, { status: 400 });
  }

  try {
    const feedback = await trainSeller(parsed.data.input);
    await logAiGenerationForSession(session, {
      feature: "train-seller",
      model: getActiveAiModelName(),
      status: "success",
    });
    return Response.json({ feedback });
  } catch (error) {
    await logAiGenerationForSession(session, {
      feature: "train-seller",
      model: getActiveAiModelName(),
      status: "error",
      errorMessage: "seller_training_ai_error",
    });
    return Response.json(
      { error: error instanceof Error ? error.message : "Nao foi possivel gerar treino IA." },
      { status: 503 }
    );
  }
}
