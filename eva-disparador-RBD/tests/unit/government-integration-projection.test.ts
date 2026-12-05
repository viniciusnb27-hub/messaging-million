import { describe, expect, it } from "vitest";
import { governmentIntegrationInventory } from "@/lib/eva/integrations/government-integration-inventory";
import { projectGovernmentIntegrationInventory } from "@/lib/eva/integrations/government-integration-projection";

const completeFact = {
  id: "cnpj-cofre",
  persisted: true,
  runtimeProven: true,
  integrated: false as const,
  lastReceiptAt: "2026-08-30T20:00:00.000Z",
  freshUntil: "2099-08-31T20:00:00.000Z",
  freshness: "fresh" as const,
  evidence: "redacted receipt",
};

describe("government integration projection", () => {
  it("fails closed when the runtime read model is absent", () => {
    const result = projectGovernmentIntegrationInventory(governmentIntegrationInventory);
    expect(result.every((item) => !item.persisted && !item.runtimeProven && !item.integrated)).toBe(
      true,
    );
    expect(result.every((item) => item.lastReceiptAt === null)).toBe(true);
  });

  it("projects a coherent receipt only onto the matching integration", () => {
    const result = projectGovernmentIntegrationInventory(governmentIntegrationInventory, {
      readModelAvailable: true,
      items: [completeFact],
    });
    expect(result.find((item) => item.id === "cnpj-cofre")).toMatchObject({
      persisted: true,
      runtimeProven: true,
      integrated: false,
      freshness: "fresh",
    });
    expect(result.find((item) => item.id === "brasilapi-reference")?.runtimeProven).toBe(false);
  });

  it("rejects incomplete, duplicate and unknown runtime facts", () => {
    const incomplete = projectGovernmentIntegrationInventory(governmentIntegrationInventory, {
      readModelAvailable: true,
      items: [{ ...completeFact, lastReceiptAt: null }],
    });
    expect(incomplete.find((item) => item.id === "cnpj-cofre")?.runtimeProven).toBe(false);

    const duplicate = projectGovernmentIntegrationInventory(governmentIntegrationInventory, {
      readModelAvailable: true,
      items: [completeFact, completeFact, { ...completeFact, id: "unknown" }],
    });
    expect(duplicate.find((item) => item.id === "cnpj-cofre")?.runtimeProven).toBe(false);
    expect(duplicate.some((item) => item.id === "unknown")).toBe(false);
  });

  it("treats malformed network payloads and invalid timestamps as unavailable", () => {
    for (const items of [undefined, null, "invalid"]) {
      const result = projectGovernmentIntegrationInventory(governmentIntegrationInventory, {
        readModelAvailable: true,
        items,
      } as never);
      expect(result.every((item) => item.runtimeProven === false)).toBe(true);
    }

    const truthyAvailability = projectGovernmentIntegrationInventory(
      governmentIntegrationInventory,
      { readModelAvailable: "true", items: [completeFact] } as never,
    );
    expect(truthyAvailability.find((item) => item.id === "cnpj-cofre")?.runtimeProven).toBe(false);

    const invalidTimestamp = projectGovernmentIntegrationInventory(governmentIntegrationInventory, {
      readModelAvailable: true,
      items: [{ ...completeFact, lastReceiptAt: "not-a-date" }],
    });
    expect(invalidTimestamp.find((item) => item.id === "cnpj-cofre")?.runtimeProven).toBe(false);

    const missingFreshUntil = projectGovernmentIntegrationInventory(
      governmentIntegrationInventory,
      {
        readModelAvailable: true,
        items: [{ ...completeFact, freshness: "fresh", freshUntil: null }],
      },
    );
    expect(missingFreshUntil.find((item) => item.id === "cnpj-cofre")?.runtimeProven).toBe(false);
  });
});
