import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { readFile } from "node:fs/promises";
import { resolve } from "node:path";

vi.mock("../../supabase/functions/_shared/request-security.ts", () => ({
  HttpError: class HttpError extends Error {
    constructor(
      readonly status: number,
      readonly code: string,
      message: string,
    ) {
      super(message);
    }
  },
}));

import { readClinicCatalog } from "../../supabase/functions/_shared/clinic-catalog-handler.ts";

const token = "synthetic-lsx-token-do-not-use";
const base = "https://portal.mobimedical.com.br";
const input = {
  empresa_id: "11111111-1111-4111-8111-111111111111",
  product_id: "22222222-2222-4222-8222-222222222222",
  beneficiary_client_id: "33333333-3333-4333-8333-333333333333",
  action: "specialties" as const,
};

function dependencies() {
  return {
    snapshot: async () => ({
      empresaId: input.empresa_id,
      productId: input.product_id,
      beneficiaryClientId: input.beneficiary_client_id,
    }),
    provider: async () => ({
      provider_key: "MOBIMEDICAL",
      enabled: true,
      default_agent_id: "same-company-agent",
      base_url: base,
    }),
    agentAllowed: async (empresaId: string, agentId: string) =>
      empresaId === input.empresa_id && agentId === "same-company-agent",
  };
}

describe("central MobiMedical server token", () => {
  const fetchMock = vi.fn();

  beforeEach(() => {
    fetchMock.mockReset();
    vi.stubGlobal("fetch", fetchMock);
    vi.stubGlobal("Deno", {
      env: {
        get: (name: string) => (name === "MEDICAL_API_TOKEN" ? token : undefined),
      },
    });
  });

  afterEach(() => {
    vi.restoreAllMocks();
    vi.unstubAllGlobals();
  });

  it("sends the server secret only to the allowlisted MobiMedical/LSX endpoint", async () => {
    fetchMock.mockResolvedValue(
      Response.json([{ id: 7, name: "Clínica geral", api_token: token }]),
    );
    const log = vi.spyOn(console, "log").mockImplementation(() => {});

    const result = await readClinicCatalog(input, dependencies());

    expect(fetchMock).toHaveBeenCalledOnce();
    const [url, init] = fetchMock.mock.calls[0] as [string, RequestInit];
    expect(url).toBe(`${base}/api/clinic/scheduling/specialties/`);
    expect(new Headers(init.headers).get("Authorization")).toBe(`Bearer ${token}`);
    expect(result).toEqual({
      action: "specialties",
      result: [
        {
          id: 7,
          name: "Clínica geral",
          priceRule: "ESPECIALISTA",
          nonSubscriberCents: 14990,
          subscriberCents: 9990,
        },
      ],
      externalEffects: false,
    });
    expect(JSON.stringify(result)).not.toContain(token);
    expect(JSON.stringify(log.mock.calls)).not.toContain(token);
  });

  it("fails closed without the shared secret and makes no outbound request", async () => {
    vi.stubGlobal("Deno", { env: { get: () => undefined } });

    await expect(readClinicCatalog(input, dependencies())).rejects.toMatchObject({
      status: 409,
      code: "clinic_provider_not_ready",
    });
    expect(fetchMock).not.toHaveBeenCalled();
  });

  it("does not read the shared secret or call LSX before tenant and provider authorization", async () => {
    const getEnv = vi.fn((name: string) => (name === "MEDICAL_API_TOKEN" ? token : undefined));
    vi.stubGlobal("Deno", { env: { get: getEnv } });

    const wrongTenant = dependencies();
    wrongTenant.snapshot = async () => ({
      empresaId: "99999999-9999-4999-8999-999999999999",
      productId: input.product_id,
      beneficiaryClientId: input.beneficiary_client_id,
    });
    await expect(readClinicCatalog(input, wrongTenant)).rejects.toMatchObject({ status: 403 });
    expect(getEnv).not.toHaveBeenCalledWith("MEDICAL_API_TOKEN");
    expect(fetchMock).not.toHaveBeenCalled();

    const wrongProvider = dependencies();
    wrongProvider.provider = async () => ({
      provider_key: "OTHER_PROVIDER",
      enabled: true,
      default_agent_id: "same-company-agent",
      base_url: base,
    });
    await expect(readClinicCatalog(input, wrongProvider)).rejects.toMatchObject({
      status: 409,
      code: "clinic_provider_not_ready",
    });
    expect(getEnv).not.toHaveBeenCalledWith("MEDICAL_API_TOKEN");
    expect(fetchMock).not.toHaveBeenCalled();
  });

  it("routes every live MobiMedical caller through the environment-backed adapter", async () => {
    const files = [
      "supabase/functions/_shared/clinic-catalog-handler.ts",
      "supabase/functions/eva-clinic-appointment/index.ts",
      "supabase/functions/eva-clinic-emergency-session/index.ts",
      "supabase/functions/eva-clinic-patient-onboarding/index.ts",
      "supabase/functions/eva-clinic-patient-import-preview/index.ts",
      "supabase/functions/eva-clinic-readiness/index.ts",
      "supabase/functions/_shared/clinic-whatsapp-video-session.ts",
      "supabase/functions/process-message/index.ts",
    ];
    const sources = await Promise.all(
      files.map((file) => readFile(resolve(process.cwd(), file), "utf8")),
    );
    for (const source of sources.slice(0, 6)) {
      expect(source).toContain("getMedicalConfigFromEnv");
      expect(source).not.toContain("getAgentClinicCredential");
      expect(source).not.toContain("get_agent_clinic_credentials_for_service");
    }

    const videoSession = sources[6];
    expect(videoSession).toContain("medicalToken?: string | null");
    expect(videoSession).toContain(
      "provider.getMedicalConfig(claim.providerBaseUrl, options.medicalToken!)",
    );
    expect(videoSession).not.toContain("getAgentClinicCredential");
    expect(videoSession).not.toContain("get_agent_clinic_credentials_for_service");

    const processMessage = sources[7];
    const tokenReadIndex = processMessage.indexOf("medicalToken = mobmedical.getMedicalApiToken()");
    const videoIssueIndex = processMessage.indexOf("issueWhatsAppVideoSession({", tokenReadIndex);
    expect(tokenReadIndex).toBeGreaterThanOrEqual(0);
    expect(videoIssueIndex).toBeGreaterThan(tokenReadIndex);
    expect(processMessage).toContain("medicalToken,");
    expect(processMessage).not.toContain("getAgentClinicCredential");
    expect(processMessage).not.toContain("get_agent_clinic_credentials_for_service");
  });
});
