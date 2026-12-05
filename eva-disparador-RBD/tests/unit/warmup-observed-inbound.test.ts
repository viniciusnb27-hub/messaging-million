import { describe, expect, it } from "vitest";
import { readFileSync } from "node:fs";
import { resolve } from "node:path";
import {
  classifyWarmupReviewQueue,
  decideWarmupInbound,
  holdWarmupReview,
  redactDigits,
  ruleVerdict,
} from "../../supabase/functions/_shared/warmupInbound";
import {
  automindCycleConfig,
  cycleAutomind,
  type AutomindDeps,
  type RpcClient,
} from "../../supabase/functions/_shared/automindWarmup";

type Call = { fn: string; args: Record<string, unknown> };
function fake(
  answer: (fn: string, args: Record<string, unknown>) => { data?: unknown; error?: unknown },
) {
  const calls: Call[] = [];
  const client: RpcClient = {
    rpc: (fn, args) => {
      calls.push({ fn, args });
      const { data = null, error = null } = answer(fn, args);
      return Promise.resolve({ data, error: error as { code?: string } | null });
    },
  };
  return { client, calls };
}

const INPUT = {
  deviceId: "d1",
  phone: "5511955550001",
  direction: "in" as const,
  text: "bom dia",
  externalId: "m1",
};

describe("regra barata do número novo", () => {
  it("papo curto de maturador é robô", () => {
    expect(ruleVerdict("Bom dia! Tudo bem?")).toBe("robot");
    expect(ruleVerdict("kkkk")).toBe("robot");
    expect(ruleVerdict("😂😂")).toBe("robot");
  });
  it("qualquer sinal de compra é humano", () => {
    expect(ruleVerdict("bom dia, quanto custa o plano?")).toBe("human");
    expect(ruleVerdict("Quero conhecer a MobiMedical")).toBe("human");
  });
  it("na dúvida não é robô", () => {
    expect(ruleVerdict("")).toBe("unsure");
    expect(ruleVerdict("meu filho está com febre desde ontem")).toBe("unsure");
  });
  it("CPF, cartão e telefone digitados nunca são guardados", () => {
    expect(redactDigits("meu cpf é 123.456.789-00")).toBe("meu cpf é [número]");
    expect(redactDigits("  ")).toBeNull();
  });
});

describe("decideWarmupInbound", () => {
  it("aquecimento da lista sai do funil numa chamada só", async () => {
    const { client, calls } = fake(() => ({
      data: { decision: "warmup", reason: "partner_list" },
    }));
    expect(await decideWarmupInbound(client, INPUT)).toMatchObject({
      decision: "warmup",
      reason: "partner_list",
    });
    expect(calls).toHaveLength(1);
  });

  it("número novo vai para revisar com a dica da regra e o id do item", async () => {
    const { client, calls } = fake(() => ({
      data: { decision: "review", reason: "new_number_on_warming_chip", observedId: "r1" },
    }));
    expect(await decideWarmupInbound(client, INPUT)).toMatchObject({
      decision: "review",
      observedId: "r1",
    });
    expect(calls).toHaveLength(1);
    expect(calls[0].args.p_verdict).toBe("robot");
  });

  it("o webhook nunca chama o LLM", async () => {
    const { client, calls } = fake(() => ({ data: { decision: "review", observedId: "r1" } }));
    await decideWarmupInbound(client, { ...INPUT, text: "preciso falar com alguém" });
    expect(calls.map((call) => call.fn)).toEqual(["eva_warmup_inbound_decide"]);
  });

  it("saída não leva dica de veredito", async () => {
    const { client, calls } = fake(() => ({ data: { decision: "warmup" } }));
    await decideWarmupInbound(client, { ...INPUT, direction: "out" });
    expect(calls[0].args.p_verdict).toBeNull();
  });

  it("erro do banco em chip do Automind é cliente, nunca aquecimento", async () => {
    const { client, calls } = fake((fn) =>
      fn === "eva_warmup_inbound_decide"
        ? { error: { code: "57014" } }
        : { data: { warmup: true, source: "automind" } },
    );
    expect(await decideWarmupInbound(client, INPUT)).toEqual({
      decision: "customer",
      reason: "decide_unavailable",
    });
    expect(calls.map((call) => call.fn)).toEqual(["eva_warmup_inbound_decide"]);
  });

  it("exceção no RPC também é cliente", async () => {
    const client = {
      rpc: () => Promise.reject(new Error("rede")),
    } as unknown as Parameters<typeof decideWarmupInbound>[0];
    expect((await decideWarmupInbound(client, INPUT)).decision).toBe("customer");
  });

  it("saída com o banco fora do ar é ignorada", async () => {
    const { client } = fake(() => ({ error: { code: "PGRST202" } }));
    expect((await decideWarmupInbound(client, { ...INPUT, direction: "out" })).decision).toBe(
      "ignored",
    );
  });

  it("guarda o texto já sem números", async () => {
    const { client, calls } = fake(() => ({ data: { decision: "warmup" } }));
    await decideWarmupInbound(client, { ...INPUT, text: "pix 11999998888" });
    expect(calls[0].args.p_text).toBe("pix [número]");
  });
});

describe("revisar: conversa no funil, IA segurada", () => {
  it("segura a IA quando o banco confirma", async () => {
    const { client, calls } = fake(() => ({ data: { held: true } }));
    expect(await holdWarmupReview(client, "r1", "c1", "m1")).toBe(true);
    expect(calls[0]).toEqual({
      fn: "eva_warmup_review_hold",
      args: { p_observed_id: "r1", p_conversation_id: "c1", p_message_id: "m1" },
    });
  });

  it("erro no banco não segura: a IA responde (nunca se perde cliente)", async () => {
    const { client } = fake(() => ({ error: { code: "57014" } }));
    expect(await holdWarmupReview(client, "r1", "c1", "m1")).toBe(false);
  });

  it("inbound grava conversa e lead antes de segurar e nunca enfileira a IA do item", () => {
    const inbound = readFileSync(
      resolve(__dirname, "../../supabase/functions/_shared/inbound.ts"),
      "utf8",
    );
    const hold = inbound.indexOf("await holdWarmupReview(");
    expect(hold).toBeGreaterThan(inbound.indexOf("await insertOrReuseInboundMessage("));
    const held = inbound.slice(hold, inbound.indexOf("if (STOPPED_CONVERSATION_STATUSES", hold));
    expect(held).toContain("materializeCrmLeadForNewInboundMessage");
    expect(held).not.toContain("enqueueInboundMessageJob");
    expect(inbound).not.toContain("platformLlmClassifier");
  });
});

describe("fila do LLM curto", () => {
  it("sem LLM configurado não lê a fila", async () => {
    const { client, calls } = fake(() => ({ data: [] }));
    expect(await classifyWarmupReviewQueue(client, null)).toEqual({ classified: 0 });
    expect(calls).toHaveLength(0);
  });

  it("só grava a sugestão de cada item", async () => {
    const { client, calls } = fake((fn) =>
      fn === "eva_warmup_review_claim"
        ? {
            data: [
              { id: "r1", text: "bom dia" },
              { id: "r2", text: null },
            ],
          }
        : { data: { ok: true } },
    );
    const result = await classifyWarmupReviewQueue(client, async () => "robot");
    expect(result).toEqual({ classified: 1 });
    expect(calls.map((call) => call.fn)).toEqual([
      "eva_warmup_review_claim",
      "eva_warmup_review_suggest",
    ]);
    expect(calls[1].args).toEqual({ p_observed_id: "r1", p_verdict: "robot" });
  });
});

describe("ciclo automático", () => {
  const EMPRESA = "11111111-1111-4111-8111-111111111111";
  const OPEN = {
    AUTOMIND_WARMUP_ENABLED: "true",
    AUTOMIND_WARMUP_EMPRESA_ID: EMPRESA,
    AUTOMIND_WARMUP_CYCLE_ENABLED: "true",
  };

  it("desligado por padrão e com 6 h de ociosidade", () => {
    expect(automindCycleConfig({ AUTOMIND_WARMUP_ENABLED: "true" })).toEqual({
      enabled: false,
      idleHours: 6,
    });
    expect(automindCycleConfig({ ...OPEN, AUTOMIND_WARMUP_IDLE_HOURS: "999" }).idleHours).toBe(168);
  });

  it("desligado não chama nada", async () => {
    const { client, calls } = fake(() => ({}));
    const deps = { service: client } as unknown as AutomindDeps;
    expect(await cycleAutomind(deps, { AUTOMIND_WARMUP_ENABLED: "true" })).toEqual({
      enabled: false,
      results: [],
    });
    expect(calls).toHaveLength(0);
  });

  it("tira o chip em disparo e devolve o ocioso ao Automind", async () => {
    const removed: string[] = [];
    const provisioned: string[] = [];
    const { client, calls } = fake((fn, args) => {
      if (fn === "eva_automind_cycle_plan")
        return {
          data: {
            remove: [{ empresaId: EMPRESA, deviceId: "busy" }],
            enroll: [{ empresaId: EMPRESA, deviceId: "idle" }],
          },
        };
      if (fn === "eva_automind_remove_begin" || fn === "eva_automind_cycle_enroll_begin")
        return {
          data: {
            allowed: true,
            attemptKey: "k",
            instanceName: String(args.p_device_id),
            runtimeProvider: "uazapi",
          },
        };
      return { data: {} };
    });
    const deps: AutomindDeps = {
      service: client,
      loadInstanceToken: async () => "token",
      provision: async (input) => {
        provisioned.push(input.instanceName);
      },
      remove: async (input) => {
        removed.push(input.instanceName);
      },
      newAttemptKey: () => "k",
    };
    const result = await cycleAutomind(deps, OPEN);
    expect(removed).toEqual(["busy"]);
    expect(provisioned).toEqual(["idle"]);
    expect(result.results.map((item) => item.outcome)).toEqual(["removed", "enrolled"]);
    const removeCall = calls.find((call) => call.fn === "eva_automind_remove_begin");
    expect(removeCall?.args.p_trigger).toBe("dispatch");
    const enrollCall = calls.find((call) => call.fn === "eva_automind_cycle_enroll_begin");
    expect(enrollCall?.args.p_idle_hours).toBe(6);
  });

  it("empresa fora do tenant fixo não é tocada", async () => {
    const { client } = fake((fn) =>
      fn === "eva_automind_cycle_plan"
        ? { data: { remove: [{ empresaId: "outra", deviceId: "x" }], enroll: [] } }
        : { data: {} },
    );
    const deps = { service: client } as unknown as AutomindDeps;
    expect((await cycleAutomind(deps, OPEN)).results[0].outcome).toBe("tenant_not_allowed");
  });
});
