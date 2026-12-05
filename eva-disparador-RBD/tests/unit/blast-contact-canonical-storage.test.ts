import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";

const readProjectFile = (path: string) => readFile(resolve(process.cwd(), path), "utf8");

describe("blast contact canonical storage", () => {
  it("enforces canonical values for new rows without rewriting unreconciled history", async () => {
    const migration = await readProjectFile(
      "supabase/migrations/20260827161454_normalize_blast_contact_destinations.sql",
    );

    expect(migration).toContain("private.eva_canonical_blast_contact_phone_strict(p_phone text)");
    expect(migration).toContain("ambiguous_whatsapp_destination_requires_ninth_digit");
    expect(migration).toContain("manual_campaign_upload");
    expect(migration).toContain("controlled_test_canary");
    expect(migration).toContain("add column if not exists source_system text");
    expect(migration).toContain("security definer");
    expect(migration).toContain("blast_contacts_phone_canonical_check");
    expect(migration).toContain("not valid");
    expect(migration).toContain("blast_contacts_campaign_canonical_phone_key");
    expect(migration).toContain("before insert or update of phone on public.blast_contacts");
    expect(migration).not.toContain("update public.blast_contacts");
  });
});
