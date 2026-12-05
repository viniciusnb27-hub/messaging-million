import "server-only";

import { z } from "zod";

const openAiEnvSchema = z.object({
  NODE_ENV: z.string().default("development"),
  OPENAI_API_KEY: z.string().trim().optional(),
  OPENAI_MODEL: z.string().trim().optional(),
});

export type OpenAiRuntimeConfig = {
  enabled: boolean;
  model?: string;
  apiKey?: string;
  missing: string[];
};

export function getOpenAiRuntimeConfig(env: NodeJS.ProcessEnv = process.env): OpenAiRuntimeConfig {
  const parsed = openAiEnvSchema.parse(env);
  const missing: string[] = [];
  const apiKey = parsed.OPENAI_API_KEY || undefined;
  const model = parsed.OPENAI_MODEL || undefined;

  if (!apiKey) missing.push("OPENAI_API_KEY");
  if (!model) missing.push("OPENAI_MODEL");

  return {
    enabled: missing.length === 0,
    apiKey,
    model,
    missing,
  };
}

export function requireOpenAiRuntimeConfig(
  featureLabel: string,
  env: NodeJS.ProcessEnv = process.env
): OpenAiRuntimeConfig & { apiKey: string; model: string } {
  const config = getOpenAiRuntimeConfig(env);
  if (config.enabled && config.apiKey && config.model) {
    return { ...config, apiKey: config.apiKey, model: config.model };
  }

  const missingList = config.missing.join(", ");
  const suffix = `Configure ${missingList} para usar ${featureLabel}.`;
  if (env.NODE_ENV === "production") {
    throw new Error(`IA indisponivel em producao. ${suffix}`);
  }
  throw new Error(`IA indisponivel. ${suffix}`);
}

export function canUseLocalAiFallback(env: NodeJS.ProcessEnv = process.env) {
  const config = getOpenAiRuntimeConfig(env);
  return env.NODE_ENV !== "production" && !config.apiKey;
}
