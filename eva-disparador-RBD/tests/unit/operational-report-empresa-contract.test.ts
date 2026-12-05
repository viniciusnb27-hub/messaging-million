import { describe, expect, it } from "vitest";
import { readFile } from "node:fs/promises";
import { resolve } from "node:path";

const readProjectFile = (path: string) => readFile(resolve(process.cwd(), path), "utf8");

describe("get_operational_report empresa contract", () => {
  it("requires an empresa-scoped overload and leaves the legacy overload fail-closed", async () => {
    const migration = await readProjectFile(
      "supabase/migrations/20260817144412_scope_operational_report_by_empresa.sql",
    );
    expect(migration).toContain("p_empresa_id uuid");
    expect(migration).toContain("empresa scope is required for operational reporting");
    expect(migration).toContain("private.crm_has_empresa_access(p_empresa_id)");
    expect(migration).toMatch(
      /p_empresa_id uuid,[\s\S]*?security definer[\s\S]*?set search_path = ''/,
    );
  });

  it("scopes every report source and filter option to the requested empresa", async () => {
    const migration = await readProjectFile(
      "supabase/migrations/20260817144412_scope_operational_report_by_empresa.sql",
    );
    expect(migration).toContain("campaign.empresa_id = p_empresa_id");
    expect(migration).toContain("conversation.empresa_id = p_empresa_id");
    expect(migration).toContain(
      "campaign.empresa_id = p_empresa_id and campaign.agent_id = agent.id",
    );
    expect(migration).toContain(
      "campaign.empresa_id = p_empresa_id and campaign.device_id = device.id",
    );
  });

  it("keeps Dashboard and WhatsApp reports on the scoped contract, while e-mail remains separate", async () => {
    const dashboard = await readProjectFile("src/pages/Dashboard.tsx");
    const reports = await readProjectFile("src/hooks/useReports.ts");
    const presets = await readProjectFile("supabase/functions/report-presets/index.ts");

    expect(dashboard).toContain("p_empresa_id: empresaId");
    expect(reports).toContain("useEvaV11Runtime");
    expect(reports).toContain('filters.channel === "email" ? "get_email_operational_report"');
    expect(reports).toContain("empresa_context_required");
    expect(presets).toContain("p_empresa_id: empresaId");
    expect(presets).toContain("Este relatório salvo não possui uma operação válida.");
  });

  it("never renders metrics loaded for a previous empresa during an operation switch", async () => {
    const dashboard = await readProjectFile("src/pages/Dashboard.tsx");

    expect(dashboard).toContain("const requestVersion = useRef(0)");
    expect(dashboard).toContain("requestId !== requestVersion.current");
    expect(dashboard).toContain("loadedEmpresaId !== empresaId");
    expect(dashboard).toContain("setStats(emptyStats)");
    expect(dashboard).toContain("setLastUpdated(null)");
  });
});
