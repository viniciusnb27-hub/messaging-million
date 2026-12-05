import { afterEach, describe, expect, it, vi } from "vitest";
import { lookupPatientCompanyReference } from "../../src/lib/patient-company-lookup-server";

const input = {
  cnpj: "11222333000181",
  supabaseUrl: "https://eva.example/supabase",
  serviceHeaders: { apikey: "supabase-service-key", authorization: "Bearer supabase-service-key" },
};
const cofrePayload = {
  cnpj: "11222333000181",
  basic: { razaoSocial: "Empresa Exemplo", nomeFantasia: "Exemplo" },
  address: { logradouro: "Rua A", municipio: "Curitiba", uf: "PR", cep: "80000000" },
  tax: { secret: "tax" },
  qsa: [{ name: "private" }],
};

function jsonResponse(value: unknown, status = 200): Response {
  return new Response(JSON.stringify(value), {
    status,
    headers: { "content-type": "application/json" },
  });
}

function configuredFetch(payload: unknown = cofrePayload) {
  const fetchImpl = vi
    .fn<typeof fetch>()
    .mockResolvedValueOnce(jsonResponse("https://cofre.internal/gateway/"))
    .mockResolvedValueOnce(jsonResponse("cofre-secret-token"))
    .mockResolvedValueOnce(jsonResponse(payload));
  return fetchImpl;
}

afterEach(() => vi.useRealTimers());

describe("server patient company lookup", () => {
  it("uses only internal Cofre, safe fields, and returns minimized data", async () => {
    const fetchImpl = configuredFetch();
    const result = await lookupPatientCompanyReference({ ...input, fetchImpl });
    expect(result.companyName).toBe("Empresa Exemplo");
    expect(JSON.stringify(result)).not.toMatch(/tax|private|cofre-secret-token/i);
    expect(fetchImpl).toHaveBeenCalledTimes(3);
    const rpcCalls = fetchImpl.mock.calls.slice(0, 2);
    expect(rpcCalls.map(([url]) => String(url))).toEqual([
      "https://eva.example/supabase/rest/v1/rpc/get_crm_erp_server_config",
      "https://eva.example/supabase/rest/v1/rpc/get_crm_erp_server_config",
    ]);
    expect(rpcCalls.every(([, init]) => init?.redirect === "error")).toBe(true);
    expect(rpcCalls.map(([, init]) => JSON.parse(String(init?.body)))).toEqual([
      { requested_key: "COFRE_CRM_API_BASE_URL" },
      { requested_key: "COFRE_CRM_API_TOKEN" },
    ]);
    const [cofreUrl, cofreInit] = fetchImpl.mock.calls[2];
    expect(String(cofreUrl)).toBe(
      "https://cofre.internal/gateway/api/v1/cnpj/11222333000181?fields=basic,address&availableFields=false",
    );
    expect(new Headers(cofreInit?.headers).get("authorization")).toBe("Bearer cofre-secret-token");
    expect(cofreInit?.redirect).toBe("error");
    expect(new Headers(cofreInit?.headers).get("apikey")).toBeNull();
    expect(JSON.stringify(cofreInit?.headers)).not.toContain("supabase-service-key");
  });

  it.each([
    ["missing config", [jsonResponse(null), jsonResponse(null)]],
    [
      "Cofre 404",
      [
        jsonResponse("https://cofre.internal"),
        jsonResponse("token"),
        jsonResponse({ error: "private upstream body" }, 404),
      ],
    ],
    ["invalid configured URL", [jsonResponse("http://outside.example"), jsonResponse("token")]],
    [
      "CNPJ mismatch",
      [
        jsonResponse("https://cofre.internal"),
        jsonResponse("token"),
        jsonResponse({ ...cofrePayload, cnpj: "11444777000161" }),
      ],
    ],
    [
      "schema drift",
      [
        jsonResponse("https://cofre.internal"),
        jsonResponse("token"),
        jsonResponse({ basic: null }),
      ],
    ],
  ])("fails closed for %s without disclosing provider details", async (_case, responses) => {
    const fetchImpl = vi.fn<typeof fetch>();
    for (const response of responses as Response[]) fetchImpl.mockResolvedValueOnce(response);
    await expect(lookupPatientCompanyReference({ ...input, fetchImpl })).rejects.toThrow(
      "company_reference_unavailable",
    );
  });

  it("does not call configuration or provider for an invalid CNPJ", async () => {
    const fetchImpl = vi.fn<typeof fetch>();
    await expect(
      lookupPatientCompanyReference({ ...input, cnpj: "11222333000180", fetchImpl }),
    ).rejects.toThrow("invalid_cnpj");
    expect(fetchImpl).not.toHaveBeenCalled();
  });

  it("rejects a configured Cofre endpoint with credentials, query, or fragment", async () => {
    const fetchImpl = configuredFetch();
    fetchImpl
      .mockReset()
      .mockResolvedValueOnce(jsonResponse("https://user:pass@cofre.internal/path"))
      .mockResolvedValueOnce(jsonResponse("token"));
    await expect(lookupPatientCompanyReference({ ...input, fetchImpl })).rejects.toThrow(
      "company_reference_unavailable",
    );
    expect(fetchImpl).toHaveBeenCalledTimes(2);
  });

  it("aborts a stalled internal request and returns only a generic error", async () => {
    vi.useFakeTimers();
    const fetchImpl = vi.fn<typeof fetch>(
      (_url, init) =>
        new Promise((_resolve, reject) => {
          init?.signal?.addEventListener("abort", () =>
            reject(new Error("token-bearing network error")),
          );
        }),
    );
    const promise = lookupPatientCompanyReference({ ...input, fetchImpl });
    const rejection = expect(promise).rejects.toThrow("company_reference_unavailable");
    await vi.advanceTimersByTimeAsync(8_000);
    await rejection;
  });

  it("rejects oversized responses", async () => {
    const fetchImpl = configuredFetch();
    fetchImpl
      .mockReset()
      .mockResolvedValueOnce(jsonResponse("https://cofre.internal"))
      .mockResolvedValueOnce(jsonResponse("token"))
      .mockResolvedValueOnce(new Response("{}", { headers: { "content-length": "1048577" } }));
    await expect(lookupPatientCompanyReference({ ...input, fetchImpl })).rejects.toThrow(
      "company_reference_unavailable",
    );
  });
});
