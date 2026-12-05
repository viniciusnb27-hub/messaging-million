import { afterEach, describe, expect, it, vi } from "vitest";
import {
  adaptBodyForModel,
  ECONOMY_MODEL_HEADER,
  isModelUnavailableError,
  outputTokenBudget,
  REASONING_TOKEN_MARGIN,
  resolveEconomyOpenAiModel,
  withEconomyModelFallback,
} from "../../supabase/functions/_shared/openai-economy.ts";

const ok = () => Response.json({ choices: [{ message: { content: "oi" } }] });
const err = (status: number, code: string, message = "x") =>
  Response.json({ error: { code, message } }, { status });
const call = (f: typeof fetch, body: Record<string, unknown>) =>
  f("https://api.openai.com/v1/chat/completions", { method: "POST", body: JSON.stringify(body) });
const sentModels = (m: ReturnType<typeof vi.fn>) =>
  m.mock.calls.map((c) => JSON.parse(String((c[1] as RequestInit).body)).model);

const stubFallback = (list: string) =>
  vi.stubGlobal("Deno", {
    env: { get: (k: string) => (k === "OPENAI_ECONOMY_FALLBACK_MODELS" ? list : undefined) },
  });

afterEach(() => vi.unstubAllGlobals());

describe("política econômica da OpenAI", () => {
  it("padrão é gpt-6-luna se o agente pedir modelo fora da lista (gpt-4o, gpt-4o-mini)", () => {
    expect(resolveEconomyOpenAiModel("gpt-4o")).toBe("gpt-6-luna");
    expect(resolveEconomyOpenAiModel("gpt-4o-mini")).toBe("gpt-6-luna");
    expect(resolveEconomyOpenAiModel(null)).toBe("gpt-6-luna");
  });

  it("só o gpt-6-luna: outro modelo pedido pelo agente vira Luna", () => {
    expect(resolveEconomyOpenAiModel("gpt-6.1-terra")).toBe("gpt-6-luna");
    expect(resolveEconomyOpenAiModel("gpt-4.1-mini")).toBe("gpt-6-luna");
  });

  it("modelo padrão vem da env OPENAI_ECONOMY_MODEL", () => {
    vi.stubGlobal("Deno", {
      env: { get: (k: string) => (k === "OPENAI_ECONOMY_MODEL" ? "gpt-x" : undefined) },
    });
    expect(resolveEconomyOpenAiModel(null)).toBe("gpt-x");
  });

  it("adapta parâmetros: raciocínio usa max_completion_tokens, sem temperature, esforço low", () => {
    const luna = adaptBodyForModel(
      { model: "a", max_tokens: 50, temperature: 0.2, messages: [] },
      "gpt-6-luna",
    );
    expect(luna).toMatchObject({
      model: "gpt-6-luna",
      max_completion_tokens: 50,
      reasoning_effort: "low",
    });
    expect(luna).not.toHaveProperty("max_tokens");
    expect(luna).not.toHaveProperty("temperature");
    const legacy = adaptBodyForModel(
      { max_completion_tokens: 9, reasoning_effort: "none" },
      "gpt-4o-mini",
    );
    expect(legacy).toMatchObject({ max_tokens: 9 });
    expect(legacy).not.toHaveProperty("reasoning_effort");
  });

  it("folga de raciocínio: só modelos de raciocínio ganham margem no teto de saída", () => {
    expect(outputTokenBudget("gpt-6-luna", 220)).toBe(220 + REASONING_TOKEN_MARGIN);
    expect(outputTokenBudget("gpt-4.1-mini", 220)).toBe(220);
  });

  it("reconhece erro de modelo indisponível", () => {
    expect(isModelUnavailableError(404, null)).toBe(true);
    expect(isModelUnavailableError(403, null)).toBe(true);
    expect(isModelUnavailableError(400, { code: "model_not_found" })).toBe(true);
    expect(isModelUnavailableError(400, { code: "unsupported_value" })).toBe(true);
    expect(isModelUnavailableError(400, { code: "invalid_request", message: "bad json" })).toBe(
      false,
    );
    expect(isModelUnavailableError(429, { code: "rate_limit_exceeded" })).toBe(false);
    expect(isModelUnavailableError(500, null)).toBe(false);
  });
});

describe("reserva automática de modelo", () => {
  it("usa o modelo padrão quando responde ok", async () => {
    const m = vi.fn().mockResolvedValue(ok());
    const res = await call(withEconomyModelFallback(m as unknown as typeof fetch), {
      model: "gpt-6-luna",
      max_tokens: 10,
      messages: [],
    });
    expect(res.headers.get(ECONOMY_MODEL_HEADER)).toBe("gpt-6-luna");
    expect(sentModels(m)).toEqual(["gpt-6-luna"]);
  });

  it("repete com a reserva (env) em model_not_found e avisa sem conteúdo do cliente", async () => {
    const warn = vi.spyOn(console, "warn").mockImplementation(() => undefined);
    stubFallback("gpt-6.1-terra");
    const m = vi
      .fn()
      .mockResolvedValueOnce(err(404, "model_not_found"))
      .mockResolvedValueOnce(ok());
    const res = await call(withEconomyModelFallback(m as unknown as typeof fetch), {
      model: "gpt-6-luna",
      messages: [{ role: "user", content: "segredo do cliente" }],
    });
    expect(res.ok).toBe(true);
    expect(res.headers.get(ECONOMY_MODEL_HEADER)).toBe("gpt-6.1-terra");
    expect(sentModels(m)).toEqual(["gpt-6-luna", "gpt-6.1-terra"]);
    const logged = String(warn.mock.calls[0][0]);
    expect(logged).toContain("openai_model_fallback");
    expect(logged).not.toContain("segredo");
  });

  it("acesso negado (403) também aciona a reserva", async () => {
    vi.spyOn(console, "warn").mockImplementation(() => undefined);
    stubFallback("gpt-6.1-terra");
    const m = vi
      .fn()
      .mockResolvedValueOnce(err(403, "model_not_found"))
      .mockResolvedValueOnce(ok());
    const res = await call(withEconomyModelFallback(m as unknown as typeof fetch), {
      model: "gpt-6-luna",
      messages: [],
    });
    expect(res.headers.get(ECONOMY_MODEL_HEADER)).toBe("gpt-6.1-terra");
  });

  it("sem reserva configurada: devolve o erro e registra alerta", async () => {
    const error = vi.spyOn(console, "error").mockImplementation(() => undefined);
    const m = vi.fn().mockResolvedValue(err(404, "model_not_found"));
    const res = await call(withEconomyModelFallback(m as unknown as typeof fetch), {
      model: "gpt-6-luna",
      messages: [],
    });
    expect(res.status).toBe(404);
    expect(m).toHaveBeenCalledTimes(1);
    expect(String(error.mock.calls[0][0])).toContain("openai_model_unavailable_no_fallback");
  });

  it("não repete em erro que não é de modelo (429, 500, 401)", async () => {
    for (const status of [429, 500, 401]) {
      const m = vi.fn().mockResolvedValue(err(status, "rate_limit_exceeded"));
      const res = await call(withEconomyModelFallback(m as unknown as typeof fetch), {
        model: "gpt-6-luna",
        messages: [],
      });
      expect(res.status).toBe(status);
      expect(m).toHaveBeenCalledTimes(1);
    }
  });

  it("reserva vem da env e anda pela lista até funcionar", async () => {
    vi.spyOn(console, "warn").mockImplementation(() => undefined);
    vi.stubGlobal("Deno", {
      env: {
        get: (k: string) => (k === "OPENAI_ECONOMY_FALLBACK_MODELS" ? "m-a, m-b" : undefined),
      },
    });
    const m = vi
      .fn()
      .mockResolvedValueOnce(err(404, "model_not_found"))
      .mockResolvedValueOnce(err(404, "model_not_found"))
      .mockResolvedValueOnce(ok());
    const res = await call(withEconomyModelFallback(m as unknown as typeof fetch), {
      model: "gpt-6-luna",
      messages: [],
    });
    expect(sentModels(m)).toEqual(["gpt-6-luna", "m-a", "m-b"]);
    expect(res.headers.get(ECONOMY_MODEL_HEADER)).toBe("m-b");
  });

  it("não mexe em chamadas de outro provedor (corpo sem model)", async () => {
    const m = vi.fn().mockResolvedValue(ok());
    await withEconomyModelFallback(m as unknown as typeof fetch)("https://x", { method: "GET" });
    expect(m).toHaveBeenCalledTimes(1);
  });
});
