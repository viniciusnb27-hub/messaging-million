import { readFileSync } from "node:fs";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";

const read = (relativePath: string) => readFileSync(resolve(process.cwd(), relativePath), "utf8");

describe("MobiMedical CRM archive UI release contract", () => {
  it("redirects the retired route and keeps the page file for a reversible comeback", () => {
    const app = read("src/App.tsx");
    const shell = read("src/components/eva/CrmWorkspaceShell.tsx");
    const protectedRoute = read("src/components/ProtectedRoute.tsx");
    expect(app).toContain('path="/crm/mobimedical-archive"');
    // Pedido 27 (26/10): a tela saiu; a rota redireciona e o menu não tem mais o Reinício.
    expect(app).not.toContain("<MobiMedicalLeadArchivePage />");
    expect(app).toContain('HIDDEN_PLACEHOLDER_WORKSPACES["/crm/mobimedical-archive"]');
    expect(shell).not.toContain("Reinício MobiMedical");
    expect(protectedRoute).toContain('"/crm/mobimedical-archive"');
  });

  it("invokes the preview only on demand and checks the live auth identity before both RPCs", () => {
    const page = read("src/pages/MobiMedicalLeadArchivePage.tsx"); // código guardado
    expect(page).toContain("async function createPreview()");
    expect(page).toContain("supabase.auth.getUser()");
    expect(page).toContain('"eva_crm_mobimedical_lead_archive_preview"');
    expect(page).toContain('"eva_crm_mobimedical_lead_archive_for_actor"');
    expect(page).toContain("user.id !== previewSnapshot.actorUserId");
    expect(page).not.toContain("useEffect(");
    expect(page).not.toMatch(/\.from\(["']crm_leads["']\)/);
  });

  it("publishes app-only with every backend or external mutation disabled", () => {
    const release = JSON.parse(
      read("docs/eden/specs/eva-mobimedical-crm-archive-ui-release-20261008.json"),
    ) as {
      humanAuthorization: {
        scope: { application: boolean; migrations: string[]; edgeFunctions: string[] };
      };
      domains: Record<
        string,
        { application: boolean; migrations: string[]; edgeFunctions: string[] }
      >;
      externalEffects: boolean;
      applyPolicy: Record<string, boolean>;
    };
    expect(release.humanAuthorization.scope.application).toBe(true);
    expect(release.humanAuthorization.scope.migrations).toEqual([]);
    expect(release.humanAuthorization.scope.edgeFunctions).toEqual([]);
    expect(release.externalEffects).toBe(false);
    expect(release.applyPolicy.migrationMutationForbidden).toBe(true);
    expect(release.applyPolicy.edgeFunctionMutationForbidden).toBe(true);
    expect(release.applyPolicy.archiveCommandExecutionNotIncluded).toBe(true);
    expect(release.domains.mobimedical_crm_archive_ui_20261008).toEqual(
      expect.objectContaining({ application: true, migrations: [], edgeFunctions: [] }),
    );
  });
});
