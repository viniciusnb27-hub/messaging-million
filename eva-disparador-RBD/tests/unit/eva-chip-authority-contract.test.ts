import { readFile } from "node:fs/promises";
import { describe, expect, it } from "vitest";

const root = process.cwd();

async function readProjectFile(path: string) {
  return readFile(`${root}/${path}`, "utf8");
}

describe("MobiMedical chip authority contract", () => {
  it("moves the approved legacy inventory to tenant authority without creating an effect path", async () => {
    const migration = await readProjectFile(
      "supabase/migrations/20260823200917_eva_chip_warmups_mobimedical_authority.sql",
    );

    expect(migration).toContain("8669ed16-61bf-41e1-a95a-35d27ea2972e");
    expect(migration).toContain("06d24af6-bdd7-486e-93a8-8911a6851054");
    expect(migration).toContain("expected exactly 7 reviewed legacy chip rows");
    expect(migration).toContain("private.chip_warmup_credentials");
    expect(migration).toContain("chip.warmup.migrated_to_mobimedical_authority");
    expect(migration).not.toContain("insert into public.devices");
    expect(migration).not.toContain("insert into public.device_empresa_assignments");
  });

  it("keeps browser reads tenant-scoped and strips legacy credential columns", async () => {
    const migration = await readProjectFile(
      "supabase/migrations/20260823200917_eva_chip_warmups_mobimedical_authority.sql",
    );

    expect(migration).toContain("drop column if exists token");
    expect(migration).toContain("drop column if exists api_url");
    expect(migration).toContain(
      "private.eva_has_capability(empresa_id, 'integrations.read', auth.uid())",
    );
    expect(migration).toContain("revoke all on public.chip_warmups from anon, authenticated");
    expect(migration).toContain(
      "grant select (id, empresa_id, provider, instance_name, status, created_at)",
    );
  });

  it("the Chips actions never see provider URLs or tokens and only talk to automind-warmup", async () => {
    const card = await readProjectFile("src/components/eva/ChipCard.tsx");
    const dialog = await readProjectFile("src/components/eva/ChipActionDialog.tsx");
    const actions = await readProjectFile("src/lib/eva/chips-actions.ts");
    const client = await readProjectFile("src/lib/eva/warmup-client.ts");

    for (const source of [card, dialog, actions]) {
      expect(source).not.toContain("api_url");
      expect(source).not.toContain("token");
      expect(source).not.toContain("functions.invoke");
    }
    expect(client).toContain('supabase.functions.invoke("automind-warmup"');
    expect(client).not.toContain('invoke("warmup-engine"');
    expect(client).not.toContain("api_url");
    expect(client).not.toMatch(/instance_token|admin_token/);
    expect(dialog).toContain("nenhuma mensagem dele vira lead");
  });

  it("keeps the legacy endpoint authenticated and provider-inert", async () => {
    const functionSource = await readProjectFile("supabase/functions/chip-warmup/index.ts");

    expect(functionSource).toContain("await requireUser(request)");
    expect(functionSource).toContain('code: "external_effects_off"');
    expect(functionSource).not.toMatch(/\bfetch\s*\(/);
    expect(functionSource).not.toContain("token:");
    expect(functionSource).not.toContain("api_url");
  });
});
