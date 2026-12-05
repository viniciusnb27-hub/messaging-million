import type { AppRole } from "@/hooks/useUserRole";

export type AtendimentoAba = "ao-vivo" | "historico" | "transferencias";

/**
 * Abas do Atendimento (/inbox). "Ao vivo" é a de sempre, liberada a quem já abria /inbox.
 * Histórico (antes /logs) e Transferências (antes /transfers) mantêm quem via as telas originais:
 * - /logs não abria para vendedor, supervisor nem cliente;
 * - /transfers não abria para vendedor nem supervisor (o cliente abria).
 */
export function atendimentoAbasVisiveis(role: AppRole | null): AtendimentoAba[] {
  const abas: AtendimentoAba[] = ["ao-vivo"];
  if (role === "seller" || role === "supervisor" || role === null) return abas;
  if (role !== "client") abas.push("historico");
  abas.push("transferencias");
  return abas;
}

/** Valor de `?aba=` → aba; valor desconhecido ou sem permissão cai em "Ao vivo". */
export function resolverAtendimentoAba(
  valor: string | null,
  visiveis: readonly AtendimentoAba[],
): AtendimentoAba {
  return (visiveis as readonly string[]).includes(valor ?? "")
    ? (valor as AtendimentoAba)
    : "ao-vivo";
}
