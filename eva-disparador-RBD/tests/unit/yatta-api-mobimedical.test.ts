import { describe, expect, it, vi } from "vitest";
import {
  createMobimedicalHandler,
  type BatchRow,
  type CompanyRow,
  type InvoiceRow,
  type CredentialScope,
  type IntrospectResult,
  type LifeRow,
  type MobimedicalDeps,
  type MobimedicalStore,
  type WriteResult,
} from "../../supabase/functions/yatta-api-mobimedical/core";
import { sha256Hex } from "../../supabase/functions/yatta-api-token/core";

const BASE = "https://eva.example.test/functions/v1/yatta-api-mobimedical/mobimedical";
const TOKEN = `yat_at_${"a".repeat(64)}`;
const CLIENT_A = "11111111-1111-4111-8111-111111111111";
const CLIENT_B = "22222222-2222-4222-8222-222222222222";
const EMPRESA = "33333333-3333-4333-8333-333333333333";
const COMPANY_A = "44444444-4444-4444-8444-444444444444";
const COMPANY_B = "55555555-5555-4555-8555-555555555555";
const LIFE_A = "66666666-6666-4666-8666-666666666666";
const CPF = "52998224725";
const KEY = "chave-idempotencia-0001";

const LIFE_INPUT = {
  externalId: "pessoa-1",
  fullName: "Maria da Silva",
  cpf: CPF,
  phone: "+5511999990000",
};

const lifeRow: LifeRow = {
  id: LIFE_A,
  companyId: COMPANY_A,
  externalId: "pessoa-1",
  fullName: "Maria da Silva",
  cpfHint: "25",
  status: "provisioning",
  source: "api",
  activatedAt: null,
  createdAt: "2026-11-07T12:00:00.000Z",
};

const companyRow: CompanyRow = {
  id: COMPANY_A,
  externalId: "empresa-1",
  legalName: "Empresa Teste Ltda",
  cnpjMasked: "12.***.***/0001-90",
  contractedLives: 10,
  activeLives: 3,
  pricePerLifeCents: 1990,
  status: "active",
  createdAt: "2026-11-01T12:00:00.000Z",
};
const batchRow: BatchRow = {
  id: "77777777-7777-4777-8777-777777777777",
  status: "completed",
  total: 2,
  succeeded: 1,
  failed: 1,
  errors: [{ externalId: "pessoa-2", code: "lives_full" }],
};
const invoiceRow: InvoiceRow = {
  id: "88888888-8888-4888-8888-888888888888",
  period: "2026-10",
  amountCents: 19900,
  billedLives: 10,
  status: "open",
  dueDate: "2026-11-09",
  paymentUrl: null,
};

const ALL_SCOPES = [
  "mobimedical.lives.read",
  "mobimedical.lives.write",
  "mobimedical.companies.read",
  "mobimedical.billing.read",
];

function activeToken(overrides: Partial<Extract<IntrospectResult, { active: true }>> = {}) {
  return {
    active: true as const,
    api_client_id: CLIENT_A,
    empresa_id: EMPRESA,
    environment: "production" as const,
    scopes: ALL_SCOPES,
    ...overrides,
  };
}

// Mesmo contrato das RPCs do rascunho: cada empresa tem uma credencial dona, e a chave de
// idempotência vale por credencial. A prova no banco fica para o pgTAP da migration.
function fakeStore(): MobimedicalStore {
  const owners: Record<string, string> = { [COMPANY_A]: CLIENT_A, [COMPANY_B]: CLIENT_B };
  const lives = new Map<string, LifeRow>([[LIFE_A, lifeRow]]);
  const replays = new Map<string, { hash: string; life: LifeRow }>();
  const batches = new Set<string>();
  const owns = (scope: CredentialScope, companyId: string) =>
    owners[companyId] === scope.apiClientId;
  const write = (
    scope: CredentialScope,
    key: string,
    hash: string,
    run: () => WriteResult,
  ): WriteResult => {
    const prior = replays.get(`${scope.apiClientId}:${key}`);
    if (prior) {
      return prior.hash === hash
        ? { life: prior.life, replayed: true }
        : { error: "idempotency_conflict" };
    }
    const result = run();
    if ("life" in result) replays.set(`${scope.apiClientId}:${key}`, { hash, life: result.life });
    return result;
  };
  return {
    listLives: async (scope, input) =>
      owns(scope, input.companyId)
        ? {
            data: [...lives.values()].filter((life) => life.companyId === input.companyId),
            page: { hasMore: false, nextCursor: null },
          }
        : { error: "company_not_found" },
    addLife: async (scope, input) =>
      write(scope, input.idempotencyKey, input.requestHash, () =>
        owns(scope, input.companyId)
          ? { life: { ...lifeRow, companyId: input.companyId } }
          : { error: "company_not_found" },
      ),
    getLife: async (scope, lifeId) => {
      const life = lives.get(lifeId);
      return life && owns(scope, life.companyId) ? { life } : { error: "life_not_found" };
    },
    cancelLife: async (scope, input) =>
      write(scope, input.idempotencyKey, input.requestHash, () => {
        const life = lives.get(input.lifeId);
        if (!life || !owns(scope, life.companyId)) return { error: "life_not_found" };
        return { life: { ...life, status: "cancelled" } };
      }),
    checkEligibility: async (scope) =>
      scope.apiClientId === CLIENT_A
        ? { eligible: true, lifeId: LIFE_A, status: "active" }
        : { eligible: false, lifeId: null, status: null },
    listCompanies: async (scope) => ({
      data: owners[COMPANY_A] === scope.apiClientId ? [companyRow] : [],
      page: { hasMore: false, nextCursor: null },
    }),
    getCompany: async (scope, companyId) =>
      owns(scope, companyId)
        ? { company: { ...companyRow, id: companyId } }
        : { error: "company_not_found" },
    suspendLife: async (scope, input) =>
      write(scope, input.idempotencyKey, input.requestHash, () => {
        const life = lives.get(input.lifeId);
        if (!life || !owns(scope, life.companyId)) return { error: "life_not_found" };
        return { life: { ...life, status: "suspended" } };
      }),
    reactivateLife: async (scope, input) =>
      write(scope, input.idempotencyKey, input.requestHash, () => {
        const life = lives.get(input.lifeId);
        if (!life || !owns(scope, life.companyId)) return { error: "life_not_found" };
        if (input.cpf !== CPF) return { error: "cpf_invalid" };
        return { life: { ...life, status: "provisioning" } };
      }),
    createBatch: async (scope, input) => {
      if (!owns(scope, input.companyId)) return { error: "company_not_found" };
      const k = `${scope.apiClientId}:${input.idempotencyKey}`;
      if (batches.has(k)) return { life: batchRow, replayed: true };
      batches.add(k);
      return { life: { ...batchRow, total: input.items.length } };
    },
    getBatch: async (scope) =>
      scope.apiClientId === CLIENT_A ? { batch: batchRow } : { error: "batch_not_found" },
    getUsage: async (scope, input) =>
      owns(scope, input.companyId)
        ? {
            usage: {
              period: input.period,
              activeLives: 3,
              livesWithAccess: 2,
              careSessions: 9,
              suppressed: true,
            },
          }
        : { error: "company_not_found" },
    listInvoices: async (scope, input) =>
      owns(scope, input.companyId)
        ? { data: [invoiceRow], page: { hasMore: false, nextCursor: null } }
        : { error: "company_not_found" },
  };
}

function deps(overrides: Partial<MobimedicalDeps> = {}): MobimedicalDeps {
  return {
    enabled: true,
    environment: "production",
    allow: () => true,
    log: () => undefined,
    introspect: async () => activeToken(),
    store: fakeStore(),
    ...overrides,
  };
}

function call(
  path: string,
  options: { method?: string; body?: unknown; key?: string; token?: string | null } = {},
) {
  const headers: Record<string, string> = {};
  if (options.token !== null) headers.authorization = `Bearer ${options.token ?? TOKEN}`;
  if (options.key) headers["idempotency-key"] = options.key;
  if (options.body !== undefined) headers["content-type"] = "application/json";
  return new Request(`${BASE}${path}`, {
    method: options.method ?? "GET",
    headers,
    body: options.body === undefined ? undefined : JSON.stringify(options.body),
  });
}

const addLife = (key: string | undefined = KEY, body: unknown = LIFE_INPUT) =>
  call(`/companies/${COMPANY_A}/lives`, { method: "POST", key, body });

async function expectProblem(res: Response, status: number, code: string) {
  const body = await res.json();
  expect(res.status).toBe(status);
  expect(res.headers.get("content-type")).toBe("application/problem+json");
  expect(body.code).toBe(code);
  expect(body.status).toBe(status);
  expect(body.requestId).toBe(res.headers.get("x-request-id"));
  expect(body.requestId).toMatch(/^[0-9a-f-]{36}$/);
  return body;
}

describe("API MobiMedical: desligada e autenticação", () => {
  it("nasce desligada e não consulta o banco", async () => {
    const introspect = vi.fn(deps().introspect);
    const res = await createMobimedicalHandler(deps({ enabled: false, introspect }))(
      call(`/lives/${LIFE_A}`),
    );
    await expectProblem(res, 503, "MM-API-503-DISABLED");
    expect(introspect).not.toHaveBeenCalled();
  });

  it("manda só o hash do token para a consulta", async () => {
    const introspect = vi.fn(deps().introspect);
    const res = await createMobimedicalHandler(deps({ introspect }))(call(`/lives/${LIFE_A}`));
    expect(res.status).toBe(200);
    expect(res.headers.get("cache-control")).toBe("no-store");
    expect(introspect).toHaveBeenCalledWith(await sha256Hex(TOKEN));
  });

  it("recusa token ausente, malformado, vencido ou revogado", async () => {
    const introspect = vi.fn(async (): Promise<IntrospectResult> => ({ active: false }));
    const handler = createMobimedicalHandler(deps({ introspect }));
    const path = `/lives/${LIFE_A}`;

    const missing = await handler(call(path, { token: null }));
    await expectProblem(missing, 401, "MM-AUTH-401-INVALID-TOKEN");
    expect(missing.headers.get("www-authenticate")).toBe("Bearer");
    await expectProblem(
      await handler(call(path, { token: "abc" })),
      401,
      "MM-AUTH-401-INVALID-TOKEN",
    );
    expect(introspect).not.toHaveBeenCalled();

    await expectProblem(await handler(call(path)), 401, "MM-AUTH-401-INVALID-TOKEN");
    expect(introspect).toHaveBeenCalledTimes(1);
  });

  it("não deixa credencial de sandbox tocar a produção", async () => {
    const getLife = vi.fn(fakeStore().getLife);
    const handler = createMobimedicalHandler(
      deps({
        introspect: async () => activeToken({ environment: "sandbox" }),
        store: { ...fakeStore(), getLife },
      }),
    );
    await expectProblem(await handler(call(`/lives/${LIFE_A}`)), 403, "MM-AUTH-403-ENVIRONMENT");
    expect(getLife).not.toHaveBeenCalled();
  });

  it("responde 503 em problem+json sem vazar o erro do banco", async () => {
    const log = vi.fn();
    const handler = createMobimedicalHandler(
      deps({
        log,
        introspect: async () => {
          throw new Error(`falha com ${CPF}`);
        },
      }),
    );
    const res = await handler(call(`/lives/${LIFE_A}`));
    const body = await expectProblem(res, 503, "MM-API-503-UNAVAILABLE");
    expect(JSON.stringify(body)).not.toContain(CPF);
    expect(JSON.stringify(log.mock.calls)).not.toContain(CPF);
  });
});

describe("API MobiMedical: escopo e recorte", () => {
  it("exige o escopo de cada rota", async () => {
    const leitura = createMobimedicalHandler(
      deps({ introspect: async () => activeToken({ scopes: ["mobimedical.lives.read"] }) }),
    );
    await expectProblem(await leitura(addLife()), 403, "MM-AUTH-403-SCOPE");
    await expectProblem(
      await leitura(call(`/lives/${LIFE_A}/cancel`, { method: "POST", key: KEY })),
      403,
      "MM-AUTH-403-SCOPE",
    );

    const escrita = createMobimedicalHandler(
      deps({ introspect: async () => activeToken({ scopes: ["mobimedical.lives.write"] }) }),
    );
    await expectProblem(await escrita(call(`/lives/${LIFE_A}`)), 403, "MM-AUTH-403-SCOPE");
    await expectProblem(
      await escrita(call(`/companies/${COMPANY_A}/lives`)),
      403,
      "MM-AUTH-403-SCOPE",
    );
    await expectProblem(
      await escrita(call("/eligibility/check", { method: "POST", body: { cpf: CPF } })),
      403,
      "MM-AUTH-403-SCOPE",
    );
  });

  it("não mostra empresa nem vida de outra credencial", async () => {
    const outra = createMobimedicalHandler(
      deps({ introspect: async () => activeToken({ api_client_id: CLIENT_B }) }),
    );
    await expectProblem(
      await outra(call(`/companies/${COMPANY_A}/lives`)),
      404,
      "MM-COMPANY-404-NOT-FOUND",
    );
    await expectProblem(await outra(addLife()), 404, "MM-COMPANY-404-NOT-FOUND");
    await expectProblem(await outra(call(`/lives/${LIFE_A}`)), 404, "MM-LIFE-404-NOT-FOUND");
    await expectProblem(
      await outra(call(`/lives/${LIFE_A}/cancel`, { method: "POST", key: KEY })),
      404,
      "MM-LIFE-404-NOT-FOUND",
    );
  });

  it("responde igual para CPF de outra conta e CPF desconhecido", async () => {
    const outra = createMobimedicalHandler(
      deps({ introspect: async () => activeToken({ api_client_id: CLIENT_B }) }),
    );
    const res = await outra(call("/eligibility/check", { method: "POST", body: { cpf: CPF } }));
    expect(res.status).toBe(200);
    expect(await res.json()).toEqual({ eligible: false, lifeId: null, status: null });
  });

  it("usa o recorte do token e ignora empresa e preço no corpo", async () => {
    const addLifeSpy = vi.fn(fakeStore().addLife);
    const handler = createMobimedicalHandler(
      deps({ store: { ...fakeStore(), addLife: addLifeSpy } }),
    );
    const res = await handler(
      addLife(KEY, {
        ...LIFE_INPUT,
        empresaId: "99999999-9999-4999-8999-999999999999",
        apiClientId: CLIENT_B,
        pricePerLifeCents: 1,
      }),
    );
    expect(res.status).toBe(202);
    const [scope, input] = addLifeSpy.mock.calls[0];
    expect(scope).toEqual({ apiClientId: CLIENT_A, empresaId: EMPRESA });
    expect(Object.keys(input).sort()).toEqual(
      [
        "companyId",
        "cpf",
        "externalId",
        "fullName",
        "idempotencyKey",
        "phone",
        "requestHash",
      ].sort(),
    );
    expect(input.companyId).toBe(COMPANY_A);
  });

  it("limita a elegibilidade em separado", async () => {
    const allow = vi.fn((_key: string, bucket: string) => bucket !== "eligibility");
    const handler = createMobimedicalHandler(deps({ allow }));
    const res = await handler(call("/eligibility/check", { method: "POST", body: { cpf: CPF } }));
    await expectProblem(res, 429, "MM-API-429-RATE-LIMIT");
    expect(res.headers.get("retry-after")).toBe("60");
    expect(allow).toHaveBeenCalledWith(CLIENT_A, "eligibility");
  });
});

describe("API MobiMedical: idempotência", () => {
  it("exige a chave em toda escrita, no formato do contrato", async () => {
    const handler = createMobimedicalHandler(deps());
    const missing = call(`/companies/${COMPANY_A}/lives`, { method: "POST", body: LIFE_INPUT });
    await expectProblem(await handler(missing), 400, "MM-IDEMPOTENCY-400-REQUIRED");
    await expectProblem(
      await handler(call(`/lives/${LIFE_A}/cancel`, { method: "POST" })),
      400,
      "MM-IDEMPOTENCY-400-REQUIRED",
    );
    await expectProblem(await handler(addLife("curta")), 400, "MM-IDEMPOTENCY-400-INVALID");
  });

  it("não pede chave na elegibilidade, que é leitura", async () => {
    const res = await createMobimedicalHandler(deps())(
      call("/eligibility/check", { method: "POST", body: { cpf: CPF } }),
    );
    expect(res.status).toBe(200);
  });

  it("repete a resposta original com o mesmo corpo", async () => {
    const handler = createMobimedicalHandler(deps());
    const first = await handler(addLife());
    const second = await handler(addLife());
    expect(first.status).toBe(202);
    expect(first.headers.get("idempotency-replayed")).toBeNull();
    expect(second.status).toBe(202);
    expect(second.headers.get("idempotency-replayed")).toBe("true");
    expect(await second.json()).toEqual(await first.json());
  });

  it("devolve 409 com corpo diferente na mesma chave", async () => {
    const handler = createMobimedicalHandler(deps());
    await handler(addLife());
    await expectProblem(
      await handler(addLife(KEY, { ...LIFE_INPUT, fullName: "Outra Pessoa" })),
      409,
      "MM-IDEMPOTENCY-409-BODY-MISMATCH",
    );
  });

  it("devolve 409 com a mesma chave em outra rota", async () => {
    const handler = createMobimedicalHandler(deps());
    await handler(addLife());
    await expectProblem(
      await handler(call(`/lives/${LIFE_A}/cancel`, { method: "POST", key: KEY })),
      409,
      "MM-IDEMPOTENCY-409-BODY-MISMATCH",
    );
  });

  it("cancela a vida e repete o cancelamento pela chave", async () => {
    const handler = createMobimedicalHandler(deps());
    const cancel = () =>
      call(`/lives/${LIFE_A}/cancel`, {
        method: "POST",
        key: KEY,
        body: { reasonCode: "terminated" },
      });
    const first = await handler(cancel());
    expect(first.status).toBe(200);
    expect((await first.json()).status).toBe("cancelled");
    expect((await handler(cancel())).headers.get("idempotency-replayed")).toBe("true");
  });
});

describe("API MobiMedical: CPF e dado clínico", () => {
  it("devolve o CPF mascarado e só os campos do contrato", async () => {
    const leaky = {
      ...lifeRow,
      cpf: CPF,
      cpfSha256: "f".repeat(64),
      diagnosis: "dado clínico",
      prescriptionId: "receita-1",
    } as LifeRow;
    const store: MobimedicalStore = {
      ...fakeStore(),
      getLife: async () => ({ life: leaky }),
      addLife: async () => ({ life: leaky }),
      listLives: async () => ({
        data: [leaky],
        page: { hasMore: false, nextCursor: null },
      }),
    };
    const handler = createMobimedicalHandler(deps({ store }));
    const responses = [
      await handler(call(`/lives/${LIFE_A}`)),
      await handler(addLife()),
      await handler(call(`/companies/${COMPANY_A}/lives`)),
    ];
    for (const res of responses) {
      const text = await res.text();
      expect(text).toContain('"cpfMasked":"***.***.***-25"');
      expect(text).not.toContain(CPF);
      expect(text).not.toContain("diagnosis");
      expect(text).not.toContain("prescriptionId");
      expect(text).not.toContain("cpfSha256");
    }
  });

  it("esconde até o final do CPF se o banco devolver algo fora do formato", async () => {
    const store = {
      ...fakeStore(),
      getLife: async () => ({ life: { ...lifeRow, cpfHint: CPF } }),
    };
    const res = await createMobimedicalHandler(deps({ store }))(call(`/lives/${LIFE_A}`));
    expect((await res.json()).cpfMasked).toBe("***.***.***-**");
  });

  it("não repete CPF em erro de validação nem em log", async () => {
    const log = vi.fn();
    const handler = createMobimedicalHandler(deps({ log }));
    const res = await handler(addLife(KEY, { ...LIFE_INPUT, cpf: `${CPF}9` }));
    const body = await expectProblem(res, 400, "MM-REQUEST-400-INVALID");
    expect(body.errors).toEqual([{ field: "cpf", message: expect.any(String) }]);
    expect(JSON.stringify(body)).not.toContain(CPF);
    expect(log).not.toHaveBeenCalled();
  });

  it("recusa CPF como externalId, no corpo e na busca", async () => {
    const handler = createMobimedicalHandler(deps());
    const body = await expectProblem(
      await handler(addLife(KEY, { ...LIFE_INPUT, externalId: "529.982.247-25" })),
      400,
      "MM-REQUEST-400-INVALID",
    );
    expect(body.errors[0].field).toBe("externalId");
    await expectProblem(
      await handler(call(`/companies/${COMPANY_A}/lives?externalId=${CPF}`)),
      400,
      "MM-REQUEST-400-INVALID",
    );
  });
});

describe("API MobiMedical: rotas e recusas", () => {
  it("lista vidas com paginação validada", async () => {
    const listLives = vi.fn(fakeStore().listLives);
    const handler = createMobimedicalHandler(deps({ store: { ...fakeStore(), listLives } }));
    const res = await handler(
      call(`/companies/${COMPANY_A}/lives?limit=10&status=active&externalId=pessoa-1`),
    );
    expect(res.status).toBe(200);
    expect((await res.json()).page).toEqual({ hasMore: false, nextCursor: null });
    expect(listLives.mock.calls[0][1]).toMatchObject({
      limit: 10,
      status: "active",
      externalId: "pessoa-1",
      cursor: null,
    });
    await expectProblem(
      await handler(call(`/companies/${COMPANY_A}/lives?limit=201`)),
      400,
      "MM-REQUEST-400-INVALID",
    );
    await expectProblem(
      await handler(call(`/companies/${COMPANY_A}/lives?status=outro`)),
      400,
      "MM-REQUEST-400-INVALID",
    );
  });

  it("traduz as recusas do banco para o código estável", async () => {
    const cases = [
      ["lives_full", 422, "MM-LIFE-422-LIVES-FULL"],
      ["lives_closed", 422, "MM-COMPANY-422-LIVES-CLOSED"],
      ["life_already_active", 409, "MM-LIFE-409-ALREADY-ACTIVE"],
      ["cpf_invalid", 400, "MM-LIFE-400-CPF-INVALID"],
      ["phone_invalid", 400, "MM-LIFE-400-PHONE-INVALID"],
    ] as const;
    for (const [error, status, code] of cases) {
      const store = { ...fakeStore(), addLife: async () => ({ error }) };
      const res = await createMobimedicalHandler(deps({ store }))(addLife());
      await expectProblem(res, status, code);
    }
  });

  it("recusa corpo inválido, rota desconhecida e método errado", async () => {
    const handler = createMobimedicalHandler(deps());
    const notJson = new Request(`${BASE}/eligibility/check`, {
      method: "POST",
      headers: { authorization: `Bearer ${TOKEN}`, "content-type": "application/json" },
      body: "[1]",
    });
    await expectProblem(await handler(notJson), 400, "MM-REQUEST-400-INVALID-JSON");
    await expectProblem(await handler(call("/invoices")), 404, "MM-API-404-NOT-FOUND");
    await expectProblem(await handler(call("/lives/abc")), 404, "MM-API-404-NOT-FOUND");
    const wrong = await handler(call(`/lives/${LIFE_A}`, { method: "DELETE" }));
    await expectProblem(wrong, 405, "MM-API-405-METHOD");
    expect(wrong.headers.get("allow")).toBe("GET");
  });

  it("confere o celular e ignora nascimento e e-mail, que não são guardados", async () => {
    const res = await createMobimedicalHandler(deps())(
      addLife(KEY, {
        ...LIFE_INPUT,
        birthDate: "1990-02-31",
        phone: "11999990000",
        email: "sem-arroba",
      }),
    );
    const body = await expectProblem(res, 400, "MM-REQUEST-400-INVALID");
    expect(body.errors.map((error: { field: string }) => error.field)).toEqual(["phone"]);
  });

  it("mostra vida do portal sem nome nem identificador do parceiro", async () => {
    const portal = { ...lifeRow, externalId: null, fullName: null, source: "portal" as const };
    const store = { ...deps().store, getLife: async () => ({ life: portal }) };
    const res = await createMobimedicalHandler(deps({ store }))(call(`/lives/${LIFE_A}`));
    expect(await res.json()).toMatchObject({ externalId: null, fullName: null, source: "portal" });
  });
});

describe("API MobiMedical: empresas, suspensão, lotes, uso e faturas", () => {
  const handler = () => createMobimedicalHandler(deps());
  const post = (path: string, key: string | undefined, body?: unknown) =>
    call(path, { method: "POST", key, body });

  it("lê empresas só com o escopo de empresas e não mostra a de outra credencial", async () => {
    const res = await handler()(call("/companies"));
    expect(res.status).toBe(200);
    expect((await res.json()).data[0]).toEqual(companyRow);
    const semEscopo = createMobimedicalHandler(
      deps({ introspect: async () => activeToken({ scopes: ["mobimedical.lives.read"] }) }),
    );
    await expectProblem(await semEscopo(call("/companies")), 403, "MM-AUTH-403-SCOPE");
    const outra = createMobimedicalHandler(
      deps({ introspect: async () => activeToken({ api_client_id: CLIENT_B }) }),
    );
    await expectProblem(
      await outra(call(`/companies/${COMPANY_A}`)),
      404,
      "MM-COMPANY-404-NOT-FOUND",
    );
    expect((await handler()(call(`/companies/${COMPANY_A}`))).status).toBe(200);
  });

  it("não aceita escrita em empresa", async () => {
    const res = await handler()(post("/companies", KEY, {}));
    expect(res.status).toBe(405);
    expect(res.headers.get("allow")).toBe("GET");
  });

  it("suspende, repete pela chave e valida o motivo", async () => {
    const h = handler();
    const first = await h(post(`/lives/${LIFE_A}/suspend`, KEY));
    expect(first.status).toBe(200);
    expect((await first.json()).status).toBe("suspended");
    const again = await h(post(`/lives/${LIFE_A}/suspend`, KEY));
    expect(again.headers.get("idempotency-replayed")).toBe("true");
    await expectProblem(
      await h(post(`/lives/${LIFE_A}/suspend`, "chave-motivo-ruim-01", { reasonCode: "x" })),
      400,
      "MM-REQUEST-400-INVALID",
    );
    await expectProblem(
      await h(post(`/lives/${LIFE_A}/suspend`, undefined)),
      400,
      "MM-IDEMPOTENCY-400-REQUIRED",
    );
  });

  it("reativa só com o CPF, responde 202 e não devolve o CPF", async () => {
    const h = handler();
    const url = `/lives/${LIFE_A}/reactivate`;
    await expectProblem(await h(post(url, KEY)), 400, "MM-REQUEST-400-INVALID-JSON");
    await expectProblem(await h(post(url, KEY, { cpf: "123" })), 400, "MM-REQUEST-400-INVALID");
    await expectProblem(
      await h(post(url, "outra-chave-idemp-01", { cpf: "11144477735" })),
      400,
      "MM-LIFE-400-CPF-INVALID",
    );
    const ok = await h(post(url, "chave-reativa-000001", { cpf: CPF }));
    expect(ok.status).toBe(202);
    expect(JSON.stringify(await ok.json())).not.toContain(CPF);
  });

  it("aceita lote de 1 a 100 itens, sem CPF na resposta, e valida cada item", async () => {
    const h = handler();
    const url = `/companies/${COMPANY_A}/life-batches`;
    const items = [LIFE_INPUT, { ...LIFE_INPUT, externalId: "pessoa-2" }];
    const ok = await h(post(url, KEY, { operation: "create", items }));
    expect(ok.status).toBe(202);
    const body = await ok.json();
    expect(body).toMatchObject({ status: "completed", total: 2, succeeded: 1, failed: 1 });
    expect(JSON.stringify(body)).not.toContain(CPF);
    const replay = await h(post(url, KEY, { operation: "create", items }));
    expect(replay.headers.get("idempotency-replayed")).toBe("true");

    await expectProblem(
      await h(post(url, "chave-lote-vazio-001", { operation: "create", items: [] })),
      422,
      "MM-BATCH-422-TOO-LARGE",
    );
    const many = Array.from({ length: 101 }, (_, i) => ({ ...LIFE_INPUT, externalId: `p-${i}` }));
    await expectProblem(
      await h(post(url, "chave-lote-grande-01", { operation: "create", items: many })),
      422,
      "MM-BATCH-422-TOO-LARGE",
    );
    await expectProblem(
      await h(post(url, "chave-lote-cancel-01", { operation: "cancel", items })),
      400,
      "MM-REQUEST-400-INVALID",
    );
    const bad = await expectProblem(
      await h(
        post(url, "chave-lote-ruim-001", {
          operation: "create",
          items: [LIFE_INPUT, LIFE_INPUT, { ...LIFE_INPUT, externalId: "p3", cpf: "1" }],
        }),
      ),
      400,
      "MM-REQUEST-400-INVALID",
    );
    expect(bad.errors.map((e: { field: string }) => e.field)).toEqual([
      "items[1].externalId",
      "items[2].cpf",
    ]);
    expect(JSON.stringify(bad)).not.toContain(CPF);
  });

  it("lê o lote só da credencial dona", async () => {
    expect((await handler()(call(`/life-batches/${batchRow.id}`))).status).toBe(200);
    const outra = createMobimedicalHandler(
      deps({ introspect: async () => activeToken({ api_client_id: CLIENT_B }) }),
    );
    await expectProblem(
      await outra(call(`/life-batches/${batchRow.id}`)),
      404,
      "MM-BATCH-404-NOT-FOUND",
    );
  });

  it("devolve uso agregado, suprime grupo pequeno e valida o período", async () => {
    const h = handler();
    const ok = await h(call(`/companies/${COMPANY_A}/usage?period=2026-11`));
    expect(await ok.json()).toEqual({
      period: "2026-11",
      activeLives: 3,
      livesWithAccess: null,
      careSessions: null,
      suppressed: true,
    });
    await expectProblem(
      await h(call(`/companies/${COMPANY_A}/usage?period=2026-13`)),
      400,
      "MM-REQUEST-400-INVALID",
    );
    await expectProblem(
      await h(call(`/companies/${COMPANY_A}/usage`)),
      400,
      "MM-REQUEST-400-INVALID",
    );
  });

  it("lista faturas só com o escopo de faturamento", async () => {
    const res = await handler()(call(`/companies/${COMPANY_A}/invoices`));
    expect((await res.json()).data[0]).toEqual(invoiceRow);
    const semEscopo = createMobimedicalHandler(
      deps({ introspect: async () => activeToken({ scopes: ["mobimedical.companies.read"] }) }),
    );
    await expectProblem(
      await semEscopo(call(`/companies/${COMPANY_A}/invoices`)),
      403,
      "MM-AUTH-403-SCOPE",
    );
    await expectProblem(
      await handler()(call(`/companies/${COMPANY_A}/invoices?limit=0`)),
      400,
      "MM-REQUEST-400-INVALID",
    );
  });
});
