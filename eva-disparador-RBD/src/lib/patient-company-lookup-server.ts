import {
  normalizePatientCompanyCnpj,
  reduceCofreCompanyReference,
  type PatientCompanyReference,
} from "./patient-company-reference";

const CONFIG_KEYS = ["COFRE_CRM_API_BASE_URL", "COFRE_CRM_API_TOKEN"] as const;
const REQUEST_TIMEOUT_MS = 8_000;
const MAX_RESPONSE_BYTES = 1_048_576;

export type PatientCompanyLookupInput = {
  cnpj: string;
  supabaseUrl: string;
  serviceHeaders: HeadersInit;
  fetchImpl?: typeof fetch;
};

function unavailable(): Error {
  return new Error("company_reference_unavailable");
}

function serverUrl(value: string): URL {
  let url: URL;
  try {
    url = new URL(value);
  } catch {
    throw unavailable();
  }
  if (url.protocol !== "https:" || url.username || url.password || url.search || url.hash) {
    throw unavailable();
  }
  return url;
}

function cofreUrl(value: string, cnpj: string): string {
  const url = serverUrl(value);
  const basePath = url.pathname.replace(/\/+$/, "");
  url.pathname = `${basePath}/api/v1/cnpj/${encodeURIComponent(cnpj)}`;
  url.search = "fields=basic,address&availableFields=false";
  return url.toString();
}

async function readBounded(response: Response): Promise<string> {
  const declaredLength = response.headers.get("content-length");
  if (declaredLength && Number(declaredLength) > MAX_RESPONSE_BYTES) {
    await response.body?.cancel();
    throw unavailable();
  }
  if (!response.body) throw unavailable();

  const reader = response.body.getReader();
  const chunks: Uint8Array[] = [];
  let total = 0;
  try {
    while (true) {
      const { done, value } = await reader.read();
      if (done) break;
      total += value.byteLength;
      if (total > MAX_RESPONSE_BYTES) {
        await reader.cancel();
        throw unavailable();
      }
      chunks.push(value);
    }
  } catch {
    throw unavailable();
  }
  const bytes = new Uint8Array(total);
  let offset = 0;
  for (const chunk of chunks) {
    bytes.set(chunk, offset);
    offset += chunk.byteLength;
  }
  return new TextDecoder().decode(bytes);
}

async function fetchJson(
  fetchImpl: typeof fetch,
  url: string,
  init: RequestInit,
): Promise<unknown> {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), REQUEST_TIMEOUT_MS);
  try {
    const response = await fetchImpl(url, {
      ...init,
      redirect: "error",
      signal: controller.signal,
    });
    if (!response.ok) throw unavailable();
    const text = await readBounded(response);
    try {
      return JSON.parse(text) as unknown;
    } catch {
      throw unavailable();
    }
  } catch {
    throw unavailable();
  } finally {
    clearTimeout(timer);
  }
}

async function getServerConfig(
  fetchImpl: typeof fetch,
  supabaseUrl: string,
  serviceHeaders: HeadersInit,
  requestedKey: (typeof CONFIG_KEYS)[number],
): Promise<string> {
  const base = serverUrl(supabaseUrl);
  base.pathname = `${base.pathname.replace(/\/+$/, "")}/rest/v1/rpc/get_crm_erp_server_config`;
  const headers = new Headers(serviceHeaders);
  headers.set("content-type", "application/json");
  headers.set("accept", "application/json");
  const value = await fetchJson(fetchImpl, base.toString(), {
    method: "POST",
    headers,
    body: JSON.stringify({ requested_key: requestedKey }),
  });
  if (typeof value !== "string" || !value.trim()) throw unavailable();
  return value.trim();
}

export async function lookupPatientCompanyReference(
  input: PatientCompanyLookupInput,
): Promise<PatientCompanyReference> {
  const cnpj = normalizePatientCompanyCnpj(input.cnpj);
  const fetchImpl = input.fetchImpl ?? fetch;
  const [baseUrl, token] = await Promise.all(
    CONFIG_KEYS.map((key) =>
      getServerConfig(fetchImpl, input.supabaseUrl, input.serviceHeaders, key),
    ),
  );
  if (token.length > 4_096) throw unavailable();
  const response = await fetchJson(fetchImpl, cofreUrl(baseUrl, cnpj), {
    method: "GET",
    headers: {
      authorization: `Bearer ${token}`,
      accept: "application/json",
    },
  });
  try {
    return reduceCofreCompanyReference(cnpj, response);
  } catch {
    throw unavailable();
  }
}
