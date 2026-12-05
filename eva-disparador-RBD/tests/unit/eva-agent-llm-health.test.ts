import { describe, expect, it } from "vitest";
import { readFile } from "node:fs/promises";
import { resolve } from "node:path";

const source = () =>
  readFile(resolve(process.cwd(), "supabase/functions/eva-agent-llm-health/index.ts"), "utf8");

describe("EVA OpenAI agent health", () => {
  it("is restricted to active C-Level identities and reads only OpenAI-configured agent metadata", async () => {
    const handler = await source();
    expect(handler).toContain("requireUser(request)");
    expect(handler).toContain('.from("eva_identity_profiles")');
    expect(handler).toContain('.select("eva_role, status")');
    expect(handler).toContain('actorProfile?.status === "active"');
    expect(handler).toContain('actorProfile.eva_role === "c_level"');
    expect(handler).not.toContain("eva_is_c_level_owner");
    expect(handler).toContain('.eq("llm_provider", "openai")');
    expect(handler).toContain('.select("id, llm_model, status")');
    expect(handler).not.toContain("prompt_compiled");
  });

  it("keeps standard validation read-only and restricts the authorized capacity probe to a tiny completion", async () => {
    const handler = await source();
    expect(handler).toContain("https://api.openai.com/v1/models/${encodeURIComponent(model)}");
    expect(handler).toContain('method: "GET"');
    expect(handler).toContain('"probe_openai_completion_capacity"');
    expect(handler).toContain("https://api.openai.com/v1/chat/completions");
    expect(handler).toContain("max_completion_tokens: 16");
    expect(handler).toContain("for (const agent of agents ?? [])");
    expect(handler).not.toContain("whatsapp");
    expect(handler).not.toContain("send-message");
  });

  it("classifies provider failures without returning credential material", async () => {
    const handler = await source();
    expect(handler).toContain('"credential_invalid"');
    expect(handler).toContain('"model_not_authorized"');
    expect(handler).toContain('"rate_limited"');
    expect(handler).toContain('"credit_balance_exhausted"');
    expect(handler).toContain('"usage_limit_exceeded"');
    expect(handler).toContain("get_agent_credentials_for_service");
    expect(handler).not.toContain("llm_api_key: apiKey");
  });

  it("exposes an explicit authenticated dashboard action without a client-side credential", async () => {
    const page = await readFile(
      resolve(process.cwd(), "src/components/agents/AgentLlmCheck.tsx"),
      "utf8",
    );
    expect(page).toContain('functions.invoke("eva-agent-llm-health"');
    expect(page).toContain('action: "validate_openai_agents"');
    expect(page).toContain("Verificar a conexão da IA");
    expect(page).toContain("Nenhuma mensagem foi enviada.");
    expect(page).not.toContain("llm_api_key");
  });
});
