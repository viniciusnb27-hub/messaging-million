// Teto de contato proativo por pessoa somando canais (flag eva.teto_contato_canais).
// A regra mora no banco (public.eva_contact_frequency_check); aqui só interpretamos a resposta e
// gravamos o envio aceito. Modo sombra libera e só marca wouldBlock; modo enforce bloqueia.
// Erro na checagem: libera no sombra e bloqueia no enforce (último modo visto da empresa).

export type ProactiveChannel = "whatsapp" | "email";
export type ProactiveSource = "blast" | "followup" | "email_campaign";
export type ContactFrequencyMode = "shadow" | "enforce";

export type ContactFrequencyDecision = {
  allowed: boolean;
  reason: string | null;
  mode: ContactFrequencyMode;
  wouldBlock: boolean;
  retryAfterSeconds: number | null;
};

export type FrequencyRpc = (
  fn: string,
  args: Record<string, unknown>,
) => PromiseLike<{ data: unknown; error: unknown }>;

const lastModeByEmpresa = new Map<string, ContactFrequencyMode>();

export function resetContactFrequencyModes() {
  lastModeByEmpresa.clear();
}

export function readContactFrequencyDecision(
  empresaId: string,
  data: unknown,
  error: unknown,
): ContactFrequencyDecision {
  if (error || !data || typeof data !== "object" || Array.isArray(data)) {
    // Função ausente (migration ainda não aplicada) ou falha de leitura: sem resposta do banco,
    // vale o último modo visto nesta execução; sem nenhum, o sombra (comportamento atual).
    const mode = lastModeByEmpresa.get(empresaId) ?? "shadow";
    return {
      allowed: mode === "shadow",
      reason: "check_unavailable",
      mode,
      wouldBlock: false,
      retryAfterSeconds: null,
    };
  }
  const row = data as Record<string, unknown>;
  const mode: ContactFrequencyMode = row.mode === "enforce" ? "enforce" : "shadow";
  lastModeByEmpresa.set(empresaId, mode);
  const retry = Number(row.retryAfterSeconds);
  return {
    allowed: typeof row.allowed === "boolean" ? row.allowed : mode === "shadow",
    reason: typeof row.reason === "string" ? row.reason : null,
    mode,
    wouldBlock: row.wouldBlock === true,
    retryAfterSeconds: Number.isFinite(retry) && retry > 0 ? Math.trunc(retry) : null,
  };
}

export async function checkContactFrequency(
  rpc: FrequencyRpc,
  input: { empresaId: string; channel: ProactiveChannel; destination: string },
): Promise<ContactFrequencyDecision> {
  try {
    const { data, error } = await rpc("eva_contact_frequency_check", {
      p_empresa_id: input.empresaId,
      p_channel: input.channel,
      p_destination: input.destination,
    });
    return readContactFrequencyDecision(input.empresaId, data, error);
  } catch (error) {
    return readContactFrequencyDecision(input.empresaId, null, error);
  }
}

// Grava o envio já aceito. Nunca derruba o envio: devolve false se não gravou.
export async function recordProactiveContact(
  rpc: FrequencyRpc,
  input: {
    empresaId: string;
    channel: ProactiveChannel;
    destination: string;
    source: ProactiveSource;
    wouldBlock: boolean;
  },
): Promise<boolean> {
  try {
    const { data, error } = await rpc("eva_contact_proactive_record", {
      p_empresa_id: input.empresaId,
      p_channel: input.channel,
      p_destination: input.destination,
      p_source: input.source,
      p_would_block: input.wouldBlock,
    });
    return !error && data === true;
  } catch {
    return false;
  }
}

// Espera até a próxima tentativa quando o teto bloqueia: o que o banco calculou, com piso de
// 15 min (falha de leitura no enforce) e teto de 7 dias.
export function contactFrequencyRetryMs(decision: ContactFrequencyDecision): number {
  const seconds = decision.retryAfterSeconds ?? 15 * 60;
  return Math.min(7 * 24 * 3600, Math.max(15 * 60, seconds)) * 1000;
}
