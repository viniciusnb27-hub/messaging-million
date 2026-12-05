import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";
import {
  agentMaxTokens,
  agentVoiceAllowed,
  DEFAULT_AGENT_RUNTIME,
  normalizeAgentRuntime,
  resolveAgentOpenAiModel,
  loadAgentRuntime,
} from "../../supabase/functions/_shared/openai-economy";

const read = (path: string) => readFile(resolve(process.cwd(), path), "utf8");

describe("eva-flow-engine contract", () => {
  it("is gated, leased and only sends through the guarded paths", async () => {
    const src = await read("supabase/functions/eva-flow-engine/index.ts");
    expect(src).toContain("requireInternalRequest");
    expect(src).toContain("OUTBOUND_MESSAGES_ENABLED");
    expect(src).toContain("acquire_job_lease");
    expect(src).toContain("eva_flow_engine_tick");
    expect(src).toContain("eva_flow_engine_finish");
    expect(src).toContain("eva_whatsapp_contact_blocked");
    expect(src).toContain("readBlacklistRows");
    expect(src).toContain("deliverTextMessage");
    expect(src).toContain("handoffConversationInsideEva");
    // O vendedor escolhido pela EVA e a oferta quando ninguém está disponível.
    expect(src).toContain("eva_franquia_distribuir_lead");
    expect(src).toContain("sem_vendedor_disponivel");
    expect(src).toContain(
      'transactional: { reason: "flow_crm" as const, origin: "flow" as const }',
    );
    // O motivo do modelo vai à faixa transacional (WhatsApp validado em todo envio do Flow) e a recusa pula o passo.
    expect(src).toContain("flowReason(action)");
    expect(src).toContain("transactional: { reason: flowReason(action)");
    expect(src).toContain("code.replace(/^whatsapp_transactional_/");
    expect(src).toContain("eva_voice_reply_resolve");
    expect(src).toContain("idempotencyKey: action.idempotencyKey");
    // Nenhuma cobrança nova: só o link do portal ou a cobrança que já está aberta.
    expect(src).not.toMatch(/eva_finance_accepted_sale_checkout|asaas/i);
    expect(src).toContain("ECONOMY_OPENAI_MODEL");
  });

  it("agent node in 'eva' mode asks the resolver, logs the choice and skips when off/none", async () => {
    const src = await read("supabase/functions/eva-flow-engine/index.ts");
    expect(src).toContain('action.config?.modo === "eva"');
    expect(src).toContain("eva_flow_agent_pick");
    expect(src).toContain("from_agent_id");
    expect(src).toContain("to_agent_id");
    expect(src).toContain("publico_id");
    expect(src).toContain("agente_eva_desligado");
    expect(src).toContain("agente_eva_nenhum");
    // A leitura de intenção usa o modelo econômico, nunca um modelo fixo no código.
    expect(src).toContain("resolveEconomyOpenAiModel");
    expect(src).not.toContain("gpt-4o-mini");
    const mig = await read("supabase/migrations/20261118200000_eva_flow_publicos_agente_eva.sql");
    expect(mig).toContain(
      "grant execute on function public.eva_flow_agent_pick(uuid,uuid,text) to service_role",
    );
    expect(mig).toContain("'publico_id'");
    expect(mig).toContain("origem_campanha");
  });

  it("the scheduler keeps the job off by default and behind outbound", async () => {
    const env = await read("deploy/env/scheduler.env.example");
    expect(env).toMatch(/^EVA_FLOW_ENGINE_ENABLED=false$/m);
    const scheduler = await read("scripts/eva-scheduler.mjs");
    expect(scheduler).toContain('env.EVA_FLOW_ENGINE_ENABLED === "true"');
    expect(scheduler).toContain("config.outboundEnabled && config.flowEngineEnabled");
  });

  it("the migrations create the flags disabled and keep the guards", async () => {
    const data = await read("supabase/migrations/20261029400000_eva_fluxos_motor_dados.sql");
    const engine = await read("supabase/migrations/20261029400100_eva_fluxos_motor_executor.sql");
    expect(data).toMatch(/'eva\.fluxos_execucao', false/);
    expect(engine).toMatch(/'eva\.agentes_voz_resposta', false/);
    expect(data).toContain("eva_flow_runs_one_messaging_per_lead");
    expect(engine).toContain("fl.kind='CUSTOM'");
    expect(engine).toContain("cliente_aguardando");
    expect(data).toContain("'CORTESIA','DEGUSTACAO','DEPENDENTE','CANCELADO'");
  });
});

describe("agent runtime (tela de Agentes)", () => {
  it("defaults to the economical model and a safe token ceiling", () => {
    expect(normalizeAgentRuntime(null)).toEqual(DEFAULT_AGENT_RUNTIME);
    expect(resolveAgentOpenAiModel(DEFAULT_AGENT_RUNTIME)).toBe("gpt-6-luna");
    expect(agentMaxTokens(DEFAULT_AGENT_RUNTIME, null)).toBe(400);
  });

  it("reads the agent config but never a premium model", () => {
    const rt = normalizeAgentRuntime({
      configured: true,
      ai_model: "gpt-6-luna",
      max_tokens: 900,
      voice_enabled: true,
    });
    expect(resolveAgentOpenAiModel(rt)).toBe("gpt-6-luna");
    expect(agentMaxTokens(rt, null)).toBe(900);
    expect(agentMaxTokens(rt, 120)).toBe(120);
    expect(resolveAgentOpenAiModel(normalizeAgentRuntime({ ai_model: "gpt-4o" }))).toBe(
      "gpt-6-luna",
    );
    expect(normalizeAgentRuntime({ max_tokens: 99999 }).maxTokens).toBe(1500);
    expect(normalizeAgentRuntime({ max_tokens: 1 }).maxTokens).toBe(50);
  });

  it("voice: today's rule without config; with config only when the flag allowed it", () => {
    expect(agentVoiceAllowed(DEFAULT_AGENT_RUNTIME)).toBe(true);
    expect(
      agentVoiceAllowed(normalizeAgentRuntime({ configured: true, voice_enabled: false })),
    ).toBe(false);
    expect(
      agentVoiceAllowed(normalizeAgentRuntime({ configured: true, voice_enabled: true })),
    ).toBe(true);
  });

  it("falls back to the default when the RPC fails", async () => {
    const failing = { rpc: async () => ({ data: null, error: { message: "x" } }) };
    expect(await loadAgentRuntime(failing, "e", "a")).toEqual(DEFAULT_AGENT_RUNTIME);
    const throwing = {
      rpc: () => {
        throw new Error("down");
      },
    };
    expect(await loadAgentRuntime(throwing, "e", "a")).toEqual(DEFAULT_AGENT_RUNTIME);
    expect(await loadAgentRuntime(failing, null, "a")).toEqual(DEFAULT_AGENT_RUNTIME);
  });
});
