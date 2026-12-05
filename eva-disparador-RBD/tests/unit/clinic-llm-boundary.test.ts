import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import {
  fetchRedactedLlmPayload,
  redactLlmPayload,
} from "../../supabase/functions/_shared/clinic-llm-boundary";

vi.mock("../../supabase/functions/_shared/request-security.ts", () => ({ logEvent: vi.fn() }));

import { extractWithAgentLLM } from "../../supabase/functions/_shared/leadLlmExtractor";

describe("CPF redaction at every LLM payload boundary", () => {
  const fetchMock = vi.fn<typeof fetch>();

  beforeEach(() => {
    fetchMock
      .mockReset()
      .mockResolvedValue(Response.json({ choices: [{ message: { content: "{}" } }] }));
    vi.stubGlobal("fetch", fetchMock);
  });

  afterEach(() => {
    vi.restoreAllMocks();
    vi.unstubAllGlobals();
  });

  it.each([
    ["OpenAI", "https://api.openai.com/v1/chat/completions"],
    ["DeepSeek", "https://api.deepseek.com/v1/chat/completions"],
  ])(
    "redacts CPF from the mocked %s request and preserves unrelated numbers",
    async (_name, url) => {
      const cpf = "529.982.247-25";
      const payload = {
        model: "synthetic-model",
        messages: [
          { role: "system", content: `Dynamic prompt mentioned ${cpf}` },
          {
            role: "user",
            content: `CPF ${cpf}; phone +55 11 99999-9999; value R$ 12.345,67; date 2026-10-14`,
          },
        ],
      };

      await fetchRedactedLlmPayload(fetchMock, url, { method: "POST" }, payload);

      const [, request] = fetchMock.mock.calls[0] as [RequestInfo | URL, RequestInit];
      const sentBody = String(request.body);
      expect(sentBody).not.toContain(cpf);
      expect(sentBody.match(/CPF OMITIDO PARA CONFERÊNCIA SEGURA/g)).toHaveLength(2);
      expect(sentBody).toContain("+55 11 99999-9999");
      expect(sentBody).toContain("R$ 12.345,67");
      expect(sentBody).toContain("2026-10-14");
    },
  );

  it("leaves a conversation with no CPF-shaped candidate unchanged", () => {
    const payload = {
      messages: [
        { role: "user", content: "Fone +55 11 99999-9999, pedido 12345, valor R$ 99,90." },
      ],
    };
    expect(redactLlmPayload(payload)).toEqual(payload);
  });

  it("masks both conversation history and current_data in mocked extractor provider payloads", async () => {
    const cpf = "529.982.247-25";
    vi.stubGlobal("Deno", {
      env: { get: (name: string) => (name === "OPENAI_API_KEY" ? "synthetic-key" : undefined) },
    });

    for (const provider of ["claude", "openai", "deepseek"]) {
      await extractWithAgentLLM({
        history: [
          { role: "user", content: `Meu CPF é ${cpf}; telefone +55 11 99999-9999.` },
          { role: "assistant", content: "Confirme a informação solicitada." },
        ],
        required_fields: ["name", "cpf"],
        current_data: { cpf: "52998224725", name: "Ana Silva" },
        llm_provider: provider,
        llm_model: "synthetic-model",
        llm_api_key: "synthetic-key",
      });
    }

    expect(fetchMock).toHaveBeenCalledTimes(3);
    for (const [, request] of fetchMock.mock.calls as Array<[RequestInfo | URL, RequestInit]>) {
      const sentBody = String(request.body);
      expect(sentBody).not.toContain(cpf);
      expect(sentBody).not.toContain("52998224725");
      expect(sentBody).toContain("CPF OMITIDO PARA CONFERÊNCIA SEGURA");
      expect(sentBody).toContain("+55 11 99999-9999");
    }
  });
});
