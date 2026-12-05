import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";
import {
  agentFunctionLabel,
  agentStatusLabel,
  chipCountLabel,
  isRetiredAgent,
  shortText,
  visibleAgents,
} from "../../src/lib/eva/agents-view";

describe("tela Agentes", () => {
  it("traduz função, estado e chips para o português do dono", () => {
    expect(agentFunctionLabel("prospecting")).toBe("Venda");
    expect(agentFunctionLabel("receptive")).toBe("Atendimento");
    expect(agentStatusLabel({ status: "active" })).toBe("Ligado");
    expect(agentStatusLabel({ status: "paused" })).toBe("Desligado");
    expect(chipCountLabel(0)).toBe("Nenhum chip");
    expect(chipCountLabel(1)).toBe("1 chip");
    expect(chipCountLabel(3)).toBe("3 chips");
  });

  it("esconde agentes aposentados", () => {
    const list = [{ status: "active" }, { status: "paused" }, { status: "inactive" }];
    expect(isRetiredAgent({ status: "inactive" })).toBe(true);
    expect(visibleAgents(list)).toHaveLength(2);
  });

  it("encurta o texto do produto", () => {
    expect(shortText(null)).toBe("Produto ainda não descrito");
    expect(shortText("a".repeat(200), 20)).toHaveLength(20);
  });

  it("não mostra jargão técnico na tela", async () => {
    const files = [
      "src/pages/Agents.tsx",
      "src/components/agents/AgentCard.tsx",
      "src/components/agents/AgentDetail.tsx",
      "src/components/agents/AgentLlmCheck.tsx",
    ];
    for (const file of files) {
      const text = await readFile(resolve(process.cwd(), file), "utf8");
      expect(text, file).not.toMatch(/agent_key|prompt_hash|not implemented|RETIRED|legados/i);
    }
  });
});
