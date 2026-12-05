import { describe, expect, it, vi } from "vitest";

import { createEvaLlmChatResponse } from "../../src/server";

const EMPRESA_ID = "11111111-1111-4111-8111-111111111111";
const SUPABASE_URL = "https://supabase.example";
const ENV = {
  EVA_LLM_CHAT_MODE: "local",
  EVA_LLM_ENDPOINT: "http://10.80.0.2:11434",
  EXTERNAL_EFFECTS: "false",
  EVA_EXTERNAL_EFFECTS: "false",
  SUPABASE_URL,
  SUPABASE_PUBLISHABLE_KEY: "publishable-key",
} as NodeJS.ProcessEnv;

function chatRequest(message = "Olá, EVA") {
  return new Request("https://eva.example/api/llm/chat", {
    method: "POST",
    headers: {
      authorization: "Bearer user-session-token",
      "content-type": "application/json",
    },
    body: JSON.stringify({ empresaId: EMPRESA_ID, message }),
  });
}

function authFetch(options: {
  userId?: string;
  roles?: string[];
  capabilities?: string[];
  ownerCLevel?: boolean;
  llmResponse?: Response;
  crmContextResponse?: Response;
}) {
  const userId = options.userId ?? "22222222-2222-4222-8222-222222222222";
  return vi.fn<typeof fetch>(async (input) => {
    const url = String(input);
    if (url.endsWith("/auth/v1/user")) return Response.json({ id: userId });
    if (url.endsWith("/rpc/eva_my_runtime_context")) {
      return Response.json({
        userId,
        empresaId: EMPRESA_ID,
        roles: options.roles ?? ["c_level"],
        capabilities: options.capabilities ?? ["executive.read"],
        ownerCLevel: options.ownerCLevel ?? true,
      });
    }
    if (url.endsWith("/rpc/eva_llm_crm_read_context")) {
      return (
        options.crmContextResponse ??
        Response.json({
          source: "crm.aggregate.read_only",
          empresaId: EMPRESA_ID,
          funnel: { activeLeadCount: 12, totalLeadCount: 14, pipelines: [] },
        })
      );
    }
    if (url === "http://10.80.0.2:11434/api/generate") {
      return options.llmResponse ?? Response.json({ response: "Resposta local da EVA" });
    }
    throw new Error(`unexpected fetch: ${url}`);
  });
}

describe("EVA LLM chat server bridge", () => {
  it("does not contact any upstream when the retired VPS mode is disabled", async () => {
    const fetchImpl = vi.fn<typeof fetch>(() => {
      throw new Error("The retired VPS must never be contacted.");
    });
    const response = await createEvaLlmChatResponse(chatRequest(), {
      env: { ...ENV, EVA_LLM_CHAT_MODE: "disabled" },
      fetchImpl,
    });

    expect(response.status).toBe(503);
    expect(await response.json()).toEqual({ error: "llm_chat_not_enabled" });
    expect(fetchImpl).not.toHaveBeenCalled();
  });

  it("keeps local chat disabled by default and does not call upstream services", async () => {
    const fetchImpl = vi.fn<typeof fetch>();
    const response = await createEvaLlmChatResponse(chatRequest(), {
      env: { ...ENV, EVA_LLM_CHAT_MODE: undefined },
      fetchImpl,
    });

    expect(response.status).toBe(503);
    expect(await response.json()).toEqual({ error: "llm_chat_not_enabled" });
    expect(fetchImpl).not.toHaveBeenCalled();
  });

  it("requires both external-effect flags to be explicitly false before any upstream call", async () => {
    const fetchImpl = vi.fn<typeof fetch>();
    const response = await createEvaLlmChatResponse(chatRequest(), {
      env: { ...ENV, EVA_EXTERNAL_EFFECTS: undefined },
      fetchImpl,
    });

    expect(response.status).toBe(503);
    expect(await response.json()).toEqual({ error: "external_effects_not_disabled" });
    expect(fetchImpl).not.toHaveBeenCalled();
  });

  it("fails closed before reaching the LLM when the request is not authenticated", async () => {
    const fetchImpl = vi.fn<typeof fetch>();
    const request = new Request("https://eva.example/api/llm/chat", {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ empresaId: EMPRESA_ID, message: "Olá" }),
    });

    const response = await createEvaLlmChatResponse(request, { env: ENV, fetchImpl });

    expect(response.status).toBe(401);
    expect(await response.json()).toEqual({ error: "unauthorized" });
    expect(fetchImpl).not.toHaveBeenCalled();
  });

  it("rejects an authenticated user without the server-derived owner decision", async () => {
    const fetchImpl = authFetch({
      userId: "33333333-3333-4333-8333-333333333333",
      roles: ["admin"],
      capabilities: ["*"],
      ownerCLevel: false,
    });

    const response = await createEvaLlmChatResponse(chatRequest(), { env: ENV, fetchImpl });

    expect(response.status).toBe(403);
    expect(await response.json()).toEqual({ error: "forbidden" });
    expect(fetchImpl).toHaveBeenCalledTimes(2);
    expect(fetchImpl.mock.calls.some(([input]) => String(input).includes("10.80.0.2"))).toBe(false);
  });

  it("bridges a permitted request to the private local model and returns its answer", async () => {
    const fetchImpl = authFetch({
      userId: "44444444-4444-4444-8444-444444444444",
      roles: ["c_level"],
      llmResponse: Response.json({ response: "A EVA responde pelo Llama privado." }),
    });

    const response = await createEvaLlmChatResponse(chatRequest("Como você pode ajudar?"), {
      env: ENV,
      fetchImpl,
    });

    expect(response.status).toBe(200);
    expect(await response.json()).toEqual({
      answer: "A EVA responde pelo Llama privado.",
      citations: [],
      provider: "local",
      externalEffects: false,
    });
    const llmCall = fetchImpl.mock.calls.find(
      ([input]) => String(input) === "http://10.80.0.2:11434/api/generate",
    );
    expect(llmCall).toBeDefined();
    const llmInit = llmCall?.[1] as RequestInit;
    expect(llmInit.headers).toEqual({ "Content-Type": "application/json" });
    expect(JSON.stringify(llmInit.body)).toContain("Como você pode ajudar?");
    expect(JSON.stringify(llmInit.body)).toContain(
      "Responder perguntas de validação ou disponibilidade é permitido",
    );
    expect(JSON.stringify(llmInit.body)).toContain("system");
    expect(JSON.stringify(llmInit.body)).toContain("activeLeadCount");
    expect(JSON.stringify(llmInit.body)).toContain("12");
    expect(JSON.stringify(llmInit.body)).toContain(
      "Eles não representam destinatários, público elegível, contatos importados, fila, envio, entrega, resposta ou qualquer métrica de campanha/disparo.",
    );
    expect(JSON.stringify(llmInit.body)).toContain("Não use contagens do funil como substituto.");
    expect(JSON.stringify(llmInit.body)).not.toContain("user-session-token");
    expect(JSON.stringify(llmInit.body)).not.toContain("publishable-key");
  });

  it("does not reach the LLM when aggregate CRM context is unavailable", async () => {
    const fetchImpl = authFetch({
      crmContextResponse: Response.json({ error: "unavailable" }, { status: 503 }),
    });

    const response = await createEvaLlmChatResponse(chatRequest(), { env: ENV, fetchImpl });

    expect(response.status).toBe(503);
    expect(await response.json()).toEqual({ error: "crm_context_unavailable" });
    expect(fetchImpl.mock.calls.some(([input]) => String(input).includes("10.80.0.2"))).toBe(false);
  });

  it("never reflects authorization or provider secrets in a safe bridge response", async () => {
    const fetchImpl = authFetch({
      userId: "55555555-5555-4555-8555-555555555555",
      roles: ["c_level"],
      llmResponse: Response.json({ response: "Somente dados autorizados foram usados." }),
    });

    const response = await createEvaLlmChatResponse(chatRequest("status"), { env: ENV, fetchImpl });
    const serializedResponse = JSON.stringify(await response.json());

    expect(serializedResponse).not.toContain("user-session-token");
    expect(serializedResponse).not.toContain("publishable-key");
    expect(serializedResponse).not.toContain("SUPABASE_SERVICE_ROLE_KEY");
  });
});
