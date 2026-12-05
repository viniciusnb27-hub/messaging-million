import fs from "node:fs";
import path from "node:path";
import { describe, expect, it } from "vitest";
import {
  affectedEdgeFunctions,
  edgeFunctionClosures,
  parseRemoteVersions,
} from "../../scripts/eden/check-trem-unico-release-scope.mjs";

const root = path.resolve(__dirname, "../..");
const read = (file: string) => fs.readFileSync(path.join(root, file), "utf8");

const trains = [
  ["eva_trem_unico_20261023", "docs/eden/specs/eva-trem-unico-release-20261023.json"],
  ["eva_trem_2_20261023", "docs/eden/specs/eva-trem-2-release-20261023.json"],
  ["eva_trem_3_20261023", "docs/eden/specs/eva-trem-3-release-20261023.json"],
  ["eva_trem_4_20261024", "docs/eden/specs/eva-trem-4-release-20261024.json"],
  ["eva_trem_5_20261024", "docs/eden/specs/eva-trem-5-release-20261024.json"],
  ["eva_trem_8_20261024", "docs/eden/specs/eva-trem-8-release-20261024.json"],
  ["eva_trem_9_20261024", "docs/eden/specs/eva-trem-9-release-20261024.json"],
  ["eva_trem_10_20261025", "docs/eden/specs/eva-trem-10-release-20261025.json"],
  ["eva_trem_lsx_cadastro_20261025", "docs/eden/specs/eva-trem-lsx-cadastro-release-20261025.json"],
  ["eva_trem_lsx_telefone_20261025", "docs/eden/specs/eva-trem-lsx-telefone-release-20261025.json"],
  ["eva_trem_11_20261025", "docs/eden/specs/eva-trem-11-release-20261025.json"],
  ["eva_trem_12_20261025", "docs/eden/specs/eva-trem-12-release-20261025.json"],
  ["eva_trem_13_20261026", "docs/eden/specs/eva-trem-13-release-20261026.json"],
  ["eva_trem_15_20261026", "docs/eden/specs/eva-trem-15-release-20261026.json"],
  ["eva_trem_16_20261026", "docs/eden/specs/eva-trem-16-release-20261026.json"],
  ["eva_trem_17_20261026", "docs/eden/specs/eva-trem-17-release-20261026.json"],
  ["eva_trem_18_20261026", "docs/eden/specs/eva-trem-18-release-20261026.json"],
  ["eva_trem_19_20261026", "docs/eden/specs/eva-trem-19-release-20261026.json"],
  ["eva_trem_20_20261026", "docs/eden/specs/eva-trem-20-release-20261026.json"],
  ["eva_trem_21_20261026", "docs/eden/specs/eva-trem-21-release-20261026.json"],
  ["eva_trem_22_20261026", "docs/eden/specs/eva-trem-22-release-20261026.json"],
  ["eva_trem_24_20261026", "docs/eden/specs/eva-trem-24-release-20261026.json"],
  ["eva_trem_25_20261026", "docs/eden/specs/eva-trem-25-release-20261026.json"],
  ["eva_trem_26_20261027", "docs/eden/specs/eva-trem-26-release-20261027.json"],
  ["eva_trem_27_20261027", "docs/eden/specs/eva-trem-27-release-20261027.json"],
  ["eva_trem_28_20261027", "docs/eden/specs/eva-trem-28-release-20261027.json"],
  ["eva_trem_29_20261027", "docs/eden/specs/eva-trem-29-release-20261027.json"],
  ["eva_trem_30_20261027", "docs/eden/specs/eva-trem-30-release-20261027.json"],
  ["eva_trem_31_20261029", "docs/eden/specs/eva-trem-31-release-20261029.json"],
  ["eva_trem_32_20261029", "docs/eden/specs/eva-trem-32-release-20261029.json"],
  ["eva_trem_33_20261029", "docs/eden/specs/eva-trem-33-release-20261029.json"],
  ["eva_trem_34_20261027", "docs/eden/specs/eva-trem-34-release-20261027.json"],
  ["eva_trem_unico_20261028", "docs/eden/specs/eva-trem-unico-release-20261028.json"],
  ["eva_trem_41_20261028", "docs/eden/specs/eva-trem-41-release-20261028.json"],
  ["eva_trem_42_20261028", "docs/eden/specs/eva-trem-42-release-20261028.json"],
  ["eva_trem_43_20261028", "docs/eden/specs/eva-trem-43-release-20261028.json"],
  ["eva_trem_44_20261028", "docs/eden/specs/eva-trem-44-release-20261028.json"],
  ["eva_trem_45_20261029", "docs/eden/specs/eva-trem-45-release-20261029.json"],
  ["eva_trem_47_20261029", "docs/eden/specs/eva-trem-47-release-20261029.json"],
  ["eva_trem_48_20261029", "docs/eden/specs/eva-trem-48-release-20261029.json"],
  ["eva_trem_49_20261029", "docs/eden/specs/eva-trem-49-release-20261029.json"],
  ["eva_trem_50_20261029", "docs/eden/specs/eva-trem-50-release-20261029.json"],
  ["eva_trem_51_20261029", "docs/eden/specs/eva-trem-51-release-20261029.json"],
  ["eva_trem_52_20261029", "docs/eden/specs/eva-trem-52-release-20261029.json"],
  ["eva_trem_53_20261030", "docs/eden/specs/eva-trem-53-release-20261030.json"],
  ["eva_trem_54_20261030", "docs/eden/specs/eva-trem-54-release-20261030.json"],
  [
    "eva_trem_cadastro_codigo_20261030",
    "docs/eden/specs/eva-trem-cadastro-codigo-release-20261030.json",
  ],
  [
    "eva_trem_whatsapp_flutuante_20261031",
    "docs/eden/specs/eva-trem-whatsapp-flutuante-release-20261031.json",
  ],
  [
    "eva_trem_rotulo_clinica_20261107",
    "docs/eden/specs/eva-trem-rotulo-clinica-release-20261107.json",
  ],
  ["eva_trem_visao_clevel_20261107", "docs/eden/specs/eva-trem-visao-clevel-release-20261107.json"],
  ["eva_trem_funil_site_20261031", "docs/eden/specs/eva-trem-funil-site-release-20261031.json"],
  [
    "eva_trem_saude_mental_2_20261104",
    "docs/eden/specs/eva-trem-saude-mental-2-release-20261104.json",
  ],
  ["eva_trem_clinica_20261104", "docs/eden/specs/eva-trem-clinica-release-20261104.json"],
  ["eva_trem_gf_20261103", "docs/eden/specs/eva-trem-gf-release-20261103.json"],
  ["eva_trem_mobile_20261103", "docs/eden/specs/eva-trem-mobile-release-20261103.json"],
  ["eva_trem_eva_20261104", "docs/eden/specs/eva-trem-eva-release-20261104.json"],
  ["eva_trem_portal_rotas_20261030", "docs/eden/specs/eva-trem-portal-rotas-release-20261030.json"],
  ["eva_trem_lote_front_20261109", "docs/eden/specs/eva-trem-lote-front-release-20261109.json"],
  ["eva_trem_fix_logout_20261109", "docs/eden/specs/eva-trem-fix-logout-release-20261109.json"],
  [
    "eva_trem_site_cadastro_20261030",
    "docs/eden/specs/eva-trem-site-cadastro-release-20261030.json",
  ],
  ["eva_trem_meta_abas_20261105", "docs/eden/specs/eva-trem-meta-abas-release-20261105.json"],
  [
    "eva_trem_open_delivery_20261107",
    "docs/eden/specs/eva-trem-open-delivery-release-20261107.json",
  ],
  ["eva_trem_whatsapp_t2_20261107", "docs/eden/specs/eva-trem-whatsapp-t2-release-20261107.json"],
  ["eva_trem_whatsapp_t1_20261107", "docs/eden/specs/eva-trem-whatsapp-t1-release-20261107.json"],
  ["eva_trem_dono_lead_20261105", "docs/eden/specs/eva-trem-dono-lead-release-20261105.json"],
  ["eva_trem_dinheiro_20261105", "docs/eden/specs/eva-trem-dinheiro-release-20261105.json"],
  ["eva_trem_voz_20261106", "docs/eden/specs/eva-trem-voz-release-20261106.json"],
  ["eva_trem_4_20261108", "docs/eden/specs/eva-trem-4-release-20261108.json"],
  ["eva_trem_5_20261108", "docs/eden/specs/eva-trem-5-release-20261108.json"],
  ["eva_trem_3_20261108", "docs/eden/specs/eva-trem-3-release-20261108.json"],
  ["eva_trem_lote2_20261108", "docs/eden/specs/eva-trem-lote2-release-20261108.json"],
  ["eva_trem_nfse_direto_20261108", "docs/eden/specs/eva-trem-nfse-direto-release-20261108.json"],
  ["eva_trem_torre_20261107", "docs/eden/specs/eva-trem-torre-release-20261107.json"],
  ["eva_trem_funis_20261107", "docs/eden/specs/eva-trem-funis-release-20261107.json"],
  ["eva_trem_contas_pagar_20261107", "docs/eden/specs/eva-trem-contas-pagar-release-20261107.json"],
  ["eva_trem_canal_caido_20261110", "docs/eden/specs/eva-trem-canal-caido-release-20261110.json"],
  ["eva_trem_ajustes_20261109", "docs/eden/specs/eva-trem-ajustes-release-20261109.json"],
  ["eva_trem_od_overview_20261109", "docs/eden/specs/eva-trem-od-overview-release-20261109.json"],
  [
    "eva_trem_canal_od_sinais_20261112",
    "docs/eden/specs/eva-trem-canal-od-sinais-release-20261112.json",
  ],
  [
    "eva_trem_wa_fix_seguranca_2_20261112",
    "docs/eden/specs/eva-trem-wa-fix-seguranca-2-release-20261112.json",
  ],
  ["eva_trem_auditoria_20261107", "docs/eden/specs/eva-trem-auditoria-release-20261107.json"],
  [
    "eva_trem_google_business_20261108",
    "docs/eden/specs/eva-trem-google-business-release-20261108.json",
  ],
  ["eva_trem_vender_v1_20261111", "docs/eden/specs/eva-trem-vender-v1-release-20261111.json"],
  [
    "eva_trem_vender_v1_telas_20261111",
    "docs/eden/specs/eva-trem-vender-v1-telas-release-20261111.json",
  ],
  ["eva_trem_vender_v13_20261109", "docs/eden/specs/eva-trem-vender-v13-release-20261109.json"],
  ["eva_trem_vender_v12_20261109", "docs/eden/specs/eva-trem-vender-v12-release-20261109.json"],
  ["eva_trem_segmentos_20261109", "docs/eden/specs/eva-trem-segmentos-release-20261109.json"],
  [
    "eva_trem_campanhas_lotes_20261109",
    "docs/eden/specs/eva-trem-campanhas-lotes-release-20261109.json",
  ],
  [
    "eva_trem_autocadastro_mp_20261109",
    "docs/eden/specs/eva-trem-autocadastro-mp-release-20261109.json",
  ],
  ["eva_trem_aquecimento_20261109", "docs/eden/specs/eva-trem-aquecimento-release-20261109.json"],
  ["eva_trem_pente_fino_20261109", "docs/eden/specs/eva-trem-pente-fino-release-20261109.json"],
  ["eva_trem_publicos_20261110", "docs/eden/specs/eva-trem-publicos-release-20261110.json"],
  ["eva_trem_segunda_20261116", "docs/eden/specs/eva-trem-segunda-release-20261116.json"],
  ["eva_trem_vendas_mvp_20261116", "docs/eden/specs/eva-trem-vendas-mvp-release-20261116.json"],
  ["eva_trem_limpeza_20261116", "docs/eden/specs/eva-trem-limpeza-release-20261116.json"],
  ["eva_trem_escala_ops_20261114", "docs/eden/specs/eva-trem-escala-ops-release-20261114.json"],
  [
    "eva_trem_aquecimento_ajustes_20261109",
    "docs/eden/specs/eva-trem-aquecimento-ajustes-release-20261109.json",
  ],
  [
    "eva_trem_autocadastro_mp_wa_20261109",
    "docs/eden/specs/eva-trem-autocadastro-mp-wa-release-20261109.json",
  ],
  ["eva_trem_lote_a_20261109", "docs/eden/specs/eva-trem-lote-a-release-20261109.json"],
  ["eva_trem_lote_b_20261109", "docs/eden/specs/eva-trem-lote-b-release-20261109.json"],
  ["eva_trem_lote_d_20261109", "docs/eden/specs/eva-trem-lote-d-release-20261109.json"],
  [
    "eva_trem_autocadastro_otp_20261109",
    "docs/eden/specs/eva-trem-autocadastro-otp-release-20261109.json",
  ],
  [
    "eva_trem_aiqfome_contatos_20261109",
    "docs/eden/specs/eva-trem-aiqfome-contatos-release-20261109.json",
  ],
  [
    "eva_trem_academy_escopo_20261109",
    "docs/eden/specs/eva-trem-academy-escopo-release-20261109.json",
  ],
  [
    "eva_trem_academy_modulo_20261117",
    "docs/eden/specs/eva-trem-academy-modulo-release-20261117.json",
  ],
  [
    "eva_trem_abertura_2_bolhas_20261118",
    "docs/eden/specs/eva-trem-abertura-2-bolhas-release-20261118.json",
  ],
  ["eva_trem_aiqfome_base_20261116", "docs/eden/specs/eva-trem-aiqfome-base-release-20261116.json"],
  ["eva_trem_claim_nativo_20261109", "docs/eden/specs/eva-trem-claim-nativo-release-20261109.json"],
  [
    "eva_trem_voz_todos_chips_20261109",
    "docs/eden/specs/eva-trem-voz-todos-chips-release-20261109.json",
  ],
  [
    "eva_trem_cortesia_avulsa_20261109",
    "docs/eden/specs/eva-trem-cortesia-avulsa-release-20261109.json",
  ],
  [
    "eva_trem_clevel_vinculo_20261109",
    "docs/eden/specs/eva-trem-clevel-vinculo-release-20261109.json",
  ],
  ["eva_trem_pap_perfil_20261109", "docs/eden/specs/eva-trem-pap-perfil-release-20261109.json"],
  ["eva_trem_vender_v11_20261113", "docs/eden/specs/eva-trem-vender-v11-release-20261113.json"],
  ["eva_trem_bancario_20261106", "docs/eden/specs/eva-trem-bancario-release-20261106.json"],
  ["eva_trem_gateways_20261106", "docs/eden/specs/eva-trem-gateways-release-20261106.json"],
  ["eva_trem_vender_20261106", "docs/eden/specs/eva-trem-vender-release-20261106.json"],
  ["eva_trem_mobipedidos_20261106", "docs/eden/specs/eva-trem-mobipedidos-release-20261106.json"],
  ["eva_trem_gestor_api_20261107", "docs/eden/specs/eva-trem-gestor-api-release-20261107.json"],
  ["eva_trem_23_20261026", "docs/eden/specs/eva-trem-23-release-20261026.json"],
] as const;
// Trains without migrations: Edge Functions only, or Edge Functions and the
// application, each with its own workflow guard.
const edgeOnlyTrains = [
  [
    "eva_trem_cardapio_cache_20261110",
    "docs/eden/specs/eva-trem-cardapio-cache-release-20261110.json",
    "Require exact Edge-only scope for the cardapio cache release train",
    false,
  ],
  [
    "eva_trem_6_20261024",
    "docs/eden/specs/eva-trem-6-release-20261024.json",
    "Require exact Edge-only scope for the sixth release train",
    false,
  ],
  [
    "eva_trem_7_20261024",
    "docs/eden/specs/eva-trem-7-release-20261024.json",
    "Require exact Edge and application scope for the seventh release train",
    true,
  ],
  [
    "eva_trem_14_20261026",
    "docs/eden/specs/eva-trem-14-release-20261026.json",
    "Require exact Edge and application scope for the fourteenth release train",
    true,
  ],
] as const;

// Trains with no migration and no Edge Function: the application only.
const appOnlyTrains = [
  [
    "eva_trem_23b_20261026",
    "docs/eden/specs/eva-trem-23b-release-20261026.json",
    "Require exact application-only scope for the release train 23b",
  ],
] as const;

describe.each([
  ...trains,
  ...edgeOnlyTrains.map(([scope, manifestPath]) => [scope, manifestPath] as const),
  ...appOnlyTrains.map(([scope, manifestPath]) => [scope, manifestPath] as const),
])("release train manifest %s", (scope, manifestPath) => {
  it("lists the member domains, migrations and Edge Functions consistently", () => {
    const release = JSON.parse(read(manifestPath));
    const domain = release.domains[scope];
    if (scope === "eva_trem_unico_20261028") {
      expect(domain.migrations).toHaveLength(9);
      expect(domain.migrationsPrefix).not.toContain("20261031120900");
      expect(domain.memberDomains).not.toContain("eva_vendas_biblioteca_objecoes_20261031");
    }
    if (scope === "eva_trem_41_20261028") {
      expect(domain.migrations).toHaveLength(4);
      expect(
        domain.migrationsPrefix.every((version: string) => version.startsWith("2026103114")),
      ).toBe(true);
    }
    if (scope === "eva_trem_42_20261028") {
      // #996 plus the 42-N fronts, all inside 20261031150000-20261031150499.
      expect(domain.migrations.length).toBeGreaterThanOrEqual(2);
      expect(domain.migrationsPrefix.slice(0, 2)).toEqual(["20261031150000", "20261031150100"]);
      expect(
        domain.migrationsPrefix.every(
          (version: string) => version >= "20261031150000" && version <= "20261031150499",
        ),
      ).toBe(true);
      expect(domain.edgeFunctions).toContain("crm-inbound-lead");
      expect(release.trainBaseline.sha).toBe("94550c7db9282f89c04019d370cbe438bf187c4e");
    }
    if (scope === "eva_trem_43_20261028") {
      // Starts without migrations; any added later stays inside 20261031160000-20261031160499.
      expect(
        domain.migrationsPrefix.every(
          (version: string) => version >= "20261031160000" && version <= "20261031160499",
        ),
      ).toBe(true);
      expect(domain.edgeFunctions).toContain("process-message");
      expect(release.trainBaseline.sha).toBe("b5017b776e2e62f5856552d559cc7c8ed039fc82");
    }
    if (scope === "eva_trem_44_20261028") {
      // Starts without migrations; any added later stays inside 20261031170000-20261031219999.
      expect(
        domain.migrationsPrefix.every(
          (version: string) => version >= "20261031170000" && version <= "20261031219999",
        ),
      ).toBe(true);
      expect(release.trainBaseline.sha).toBe("4da2ad4941ea4597789f1116f4933db550461c83");
    }
    if (scope === "eva_trem_45_20261029") {
      expect(
        domain.migrationsPrefix.every(
          (version: string) => version >= "20261031220000" && version <= "20261031229999",
        ),
      ).toBe(true);
      expect(release.trainBaseline.sha).toBe("ed10bf4170b6ab526f0438e1cabbfbb6b1b9d53e");
    }
    if (scope === "eva_trem_47_20261029") {
      // Starts without migrations; any added later stays inside 20261031230000-20261031239999.
      expect(
        domain.migrationsPrefix.every(
          (version: string) => version >= "20261031230000" && version <= "20261031239999",
        ),
      ).toBe(true);
      expect(release.trainBaseline.sha).toBe("38c6484fcaa9a0995e0dd721e241b8b289535932");
    }
    expect(Object.keys(release.domains)).toEqual([scope]);
    expect(release.productionMutationAuthorized).toBe(false);
    expect(release.externalEffects).toBe(false);
    expect(release.applyPolicy.remoteDryRunBeforeApplyRequired).toBe(true);
    expect(release.applyPolicy.includeAllMigrationPushForbidden).toBe(true);
    expect(release.applyPolicy.pruningRemoteFunctionsForbidden).toBe(true);
    expect(release.applyPolicy.providerActivationForbidden).toBe(true);
    expect(release.trainBaseline.sha).toMatch(/^[0-9a-f]{40}$/);
    expect(release.trainBaseline.outOfOrderSince).toMatch(/^\d{14}$/);
    // Migrations the owner keeps out of the release are never in the scope.
    const forbidden = release.trainBaseline.forbiddenMigrations.map(
      (entry: { version: string }) => entry.version,
    );
    for (const version of forbidden) expect(domain.migrationsPrefix).not.toContain(version);
    for (const [from, to] of Object.entries(release.trainBaseline.renumbered ?? {})) {
      expect(from.slice(0, 14)).toMatch(/^\d{14}$/);
      expect(to.slice(0, 14)).toMatch(/^\d{14}$/);
      expect(to.slice(0, 14) > from.slice(0, 14)).toBe(true);
    }
    expect(domain.application).toBe(edgeOnlyTrains.find(([name]) => name === scope)?.[3] ?? true);
    expect(release.humanAuthorization.scope.migrations).toEqual(domain.migrations);
    expect(release.humanAuthorization.scope.edgeFunctions).toEqual(domain.edgeFunctions);
    expect(domain.migrationsPrefix).toEqual(
      domain.migrations.map((file: string) => file.slice(0, 14)),
    );
    expect([...domain.migrationsPrefix].sort()).toEqual(domain.migrationsPrefix);
    expect([...domain.edgeFunctions].sort()).toEqual(domain.edgeFunctions);
    for (const file of domain.migrations)
      expect(fs.existsSync(path.join(root, "supabase/migrations", file))).toBe(true);
    for (const name of domain.edgeFunctions)
      expect(fs.existsSync(path.join(root, "supabase/functions", name, "index.ts"))).toBe(true);
    for (const entry of domain.edgeFunctionsDeferred) expect(entry.reason).toBeTruthy();

    const backend = JSON.parse(
      read("docs/eden/specs/eva-pr156-backend-substrate-package-20260819.json"),
    );
    const memberVersions = domain.memberDomains.flatMap(
      (member: string) => backend.domains[member].migrationsPrefix,
    );
    expect(memberVersions.sort()).toEqual(domain.migrationsPrefix);
  });
});

describe.each(trains)("release train %s", (scope, manifestPath) => {
  it("is a preview or an exact migrations + Edge + application run in the workflow", () => {
    const workflow = read(".github/workflows/deploy-production.yml");
    expect(workflow).toContain(`          - ${scope}\n`);
    expect(workflow).toContain(`            ${scope}) ;;`);
    expect(workflow).toContain(`BACKEND_MANIFEST=${manifestPath}`);
    expect(workflow).toContain(`inputs.edge_manifest == '${scope}' && '${scope}'`);
    const body = (title: string) => {
      const start = workflow.slice(workflow.indexOf(title));
      return start.slice(0, start.indexOf("      - name: ", 10));
    };
    const guard = body("Require exact single release train scope");
    // Every train step runs for this scope.
    for (const title of [
      "Require exact single release train scope",
      "Require terminal successful main certification for the single release train",
      "Require the single release train scope to cover everything",
      "Verify the single release train from outside the VPS",
    ])
      expect(body(title)).toContain(`inputs.edge_manifest == '${scope}'`);
    expect(guard).toContain('test "${{ inputs.deploy_edge_functions }}" = true');
    expect(guard).toContain('test "${{ inputs.deploy_application }}" = true');
    expect(guard).toContain('test "${{ inputs.mutate_runtime_environment }}" = false');
    expect(guard).toContain('test "${{ inputs.rotate_scheduler_secret }}" = false');
    expect(guard).toContain('test "${{ inputs.runtime_recreate }}" = false');
    const certification = body(
      "Require terminal successful main certification for the single release train",
    );
    expect(certification).toContain("select(.head_sha == env.RELEASE_SHA)");
    expect(body("Require the single release train scope to cover everything")).toContain(
      'scripts/eden/check-trem-unico-release-scope.mjs --scope "$EDGE_MANIFEST" --ref "$RELEASE_SHA"',
    );
    if (scope === "eva_trem_unico_20261028")
      expect(body("Require the single release train scope to cover everything")).toContain(
        "--expected-migrations 9",
      );
    if (scope === "eva_trem_41_20261028")
      expect(body("Require the single release train scope to cover everything")).toContain(
        "--expected-migrations 4",
      );
    if (
      scope === "eva_trem_42_20261028" ||
      scope === "eva_trem_43_20261028" ||
      scope === "eva_trem_44_20261028" ||
      scope === "eva_trem_45_20261029" ||
      scope === "eva_trem_47_20261029" ||
      scope === "eva_trem_48_20261029" ||
      scope === "eva_trem_49_20261029" ||
      scope === "eva_trem_50_20261029" ||
      scope === "eva_trem_51_20261029" ||
      scope === "eva_trem_52_20261029" ||
      scope === "eva_trem_53_20261030" ||
      scope === "eva_trem_54_20261030" ||
      scope === "eva_trem_cadastro_codigo_20261030" ||
      scope === "eva_trem_whatsapp_flutuante_20261031" ||
      scope === "eva_trem_rotulo_clinica_20261107" ||
      scope === "eva_trem_visao_clevel_20261107" ||
      scope === "eva_trem_funil_site_20261031" ||
      scope === "eva_trem_saude_mental_2_20261104" ||
      scope === "eva_trem_clinica_20261104" ||
      scope === "eva_trem_gf_20261103" ||
      scope === "eva_trem_mobile_20261103" ||
      scope === "eva_trem_eva_20261104" ||
      scope === "eva_trem_portal_rotas_20261030" ||
      scope === "eva_trem_lote_front_20261109" ||
      scope === "eva_trem_fix_logout_20261109" ||
      scope === "eva_trem_site_cadastro_20261030" ||
      scope === "eva_trem_meta_abas_20261105" ||
      scope === "eva_trem_open_delivery_20261107" ||
      scope === "eva_trem_whatsapp_t1_20261107" ||
      scope === "eva_trem_whatsapp_t2_20261107" ||
      scope === "eva_trem_dono_lead_20261105" ||
      scope === "eva_trem_dinheiro_20261105" ||
      scope === "eva_trem_voz_20261106" ||
      scope === "eva_trem_bancario_20261106" ||
      scope === "eva_trem_voz_20261106" ||
      scope === "eva_trem_torre_20261107" ||
      scope === "eva_trem_bancario_20261106" ||
      scope === "eva_trem_gateways_20261106" ||
      scope === "eva_trem_vender_20261106" ||
      scope === "eva_trem_mobipedidos_20261106" ||
      scope === "eva_trem_funis_20261107" ||
      scope === "eva_trem_contas_pagar_20261107" ||
      scope === "eva_trem_canal_caido_20261110" ||
      scope === "eva_trem_ajustes_20261109" ||
      scope === "eva_trem_canal_od_sinais_20261112" ||
      scope === "eva_trem_wa_fix_seguranca_2_20261112" ||
      scope === "eva_trem_lote2_20261108" ||
      scope === "eva_trem_nfse_direto_20261108" ||
      scope === "eva_trem_auditoria_20261107" ||
      scope === "eva_trem_3_20261108" ||
      scope === "eva_trem_google_business_20261108" ||
      scope === "eva_trem_5_20261108" ||
      scope === "eva_trem_4_20261108" ||
      scope === "eva_trem_vender_v1_20261111" ||
      scope === "eva_trem_vender_v1_telas_20261111" ||
      scope === "eva_trem_vender_v13_20261109" ||
      scope === "eva_trem_vender_v12_20261109" ||
      scope === "eva_trem_segmentos_20261109" ||
      scope === "eva_trem_campanhas_lotes_20261109" ||
      scope === "eva_trem_autocadastro_mp_20261109" ||
      scope === "eva_trem_autocadastro_mp_wa_20261109" ||
      scope === "eva_trem_academy_escopo_20261109" ||
      scope === "eva_trem_academy_modulo_20261117" ||
      scope === "eva_trem_abertura_2_bolhas_20261118" ||
      scope === "eva_trem_aiqfome_base_20261116" ||
      scope === "eva_trem_claim_nativo_20261109" ||
      scope === "eva_trem_cortesia_avulsa_20261109" ||
      scope === "eva_trem_clevel_vinculo_20261109" ||
      scope === "eva_trem_voz_todos_chips_20261109" ||
      scope === "eva_trem_pap_perfil_20261109" ||
      scope === "eva_trem_lote_b_20261109" ||
      scope === "eva_trem_lote_d_20261109" ||
      scope === "eva_trem_vender_v11_20261113"
    ) {
      // The workflow count follows the spec: growing the list means bumping both.
      const count = JSON.parse(read(manifestPath)).domains[scope].migrations.length;
      expect(body("Require the single release train scope to cover everything")).toContain(
        `--scope "$EDGE_MANIFEST" --ref "$RELEASE_SHA" --expected-migrations ${count})`,
      );
    }
    const verify = body("Verify the single release train from outside the VPS");
    expect(verify).toContain("https://crm.yattatecnologia.com/readyz");
    expect(verify).toContain("https://app.mobimedical.com.br/releasez");
    expect(verify).toContain("/api/patient-public/plans");
    expect(verify).toContain("functions-after.json");
    // An Edge Function the CLI skipped ("No change found") keeps its version and
    // passes only with the same id, updated_at and bundle hash.
    expect(verify).toContain("$prev[0].ezbr_sha256 == $cur[0].ezbr_sha256");
    expect(verify).toContain("$prev[0].updated_at == $cur[0].updated_at");
    // Migrations, then Edge Functions, then the application, then the checks.
    const order = [
      "Reconcile, preview and apply reviewed pending migrations",
      "Deploy exact manifest Edge Functions without pruning remote functions",
      "Deploy immutable frontend and matching scheduler",
      "Verify the single release train from outside the VPS",
    ].map((title) => workflow.indexOf(`      - name: ${title}`));
    expect(order.every((index) => index > 0)).toBe(true);
    expect([...order].sort((a, b) => a - b)).toEqual(order);
  });
});

describe.each(edgeOnlyTrains)(
  "release train without migrations %s",
  (scope, manifestPath, guardTitle, application) => {
    it("deploys the manifest Edge Functions (and the application when listed), after main CI and the scope check", () => {
      const release = JSON.parse(read(manifestPath));
      const domain = release.domains[scope];
      expect(domain.migrations).toEqual([]);
      expect(domain.memberDomains).toEqual([]);
      expect(domain.edgeFunctions.length).toBeGreaterThan(0);
      const workflow = read(".github/workflows/deploy-production.yml");
      expect(workflow).toContain(`          - ${scope}
`);
      expect(workflow).toContain(`            ${scope}) ;;`);
      expect(workflow).toContain(`BACKEND_MANIFEST=${manifestPath}`);
      const body = (title: string) => {
        const start = workflow.slice(workflow.indexOf(title));
        return start.slice(0, start.indexOf("      - name: ", 10));
      };
      const guard = body(guardTitle);
      expect(guard).toContain(`inputs.edge_manifest == '${scope}'`);
      expect(guard).toContain('test "${{ inputs.deploy_edge_functions }}" = true');
      expect(guard).toContain('test "${{ inputs.apply_migrations }}" = false');
      expect(guard).toContain('test "${{ inputs.preview_migrations }}" = false');
      expect(guard).toContain('test "${{ inputs.deploy_application }}" = ' + String(application));
      expect(guard).toContain('test "${{ inputs.mutate_runtime_environment }}" = false');
      // Not the migrations + application guard, but main CI and the scope check.
      expect(body("Require exact single release train scope")).not.toContain(`'${scope}'`);
      for (const title of [
        "Require terminal successful main certification for the single release train",
        "Require the single release train scope to cover everything",
      ])
        expect(body(title)).toContain(`inputs.edge_manifest == '${scope}'`);
      if (application)
        expect(body("Verify the single release train from outside the VPS")).toContain(
          `inputs.edge_manifest == '${scope}'`,
        );
    });
  },
);

describe.each(appOnlyTrains)(
  "release train with the application only %s",
  (scope, manifestPath, guardTitle) => {
    it("deploys only the application, after main CI and the scope check", () => {
      const release = JSON.parse(read(manifestPath));
      const domain = release.domains[scope];
      expect(domain.migrations).toEqual([]);
      expect(domain.memberDomains).toEqual([]);
      expect(domain.edgeFunctions).toEqual([]);
      expect(domain.application).toBe(true);
      const workflow = read(".github/workflows/deploy-production.yml");
      expect(workflow).toContain(`          - ${scope}
`);
      expect(workflow).toContain(`            ${scope}) ;;`);
      expect(workflow).toContain(`BACKEND_MANIFEST=${manifestPath}`);
      const body = (title: string) => {
        const start = workflow.slice(workflow.indexOf(title));
        return start.slice(0, start.indexOf("      - name: ", 10));
      };
      const guard = body(guardTitle);
      expect(guard).toContain(`inputs.edge_manifest == '${scope}'`);
      expect(guard).toContain('test "${{ inputs.deploy_application }}" = true');
      expect(guard).toContain('test "${{ inputs.deploy_edge_functions }}" = false');
      expect(guard).toContain('test "${{ inputs.apply_migrations }}" = false');
      expect(guard).toContain('test "${{ inputs.preview_migrations }}" = false');
      expect(guard).toContain('test "${{ inputs.mutate_runtime_environment }}" = false');
      expect(body("Require exact single release train scope")).not.toContain(`'${scope}'`);
      for (const title of [
        "Require terminal successful main certification for the single release train",
        "Require the single release train scope to cover everything",
        "Verify the single release train from outside the VPS",
      ])
        expect(body(title)).toContain(`inputs.edge_manifest == '${scope}'`);
    });
  },
);

describe("single release train", () => {
  it("maps changed shared files to every function that imports them", () => {
    const files = [
      "supabase/functions/a/index.ts",
      "supabase/functions/b/index.ts",
      "supabase/functions/_shared/x.ts",
      "supabase/functions/_shared/y.ts",
    ];
    const blobs = new Map([
      ["supabase/functions/a/index.ts", 'import { x } from "../_shared/x.ts";'],
      ["supabase/functions/b/index.ts", 'export * from "../_shared/y.ts";'],
      ["supabase/functions/_shared/x.ts", 'import "./y.ts";'],
      ["supabase/functions/_shared/y.ts", ""],
    ]);
    const closures = edgeFunctionClosures(files, blobs);
    expect(affectedEdgeFunctions(["supabase/functions/_shared/y.ts"], closures).affected).toEqual([
      "a",
      "b",
    ]);
    expect(
      affectedEdgeFunctions(
        ["supabase/functions/_shared/x.ts", "supabase/functions/inventory.json"],
        closures,
      ),
    ).toEqual({ affected: ["a"], unmapped: [] });
  });

  it("reads the production migration history in the supported shapes", () => {
    expect([...parseRemoteVersions('["20261023120000"]')]).toEqual(["20261023120000"]);
    expect([...parseRemoteVersions('[{"version":"20261023120000","name":"x"}]')]).toEqual([
      "20261023120000",
    ]);
    expect([...parseRemoteVersions("20261023110800\n20261023120000\n")]).toEqual([
      "20261023110800",
      "20261023120000",
    ]);
    expect(() => parseRemoteVersions("[]")).toThrow("NO_GO_TREM_REMOTE_VERSIONS_EMPTY");
  });
});

describe("trem só de aplicação (Trem 28 e trem portal-rotas)", () => {
  const workflow = read(".github/workflows/deploy-production.yml");
  const guard = workflow
    .split("      - name: Require exact single release train scope\n")[1]
    .split(/\n {6}- name:/)[0];

  it("aceita só preview=false, apply=false, Edge=false e aplicação=true", () => {
    // Sem esta saída o trem portal-rotas caía na regra geral (migrations e Edge obrigatórias)
    // e o deploy parava no primeiro passo (30/10).
    const branch = guard
      .split(
        '== eva_trem_28_20261027 || "${{ inputs.edge_manifest }}" == eva_trem_portal_rotas_20261030 || "${{ inputs.edge_manifest }}" == eva_trem_site_cadastro_20261030 || "${{ inputs.edge_manifest }}" == eva_trem_whatsapp_flutuante_20261031 || "${{ inputs.edge_manifest }}" == eva_trem_rotulo_clinica_20261107 || "${{ inputs.edge_manifest }}" == eva_trem_visao_clevel_20261107 || "${{ inputs.edge_manifest }}" == eva_trem_lote_front_20261109 || "${{ inputs.edge_manifest }}" == eva_trem_fix_logout_20261109 ]]; then',
      )[1]
      .split("elif")[0];
    expect(branch).toContain('inputs.preview_migrations }}" = false');
    expect(branch).toContain('inputs.apply_migrations }}" = false');
    expect(branch).toContain('inputs.deploy_edge_functions }}" = false');
    expect(branch).toContain('inputs.deploy_application }}" = true');
    expect(guard).toContain("== eva_trem_fix_logout_20261109 ]]; then");
    for (const file of [
      "docs/eden/specs/eva-trem-portal-rotas-release-20261030.json",
      "docs/eden/specs/eva-trem-site-cadastro-release-20261030.json",
      "docs/eden/specs/eva-trem-whatsapp-flutuante-release-20261031.json",
      "docs/eden/specs/eva-trem-rotulo-clinica-release-20261107.json",
      "docs/eden/specs/eva-trem-visao-clevel-release-20261107.json",
      "docs/eden/specs/eva-trem-fix-logout-release-20261109.json",
    ]) {
      const spec = JSON.parse(read(file));
      expect(spec.humanAuthorization.scope.migrations).toEqual([]);
      expect(spec.humanAuthorization.scope.edgeFunctions).toEqual([]);
    }
  });
});

describe("trem sem migration, com Edge e aplicação (Trem 48)", () => {
  const workflow = read(".github/workflows/deploy-production.yml");
  const guard = workflow
    .split("      - name: Require exact single release train scope\n")[1]
    .split(/\n {6}- name:/)[0];

  it("aceita preview=false, apply=false, Edge=true, aplicação=true só para o eva_trem_48_20261029", () => {
    const branch = guard.split("== eva_trem_48_20261029 ]]; then")[1].split("elif")[0];
    expect(branch).toContain('inputs.preview_migrations }}" = false');
    expect(branch).toContain('inputs.apply_migrations }}" = false');
    expect(branch).toContain('inputs.deploy_edge_functions }}" = true');
    expect(branch).toContain('inputs.deploy_application }}" = true');
    // as demais travas (runtime, secrets, LLM, etc.) seguem valendo para todos os trens
    expect(guard).toContain('inputs.runtime_recreate }}" = false');
    expect(guard).toContain('inputs.mutate_runtime_environment }}" = false');
  });

  it("os passos de reconciliar/aplicar migrations são pulados com apply e preview = false", () => {
    expect(workflow).toContain(
      "        if: inputs.apply_migrations || inputs.preview_migrations\n",
    );
  });
});
