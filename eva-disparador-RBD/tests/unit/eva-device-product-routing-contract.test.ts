import { describe, expect, it } from "vitest";
import { readFileSync } from "node:fs";
import { resolve } from "node:path";

const migration = readFileSync(
  resolve(process.cwd(), "supabase/migrations/20260909103000_eva_device_product_routing.sql"),
  "utf8",
);

describe("EVA device product routing contract", () => {
  it("keeps unclassified legacy devices fail-closed and exposes a governed assignment command", () => {
    expect(migration).toContain("add column if not exists product_key text");
    expect(migration).toContain("having count(distinct pipeline.product_key) = 1");
    expect(migration).toContain("and assignment.product_key is null");
    expect(migration).toContain("create or replace function public.eva_set_device_product");
    expect(migration).toContain("private.eva_is_c_level_owner");
    expect(migration).toContain("device.product.assigned");
    expect(migration).toContain("'DEVICE_PRODUCT_ASSIGNED'");
    expect(migration).toContain("on conflict (code) do update set active = true");
    expect(migration).not.toContain("errcode = '409'");
    expect(migration).toContain("errcode = '55000'");
  });

  it("requires campaign and fallback inbound routes to match the chip product", () => {
    expect(migration).toContain("device_product_mismatch");
    expect(migration).toContain("x.product_key is distinct from v_campaign_product");
    expect(migration).toContain("assignment.product_key=pipeline.product_key");
    expect(migration).toContain("spontaneous_receptive_product_fallback");
  });
});
