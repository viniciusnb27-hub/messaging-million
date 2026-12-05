import { readFileSync } from "node:fs";
import { describe, expect, it, vi } from "vitest";

vi.mock("../../supabase/functions/_shared/request-security.ts", () => ({
  logEvent: vi.fn(),
}));
import {
  buildSummaryRequest,
  burstWaitMs,
  burstWindowMs,
  cacheFriendlyMessages,
  classifyTrivialMessage,
  extractUsage,
  memoryRecentCount,
  messagesAfterSummary,
  parseEconomyContext,
  promptCacheKey,
  shortReplyMaxTokens,
  shouldRefreshSummary,
  splitHistoryForMemory,
  tokenCapExceeded,
} from "../../supabase/functions/_shared/llm-economy.ts";
import {
  loadLlmEconomyContext,
  recordLlmUsage,
  refreshConversationMemory,
} from "../../supabase/functions/_shared/llm-economy-store.ts";

const off = parseEconomyContext({ flags: {}, conversationTokensToday: 0, memory: null });

describe("Frente 2: flags desligadas mantêm o comportamento antigo", () => {
  it("sem flag nenhuma economia vale", () => {
    expect(burstWindowMs(off.flags)).toBeNull();
    expect(memoryRecentCount(off.flags)).toBeNull();
    expect(shortReplyMaxTokens(off.flags, false)).toBeNull();
    expect(tokenCapExceeded(off)).toBe(false);
    expect(shouldRefreshSummary(off.flags, null, [{ role: "user", content: "oi" }])).toBe(false);
  });

  it("um contexto inválido vira o contexto vazio", () => {
    expect(parseEconomyContext(null).flags).toEqual({});
    expect(parseEconomyContext({ flags: { medicao: true } }).flags).toEqual({});
  });
});

describe("juntar mensagens picadas", () => {
  it("limita a janela entre 1 e 5 segundos", () => {
    expect(burstWindowMs({ juntarMensagens: {} })).toBe(4000);
    expect(burstWindowMs({ juntarMensagens: { window_ms: 60_000 } })).toBe(5000);
    expect(burstWindowMs({ juntarMensagens: { window_ms: 10 } })).toBe(3000);
  });

  it("espera só o que falta da janela", () => {
    const created = "2026-10-25T12:00:00.000Z";
    const t = Date.parse(created);
    expect(burstWaitMs(created, t + 1000, 4000)).toBe(3000);
    expect(burstWaitMs(created, t + 9000, 4000)).toBe(0);
    expect(burstWaitMs(null, t, 4000)).toBe(0);
  });
});

describe("resposta por regra", () => {
  const closing = "Prontinho, o link foi enviado.";
  it("reconhece agradecimento, ok e emoji", () => {
    expect(classifyTrivialMessage("Obrigada!!", closing)).toBe("thanks");
    expect(classifyTrivialMessage("muito obrigado mesmo", closing)).toBe("thanks");
    expect(classifyTrivialMessage("🙏", closing)).toBe("thanks");
    expect(classifyTrivialMessage("ok", closing)).toBe("ack");
    expect(classifyTrivialMessage("Tá bom", closing)).toBe("ack");
    expect(classifyTrivialMessage("👍👍", closing)).toBe("ack");
  });

  it("um ok depois de uma pergunta vai para o LLM (pode ser um sim)", () => {
    expect(classifyTrivialMessage("ok", "Posso te mandar o link do plano?")).toBeNull();
    expect(classifyTrivialMessage("obrigado", "Quer saber o preço?")).toBeNull();
  });

  it("não engole mensagem com conteúdo nem a primeira mensagem", () => {
    expect(classifyTrivialMessage("ok, quanto custa para 3 pessoas", closing)).toBeNull();
    expect(classifyTrivialMessage("obrigado, mas quero cancelar", closing)).toBeNull();
    expect(classifyTrivialMessage("ok", null)).toBeNull();
  });
});

describe("memória resumida", () => {
  const msgs = Array.from({ length: 12 }, (_, i) => ({
    role: i % 2 ? "assistant" : "user",
    content: `m${i}`,
    created_at: new Date(Date.UTC(2026, 9, 25, 12, i)).toISOString(),
  }));

  it("mantém as N mais recentes e resume o resto", () => {
    const { older, recent } = splitHistoryForMemory(msgs, 8);
    expect(older.map((m) => m.content)).toEqual(["m0", "m1", "m2", "m3"]);
    expect(recent).toHaveLength(8);
    expect(splitHistoryForMemory(msgs.slice(0, 5), 8).older).toEqual([]);
    expect(memoryRecentCount({ memoriaResumida: { recent_messages: 100 } })).toBe(20);
  });

  it("só resume de novo depois de summarize_every mensagens novas", () => {
    const memory = {
      summary: "resumo",
      summarizedUntil: msgs[1].created_at,
      summarizedMessages: 2,
    };
    const pending = messagesAfterSummary(msgs.slice(0, 4), memory);
    expect(pending.map((m) => m.content)).toEqual(["m2", "m3"]);
    const flags = { memoriaResumida: { summarize_every: 3 } };
    expect(shouldRefreshSummary(flags, memory, pending)).toBe(false);
    expect(shouldRefreshSummary(flags, null, pending)).toBe(true);
  });

  it("o pedido de resumo proíbe dados sensíveis e leva o resumo anterior", () => {
    const req = buildSummaryRequest("anterior", [{ role: "user", content: "quero o plano" }]);
    expect(req[0].content).toContain("Não inclua CPF");
    expect(req[1].content).toContain("Resumo anterior:\nanterior");
    expect(req[1].content).toContain("Cliente: quero o plano");
  });
});

describe("teto, respostas curtas e cache", () => {
  it("teto aciona resposta curta mesmo sem a flag de respostas curtas", () => {
    const ctx = parseEconomyContext({
      flags: { tetoTokens: { max_tokens_per_conversation_day: 1000 } },
      conversationTokensToday: 1500,
    });
    expect(tokenCapExceeded(ctx)).toBe(true);
    expect(shortReplyMaxTokens(ctx.flags, true)).toBe(220);
    expect(shortReplyMaxTokens({ respostasCurtas: { max_output_tokens: 150 } }, false)).toBe(150);
  });

  it("prefixo fixo primeiro e parte variável depois do histórico", () => {
    const m = cacheFriendlyMessages(
      "FIXO",
      "\n\nDATA E HORA",
      [{ role: "user", content: "oi" }],
      "r",
    );
    expect(m.map((x) => x.role)).toEqual(["system", "system", "user", "system"]);
    expect(m[0].content).toBe("FIXO");
    expect(m[3].content).toBe("DATA E HORA");
  });

  it("chave de cache estável por agente e sem o id em claro", async () => {
    const a = await promptCacheKey("agent-1");
    expect(a).toBe(await promptCacheKey("agent-1"));
    expect(a).not.toContain("agent-1");
    expect(a).not.toBe(await promptCacheKey("agent-2"));
  });

  it("lê usage da OpenAI e da DeepSeek", () => {
    expect(
      extractUsage({
        usage: {
          prompt_tokens: 1200,
          completion_tokens: 80,
          prompt_tokens_details: { cached_tokens: 1024 },
        },
      }),
    ).toEqual({ inputTokens: 1200, cachedInputTokens: 1024, outputTokens: 80 });
    expect(
      extractUsage({
        usage: { prompt_tokens: 10, completion_tokens: 5, prompt_cache_hit_tokens: 4 },
      }),
    ).toEqual({ inputTokens: 10, cachedInputTokens: 4, outputTokens: 5 });
    expect(extractUsage({})).toEqual({ inputTokens: 0, cachedInputTokens: 0, outputTokens: 0 });
  });
});

describe("store fail-open", () => {
  it("erro na RPC de contexto volta ao contexto vazio", async () => {
    const supabase = {
      rpc: vi.fn().mockResolvedValue({ data: null, error: { code: "PGRST202" } }),
    };
    expect((await loadLlmEconomyContext(supabase, "e", "c")).flags).toEqual({});
    expect(await loadLlmEconomyContext(supabase, null, "c")).toMatchObject({ flags: {} });
    expect(supabase.rpc).toHaveBeenCalledTimes(1);
  });

  it("sem eva.llm_medicao não grava nada", async () => {
    const supabase = { rpc: vi.fn() };
    await recordLlmUsage(supabase, off, {
      empresaId: "e",
      conversationId: "c",
      purpose: "reply",
      outcome: "ok",
    });
    expect(supabase.rpc).not.toHaveBeenCalled();
  });

  it("sem chave da plataforma não resume", async () => {
    const supabase = { rpc: vi.fn() };
    const fetcher = vi.fn();
    const summary = await refreshConversationMemory(
      supabase,
      off,
      {
        empresaId: "e",
        conversationId: "c",
        previousSummary: null,
        pending: [{ role: "user", content: "oi", created_at: "2026-10-25T12:00:00Z" }],
      },
      fetcher as unknown as typeof fetch,
    );
    expect(summary).toBeNull();
    expect(fetcher).not.toHaveBeenCalled();
  });
});

describe("process-message e worker: economias só atrás das flags", () => {
  const pm = readFileSync("supabase/functions/process-message/index.ts", "utf8");
  const worker = readFileSync("supabase/functions/process-message-worker/index.ts", "utf8");

  it("o contexto de economia só é lido no caminho de job (WhatsApp real)", () => {
    expect(pm).toContain(
      "const economy = jobId\n      ? await loadLlmEconomyContext(supabase, empresa_id, conversation_id)\n      : EMPTY_ECONOMY_CONTEXT;",
    );
  });

  it("cada economia é condicionada à sua flag", () => {
    expect(pm).toContain("if (economy.flags.respostaRegra && !incomingWasAudio)");
    expect(pm).toContain("const promptCacheEnabled = !!economy.flags.promptCache;");
    expect(pm).toContain("const recentCount = memoryRecentCount(economy.flags);");
    expect(worker).toContain("const windowMs = burstWindowMs(economy.flags);");
    expect(worker).toContain("if (windowMs !== null) {");
  });

  it("o prefixo estável é capturado antes da data/hora", () => {
    expect(pm.indexOf("const stablePromptPrefix = systemPrompt;")).toBeLessThan(
      pm.indexOf("DATA E HORA ATUAL (America/Sao_Paulo)"),
    );
  });
});
