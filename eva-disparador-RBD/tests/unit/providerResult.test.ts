import { describe, expect, it } from "vitest";
import {
  normalizeProviderFailure,
  normalizeProviderHealth,
  parseProviderBody,
  sanitizeProviderData,
} from "../../supabase/functions/_shared/providerResult";

describe("provider result helpers", () => {
  it("redacts provider payload tokens and phone-like fields", () => {
    expect(
      sanitizeProviderData({
        token: "secret-token",
        owner: "5511999999999",
        nested: { apiKey: "another-secret", status: "connected" },
      }),
    ).toEqual({
      token: "[redacted]",
      owner: "[redacted]",
      nested: { apiKey: "[redacted]", status: "connected" },
    });
  });

  it("parses and sanitizes raw provider JSON safely", () => {
    const parsed = parseProviderBody(
      JSON.stringify({
        error: "instance already exists",
        token: "instance-secret",
        owner: "5511999999999",
      }),
    );

    expect(parsed.sanitized).toEqual({
      error: "instance already exists",
      token: "[redacted]",
      owner: "[redacted]",
    });
    expect(parsed.sanitizedRaw).toContain('"token":"[redacted]"');
    expect(parsed.sanitizedRaw).toContain('"owner":"[redacted]"');
  });

  it.each([
    {
      label: "validation",
      status: 400,
      rawText: JSON.stringify({ error: "invalid payload" }),
      category: "validation",
      outcome: "rejected",
    },
    {
      label: "licensing",
      status: 403,
      rawText: JSON.stringify({ message: "license expired" }),
      category: "licensing",
      outcome: "rejected",
    },
    {
      label: "auth",
      status: 401,
      rawText: JSON.stringify({ message: "invalid token" }),
      category: "auth",
      outcome: "rejected",
    },
    {
      label: "rate limit",
      status: 429,
      rawText: JSON.stringify({ message: "rate limit exceeded" }),
      category: "rate_limit",
      outcome: "rejected",
    },
    {
      label: "timeout",
      status: undefined,
      rawText: "",
      error: new DOMException("Request timed out", "AbortError"),
      category: "timeout",
      outcome: "unknown",
    },
    {
      label: "unavailable",
      status: 503,
      rawText: JSON.stringify({ error: "service unavailable" }),
      category: "unavailable",
      outcome: "unknown",
    },
    {
      label: "disconnected",
      status: 409,
      rawText: JSON.stringify({ message: "device disconnected" }),
      category: "disconnected",
      outcome: "rejected",
    },
  ])("classifies $label failures", ({ status, rawText, error, category, outcome }) => {
    const result = normalizeProviderFailure({ status, rawText, error });
    expect(result.category).toBe(category);
    expect(result.outcome).toBe(outcome);
  });

  it("normalizes provider health diagnostics", () => {
    expect(
      normalizeProviderHealth("evolution", { instance: { state: "open", owner: "5511999999999" } }),
    ).toEqual({
      state: "connected",
      category: "ok",
      canSend: true,
      providerStatus: "open",
      message: "Provider connected.",
    });

    expect(
      normalizeProviderHealth("uazapi", { status: "disconnected", message: "device offline" }),
    ).toEqual({
      state: "disconnected",
      category: "disconnected",
      canSend: false,
      providerStatus: "disconnected",
      message: "Provider is disconnected.",
    });
  });
});
