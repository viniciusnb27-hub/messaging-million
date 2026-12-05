// Recusas definitivas do destino: não mudam na próxima execução, então o lembrete sai da fila
// como "skipped". Tudo o mais (RPC fora do ar, kill switch ligado, provedor 5xx, rede, 408/429)
// fica "pending" para a próxima execução. Em nenhum caso o laço é abortado.
const REFUSED_CODE_SUFFIXES = ["contact_blocked", "not_validated", "destination_not_allowed"];

function errorField(error: unknown, field: "status" | "code"): unknown {
  return error && typeof error === "object" && field in error
    ? (error as Record<string, unknown>)[field]
    : undefined;
}

export function reminderFailureOutcome(error: unknown): "refused" | "retry" {
  const code = String(errorField(error, "code") ?? "");
  if (!code) return "retry";
  if (code.endsWith("_unavailable") || code === "external_effect_disabled") return "retry";
  return REFUSED_CODE_SUFFIXES.some((suffix) => code.endsWith(suffix)) ? "refused" : "retry";
}
