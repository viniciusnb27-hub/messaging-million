import "server-only";

import { openai } from "@ai-sdk/openai";
import { convertToModelMessages, generateText, Output, streamText, type UIMessage } from "ai";
import { getOpenAiRuntimeConfig, canUseLocalAiFallback, requireOpenAiRuntimeConfig } from "@/lib/ai/config";
import { fallbackClientReply, fallbackEvaluation } from "@/lib/ai/fallback";
import { evaluationPrompt } from "@/lib/ai/prompts/evaluation";
import { buildSimulatedClientPrompt } from "@/lib/ai/prompts/simulated-client";
import { sellerTrainerPrompt } from "@/lib/ai/prompts/seller-trainer";
import { evaluationReportSchema } from "@/lib/ai/schemas";
import { simulationScenarios } from "@/lib/data/content";

export function getActiveAiModelName() {
  return getOpenAiRuntimeConfig().model ?? null;
}

export async function streamSimulatedClient(simulationId: string, messages: UIMessage[]) {
  const scenario = simulationScenarios.find((item) => item.id === simulationId) ?? simulationScenarios[0];
  const lastText = messages
    .at(-1)
    ?.parts.filter((part) => part.type === "text")
    .map((part) => part.text)
    .join(" ") ?? "";

  if (canUseLocalAiFallback()) {
    const text = fallbackClientReply(simulationId, lastText);
    return new Response(text, {
      headers: { "Content-Type": "text/plain; charset=utf-8" },
    });
  }

  let config;
  try {
    config = requireOpenAiRuntimeConfig("simulacoes com cliente IA");
  } catch (error) {
    return new Response(error instanceof Error ? error.message : "IA indisponivel.", { status: 503 });
  }

  const modelMessages = await convertToModelMessages(messages);
  const result = streamText({
    model: openai(config.model),
    system: buildSimulatedClientPrompt(scenario),
    messages: modelMessages,
  });

  return result.toTextStreamResponse();
}

export async function evaluateSimulation(transcript: string) {
  if (canUseLocalAiFallback()) {
    return fallbackEvaluation(transcript);
  }
  const config = requireOpenAiRuntimeConfig("avaliacao de simulacao");

  const { output } = await generateText({
    model: openai(config.model),
    output: Output.object({ schema: evaluationReportSchema }),
    system: evaluationPrompt,
    prompt: transcript,
  });

  return output;
}

export async function trainSeller(input: string) {
  if (canUseLocalAiFallback()) {
    return "Revise o erro, explique o risco e repita com linguagem segura. Use: quando clinicamente indicado, conforme avaliacao profissional.";
  }
  const config = requireOpenAiRuntimeConfig("treino IA");

  const { text } = await generateText({
    model: openai(config.model),
    system: sellerTrainerPrompt,
    prompt: input,
  });
  return text;
}
