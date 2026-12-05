import { readFileSync } from "node:fs";
import { beforeAll, beforeEach, describe, expect, it, vi } from "vitest";
import {
  computeAgentMessageRetryDelayMsForError,
  detectAgentReplyLoop,
  LOOP_GUARD_MAX_REPLIES,
  OPENAI_QUOTA_RETRY_DELAY_MS,
} from "../../supabase/functions/_shared/inbound-worker-utils";
import {
  fetchRedactedLlmPayload,
  LlmTimeoutError,
} from "../../supabase/functions/_shared/clinic-llm-boundary";

const mock = vi.hoisted(() => ({ log: vi.fn() }));
vi.mock("../../supabase/functions/_shared/request-security.ts", () => ({ logEvent: mock.log }));
vi.mock("../../supabase/functions/_shared/campaignReply.ts", () => ({
  resolveCampaignReplyLink: vi.fn(async () => null),
}));

let inbound: typeof import("../../supabase/functions/_shared/inbound.ts");
beforeAll(async () => {
  inbound = await import("../../supabase/functions/_shared/inbound.ts");
});
beforeEach(() => vi.clearAllMocks());

const NOW = Date.parse("2026-10-25T20:00:00Z");
const at = (minutesAgo: number) => new Date(NOW - minutesAgo * 60_000).toISOString();

describe("OpenAI 429: limite por minuto não segura o cliente por 4 horas", () => {
  it("limite por minuto espera 1 minuto e dobra", () => {
    expect(computeAgentMessageRetryDelayMsForError("process_message_openai_rate_limited", 1)).toBe(
      60_000,
    );
    expect(computeAgentMessageRetryDelayMsForError("process_message_openai_rate_limited", 2)).toBe(
      120_000,
    );
    expect(computeAgentMessageRetryDelayMsForError("process_message_openai_rate_limited", 4)).toBe(
      480_000,
    );
  });

  it("falta de crédito continua esperando 4 horas", () => {
    expect(
      computeAgentMessageRetryDelayMsForError("process_message_openai_quota_exhausted", 1),
    ).toBe(OPENAI_QUOTA_RETRY_DELAY_MS);
    expect(OPENAI_QUOTA_RETRY_DELAY_MS).toBe(4 * 60 * 60 * 1_000);
  });

  it("os outros erros mantêm o recuo de antes", () => {
    expect(computeAgentMessageRetryDelayMsForError("process_message_http_error", 1)).toBe(30_000);
    expect(computeAgentMessageRetryDelayMsForError("process_message_provider_rate_limit", 1)).toBe(
      5 * 60_000,
    );
  });

  it("process-message separa insufficient_quota do limite por minuto", () => {
    const source = readFileSync("supabase/functions/process-message/index.ts", "utf8");
    expect(source).toContain('error.providerCode === "insufficient_quota"');
    // O LLM da plataforma (agente "claude") também devolve 429 como limite, não como 500.
    expect(source).toMatch(
      /platform_llm_request_failed[\s\S]{0,200}res\.status === 429[\s\S]{0,120}OpenAiRateLimitError/,
    );
  });
});

describe("timeout da IA", () => {
  it("uma chamada travada vira LlmTimeoutError em vez de prender o job", async () => {
    const hanging = vi.fn(
      (_input: RequestInfo | URL, init?: RequestInit) =>
        new Promise<Response>((_resolve, reject) => {
          init?.signal?.addEventListener("abort", () =>
            reject(new DOMException("timed out", "TimeoutError")),
          );
        }),
    );
    await expect(
      fetchRedactedLlmPayload(
        hanging as unknown as typeof fetch,
        "https://api.openai.com/v1/chat/completions",
        { method: "POST", signal: AbortSignal.timeout(20) },
        { messages: [] },
      ),
    ).rejects.toBeInstanceOf(LlmTimeoutError);
  });

  it("sem sinal do chamador, aplica o limite padrão", async () => {
    const ok = vi.fn(async () => Response.json({ ok: true }));
    await fetchRedactedLlmPayload(ok as unknown as typeof fetch, "https://x.test", {}, {});
    const [, init] = ok.mock.calls[0] as unknown as [string, RequestInit];
    expect(init.signal).toBeInstanceOf(AbortSignal);
  });

  it("process-message responde llm_timeout e o worker tenta de novo", () => {
    const source = readFileSync("supabase/functions/process-message/index.ts", "utf8");
    expect(source).toContain('error_code: "llm_timeout"');
    const utils = readFileSync("supabase/functions/_shared/inbound-worker-utils.ts", "utf8");
    expect(utils).toContain('case "process_message_llm_timeout"');
  });
});

describe("laço com outro robô", () => {
  const ping = (n: number) =>
    Array.from({ length: n }, (_, i) => [
      { role: "user", content: `mensagem ${i}`, created_at: at(29 - i) },
      { role: "assistant", content: `resposta ${i}`, created_at: at(29 - i - 0.1) },
    ]).flat();

  it("pausa com 20 respostas em 30 minutos", () => {
    expect(detectAgentReplyLoop(ping(LOOP_GUARD_MAX_REPLIES), NOW)).toBe("too_many_replies");
  });

  it("uma conversa normal não é laço", () => {
    expect(detectAgentReplyLoop(ping(LOOP_GUARD_MAX_REPLIES - 1), NOW)).toBeNull();
  });

  it("respostas antigas (fora da janela) não contam", () => {
    const old = ping(LOOP_GUARD_MAX_REPLIES).map((m) => ({ ...m, created_at: at(90) }));
    expect(detectAgentReplyLoop(old, NOW)).toBeNull();
  });

  it("a mesma frase 3 vezes, cada uma depois de uma resposta, é robô", () => {
    const bot = "Olá! Obrigado pelo contato. Em breve retornaremos.";
    const rows = [
      { role: "assistant", content: "Oi! Posso ajudar?", created_at: at(5) },
      { role: "user", content: bot, created_at: at(4.9) },
      { role: "assistant", content: "Claro, me conte mais", created_at: at(4.8) },
      { role: "user", content: bot, created_at: at(4.7) },
      { role: "assistant", content: "Fico à disposição", created_at: at(4.6) },
      { role: "user", content: ` ${bot.toUpperCase()} `, created_at: at(4.5) },
    ];
    expect(detectAgentReplyLoop(rows, NOW)).toBe("repeated_inbound");
  });

  it("mensagens picadas iguais sem resposta no meio não são robô", () => {
    const rows = [
      { role: "assistant", content: "Oi! Posso ajudar?", created_at: at(5) },
      { role: "user", content: "oi", created_at: at(4.9) },
      { role: "user", content: "oi", created_at: at(4.8) },
      { role: "user", content: "oi", created_at: at(4.7) },
    ];
    expect(detectAgentReplyLoop(rows, NOW)).toBeNull();
  });

  it("o worker pausa a conversa antes de chamar o LLM", () => {
    const worker = readFileSync("supabase/functions/process-message-worker/index.ts", "utf8");
    const guard = worker.indexOf("detectConversationLoop(supabase, conversation.id)");
    const call = worker.indexOf("/functions/v1/process-message`");
    expect(guard).toBeGreaterThan(0);
    expect(guard).toBeLessThan(call);
    expect(worker).toContain('.update({ agent_paused: true, paused_by: "ai" })');
  });
});

describe("mensagens picadas e fila", () => {
  it("o job antigo cede para a mensagem mais nova mesmo sem a flag de janela", () => {
    const worker = readFileSync("supabase/functions/process-message-worker/index.ts", "utf8");
    const flagBlock = worker.indexOf("if (windowMs !== null) {");
    const flagBlockEnd = worker.indexOf("}\n", worker.indexOf("await sleep(waitMs)"));
    const newer = worker.indexOf("await hasNewerCustomerMessage(");
    expect(flagBlock).toBeGreaterThan(0);
    expect(newer).toBeGreaterThan(flagBlockEnd);
    // Job que já enviou algo nunca é pulado: o process-message recupera o envio.
    expect(worker).toContain('.like("idempotency_key", `agent:${job.id}:%`)');
  });

  it("jobs reservados rodam em paralelo e um erro ainda devolve falha", () => {
    const worker = readFileSync("supabase/functions/process-message-worker/index.ts", "utf8");
    expect(worker).toContain("Promise.allSettled(");
    expect(worker).toContain("if (crashed) throw");
    expect(worker).not.toMatch(/for \(const job of \(jobs \?\? \[\]\) as AgentMessageJob\[\]\)/);
  });
});

describe("mensagem de outro chip da Eva", () => {
  function fakeDb(ownChip: boolean) {
    const rpcs: string[] = [];
    let inserted = false;
    const conversation = {
      id: "conv1",
      empresa_id: "emp1",
      agent_id: "agent1",
      device_id: "chip01",
      instance_name: "chip01",
      contact_number: "5541999990002",
      contact_name: "Chip",
      status: "active",
      agent_paused: false,
      is_waiting_reply: false,
      campaign_id: null,
      blast_contact_id: null,
      archived_at: null,
    };
    const from = (table: string) => {
      let isInsert = false;
      const result = () => {
        if (table === "agents")
          return {
            data: { id: "agent1", user_id: "u1", status: "active", type: "receptive" },
            error: null,
          };
        if (table === "conversations") return { data: conversation, error: null };
        if (table === "devices") return { data: ownChip ? [{ id: "chip02" }] : [], error: null };
        if (table === "messages")
          return isInsert || inserted
            ? { data: { id: "msg1", conversation_id: "conv1" }, error: null }
            : { data: null, error: null };
        return { data: [], error: null };
      };
      const query: Record<string, unknown> = {};
      for (const k of ["eq", "neq", "is", "in", "order", "limit", "range", "select", "gt"])
        query[k] = () => query;
      query.update = () => query;
      query.insert = () => {
        isInsert = true;
        inserted = true;
        return query;
      };
      query.maybeSingle = async () => result();
      query.then = (resolve: (v: unknown) => unknown, reject: (e: unknown) => unknown) =>
        Promise.resolve(result()).then(resolve, reject);
      return query;
    };
    const rpc = vi.fn(async (name: string) => {
      rpcs.push(name);
      if (name === "resolve_inbound_route")
        return {
          data: {
            conversation_id: "conv1",
            agent_id: "agent1",
            route_reason: "conversation",
            routing_conflict: false,
          },
          error: null,
        };
      if (name === "eva_inbound_reply_queue_allowed") return { data: true, error: null };
      if (name === "enqueue_agent_message_job") return { data: "job1", error: null };
      return { data: null, error: null };
    });
    return { from, rpc, rpcs };
  }

  const input = (db: ReturnType<typeof fakeDb>) => ({
    supabase: db,
    device: { id: "chip01" },
    instanceName: "chip01",
    contactNumber: "5541999990002",
    contactName: "Chip",
    content: "Novo lead qualificado",
    externalMessageId: "wamid-own",
    logSource: "uazapi",
  });

  it("fica gravada, mas não vira lead nem resposta de IA", async () => {
    const db = fakeDb(true);
    const result = await inbound.dispatchInboundMessage(input(db));
    expect(result.body).toMatchObject({ ok: true, queued: false, own_chip: true });
    expect(db.rpcs).not.toContain("enqueue_agent_message_job");
    expect(db.rpcs).not.toContain("eva_crm_materialize_lead_for_new_message");
  });

  it("cliente comum segue para a fila como antes", async () => {
    const db = fakeDb(false);
    const result = await inbound.dispatchInboundMessage(input(db));
    expect(result.body).toMatchObject({ ok: true, queued: true, job_id: "job1" });
  });

  it("erro na consulta do chip não bloqueia a resposta", async () => {
    const broken = {
      from: () => {
        throw new Error("indisponível");
      },
    };
    await expect(inbound.isFromOwnEvaChip(broken, "chip01", "5541999990002")).resolves.toBe(false);
  });
});

describe("follow-up da IA respeita o atendente", () => {
  it("relê status e pausa da conversa na hora do envio", () => {
    const source = readFileSync("supabase/functions/followup-engine/index.ts", "utf8");
    expect(source).toContain("contact_number, status, agent_paused, agents(");
    expect(source).toContain('conv.status !== "active"');
    expect(source).toContain("conv.agent_paused === true");
  });
});

describe("recusa no meio de mensagens picadas", () => {
  it("o job de uma recusa não cede para a mensagem seguinte", () => {
    const worker = readFileSync("supabase/functions/process-message-worker/index.ts", "utf8");
    expect(worker).toMatch(/!incomingIsRefusal &&\s*\(await hasNewerCustomerMessage\(/);
  });

  it("process-message encerra pela mensagem do job mesmo que não seja a última", () => {
    const source = readFileSync("supabase/functions/process-message/index.ts", "utf8");
    expect(source).toContain("[lastUserMsg?.content, incomingMessageContent].find(");
    expect(source).toContain('content: disinterestContent ?? "",');
  });
});
