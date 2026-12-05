import { IfoodReviewsClient, mapIfoodReview } from "./adapters/ifood-reviews.ts";
import { ChannelError } from "./ports.ts";
import {
  type CanonicalReview,
  type ReviewPage,
  type ReviewsAdapter,
  type ReviewSummary,
  runReviews,
} from "./reviews.ts";

function assertEquals<T>(actual: T, expected: T): void {
  if (JSON.stringify(actual) !== JSON.stringify(expected)) {
    throw new Error(`expected ${JSON.stringify(expected)}, received ${JSON.stringify(actual)}`);
  }
}

// Fake do iFood Reviews: páginas fixas, resposta registrada, falha programável.
class FakeReviews implements ReviewsAdapter {
  readonly channelCode = "ifood";
  pages: CanonicalReview[][] = [];
  replies: { merchantId: string; id: string; text: string }[] = [];
  replyFailures: ChannelError[] = [];
  summary: ReviewSummary = { average_rating: 4.5, total_reviews: 3 };

  listReviews(_merchantId: string, page: number): Promise<ReviewPage> {
    const reviews = this.pages[page - 1] ?? [];
    return Promise.resolve({ reviews, nextPage: page < this.pages.length ? page + 1 : undefined });
  }
  fetchSummary(): Promise<ReviewSummary> {
    return Promise.resolve(this.summary);
  }
  replyToReview(merchantId: string, id: string, text: string): Promise<void> {
    const failure = this.replyFailures.shift();
    if (failure) return Promise.reject(failure);
    this.replies.push({ merchantId, id, text });
    return Promise.resolve();
  }
}

// Banco de mentira com a semântica de idempotência da RPC (chave = id da avaliação).
class FakeDb {
  disabled = false;
  stored = new Map<string, number>();
  summaries: unknown[] = [];
  outbox: { outbox_id: string; payload: unknown; done?: string }[] = [];
  calls: string[] = [];

  rpc(fn: string, args: Record<string, unknown>) {
    this.calls.push(fn);
    if (this.disabled)
      return Promise.resolve({ data: null, error: { message: "MP-CHANNEL-503-REVIEWS_DISABLED" } });
    switch (fn) {
      case "mobipedidos_channel_reviews_connections":
        return Promise.resolve({
          data: [{ connection_id: "conn-a", external_merchant_id: "merchant-a" }],
          error: null,
        });
      case "mobipedidos_channel_reviews_upsert": {
        let inserted = 0;
        let low = 0;
        for (const r of args.p_reviews as CanonicalReview[]) {
          if (!this.stored.has(r.external_review_id)) {
            inserted += 1;
            if (r.rating <= 2) low += 1;
          }
          this.stored.set(r.external_review_id, r.rating);
        }
        if (args.p_summary) this.summaries.push(args.p_summary);
        return Promise.resolve({ data: { inserted, updated: 0, low_rating: low }, error: null });
      }
      case "mobipedidos_channel_reviews_claim_replies":
        return Promise.resolve({ data: this.outbox.filter((o) => !o.done), error: null });
      case "mobipedidos_channel_reviews_finish_reply": {
        const row = this.outbox.find((o) => o.outbox_id === args.p_outbox_id)!;
        row.done = args.p_ok ? "delivered" : args.p_retryable ? "retry" : "dead_letter";
        return Promise.resolve({ data: {}, error: null });
      }
      default:
        return Promise.resolve({ data: null, error: null });
    }
  }
}

const review = (id: string, rating: number): CanonicalReview => ({
  external_review_id: id,
  rating,
  comment: `c-${id}`,
});

function setup() {
  const fake = new FakeReviews();
  const db = new FakeDb();
  return { fake, db, deps: { adapters: new Map<string, ReviewsAdapter>([["ifood", fake]]) } };
}

Deno.test("sync é idempotente: repetir a página não duplica", async () => {
  const { fake, db, deps } = setup();
  fake.pages = [[review("r1", 5), review("r2", 1)], [review("r3", 2)]];
  const first = await runReviews(deps, db);
  assertEquals([first.reviewsSeen, first.reviewsNew, first.lowRating], [3, 3, 2]);
  const second = await runReviews(deps, db);
  assertEquals([second.reviewsSeen, second.reviewsNew, second.lowRating], [3, 0, 0]);
  assertEquals(db.stored.size, 3);
  assertEquals(db.summaries.length, 2);
});

Deno.test("flag desligada: nada é buscado no canal", async () => {
  const { fake, db, deps } = setup();
  fake.pages = [[review("r1", 5)]];
  db.disabled = true;
  const report = await runReviews(deps, db);
  assertEquals(report.reviewsSeen, 0);
  assertEquals(db.calls, ["mobipedidos_channel_reviews_connections"]);
});

Deno.test("resposta sai pelo outbox e marca entregue", async () => {
  const { fake, db, deps } = setup();
  db.outbox.push({
    outbox_id: "o1",
    payload: {
      channel: "ifood",
      external_merchant_id: "merchant-a",
      external_review_id: "r1",
      text: "Obrigado!",
    },
  });
  const report = await runReviews(deps, db);
  assertEquals(report.repliesSent, 1);
  assertEquals(fake.replies, [{ merchantId: "merchant-a", id: "r1", text: "Obrigado!" }]);
  assertEquals(db.outbox[0].done, "delivered");
});

Deno.test("falha definitiva da resposta vai para dead letter; transitória volta", async () => {
  const { fake, db, deps } = setup();
  const payload = {
    channel: "ifood",
    external_merchant_id: "m",
    external_review_id: "r1",
    text: "x",
  };
  db.outbox.push({ outbox_id: "o1", payload }, { outbox_id: "o2", payload });
  fake.replyFailures.push(new ChannelError("MP-CHANNEL-409-IFOOD_REVIEWS", false));
  fake.replyFailures.push(new ChannelError("MP-CHANNEL-503-IFOOD_REVIEWS", true));
  const report = await runReviews(deps, db);
  assertEquals(report.repliesFailed, 2);
  assertEquals(
    db.outbox.map((o) => o.done),
    ["dead_letter", "retry"],
  );
});

Deno.test("cliente iFood: caminhos, token e mapeamento", async () => {
  const seen: { url: string; method: string; auth: string | null; body: string | null }[] = [];
  const fetchImpl = ((url: string, init: RequestInit) => {
    seen.push({
      url,
      method: init.method ?? "GET",
      auth: new Headers(init.headers).get("authorization"),
      body: (init.body as string) ?? null,
    });
    if (url.includes("/summary"))
      return Promise.resolve(new Response(JSON.stringify({ averageScore: 4.2, total: 10 })));
    if (url.includes("/answers")) return Promise.resolve(new Response(null, { status: 201 }));
    return Promise.resolve(
      new Response(
        JSON.stringify({
          reviews: [
            {
              id: "a",
              orderId: "o",
              score: 5,
              comment: "bom",
              createdAt: "2026-11-01T10:00:00Z",
              answer: { text: "obrigado" },
            },
            { id: "b", score: 9 },
            { score: 3 },
          ],
        }),
      ),
    );
  }) as unknown as typeof fetch;
  const client = new IfoodReviewsClient({
    baseUrl: "https://fake.ifood.test/review",
    tokens: { getToken: () => Promise.resolve("tok") },
    fetchImpl,
  });
  const page = await client.listReviews("m 1", 1);
  assertEquals(page.reviews.length, 1);
  assertEquals(page.reviews[0].reply_text, "obrigado");
  assertEquals((await client.fetchSummary("m 1")).average_rating, 4.2);
  await client.replyToReview("m 1", "a", "Valeu");
  assertEquals(
    seen[0].url,
    "https://fake.ifood.test/review/merchants/m%201/reviews?page=1&pageSize=50",
  );
  assertEquals(seen[0].auth, "Bearer tok");
  assertEquals(seen[2].method, "POST");
  assertEquals(seen[2].body, JSON.stringify({ text: "Valeu" }));
  assertEquals(mapIfoodReview({ id: "x", score: 0 }), null);
});

Deno.test("cliente iFood: 401 e 429 são transitórios; 403 não", async () => {
  const make = (status: number) =>
    new IfoodReviewsClient({
      baseUrl: "https://fake.ifood.test",
      tokens: { getToken: () => Promise.resolve("t") },
      fetchImpl: (() => Promise.resolve(new Response("", { status }))) as unknown as typeof fetch,
    });
  const retryable = async (status: number) => {
    try {
      await make(status).fetchSummary("m");
    } catch (e) {
      return (e as ChannelError).retryable;
    }
    return null;
  };
  assertEquals(
    [await retryable(401), await retryable(429), await retryable(403)],
    [true, true, false],
  );
});
