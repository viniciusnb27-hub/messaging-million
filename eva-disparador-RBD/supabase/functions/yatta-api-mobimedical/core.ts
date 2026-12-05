// API MobiMedical para parceiros: vidas de empresa pós-paga e elegibilidade.
//
// Esta camada só autentica, recorta e valida. Preço, status da vida, limite de vidas e
// provisionamento clínico ficam no banco (roster pós-pago e estado financeiro da EVA).
// O token só existe aqui em memória: o banco recebe o hash. CPF nunca sai em resposta nem em log.

import { readBodyLimited, sha256Hex } from "../yatta-api-token/core.ts";

const MAX_BODY_BYTES = 65_536;
const DEFAULT_LIMIT = 50;
const MAX_LIMIT = 200;
const TOKEN_PATTERN = /^yat_at_[0-9a-f]{64}$/;
const UUID_PATTERN = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const IDEMPOTENCY_PATTERN = /^[A-Za-z0-9._:-]{16,200}$/;
const CPF_PATTERN = /^\d{11}$/;
const PHONE_PATTERN = /^\+55\d{10,11}$/;

const SCOPE_READ = "mobimedical.lives.read";
const SCOPE_WRITE = "mobimedical.lives.write";
const SCOPE_COMPANIES = "mobimedical.companies.read";
const SCOPE_BILLING = "mobimedical.billing.read";
const MAX_BATCH_ITEMS = 100;
const PERIOD_PATTERN = /^\d{4}-(0[1-9]|1[0-2])$/;

const LIFE_STATUSES = ["provisioning", "active", "suspended", "cancelled", "failed"] as const;
const CANCEL_REASONS = ["terminated", "contract_ended", "partner_request", "other"] as const;

export type LifeStatus = (typeof LIFE_STATUSES)[number];
export type CancelReason = (typeof CANCEL_REASONS)[number];
export type ApiEnvironment = "sandbox" | "production";

export type IntrospectResult =
  | { active: false }
  | {
      active: true;
      api_client_id: string;
      empresa_id: string;
      environment: ApiEnvironment;
      scopes: string[];
    };

/** Recorte da credencial. Vem sempre do token, nunca da requisição. */
export type CredentialScope = { apiClientId: string; empresaId: string };

/** Vida como o banco devolve. O banco guarda só os 2 últimos dígitos do CPF. */
export type LifeRow = {
  id: string;
  companyId: string;
  externalId: string | null;
  fullName: string | null;
  cpfHint: string;
  status: LifeStatus;
  source: "api" | "portal";
  activatedAt: string | null;
  createdAt: string;
};

export type Refusal = {
  error:
    | "company_not_found"
    | "batch_not_found"
    | "batch_too_large"
    | "period_invalid"
    | "life_already_suspended"
    | "life_not_suspended"
    | "life_not_found"
    | "idempotency_conflict"
    | "life_already_active"
    | "life_already_cancelled"
    | "lives_full"
    | "lives_closed"
    | "cpf_invalid"
    | "phone_invalid";
};

export type WriteResult = { life: LifeRow; replayed?: boolean } | Refusal;
export type ListResult =
  | { data: LifeRow[]; page: { hasMore: boolean; nextCursor: string | null } }
  | Refusal;
export type EligibilityResult = {
  eligible: boolean;
  lifeId: string | null;
  status: LifeStatus | null;
};

export type CompanyRow = {
  id: string;
  externalId: string;
  legalName: string;
  cnpjMasked: string | null;
  contractedLives: number;
  activeLives: number;
  pricePerLifeCents: number;
  status: "active" | "suspended" | "cancelled";
  createdAt: string;
};
export type BatchRow = {
  id: string;
  status: "queued" | "processing" | "completed";
  total: number;
  succeeded: number;
  failed: number;
  errors: { externalId: string; code: string }[];
};
export type InvoiceRow = {
  id: string;
  period: string;
  amountCents: number;
  billedLives: number;
  status: "open" | "paid" | "overdue" | "cancelled";
  dueDate: string;
  paymentUrl: string | null;
};
export type UsageRow = {
  period: string;
  activeLives: number;
  livesWithAccess: number | null;
  careSessions: number | null;
  suppressed: boolean;
};
type Page = { hasMore: boolean; nextCursor: string | null };

export type WriteKey = { idempotencyKey: string; requestHash: string };

export type MobimedicalStore = {
  listLives: (
    scope: CredentialScope,
    input: {
      companyId: string;
      limit: number;
      cursor: string | null;
      status: LifeStatus | null;
      externalId: string | null;
    },
  ) => Promise<ListResult>;
  addLife: (
    scope: CredentialScope,
    input: WriteKey & {
      companyId: string;
      externalId: string;
      fullName: string;
      cpf: string;
      phone: string;
    },
  ) => Promise<WriteResult>;
  getLife: (scope: CredentialScope, lifeId: string) => Promise<{ life: LifeRow } | Refusal>;
  cancelLife: (
    scope: CredentialScope,
    input: WriteKey & { lifeId: string; reasonCode: CancelReason | null },
  ) => Promise<WriteResult>;
  checkEligibility: (scope: CredentialScope, cpf: string) => Promise<EligibilityResult>;
  listCompanies: (
    scope: CredentialScope,
    input: { limit: number; cursor: string | null },
  ) => Promise<{ data: CompanyRow[]; page: Page }>;
  getCompany: (
    scope: CredentialScope,
    companyId: string,
  ) => Promise<{ company: CompanyRow } | Refusal>;
  suspendLife: (
    scope: CredentialScope,
    input: WriteKey & { lifeId: string; reasonCode: CancelReason | null },
  ) => Promise<WriteResult>;
  reactivateLife: (
    scope: CredentialScope,
    input: WriteKey & { lifeId: string; cpf: string },
  ) => Promise<WriteResult>;
  createBatch: (
    scope: CredentialScope,
    input: WriteKey & {
      companyId: string;
      items: { externalId: string; fullName: string; cpf: string; phone: string }[];
    },
  ) => Promise<{ life: BatchRow; replayed?: boolean } | Refusal>;
  getBatch: (scope: CredentialScope, batchId: string) => Promise<{ batch: BatchRow } | Refusal>;
  getUsage: (
    scope: CredentialScope,
    input: { companyId: string; period: string },
  ) => Promise<{ usage: UsageRow } | Refusal>;
  listInvoices: (
    scope: CredentialScope,
    input: { companyId: string; limit: number; cursor: string | null },
  ) => Promise<{ data: InvoiceRow[]; page: Page } | Refusal>;
};

export type MobimedicalDeps = {
  enabled: boolean;
  environment: ApiEnvironment;
  introspect: (tokenHash: string) => Promise<IntrospectResult>;
  store: MobimedicalStore;
  allow: (key: string, bucket: "default" | "eligibility") => boolean;
  log: (event: Record<string, unknown>) => void;
};

type FieldError = { field: string; message: string };

type Route =
  | { op: "listCompanies"; scope: string }
  | { op: "getCompany"; scope: string; companyId: string }
  | { op: "suspendLife"; scope: string; lifeId: string }
  | { op: "reactivateLife"; scope: string; lifeId: string }
  | { op: "createBatch"; scope: string; companyId: string }
  | { op: "getBatch"; scope: string; batchId: string }
  | { op: "getUsage"; scope: string; companyId: string }
  | { op: "listInvoices"; scope: string; companyId: string }
  | { op: "listLives"; scope: string; companyId: string }
  | { op: "addLife"; scope: string; companyId: string }
  | { op: "getLife"; scope: string; lifeId: string }
  | { op: "cancelLife"; scope: string; lifeId: string }
  | { op: "checkEligibility"; scope: string };

type RouteMatch = { route: Route } | { allow: string } | null;

const REFUSALS: Record<Refusal["error"], { status: number; code: string; title: string }> = {
  company_not_found: {
    status: 404,
    code: "MM-COMPANY-404-NOT-FOUND",
    title: "Empresa não encontrada",
  },
  life_not_found: { status: 404, code: "MM-LIFE-404-NOT-FOUND", title: "Vida não encontrada" },
  batch_not_found: { status: 404, code: "MM-BATCH-404-NOT-FOUND", title: "Lote não encontrado" },
  batch_too_large: {
    status: 422,
    code: "MM-BATCH-422-TOO-LARGE",
    title: "Lote aceita de 1 a 100 itens",
  },
  period_invalid: { status: 400, code: "MM-REQUEST-400-INVALID", title: "Período inválido" },
  life_already_suspended: {
    status: 409,
    code: "MM-LIFE-409-ALREADY-SUSPENDED",
    title: "Vida já suspensa",
  },
  life_not_suspended: {
    status: 409,
    code: "MM-LIFE-409-NOT-SUSPENDED",
    title: "Vida não está suspensa",
  },
  idempotency_conflict: {
    status: 409,
    code: "MM-IDEMPOTENCY-409-BODY-MISMATCH",
    title: "Chave de idempotência usada em outra operação",
  },
  life_already_active: {
    status: 409,
    code: "MM-LIFE-409-ALREADY-ACTIVE",
    title: "Vida já cadastrada nesta empresa",
  },
  life_already_cancelled: {
    status: 409,
    code: "MM-LIFE-409-ALREADY-CANCELLED",
    title: "Vida já cancelada",
  },
  lives_full: {
    status: 422,
    code: "MM-LIFE-422-LIVES-FULL",
    title: "Empresa sem vidas contratadas disponíveis",
  },
  lives_closed: {
    status: 422,
    code: "MM-COMPANY-422-LIVES-CLOSED",
    title: "Contrato da empresa não aceita novas vidas",
  },
  cpf_invalid: { status: 400, code: "MM-LIFE-400-CPF-INVALID", title: "CPF inválido" },
  phone_invalid: { status: 400, code: "MM-LIFE-400-PHONE-INVALID", title: "Celular inválido" },
};

function isRefusal(result: object): result is Refusal {
  return "error" in result;
}

function isCpfShaped(value: string): boolean {
  return /^[\d.\-\s]+$/.test(value) && value.replace(/\D/g, "").length === 11;
}

function maskCpf(hint: string): string {
  return `***.***.***-${/^\d{2}$/.test(hint) ? hint : "**"}`;
}

// Lista fechada de campos: o que o banco devolver a mais não chega ao parceiro.
function toLife(row: LifeRow) {
  return {
    id: row.id,
    companyId: row.companyId,
    externalId: row.externalId,
    fullName: row.fullName,
    cpfMasked: maskCpf(row.cpfHint),
    status: row.status,
    source: row.source,
    activatedAt: row.activatedAt,
    createdAt: row.createdAt,
  };
}

function toCompany(row: CompanyRow) {
  return {
    id: row.id,
    externalId: row.externalId,
    legalName: row.legalName,
    cnpjMasked: row.cnpjMasked,
    contractedLives: row.contractedLives,
    activeLives: row.activeLives,
    pricePerLifeCents: row.pricePerLifeCents,
    status: row.status,
    createdAt: row.createdAt,
  };
}

function toBatch(row: BatchRow) {
  return {
    id: row.id,
    status: row.status,
    total: row.total,
    succeeded: row.succeeded,
    failed: row.failed,
    errors: (row.errors ?? []).map((e) => ({ externalId: e.externalId, code: e.code })),
  };
}

function toInvoice(row: InvoiceRow) {
  return {
    id: row.id,
    period: row.period,
    amountCents: row.amountCents,
    billedLives: row.billedLives,
    status: row.status,
    dueDate: row.dueDate,
    paymentUrl: row.paymentUrl ?? null,
  };
}

function parseJsonObject(raw: string): Record<string, unknown> | null {
  try {
    const value: unknown = JSON.parse(raw);
    if (typeof value !== "object" || value === null || Array.isArray(value)) return null;
    return value as Record<string, unknown>;
  } catch {
    return null;
  }
}

function matchRoute(method: string, pathname: string): RouteMatch {
  const path = /\/mobimedical(\/.*)$/.exec(pathname)?.[1]?.replace(/\/+$/, "");
  if (!path) return null;

  if (path === "/companies") {
    if (method === "GET") return { route: { op: "listCompanies", scope: SCOPE_COMPANIES } };
    return { allow: "GET" };
  }

  const companySub = /^\/companies\/([^/]+)(?:\/(life-batches|usage|invoices))?$/.exec(path);
  if (companySub) {
    const [, companyId, sub] = companySub;
    if (!UUID_PATTERN.test(companyId)) return null;
    if (!sub) {
      if (method === "GET")
        return { route: { op: "getCompany", scope: SCOPE_COMPANIES, companyId } };
      return { allow: "GET" };
    }
    if (sub === "life-batches") {
      if (method === "POST") return { route: { op: "createBatch", scope: SCOPE_WRITE, companyId } };
      return { allow: "POST" };
    }
    if (method !== "GET") return { allow: "GET" };
    return {
      route: { op: sub === "usage" ? "getUsage" : "listInvoices", scope: SCOPE_BILLING, companyId },
    };
  }

  const batch = /^\/life-batches\/([^/]+)$/.exec(path);
  if (batch) {
    if (!UUID_PATTERN.test(batch[1])) return null;
    if (method === "GET")
      return { route: { op: "getBatch", scope: SCOPE_READ, batchId: batch[1] } };
    return { allow: "GET" };
  }

  const lives = /^\/companies\/([^/]+)\/lives$/.exec(path);
  if (lives) {
    const companyId = lives[1];
    if (!UUID_PATTERN.test(companyId)) return null;
    if (method === "GET") return { route: { op: "listLives", scope: SCOPE_READ, companyId } };
    if (method === "POST") return { route: { op: "addLife", scope: SCOPE_WRITE, companyId } };
    return { allow: "GET, POST" };
  }

  const life = /^\/lives\/([^/]+)(?:\/(cancel|suspend|reactivate))?$/.exec(path);
  if (life) {
    const lifeId = life[1];
    if (!UUID_PATTERN.test(lifeId)) return null;
    if (life[2]) {
      if (method !== "POST") return { allow: "POST" };
      const op =
        life[2] === "cancel"
          ? "cancelLife"
          : life[2] === "suspend"
            ? "suspendLife"
            : "reactivateLife";
      return { route: { op, scope: SCOPE_WRITE, lifeId } };
    }
    if (method === "GET") return { route: { op: "getLife", scope: SCOPE_READ, lifeId } };
    return { allow: "GET" };
  }

  if (path === "/eligibility/check") {
    if (method === "POST") return { route: { op: "checkEligibility", scope: SCOPE_READ } };
    return { allow: "POST" };
  }
  return null;
}

function validateLifeInput(body: Record<string, unknown>): FieldError[] {
  const errors: FieldError[] = [];
  const add = (field: string, message: string) => errors.push({ field, message });
  const { externalId, fullName, cpf, phone } = body;

  if (typeof externalId !== "string" || !externalId.trim() || externalId.length > 120) {
    add("externalId", "Informe o identificador da pessoa, com até 120 caracteres.");
  } else if (isCpfShaped(externalId)) {
    add("externalId", "Não use o CPF como identificador da pessoa.");
  }
  if (typeof fullName !== "string" || fullName.trim().length < 3 || fullName.length > 200) {
    add("fullName", "Informe o nome completo, de 3 a 200 caracteres.");
  }
  if (typeof cpf !== "string" || !CPF_PATTERN.test(cpf)) {
    add("cpf", "Informe o CPF com 11 dígitos, sem máscara.");
  }
  if (typeof phone !== "string" || !PHONE_PATTERN.test(phone)) {
    add("phone", "Informe o celular com +55 e DDD.");
  }
  return errors;
}

export function createMobimedicalHandler(deps: MobimedicalDeps) {
  return async (request: Request): Promise<Response> => {
    const requestId = crypto.randomUUID();
    const baseHeaders = { "Cache-Control": "no-store", "X-Request-Id": requestId };

    const reply = (status: number, body: unknown, extra: HeadersInit = {}) =>
      new Response(JSON.stringify(body), {
        status,
        headers: { "Content-Type": "application/json", ...baseHeaders, ...extra },
      });

    const problem = (
      status: number,
      code: string,
      title: string,
      options: { errors?: FieldError[]; headers?: HeadersInit } = {},
    ) =>
      new Response(
        JSON.stringify({
          type: `/problems/${code}`,
          title,
          status,
          code,
          requestId,
          ...(options.errors ? { errors: options.errors } : {}),
        }),
        {
          status,
          headers: {
            "Content-Type": "application/problem+json",
            ...baseHeaders,
            ...options.headers,
          },
        },
      );

    const invalid = (errors: FieldError[]) =>
      problem(400, "MM-REQUEST-400-INVALID", "Requisição inválida", { errors });

    const refused = (refusal: Refusal) => {
      const known = REFUSALS[refusal.error];
      if (known) return problem(known.status, known.code, known.title);
      deps.log({
        message: "O banco devolveu uma recusa que a API não conhece.",
        code: "yatta_api_mobimedical_unknown_refusal",
        requestId,
      });
      return problem(503, "MM-API-503-UNAVAILABLE", "Serviço indisponível");
    };

    if (!deps.enabled) {
      return problem(503, "MM-API-503-DISABLED", "API MobiMedical indisponível");
    }

    try {
      const unauthorized = () =>
        problem(401, "MM-AUTH-401-INVALID-TOKEN", "Token ausente, inválido ou expirado", {
          headers: { "WWW-Authenticate": "Bearer" },
        });
      const bearer = /^Bearer (\S+)$/i.exec(request.headers.get("authorization") ?? "")?.[1] ?? "";
      if (!TOKEN_PATTERN.test(bearer)) return unauthorized();

      const credential = await deps.introspect(await sha256Hex(bearer));
      if (!credential.active || !credential.api_client_id || !credential.empresa_id) {
        return unauthorized();
      }
      // Credencial de sandbox nunca toca dado real, e o inverso também.
      if (credential.environment !== deps.environment) {
        return problem(
          403,
          "MM-AUTH-403-ENVIRONMENT",
          "Credencial de outro ambiente, use o endereço correspondente",
        );
      }

      const url = new URL(request.url);
      const match = matchRoute(request.method, url.pathname);
      if (!match) return problem(404, "MM-API-404-NOT-FOUND", "Recurso não encontrado");
      if ("allow" in match) {
        return problem(405, "MM-API-405-METHOD", "Método não aceito neste recurso", {
          headers: { Allow: match.allow },
        });
      }
      const { route } = match;

      if (!Array.isArray(credential.scopes) || !credential.scopes.includes(route.scope)) {
        return problem(403, "MM-AUTH-403-SCOPE", "Credencial sem o escopo exigido");
      }

      const bucket = route.op === "checkEligibility" ? "eligibility" : "default";
      if (!deps.allow(credential.api_client_id, bucket)) {
        return problem(429, "MM-API-429-RATE-LIMIT", "Limite de requisições excedido", {
          headers: { "Retry-After": "60" },
        });
      }

      const scope: CredentialScope = {
        apiClientId: credential.api_client_id,
        empresaId: credential.empresa_id,
      };

      if (route.op === "getLife") {
        const result = await deps.store.getLife(scope, route.lifeId);
        return isRefusal(result) ? refused(result) : reply(200, toLife(result.life));
      }

      const pageParams = () => {
        const limitParam = url.searchParams.get("limit");
        const limit = limitParam === null ? DEFAULT_LIMIT : Number(limitParam);
        const cursor = url.searchParams.get("cursor");
        const errors: FieldError[] = [];
        if (!Number.isInteger(limit) || limit < 1 || limit > MAX_LIMIT) {
          errors.push({ field: "limit", message: "Use um número de 1 a 200." });
        }
        if (cursor !== null && !UUID_PATTERN.test(cursor)) {
          errors.push({ field: "cursor", message: "Use o cursor devolvido em page.nextCursor." });
        }
        return { limit, cursor, errors };
      };
      const pageOf = (page: Page) => ({ hasMore: page.hasMore, nextCursor: page.nextCursor });

      if (route.op === "listCompanies") {
        const { limit, cursor, errors } = pageParams();
        if (errors.length) return invalid(errors);
        const result = await deps.store.listCompanies(scope, { limit, cursor });
        return reply(200, { data: result.data.map(toCompany), page: pageOf(result.page) });
      }

      if (route.op === "getCompany") {
        const result = await deps.store.getCompany(scope, route.companyId);
        return isRefusal(result) ? refused(result) : reply(200, toCompany(result.company));
      }

      if (route.op === "getBatch") {
        const result = await deps.store.getBatch(scope, route.batchId);
        return isRefusal(result) ? refused(result) : reply(200, toBatch(result.batch));
      }

      if (route.op === "getUsage") {
        const period = url.searchParams.get("period") ?? "";
        if (!PERIOD_PATTERN.test(period)) {
          return invalid([{ field: "period", message: "Use o período no formato AAAA-MM." }]);
        }
        const result = await deps.store.getUsage(scope, { companyId: route.companyId, period });
        if (isRefusal(result)) return refused(result);
        const u = result.usage;
        return reply(200, {
          period: u.period,
          activeLives: u.activeLives,
          livesWithAccess: u.suppressed ? null : (u.livesWithAccess ?? null),
          careSessions: u.suppressed ? null : (u.careSessions ?? null),
          suppressed: u.suppressed === true,
        });
      }

      if (route.op === "listInvoices") {
        const { limit, cursor, errors } = pageParams();
        if (errors.length) return invalid(errors);
        const result = await deps.store.listInvoices(scope, {
          companyId: route.companyId,
          limit,
          cursor,
        });
        if (isRefusal(result)) return refused(result);
        return reply(200, { data: result.data.map(toInvoice), page: pageOf(result.page) });
      }

      if (route.op === "listLives") {
        const limitParam = url.searchParams.get("limit");
        const limit = limitParam === null ? DEFAULT_LIMIT : Number(limitParam);
        const cursor = url.searchParams.get("cursor");
        const status = url.searchParams.get("status");
        const externalId = url.searchParams.get("externalId");
        const errors: FieldError[] = [];
        if (!Number.isInteger(limit) || limit < 1 || limit > MAX_LIMIT) {
          errors.push({ field: "limit", message: "Use um número de 1 a 200." });
        }
        if (cursor !== null && !UUID_PATTERN.test(cursor)) {
          errors.push({ field: "cursor", message: "Use o cursor devolvido em page.nextCursor." });
        }
        if (status !== null && !LIFE_STATUSES.includes(status as LifeStatus)) {
          errors.push({ field: "status", message: "Status desconhecido." });
        }
        if (externalId !== null && (externalId.length > 120 || isCpfShaped(externalId))) {
          errors.push({ field: "externalId", message: "Identificador inválido." });
        }
        if (errors.length) return invalid(errors);
        const result = await deps.store.listLives(scope, {
          companyId: route.companyId,
          limit,
          cursor,
          status: status as LifeStatus | null,
          externalId,
        });
        if (isRefusal(result)) return refused(result);
        return reply(200, {
          data: result.data.map(toLife),
          page: { hasMore: result.page.hasMore, nextCursor: result.page.nextCursor },
        });
      }

      // A partir daqui as rotas têm corpo.
      const raw = await readBodyLimited(request, MAX_BODY_BYTES);
      if (raw === null) {
        return problem(413, "MM-REQUEST-413-TOO-LARGE", "Corpo da requisição muito grande");
      }
      let body: Record<string, unknown> = {};
      if (raw.trim() || (route.op !== "cancelLife" && route.op !== "suspendLife")) {
        const contentType = request.headers.get("content-type") ?? "";
        const parsed = contentType.toLowerCase().startsWith("application/json")
          ? parseJsonObject(raw)
          : null;
        if (!parsed) {
          return problem(400, "MM-REQUEST-400-INVALID-JSON", "Envie um objeto JSON no corpo");
        }
        body = parsed;
      }

      // Elegibilidade é leitura com corpo (o CPF não vai em URL): não pede chave de idempotência.
      if (route.op === "checkEligibility") {
        if (typeof body.cpf !== "string" || !CPF_PATTERN.test(body.cpf)) {
          return invalid([{ field: "cpf", message: "Informe o CPF com 11 dígitos, sem máscara." }]);
        }
        const result = await deps.store.checkEligibility(scope, body.cpf);
        return reply(200, {
          eligible: result.eligible === true,
          lifeId: result.lifeId ?? null,
          status: result.status ?? null,
        });
      }

      // Escritas: a chave vale por credencial e o banco grava a resposta na mesma transação.
      const idempotencyKey = request.headers.get("idempotency-key") ?? "";
      if (!idempotencyKey) {
        return problem(400, "MM-IDEMPOTENCY-400-REQUIRED", "Envie o cabeçalho Idempotency-Key");
      }
      if (!IDEMPOTENCY_PATTERN.test(idempotencyKey)) {
        return problem(400, "MM-IDEMPOTENCY-400-INVALID", "Idempotency-Key fora do formato");
      }
      const requestHash = await sha256Hex(`${request.method}\n${url.pathname}\n${raw}`);
      const replayHeaders = (result: { replayed?: boolean }): HeadersInit =>
        result.replayed ? { "Idempotency-Replayed": "true" } : {};

      if (route.op === "reactivateLife") {
        // O CPF não é guardado. Ele só refaz a entrada na lista e é conferido com o hash.
        if (typeof body.cpf !== "string" || !CPF_PATTERN.test(body.cpf)) {
          return invalid([{ field: "cpf", message: "Informe o CPF com 11 dígitos, sem máscara." }]);
        }
        const result = await deps.store.reactivateLife(scope, {
          lifeId: route.lifeId,
          cpf: body.cpf,
          idempotencyKey,
          requestHash,
        });
        if (isRefusal(result)) return refused(result);
        return reply(202, toLife(result.life), replayHeaders(result));
      }

      if (route.op === "createBatch") {
        if (body.operation !== "create") {
          return invalid([{ field: "operation", message: "Só a operação create é aceita." }]);
        }
        const items = body.items;
        if (!Array.isArray(items) || items.length < 1 || items.length > MAX_BATCH_ITEMS) {
          return problem(422, REFUSALS.batch_too_large.code, REFUSALS.batch_too_large.title);
        }
        const errors: FieldError[] = [];
        const clean: { externalId: string; fullName: string; cpf: string; phone: string }[] = [];
        const seen = new Set<string>();
        items.forEach((raw, index) => {
          if (typeof raw !== "object" || raw === null || Array.isArray(raw)) {
            errors.push({ field: `items[${index}]`, message: "Item inválido." });
            return;
          }
          const item = raw as Record<string, unknown>;
          for (const e of validateLifeInput(item)) {
            errors.push({ field: `items[${index}].${e.field}`, message: e.message });
          }
          if (typeof item.externalId === "string") {
            const key = item.externalId.trim();
            if (seen.has(key)) {
              errors.push({
                field: `items[${index}].externalId`,
                message: "Identificador repetido.",
              });
            }
            seen.add(key);
          }
          clean.push({
            externalId: String(item.externalId ?? "").trim(),
            fullName: String(item.fullName ?? "").trim(),
            cpf: String(item.cpf ?? ""),
            phone: String(item.phone ?? ""),
          });
        });
        if (errors.length) return invalid(errors.slice(0, 50));
        const result = await deps.store.createBatch(scope, {
          companyId: route.companyId,
          items: clean,
          idempotencyKey,
          requestHash,
        });
        if (isRefusal(result)) return refused(result);
        return reply(202, toBatch(result.life), replayHeaders(result));
      }

      if (route.op === "suspendLife") {
        const reasonCode = body.reasonCode ?? null;
        if (reasonCode !== null && !CANCEL_REASONS.includes(reasonCode as CancelReason)) {
          return invalid([{ field: "reasonCode", message: "Motivo desconhecido." }]);
        }
        const result = await deps.store.suspendLife(scope, {
          lifeId: route.lifeId,
          reasonCode: reasonCode as CancelReason | null,
          idempotencyKey,
          requestHash,
        });
        if (isRefusal(result)) return refused(result);
        return reply(200, toLife(result.life), replayHeaders(result));
      }

      if (route.op === "cancelLife") {
        const reasonCode = body.reasonCode ?? null;
        if (reasonCode !== null && !CANCEL_REASONS.includes(reasonCode as CancelReason)) {
          return invalid([{ field: "reasonCode", message: "Motivo desconhecido." }]);
        }
        const result = await deps.store.cancelLife(scope, {
          lifeId: route.lifeId,
          reasonCode: reasonCode as CancelReason | null,
          idempotencyKey,
          requestHash,
        });
        if (isRefusal(result)) return refused(result);
        return reply(200, toLife(result.life), replayHeaders(result));
      }

      const errors = validateLifeInput(body);
      if (errors.length) return invalid(errors);
      // Lista fechada: preço ou empresa no corpo não chegam ao banco. Nascimento e e-mail são
      // conferidos pelo contrato, mas não são guardados até o dono decidir (minimização).
      const result = await deps.store.addLife(scope, {
        companyId: route.companyId,
        externalId: (body.externalId as string).trim(),
        fullName: (body.fullName as string).trim(),
        cpf: body.cpf as string,
        phone: body.phone as string,
        idempotencyKey,
        requestHash,
      });
      if (isRefusal(result)) return refused(result);
      return reply(202, toLife(result.life), replayHeaders(result));
    } catch {
      deps.log({
        message: "Não consegui atender a API MobiMedical porque o banco não respondeu.",
        code: "yatta_api_mobimedical_failed",
        requestId,
      });
      return problem(503, "MM-API-503-UNAVAILABLE", "Serviço indisponível");
    }
  };
}
