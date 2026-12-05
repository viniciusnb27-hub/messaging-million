// Resposta do inbound do MobiPedidos (menu, SAIR, agente de IA) pelo deliverTextMessage, a mesma
// porta de saída do worker de avisos: supressão (opt-out), modo de teste, efeito externo e auditoria.
// Antes, o webhook chamava o sendText direto e pulava essas barreiras.
import type { TransactionalDelivery } from "./messageDelivery.ts";

export const PEDIDOS_REPLY_AUDIT = "[resposta automática MobiPedidos]";
// Faixa própria do MobiPedidos (sem janela de horário, limite por contato alto, só em chip de loja).
// "sistema" é aviso interno e "flow_crm" tem janela de 8h-20h e 2 por contato/dia.
export const PEDIDOS_REPLY_TRANSACTIONAL: TransactionalDelivery = {
  reason: "pedido_mobipedidos",
  origin: "sistema",
};

export type PedidosDeliver = (
  context: {
    device: Record<string, unknown> & { id: string };
    source: "followup";
    idempotencyKey: string | null;
    persistMessage: false;
    auditContent: string;
    transactional: TransactionalDelivery;
  },
  number: string,
  text: string,
) => Promise<unknown>;

/**
 * Cria o `reply` do inbound. A chave de idempotência nasce do id da mensagem recebida e da ordem
 * da resposta no turno: reentrega do mesmo evento não reenvia.
 */
export function createPedidosReply(opts: {
  deliver: PedidosDeliver;
  device: Record<string, unknown> & { id: string };
  contactNumber: string;
  messageId: string | null;
}): (text: string) => Promise<void> {
  let seq = 0;
  return async (text) => {
    seq += 1;
    await opts.deliver(
      {
        device: opts.device,
        source: "followup",
        idempotencyKey: opts.messageId
          ? `pedidos-inbound:${opts.device.id}:${opts.messageId}:${seq}`
          : null,
        persistMessage: false,
        auditContent: PEDIDOS_REPLY_AUDIT,
        transactional: PEDIDOS_REPLY_TRANSACTIONAL,
      },
      opts.contactNumber,
      text,
    );
  };
}
