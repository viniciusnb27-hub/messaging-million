import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";
import { EVA_V11_MODULES } from "@/lib/eva/v11/modules";

const readProjectFile = (path: string) => readFile(resolve(process.cwd(), path), "utf8");

describe("EVA product configuration center", () => {
  it("registers integrations and orchestra as executive-only V11 modules", () => {
    const integrations = EVA_V11_MODULES.find((module) => module.key === "admin.integrations");
    const orchestra = EVA_V11_MODULES.find((module) => module.key === "automation.orchestra");

    expect(integrations).toMatchObject({
      path: "/admin/integracoes",
      capability: "integrations.read",
      flag: "eva.integrations_center",
      roles: ["admin", "c_level"],
    });
    expect(orchestra).toMatchObject({
      path: "/agentes/orquestra",
      capability: "orchestration.read",
      flag: "eva.orchestration_center",
      roles: ["admin", "c_level"],
    });
  });

  it("keeps the readiness endpoint redacted and provider-free", async () => {
    const source = await readProjectFile("supabase/functions/integration-readiness/index.ts");

    expect(source).toContain('Deno.env.get("ELEVENLABS_API_KEY")');
    expect(source).toContain("credentialConfigured");
    expect(source).toContain("eva_my_runtime_context");
    expect(source).toContain("canReadSurface");
    expect(source).toContain("runtimeContext(runtimeData)");
    expect(source).toContain("JSON.parse(value)");
    expect(source).toContain('value === true || value === "true"');
    expect(source).toContain("async function requireUser(request: Request)");
    expect(source).toContain("client.auth.getUser()");
    expect(source).toContain("await requireUser(request)");
    expect(source).toContain('capabilities.includes("*")');
    expect(source).not.toContain("eva_product_configuration_authorize_read");
    expect(source).toContain("eva_voice_transcription_readiness_for_actor");
    expect(source).toContain("voiceCanaryReadiness");
    expect(source).toContain('lastOutcome === "succeeded"');
    expect(source).toContain("providerNetworkAllowed: false");
    expect(source).toContain('realTranscriptionAllowed: voiceCanary.lastOutcome === "succeeded"');
    expect(source).toContain('providerMode: "elevenlabs_central"');
    expect(source).toContain('providerModel: "scribe_v2"');
    expect(source).toContain("externalToolsAllowed: false");
    expect(source).not.toMatch(/fetch\s*\(/);
    expect(source).not.toMatch(/xi-api-key/i);
    expect(source).not.toMatch(/api\.elevenlabs\.io/i);
  });

  it("ships dedicated default-off gates and audited tenant reads", async () => {
    const migration = await readProjectFile(
      "supabase/migrations/20260816230823_eva_product_configuration_read_gates.sql",
    );
    expect(migration).toContain("'eva.integrations_center', false");
    expect(migration).toContain("'eva.orchestration_center', false");
    expect(migration).toContain("'integrations.read'");
    expect(migration).toContain("'orchestration.read'");
    expect(migration).toContain("eva_product_configuration_read_audit");
    expect(migration).toContain("private.eva_has_capability");
    expect(migration).toContain("crm_empresa_members");
    expect(migration).toContain("event_type = 'read'");
  });

  it("does not expose secret or activation controls in the UI", async () => {
    const integrations = [
      await readProjectFile("src/pages/v11/AdminIntegrationsV11Page.tsx"),
      await readProjectFile("src/components/integrations/IntegrationDetail.tsx"),
      await readProjectFile("src/components/integrations/IntegrationSettingsPanels.tsx"),
    ].join("\n");
    const orchestra = await readProjectFile("src/pages/v11/OrchestraV11Page.tsx");

    for (const source of [integrations, orchestra]) {
      expect(source).not.toMatch(/type=["']file["']/);
      expect(source).not.toMatch(/placeholder=.*token/i);
      expect(source).not.toMatch(/Ativar integração|Conectar provider|Executar agora/);
    }
    expect(integrations).toContain("Liberar o próximo áudio de teste");
    expect(orchestra).toContain("Sem automação");
  });

  it("reports the governed fake Evolution audio path without a provider client", async () => {
    const evolution = await readProjectFile("supabase/functions/evolution-webhook/index.ts");
    const readiness = await readProjectFile("supabase/functions/integration-readiness/index.ts");

    expect(evolution).toContain("transcribeInboundVoice");
    expect(evolution).toContain("eva_admin_feature_flag_status");
    expect(evolution).not.toContain("ai.gateway.lovable.dev");
    expect(evolution).not.toContain("integration-readiness");
    expect(readiness).not.toContain("transcribeEvolutionAudio");
    expect(readiness).toContain("inboundPath:");
    expect(readiness).toContain('"governed_canary"');
    expect(readiness).toContain("legacyExternalPathObserved: false");
  });
});
