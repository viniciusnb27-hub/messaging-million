import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";
import {
  MOBIMEDICAL_MONTHLY_COMMISSION_INSTALLMENTS,
  MOBIMEDICAL_RESELLER_REFERENCE_TERM_MONTHS,
  MOBIMEDICAL_RESELLER_SHARE_BPS,
  MOBIMEDICAL_SELLER_COMMISSION_RATE_BPS,
  MOBIMEDICAL_SELLER_COMMISSION_THRESHOLD_CENTS,
} from "../../supabase/functions/_shared/mobimedical-reseller-policy.ts";

describe("comissão por produto: semente da MobiMedical", () => {
  it("é igual às constantes que o cálculo atual usa", async () => {
    const migration = await readFile(
      resolve(process.cwd(), "supabase/migrations/20261023130900_eva_product_commission.sql"),
      "utf8",
    );
    const seed = migration.match(
      /select product\.id, '20261004', date '2026-10-04', (\d+), (\d+), (\d+), (\d+), (\d+), 'reseller_share_only'/,
    );
    expect(seed).not.toBeNull();
    const [, share, threshold, rate, installments, term] = (seed ?? []).map(Number);
    expect(share).toBe(MOBIMEDICAL_RESELLER_SHARE_BPS);
    expect(threshold).toBe(MOBIMEDICAL_SELLER_COMMISSION_THRESHOLD_CENTS);
    expect(rate).toBe(MOBIMEDICAL_SELLER_COMMISSION_RATE_BPS);
    expect(installments).toBe(MOBIMEDICAL_MONTHLY_COMMISSION_INSTALLMENTS);
    expect(term).toBe(MOBIMEDICAL_RESELLER_REFERENCE_TERM_MONTHS);
  });
});
