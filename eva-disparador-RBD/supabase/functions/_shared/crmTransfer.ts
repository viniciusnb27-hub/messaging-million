import { appendHandoffNote } from "./sales-n2.ts";

type SupabaseAdmin = {
  rpc: (
    name: string,
    args: Record<string, unknown>,
  ) => PromiseLike<{ data: unknown; error: { message: string; code?: string } | null }>;
};

export type CrmLeadForTransferResult = {
  lead: unknown | null;
  errorCode: string | null;
  errorMessage: string | null;
};

/** Creates (or finds) the CRM lead for a handoff and says why when there is none. */
export async function createCrmLeadForTransferDetailed(
  supabase: SupabaseAdmin,
  conversationId: string,
): Promise<CrmLeadForTransferResult> {
  const { data, error } = await supabase.rpc("create_crm_lead_for_transfer", {
    _conversation_id: conversationId,
  });

  if (error) {
    const result = {
      lead: null,
      errorCode: error.code ?? "rpc_error",
      // Database messages name constraints/columns, never customer data; capped anyway.
      errorMessage: String(error.message ?? "").slice(0, 200) || null,
    };
    console.error(
      JSON.stringify({
        event: "crm_lead_creation_failed",
        error_type: "rpc_error",
        conversation_id: conversationId,
        error_code: result.errorCode,
        error_message: result.errorMessage,
      }),
    );
    return result;
  }

  // A NULL lead (agent without CRM enabled or without a pipeline) is not an error of the RPC,
  // but nobody would receive the customer either.
  const lead = data && typeof data === "object" && (data as { id?: unknown }).id ? data : null;
  if (lead) console.log(`Lead do CRM pronto para a conversa ${conversationId}`);
  return { lead, errorCode: lead ? null : "no_lead_returned", errorMessage: null };
}

export async function createCrmLeadForTransfer(supabase: SupabaseAdmin, conversationId: string) {
  return (await createCrmLeadForTransferDetailed(supabase, conversationId)).lead;
}

export const IN_EVA_HANDOFF_MESSAGE =
  "Perfeito! Vou passar sua conversa para uma pessoa da nossa equipe, que continua com você por aqui mesmo, neste número.";

export type InEvaHandoffResult =
  | { ok: true; lead: unknown }
  | {
      ok: false;
      reason: "lead_not_created" | "status_update_failed";
      lead: unknown | null;
      errorCode: string | null;
      errorMessage: string | null;
    };

/**
 * Hands the conversation to a human inside Eva, for agents without an external
 * transfer number. The CRM lead is created FIRST: when no lead (and so no seller)
 * comes back, nothing is promised to the customer and the AI keeps the conversation.
 * Only with a lead does `beforePause` run (the closing line, sent while the
 * conversation is still active) and the AI stop (status "transferred", agent paused),
 * so the seller answers from the Eva inbox on the same device.
 */
export async function handoffConversationInsideEva(
  // deno-lint-ignore no-explicit-any
  supabase: any,
  conversationId: string,
  beforePause?: () => Promise<void>,
): Promise<InEvaHandoffResult> {
  const created = await createCrmLeadForTransferDetailed(supabase, conversationId);
  if (!created.lead) {
    return {
      ok: false,
      reason: "lead_not_created",
      lead: null,
      errorCode: created.errorCode,
      errorMessage: created.errorMessage,
    };
  }

  if (beforePause) await beforePause();

  const { error } = await supabase
    .from("conversations")
    .update({ status: "transferred", agent_paused: true, paused_by: "ai", is_waiting_reply: false })
    .eq("id", conversationId);
  if (error) {
    return {
      ok: false,
      reason: "status_update_failed",
      lead: created.lead,
      errorCode: error.code ?? "update_error",
      errorMessage: String(error.message ?? "").slice(0, 200) || null,
    };
  }

  return { ok: true, lead: created.lead };
}

type LeadNoteClient = {
  from: (table: string) => {
    update: (values: Record<string, unknown>) => {
      eq: (column: string, value: string) => PromiseLike<{ error: unknown }>;
    };
  };
};

/**
 * Guarda o resumo da passagem na nota do lead (o consultor lê no CRM). Nunca
 * falha a passagem: erro aqui só deixa a nota sem o resumo.
 */
export async function appendLeadHandoffNote(
  supabase: LeadNoteClient,
  lead: unknown,
  block: string,
): Promise<boolean> {
  const row = lead && typeof lead === "object" ? (lead as { id?: unknown; notes?: unknown }) : null;
  if (!row || typeof row.id !== "string") return false;
  try {
    const { error } = await supabase
      .from("crm_leads")
      .update({
        notes: appendHandoffNote(typeof row.notes === "string" ? row.notes : "", block),
      })
      .eq("id", row.id);
    return !error;
  } catch {
    return false;
  }
}
