import { useQuery } from "@tanstack/react-query";
import { createRpcCaller } from "@/lib/eva/rpc";

/**
 * Gestão MobiPedidos (fase 1, só leitura). Formas definidas em
 * `docs/mobipedidos-gestao/CONTRATO.md`; mudar aqui é mudar o contrato.
 */
const rpc = createRpcCaller("eva_mobipedidos_backoffice_rpc_failed");

export const MOBIPEDIDOS_PUBLIC_BASE_URL = "https://pedidos.yattatecnologia.com/store/";
export const MOBIPEDIDOS_FORBIDDEN = "MP-BACKOFFICE-403";
export const MOBIPEDIDOS_NOT_FOUND = "MP-BACKOFFICE-404";

export type MobiPedidosPlanCode = "FREE" | "COMPLETO" | "IA";

export type MobiPedidosOverview = {
  generated_at: string;
  stores: {
    total: number;
    menu_published: number;
    accepting_orders: number;
    paused: number;
    idle_7d: number;
  };
  orders: { today: number; month: number };
  gmv_month_cents: number;
  plans: { plan_code: MobiPedidosPlanCode | null; stores: number }[];
  free_limit: { near: number; over: number; threshold_pct: number };
};

export type MobiPedidosStoresFilter = "paused" | "idle_7d" | "no_menu" | "free_near" | "free_over";

export type MobiPedidosStoreRow = {
  restaurant_id: string;
  name: string;
  slug: string;
  plan_code: MobiPedidosPlanCode | null;
  orders_month: number;
  orders_limit: number | null;
  menu_version: number | null;
  menu_published_at: string | null;
  accepting_orders: boolean;
  last_order_at: string | null;
  provision_status: "applied" | "pending" | "failed" | null;
  eva_customer_id: string | null;
};

export type MobiPedidosStoresPage = {
  items: MobiPedidosStoreRow[];
  next_cursor: string | null;
};

export type MobiPedidosStoreDetail = {
  store: MobiPedidosStoreRow & { created_at: string };
  entitlement: {
    plan_code: MobiPedidosPlanCode | null;
    active: boolean;
    limits: Record<string, unknown>;
    updated_at: string | null;
  } | null;
  provisioning: { at: string; status: string; detail: string | null }[];
  team: Record<"merchant_owner" | "merchant_admin" | "manager" | "staff", number>;
  hours: { weekday: number; opens: string; closes: string }[];
  zones: { name: string; fee_cents: number; min_order_cents: number; eta_minutes: number | null }[];
  billable_month: { billable: number; reversed: number };
  orders_by_day: { day: string; orders: number; gmv_cents: number }[];
};

export type MobiPedidosHealth = {
  generated_at: string;
  billable_queue: { pending: number; failed: number; oldest_pending_at: string | null };
  provisioning: { failed_24h: number; pending: number };
  orders_24h: { created: number; cancelled: number };
};

export type MobiPedidosStoresQuery = {
  search?: string | null;
  filter?: MobiPedidosStoresFilter | null;
  cursor?: string | null;
  limit?: number;
};

export function fetchMobiPedidosOverview() {
  return rpc<MobiPedidosOverview>("eva_mobipedidos_backoffice_overview");
}

export function fetchMobiPedidosStores(query: MobiPedidosStoresQuery = {}) {
  return rpc<MobiPedidosStoresPage>("eva_mobipedidos_backoffice_stores", {
    p_search: query.search ?? null,
    p_filter: query.filter ?? null,
    p_cursor: query.cursor ?? null,
    p_limit: query.limit ?? 50,
  });
}

export function fetchMobiPedidosStore(restaurantId: string) {
  return rpc<MobiPedidosStoreDetail>("eva_mobipedidos_backoffice_store", {
    p_restaurant_id: restaurantId,
  });
}

export function fetchMobiPedidosHealth() {
  return rpc<MobiPedidosHealth>("eva_mobipedidos_backoffice_health");
}

export function isMobiPedidosForbidden(error: unknown) {
  return error instanceof Error && error.message.includes(MOBIPEDIDOS_FORBIDDEN);
}

export function mobiPedidosPublicUrl(slug: string) {
  return `${MOBIPEDIDOS_PUBLIC_BASE_URL}${encodeURIComponent(slug)}`;
}

export type MobiPedidosOnboardingStep =
  | "provisioned"
  | "menu_published"
  | "hours"
  | "zone"
  | "accepting"
  | "first_order"
  | "first_paid_order";

export type MobiPedidosOnboardingItem = {
  restaurant_id: string;
  name: string;
  slug: string;
  created_at: string;
  steps: Record<MobiPedidosOnboardingStep, boolean>;
  done: number;
  total: number;
  ready: boolean;
  next_step: MobiPedidosOnboardingStep | null;
};

export type MobiPedidosOnboarding = {
  generated_at: string;
  total_steps: number;
  summary: Record<"stores" | "ready" | MobiPedidosOnboardingStep, number>;
  items: MobiPedidosOnboardingItem[];
};

export type MobiPedidosPendencySeverity = "critical" | "warning" | "info";

export type MobiPedidosPendencyKind =
  | "provisioning_failed"
  | "provisioning_pending"
  | "billable_failed"
  | "payment_review"
  | "payment_dispute"
  | "refund_failed"
  | "delivery_needs_merchant"
  | "delivery_request_failed"
  | "free_over"
  | "free_near"
  | "no_menu";

export type MobiPedidosPendency = {
  kind: MobiPedidosPendencyKind;
  severity: MobiPedidosPendencySeverity;
  restaurant_id: string;
  name: string;
  count: number;
  since: string | null;
};

export type MobiPedidosPendencies = {
  generated_at: string;
  counts: Record<MobiPedidosPendencySeverity, number>;
  items: MobiPedidosPendency[];
};

export type MobiPedidosStoreHealthLevel = "critical" | "attention" | "ok" | "no_data";

export type MobiPedidosStoreHealth = {
  restaurant_id: string;
  name: string;
  level: MobiPedidosStoreHealthLevel;
  reasons: string[];
  last_order_at: string | null;
  orders_7d: number;
  cancelled_7d: number;
  billable_failed: number;
  billable_pending: number;
  payment_review: number;
  delivery_failed_7d: number;
};

export type MobiPedidosStoresHealth = {
  generated_at: string;
  items: MobiPedidosStoreHealth[];
};

export type MobiPedidosStoreChannels = {
  generated_at: string;
  payment: {
    flag_enabled: boolean;
    ready: boolean;
    configured: boolean;
    gateway: "asaas" | "paglog" | null;
    environment: "sandbox" | "production" | null;
    pix_enabled: boolean;
    account_status: "draft" | "active" | "suspended" | "closed" | null;
    api_key_set: boolean;
    webhook_token_set: boolean;
    charges_30d: Record<string, number>;
    refunds_failed: number;
  };
  freemobi: {
    flag_enabled: boolean;
    configured: boolean;
    enabled: boolean;
    dispatch_mode: "manual" | "auto" | null;
    fallback_mode: "zone" | "pickup_only" | null;
    pickup_address_set: boolean;
    credentials_set: boolean;
    quotes_30d: number;
    dispatches_30d: Record<string, number>;
    needs_merchant_action: number;
    last_dispatch_at: string | null;
    last_error_code: string | null;
  };
};

export function fetchMobiPedidosOnboarding(limit = 100) {
  return rpc<MobiPedidosOnboarding>("eva_mobipedidos_backoffice_onboarding", { p_limit: limit });
}

export function fetchMobiPedidosPendencies() {
  return rpc<MobiPedidosPendencies>("eva_mobipedidos_backoffice_pendencies");
}

export function fetchMobiPedidosStoresHealth() {
  return rpc<MobiPedidosStoresHealth>("eva_mobipedidos_backoffice_health_stores");
}

export function fetchMobiPedidosStoreChannels(restaurantId: string) {
  return rpc<MobiPedidosStoreChannels>("eva_mobipedidos_backoffice_store_channels", {
    p_restaurant_id: restaurantId,
  });
}

export type MobiPedidosFailedSale = {
  sale_id: string;
  store_name: string | null;
  plan_code: string | null;
  /** E-mail mascarado: o inteiro não sai do banco. */
  email_hint: string | null;
  error_code: string | null;
  attempts: number;
  failed_at: string;
  /** Falso quando o cancelamento já saiu. A trava do plano só responde ao confirmar. */
  can_reprocess: boolean;
};

export type MobiPedidosFailedSales = { generated_at: string; items: MobiPedidosFailedSale[] };

export type MobiPedidosChannelConnection = {
  id: string;
  channel_code: string;
  status: string;
  external_merchant_id: string | null;
  updated_at: string;
};

export type MobiPedidosChannelConnections = {
  generated_at: string;
  items: MobiPedidosChannelConnection[];
};

export function fetchMobiPedidosFailedSales(limit = 100) {
  return rpc<MobiPedidosFailedSales>("eva_mobipedidos_backoffice_failed_sales", { p_limit: limit });
}

export function reprocessMobiPedidosSale(input: { saleId: string; email: string; reason: string }) {
  return rpc<{ saleKey: string; status: string }>("eva_mobipedidos_sale_reprocess", {
    p_sale_id: input.saleId,
    p_email: input.email,
    p_reason: input.reason,
  });
}

export function fetchMobiPedidosChannelConnections(restaurantId: string) {
  return rpc<MobiPedidosChannelConnections>(
    "eva_mobipedidos_backoffice_store_channel_connections",
    { p_restaurant_id: restaurantId },
  );
}

export function approveMobiPedidosChannelConnection(input: {
  connectionId: string;
  evidence: string;
  externalMerchantId: string | null;
}) {
  return rpc<{ id: string; status: string }>("eva_mobipedidos_backoffice_channel_approve", {
    p_connection_id: input.connectionId,
    p_evidence: input.evidence,
    p_external_merchant_id: input.externalMerchantId,
  });
}

const ACTION_ERRORS: [code: string, message: string][] = [
  [MOBIPEDIDOS_FORBIDDEN, "Você não tem acesso a esta ação."],
  [
    "product_sale_reprocess_closed",
    "Não dá mais para reprocessar: o cancelamento já saiu ou não há pagamento que sustente o plano. O caminho é estorno humano e venda nova.",
  ],
  [
    "product_sale_invalid_input",
    "A venda não foi reprocessada. Confira o e-mail e o motivo; se estiverem certos, ela já saiu de falha. Atualize a tela.",
  ],
  ["MP-CHANNEL-400-EVIDENCE", "Descreva a evidência de posse do merchant em 5 a 200 caracteres."],
  [
    "MP-CHANNEL-404-CONNECTION",
    "Esta conexão não está mais aguardando aprovação. Atualize a tela.",
  ],
  [
    "MP-CHANNEL-409-MERCHANT_CHANGED",
    "O lojista trocou o merchant desta conexão. Atualize a tela e confira a evidência de novo.",
  ],
];

/** Erro do banco em português. O texto cru não vai para a tela. */
export function mobiPedidosActionMessage(error: unknown) {
  const text = error instanceof Error ? error.message : "";
  return (
    ACTION_ERRORS.find(([code]) => text.includes(code))?.[1] ??
    "Não foi possível concluir. Tente de novo em instantes."
  );
}

const STALE = 30_000;

export function useMobiPedidosOverview() {
  return useQuery({
    queryKey: ["mobipedidos-backoffice", "overview"],
    queryFn: fetchMobiPedidosOverview,
    staleTime: STALE,
    retry: false,
  });
}

export function useMobiPedidosStores(query: MobiPedidosStoresQuery) {
  return useQuery({
    queryKey: ["mobipedidos-backoffice", "stores", query],
    queryFn: () => fetchMobiPedidosStores(query),
    staleTime: STALE,
    retry: false,
  });
}

export function useMobiPedidosStore(restaurantId: string | undefined) {
  return useQuery({
    queryKey: ["mobipedidos-backoffice", "store", restaurantId],
    queryFn: () => fetchMobiPedidosStore(restaurantId as string),
    enabled: Boolean(restaurantId),
    staleTime: STALE,
    retry: false,
  });
}

export function useMobiPedidosHealth() {
  return useQuery({
    queryKey: ["mobipedidos-backoffice", "health"],
    queryFn: fetchMobiPedidosHealth,
    staleTime: STALE,
    retry: false,
  });
}

export function useMobiPedidosOnboarding() {
  return useQuery({
    queryKey: ["mobipedidos-backoffice", "onboarding"],
    queryFn: () => fetchMobiPedidosOnboarding(),
    staleTime: STALE,
    retry: false,
  });
}

// ---- Assinaturas e link de venda (receita da Yatta; sem GMV, sem PII) ----

export type MobiPedidosPaidPlanCode = "COMPLETO" | "IA";

export type MobiPedidosSubscriptionStatus =
  | "ACTIVE"
  | "AWAITING_PAYMENT"
  | "GRACE"
  | "OVERDUE"
  | "CANCEL_PENDING"
  | "CANCELLED"
  | "FAILED";

export type MobiPedidosSubscriptionRow = {
  subscription_key: string;
  restaurant_id: string | null;
  store_name: string | null;
  plan_code: MobiPedidosPaidPlanCode;
  pending_plan_code: string | null;
  amount_cents: number;
  status: MobiPedidosSubscriptionStatus;
  next_due_date: string | null;
  last_paid_due_date: string | null;
  overdue_days: number | null;
};

export type MobiPedidosSubscriptions = {
  generated_at: string;
  mrr: {
    contracted_cents: number;
    active_subscriptions: number;
    by_plan: { plan_code: MobiPedidosPaidPlanCode; subscriptions: number; mrr_cents: number }[];
  };
  month: {
    expected_cents: number;
    received_cents: number;
    overdue_cents: number;
    refunded_cents: number;
  };
  delinquency: {
    overdue_subscriptions: number;
    overdue_cents: number;
    in_grace: number;
    rate_bps: number;
  };
  items: MobiPedidosSubscriptionRow[];
  next_cursor: string | null;
};

export type MobiPedidosSubscriptionsQuery = {
  status?: MobiPedidosSubscriptionStatus | null;
  cursor?: string | null;
  limit?: number;
};

export type MobiPedidosSaleStatus =
  | "OPEN"
  | "ACCEPTED"
  | "PAID"
  | "PROVISIONED"
  | "FAILED"
  | "EXPIRED"
  | "CANCELLED";

export type MobiPedidosSaleLink = {
  saleKey: string;
  token: string;
  validUntil: string;
  planCode: MobiPedidosPaidPlanCode;
};

export type MobiPedidosSaleRow = {
  saleKey: string;
  planCode: MobiPedidosPaidPlanCode;
  status: MobiPedidosSaleStatus;
  source: string | null;
  sellerUserId: string | null;
  validUntil: string | null;
  createdAt: string;
  restaurantId: string | null;
  storeName: string | null;
};

export const MOBIPEDIDOS_CHECKOUT_BASE_URL = "https://pedidos.yattatecnologia.com/contratar";

export function mobiPedidosSaleLinkUrl(token: string) {
  return `${MOBIPEDIDOS_CHECKOUT_BASE_URL}?t=${encodeURIComponent(token)}`;
}

export function fetchMobiPedidosSubscriptions(query: MobiPedidosSubscriptionsQuery = {}) {
  return rpc<MobiPedidosSubscriptions>("eva_mobipedidos_backoffice_subscriptions", {
    p_status: query.status ?? null,
    p_limit: query.limit ?? 100,
    p_after_id: query.cursor ?? null,
  });
}

export function createMobiPedidosSaleLink(input: {
  planCode: MobiPedidosPaidPlanCode;
  empresaId: string;
  leadId?: string;
}) {
  return rpc<MobiPedidosSaleLink>("eva_product_sale_link_create", { p_input: input });
}

export function fetchMobiPedidosSales(empresaId: string, limit = 50) {
  return rpc<MobiPedidosSaleRow[]>("eva_product_sales_list", {
    p_empresa_id: empresaId,
    p_limit: limit,
  });
}

export function useMobiPedidosSubscriptions(query: MobiPedidosSubscriptionsQuery) {
  return useQuery({
    queryKey: ["mobipedidos-backoffice", "subscriptions", query],
    queryFn: () => fetchMobiPedidosSubscriptions(query),
    staleTime: STALE,
    retry: false,
  });
}

export function useMobiPedidosPendencies() {
  return useQuery({
    queryKey: ["mobipedidos-backoffice", "pendencies"],
    queryFn: fetchMobiPedidosPendencies,
    staleTime: STALE,
    retry: false,
  });
}

export function useMobiPedidosFailedSales() {
  return useQuery({
    queryKey: ["mobipedidos-backoffice", "failed-sales"],
    queryFn: () => fetchMobiPedidosFailedSales(),
    staleTime: STALE,
    retry: false,
  });
}

export function useMobiPedidosStoresHealth() {
  return useQuery({
    queryKey: ["mobipedidos-backoffice", "health-stores"],
    queryFn: fetchMobiPedidosStoresHealth,
    staleTime: STALE,
    retry: false,
  });
}

export function useMobiPedidosStoreChannels(restaurantId: string | undefined) {
  return useQuery({
    queryKey: ["mobipedidos-backoffice", "store-channels", restaurantId],
    queryFn: () => fetchMobiPedidosStoreChannels(restaurantId as string),
    enabled: Boolean(restaurantId),
    staleTime: STALE,
    retry: false,
  });
}

export function useMobiPedidosChannelConnections(restaurantId: string) {
  return useQuery({
    queryKey: ["mobipedidos-backoffice", "channel-connections", restaurantId],
    queryFn: () => fetchMobiPedidosChannelConnections(restaurantId),
    staleTime: STALE,
    retry: false,
  });
}

export function useMobiPedidosSales(empresaId: string | undefined) {
  return useQuery({
    queryKey: ["mobipedidos-backoffice", "sales", empresaId],
    queryFn: () => fetchMobiPedidosSales(empresaId as string),
    enabled: Boolean(empresaId),
    staleTime: STALE,
    retry: false,
  });
}
