/**
 * A prévia de comissão do banco responde "Plano de compensação ativo inexistente" (22023)
 * quando ainda não há plano vigente. Isso não é falha: a tela mostra "Sem prévia".
 * Qualquer outro erro continua aparecendo como erro. Só a tela muda; o cálculo é o mesmo.
 */
export function isMissingCompensationPlanError(error: unknown): boolean {
  const message = error instanceof Error ? error.message : typeof error === "string" ? error : "";
  return /plano de compensa[cç][aã]o ativo inexistente/i.test(message);
}
