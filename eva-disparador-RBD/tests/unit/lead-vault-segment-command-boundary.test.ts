import { describe, expect, it } from "vitest";
import {
  createLeadVaultSegment,
  listLeadVaultSegments,
} from "@/lib/eva/lead-vault/segment-service";
import type { LeadVaultFilters } from "@/lib/eva/lead-vault/types";
const filters: LeadVaultFilters = {
  source: "IFOOD",
  activeOnly: true,
  mei: "NO",
  ifood: "YES",
  market: "FOOD_SERVICE",
  cnae: "",
  phone: "VALID_MOBILE",
  uf: "ALL",
  city: "",
  contactState: "NEVER_CONTACTED",
  fit: "HIGH",
};
const context = { empresaId: "empresa-1", userId: "user-1", ownerCLevel: true as const };
function db() {
  const row = {
    id: "segment-1",
    empresa_id: "empresa-1",
    name: "iFood",
    description: null,
    channel: "whatsapp" as const,
    filters,
    active: true,
    created_by: "user-1",
  };
  return {
    from: () => ({
      select: () => ({ eq: () => ({ order: async () => ({ data: [row], error: null }) }) }),
      insert: (input: Record<string, unknown>) => ({
        select: () => ({ single: async () => ({ data: { ...row, ...input }, error: null }) }),
      }),
    }),
  } as never;
}
describe("Lead Vault governed segment boundary", () => {
  it("persists effects-off tenant input", async () => {
    const result = await createLeadVaultSegment(db(), context, {
      name: " iFood ",
      filters,
      schemaVersion: 1,
      externalEffects: false,
    });
    expect(result.name).toBe("iFood");
    expect(result.filters).toMatchObject({ schemaVersion: 1, externalEffects: false });
  });
  it("rejects missing context and external effects", async () => {
    await expect(
      createLeadVaultSegment(
        db(),
        { ...context, ownerCLevel: false as never },
        { name: "valid", filters, schemaVersion: 1, externalEffects: false },
      ),
    ).rejects.toThrow("LEAD_VAULT_CONTEXT_REQUIRED");
    await expect(
      createLeadVaultSegment(db(), context, {
        name: "valid",
        filters,
        schemaVersion: 1,
        externalEffects: true as never,
      }),
    ).rejects.toThrow("LEAD_VAULT_CONTRACT_REQUIRED");
  });
  it("rejects invalid channel and oversized description before persistence", async () => {
    await expect(
      createLeadVaultSegment(db(), context, {
        name: "valid",
        filters,
        schemaVersion: 1,
        externalEffects: false,
        channel: "sms" as never,
      }),
    ).rejects.toThrow("LEAD_VAULT_SEGMENT_CHANNEL_INVALID");
    await expect(
      createLeadVaultSegment(db(), context, {
        name: "valid",
        filters,
        schemaVersion: 1,
        externalEffects: false,
        description: "x".repeat(501),
      }),
    ).rejects.toThrow("LEAD_VAULT_SEGMENT_DESCRIPTION_INVALID");
  });
  it("lists through tenant-scoped boundary", async () => {
    expect((await listLeadVaultSegments(db(), context))[0].empresa_id).toBe("empresa-1");
  });
});
