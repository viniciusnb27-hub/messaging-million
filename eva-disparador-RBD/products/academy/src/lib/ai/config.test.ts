import { describe, expect, it, vi } from "vitest";

vi.mock("server-only", () => ({}));

import { getOpenAiRuntimeConfig, requireOpenAiRuntimeConfig } from "@/lib/ai/config";

describe("OpenAI runtime config", () => {
  it("reports both required env vars when production is incomplete", () => {
    const config = getOpenAiRuntimeConfig({ NODE_ENV: "production" });

    expect(config.enabled).toBe(false);
    expect(config.missing).toEqual(["OPENAI_API_KEY", "OPENAI_MODEL"]);
    expect(() => requireOpenAiRuntimeConfig("simulacao", { NODE_ENV: "production" })).toThrow(
      /OPENAI_API_KEY, OPENAI_MODEL/
    );
  });

  it("does not silently invent a model when only the key is configured", () => {
    const config = getOpenAiRuntimeConfig({ NODE_ENV: "production", OPENAI_API_KEY: "sk-test" });

    expect(config.enabled).toBe(false);
    expect(config.missing).toEqual(["OPENAI_MODEL"]);
  });

  it("returns the explicit production model", () => {
    const config = requireOpenAiRuntimeConfig("avaliacao", {
      NODE_ENV: "production",
      OPENAI_API_KEY: "sk-test",
      OPENAI_MODEL: "gpt-4.1-mini",
    });

    expect(config.model).toBe("gpt-4.1-mini");
    expect(config.apiKey).toBe("sk-test");
  });
});
