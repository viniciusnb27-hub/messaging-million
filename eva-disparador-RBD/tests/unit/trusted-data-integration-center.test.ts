import { describe, expect, it } from "vitest";
import { readFile } from "node:fs/promises";
import { resolve } from "node:path";

const read = (path: string) => readFile(resolve(process.cwd(), path), "utf8");

describe("Trusted Public Data integration center", () => {
  it("keeps the canonical integrations surface independent from public-data configuration", async () => {
    const routes = await read("src/lib/eva/v11/planned-routes.tsx");
    expect(routes).toContain(
      'path: "/integracoes",\n    element: systemShell(<AdminIntegrationsV11Page',
    );
    expect(routes).toContain(
      'path: "/integracoes/dados-publicos",\n    element: <TrustedPublicDataIntegrationV11Page',
    );
  });

  it("keeps editable configuration behind the authenticated server function", async () => {
    const page = await read("src/pages/v11/TrustedPublicDataIntegrationV11Page.tsx");
    const api = await read("src/lib/eva/v11/api.ts");
    const edge = await read("supabase/functions/eva-public-data-config/index.ts");
    expect(page).toContain('title="BRASIL API"');
    expect(page).toContain("configuração da BRASIL API");
    expect(page).toContain("Salvar ajustes");
    expect(api).toContain('"eva-public-data-config"');
    expect(edge).toContain("requireUser(request)");
    expect(edge).toContain("eva_product_configuration_authorize_read");
    expect(edge).toContain('"eva_public_data_provider_config_read"');
    expect(edge).not.toContain('schema("private")');
  });

  it("keeps the CNPJ authority visible and immutable in the integration UX", async () => {
    const page = await read("src/pages/v11/TrustedPublicDataIntegrationV11Page.tsx");
    expect(page).toContain("YATTA_COFRE_CNPJ");
    expect(page).toContain("NO_SECOND_CNPJ_AUTHORITY");
    expect(page).not.toContain("SUPABASE_SERVICE_ROLE_KEY");
  });

  it("does not present configuration as live integration evidence", async () => {
    const publicData = await read("src/pages/v11/TrustedPublicDataIntegrationV11Page.tsx");
    const catalog = await read("src/lib/eva/integrations/integration-catalog.ts");

    expect(catalog).toContain('key: "base-de-leads"');
    expect(publicData).toContain("Implementada sem prova live");
    expect(publicData).toContain("Proveniência sem recibo live");
    expect(publicData).not.toContain("Ready for real tests");
    expect(publicData).not.toContain("8 P0");
  });

  it("persists normalized public data before reporting runtime proof", async () => {
    const gateway = await read("supabase/functions/eva-public-data/index.ts");
    const readiness = await read("supabase/functions/integration-readiness/index.ts");

    expect(gateway).toContain("persistNormalizedCache");
    expect(gateway).toContain('"eva_public_data_store_cache"');
    expect(gateway).not.toContain('schema("private")');
    expect(readiness).toContain("governmentIntegrationsReadiness");
    // Private-schema reads go through a service-role RPC (PGRST106 otherwise).
    expect(readiness).toContain("publicDataRuntimeRows(serviceClient, empresaId)");
    expect(readiness).not.toContain('schema("private")');
    expect(readiness).toContain("integrated: false");
    expect(readiness).not.toMatch(/subject_hash.*jsonResponse/s);
    expect(readiness).not.toMatch(/normalized_value.*jsonResponse/s);
  });
});
