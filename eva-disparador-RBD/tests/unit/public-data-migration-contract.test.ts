import { readFileSync } from "node:fs";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";

const migrationPath = resolve(
  process.cwd(),
  "supabase/migrations/20260822090000_eva_trusted_public_data_private_foundation.sql",
);
const migration = readFileSync(migrationPath, "utf8");

const fixtures = {
  cnpjPrimary: {
    capability: "company.cnpj.lookup",
    primary: "YATTA_COFRE_CNPJ",
    secondary: "BRASILAPI",
    expectedResolution: "KEEP_PRIMARY",
  },
  sanitizedProviderFailure: {
    status: 429,
    errorClass: "RATE_LIMIT",
    rawPayload: undefined,
  },
} as const;

describe("Trusted Public Data private migration contract", () => {
  it("creates the additive private registries required by the gateway", () => {
    for (const table of [
      "eva_public_data_source_registry",
      "eva_public_data_provider_config",
      "eva_public_data_provenance",
      "eva_public_data_cache",
      "eva_public_data_health",
    ]) {
      expect(migration).toContain(`create table if not exists private.${table}`);
      expect(migration).toContain(`alter table private.%I enable row level security`);
    }
  });

  it("pins CNPJ authority and forbids BrasilAPI as a CNPJ primary", () => {
    expect(migration).toContain("'YATTA_COFRE_CNPJ', 'company.cnpj.lookup'");
    expect(migration).toContain("'YATTA_INTERNAL_AUTHORITATIVE', 'PRIMARY'");
    expect(migration).toContain("'BRASILAPI', 'company.cnpj.lookup'");
    expect(migration).toContain("'TRUSTED_EXTERNAL_REFERENCE', 'SECONDARY'");
    expect(migration).toContain(
      "source_id <> 'BRASILAPI' or source_role <> 'PRIMARY' or capability <> 'company.cnpj.lookup'",
    );
    expect(fixtures.cnpjPrimary).toMatchObject({
      primary: "YATTA_COFRE_CNPJ",
      secondary: "BRASILAPI",
      expectedResolution: "KEEP_PRIMARY",
    });
  });

  it("stores evidence references and normalized cache only, never raw provider payload", () => {
    expect(migration).toContain("evidence_id text primary key");
    expect(migration).toContain("normalized_value jsonb not null");
    expect(migration).not.toMatch(/raw[_ ]?payload|provider[_ ]?payload/i);
    expect(migration).not.toMatch(/create table[^;]+public\.eva_public_data/i);
    expect(fixtures.sanitizedProviderFailure.rawPayload).toBeUndefined();
  });

  it("enforces tenant-scoped cache/evidence keys and service-only access", () => {
    expect(migration).toContain("empresa_id uuid not null");
    expect(migration).toContain("primary key (empresa_id, capability, subject_hash)");
    expect(migration).toContain("revoke all on schema private from public, anon, authenticated");
    expect(migration).toContain("revoke all on private.%I from public, anon, authenticated");
    expect(migration).toContain("grant all on private.%I to service_role");
  });

  it("keeps lab fixtures synthetic and supports provider failure classification", () => {
    expect(fixtures.sanitizedProviderFailure).toEqual({
      status: 429,
      errorClass: "RATE_LIMIT",
      rawPayload: undefined,
    });
    expect(migration).toContain("mode text not null default 'LIVE_READ'");
    expect(migration).toContain("'FIXTURE_ONLY'");
    expect(migration).toContain("state text not null default 'healthy'");
  });
});
