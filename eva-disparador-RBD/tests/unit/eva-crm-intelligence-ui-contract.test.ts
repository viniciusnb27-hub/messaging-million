import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";

const read = (path: string) => readFileSync(path, "utf8");

describe("EVA CRM intelligence shadow UX", () => {
  it("calls only the tenant-scoped W2 read RPCs", () => {
    const hook = read("src/hooks/useEvaCrmIntelligence.ts");
    expect(hook).toContain('readRpc("eva_customer_360_current_moment"');
    expect(hook).toContain('readRpc("eva_crm_control_tower_snapshot"');
    expect(hook).toContain('readRpc("eva_next_best_action_proposals"');
    expect(hook).not.toContain("useMutation");
    expect(hook).not.toContain("eva_command_submit");
  });

  it("renders provenance, freshness, and explicit unavailable state", () => {
    const source = read("src/components/eva/crm-intelligence/ShadowObservationCard.tsx");
    expect(source).toContain("Fonte");
    expect(source).toContain("Atualização");
    expect(source).toContain("Indisponível");
    expect(source).toContain("unavailableReason");
  });

  it("keeps NBA proposal-only and never turns missing data into zero", () => {
    const source = read("src/components/eva/crm-intelligence/NextBestActionPanel.tsx");
    expect(source).toContain("Command Bus");
    expect(source).toContain("Nenhuma proposta de próxima ação");
    expect(source).not.toContain("onClick");
  });
});
