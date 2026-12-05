import { supabase } from "@/integrations/supabase/client";

/** Leitura das avaliações do iFood por loja. O schema de produto só aparece na API quando o dono o expõe. */
export type IfoodReview = {
  id: string;
  channel_code: string;
  rating: number;
  comment: string | null;
  reply_text: string | null;
  reviewed_at: string | null;
  reply_state: string;
  low_rating: boolean;
};

export type IfoodReviewsData = {
  enabled: boolean;
  connected: boolean;
  reviews: IfoodReview[];
};

type PedidosRpc = (
  name: string,
  args: Record<string, unknown>,
) => PromiseLike<{ data: unknown; error: { message?: string } | null }>;

async function call<T>(name: string, args: Record<string, unknown>): Promise<T> {
  const client = supabase as unknown as { schema: (s: string) => { rpc: PedidosRpc } };
  const { data, error } = await client.schema("pedidos").rpc(name, args);
  if (error) throw new Error(error.message || "ifood_reviews_rpc_failed");
  return data as T;
}

export async function fetchIfoodReviews(restaurantId: string): Promise<IfoodReviewsData> {
  const [overview, list] = await Promise.all([
    call<{ connections?: { channel_code: string; status: string }[] }>(
      "mobipedidos_channel_overview",
      { p_restaurant_id: restaurantId },
    ),
    call<{ enabled?: boolean; reviews?: IfoodReview[] }>("mobipedidos_channel_reviews_list", {
      p_restaurant_id: restaurantId,
      p_only_unanswered: false,
      p_limit: 20,
    }),
  ]);
  const connected = (overview.connections ?? []).some(
    (c) => c.channel_code === "ifood" && (c.status === "active" || c.status === "sandbox"),
  );
  return {
    enabled: Boolean(list.enabled),
    connected,
    reviews: (list.reviews ?? []).filter((r) => r.channel_code === "ifood"),
  };
}

/** Responde uma avaliação. A resposta entra na fila de saída; o canal só é chamado pelo motor. */
export async function replyIfoodReview(reviewId: string, text: string) {
  return call<{ review_id: string; reply_state: string }>("mobipedidos_channel_review_reply", {
    p_review_id: reviewId,
    p_text: text,
  });
}
