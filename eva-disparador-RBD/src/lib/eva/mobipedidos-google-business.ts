// MobiPedidos x Google Business Profile (portal C-Level): chamadas ao banco e regras puras da tela.
// O token do Google nunca chega aqui: a tela só sabe "conectada ou não". Flag mobipedidos.google_business
// desligada por padrão; com ela desligada as ações de conexão e resposta voltam MP-GOOGLE-503-DISABLED.
import { supabase } from "@/integrations/supabase/client";
import { rawRpc } from "@/integrations/supabase/rpc";

export type GoogleStoreRow = {
  restaurant_id: string;
  name: string;
  slug: string;
  status: GoogleConnectionStatus;
  enabled: boolean;
  last_sync_at: string | null;
  last_sync_status: "ok" | "error" | null;
  last_error_code: string | null;
  unanswered_reviews: number;
};
export type GoogleStores = { flag_enabled: boolean; stores: GoogleStoreRow[] };

export type GoogleConnectionStatus = "disconnected" | "pending" | "connected" | "error";
export type GoogleConnection = {
  status: GoogleConnectionStatus;
  enabled: boolean;
  google_account_name: string | null;
  google_location_name: string | null;
  phone: string | null;
  sync_hours: boolean;
  sync_phone: boolean;
  sync_menu_link: boolean;
  sync_order_link: boolean;
  last_sync_at: string | null;
  last_sync_status: "ok" | "error" | null;
  last_error_code: string | null;
  connected_at: string | null;
};
export type GoogleSpecialDay = {
  day: string;
  closed: boolean;
  opens_at: string | null;
  closes_at: string | null;
  label: string | null;
};
export type GoogleOverview = {
  flag_enabled: boolean;
  store_slug: string;
  connection: GoogleConnection | null;
  reviews: { total: number; unanswered: number; pending_reply: number; average_rating: number };
  special_days: GoogleSpecialDay[];
};
export type GoogleReview = {
  id: string;
  source: "google" | "ifood";
  rating: number;
  reviewer_name: string | null;
  comment: string | null;
  reviewed_at: string;
  reply_text: string | null;
  reply_status: "none" | "pending" | "sent" | "failed";
  replied_at: string | null;
  reply_error_code: string | null;
};
export type GoogleSettings = Partial<
  Pick<
    GoogleConnection,
    | "enabled"
    | "phone"
    | "google_account_name"
    | "google_location_name"
    | "sync_hours"
    | "sync_phone"
    | "sync_menu_link"
    | "sync_order_link"
  >
>;

async function call<T>(name: string, args: Record<string, unknown> = {}): Promise<T> {
  const { data, error } = await rawRpc(name, args);
  if (error) throw new Error(error.message || `eva_mobipedidos_google_failed:${name}`);
  return data as T;
}

export const fetchGoogleStores = () => call<GoogleStores>("eva_mobipedidos_google_stores");
export const fetchGoogleOverview = (restaurantId: string) =>
  call<GoogleOverview>("eva_mobipedidos_google_overview", { p_restaurant_id: restaurantId });
export const fetchGoogleReviews = (restaurantId: string, filter: "all" | "unanswered") =>
  call<GoogleReview[]>("eva_mobipedidos_google_list_reviews", {
    p_restaurant_id: restaurantId,
    p_filter: filter,
    p_limit: 100,
  });
export const updateGoogleSettings = (restaurantId: string, settings: GoogleSettings) =>
  call<GoogleOverview>("eva_mobipedidos_google_update_settings", {
    p_restaurant_id: restaurantId,
    p_settings: settings,
  });
export const disconnectGoogle = (restaurantId: string) =>
  call<GoogleOverview>("eva_mobipedidos_google_disconnect", { p_restaurant_id: restaurantId });
export const setGoogleSpecialDay = (restaurantId: string, day: GoogleSpecialDay) =>
  call<GoogleOverview>("eva_mobipedidos_google_set_special_day", {
    p_restaurant_id: restaurantId,
    p_day: day.day,
    p_closed: day.closed,
    p_opens: day.closed ? null : day.opens_at,
    p_closes: day.closed ? null : day.closes_at,
    p_label: day.label,
  });
export const deleteGoogleSpecialDay = (restaurantId: string, day: string) =>
  call<GoogleOverview>("eva_mobipedidos_google_delete_special_day", {
    p_restaurant_id: restaurantId,
    p_day: day,
  });
export const replyGoogleReview = (reviewId: string, text: string) =>
  call<{ review_id: string; reply_status: string }>("eva_mobipedidos_google_queue_reply", {
    p_review_id: reviewId,
    p_text: text,
  });

/**
 * Pede à Edge a URL de consentimento do Google. O state nasce no servidor, preso ao usuário logado
 * (só dono ou admin da loja consegue). O retorno do Google cai no portal, que chama finishGoogleConnection.
 */
export async function startGoogleConnection(restaurantId: string): Promise<string> {
  const { data, error } = await supabase.functions.invoke("pedidos-google-business", {
    body: { action: "connect_url", restaurant_id: restaurantId },
  });
  if (error || typeof data?.url !== "string") throw new Error("google_business_connect_failed");
  return data.url;
}

/** Conclui a conexão com o code e o state que o Google devolveu à tela. Vale só para o mesmo usuário. */
export async function finishGoogleConnection(code: string, state: string) {
  const { data, error } = await supabase.functions.invoke("pedidos-google-business", {
    body: { action: "callback", code, state },
  });
  if (error) throw new Error("google_business_callback_failed");
  return data as { ok: boolean; location_found: boolean };
}

/** Link de pedido da loja com a origem Google (a mesma regra da sincronização). */
export function googleOrderLink(slug: string): string {
  const params = new URLSearchParams({
    utm_source: "google",
    utm_medium: "organic",
    utm_campaign: "order_with_google",
    utm_content: slug,
  });
  return `https://pedidos.yattatecnologia.com/store/${slug}?${params.toString()}`;
}

/** Feriados nacionais (fixos, Sexta-feira Santa e Corpus Christi) para sugerir ao lojista. */
export function nationalHolidays(year: number): { day: string; label: string }[] {
  const a = year % 19;
  const b = Math.floor(year / 100);
  const c = year % 100;
  const d = Math.floor(b / 4);
  const e = b % 4;
  const f = Math.floor((b + 8) / 25);
  const g = Math.floor((b - f + 1) / 3);
  const h = (19 * a + b - d - g + 15) % 30;
  const i = Math.floor(c / 4);
  const k = c % 4;
  const l = (32 + 2 * e + 2 * i - h - k) % 7;
  const m = Math.floor((a + 11 * h + 22 * l) / 451);
  const month = Math.floor((h + l - 7 * m + 114) / 31);
  const dayOfMonth = ((h + l - 7 * m + 114) % 31) + 1;
  const easter = Date.UTC(year, month - 1, dayOfMonth);
  const shift = (days: number) => new Date(easter + days * 86_400_000).toISOString().slice(0, 10);
  const fixed = (mm: string, dd: string) => `${year}-${mm}-${dd}`;
  return [
    { day: fixed("01", "01"), label: "Confraternização Universal" },
    { day: shift(-2), label: "Sexta-feira Santa" },
    { day: fixed("04", "21"), label: "Tiradentes" },
    { day: fixed("05", "01"), label: "Dia do Trabalho" },
    { day: shift(60), label: "Corpus Christi" },
    { day: fixed("09", "07"), label: "Independência" },
    { day: fixed("10", "12"), label: "Nossa Senhora Aparecida" },
    { day: fixed("11", "02"), label: "Finados" },
    { day: fixed("11", "15"), label: "Proclamação da República" },
    { day: fixed("11", "20"), label: "Consciência Negra" },
    { day: fixed("12", "25"), label: "Natal" },
  ].sort((x, y) => x.day.localeCompare(y.day));
}

export const GOOGLE_STATUS_LABEL: Record<GoogleConnectionStatus, string> = {
  disconnected: "Não conectada",
  pending: "Aguardando local",
  connected: "Conectada",
  error: "Com erro",
};

const ERROR_TEXT: Record<string, string> = {
  invalid_grant: "O acesso foi revogado no Google. Conecte de novo.",
  token_revoked: "O acesso foi revogado no Google. Conecte de novo.",
  token_missing: "Sem acesso guardado. Conecte de novo.",
  google_forbidden: "O Google recusou: o parceiro ainda não foi aprovado ou falta permissão.",
  google_rate_limited: "O Google pediu para tentar mais tarde.",
  google_credentials_missing: "Credenciais do Google ainda não configuradas.",
  location_missing: "Informe o local do Google desta loja.",
};

export function googleErrorText(code: string | null): string {
  if (!code) return "—";
  return ERROR_TEXT[code] ?? "Falha ao falar com o Google. Tente de novo mais tarde.";
}

const ACTION_MESSAGE: Record<string, string> = {
  "MP-GOOGLE-503-DISABLED": "A integração com o Google está desligada.",
  "MP-GOOGLE-400-PAYLOAD": "Confira os dados informados.",
  "MP-GOOGLE-403-FORBIDDEN": "Sem permissão para esta loja.",
  "MP-GOOGLE-409-ALREADY_REPLIED": "Esta avaliação já foi respondida.",
};

export function googleActionMessage(error: unknown): string {
  const text = error instanceof Error ? error.message : "";
  const code = Object.keys(ACTION_MESSAGE).find((key) => text.includes(key));
  return code ? ACTION_MESSAGE[code] : "Não foi possível concluir. Tente de novo.";
}
