import { readFileSync } from "node:fs";
import { describe, expect, it, vi } from "vitest";

vi.mock("../../supabase/functions/_shared/request-security.ts", () => ({
  logEvent: () => undefined,
}));

import {
  applyGuards,
  maskContactData,
  buildProfileMessages,
  inferLeadProfile,
  parseProfileContext,
  parseProfileResponse,
  skipReason,
  toDbPatch,
  type ProfileContext,
} from "../../supabase/functions/_shared/lead-live-profile.ts";
import { runLeadProfileWorker } from "../../supabase/functions/_shared/lead-live-profile-worker.ts";

const PLANS = ["MobiMedical Individual", "MobiMedical Família"];

const rawContext = (over: Record<string, unknown> = {}) => ({
  enabled: true,
  queue_id: 7,
  lead_id: "lead-1",
  empresa_id: "emp-1",
  conversation_id: "conv-1",
  optout: false,
  stage: { name: "Proposta enviada", funnel_key: "PROPOSTA" },
  profile: { segment: "individual", origin: "instagram" },
  messages: [
    { role: "assistant", content: "O plano individual custa R$ 49,90. Quer que eu mande o link?" },
    { role: "user", content: "Quero sim, como pago? Pode ser pix?" },
  ],
  plans: [
    { name: "MobiMedical Individual", amount_cents: 4990, interval: "monthly" },
    { name: "MobiMedical Família", amount_cents: 7500, interval: "monthly" },
  ],
  ...over,
});

const ctxOf = (over: Record<string, unknown> = {}) =>
  parseProfileContext(rawContext(over)) as ProfileContext;

const good = (over: Record<string, unknown> = {}) =>
  JSON.stringify({
    temperatura: "quente",
    intencao: "comprar",
    objecao: "nenhuma",
    plano_sugerido: "MobiMedical Individual",
    melhor_horario: null,
    proxima_acao: "enviar_link_pagamento",
    confianca: 0.9,
    ...over,
  });

const llmReply = (content: string, tokens = { prompt_tokens: 300, completion_tokens: 60 }) =>
  new Response(JSON.stringify({ choices: [{ message: { content } }], usage: tokens }), {
    status: 200,
  });

describe("perfil vivo do lead: contexto e custo zero", () => {
  it("contexto com flag desligada ou malformado vira null (sem chamada)", () => {
    expect(parseProfileContext({ enabled: false })).toBeNull();
    expect(parseProfileContext(null)).toBeNull();
    expect(parseProfileContext(rawContext({ lead_id: null }))).toBeNull();
    expect(ctxOf().stage.funnelKey).toBe("PROPOSTA");
  });

  it("não chama IA para opt-out, só agradecimento/ok ou sem fala do cliente", () => {
    expect(skipReason(ctxOf({ optout: true }))).toBe("optout");
    expect(
      skipReason(
        ctxOf({
          messages: [
            { role: "assistant", content: "Segue o link." },
            { role: "user", content: "Obrigado!" },
          ],
        }),
      ),
    ).toBe("trivial");
    expect(skipReason(ctxOf({ messages: [{ role: "assistant", content: "Olá!" }] }))).toBe(
      "no_customer_message",
    );
    expect(skipReason(ctxOf())).toBeNull();
  });

  it("um 'ok' depois de pergunta da Eva vai para a IA (é um sim)", () => {
    expect(
      skipReason(
        ctxOf({
          messages: [
            { role: "assistant", content: "Posso mandar o link?" },
            { role: "user", content: "ok" },
          ],
        }),
      ),
    ).toBeNull();
  });

  it("o prompt leva planos do banco, etapa e a conversa, e tira CPF", () => {
    const msgs = buildProfileMessages(
      ctxOf({
        messages: [{ role: "user", content: "meu cpf é 123.456.789-09, quero o plano" }],
      }),
      new Date("2026-10-29T12:00:00Z"),
    );
    const text = msgs.map((m) => m.content).join("\n");
    expect(text).toContain("MobiMedical Individual (R$ 49,90)");
    expect(text).toContain("etapa: Proposta enviada");
    expect(text).not.toContain("123.456.789-09");
  });
});

describe("perfil vivo do lead: LGPD", () => {
  it("mascara telefone e e-mail, mantém preço e texto", () => {
    const out = maskContactData(
      "me liga (41) 99876-5432 ou 41998765432 ou +55 41 99876-5432, email joao.silva@gmail.com; plano R$ 49,90",
    );
    expect(out).not.toMatch(/\d{4}[\s.-]?\d{4}/);
    expect(out).not.toContain("@");
    expect(out).toContain("R$ 49,90");
  });

  it("o prompt não leva telefone nem e-mail do cliente", () => {
    const text = buildProfileMessages(
      ctxOf({ messages: [{ role: "user", content: "pix pro 11 91234-5678 ou ana@x.com.br" }] }),
    )
      .map((m) => m.content)
      .join(" ");
    expect(text).not.toContain("91234-5678");
    expect(text).not.toContain("ana@x.com.br");
  });
});

describe("perfil vivo do lead: validação da resposta", () => {
  it("aceita JSON válido (também em cerca de código)", () => {
    expect(parseProfileResponse(good(), PLANS)?.temperatura).toBe("quente");
    expect(parseProfileResponse("```json\n" + good() + "\n```", PLANS)?.intencao).toBe("comprar");
  });

  it("rejeita valor fora das listas e texto solto", () => {
    expect(parseProfileResponse(good({ temperatura: "fervendo" }), PLANS)).toBeNull();
    expect(parseProfileResponse(good({ intencao: "hackear" }), PLANS)).toBeNull();
    expect(parseProfileResponse(good({ proxima_acao: "dar_desconto" }), PLANS)).toBeNull();
    expect(parseProfileResponse("quente, quer comprar", PLANS)).toBeNull();
  });

  it("plano inventado vira null; plano da lista passa", () => {
    expect(
      parseProfileResponse(good({ plano_sugerido: "Plano Ouro" }), PLANS)?.plano_sugerido,
    ).toBeNull();
    expect(
      parseProfileResponse(good({ plano_sugerido: "mobimedical família" }), PLANS)?.plano_sugerido,
    ).toBe("MobiMedical Família");
  });

  it("pente fino: cancelar nunca é lead quente e vai para vendedor", () => {
    const p = applyGuards(
      parseProfileResponse(good({ intencao: "cancelar", proxima_acao: "tratar_objecao" }), PLANS)!,
      ctxOf(),
    );
    expect(p.temperatura).toBe("morna");
    expect(p.proxima_acao).toBe("chamar_vendedor");
  });

  it("pente fino: não manda link de pagamento antes da proposta", () => {
    const p = applyGuards(
      parseProfileResponse(good(), PLANS)!,
      ctxOf({ stage: { name: "Em contato", funnel_key: "EM_CONTATO" } }),
    );
    expect(p.proxima_acao).toBe("explicar_planos");
  });

  it("patch do banco: prioridade, horário preservado e needs_human só liga", () => {
    const hot = toDbPatch(parseProfileResponse(good(), PLANS)!, ctxOf());
    expect(hot).toMatchObject({
      temperature: "quente",
      intent: "comprar",
      objection: null,
      suggested_plan: "MobiMedical Individual",
      next_action: "Mandar o link de pagamento",
      priority: 95,
    });
    expect(hot).not.toHaveProperty("best_time");
    expect(hot).not.toHaveProperty("needs_human");
    const human = toDbPatch(
      applyGuards(
        parseProfileResponse(good({ intencao: "reclamar", melhor_horario: "tarde" }), PLANS)!,
        ctxOf(),
      ),
      ctxOf(),
    );
    expect(human).toMatchObject({
      needs_human: true,
      queue_reason: "Cliente reclamou",
      best_time: "tarde",
    });
  });
});

describe("perfil vivo do lead: modelo barato primeiro, sobe só se preciso", () => {
  it("resposta boa do modelo barato: 1 chamada, sem escalar", async () => {
    const models: string[] = [];
    const fetcher = vi.fn(async (_u: unknown, init?: RequestInit) => {
      models.push(JSON.parse(String(init?.body)).model);
      return llmReply(good());
    });
    const r = await inferLeadProfile(ctxOf(), {
      apiKey: "k",
      fetcher: fetcher as unknown as typeof fetch,
      economyModel: "barato",
      escalationModel: "caro",
    });
    expect(r?.escalated).toBe(false);
    expect(models).toEqual(["barato"]);
    expect(r?.usage.inputTokens).toBe(300);
  });

  it("resposta inválida ou incerta sobe UMA vez e soma o uso", async () => {
    const models: string[] = [];
    const answers = ["lixo não-json", good({ confianca: 0.8 })];
    const fetcher = vi.fn(async (_u: unknown, init?: RequestInit) => {
      models.push(JSON.parse(String(init?.body)).model);
      return llmReply(answers.shift()!);
    });
    const r = await inferLeadProfile(ctxOf(), {
      apiKey: "k",
      fetcher: fetcher as unknown as typeof fetch,
      economyModel: "barato",
      escalationModel: "caro",
    });
    expect(models).toEqual(["barato", "caro"]);
    expect(r?.escalated).toBe(true);
    expect(r?.model).toBe("caro");
    expect(r?.usage.inputTokens).toBe(600);
  });

  it("incerta no barato e o caro falha: fica com a resposta barata", async () => {
    const answers = [llmReply(good({ confianca: 0.2 })), new Response("{}", { status: 500 })];
    const fetcher = vi.fn(async () => answers.shift()!);
    const r = await inferLeadProfile(ctxOf(), {
      apiKey: "k",
      fetcher: fetcher as unknown as typeof fetch,
      economyModel: "barato",
      escalationModel: "caro",
    });
    expect(r?.escalated).toBe(false);
    expect(r?.profile.temperatura).toBe("quente");
  });

  it("nenhum modelo dá resposta válida: null", async () => {
    const fetcher = vi.fn(async () => llmReply("nada"));
    expect(
      await inferLeadProfile(ctxOf(), {
        apiKey: "k",
        fetcher: fetcher as unknown as typeof fetch,
        economyModel: "barato",
        escalationModel: "caro",
      }),
    ).toBeNull();
  });
});

function fakeService(
  contexts: Record<number, unknown>,
  claimRows: Array<{ queue_id: number; lead_id: string }>,
) {
  const calls: Array<{ name: string; p: Record<string, unknown> }> = [];
  return {
    calls,
    rpc: async (name: string, p: Record<string, unknown>) => {
      calls.push({ name, p });
      if (name === "eva_lead_profile_ai_claim") return { data: claimRows, error: null };
      if (name === "eva_lead_profile_ai_context")
        return { data: contexts[p.p_queue_id as number], error: null };
      return { data: { externalEffects: false }, error: null };
    },
  };
}

describe("perfil vivo do lead: worker", () => {
  it("sem chave não reivindica a fila nem chama nada", async () => {
    const service = fakeService({}, []);
    const receipt = await runLeadProfileWorker(service, null);
    expect(receipt.claimed).toBe(0);
    expect(service.calls).toHaveLength(0);
  });

  it("flag desligada: fila vazia, nenhuma chamada de IA", async () => {
    const fetcher = vi.fn();
    const service = fakeService({}, []);
    const receipt = await runLeadProfileWorker(service, {
      apiKey: "k",
      fetcher: fetcher as unknown as typeof fetch,
    });
    expect(receipt.aiCalls).toBe(0);
    expect(fetcher).not.toHaveBeenCalled();
  });

  it("grava o perfil, pula o trivial/opt-out sem custo e registra o uso", async () => {
    const fetcher = vi.fn(async () => llmReply(good()));
    const service = fakeService(
      {
        1: rawContext(),
        2: rawContext({ queue_id: 2, optout: true }),
        3: rawContext({
          queue_id: 3,
          messages: [
            { role: "assistant", content: "Segue o link." },
            { role: "user", content: "valeu" },
          ],
        }),
        4: { enabled: false },
      },
      [1, 2, 3, 4].map((id) => ({ queue_id: id, lead_id: "lead-1" })),
    );
    const receipt = await runLeadProfileWorker(service, {
      apiKey: "k",
      fetcher: fetcher as unknown as typeof fetch,
    });
    expect(receipt).toMatchObject({
      claimed: 4,
      aiCalls: 1,
      updated: 1,
      skipped: 3,
      messagesSent: 0,
    });
    expect(fetcher).toHaveBeenCalledTimes(1);
    const applies = service.calls.filter((c) => c.name === "eva_lead_profile_ai_apply");
    expect(applies.map((c) => c.p.p_skip_reason ?? (c.p.p_patch ? "patch" : "?"))).toEqual([
      "patch",
      "optout",
      "trivial",
      "disabled",
    ]);
    expect(service.calls.some((c) => c.name === "eva_llm_usage_record")).toBe(false);
  });

  it("resposta inválida devolve à fila com erro, sem gravar perfil", async () => {
    const fetcher = vi.fn(async () => llmReply("não sei"));
    const service = fakeService({ 1: rawContext() }, [{ queue_id: 1, lead_id: "lead-1" }]);
    const receipt = await runLeadProfileWorker(service, {
      apiKey: "k",
      fetcher: fetcher as unknown as typeof fetch,
    });
    expect(receipt.failed).toBe(1);
    const apply = service.calls.find((c) => c.name === "eva_lead_profile_ai_apply");
    expect(apply?.p.p_error).toBe("invalid_response");
    expect(apply?.p.p_patch).toBeNull();
  });

  it("edge function só aceita o agendador interno", () => {
    const edge = readFileSync("supabase/functions/eva-lead-profile-worker/index.ts", "utf8");
    expect(edge).toContain("requireInternalRequest(request)");
    expect(edge).toContain('request.method !== "POST"');
  });
});
