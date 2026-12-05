import { z } from "zod";
import { getActiveAiModelName, streamSimulatedClient } from "@/lib/ai/service";
import { getAiErrorMessage } from "@/lib/ai/client-error";
import { requireAcademyUser } from "@/lib/auth/central-auth";
import {
  appendSimulationAssistantMessage,
  logAiGenerationForSession,
  upsertSimulationSessionTranscript,
} from "@/lib/repositories/academy-repository";
import { checkRateLimit, getClientIp, rateLimitResponse } from "@/lib/security/rate-limit";
import { validateRequestOrigin } from "@/lib/security/request-guard";
import type { UIMessage } from "ai";

export const runtime = "nodejs";

const MAX_MESSAGES_PAYLOAD_BYTES = 24_000;

const messagePartSchema = z.object({
  type: z.literal("text"),
  text: z.string().trim().min(1).max(2_000),
}).strict();

const uiMessageSchema = z.object({
  id: z.string().max(100).optional(),
  role: z.enum(["user", "assistant"]),
  parts: z.array(messagePartSchema).min(1).max(4),
}).strict();

const simulateClientRequestSchema = z.object({
  simulationId: z.string().min(1).max(80),
  sessionId: z.string().uuid().optional(),
  messages: z.array(uiMessageSchema).min(1).max(30),
}).strict();

export async function POST(request: Request) {
  const originError = validateRequestOrigin(request);
  if (originError) return originError;

  const session = await requireAcademyUser();
  const rate = await checkRateLimit(`ai:simulate:${session.user.id}:${getClientIp(request)}`, 40, 10 * 60 * 1000);
  if (!rate.allowed) return rateLimitResponse(rate.resetAt);

  const body = await request.json();
  const parsed = simulateClientRequestSchema.safeParse(body);

  if (!parsed.success) {
    return Response.json({ error: parsed.error.flatten() }, { status: 400 });
  }

  if (JSON.stringify(parsed.data.messages).length > MAX_MESSAGES_PAYLOAD_BYTES) {
    return Response.json({ error: "Historico da simulacao excede o limite permitido." }, { status: 413 });
  }

  let simulationSessionId: string | null = null;
  let serverTranscript: typeof parsed.data.messages | null = null;
  try {
    const storedSession = await upsertSimulationSessionTranscript(
      session,
      parsed.data.simulationId,
      parsed.data.sessionId,
      parsed.data.messages
    );
    simulationSessionId = storedSession?.id ?? null;
    serverTranscript = storedSession?.transcript ?? null;
  } catch (error) {
    await logAiGenerationForSession(session, {
      feature: "simulate-client",
      sessionId: parsed.data.sessionId,
      model: getActiveAiModelName(),
      status: "error",
      errorMessage: error instanceof Error ? error.message : "Falha ao preparar sessao de simulacao.",
    });
    return Response.json(
      { error: error instanceof Error ? error.message : "Nao foi possivel preparar a simulacao." },
      { status: 400 }
    );
  }

  let aiResponse: Response;
  try {
    aiResponse = await streamSimulatedClient(parsed.data.simulationId, (serverTranscript ?? parsed.data.messages) as UIMessage[]);
  } catch {
    await logAiGenerationForSession(session, {
      feature: "simulate-client",
      sessionId: simulationSessionId,
      model: getActiveAiModelName(),
      status: "error",
      errorMessage: "simulated_client_ai_error",
    });
    return Response.json({ error: "Nao foi possivel gerar resposta do cliente IA." }, { status: 503 });
  }

  if (!aiResponse.ok) {
    const upstreamMessage = await aiResponse.text().catch(() => "");
    await logAiGenerationForSession(session, {
      feature: "simulate-client",
      sessionId: simulationSessionId,
      model: getActiveAiModelName(),
      status: "error",
      errorMessage: "upstream_ai_error",
      metadata: { simulationId: parsed.data.simulationId, upstreamStatus: aiResponse.status },
    });
    return Response.json({ error: getAiErrorMessage(aiResponse.status, upstreamMessage) }, { status: aiResponse.status });
  }

  if (!simulationSessionId) return aiResponse;

  const persistedSessionId = simulationSessionId;
  const headers = new Headers(aiResponse.headers);
  headers.set("x-simulation-session-id", persistedSessionId);
  if (!aiResponse.body) {
    await logAiGenerationForSession(session, {
      feature: "simulate-client",
      sessionId: persistedSessionId,
      model: getActiveAiModelName(),
      status: aiResponse.ok ? "success" : "error",
      errorMessage: aiResponse.ok ? undefined : "upstream_ai_error",
      metadata: aiResponse.ok ? undefined : { upstreamStatus: aiResponse.status },
    });
    return new Response(null, {
      status: aiResponse.status,
      statusText: aiResponse.statusText,
      headers,
    });
  }

  const decoder = new TextDecoder();
  const chunks: string[] = [];
  const clientStream = aiResponse.body.pipeThrough(
    new TransformStream<Uint8Array, Uint8Array>({
      transform(chunk, controller) {
        chunks.push(decoder.decode(chunk, { stream: true }));
        controller.enqueue(chunk);
      },
      async flush() {
        const rest = decoder.decode();
        if (rest) chunks.push(rest);
        const text = chunks.join("");
        try {
          if (aiResponse.ok) {
            await appendSimulationAssistantMessage(session, persistedSessionId, text);
            await logAiGenerationForSession(session, {
              feature: "simulate-client",
              sessionId: persistedSessionId,
              model: getActiveAiModelName(),
              status: "success",
              metadata: { simulationId: parsed.data.simulationId, messageCount: parsed.data.messages.length },
            });
            return;
          }
          await logAiGenerationForSession(session, {
            feature: "simulate-client",
            sessionId: persistedSessionId,
            model: getActiveAiModelName(),
            status: "error",
            errorMessage: "upstream_ai_error",
            metadata: { simulationId: parsed.data.simulationId, upstreamStatus: aiResponse.status },
          });
        } catch (error) {
          console.error("simulation_persistence_failed", {
            sessionId: persistedSessionId,
            error: error instanceof Error ? error.message : "unknown",
          });
        }
      },
    })
  );

  return new Response(clientStream, {
    status: aiResponse.status,
    statusText: aiResponse.statusText,
    headers,
  });
}
