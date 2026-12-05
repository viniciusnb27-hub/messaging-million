// Cliente da iFood Review API (guia: developer.ifood.com.br/en-US/docs/guides/review/v1).
//
// NÃO PROVADO contra o iFood real: a documentação oficial responde 403 anti-bot para
// agentes e não há credencial. Os caminhos abaixo vêm do pedido do dono:
//   GET  /merchants/{merchantId}/reviews
//   GET  /merchants/{merchantId}/summary
//   POST /merchants/{merchantId}/reviews/{reviewId}/answers   (corpo {text})
// Nomes de campo da resposta (id, orderId, score, comment, createdAt, customerName,
// answer) e a base da URL precisam ser conferidos na homologação; o mapeamento tolera
// variações óbvias e descarta o que não tem id ou nota.
//
// Token: nenhum fluxo de auth novo. O ChannelTokenProvider é o mesmo token iFood que o
// adaptador de pedidos usará (secret da edge ou Vault; nunca tabela). Enquanto
// adapters/ifood.ts estiver parado, index.ts não registra este cliente.
import { ChannelError } from "../ports.ts";
import type { CanonicalReview, ReviewPage, ReviewsAdapter, ReviewSummary } from "../reviews.ts";

export type ChannelTokenProvider = { getToken: () => Promise<string> };

export type IfoodReviewsOptions = {
  baseUrl: string;
  tokens: ChannelTokenProvider;
  pageSize?: number;
  fetchImpl?: typeof fetch;
};

type Json = Record<string, unknown>;

function str(value: unknown): string | undefined {
  return typeof value === "string" && value.length > 0 ? value : undefined;
}

export function mapIfoodReview(raw: Json): CanonicalReview | null {
  const id = str(raw.id) ?? str(raw.reviewId);
  const rating = Number(raw.score ?? raw.rating);
  if (!id || !Number.isFinite(rating)) return null;
  const rounded = Math.round(rating);
  if (rounded < 1 || rounded > 5) return null;
  const answer = (raw.answer ?? raw.reply) as Json | string | undefined;
  const replyText = typeof answer === "string" ? answer : str(answer?.text);
  return {
    external_review_id: id,
    external_order_id: str(raw.orderId),
    rating: rounded,
    comment: str(raw.comment),
    reviewer_name: str(raw.customerName),
    reviewed_at: str(raw.createdAt),
    reply_text: replyText,
    replied_at: typeof answer === "object" && answer ? str(answer.createdAt) : undefined,
  };
}

export class IfoodReviewsClient implements ReviewsAdapter {
  readonly channelCode = "ifood";
  private readonly pageSize: number;
  private readonly doFetch: typeof fetch;

  constructor(private readonly options: IfoodReviewsOptions) {
    this.pageSize = options.pageSize ?? 50;
    this.doFetch = options.fetchImpl ?? fetch;
  }

  private async request(method: string, path: string, body?: Json): Promise<Json | Json[] | null> {
    const token = await this.options.tokens.getToken();
    const response = await this.doFetch(`${this.options.baseUrl}${path}`, {
      method,
      headers: {
        authorization: `Bearer ${token}`,
        ...(body ? { "content-type": "application/json" } : {}),
      },
      body: body ? JSON.stringify(body) : undefined,
    });
    if (!response.ok) {
      // 401 (token expirado), 429 e 5xx voltam depois; o resto é revisão humana.
      const retryable =
        response.status === 401 || response.status === 429 || response.status >= 500;
      throw new ChannelError(
        `MP-CHANNEL-${response.status}-IFOOD_REVIEWS`,
        retryable,
        response.status === 404,
      );
    }
    const text = await response.text();
    return text ? (JSON.parse(text) as Json | Json[]) : null;
  }

  async listReviews(merchantId: string, page: number): Promise<ReviewPage> {
    const path = `/merchants/${encodeURIComponent(merchantId)}/reviews?page=${page}&pageSize=${this.pageSize}`;
    const body = await this.request("GET", path);
    const rows = (Array.isArray(body) ? body : ((body as Json | null)?.reviews as Json[])) ?? [];
    const reviews = rows.map(mapIfoodReview).filter((r): r is CanonicalReview => r !== null);
    return { reviews, nextPage: rows.length >= this.pageSize ? page + 1 : undefined };
  }

  async fetchSummary(merchantId: string): Promise<ReviewSummary> {
    const body = (await this.request(
      "GET",
      `/merchants/${encodeURIComponent(merchantId)}/summary`,
    )) as Json | null;
    const average = Number(body?.averageScore ?? body?.average);
    const total = Number(body?.total ?? body?.totalReviews ?? 0);
    return {
      average_rating: Number.isFinite(average) ? average : null,
      total_reviews: Number.isFinite(total) && total >= 0 ? Math.trunc(total) : 0,
    };
  }

  async replyToReview(merchantId: string, externalReviewId: string, text: string): Promise<void> {
    await this.request(
      "POST",
      `/merchants/${encodeURIComponent(merchantId)}/reviews/${encodeURIComponent(externalReviewId)}/answers`,
      { text },
    );
  }
}
