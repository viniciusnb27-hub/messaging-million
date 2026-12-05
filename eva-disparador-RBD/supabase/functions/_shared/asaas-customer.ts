// One way to find or create the Asaas customer of a CPF/CNPJ, shared by every
// door that charges (patient plan, CRM sale, nominal PIX, GestorFlow).
//
// Old Asaas accounts hold several customers with the same document, and two
// checkouts of the same person could each search, find nothing and POST one
// more. Here: deleted customers are skipped, one candidate is chosen
// deterministically, and (with a lock) one CPF/CNPJ per Asaas account maps to
// one customer, with a short lease so only one request may create it.

export type AsaasCustomerWanted = {
  document: string;
  legalName: string;
  externalReference: string;
};

export type AsaasCustomerSelection = {
  customerId: string | null;
  reason: "none" | "single" | "eva_reference" | "same_name" | "most_recent";
  candidates: number;
  deletedIgnored: number;
};

/** Stable codes only; each door turns them into its own error type. */
export type AsaasCustomerFail = (code: string) => never;

const EVA_REFERENCE = /^eva[_:-]/i;
const ASAAS_CUSTOMER_ID = /^cus_\d+$/;
const PROVIDER_ID = /^[A-Za-z0-9_-]{1,100}$/;

function record(value: unknown, fail: AsaasCustomerFail): Record<string, unknown> {
  if (!value || typeof value !== "object" || Array.isArray(value)) fail("invalid_response");
  return value as Record<string, unknown>;
}

/** CPF/CNPJ without punctuation; the new alphanumeric CNPJ keeps its letters. */
function documentKey(value: unknown): string {
  return String(value ?? "")
    .replace(/[\s./-]/g, "")
    .toUpperCase();
}

function validDay(value: unknown): value is string {
  return typeof value === "string" && /^\d{4}-\d{2}-\d{2}$/.test(value);
}

function normalizedName(value: unknown): string {
  return String(value ?? "")
    .normalize("NFD")
    .replace(/\p{M}/gu, "")
    .toLowerCase()
    .replace(/[^a-z0-9]+/g, " ")
    .trim();
}

/** Asaas customer ids ("cus_000005219613") grow with time: a longer or larger one is newer. */
function compareCustomerIds(a: string, b: string): number {
  return a.length - b.length || (a < b ? -1 : a > b ? 1 : 0);
}

/** The id of a customer record that carries the wanted document. */
export function asaasCustomerId(value: unknown, document: string, fail: AsaasCustomerFail): string {
  const customer = record(value, fail);
  if (documentKey(customer.cpfCnpj) !== documentKey(document)) fail("customer_mismatch");
  const id = customer.id;
  if (typeof id !== "string" || !PROVIDER_ID.test(id)) fail("invalid_identifier");
  return id;
}

/**
 * Picks one customer among the search results: skip deleted ones, prefer a
 * customer the EVA created (externalReference "eva_…" or this reference),
 * then the same normalized name, then the most recent. Every candidate must
 * carry the wanted document; anything undecidable fails closed.
 */
export function selectAsaasCustomer(
  values: unknown[],
  wanted: AsaasCustomerWanted,
  fail: AsaasCustomerFail,
): AsaasCustomerSelection {
  const all = values.map((value) => {
    const customer = record(value, fail);
    return { customer, id: asaasCustomerId(customer, wanted.document, fail) };
  });
  const active = all.filter(({ customer }) => customer.deleted !== true);
  const base = { candidates: active.length, deletedIgnored: all.length - active.length };
  if (new Set(active.map(({ id }) => id)).size !== active.length) fail("ambiguous_customer");
  if (!active.length) return { customerId: null, reason: "none", ...base };
  if (active.length === 1) return { customerId: active[0].id, reason: "single", ...base };

  const wantedName = normalizedName(wanted.legalName);
  const scored = active.map((entry) => {
    const reference = entry.customer.externalReference;
    const eva =
      typeof reference === "string" &&
      (reference === wanted.externalReference || EVA_REFERENCE.test(reference));
    const sameName = wantedName !== "" && normalizedName(entry.customer.name) === wantedName;
    const created = entry.customer.dateCreated;
    return {
      ...entry,
      eva,
      sameName,
      score: (eva ? 2 : 0) + (sameName ? 1 : 0),
      created: validDay(created) ? created : "",
    };
  });
  const best = Math.max(...scored.map(({ score }) => score));
  const tier = scored
    .filter(({ score }) => score === best)
    .sort(
      (a, b) =>
        (a.created < b.created ? 1 : a.created > b.created ? -1 : 0) ||
        compareCustomerIds(b.id, a.id),
    );
  const [chosen, runnerUp] = tier;
  // Same creation day and ids outside the Asaas format: no safe way to tell which is newer.
  if (
    runnerUp &&
    chosen.created === runnerUp.created &&
    !(ASAAS_CUSTOMER_ID.test(chosen.id) && ASAAS_CUSTOMER_ID.test(runnerUp.id))
  )
    fail("ambiguous_customer");
  const reason =
    tier.length > 1
      ? "most_recent"
      : chosen.eva
        ? "eva_reference"
        : chosen.sameName
          ? "same_name"
          : "most_recent";
  return { customerId: chosen.id, reason, ...base };
}

/** Search results of GET /customers?cpfCnpj=…; a truncated page is undecidable. */
export function asaasCustomerList(value: unknown, fail: AsaasCustomerFail): unknown[] {
  const page = record(value, fail);
  if (!Array.isArray(page.data) || page.hasMore === true) fail("ambiguous_lookup");
  return page.data as unknown[];
}

export type AsaasCustomerClaim =
  | { status: "MAPPED"; customerId: string }
  | { status: "LEASED"; leaseToken: string }
  | { status: "BUSY" };

/** One CPF/CNPJ per Asaas account maps to one customer (database, service role). */
export type AsaasCustomerLock = {
  claim(staleCustomerId?: string): Promise<AsaasCustomerClaim>;
  record(customerId: string, leaseToken: string | null): Promise<void>;
};

type RpcClient = {
  rpc(
    name: string,
    parameters: Record<string, unknown>,
  ): PromiseLike<{ data: unknown; error: unknown }>;
};

async function sha256Hex(value: string): Promise<string> {
  const bytes = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(value));
  return [...new Uint8Array(bytes)].map((byte) => byte.toString(16).padStart(2, "0")).join("");
}

/**
 * The account is identified by a hash of its API key and the person by a hash
 * of the document: neither the key nor the CPF/CNPJ is stored or sent. A `namespace` keeps a
 * door's mapping apart from every other door of the same account.
 */
export function asaasCustomerLock(
  service: RpcClient,
  token: string,
  document: string,
  namespace = "",
): AsaasCustomerLock {
  const keys = (async () => ({
    p_account_scope: await sha256Hex(`eva-asaas-account:${token}`),
    p_document_sha256: await sha256Hex(`${namespace}${documentKey(document)}`),
  }))();
  return {
    async claim(staleCustomerId) {
      const { data, error } = await service.rpc("eva_asaas_customer_claim", {
        ...(await keys),
        p_stale_customer_id: staleCustomerId ?? null,
      });
      const result =
        !error && data && typeof data === "object" ? (data as Record<string, unknown>) : null;
      if (result?.status === "MAPPED" && typeof result.customerId === "string")
        return { status: "MAPPED", customerId: result.customerId };
      if (result?.status === "LEASED" && typeof result.leaseToken === "string")
        return { status: "LEASED", leaseToken: result.leaseToken };
      if (result?.status === "BUSY") return { status: "BUSY" };
      throw new Error("asaas_customer_lock_unavailable");
    },
    async record(customerId, leaseToken) {
      const { error } = await service.rpc("eva_asaas_customer_record", {
        ...(await keys),
        p_customer_id: customerId,
        p_lease_token: leaseToken,
      });
      if (error) throw new Error("asaas_customer_lock_unavailable");
    },
  };
}

export type AsaasCustomerResolution = {
  customerId: string;
  created: boolean;
  selection: AsaasCustomerSelection | null;
  /** The reused customer had another name in Asaas and the EVA name was sent once. */
  renamed?: boolean;
};

/**
 * A reused customer (found by CPF/CNPJ) keeps the name of an old record in Asaas, and the
 * Asaas notifications then greet the person by the wrong name. When the names differ, send the
 * EVA legal name once (POST /customers/{id} with the name only: the document never changes).
 * A failed rename never blocks the charge; it is only logged (ids and codes, no personal data).
 */
async function renameIfNeeded(
  io: { wanted: AsaasCustomerWanted; rename?(customerId: string, name: string): Promise<unknown> },
  customerId: string,
  currentName: unknown,
): Promise<boolean> {
  const wantedName = io.wanted.legalName.trim();
  // Without a name in the Asaas record we cannot tell it differs: no write.
  if (
    !io.rename ||
    !wantedName ||
    typeof currentName !== "string" ||
    !normalizedName(currentName) ||
    normalizedName(currentName) === normalizedName(wantedName)
  )
    return false;
  try {
    await io.rename(customerId, wantedName);
    console.log(JSON.stringify({ event: "asaas_customer_name_updated", customerId }));
    return true;
  } catch (error) {
    console.error(
      JSON.stringify({
        event: "asaas_customer_name_update_failed",
        customerId,
        error_type: error instanceof Error ? error.name : typeof error,
      }),
    );
    return false;
  }
}

/**
 * Finds or creates the customer. `create` is the only provider write; the door
 * marks its own "external effect possible" around it. Without a lock the
 * search + choice still apply (no duplicate from old data), but two parallel
 * requests may still both create.
 */
export async function resolveAsaasCustomer(io: {
  wanted: AsaasCustomerWanted;
  fail: AsaasCustomerFail;
  search(): Promise<unknown[]>;
  read(customerId: string): Promise<unknown>;
  create(): Promise<unknown>;
  /** Optional: POST /customers/{id} with { name } (never the document). */
  rename?(customerId: string, name: string): Promise<unknown>;
  lock?: AsaasCustomerLock | null;
}): Promise<AsaasCustomerResolution> {
  const { wanted, fail, lock } = io;
  let lease: string | null = null;
  if (lock) {
    let claim: AsaasCustomerClaim;
    try {
      claim = await lock.claim();
      if (claim.status === "MAPPED") {
        const mapped = record(await io.read(claim.customerId), fail);
        if (
          mapped.deleted !== true &&
          documentKey(mapped.cpfCnpj) === documentKey(wanted.document)
        ) {
          const renamed = await renameIfNeeded(io, claim.customerId, mapped.name);
          return { customerId: claim.customerId, created: false, selection: null, renamed };
        }
        // Deleted or changed in Asaas: forget it and look again.
        claim = await lock.claim(claim.customerId);
        if (claim.status === "MAPPED") fail("ambiguous_customer");
      }
    } catch (error) {
      if (error instanceof Error && error.message === "asaas_customer_lock_unavailable")
        fail("customer_lock_unavailable");
      throw error;
    }
    if (claim.status !== "LEASED")
      return fail(claim.status === "BUSY" ? "customer_busy" : "ambiguous_customer");
    lease = claim.leaseToken;
  }
  const found = await io.search();
  const selection = selectAsaasCustomer(found, wanted, fail);
  let customerId = selection.customerId;
  let created = false;
  let renamed = false;
  if (!customerId) {
    customerId = asaasCustomerId(await io.create(), wanted.document, fail);
    created = true;
  } else {
    const chosen = found.find(
      (value) =>
        !!value &&
        typeof value === "object" &&
        (value as Record<string, unknown>).id === customerId,
    ) as Record<string, unknown> | undefined;
    renamed = await renameIfNeeded(io, customerId, chosen?.name);
  }
  if (lock) {
    try {
      await lock.record(customerId, lease);
    } catch {
      fail("customer_lock_unavailable");
    }
  }
  return { customerId, created, selection, renamed };
}
