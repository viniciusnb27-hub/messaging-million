import type { LeadVaultTransport } from "./http-client";

const QUERY_PATH = "/api/lead-data/v1/query";

/** A browser may talk only to EVA's same-origin gateway. The gateway, not the
 * browser, resolves tenant authority and private Lead Data connectivity. */
export class LeadDataGatewayError extends Error {
  constructor(
    readonly status: number,
    readonly code: string,
  ) {
    super(code);
    this.name = "LeadDataGatewayError";
  }
}

export function isLeadDataUnavailable(error: unknown) {
  return error instanceof LeadDataGatewayError && error.status === 503;
}

export function createSameOriginLeadDataTransport(input: {
  accessToken?: string | null;
  fetchImpl?: typeof fetch;
}): LeadVaultTransport {
  const accessToken = input.accessToken?.trim();
  const fetchImpl = input.fetchImpl ?? fetch;

  return async ({ empresaId, operation, filters, limit }) => {
    if (!accessToken) throw new LeadDataGatewayError(401, "LEAD_DATA_CONTEXT_REQUIRED");
    const response = await fetchImpl(QUERY_PATH, {
      method: "POST",
      credentials: "same-origin",
      headers: {
        authorization: `Bearer ${accessToken}`,
        "content-type": "application/json",
      },
      body: JSON.stringify({ empresaId, operation, filters, limit }),
    });
    const payload = (await response.json().catch(() => null)) as {
      data?: unknown;
      error?: unknown;
      meta?: { externalEffects?: unknown };
    } | null;
    if (
      !response.ok ||
      !payload ||
      ("error" in payload && typeof payload.error === "string") ||
      payload.meta?.externalEffects === true ||
      !("data" in payload)
    ) {
      const code = typeof payload?.error === "string" ? payload.error : "lead_data_unavailable";
      throw new LeadDataGatewayError(response.status, code);
    }
    return payload.data;
  };
}
