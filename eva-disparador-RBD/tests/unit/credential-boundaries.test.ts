import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";

const readProjectFile = (path: string) => readFile(resolve(process.cwd(), path), "utf8");

describe("credential boundaries", () => {
  it("uses a non-spoofable share-scoped public simulator rate limit", async () => {
    const security = await readProjectFile("supabase/functions/_shared/request-security.ts");

    expect(security).toContain("public-simulator:${scope}:${shareId}");
    expect(security).not.toContain('request.headers.get("x-forwarded-for")');
    expect(security).not.toContain('request.headers.get("x-real-ip")');
  });

  it("keeps device secrets out of public device writes", async () => {
    const register = await readProjectFile("supabase/functions/device-register/index.ts");
    const create = await readProjectFile("supabase/functions/device-create-instance/index.ts");

    for (const source of [register, create]) {
      const publicInsert =
        source.match(/\.from\("devices"\)[\s\S]*?\.insert\(\{([\s\S]*?)\}\)/)?.[1] ?? "";
      expect(publicInsert).not.toMatch(/api_url|api_token|admin_token|instance_token/);
      expect(source).toContain('rpc("upsert_device_credentials_for_service"');
    }
  });

  it("reuses an owned provider instance instead of creating a duplicate record", async () => {
    const register = await readProjectFile("supabase/functions/device-register/index.ts");

    expect(register).toContain('.eq("provider", input.provider)');
    expect(register).toContain('.eq("instance_name", storedInstanceName)');
    expect(register).not.toContain(".ilike(");
    expect(register).toContain("instance_already_registered");
    expect(register).toContain("existing: Boolean(existingDevice)");
    expect(register).toContain("getDeviceCredentials(supabase, existingDevice.id)");
    expect(register).toContain("findTokenForInstance");
    expect(register).toContain('"/instance/all"');
    expect(register).toContain("existingDevice\n            ? null");
  });
  it("keeps device credentials out of the browser registration flow", async () => {
    const source = await readProjectFile("src/pages/DevicesPage.tsx");

    expect(source).toContain('functions.invoke("device-register"');
    expect(source).toContain("empresa_id: empresaId");
    expect(source).not.toContain("uazapi-get-instance-token");
    expect(source).not.toContain('from("devices")\n      .insert');
  });

  it("binds a registered device to the selected company without bypassing membership", async () => {
    const register = await readProjectFile("supabase/functions/device-register/index.ts");

    expect(register).toContain("requireEmpresaMembership(request, input.empresa_id)");
    expect(register).toContain('client.rpc("eva_my_operations")');
    expect(register).toContain('.from("device_empresa_assignments")');
    expect(register).toContain("device_assigned_to_another_empresa");
    expect(register).toContain("assigned_by: user.id");
  });

  it("sends new LLM keys only to the authenticated credential endpoint", async () => {
    const source = await readProjectFile("src/pages/AgentWizard.tsx");

    expect(source).toContain('functions.invoke("agent-credentials"');
    expect(source).not.toContain("llm_api_key: wizardData.llm_api_key");
  });

  it("validates ownership before an Edge Function writes a private credential", async () => {
    const source = await readProjectFile("supabase/functions/agent-credentials/index.ts");

    expect(source).toContain("requireOwnedRecord");
    expect(source).toContain("readValidatedJson");
    expect(source).toContain("upsert_agent_credentials_for_service");
  });

  it("keeps the retired chip warmup endpoint authenticated and provider-inert", async () => {
    const source = await readProjectFile("supabase/functions/chip-warmup/index.ts");

    expect(source).toContain("await requireUser(request)");
    expect(source).toContain('code: "external_effects_off"');
    expect(source).not.toMatch(/\bfetch\s*\(/);
    expect(source).not.toContain("api_url");
    expect(source).not.toContain("token:");
  });

  it("uses private credentials and shared request safeguards in public simulators", async () => {
    const agentSource = await readProjectFile("supabase/functions/public-simulator-agent/index.ts");
    const chatSource = await readProjectFile("supabase/functions/public-simulator-chat/index.ts");

    expect(agentSource).toMatch(/from\s+"\.\.\/_shared\/request-security\.ts"/);
    expect(chatSource).toMatch(/from\s+"\.\.\/_shared\/request-security\.ts"/);
    expect(chatSource).toContain("getAgentLlmCredential");
    expect(chatSource).toContain("consumePublicSimulatorRateLimit");
    expect(chatSource).not.toContain("llm_model, llm_api_key");
    expect(chatSource).not.toContain('Access-Control-Allow-Origin": "*"');
  });

  it("keeps clinic simulator credentials in the private agent clinic store and strips sensitive simulator responses", async () => {
    const clinicCreate = await readProjectFile(
      "supabase/functions/simulator-clinic-create/index.ts",
    );
    const mobmedical = await readProjectFile("supabase/functions/simulator-mobmedical/index.ts");

    for (const source of [clinicCreate, mobmedical]) {
      expect(source).toContain('from "../_shared/request-security.ts"');
      expect(source).toContain("handlePreflight(request)");
      expect(source).toContain("requirePost(request)");
      expect(source).toContain("requireUser(request)");
      expect(source).not.toContain("MEDICAL_API_URL");
      expect(source).not.toContain("MEDICAL_API_TOKEN");
      expect(source).not.toContain("getAgentClinicCredential");
      expect(source).not.toContain('from "../_shared/mobmedical.ts"');
      expect(source).not.toContain("mobmedical.");
      expect(source).not.toContain("fetch(");
      expect(source).not.toContain('Access-Control-Allow-Origin": "*"');
    }

    expect(mobmedical).toContain('requireOwnedRecord(service, "agents", input.agent_id, user.id)');
    expect(mobmedical).toContain('"external_effects_off"');
    expect(clinicCreate).toContain('"external_effects_off"');
    expect(clinicCreate).toContain("readValidatedJson(request");

    expect(clinicCreate).not.toContain("response: parsed");
    expect(clinicCreate).not.toContain("\n        url,");

    expect(mobmedical).toContain('"verification_required"');
    expect(mobmedical).not.toContain("loginPatient({ cpf: params.cpf })");
    expect(mobmedical).not.toContain("credentials: { login: cpf, senha: cpf }");
    expect(mobmedical).not.toContain(
      "patient: {\n                  ok: true,\n                  id:",
    );
  });

  it("keeps every clinic simulator path synthetic and removes the production UI mode", async () => {
    const mobmedical = await readProjectFile("supabase/functions/simulator-mobmedical/index.ts");
    const clinicCreate = await readProjectFile(
      "supabase/functions/simulator-clinic-create/index.ts",
    );
    const page = await readProjectFile("src/pages/SimulatorPage.tsx");

    expect(mobmedical).toContain('mode: z.enum(["dryrun", "prod"])');
    expect(
      mobmedical.indexOf('if (input.mode === "prod") throw EXTERNAL_EFFECTS_OFF'),
    ).toBeLessThan(mobmedical.indexOf("const clinicConfig = await loadClinicContext"));
    expect(mobmedical).not.toContain('mode: "prod"');
    expect(clinicCreate).toContain("throw EXTERNAL_EFFECTS_OFF");
    expect(page).not.toContain('"prod"');
    expect(page).not.toContain("simulator-clinic-create");
    expect(page).toContain('mode: "dryrun"');
  });

  it("keeps the shared MobiMedical credential server-side and never presents CPF as a password", async () => {
    const client = await readProjectFile("supabase/functions/_shared/mobmedical.ts");
    const simulator = await readProjectFile("src/pages/SimulatorPage.tsx");
    const wizard = await readProjectFile("src/components/wizard/WizardStep6.tsx");

    expect(client).not.toContain("MEDICAL_API_URL");
    expect(client).toContain('const MEDICAL_API_TOKEN_ENV = "MEDICAL_API_TOKEN"');
    expect(client).toContain("Deno?.env?.get?.(MEDICAL_API_TOKEN_ENV)");
    expect(simulator).not.toContain("MEDICAL_API_TOKEN");
    expect(wizard).not.toContain("MEDICAL_API_TOKEN");
    expect(simulator).not.toContain("Senha (CPF)");
    expect(simulator).not.toContain("buildCredentials");
    expect(wizard).not.toContain("com o CPF como login e senha");
  });

  it("removes anonymous database reads of share tokens and makes rate limits transactional", async () => {
    const migration = await readProjectFile(
      "supabase/migrations/20260712170000_secure_public_simulator_and_agent_credentials.sql",
    );

    expect(migration).toContain("REVOKE SELECT ON public.simulator_shares FROM anon");
    expect(migration).toContain("consume_public_simulator_rate_limit");
    expect(migration).toContain("upsert_agent_credentials_for_service");
    expect(migration).toContain("private.chip_warmup_credentials");
    expect(migration).toContain("REVOKE INSERT, UPDATE ON public.agents FROM authenticated");
    expect(migration).toContain("REVOKE INSERT, UPDATE ON public.devices FROM authenticated");
  });
});
