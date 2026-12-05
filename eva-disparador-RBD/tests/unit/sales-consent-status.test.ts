import { describe, expect, it, vi } from "vitest";
import { resolveSalesConsentStatus } from "../../supabase/functions/_shared/sales-consent";

function suppressionDb(data: { id: string } | null, error: unknown = null) {
  const filters: Array<[string, unknown]> = [];
  const query = {
    select: vi.fn(() => query),
    eq: vi.fn((column: string, value: unknown) => {
      filters.push([column, value]);
      return query;
    }),
    in: vi.fn((column: string, value: unknown) => {
      filters.push([column, value]);
      return query;
    }),
    limit: vi.fn(() => query),
    maybeSingle: vi.fn(async () => ({ data, error })),
  };
  return {
    db: { from: vi.fn(() => query) },
    filters,
    query,
  };
}

describe("sales consent status", () => {
  it("uses tenant scoped canonical suppression for an inbound opt-out", async () => {
    const { db, filters, query } = suppressionDb({ id: "suppression-test" });
    const status = await resolveSalesConsentStatus(db, "empresa-test", "+55 (11) 99999-9999");

    expect(status).toBe("revoked");
    expect(db.from).toHaveBeenCalledWith("crm_contact_suppressions");
    expect(filters).toContainEqual(["empresa_id", "empresa-test"]);
    expect(filters).toContainEqual(["active", true]);
    expect(filters).toContainEqual(["destination_hash", expect.stringMatching(/^[0-9a-f]{64}$/)]);
    expect(query.in).toHaveBeenCalledWith("channel", ["all", "whatsapp"]);
  });

  it("distinguishes an explicit empty suppression result from an unavailable lookup", async () => {
    const empty = suppressionDb(null);
    const failed = suppressionDb(null, new Error("synthetic database failure"));
    expect(await resolveSalesConsentStatus(empty.db, "empresa-test", "5511999999999")).toBe(
      "not_revoked",
    );
    expect(await resolveSalesConsentStatus(failed.db, "empresa-test", "5511999999999")).toBe(
      "unknown",
    );
    expect(await resolveSalesConsentStatus(empty.db, null, "5511999999999")).toBe("unknown");
  });
});
