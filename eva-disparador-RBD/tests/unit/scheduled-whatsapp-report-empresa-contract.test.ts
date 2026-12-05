import { describe, expect, it } from "vitest";
import { readFile } from "node:fs/promises";
import { resolve } from "node:path";

const readProjectFile = (path: string) => readFile(resolve(process.cwd(), path), "utf8");

describe("scheduled WhatsApp report empresa contract", () => {
  it("uses the explicit empresa overload and keeps the e-mail contract separate", async () => {
    const migration = await readProjectFile(
      "supabase/migrations/20260817144519_scope_scheduled_whatsapp_report_by_empresa.sql",
    );
    const worker = await readProjectFile("supabase/functions/report-delivery-worker/index.ts");

    expect(migration).toContain("p_empresa_id uuid");
    expect(migration).toContain("get_scheduled_report_snapshot(uuid, uuid, text, jsonb)");
    expect(migration).not.toContain("get_scheduled_report_snapshot(uuid, text, jsonb, uuid)");
    expect(migration).toContain("empresa scope is required for scheduled WhatsApp reports");
    expect(migration).toContain("membership.empresa_id = p_empresa_id");
    expect(migration).toContain("campaign.empresa_id = p_empresa_id");
    expect(migration).toContain("p_channel <> 'email'");
    expect(worker).toContain("p_empresa_id: empresaId");
    expect(worker).toContain('typedPreset.channel === "email"');
  });
});
