import fs from "node:fs";
import path from "node:path";
import { describe, expect, it, vi } from "vitest";
import {
  chipPipelineInventoryPhone,
  privateWebhookReceipts,
  publicDataRuntimeRows,
} from "../../supabase/functions/_shared/chip-integration-private-store.ts";

const root = path.resolve(__dirname, "../..");
const read = (file: string) => fs.readFileSync(path.join(root, file), "utf8");

// Only `rpc`: a `.schema("private")` or `.from()` call (406 PGRST106 in
// production) fails the test.
function client(result: { data?: unknown; error?: unknown } | Error) {
  const rpc = vi.fn(async () => {
    if (result instanceof Error) throw result;
    return { data: result.data ?? null, error: result.error ?? null };
  });
  const forbidden = () => {
    throw new Error("private schema is not exposed by PostgREST");
  };
  return { rpc, schema: vi.fn(forbidden), from: vi.fn(forbidden) };
}

const id = "0c7d2b0e-5d1f-4b8e-9a3e-0e6f2c1a9b01";
const pgrst106 = { code: "PGRST106", message: "Invalid schema: private" };

describe("chip pipeline phone hint", () => {
  it("reads the Salvy number through the RPC", async () => {
    const db = client({ data: "+5511900000001" });
    await expect(chipPipelineInventoryPhone(db, id)).resolves.toEqual({
      phone: "+5511900000001",
      error: null,
    });
    expect(db.rpc).toHaveBeenCalledWith("eva_chip_pipeline_inventory_phone", {
      p_inventory_item_id: id,
    });
    expect(db.schema).not.toHaveBeenCalled();
  });

  it("falls back to no hint with a clear code when the RPC fails", async () => {
    await expect(chipPipelineInventoryPhone(client({ error: pgrst106 }), id)).resolves.toEqual({
      phone: undefined,
      error: "chip_pipeline_phone_lookup_failed",
    });
    await expect(chipPipelineInventoryPhone(client({ data: null }), id)).resolves.toEqual({
      phone: undefined,
      error: null,
    });
  });
});

describe("private webhook receipts", () => {
  it("maps each source and keeps per-source availability", async () => {
    const db = client({
      data: {
        asaas: { at: "2026-10-19T12:00:00+00:00", available: true },
        salvy: { at: null, available: true },
        lsx: { at: null, available: false },
      },
    });
    await expect(privateWebhookReceipts(db, id)).resolves.toEqual({
      asaas: { at: "2026-10-19T12:00:00+00:00", available: true },
      salvy: { at: null, available: true },
      lsx: { at: null, available: false },
    });
    expect(db.rpc).toHaveBeenCalledWith("eva_integration_private_webhook_receipts", {
      p_empresa_id: id,
    });
  });

  it("reports every source unavailable when the RPC fails", async () => {
    const unavailable = { at: null, available: false };
    await expect(privateWebhookReceipts(client({ error: pgrst106 }), id)).resolves.toEqual({
      asaas: unavailable,
      salvy: unavailable,
      lsx: unavailable,
    });
  });
});

describe("public data runtime rows", () => {
  it("returns provenance and cache rows", async () => {
    const provenance = [{ capability: "company.cnpj.lookup", source_id: "YATTA_COFRE_CNPJ" }];
    const db = client({ data: { provenance, cache: [] } });
    await expect(publicDataRuntimeRows(db, id)).resolves.toEqual({ provenance, cache: [] });
    expect(db.rpc).toHaveBeenCalledWith("eva_public_data_runtime_rows", { p_empresa_id: id });
  });

  it("returns null so the read model is reported unavailable", async () => {
    await expect(publicDataRuntimeRows(client({ error: pgrst106 }), id)).resolves.toBeNull();
  });
});

describe("Edge Functions use the store", () => {
  it.each([
    ["chip-pipeline", "chipPipelineInventoryPhone(service, run.inventoryItemId)"],
    ["integration-connection-check", "privateWebhookReceipts(service, empresaId)"],
    ["integration-readiness", "publicDataRuntimeRows(serviceClient, empresaId)"],
  ])("%s calls the RPC instead of the private schema", (name, call) => {
    const source = read(`supabase/functions/${name}/index.ts`);
    expect(source).not.toMatch(/\.schema\(\s*["'`]private/);
    expect(source).toContain(call);
  });

  it("migration keeps every RPC definer-only for service_role", () => {
    const sql = read("supabase/migrations/20261020230100_eva_chip_integracoes_private_rpc.sql");
    const functions = [
      "eva_chip_pipeline_inventory_phone(uuid)",
      "eva_integration_private_webhook_receipts(uuid)",
      "eva_public_data_runtime_rows(uuid)",
    ];
    for (const fn of functions) {
      expect(sql).toContain(
        `revoke all on function public.${fn} from public, anon, authenticated;`,
      );
      expect(sql).toContain(`grant execute on function public.${fn} to service_role;`);
    }
    expect(sql.match(/security definer/g)).toHaveLength(functions.length);
    expect(sql.match(/set search_path = ''/g)).toHaveLength(functions.length);
    expect(sql).not.toMatch(/grant [^;]* to (anon|authenticated)/);
  });
});
