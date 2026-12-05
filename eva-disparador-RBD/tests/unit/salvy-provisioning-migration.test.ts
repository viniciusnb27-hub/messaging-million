import { readFileSync } from "node:fs";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";

const migration = readFileSync(
  resolve(process.cwd(), "supabase/migrations/20261015060100_salvy_provisioning_requests.sql"),
  "utf8",
);

function functionBody(name: string): string {
  const start = migration.indexOf(`create or replace function public.${name}(`);
  if (start < 0) throw new Error(`missing migration function: ${name}`);
  const bodyStart = migration.indexOf("as $$", start);
  const end = migration.indexOf("$$;", bodyStart);
  if (bodyStart < 0 || end < 0) throw new Error(`invalid SQL function body: ${name}`);
  return migration.slice(bodyStart, end);
}

describe("Salvy provisioning SQL safeguards", () => {
  it("checks both active C-Level ownership and Salvy capability inside the approval RPC", () => {
    const body = functionBody("eva_salvy_provision_batch_approve");
    expect(body).toContain("private.eva_is_c_level_owner(v_user)");
    expect(body).toContain(
      "private.eva_has_capability(v_batch.empresa_id, 'integrations.salvy.manage', v_user)",
    );
  });

  it("serializes duplicate idempotency keys before reading the existing batch", () => {
    const body = functionBody("eva_salvy_provision_batch");
    const lockAt = body.indexOf("pg_advisory_xact_lock");
    const lookupAt = body.indexOf("select * into v_batch");
    expect(lockAt).toBeGreaterThan(-1);
    expect(lookupAt).toBeGreaterThan(lockAt);
    expect(body).toContain("'replayed', true");
    expect(body).toContain("v_batch.request_payload <> p_requests");
  });

  it("keeps unknown and dispatching provisioning blocked account-wide until reconciliation", () => {
    const body = functionBody("eva_salvy_provision_batch");
    expect(body).toContain("Account-wide by design");
    expect(body).toContain("where status in ('unknown', 'dispatching')");
    expect(body).toContain("Uncertain Salvy provisioning must be reconciled before a new request");
  });
});
