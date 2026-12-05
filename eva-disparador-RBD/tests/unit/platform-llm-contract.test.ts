import { readFileSync } from "node:fs";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

vi.mock("../../supabase/functions/_shared/request-security.ts", () => ({ logEvent: vi.fn() }));

import {
  getPlatformLlmKey,
  PLATFORM_LLM_ANALYSIS_MODEL,
  PLATFORM_LLM_ENDPOINT,
  PLATFORM_LLM_MODEL,
  PLATFORM_LLM_SECRET,
  PlatformLlmNotConfiguredError,
  requirePlatformLlmKey,
} from "../../supabase/functions/_shared/platformLlm";
import { extractWithAgentLLM } from "../../supabase/functions/_shared/leadLlmExtractor";

const PLATFORM_LLM_EDGES = [
  "process-message",
  "advanced-agent-report",
  "generate-variations",
  "public-simulator-chat",
  "simulate-chat",
  "transfer-on-pause",
];

const stubEnv = (values: Record<string, string>) =>
  vi.stubGlobal("Deno", { env: { get: (name: string) => values[name] } });

describe("platform LLM (OpenAI via OPENAI_API_KEY)", () => {
  const fetchMock = vi.fn<typeof fetch>();

  beforeEach(() => {
    fetchMock
      .mockReset()
      .mockResolvedValue(
        Response.json({ choices: [{ message: { content: '{"name":"Ana Silva"}' } }] }),
      );
    vi.stubGlobal("fetch", fetchMock);
  });

  afterEach(() => {
    vi.restoreAllMocks();
    vi.unstubAllGlobals();
  });

  it("targets OpenAI with economical and analysis models", () => {
    expect(PLATFORM_LLM_ENDPOINT).toBe("https://api.openai.com/v1/chat/completions");
    expect(PLATFORM_LLM_SECRET).toBe("OPENAI_API_KEY");
    expect(PLATFORM_LLM_MODEL).toBe("gpt-6-luna");
    expect(PLATFORM_LLM_ANALYSIS_MODEL).toBe("gpt-4o");
  });

  it("reads and trims the secret, and treats blank as not configured", () => {
    stubEnv({ OPENAI_API_KEY: "  synthetic-key  " });
    expect(getPlatformLlmKey()).toBe("synthetic-key");
    expect(requirePlatformLlmKey()).toBe("synthetic-key");

    stubEnv({ OPENAI_API_KEY: "   ", LOVABLE_API_KEY: "legacy" });
    expect(getPlatformLlmKey()).toBeNull();
    expect(() => requirePlatformLlmKey()).toThrow(PlatformLlmNotConfiguredError);
    expect(() => requirePlatformLlmKey()).toThrow("OPENAI_API_KEY is not configured");
  });

  it("extractor default provider calls OpenAI with the platform secret", async () => {
    stubEnv({ OPENAI_API_KEY: "synthetic-key" });
    const out = await extractWithAgentLLM({
      history: [{ role: "user", content: "Sou Ana Silva" }],
      required_fields: ["name"],
      current_data: {},
      llm_provider: "claude",
      llm_model: "ignored-model",
    });

    expect(out).toEqual({ name: "Ana Silva" });
    const [url, request] = fetchMock.mock.calls[0] as [string, RequestInit];
    expect(url).toBe("https://api.openai.com/v1/chat/completions");
    expect((request.headers as Record<string, string>).Authorization).toBe("Bearer synthetic-key");
    expect(JSON.parse(String(request.body)).model).toBe("gpt-6-luna");
  });

  it("extractor without the secret makes no request", async () => {
    stubEnv({});
    const out = await extractWithAgentLLM({
      history: [{ role: "user", content: "Sou Ana Silva" }],
      required_fields: ["name"],
      current_data: {},
      llm_provider: "claude",
    });
    expect(out).toEqual({});
    expect(fetchMock).not.toHaveBeenCalled();
  });

  it.each(PLATFORM_LLM_EDGES)("%s uses the platform helper and no Lovable gateway", (name) => {
    const source = readFileSync(`supabase/functions/${name}/index.ts`, "utf8");
    expect(source).toContain('from "../_shared/platformLlm.ts"');
    expect(source).toContain("PLATFORM_LLM_ENDPOINT");
    expect(source).not.toContain("ai.gateway.lovable.dev");
    expect(source).not.toContain("LOVABLE_API_KEY");
    expect(source).not.toMatch(/google\/gemini/);
  });
});
