import fs from "node:fs";
import path from "node:path";
import { describe, expect, it, vi } from "vitest";
import {
  beginInventorySync,
  finishInventorySync,
  finishReconnectAttempt,
  listReconnectCandidates,
  readProvisioningRequestState,
  recordSalvySms,
  SalvyStoreError,
  takeReconnectLease,
} from "../../supabase/functions/_shared/salvy-private-store.ts";
import { normalizeSalvyAccounts } from "../../supabase/functions/_shared/salvyAutopilot.ts";

const root = path.resolve(__dirname, "../..");
const read = (file: string) => fs.readFileSync(path.join(root, file), "utf8");

// The client double has only `rpc`: any `.schema("private")` or `.from()`
// call (406 PGRST106 in production) fails the test.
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

const runId = "9b1c7d1e-1111-4a3f-8c2a-3c3b8f0d0a01";
const sha = "a".repeat(64);
const pgrst106 = { code: "PGRST106", message: "Invalid schema: private" };

describe("Salvy inventory sync store", () => {
  it("opens the run through the begin RPC", async () => {
    const db = client({ data: { runId, duplicateSnapshot: false } });
    await expect(beginInventorySync(db, sha, "operator")).resolves.toEqual({
      runId,
      duplicateSnapshot: false,
    });
    expect(db.rpc).toHaveBeenCalledWith("eva_salvy_inventory_sync_begin", {
      p_snapshot_sha256: sha,
      p_triggered_by: "operator",
    });
    expect(db.schema).not.toHaveBeenCalled();
    expect(db.from).not.toHaveBeenCalled();
  });

  it("returns the stored counters of a duplicate snapshot", async () => {
    const stored = {
      runId,
      duplicateSnapshot: true,
      status: "completed",
      received: 3,
      created: 1,
      updated: 1,
      conflicts: 0,
      notSeen: 2,
    };
    await expect(beginInventorySync(client({ data: stored }), sha, "scheduler")).resolves.toEqual(
      stored,
    );
  });

  it("answers sync_run_persist_failed when the run cannot be opened", async () => {
    for (const db of [client({ error: pgrst106 }), client({ data: null }), client(new Error("x"))])
      await expect(beginInventorySync(db, sha, "scheduler")).rejects.toMatchObject({
        status: 500,
        code: "sync_run_persist_failed",
      });
  });

  it("sends the normalized accounts, duplicates and invalid count to the finish RPC", async () => {
    const normalized = normalizeSalvyAccounts([
      { id: "acc-1", status: "active", phoneNumber: "+5511999990001" },
      { id: "acc-1", status: "active", phoneNumber: "+5511999990001" },
      { id: "acc-2", status: "pending" },
      { status: "active" },
    ]);
    const summary = {
      runId,
      status: "partial",
      received: 3,
      created: 2,
      updated: 0,
      conflicts: 1,
      notSeen: 0,
    };
    const db = client({ data: summary });
    await expect(
      finishInventorySync(db, {
        runId,
        accounts: normalized.accounts,
        duplicateProviderResourceIds: normalized.duplicateProviderResourceIds,
        invalidCount: normalized.invalidCount,
      }),
    ).resolves.toEqual(summary);
    expect(db.rpc).toHaveBeenCalledWith("eva_salvy_inventory_sync_finish", {
      p_run_id: runId,
      p_accounts: normalized.accounts,
      p_duplicate_ids: ["acc-1"],
      p_invalid_count: 1,
    });
  });

  it("answers inventory_upsert_failed when the items cannot be stored", async () => {
    await expect(
      finishInventorySync(client({ error: { code: "23505" } }), {
        runId,
        accounts: [],
        duplicateProviderResourceIds: [],
        invalidCount: 0,
      }),
    ).rejects.toBeInstanceOf(SalvyStoreError);
  });
});

describe("Salvy webhook store", () => {
  const input = {
    providerEventId: "msg_1",
    eventType: "sms.received",
    providerResourceId: "acc-1",
    verificationCodePresent: true,
    payloadRedacted: { event: "sms.received", verificationCodePresent: true },
    bodySha256: sha,
  };

  it.each([
    "duplicate",
    "unknown_inventory_item",
    "activation_session_not_found_or_expired",
    "sms_received",
  ])("returns the %s outcome", async (outcome) => {
    const db = client({ data: { outcome } });
    await expect(recordSalvySms(db, input)).resolves.toBe(outcome);
    expect(db.rpc).toHaveBeenCalledWith("eva_salvy_webhook_record_sms", {
      p_provider_event_id: "msg_1",
      p_event_type: "sms.received",
      p_provider_resource_id: "acc-1",
      p_verification_code_present: true,
      p_payload_redacted: input.payloadRedacted,
      p_body_sha256: sha,
    });
  });

  it("answers 503 webhook_inbox_unavailable so Svix retries", async () => {
    await expect(recordSalvySms(client({ error: pgrst106 }), input)).rejects.toMatchObject({
      status: 503,
      code: "webhook_inbox_unavailable",
    });
  });
});

describe("Salvy provisioning and reconnect store", () => {
  it("reads the provisioning request state or null", async () => {
    const state = { id: runId, status: "unknown", reconciliation_marker: "marker" };
    const db = client({ data: state });
    await expect(readProvisioningRequestState(db, runId)).resolves.toEqual(state);
    expect(db.rpc).toHaveBeenCalledWith("eva_salvy_provision_request_state", {
      p_request_id: runId,
    });
    await expect(readProvisioningRequestState(client({ data: null }), runId)).resolves.toBeNull();
    await expect(
      readProvisioningRequestState(client({ error: pgrst106 }), runId),
    ).rejects.toMatchObject({ status: 503, code: "salvy_request_lookup_failed" });
  });

  it("lists reconnect candidates or fails with allocation_lookup_failed", async () => {
    const db = client({ data: [] });
    await expect(listReconnectCandidates(db)).resolves.toEqual([]);
    expect(db.rpc).toHaveBeenCalledWith("eva_salvy_reconnect_candidates", { p_limit: 50 });
    await expect(listReconnectCandidates(client({ error: pgrst106 }))).rejects.toMatchObject({
      status: 503,
      code: "allocation_lookup_failed",
    });
  });

  it("treats a missing or failed lease as not taken", async () => {
    await expect(takeReconnectLease(client({ data: true }), "a", "d")).resolves.toBe(true);
    await expect(takeReconnectLease(client({ data: false }), "a", "d")).resolves.toBe(false);
    await expect(takeReconnectLease(client({ error: pgrst106 }), "a", "d")).resolves.toBe(false);
  });

  it("closes the attempt with its result", async () => {
    const db = client({ data: 1 });
    await expect(finishReconnectAttempt(db, "a", "d", "requires_operator")).resolves.toBe(true);
    expect(db.rpc).toHaveBeenCalledWith("eva_salvy_reconnect_finish", {
      p_allocation_id: "a",
      p_device_id: "d",
      p_result: "requires_operator",
    });
    await expect(
      finishReconnectAttempt(client({ error: pgrst106 }), "a", "d", "succeeded"),
    ).resolves.toBe(false);
  });
});

describe("Salvy Edge Functions use the store", () => {
  it.each([
    ["salvy-inventory-sync", ["beginInventorySync(", "finishInventorySync("]],
    ["salvy-webhook", ["recordSalvySms("]],
    ["salvy-provisioning", ["readProvisioningRequestState("]],
    [
      "salvy-reconnect",
      ["listReconnectCandidates(", "takeReconnectLease(", "finishReconnectAttempt("],
    ],
  ])("%s calls the RPCs instead of the private schema", (name, calls) => {
    const source = read(`supabase/functions/${name}/index.ts`);
    expect(source).not.toMatch(/\.schema\(/);
    for (const call of calls) expect(source).toContain(call);
  });

  it("migration keeps every RPC definer-only for service_role", () => {
    const sql = read("supabase/migrations/20261020230000_eva_salvy_private_rpc.sql");
    const functions = [
      "eva_salvy_inventory_sync_begin(text, text)",
      "eva_salvy_inventory_sync_finish(uuid, jsonb, text[], integer)",
      "eva_salvy_webhook_record_sms(text, text, text, boolean, jsonb, text)",
      "eva_salvy_provision_request_state(uuid)",
      "eva_salvy_reconnect_candidates(integer)",
      "eva_salvy_reconnect_lease(uuid, uuid)",
      "eva_salvy_reconnect_finish(uuid, uuid, text)",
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
