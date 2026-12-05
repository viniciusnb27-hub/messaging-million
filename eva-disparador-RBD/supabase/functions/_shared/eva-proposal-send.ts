// Proposta profissional quando a Eva fecha a venda no chat (F50-P, flag eva.proposta_profissional).
// Usa a MESMA RPC da vendedora (public.eva_sales_proposal_send): o banco grava a proposta, emite o
// link /proposta/:token e devolve a mensagem pronta (resumo + {{link}}). Flag desligada, lead sem
// CPF válido ou plano desconhecido = null, e o process-message segue com o link do portal de hoje.

export type EvaProposalRpc = (
  name: string,
  args: Record<string, unknown>,
) => PromiseLike<{ data: unknown; error: { code?: string } | null }>;

export type EvaProposalInput = {
  empresaId: string;
  conversationId: string;
  leadData: Record<string, unknown> | null | undefined;
  origin: string;
};

/** Plano pessoa física pelo número de vidas que a pessoa disse (1, 2 ou 3); fora disso, null. */
export function evaProposalPlanCode(leadData: Record<string, unknown> | null | undefined) {
  const tipo = String(leadData?.tipo_cliente ?? "").toLowerCase();
  if (/empresa|pj|cnpj/.test(tipo)) return null;
  const lives = Number(String(leadData?.vidas ?? "1").match(/\d{1,3}/)?.[0] ?? "1");
  return lives === 1 ? "INDIVIDUAL" : lives === 2 ? "DUAL" : lives === 3 ? "FAMILY" : null;
}

export function evaProposalMessage(
  template: unknown,
  path: unknown,
  origin: string,
): string | null {
  if (typeof template !== "string" || !template.includes("{{link}}")) return null;
  if (typeof path !== "string" || !/^\/proposta\/[A-Za-z0-9_-]{43}$/.test(path)) return null;
  if (!/^https:\/\/[^/\s]+$/.test(origin)) return null;
  return template.split("{{link}}").join(`${origin}${path}`);
}

export async function evaProposalReply(
  rpc: EvaProposalRpc,
  input: EvaProposalInput,
  log: (event: string, data: Record<string, unknown>) => void = () => undefined,
): Promise<string | null> {
  const planCode = evaProposalPlanCode(input.leadData);
  if (!planCode) return null;
  const cpf = String(input.leadData?.cpf ?? "").replace(/\D/g, "");
  const { data, error } = await rpc("eva_sales_proposal_send", {
    p_empresa_id: input.empresaId,
    p_input: {
      conversationId: input.conversationId,
      planCode,
      ...(cpf.length === 11 ? { holderCpf: cpf } : {}),
    },
  });
  if (error) {
    log("eva_proposal_send_failed", {
      conversation_id: input.conversationId,
      error_code: error.code ?? "unknown",
    });
    return null;
  }
  const result = (data ?? {}) as Record<string, unknown>;
  if (result.enabled !== true) return null;
  if (result.ready !== true) {
    log("eva_proposal_send_skipped", {
      conversation_id: input.conversationId,
      code: typeof result.code === "string" ? result.code : "not_ready",
    });
    return null;
  }
  const message = evaProposalMessage(result.messageTemplate, result.path, input.origin);
  log("eva_proposal_sent", {
    conversation_id: input.conversationId,
    plan_code: planCode,
    reused: result.reused === true,
    ok: Boolean(message),
  });
  return message;
}
