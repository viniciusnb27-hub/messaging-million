/**
 * Pure, effect-free contract for governed integrations.
 *
 * This module intentionally has no provider, transport, persistence, or
 * dispatch dependency. Every execution result is fail-closed until a separate
 * authorized runtime exists outside this contract.
 */

export const INTEGRATION_360_MODES = [
  "health_check",
  "read_only_test",
  "dry_run",
  "shadow",
  "safe_replay",
  "canary",
  "synthetic_payload",
] as const;

export type Integration360Mode = (typeof INTEGRATION_360_MODES)[number];

export const INTEGRATION_360_STATES = [
  "OFF",
  "FAKE",
  "SHADOW",
  "CANARY",
  "ACTIVE",
  "ERROR",
] as const;

export type Integration360State = (typeof INTEGRATION_360_STATES)[number];

/**
 * The Integration Registry remains the authority for configuration and
 * credentials. This is only the C-Level catalogue of surfaces already owned
 * by EVA; it intentionally does not infer readiness from a missing record.
 */
export const INTEGRATION_360_CATALOG = [
  { id: "aiqfome", label: "Aiqfome", domain: "Leitura e enriquecimento comercial" },
  { id: "mobimedical-lsx", label: "MobiMedical / LSX", domain: "Atendimento clínico via EVA" },
  { id: "salvy", label: "Salvy", domain: "Telefonia" },
  { id: "whatsapp", label: "WhatsApp", domain: "Mensageria" },
  { id: "elevenlabs", label: "ElevenLabs", domain: "Voz" },
  { id: "brasil-api", label: "BRASIL API", domain: "Dados públicos" },
  { id: "mcp", label: "MCP", domain: "Éden / ferramentas" },
  { id: "chip-warmup", label: "Yatta Aquecimento", domain: "Operação de chips" },
] as const;

export type ChipWarmupSource = {
  id: string;
  provider: string | null;
  instance_name: string | null;
  status: string | null;
  created_at: string | null;
};

export type ChipWarmupBucket = "TOTAL" | "ACTIVE" | "AVAILABLE" | "WARMING" | "READY" | "BLOCKED";

export type ChipWarmupSummary = Record<ChipWarmupBucket, number>;

const CHIP_STATUS_BUCKETS: Record<string, Exclude<ChipWarmupBucket, "TOTAL">> = {
  connected: "ACTIVE",
  active: "ACTIVE",
  available: "AVAILABLE",
  warming: "WARMING",
  ready: "READY",
  blocked: "BLOCKED",
  error: "BLOCKED",
};

/**
 * Converts the existing chip_warmups read model into a UI-safe summary.
 * Unknown provider statuses do not get guessed into a business bucket.
 */
export function summarizeChipWarmups(rows: readonly ChipWarmupSource[]): ChipWarmupSummary {
  const summary: ChipWarmupSummary = {
    TOTAL: rows.length,
    ACTIVE: 0,
    AVAILABLE: 0,
    WARMING: 0,
    READY: 0,
    BLOCKED: 0,
  };

  for (const row of rows) {
    const bucket = row.status ? CHIP_STATUS_BUCKETS[row.status.trim().toLowerCase()] : undefined;
    if (bucket) summary[bucket] += 1;
  }

  return summary;
}

export type Integration360Request = {
  integrationId: string;
  mode: Integration360Mode;
  state: Integration360State;
  payload?: unknown;
  correlationId?: string;
};

export type Integration360Decision = {
  accepted: boolean;
  dispatch: "BLOCKED";
  effect: "NONE";
  integrationId: string;
  mode: Integration360Mode;
  state: Integration360State;
  reason:
    | "integration_id_required"
    | "unsupported_mode"
    | "unsupported_state"
    | "state_mode_mismatch"
    | "real_dispatch_not_implemented";
};

const SAFE_SIMULATION_STATES = new Set<Integration360State>([
  "OFF",
  "FAKE",
  "SHADOW",
  "CANARY",
  "ERROR",
]);

const hasText = (value: unknown): value is string =>
  typeof value === "string" && value.trim().length > 0;

/**
 * Validates an integration intent without authorizing an external effect.
 * ACTIVE is deliberately rejected: this contract never grants live dispatch.
 */
export function planIntegration360(request: Integration360Request): Integration360Decision {
  const base = {
    dispatch: "BLOCKED" as const,
    effect: "NONE" as const,
    integrationId: request.integrationId,
    mode: request.mode,
    state: request.state,
  };

  if (!hasText(request.integrationId)) {
    return { ...base, accepted: false, reason: "integration_id_required" };
  }
  if (!(INTEGRATION_360_MODES as readonly string[]).includes(request.mode)) {
    return { ...base, accepted: false, reason: "unsupported_mode" };
  }
  if (!(INTEGRATION_360_STATES as readonly string[]).includes(request.state)) {
    return { ...base, accepted: false, reason: "unsupported_state" };
  }
  if (request.state === "ACTIVE" || !SAFE_SIMULATION_STATES.has(request.state)) {
    return { ...base, accepted: false, reason: "state_mode_mismatch" };
  }

  return { ...base, accepted: true, reason: "real_dispatch_not_implemented" };
}

/**
 * The execution boundary is intentionally inert, even for a valid plan.
 */
export function executeIntegration360(request: Integration360Request): Integration360Decision {
  return planIntegration360(request);
}
