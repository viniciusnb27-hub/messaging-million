import { execFileSync } from "node:child_process";
import { readdir, readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";

const readProjectFile = (path: string) => readFile(resolve(process.cwd(), path), "utf8");

describe("Edge Function security contract", () => {
  it("keeps the inventory, public config, and secure environment examples aligned", () => {
    expect(() =>
      execFileSync(process.execPath, ["scripts/validate-edge-functions.mjs"], {
        cwd: process.cwd(),
      }),
    ).not.toThrow();
  });

  it("does not allow wildcard browser origins in any Edge Function", async () => {
    const root = resolve(process.cwd(), "supabase/functions");
    const entries = await readdir(root, { withFileTypes: true });
    const candidates = await Promise.all(
      entries
        .filter((entry) => entry.isDirectory() && entry.name !== "_shared")
        .map((entry) => readFile(resolve(root, entry.name, "index.ts"), "utf8").catch(() => null)),
    );
    const sources = candidates.filter((source): source is string => source !== null);

    for (const source of sources) {
      expect(source).not.toMatch(/Access-Control-Allow-Origin["']?\s*:\s*["']\*["']/);
    }
  });

  it("requires authenticated access for paid providers and retires the global clinic probe", async () => {
    const apify = await readProjectFile("supabase/functions/apify-google-maps/index.ts");
    const variations = await readProjectFile("supabase/functions/generate-variations/index.ts");
    const probe = await readProjectFile("supabase/functions/mobmedical-probe/index.ts");

    expect(apify).toContain("requireUser(request)");
    expect(apify).toContain("consumeUserRateLimit");
    expect(variations).toContain("requireUser(request)");
    expect(variations).toContain("consumeUserRateLimit");
    expect(probe).toContain("function_retired");
    expect(probe).not.toContain("MEDICAL_API_TOKEN");
  });

  it("keeps undeclared remote diagnostics retired and authenticated", async () => {
    for (const path of [
      "supabase/functions/agent-runtime-diagnostics/index.ts",
      "supabase/functions/clinic-test-connection/index.ts",
    ]) {
      const source = await readProjectFile(path);
      expect(source).toContain("function_retired");
      expect(source).not.toContain("createServiceClient");
    }
  });

  it("fails closed with a per-device provider token", async () => {
    const helper = await readProjectFile("supabase/functions/_shared/request-security.ts");

    expect(helper).toContain("verify_provider_webhook_auth_for_service");
    expect(helper).toContain("x-eva-webhook-token");
    expect(helper).toContain("token.length < 32");
    expect(helper).not.toContain("EVA_WEBHOOK_HMAC_SECRET");
  });

  it("validates internal calls against the database hash and the exact service credential", async () => {
    const helper = await readProjectFile("supabase/functions/_shared/request-security.ts");
    const processMessage = await readProjectFile("supabase/functions/process-message/index.ts");
    const transfer = await readProjectFile("supabase/functions/transfer-on-pause/index.ts");

    expect(helper).toContain("verify_internal_request_secret_for_service");
    expect(helper).not.toContain('env("EVA_INTERNAL_REQUEST_SECRET")');
    expect(helper).not.toContain('startsWith("sb_secret_")');
    expect(helper).not.toContain('role === "service_role"');
    expect(helper).toContain("secureEqual(bearerToken, runtimeServiceRoleToken)");
    expect(processMessage).toContain("await requireGatewayVerifiedServiceRoleToken(req)");
    expect(transfer).toContain("await requireGatewayVerifiedServiceRoleToken(req)");
  });

  it("protects legacy AI and transfer endpoints with the shared request boundary", async () => {
    const advanced = await readProjectFile("supabase/functions/advanced-agent-report/index.ts");
    const report = await readProjectFile("supabase/functions/ai-report-openai/index.ts");
    const transfer = await readProjectFile("supabase/functions/transfer-on-pause/index.ts");

    for (const source of [advanced, report, transfer]) {
      expect(source).toContain("handlePreflight(req)");
      expect(source).toContain("requirePost(req)");
      expect(source).not.toContain('"Access-Control-Allow-Origin": "*"');
    }
    expect(advanced).toContain("consumeUserRateLimit");
    expect(report).toContain("consumeUserRateLimit");
    expect(transfer).toContain("requireInternalRequest(req)");
  });

  it("hardens clinic simulators behind the shared authenticated boundary", async () => {
    const clinicCreate = await readProjectFile(
      "supabase/functions/simulator-clinic-create/index.ts",
    );
    const mobmedical = await readProjectFile("supabase/functions/simulator-mobmedical/index.ts");

    for (const source of [clinicCreate, mobmedical]) {
      expect(source).toContain("handlePreflight(request)");
      expect(source).toContain("requirePost(request)");
      expect(source).toContain("requireUser(request)");
      expect(source).toContain("readValidatedJson(request");
      expect(source).not.toContain('"Access-Control-Allow-Origin": "*"');
    }
    expect(mobmedical).toContain('"external_effects_off"');
    expect(clinicCreate).toContain('"external_effects_off"');
    expect(mobmedical).not.toContain('from "../_shared/mobmedical.ts"');
    expect(clinicCreate).not.toContain('from "../_shared/mobmedical.ts"');
  });

  it("keeps clinic magic links short-lived and appointment mutations fail-closed", async () => {
    const simulator = await readProjectFile("supabase/functions/simulator-mobmedical/index.ts");
    const appointment = await readProjectFile("supabase/functions/eva-clinic-appointment/index.ts");
    const boundaries = await readProjectFile(
      "supabase/functions/_shared/clinic-runtime-boundaries.ts",
    );

    expect(simulator).toContain("result: createDryRunPatientSession()");
    expect(boundaries).toContain("crypto.randomUUID()");
    expect(boundaries).toContain("15 * 60 * 1000");
    expect(boundaries).toContain('"patient-session"');
    expect(boundaries).not.toContain("expires_at: null");
    expect(appointment).toContain("action: z.enum([...CLINIC_APPOINTMENT_ACTIONS])");
    expect(boundaries).not.toContain('"cancel"');
    expect(boundaries).not.toContain('"reschedule"');
  });
});
