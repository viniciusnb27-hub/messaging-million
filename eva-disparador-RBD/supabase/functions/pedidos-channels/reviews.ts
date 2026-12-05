// Avaliações dos canais: porta canônica e motor de sync/resposta.
// Nenhum campo de iFood aqui; o adaptador traduz (adapters/ifood-reviews.ts).
// Desligado por a flag V11 eva.integration_mobipedidos_ifood_reviews: as RPCs recusam com
// MP-CHANNEL-503-REVIEWS_DISABLED e o motor trata isso como "nada a fazer".
import { ChannelError } from "./ports.ts";

export type CanonicalReview = {
  external_review_id: string;
  external_order_id?: string;
  rating: number;
  comment?: string;
  reviewer_name?: string;
  reviewed_at?: string;
  reply_text?: string;
  replied_at?: string;
};

export type ReviewSummary = { average_rating: number | null; total_reviews: number };

export type ReviewPage = { reviews: CanonicalReview[]; nextPage?: number };

export interface ReviewsAdapter {
  readonly channelCode: string;
  listReviews(merchantId: string, page: number): Promise<ReviewPage>;
  fetchSummary(merchantId: string): Promise<ReviewSummary>;
  /** Só avaliação ainda sem resposta publicada. Falha definitiva: ChannelError(retryable=false). */
  replyToReview(merchantId: string, externalReviewId: string, text: string): Promise<void>;
}

type RpcResult = { data: unknown; error: { message?: string } | null };
type Rpc = { rpc: (fn: string, args: Record<string, unknown>) => PromiseLike<RpcResult> };

export type ReviewsReport = {
  reviewsSeen: number;
  reviewsNew: number;
  lowRating: number;
  repliesSent: number;
  repliesFailed: number;
};

export type ReviewsDeps = {
  adapters: Map<string, ReviewsAdapter>;
  log?: (event: Record<string, unknown>) => void;
};

const MAX_PAGES = 3;
const DISABLED = new Set(["MP-CHANNEL-503-DISABLED", "MP-CHANNEL-503-REVIEWS_DISABLED"]);

async function call<T>(client: Rpc, fn: string, args: Record<string, unknown>): Promise<T> {
  const { data, error } = await client.rpc(fn, args);
  if (error) throw new Error(error.message ?? "MP-CHANNEL-500-RPC");
  return data as T;
}

function codeOf(error: unknown): string {
  const message = error instanceof Error ? error.message : "";
  return /^MP-[A-Z]+-[0-9]{3}-[A-Z_]+$/.test(message) ? message : "MP-CHANNEL-500-UNEXPECTED";
}

type ReviewConnection = { connection_id: string; external_merchant_id: string };
type ClaimedReply = {
  outbox_id: string;
  payload: {
    channel: string;
    external_merchant_id: string;
    external_review_id: string;
    text: string;
  };
};

async function syncConnection(
  deps: ReviewsDeps,
  client: Rpc,
  adapter: ReviewsAdapter,
  connection: ReviewConnection,
  report: ReviewsReport,
): Promise<void> {
  const collected: CanonicalReview[] = [];
  let page: number | undefined = 1;
  for (let i = 0; i < MAX_PAGES && page !== undefined; i += 1) {
    const result = await adapter.listReviews(connection.external_merchant_id, page);
    collected.push(...result.reviews);
    page = result.nextPage;
  }
  const summary = await adapter.fetchSummary(connection.external_merchant_id);
  // Lotes de 200 no máximo, o limite da RPC.
  for (let start = 0; start < Math.max(collected.length, 1); start += 200) {
    const result = await call<{ inserted: number; low_rating: number }>(
      client,
      "mobipedidos_channel_reviews_upsert",
      {
        p_connection_id: connection.connection_id,
        p_reviews: collected.slice(start, start + 200),
        p_summary: start === 0 ? summary : null,
      },
    );
    report.reviewsNew += result.inserted;
    report.lowRating += result.low_rating;
  }
  report.reviewsSeen += collected.length;
  deps.log?.({ event: "reviews_synced", channel: adapter.channelCode, count: collected.length });
}

async function drainReplies(deps: ReviewsDeps, client: Rpc, report: ReviewsReport): Promise<void> {
  const commands = await call<ClaimedReply[]>(client, "mobipedidos_channel_reviews_claim_replies", {
    p_limit: 20,
    p_lease_seconds: 60,
  });
  for (const { outbox_id, payload } of commands) {
    const adapter = deps.adapters.get(payload.channel);
    try {
      if (!adapter) throw new ChannelError("MP-CHANNEL-503-ADAPTER", true);
      await adapter.replyToReview(
        payload.external_merchant_id,
        payload.external_review_id,
        payload.text,
      );
      await call(client, "mobipedidos_channel_reviews_finish_reply", {
        p_outbox_id: outbox_id,
        p_ok: true,
      });
      report.repliesSent += 1;
    } catch (error) {
      report.repliesFailed += 1;
      await call(client, "mobipedidos_channel_reviews_finish_reply", {
        p_outbox_id: outbox_id,
        p_ok: false,
        p_retryable: error instanceof ChannelError ? error.retryable : true,
        p_error: codeOf(error),
      });
    }
  }
}

/** Sync e respostas. Falha de uma loja não derruba as outras nem o tick de pedidos. */
export async function runReviews(deps: ReviewsDeps, client: Rpc): Promise<ReviewsReport> {
  const report: ReviewsReport = {
    reviewsSeen: 0,
    reviewsNew: 0,
    lowRating: 0,
    repliesSent: 0,
    repliesFailed: 0,
  };
  try {
    for (const adapter of deps.adapters.values()) {
      const list = await call<ReviewConnection[]>(
        client,
        "mobipedidos_channel_reviews_connections",
        {
          p_channel_code: adapter.channelCode,
        },
      );
      for (const connection of list) {
        try {
          await syncConnection(deps, client, adapter, connection, report);
        } catch (error) {
          deps.log?.({
            event: "reviews_sync_failed",
            channel: adapter.channelCode,
            code: codeOf(error),
          });
        }
      }
    }
    await drainReplies(deps, client, report);
  } catch (error) {
    const code = codeOf(error);
    if (!DISABLED.has(code)) deps.log?.({ event: "reviews_failed", code });
  }
  return report;
}
