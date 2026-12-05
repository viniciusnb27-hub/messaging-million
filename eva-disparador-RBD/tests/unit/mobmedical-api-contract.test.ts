import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import {
  assertApprovedProviderSessionUrl,
  createEmergencyConsultation,
  deleteTag,
  listPatientTags,
  MobMedicalError,
  updateTag,
} from "../../supabase/functions/_shared/mobmedical.ts";

const base = "https://portal.mobimedical.com.br";
const cfg = { base, token: "unit-test-token" };

describe("MobiMedical documented API contract", () => {
  const fetchMock = vi.fn();

  beforeEach(() => {
    fetchMock.mockReset();
    fetchMock.mockImplementation(() => Promise.resolve(new Response("{}", { status: 200 })));
    vi.stubGlobal("fetch", fetchMock);
  });

  afterEach(() => vi.unstubAllGlobals());

  it("uses documented emergency and tag endpoint methods and payloads", async () => {
    fetchMock.mockResolvedValueOnce(
      new Response(
        JSON.stringify({
          magic_link: `${base}/patient-login/session-token`,
          consultation_code: "PA-123",
          created: true,
          expires_at: null,
        }),
        { status: 200 },
      ),
    );
    await createEmergencyConsultation(
      { cpf: "12345678901", external_url: "https://app.yattatecnologia.com/return" },
      cfg,
    );
    await updateTag({ id: 9, name: "Teste" }, cfg);
    await deleteTag({ id: "9" }, cfg);
    await listPatientTags(cfg);

    expect(fetchMock).toHaveBeenNthCalledWith(
      1,
      `${base}/api/clinic/create-emergency-consultation/`,
      expect.objectContaining({
        method: "POST",
        body: JSON.stringify({
          cpf: "12345678901",
          external_url: "https://app.yattatecnologia.com/return",
        }),
        redirect: "error",
      }),
    );
    expect(fetchMock).toHaveBeenNthCalledWith(
      2,
      `${base}/api/clinic/update-tag/`,
      expect.objectContaining({ method: "PATCH", body: JSON.stringify({ id: 9, name: "Teste" }) }),
    );
    expect(fetchMock).toHaveBeenNthCalledWith(
      3,
      `${base}/api/clinic/delete-tag/`,
      expect.objectContaining({ method: "DELETE", body: JSON.stringify({ id: "9" }) }),
    );
    expect(fetchMock).toHaveBeenNthCalledWith(
      4,
      `${base}/api/clinic/patient-tags/`,
      expect.objectContaining({ method: "GET" }),
    );
  });

  it("accepts only approved HTTPS provider session origins without fetching them", () => {
    expect(assertApprovedProviderSessionUrl(`${base}/patient-login/session-token`)).toBe(
      `${base}/patient-login/session-token`,
    );
    expect(fetchMock).not.toHaveBeenCalled();
  });

  it.each([
    "http://portal.mobimedical.com.br/session",
    "https://attacker.invalid/session",
    "https://portal.mobimedical.com.br@attacker.invalid/session",
    "https://localhost/session",
  ])("rejects an unapproved provider session URL: %s", (url) => {
    expect(() => assertApprovedProviderSessionUrl(url)).toThrow(MobMedicalError);
    expect(fetchMock).not.toHaveBeenCalled();
  });

  it.each([
    {},
    {
      magic_link: `${base}/patient-login/session-token`,
      consultation_code: "",
      created: true,
      expires_at: null,
    },
    {
      magic_link: "https://attacker.invalid/session",
      consultation_code: "PA-123",
      created: true,
      expires_at: null,
    },
    {
      magic_link: `${base}/patient-login/session-token`,
      consultation_code: "PA-123",
      created: "true",
      expires_at: null,
    },
    {
      magic_link: `${base}/patient-login/session-token`,
      consultation_code: "PA-123",
      created: true,
      expires_at: "2026-09-05T00:00:00.000Z",
    },
  ])("rejects malformed emergency provider result %#", async (result) => {
    fetchMock.mockResolvedValueOnce(new Response(JSON.stringify(result), { status: 200 }));
    await expect(createEmergencyConsultation({ cpf: "12345678901" }, cfg)).rejects.toBeInstanceOf(
      MobMedicalError,
    );
  });
});
