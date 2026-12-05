// Porta de canal externo do MobiPedidos. Tudo aqui é forma canônica nossa: nenhum
// campo de iFood ou 99Food. Cada adaptador traduz para esta forma e nada além dele
// conhece o formato do canal.

export type CanonicalEventType =
  | "order.placed"
  | "order.confirmed"
  | "order.preparing"
  | "order.ready"
  | "order.dispatched"
  | "order.concluded"
  | "order.cancelled"
  | "order.cancellation_requested"
  | "order.cancellation_failed"
  | "other";

export type ChannelEvent = {
  externalEventId: string;
  externalMerchantId: string;
  externalOrderId?: string;
  type: CanonicalEventType;
  externalStatus?: string;
  occurredAt?: string;
  reasonCode?: string;
};

export type CanonicalItem = {
  sku?: string;
  name: string;
  quantity: number;
  unit_price_cents: number;
  notes?: string;
  modifiers?: {
    sku?: string;
    modifier_name: string;
    option_name: string;
    price_adjustment_cents: number;
  }[];
};

/** Entrada de pedidos.mobipedidos_channel_ingest_order. Dinheiro em centavos inteiros. */
export type CanonicalOrder = {
  external_order_id: string;
  display_code?: string;
  order_type: "delivery" | "pickup" | "dine_in";
  confirm_deadline_at?: string;
  scheduled_for?: string;
  delivered_by?: "channel" | "merchant";
  notes?: string;
  customer: {
    name: string;
    phone_last4?: string;
    phone?: string;
    localizer?: string;
    localizer_expires_at?: string;
  };
  delivery_address?: Record<string, unknown>;
  items: CanonicalItem[];
  subtotal_cents: number;
  delivery_fee_cents?: number;
  additional_fee_cents?: number;
  discount_cents?: number;
  total_cents: number;
  channel_fee_cents?: number;
  payment: {
    method: "cash" | "pix" | "credit_card" | "debit_card" | "online";
    prepaid_cents: number;
    pending_cents: number;
  };
};

export type CancellationReason = { code: string; description: string };

/** Loja do canal a que a chamada se refere. Adaptadores com credencial por loja precisam dela. */
export type ChannelContext = { merchantId?: string };

export type OutboundCommand = {
  merchantId?: string;
  /** Id do pedido no MobiPedidos. */
  orderId?: string;
  command: "confirm" | "start_preparation" | "ready" | "dispatch" | "cancel";
  externalOrderId: string;
  reasonCode?: string;
};

export type StoreState = "unknown" | "open" | "paused" | "closed" | "error";

/** Erro do canal. retryable=false vai direto para dead letter e revisão humana. */
export class ChannelError extends Error {
  constructor(
    message: string,
    readonly retryable: boolean,
    readonly notFound = false,
  ) {
    super(message);
  }
}

export interface ChannelAdapter {
  readonly channelCode: string;
  /** Lê os eventos pendentes das lojas. O mesmo evento pode voltar até receber ack. */
  pollEvents(merchantIds: string[]): Promise<ChannelEvent[]>;
  /** Só é chamado depois de o evento estar gravado na caixa de entrada. */
  ackEvents(eventIds: string[]): Promise<void>;
  /** Pedido pode ainda não existir: lança ChannelError com notFound=true e volta depois. */
  fetchOrder(externalOrderId: string, context?: ChannelContext): Promise<CanonicalOrder>;
  listCancellationReasons(externalOrderId: string): Promise<CancellationReason[]>;
  sendCommand(command: OutboundCommand): Promise<void>;
  fetchStoreState(merchantId: string): Promise<StoreState>;
  /** Valida a assinatura sobre o corpo cru. Corpo inválido devolve null. */
  parseWebhook(rawBody: string, headers: Headers): Promise<ChannelEvent[] | null>;
}
