import { createClient } from "https://esm.sh/@supabase/supabase-js@2.49.4";
import { normalizeSalvyAccounts, type NormalizedSalvyAccount } from "../_shared/salvyAutopilot.ts";
import { requireInternalOrServiceRoleRequest } from "../_shared/request-security.ts";
import { salvyRequest } from "../_shared/salvy.ts";
import {
  beginInventorySync,
  finishInventorySync,
  SalvyStoreError,
} from "../_shared/salvy-private-store.ts";
import { sha256Hex } from "../_shared/hash.ts";

class HttpError extends Error {
  constructor(
    readonly status: number,
    readonly code: string,
    message: string,
  ) {
    super(message);
  }
}

function env(name: string): string {
  const value = Deno.env.get(name)?.trim();
  if (!value) throw new HttpError(500, "missing_configuration", `Missing ${name}.`);
  return value;
}

function db() {
  return createClient(env("SUPABASE_URL"), env("SUPABASE_SERVICE_ROLE_KEY"));
}

function json(status: number, body: unknown): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "content-type": "application/json; charset=utf-8" },
  });
}

function canonicalSnapshot(accounts: NormalizedSalvyAccount[]): string {
  return JSON.stringify(
    accounts
      .map((account) => ({
        providerResourceId: account.providerResourceId,
        e164: account.e164,
        name: account.name,
        providerStatus: account.providerStatus,
        lifecycleStatus: account.lifecycleStatus,
        canceledAt: account.canceledAt,
        cancelReason: account.cancelReason,
        costCenter: account.costCenter,
        employeeId: account.employeeId,
        customFields: account.customFields,
      }))
      .sort((left, right) => left.providerResourceId.localeCompare(right.providerResourceId)),
  );
}

Deno.serve(async (request) => {
  try {
    if (request.method !== "POST")
      throw new HttpError(405, "method_not_allowed", "Método não permitido.");
    await requireInternalOrServiceRoleRequest(request);

    const service = db();
    const providerPayload = await salvyRequest("");
    const normalized = normalizeSalvyAccounts(providerPayload);
    const snapshot = canonicalSnapshot(normalized.accounts);
    const snapshotSha256 = await sha256Hex(snapshot);

    // Run, items, not-seen marking and counters live in private tables; the
    // RPCs keep the run idempotent by (source, snapshot_sha256).
    const begin = await beginInventorySync(
      service,
      snapshotSha256,
      request.headers.get("x-eva-triggered-by") === "operator" ? "operator" : "scheduler",
    );
    if (begin.duplicateSnapshot) {
      return json(200, {
        ok: true,
        runId: begin.runId,
        status: begin.status,
        received: begin.received,
        created: begin.created,
        updated: begin.updated,
        conflicts: begin.conflicts,
        notSeen: begin.notSeen,
        duplicateSnapshot: true,
        readOnlyProviderOperation: true,
      });
    }

    const run = await finishInventorySync(service, {
      runId: begin.runId,
      accounts: normalized.accounts,
      duplicateProviderResourceIds: normalized.duplicateProviderResourceIds,
      invalidCount: normalized.invalidCount,
    });

    return json(200, {
      ok: true,
      runId: run.runId,
      status: run.status,
      received: run.received,
      created: run.created,
      updated: run.updated,
      conflicts: run.conflicts,
      notSeen: run.notSeen,
      readOnlyProviderOperation: true,
    });
  } catch (error) {
    const safe =
      error instanceof HttpError || error instanceof SalvyStoreError
        ? error
        : new HttpError(
            500,
            "salvy_inventory_sync_failed",
            "Falha segura ao sincronizar o inventário Salvy.",
          );
    return json(safe.status, { ok: false, error: safe.code, message: safe.message });
  }
});
