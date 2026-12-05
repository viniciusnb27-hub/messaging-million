import { beforeEach, describe, expect, it, vi } from "vitest";

const { from, chain } = vi.hoisted(() => {
  const chain = {
    update: vi.fn(),
    eq: vi.fn(),
    select: vi.fn(),
  };
  return { from: vi.fn(() => chain), chain };
});
vi.mock("@/integrations/supabase/client", () => ({ supabase: { from } }));
vi.mock("@/integrations/supabase/rpc", () => ({ evaRpc: vi.fn() }));

import {
  AGENT_CONFIG_NOT_SAVED_MESSAGE,
  assertAgentConfigSaved,
  saveAgentMessages,
} from "@/lib/eva/campaigns/campaign-actions-client";

describe("saveAgentMessages", () => {
  beforeEach(() => {
    from.mockClear();
    chain.update.mockReset().mockReturnValue(chain);
    chain.eq.mockReset().mockReturnValue(chain);
    chain.select.mockReset();
  });

  it("pede as linhas de volta e aceita quando o banco salvou", async () => {
    chain.select.mockResolvedValue({ data: [{ agent_id: "a1" }], error: null });

    await saveAgentMessages("a1", ["Oi", "Olá"]);

    expect(from).toHaveBeenCalledWith("agent_config");
    expect(chain.update).toHaveBeenCalledWith({
      prospecting_messages: ["Oi", "Olá"],
      first_prospecting_message: "Oi",
    });
    expect(chain.eq).toHaveBeenCalledWith("agent_id", "a1");
    expect(chain.select).toHaveBeenCalledWith("agent_id");
  });

  it("dá erro claro quando o RLS barra e nenhuma linha muda", async () => {
    chain.select.mockResolvedValue({ data: [], error: null });

    await expect(saveAgentMessages("a1", ["Oi"])).rejects.toMatchObject({
      message: AGENT_CONFIG_NOT_SAVED_MESSAGE,
      code: "agent_config_not_saved",
    });
  });

  it("repassa o erro do banco", async () => {
    chain.select.mockResolvedValue({ data: null, error: { message: "boom", code: "42501" } });

    await expect(saveAgentMessages("a1", ["Oi"])).rejects.toMatchObject({ code: "42501" });
  });
});

describe("assertAgentConfigSaved", () => {
  it("só passa com ao menos uma linha", () => {
    expect(() => assertAgentConfigSaved([{ agent_id: "a1" }])).not.toThrow();
    expect(() => assertAgentConfigSaved([])).toThrow(AGENT_CONFIG_NOT_SAVED_MESSAGE);
    expect(() => assertAgentConfigSaved(null)).toThrow(AGENT_CONFIG_NOT_SAVED_MESSAGE);
  });
});

describe("agentMessagesIssue", () => {
  it("pede ao menos uma mensagem e respeita o limite de tamanho", async () => {
    const { agentMessagesIssue, MAX_MESSAGE_LENGTH } =
      await import("@/lib/eva/campaigns/campaign-wizard");
    expect(agentMessagesIssue(["  ", ""])).toBe("Escreva ao menos uma mensagem.");
    expect(agentMessagesIssue(["x".repeat(MAX_MESSAGE_LENGTH + 1)])).toMatch(/até/);
    expect(agentMessagesIssue(["Oi {{nome_contato}}", ""])).toBeNull();
  });
});

describe("AgentWizard: saves de edição conferem as linhas", () => {
  it("agents e agent_config pedem as linhas de volta e falham com 0", async () => {
    const { readFileSync } = await import("node:fs");
    const source = readFileSync("src/pages/AgentWizard.tsx", "utf8");
    expect(source).toMatch(/\.update\(agentUpdate\)\s*\.eq\("id", id!\)\s*\.select\("id"\)/);
    expect(source).toContain("assertAgentConfigSaved(savedAgent)");
    expect(source).toContain("assertAgentConfigSaved(savedConfig)");
  });
});
