import { describe, expect, it } from "vitest";

import { fitChatContext } from "../../src/lib/llm-gateway/context-budget";
import { withProviderFallback } from "../../src/lib/llm-gateway/fallback";
import { createLlmMcpReadRequest } from "../../src/lib/llm-gateway/mcp-read-contract";
import { selectChatRoute } from "../../src/lib/llm-gateway/routing";
import { evaluateRemoteWithLocalShadow } from "../../src/lib/llm-gateway/shadow-evaluation";
import {
  parseStructuredChatOutput,
  redactChatContent,
} from "../../src/lib/llm-gateway/structured-output";

describe("LLM gateway prebuild", () => {
  it("keeps the remote model as the default chat route", () => {
    expect(
      selectChatRoute("remote", { localNodeHealthy: true, localTenantAuthorized: true }),
    ).toEqual({
      primary: "remote",
      shadow: null,
      fallback: null,
      reason: "remote_default",
    });
  });

  it("uses local only after health and tenant authorization", () => {
    expect(selectChatRoute("local", { localNodeHealthy: true })).toMatchObject({
      primary: "remote",
    });
    expect(
      selectChatRoute("local", { localNodeHealthy: true, localTenantAuthorized: true }),
    ).toMatchObject({
      primary: "local",
      fallback: "remote",
    });
  });

  it("makes shadow evaluation non-customer-facing", () => {
    expect(
      selectChatRoute("shadow", { localNodeHealthy: true, localTenantAuthorized: true }),
    ).toEqual({
      primary: "remote",
      shadow: "local",
      fallback: null,
      reason: "shadow_comparison_only",
    });
  });

  it("does not shadow with a local result when the remote chat provider is unhealthy", () => {
    expect(
      selectChatRoute("shadow", {
        remoteProviderHealthy: false,
        localNodeHealthy: true,
        localTenantAuthorized: true,
      }),
    ).toMatchObject({
      primary: "local",
      shadow: null,
      reason: "remote_unavailable_local_authorized",
    });
  });

  it("fails closed when neither provider is healthy and authorized", () => {
    expect(
      selectChatRoute("local", { remoteProviderHealthy: false, localNodeHealthy: false }),
    ).toMatchObject({
      primary: null,
      reason: "no_healthy_provider",
    });
  });

  it("compacts oldest non-system context first without persisting it", () => {
    const result = fitChatContext(
      [
        { role: "system", content: "S".repeat(20) },
        { role: "user", content: "old ".repeat(40) },
        { role: "assistant", content: "recent ".repeat(8) },
      ],
      25,
    );

    expect(result.messages.map((message) => message.role)).toEqual(["system", "assistant"]);
    expect(result.omittedMessages).toBe(1);
    expect(result.estimatedTokens).toBeLessThanOrEqual(25);
  });

  it("rejects an invalid token budget", () => {
    expect(() => fitChatContext([], 0)).toThrow("CHAT_CONTEXT_INVALID_BUDGET");
  });

  it("fails closed when the system instruction alone exceeds the budget", () => {
    expect(() => fitChatContext([{ role: "system", content: "S".repeat(200) }], 10)).toThrow(
      "CHAT_CONTEXT_SYSTEM_EXCEEDS_BUDGET",
    );
  });

  it("validates structured output and rejects malformed model data", () => {
    expect(
      parseStructuredChatOutput({ answer: "ok", citations: ["doc:1"], confidence: 0.8 }),
    ).toEqual({ answer: "ok", citations: ["doc:1"], confidence: 0.8 });
    expect(() => parseStructuredChatOutput({ answer: "", citations: [] })).toThrow(
      "LLM_OUTPUT_ANSWER_REQUIRED",
    );
    expect(() => parseStructuredChatOutput({ answer: "ok", confidence: 2 })).toThrow(
      "LLM_OUTPUT_CONFIDENCE_INVALID",
    );
  });

  it("redacts credentials before an outbound model request", () => {
    const safe = redactChatContent("Bearer abc123 senha: segredo sk-123456789012");
    expect(safe).not.toContain("abc123");
    expect(safe).not.toContain("segredo");
    expect(safe).not.toContain("sk-123456789012");
  });

  it("uses remote fallback on local timeout and validates its result", async () => {
    const result = await withProviderFallback(
      { provider: "local", run: () => new Promise(() => {}) },
      { provider: "remote", run: async () => ({ answer: "fallback", citations: [] }) },
      100,
    );
    expect(result).toMatchObject({
      provider: "remote",
      usedFallback: true,
      output: { answer: "fallback" },
    });
  });

  it("keeps the remote answer customer-facing while capturing a valid local shadow", async () => {
    const result = await evaluateRemoteWithLocalShadow(
      { provider: "remote", run: async () => ({ answer: "remote", citations: [] }) },
      { provider: "local", run: async () => ({ answer: "local", citations: [] }) },
      100,
    );

    expect(result.customer.output.answer).toBe("remote");
    expect(result.shadow?.output.answer).toBe("local");
    expect(result.customerEffect).toBe(false);
    expect(result.externalEffects).toBe(false);
  });

  it("does not make local shadow failure customer-visible", async () => {
    const result = await evaluateRemoteWithLocalShadow(
      { provider: "remote", run: async () => ({ answer: "remote", citations: [] }) },
      { provider: "local", run: async () => ({ malformed: true }) },
      100,
    );

    expect(result.customer.output.answer).toBe("remote");
    expect(result.shadow).toBeNull();
    expect(result.shadowError).toBe("LLM_OUTPUT_ANSWER_REQUIRED");
    expect(result.externalEffects).toBe(false);
  });

  it("allows only tenant-scoped, bounded CRM read packs and minimizes Customer360", () => {
    const controlTower = createLlmMcpReadRequest({
      tool: "crm_control_tower",
      empresaId: "8669ed16-61bf-41e1-a95a-35d27ea2972e",
      arguments: { limit: 25 },
      localTenantAuthorized: true,
      shadowMode: true,
    });
    const customer = createLlmMcpReadRequest({
      tool: "crm_customer360_minimized",
      empresaId: "8669ed16-61bf-41e1-a95a-35d27ea2972e",
      arguments: { customerId: "11111111-1111-4111-8111-111111111111" },
      localTenantAuthorized: true,
      shadowMode: true,
    });

    expect(controlTower).toMatchObject({
      tool: "crm_control_tower",
      arguments: { limit: 25 },
      readOnly: true,
      externalEffects: false,
      piiMode: "DENY",
    });
    expect(customer).toMatchObject({
      tool: "crm_customer360_minimized",
      arguments: { customerId: "11111111-1111-4111-8111-111111111111" },
      piiMode: "MINIMIZE",
      externalEffects: false,
    });
  });

  it("rejects write-capable or unapproved MCP tools before any transport exists", () => {
    expect(() =>
      createLlmMcpReadRequest({
        tool: "send_message",
        empresaId: "8669ed16-61bf-41e1-a95a-35d27ea2972e",
        arguments: {},
        localTenantAuthorized: true,
        shadowMode: true,
      }),
    ).toThrow("LLM_MCP_TOOL_NOT_ALLOWED");
  });

  it("requires tenant authorization and shadow mode for every MCP read", () => {
    expect(() =>
      createLlmMcpReadRequest({
        tool: "crm_control_tower",
        empresaId: "8669ed16-61bf-41e1-a95a-35d27ea2972e",
        arguments: { limit: 10 },
        localTenantAuthorized: false,
        shadowMode: true,
      }),
    ).toThrow("LLM_MCP_SHADOW_AUTHORIZATION_REQUIRED");
  });
});
