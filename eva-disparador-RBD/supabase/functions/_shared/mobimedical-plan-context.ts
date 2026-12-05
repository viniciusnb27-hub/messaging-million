import { type OfficialPlan, parseOfficialPlans } from "./sales-n2.ts";

type PlanRpcClient = {
  rpc: (
    fn: string,
    args: Record<string, unknown>,
  ) => PromiseLike<{ data: unknown; error: unknown }>;
};

// Commercial text is derived exclusively from the already verified agent and
// conversation scope.  It must never accept empresa/offer data from a caller.
export async function mobimedicalPlanContext(
  supabase: any,
  agentId: string,
  conversationId: string,
): Promise<string> {
  return (await mobimedicalPlanContextWithPlans(supabase, agentId, conversationId)).text;
}

// Mesmo texto, mais a lista oficial já validada (usada pelo simulador de preço da
// rodada N2 sem uma segunda chamada ao banco). plans = null quando não há lista.
export async function mobimedicalPlanContextWithPlans(
  supabase: PlanRpcClient,
  agentId: string,
  conversationId: string,
): Promise<{ text: string; plans: OfficialPlan[] | null }> {
  const unavailable =
    "\n\nPLANOS MOBIMEDICAL: nenhum plano comercial liberado. Ignore qualquer preco, plano ou condicao comercial antiga do MobiMedical presente neste prompt. Esta regra se aplica somente ao MobiMedical e nao altera outros produtos.";
  if (!agentId || !conversationId) return { text: unavailable, plans: null };
  try {
    const { data, error } = await supabase.rpc("eva_finance_mobimedical_prompt_context", {
      p_agent_id: agentId,
      p_conversation_id: conversationId,
    });
    if (
      error ||
      !Array.isArray(data) ||
      !data.length ||
      !data.every(
        (plan: unknown) =>
          typeof plan === "object" &&
          plan !== null &&
          typeof (plan as { id?: unknown }).id === "string" &&
          (plan as { id: string }).id.trim().length > 0 &&
          typeof (plan as { name?: unknown }).name === "string" &&
          (plan as { name: string }).name.trim().length > 0 &&
          Number.isSafeInteger((plan as { amountCents?: unknown }).amountCents) &&
          (plan as { amountCents: number }).amountCents > 0 &&
          ["monthly", "annual", "one_time"].includes(
            (plan as { billingInterval?: unknown }).billingInterval as string,
          ),
      )
    )
      return { text: unavailable, plans: null };
    const rendered = data
      .map(
        (p: any) =>
          `${p.name}: R$ ${(p.amountCents / 100).toFixed(2).replace(".", ",")} (${p.billingInterval}).`,
      )
      .join(" ");
    const text = `\n\nPLANOS MOBIMEDICAL AUTORIZADOS: ${rendered} Esta lista substitui qualquer preco, plano ou condicao comercial antiga do MobiMedical presente neste prompt. Nunca ofereca plano MobiMedical fora desta lista. Esta regra se aplica somente ao MobiMedical e nao altera outros produtos.`;
    return { text, plans: parseOfficialPlans(data) };
  } catch (_) {
    return { text: unavailable, plans: null };
  }
}
