export const SALVY_VIRTUAL_PHONE_ACCOUNTS_URL =
  "https://api.salvy.com.br/api/v2/virtual-phone-accounts";
export const SALVY_AREA_CODES_PATH = "/area-codes?available=true";
const REQUEST_MARKER_FIELD = "evaProvisioningRequestId";

export type SalvyProvisionRequest = {
  areaCode: string;
  name?: string | null;
  costCenter?: string | null;
  employeeId?: string | null;
  customFields?: Record<string, string | number | boolean>;
  reconciliationMarker: string;
};

export type SalvyProvisionReceipt = {
  providerResourceId: string;
  responseStatus: number;
};

export class SalvyProvisioningError extends Error {
  constructor(
    readonly code: string,
    readonly outcome: "failed" | "unknown",
  ) {
    super(code);
    this.name = "SalvyProvisioningError";
  }
}

type Fetcher = typeof fetch;

function withTimeout(fetcher: Fetcher, timeoutMs: number): Fetcher {
  return ((input: RequestInfo | URL, init: RequestInit = {}) => {
    const controller = new AbortController();
    const timeout = setTimeout(() => controller.abort(), timeoutMs);
    const signal = init.signal
      ? AbortSignal.any([init.signal, controller.signal])
      : controller.signal;
    return fetcher(input, { ...init, signal }).finally(() => clearTimeout(timeout));
  }) as Fetcher;
}

async function readJson(response: Response): Promise<unknown> {
  const text = await response.text();
  if (!text) return {};
  try {
    return JSON.parse(text);
  } catch {
    throw new SalvyProvisioningError("salvy_invalid_json_response", "unknown");
  }
}

function records(value: unknown): unknown[] | null {
  if (Array.isArray(value)) return value;
  if (!value || typeof value !== "object") return null;
  const object = value as Record<string, unknown>;
  for (const key of ["data", "items", "results", "areaCodes", "area_codes"]) {
    if (Array.isArray(object[key])) return object[key] as unknown[];
  }
  return null;
}

function areaCodeOf(value: unknown): { code: string; available?: boolean } | null {
  if (typeof value === "string" || typeof value === "number") {
    return { code: String(value).trim() };
  }
  if (!value || typeof value !== "object" || Array.isArray(value)) return null;
  const object = value as Record<string, unknown>;
  const code = object.areaCode ?? object.area_code ?? object.code ?? object.ddd;
  if (typeof code !== "string" && typeof code !== "number") return null;
  const available = object.available;
  return {
    code: String(code).trim(),
    ...(typeof available === "boolean" ? { available } : {}),
  };
}

export function normalizeAvailableAreaCodes(payload: unknown): string[] {
  const list = records(payload);
  if (!list) throw new SalvyProvisioningError("salvy_area_codes_response_invalid", "failed");
  return [
    ...new Set(
      list.flatMap((item) => {
        const parsed = areaCodeOf(item);
        return parsed?.code && parsed.available !== false ? [parsed.code] : [];
      }),
    ),
  ].sort();
}

export async function listSalvyAvailableAreaCodes(
  fetcher: Fetcher,
  token: string,
): Promise<string[]> {
  const result = await providerRequest(fetcher, token, SALVY_AREA_CODES_PATH, { method: "GET" });
  if (!result.response.ok) {
    throw new SalvyProvisioningError(
      result.response.status >= 500
        ? "salvy_area_codes_outcome_unknown"
        : "salvy_area_codes_unavailable",
      result.response.status >= 500 ? "unknown" : "failed",
    );
  }
  return normalizeAvailableAreaCodes(result.body);
}

async function providerRequest(
  fetcher: Fetcher,
  token: string,
  path: string,
  init: RequestInit,
): Promise<{ response: Response; body: unknown }> {
  try {
    const response = await withTimeout(fetcher, 12_000)(
      `${SALVY_VIRTUAL_PHONE_ACCOUNTS_URL}${path}`,
      {
        ...init,
        redirect: "error",
        headers: {
          Authorization: `Bearer ${token}`,
          "Content-Type": "application/json",
          ...(init.headers ?? {}),
        },
      },
    );
    return { response, body: await readJson(response) };
  } catch (error) {
    if (error instanceof SalvyProvisioningError) throw error;
    throw new SalvyProvisioningError("salvy_provider_outcome_unknown", "unknown");
  }
}

function providerId(body: unknown): string | null {
  if (!body || typeof body !== "object" || Array.isArray(body)) return null;
  const root = body as Record<string, unknown>;
  const data =
    root.data && typeof root.data === "object" ? (root.data as Record<string, unknown>) : null;
  const account =
    root.account && typeof root.account === "object"
      ? (root.account as Record<string, unknown>)
      : null;
  const id = root.id ?? data?.id ?? account?.id;
  return typeof id === "string" || typeof id === "number" ? String(id).trim() || null : null;
}

export async function createSalvyVirtualPhoneAccount(
  fetcher: Fetcher,
  token: string,
  request: SalvyProvisionRequest,
): Promise<SalvyProvisionReceipt> {
  const areaCode = request.areaCode.trim();
  if (
    !/^\d+$/.test(areaCode) ||
    !Number.isSafeInteger(Number(areaCode)) ||
    !token.trim() ||
    !request.reconciliationMarker.trim()
  ) {
    throw new SalvyProvisioningError("salvy_provisioning_input_invalid", "failed");
  }

  const availableCodes = await listSalvyAvailableAreaCodes(fetcher, token);
  if (!availableCodes.includes(areaCode)) {
    throw new SalvyProvisioningError("salvy_area_code_not_available", "failed");
  }

  const customFields = [
    ...Object.entries(request.customFields ?? {}).map(([label, value]) => ({
      label,
      type: "text",
      value: String(value),
    })),
    { label: REQUEST_MARKER_FIELD, type: "text", value: request.reconciliationMarker },
  ];
  const payload = {
    areaCode: Number(areaCode),
    ...(request.name ? { name: request.name } : {}),
    ...(request.costCenter ? { costCenter: request.costCenter } : {}),
    ...(request.employeeId ? { employeeId: request.employeeId } : {}),
    customFields,
  };
  const result = await providerRequest(fetcher, token, "", {
    method: "POST",
    body: JSON.stringify(payload),
  });
  if (!result.response.ok) {
    throw new SalvyProvisioningError(
      result.response.status >= 500 ? "salvy_create_outcome_unknown" : "salvy_create_rejected",
      result.response.status >= 500 ? "unknown" : "failed",
    );
  }
  const id = providerId(result.body);
  if (!id) throw new SalvyProvisioningError("salvy_create_receipt_missing_id", "unknown");
  return { providerResourceId: id, responseStatus: result.response.status };
}

export function reconcileSalvyVirtualPhoneAccount(
  payload: unknown,
  marker: string,
): { status: "reconciled_created"; providerResourceId: string } | { status: "reconciled_absent" } {
  const list = records(payload);
  if (!list) throw new SalvyProvisioningError("salvy_inventory_response_invalid", "unknown");
  if (payload && typeof payload === "object" && !Array.isArray(payload)) {
    const page = payload as Record<string, unknown>;
    const count = page.count ?? page.total;
    const next = page.next ?? page.nextPage ?? page.next_page;
    if (
      (typeof count === "number" && count > list.length) ||
      (next !== undefined && next !== null && next !== false && next !== "")
    ) {
      throw new SalvyProvisioningError("salvy_inventory_incomplete_for_reconciliation", "unknown");
    }
  }
  const matches = list.flatMap((item) => {
    if (!item || typeof item !== "object" || Array.isArray(item)) {
      throw new SalvyProvisioningError("salvy_inventory_response_invalid", "unknown");
    }
    const account = item as Record<string, unknown>;
    if (typeof account.id !== "string" && typeof account.id !== "number") {
      throw new SalvyProvisioningError("salvy_inventory_response_invalid", "unknown");
    }
    const fields = account.customFields ?? account.custom_fields;
    if (Array.isArray(fields)) {
      const match = fields.some((field) => {
        if (!field || typeof field !== "object" || Array.isArray(field)) return false;
        const item = field as Record<string, unknown>;
        return item.label === REQUEST_MARKER_FIELD && item.value === marker;
      });
      return match ? [String(account.id)] : [];
    }
    if (!fields || typeof fields !== "object") return [];
    const savedMarker = (fields as Record<string, unknown>)[REQUEST_MARKER_FIELD];
    return savedMarker === marker ? [String(account.id)] : [];
  });
  if (matches.length > 1)
    throw new SalvyProvisioningError("salvy_reconciliation_ambiguous", "unknown");
  return matches.length === 1
    ? { status: "reconciled_created", providerResourceId: matches[0] }
    : { status: "reconciled_absent" };
}

export function evaluateSalvyProvisioningGate(input: {
  SALVY_PROVISIONING_ENABLED?: string;
  EXTERNAL_EFFECTS?: string;
  EVA_EXTERNAL_EFFECTS?: string;
}): boolean {
  return [
    input.SALVY_PROVISIONING_ENABLED,
    input.EXTERNAL_EFFECTS,
    input.EVA_EXTERNAL_EFFECTS,
  ].every((value) => value?.trim().toLowerCase() === "true");
}
