import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";

const migration = readFileSync(
  "supabase/migrations/20261017000100_eva_franchise_share_lsx_basis.sql",
  "utf8",
);

describe("franchise share LSX basis", () => {
  it("computes 30% of received minus reference tax minus lives x LSX, never below zero", () => {
    expect(migration).toContain(
      "v_tax := round(v_receivable.gross_amount_cents*v_tax_ref.rate_bps/10000.0)::bigint;",
    );
    expect(migration).toContain("v_lsx := v_lives::bigint*v_ref.cost_per_life_cents;");
    expect(migration).toContain(
      "v_base := greatest(v_receivable.gross_amount_cents-v_tax-v_lsx,0);",
    );
    expect(migration).toContain("v_share := round(v_base*3000/10000.0)::bigint;");
  });

  it("fails closed without lives evidence, an LSX reference or a tax reference", () => {
    expect(migration).toMatch(/if v_lives is null or v_lives <= 0 then return null; end if;/);
    expect(migration).toMatch(
      /order by r\.effective_from desc,r\.created_at desc limit 1;\s+if not found then return null; end if;/,
    );
    expect(migration).toMatch(
      /order by t\.effective_from desc limit 1;\s+if not found then return null; end if;/,
    );
    // Writers: the owner-only register commands plus one owner-approved seed each.
    expect(
      migration.match(/insert into private\.eva_franchise_lsx_cost_references\(/g),
    ).toHaveLength(2);
    expect(migration.match(/insert into private\.eva_franchise_tax_references\(/g)).toHaveLength(2);
  });

  it("seeds only the owner-approved MobiMedical references from 2026-10-16", () => {
    const seed = migration.slice(migration.indexOf("do $$"));
    expect(seed).toContain("v_from date := date '2026-10-16';");
    expect(seed).toContain("1550,v_from");
    expect(seed).toContain("'UNDER_500',0,499,690,v_from");
    // Seeds nothing unless exactly one company holds the MobiMedical catalogue.
    expect(seed).toMatch(
      /where t\.catalog_version='mobimedical-20261007-v2';\s+if v_count<>1 then return; end if;/,
    );
    expect(seed).toContain("if v_owner is null then return; end if;");
  });

  it("freezes a snapshot and never charges the LSX minimum gap to the franchise", () => {
    expect(migration).toContain("'lsxMinimumGap','mobimedical_cost_not_deducted'");
    expect(migration).toContain("on conflict(business_unit_id,payment_id) do nothing");
  });

  it("keeps the #426 posting, close and payout gates untouched", () => {
    for (const fn of [
      "eva_finance_post_franchise_share",
      "eva_franchise_calculate_month_close",
      "eva_franchise_submit_month_close",
      "eva_finance_block_unverified_franchise_wallet_credit",
    ]) {
      expect(migration).not.toContain(`function private.${fn}`);
      expect(migration).not.toContain(`function public.${fn}`);
    }
  });
});
