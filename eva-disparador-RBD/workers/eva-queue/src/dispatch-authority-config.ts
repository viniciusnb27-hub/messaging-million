export type DispatchAuthorityRuntimeConfig = {
  enabled: boolean;
  consumerKey: string | null;
  generation: number | null;
};

function parseGeneration(raw: string | undefined): number | null {
  if (!raw?.trim()) return null;
  const value = Number(raw);
  return Number.isSafeInteger(value) && value > 0 ? value : null;
}

export function loadDispatchAuthorityRuntimeConfig(
  env: Record<string, string | undefined> = process.env,
): DispatchAuthorityRuntimeConfig {
  const enabled = env.EVA_DISPATCH_AUTHORITY_ENABLED === "true";
  const consumerKey = env.EVA_DISPATCH_CONSUMER_KEY?.trim() || null;
  const generation = parseGeneration(env.EVA_DISPATCH_GENERATION);

  if (!enabled) return { enabled: false, consumerKey: null, generation: null };
  if (!consumerKey || generation === null) {
    throw new Error("dispatch_authority_enabled_without_complete_fence");
  }
  return { enabled: true, consumerKey, generation };
}
