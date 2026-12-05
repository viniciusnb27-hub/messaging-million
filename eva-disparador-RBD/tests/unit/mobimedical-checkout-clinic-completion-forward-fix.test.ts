import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";

const migration = () =>
  readFile(
    resolve(
      process.cwd(),
      "supabase/migrations/20260922122133_mobimedical_checkout_tenant_authorization_and_clinic_completion.sql",
    ),
    "utf8",
  );

describe("MobiMedical checkout and clinic completion forward fix", () => {
  it("keeps release migrations explicit and aligned with the backend package", async () => {
    const release = JSON.parse(
      await readFile(
        resolve(
          process.cwd(),
          "docs/eden/specs/eva-mobimedical-commercial-closure-edge-release-20260922.json",
        ),
        "utf8",
      ),
    );
    const backend = JSON.parse(
      await readFile(
        resolve(process.cwd(), "docs/eden/specs/eva-pr156-backend-substrate-package-20260819.json"),
        "utf8",
      ),
    );
    const prefixes = release.domains.mobimedical_commercial_closure_20260922.migrationsPrefix;
    expect(prefixes).toEqual([
      "20260922122109",
      "20260922122133",
      "20260922122506",
      "20260922162136",
      "20260922182936",
    ]);
    const packaged = Object.values(backend.domains).flatMap(
      (domain: any) => domain.migrationsPrefix ?? [],
    );
    expect(packaged).toEqual(expect.arrayContaining(prefixes));
    expect(release.applyPolicy.providerActivationForbidden).toBe(true);
    expect(release.applyPolicy.pruningRemoteFunctionsForbidden).toBe(true);
  });

  it("uses a service-only checkout authorization context before provider dispatch", async () => {
    const sql = await migration();
    expect(sql).toContain("eva_finance_accepted_sale_checkout_authorization_context");
    expect(sql).toContain("private.eva_finance_sale_actor_allowed");
    expect(sql).toContain("from public, anon, authenticated");
    expect(sql).toContain("to service_role");
  });

  it("breaks the completion circularity atomically and preserves replay proof", async () => {
    const sql = await migration();
    expect(sql).toContain("and a.status in ('confirmed', 'completed')");
    expect(sql).toContain("set status = 'completed'");
    expect(sql).toContain("v_receipt.completed_at = p_completed_at");
    expect(sql).toContain("clinic_provider_completion_conflict");
    expect(sql).toContain("clinic-provider-completion:' || v_request.id::text");
    expect(sql).not.toContain("guest_state = 'FIRST_CONSULTATION_PENDING'");
    expect(sql).not.toContain("and expires_at > now()");
  });
});
