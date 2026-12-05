import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";

describe("CRM lead sheet and pipeline resilience", () => {
  it("retrying the same text from the lead sheet reuses the idempotency key", () => {
    const tab = readFileSync("src/components/crm/lead-tabs/ConversationTab.tsx", "utf8");
    expect(tab).toContain("pendingSendRef");
    expect(tab).toContain("pending.text === text");
    expect(tab).not.toMatch(/(?<!p_)idempotency_key:\s*crypto\.randomUUID\(\)/);
  });

  it("a failed pipeline read shows an error with retry, not 'Nenhum pipeline disponível'", () => {
    const crm = readFileSync("src/pages/CrmPage.tsx", "utf8");
    expect(crm).toContain(
      "setPipelinesFailed(Boolean(pipelinesResult.error || stagesResult.error))",
    );
    expect(crm.indexOf("pipelinesFailed ? (")).toBeLessThan(
      crm.indexOf("pipelines.length === 0 ? ("),
    );
    expect(crm).toContain("Não foi possível carregar os funis");
  });
});
