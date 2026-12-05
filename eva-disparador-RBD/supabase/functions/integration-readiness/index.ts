import { serve } from "https://deno.land/std@0.168.0/http/server.ts";
import { createClient, type SupabaseClient } from "https://esm.sh/@supabase/supabase-js@2.49.4";
import {
  createServiceClient,
  errorResponse,
  handlePreflight,
  HttpError,
  jsonResponse,
  readValidatedJson,
  requirePost,
  z,
} from "../_shared/request-security.ts";
import {
  DEFAULT_VOICE_TRANSCRIPTION_MAX_BYTES,
  SUPPORTED_VOICE_MIME_TYPES,
} from "../_shared/voice-transcription.ts";
import { publicDataRuntimeRows } from "../_shared/chip-integration-private-store.ts";

type GovernmentRuntimeFact = {
  id: string;
  persisted: boolean;
  runtimeProven: boolean;
  integrated: false;
  lastReceiptAt: string | null;
  freshUntil: string | null;
  freshness: "fresh" | "stale" | "unknown";
  evidence: string;
};

const inputSchema = z.object({
  empresa_id: z.string().uuid(),
  surface: z.enum(["integrations", "orchestra"]),
});

type RuntimeContext = {
  featureFlags?: unknown;
  roles?: unknown;
  capabilities?: unknown;
};

function record(value: unknown): Record<string, unknown> {
  return value && typeof value === "object" && !Array.isArray(value)
    ? (value as Record<string, unknown>)
    : {};
}

function runtimeContext(value: unknown): RuntimeContext {
  if (typeof value === "string") {
    try {
      return record(JSON.parse(value)) as RuntimeContext;
    } catch {
      return {};
    }
  }
  return record(value) as RuntimeContext;
}

function stringValues(value: unknown): string[] {
  return Array.isArray(value)
    ? value.filter((item): item is string => typeof item === "string")
    : [];
}

function enabled(value: unknown): boolean {
  return value === true || value === "true";
}

type VoiceCanaryState = "unknown" | "unarmed" | "armed" | "consumed" | "expired";
type VoiceCanaryOutcome =
  | "unknown"
  | "none"
  | "captured"
  | "processing"
  | "succeeded"
  | "failed"
  | "skipped";

const voiceCanaryStates = new Set<VoiceCanaryState>([
  "unknown",
  "unarmed",
  "armed",
  "consumed",
  "expired",
]);
const voiceCanaryOutcomes = new Set<VoiceCanaryOutcome>([
  "unknown",
  "none",
  "captured",
  "processing",
  "succeeded",
  "failed",
  "skipped",
]);

function voiceCanaryReadiness(value: unknown) {
  const readiness = record(value);
  const candidateState = readiness.canaryState;
  const candidateOutcome = readiness.lastOutcome;
  const candidateAt = readiness.lastOutcomeAt;
  return {
    canaryState:
      typeof candidateState === "string" &&
      voiceCanaryStates.has(candidateState as VoiceCanaryState)
        ? (candidateState as VoiceCanaryState)
        : "unknown",
    lastOutcome:
      typeof candidateOutcome === "string" &&
      voiceCanaryOutcomes.has(candidateOutcome as VoiceCanaryOutcome)
        ? (candidateOutcome as VoiceCanaryOutcome)
        : "unknown",
    lastOutcomeAt: typeof candidateAt === "string" ? candidateAt : null,
  };
}

/**
 * Integration 360 is a native EVA surface. Its access boundary is the
 * Supabase bearer session plus the Context Engine below, not the optional
 * legacy Portal session header that some older functions still consume.
 */
async function requireUser(request: Request): Promise<SupabaseClient> {
  const authorization = request.headers.get("authorization");
  if (!authorization?.startsWith("Bearer ")) {
    throw new HttpError(401, "unauthorized", "Autenticação obrigatória.");
  }

  const supabaseUrl = Deno.env.get("SUPABASE_URL")?.trim();
  const anonKey = Deno.env.get("SUPABASE_ANON_KEY")?.trim();
  if (!supabaseUrl || !anonKey) {
    throw new HttpError(500, "missing_configuration", "Configuração Supabase ausente.");
  }

  const client = createClient(supabaseUrl, anonKey, {
    global: { headers: { Authorization: authorization } },
  });
  const { data, error } = await client.auth.getUser();
  if (error || !data.user) {
    throw new HttpError(401, "unauthorized", "Autenticação inválida.");
  }
  return client;
}

function canReadSurface(runtime: RuntimeContext, surface: "integrations" | "orchestra") {
  const capability = surface === "integrations" ? "integrations.read" : "orchestration.read";
  const flag = surface === "integrations" ? "eva.integrations_center" : "eva.orchestration_center";
  const roles = stringValues(runtime.roles);
  const capabilities = stringValues(runtime.capabilities);
  const featureFlags = record(runtime.featureFlags);

  return (
    (roles.includes("admin") || roles.includes("c_level")) &&
    (capabilities.includes("*") || capabilities.includes(capability)) &&
    enabled(featureFlags[flag])
  );
}

async function governmentIntegrationsReadiness(empresaId: string) {
  try {
    const serviceClient = createServiceClient();
    const rows = await publicDataRuntimeRows(serviceClient, empresaId);
    if (!rows) {
      return { readModelAvailable: false, items: [] as GovernmentRuntimeFact[] };
    }

    const { provenance, cache } = rows;
    const fact = (
      id: string,
      matches: (row: Record<string, unknown>) => boolean,
    ): GovernmentRuntimeFact | null => {
      const receipt = provenance.map(record).find(matches);
      const persisted = cache.map(record).find(matches);
      if (!receipt && !persisted) return null;
      const lastReceiptAt = typeof receipt?.retrieved_at === "string" ? receipt.retrieved_at : null;
      const freshUntil =
        typeof persisted?.fresh_until === "string"
          ? persisted.fresh_until
          : typeof receipt?.fresh_until === "string"
            ? receipt.fresh_until
            : null;
      const freshness = !freshUntil
        ? "unknown"
        : Date.parse(freshUntil) > Date.now()
          ? "fresh"
          : "stale";
      return {
        id,
        persisted: Boolean(persisted),
        runtimeProven: Boolean(receipt),
        integrated: false,
        lastReceiptAt,
        freshUntil,
        freshness,
        evidence:
          "Recibo e persistência normalizada redigidos; consumo final ainda não comprovado.",
      };
    };

    const items = [
      fact(
        "cnpj-cofre",
        (row) => row.capability === "company.cnpj.lookup" && row.source_id === "YATTA_COFRE_CNPJ",
      ),
      fact("brasilapi-reference", (row) => row.source_id === "BRASILAPI"),
    ].filter((item): item is GovernmentRuntimeFact => item !== null);
    return { readModelAvailable: true, items };
  } catch {
    return { readModelAvailable: false, items: [] as GovernmentRuntimeFact[] };
  }
}

serve(async (request) => {
  const preflight = handlePreflight(request);
  if (preflight) return preflight;

  try {
    requirePost(request);
    const input = await readValidatedJson(request, inputSchema);
    const userClient = await requireUser(request);

    const { data: runtimeData, error: runtimeError } = await userClient.rpc(
      "eva_my_runtime_context",
      { p_empresa_id: input.empresa_id },
    );
    if (runtimeError || !runtimeData) {
      throw new HttpError(
        503,
        "integration_authorization_unavailable",
        "Não foi possível validar o acesso às integrações.",
      );
    }

    // The RPC is jsonb. Depending on the Edge/PostgREST transport it may
    // arrive as an object or as a JSON string; normalize both representations
    // before evaluating the same Context Engine policy used by the frontend.
    const runtime = runtimeContext(runtimeData);
    if (!canReadSurface(runtime, input.surface)) {
      throw new HttpError(403, "forbidden", "Acesso à configuração não autorizado.");
    }

    if (input.surface === "orchestra") {
      return jsonResponse(request, 200, {
        generatedAt: new Date().toISOString(),
        posture: "read_only_fail_closed",
        orchestra: {
          mode: "not_implemented",
          approvalState: "not_approved",
          allowedCapabilities: [],
          lastDecisionAt: null,
          externalToolsAllowed: false,
          networkAllowed: false,
          mcpRuntimeEnabled: Deno.env.get("MCP_ENABLED") !== "false",
        },
      });
    }

    const featureFlags = record(runtime.featureFlags);
    // This RPC intentionally returns only redacted, scoped facts. If an older
    // database has not received it yet, the UI stays unknown rather than
    // inventing readiness from a secret or a feature flag.
    const { data: voiceCanaryData, error: voiceCanaryError } = await userClient.rpc(
      "eva_voice_transcription_readiness_for_actor",
      { p_empresa_id: input.empresa_id },
    );
    const voiceCanary = voiceCanaryError
      ? { canaryState: "unknown" as const, lastOutcome: "unknown" as const, lastOutcomeAt: null }
      : voiceCanaryReadiness(voiceCanaryData);
    const { data: salvyData, error: salvyError } = await userClient.rpc(
      "eva_salvy_foundation_status",
      { p_empresa_id: input.empresa_id },
    );
    const salvy = record(salvyData);
    const governmentIntegrations = await governmentIntegrationsReadiness(input.empresa_id);

    return jsonResponse(request, 200, {
      generatedAt: new Date().toISOString(),
      posture: "read_only_fail_closed",
      governmentIntegrations,
      salvy: {
        readModelAvailable: !salvyError,
        state: typeof salvy.state === "string" ? salvy.state : "unavailable",
        featureFlagEnabled: salvy.featureFlagEnabled === true,
        fakeHealthEnabled: salvy.fakeHealthEnabled === true,
        providerClientEnabled: false,
        killSwitchEngaged: true,
        providerNetworkAllowed: false,
        externalEffectMode:
          typeof salvy.externalEffectMode === "string" ? salvy.externalEffectMode : "disabled",
      },
      voice: {
        state:
          voiceCanary.lastOutcome === "succeeded"
            ? "operational"
            : featureFlags["eva.voice_transcription"] === true
              ? "waiting_for_receipt"
              : "disabled",
        providerMode: "elevenlabs_central",
        providerModel: "scribe_v2",
        adapterImplemented: true,
        featureFlagEnabled: featureFlags["eva.voice_transcription"] === true,
        credentialConfigured: Boolean(Deno.env.get("ELEVENLABS_API_KEY")?.trim()),
        credentialValidated: false,
        providerNetworkAllowed: false,
        realTranscriptionAllowed: voiceCanary.lastOutcome === "succeeded",
        inboundPath:
          featureFlags["eva.voice_transcription"] === true ? "governed_canary" : "disabled",
        ...voiceCanary,
        maxBytes: DEFAULT_VOICE_TRANSCRIPTION_MAX_BYTES,
        allowedMimeTypes: [...SUPPORTED_VOICE_MIME_TYPES].sort(),
        retentionApproved: false,
        legacyExternalPathObserved: false,
      },
    });
  } catch (error) {
    return errorResponse(request, error);
  }
});
