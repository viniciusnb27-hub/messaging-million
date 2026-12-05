// Marco "venda passada ao vendedor" no eva_event_ledger (evento sales.handoff).
// Alimenta eva_sales_autonomy_report: sem ele não dá para separar a venda que a Eva fechou
// sozinha da que precisou de gente. Sem nome, CPF ou telefone: só ids e o motivo.

export const SALES_HANDOFF_EVENT = "sales.handoff";
export const SALES_HANDOFF_MODEL_REASON = "modelo";

type LedgerClient = {
  from: (table: string) => {
    insert: (values: Record<string, unknown>) => PromiseLike<{ error: unknown }>;
  };
};

export type SalesHandoffInput = {
  empresaId: string | null | undefined;
  leadId: string | null | undefined;
  conversationId: string;
  /** Motivo do decideSalesRoute; ausente quando o modelo emitiu TRANSFER_LEAD. */
  reason: string | null | undefined;
};

const REASON_PATTERN = /^[a-z0-9_]{1,64}$/;

export function salesHandoffReason(reason: string | null | undefined): string {
  return typeof reason === "string" && REASON_PATTERN.test(reason)
    ? reason
    : SALES_HANDOFF_MODEL_REASON;
}

/** Id do lead de uma resposta de create_crm_lead_for_transfer (objeto com id) ou null. */
export function leadIdFromTransfer(lead: unknown): string | null {
  const id = lead && typeof lead === "object" ? (lead as { id?: unknown }).id : null;
  return typeof id === "string" && id ? id : null;
}

/** Melhor esforço: nunca lança e nunca atrasa a conversa além de uma escrita. */
export async function recordSalesHandoff(
  db: LedgerClient,
  input: SalesHandoffInput,
): Promise<boolean> {
  if (!input.empresaId || !input.leadId) return false;
  try {
    const reason = salesHandoffReason(input.reason);
    const { error } = await db.from("eva_event_ledger").insert({
      empresa_id: input.empresaId,
      aggregate_type: "client",
      aggregate_id: input.leadId,
      event_type: SALES_HANDOFF_EVENT,
      payload: {
        empresa_id: input.empresaId,
        client_id: input.leadId,
        lead_id: input.leadId,
        conversation_id: input.conversationId,
        reason,
        actor: "EVA_PROCESS_MESSAGE",
      },
    });
    if (error) {
      console.error(
        JSON.stringify({
          event: "sales_handoff_ledger_failed",
          conversation_id: input.conversationId,
        }),
      );
      return false;
    }
    return true;
  } catch {
    console.error(
      JSON.stringify({
        event: "sales_handoff_ledger_failed",
        conversation_id: input.conversationId,
      }),
    );
    return false;
  }
}
