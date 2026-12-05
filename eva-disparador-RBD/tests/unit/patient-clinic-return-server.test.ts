import { describe, expect, it } from "vitest";
import server from "@/server";
import { patientPortalClinicReturnUrl } from "@/lib/patient-clinic-return";

describe("legacy MobiMedical callback routing", () => {
  it("moves a direct CRM callback to the patient portal and drops unrelated parameters", async () => {
    const response = await server.fetch(
      new Request(
        "https://runtime.invalid/cliente/saude?consultation_code=GAXIXBXPH4&status=CANCELED&access_token=secret",
        { headers: { host: "crm.yattatecnologia.com" } },
      ),
      {},
      {},
    );

    expect(response.status).toBe(302);
    expect(response.headers.get("location")).toBe(
      "https://app.mobimedical.com.br/cliente/saude?consultation_code=GAXIXBXPH4&status=CANCELED",
    );
    expect(response.headers.get("cache-control")).toContain("no-store");
    expect(response.headers.get("content-length")).toBe("30");
    expect(response.headers.get("content-type")).toBe("text/plain; charset=utf-8");
    expect(response.headers.get("referrer-policy")).toBe("strict-origin-when-cross-origin");
    expect(response.headers.get("location")).not.toContain("secret");
    expect(await response.text()).toBe("Redirecting to patient portal.");
  });

  it("moves the callback nested in an unauthenticated CRM login's next parameter", async () => {
    const next = encodeURIComponent(
      "/cliente/saude?consultation_code=GAXIXBXPH4&status=CANCELED&access_token=secret",
    );
    const response = await server.fetch(
      new Request(`https://runtime.invalid/login?next=${next}`, {
        headers: { host: "crm.yattatecnologia.com" },
      }),
      {},
      {},
    );

    expect(response.status).toBe(302);
    expect(response.headers.get("location")).toBe(
      "https://app.mobimedical.com.br/cliente/saude?consultation_code=GAXIXBXPH4&status=CANCELED",
    );
  });

  it.each([
    [
      "crm.yattatecnologia.com.attacker.example",
      "/cliente/saude",
      "?consultation_code=A&status=CANCELED",
    ],
    ["crm.yattatecnologia.com:443", "/cliente/saude", "?consultation_code=A&status=CANCELED"],
    [
      "crm.yattatecnologia.com",
      "/login",
      "?next=https%3A%2F%2Fevil.example%2Fcliente%2Fsaude%3Fconsultation_code%3DA%26status%3DCANCELED",
    ],
    [
      "crm.yattatecnologia.com",
      "/login",
      "?next=%2Fcrm%3Fconsultation_code%3DA%26status%3DCANCELED",
    ],
    [
      "crm.yattatecnologia.com",
      "/cliente/saude",
      "?consultation_code=A&consultation_code=B&status=CANCELED",
    ],
    [
      "crm.yattatecnologia.com",
      "/cliente/saude",
      "?consultation_code=A&status=CANCELED&status=COMPLETED",
    ],
    ["crm.yattatecnologia.com", "/cliente/saude", "?consultation_code=bad-code&status=CANCELED"],
  ])("does not create a patient redirect for untrusted callback input", (host, path, search) => {
    expect(patientPortalClinicReturnUrl(host, path, search)).toBeNull();
  });

  it("does not interpret the callback query as clinical completion evidence", () => {
    const location = patientPortalClinicReturnUrl(
      "crm.yattatecnologia.com",
      "/cliente/saude",
      "?consultation_code=PA123&status=COMPLETED&token=secret",
    );

    expect(location).toBe(
      "https://app.mobimedical.com.br/cliente/saude?consultation_code=PA123&status=COMPLETED",
    );
  });
});
