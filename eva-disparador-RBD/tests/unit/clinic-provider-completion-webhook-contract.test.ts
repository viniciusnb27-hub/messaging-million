import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";

const read = (path: string) => readFile(resolve(process.cwd(), path), "utf8");

describe("clinic completion signed webhook release contract", () => {
  it("keeps the function inventory, public gateway setting, and candidate manifest aligned", async () => {
    const [config, inventory, manifest] = await Promise.all([
      read("supabase/config.toml"),
      read("supabase/functions/inventory.extensions.json"),
      read("docs/releases/eva-clinic-provider-completion-webhook-manifest-20260919.json"),
    ]);
    expect(config).toContain("[functions.eva-clinic-provider-completion-webhook]");
    expect(config).toContain(
      "[functions.eva-clinic-provider-completion-webhook]\nverify_jwt = false",
    );
    expect(inventory).toContain('"eva-clinic-provider-completion-webhook"');
    expect(manifest).toContain('"productionMutationAuthorized": false');
    expect(manifest).toContain('"externalEffects": false');
  });

  it("keeps provider event idempotency and receipt creation behind the completed appointment RPC", async () => {
    const migration = await read(
      "supabase/migrations/20260919140508_eva_clinic_provider_completion_webhook.sql",
    );
    expect(migration).toContain("provider_event_id text not null unique");
    expect(migration).toContain("pg_advisory_xact_lock");
    expect(migration).toContain("eva_clinic_provider_completion_record(");
    expect(migration).toContain("auth.role() is distinct from 'service_role'");
    expect(migration).toContain(
      "grant execute on function public.eva_clinic_provider_completion_webhook_receive",
    );
    const completionRecord = await read(
      "supabase/migrations/20260919133822_eva_patient_completed_consultation_first_access.sql",
    );
    expect(completionRecord).toContain("and a.status = 'completed'");
  });

  it("rejects a mismatched provider reference before receipt recording or event-id persistence", async () => {
    const guard = await read(
      "supabase/migrations/20260919141352_eva_clinic_provider_completion_reference_guard.sql",
    );
    const referenceProof = guard.indexOf(
      "select r.provider_reference into v_request_provider_reference",
    );
    const mismatchReturn = guard.indexOf(
      "return jsonb_build_object('outcome', 'NOT_COMPLETED', 'replayed', false);",
    );
    const receiptWriter = guard.indexOf(
      "v_result := public.eva_clinic_provider_completion_record(",
    );
    const durableEvent = guard.indexOf(
      "insert into private.eva_clinic_provider_completion_webhook_events",
    );

    expect(guard).toContain("v_request_provider_reference <> btrim(p_provider_reference)");
    expect(referenceProof).toBeGreaterThan(-1);
    expect(mismatchReturn).toBeGreaterThan(referenceProof);
    expect(receiptWriter).toBeGreaterThan(mismatchReturn);
    expect(durableEvent).toBeGreaterThan(receiptWriter);
  });
});
