import { hmacSha256 } from "../_shared/hmac.ts";
import {
  activationCandidates,
  EVA_LIVES_PATH,
  EvaLivesCallError,
  type EvaLivesResponse,
  type LifeMember,
  type LifeRecord,
  type LifeSnapshot,
  planLives,
  processTelemedicineLifeJobs,
  resolveEvaTelemedicineConfig,
  runTelemedicineLifeJob,
  type TelemedicineLifeStore,
  telemedicineMode,
  type WorkerClient,
} from "./telemedicine-eva.ts";

function assertEquals(actual: unknown, expected: unknown, message = "") {
  const a = JSON.stringify(actual);
  const e = JSON.stringify(expected);
  if (a !== e) throw new Error(`${message} esperado ${e}, veio ${a}`);
}

function assert(condition: unknown, message: string) {
  if (!condition) throw new Error(message);
}

// Tudo fictício: ids, CPFs (não válidos de verdade) e segredos de teste.
const ORG = "00000000-0000-4000-8118-0000000000a1";
const OTHER_ORG = "00000000-0000-4000-8118-0000000000a2";
const SUB = "00000000-0000-4000-8118-000000000ea1";
const SECRET = "v".repeat(40);
const CPF_HOLDER = "11122233344";
const CPF_ADULT = "55566677788";

function member(id: string, overrides: Partial<LifeMember> = {}): LifeMember {
  return {
    subscriptionMemberId: id,
    personId: `p-${id}`,
    role: "DEPENDENT",
    status: "ACTIVE",
    waitingPeriodEndsAt: null,
    hasCpf: true,
    externalLifeId: `sg-member:${id}`,
    enrollment: null,
    activeElsewhere: false,
    ...overrides,
  };
}

function snapshot(members: LifeMember[], overrides: Partial<LifeSnapshot> = {}): LifeSnapshot {
  return {
    organizationId: ORG,
    tenantSlug: "luto-cruzeiro",
    telemedicineEnabled: true,
    today: "2026-10-20",
    subscription: { id: SUB, status: "PROVISIONING", productCode: "TELEMEDICINE" },
    members,
    ...overrides,
  };
}

const family = () => [
  member("dep-adulto"),
  member("dep-crianca", { hasCpf: false }),
  member("titular", { role: "PRIMARY_HOLDER" }),
];

const cpfs = new Map<string, string | null>([
  ["titular", CPF_HOLDER],
  ["dep-adulto", CPF_ADULT],
]);

// ---------------------------------------------------------------------------
// Modo
// ---------------------------------------------------------------------------
const env = (values: Record<string, string>) => (name: string) => values[name];

Deno.test("modo: desligado por padrão; liga com MOBIMEDICAL_MODE ou EVA_TELEMEDICINE_MODE", () => {
  assertEquals(telemedicineMode(env({})), "off", "padrão");
  assertEquals(telemedicineMode(env({ MOBIMEDICAL_MODE: "fake" })), "off", "fake");
  assertEquals(telemedicineMode(env({ MOBIMEDICAL_MODE: "live" })), "live", "mobimedical live");
  assertEquals(telemedicineMode(env({ EVA_TELEMEDICINE_MODE: "live" })), "live", "eva live");
  assertEquals(
    telemedicineMode(env({ EVA_TELEMEDICINE_MODE: "off", MOBIMEDICAL_MODE: "live" })),
    "off",
    "EVA_TELEMEDICINE_MODE=off desliga tudo",
  );
});

const LIVE_ENV = {
  EVA_TELEMEDICINE_MODE: "live",
  EVA_TELEMEDICINE_LIVES_ENDPOINT: `https://eva.exemplo.test${EVA_LIVES_PATH}`,
  YATTA_SG_LIVES_HMAC_SECRET: SECRET,
  EVA_SUPABASE_ANON_KEY: "anon-de-teste",
  DATA_ENCRYPTION_KEY: "chave-de-teste",
};

Deno.test("configuração: live só com endereço https da função, segredo e chave anon", () => {
  assertEquals(resolveEvaTelemedicineConfig(env(LIVE_ENV)).mode, "live", "completa");
  assertEquals(
    resolveEvaTelemedicineConfig(env({ ...LIVE_ENV, EVA_TELEMEDICINE_LIVES_ENDPOINT: "" })).mode,
    "unconfigured",
    "sem endereço",
  );
  assertEquals(
    resolveEvaTelemedicineConfig(
      env({
        ...LIVE_ENV,
        EVA_TELEMEDICINE_LIVES_ENDPOINT: "http://eva.exemplo.test" + EVA_LIVES_PATH,
      }),
    ).mode,
    "unconfigured",
    "http",
  );
  assertEquals(
    resolveEvaTelemedicineConfig(
      env({
        ...LIVE_ENV,
        EVA_TELEMEDICINE_LIVES_ENDPOINT:
          "https://eva.exemplo.test/functions/v1/super-gestor-messages",
      }),
    ).mode,
    "unconfigured",
    "outra função",
  );
  assertEquals(
    resolveEvaTelemedicineConfig(env({ ...LIVE_ENV, YATTA_SG_LIVES_HMAC_SECRET: "curto" })).mode,
    "unconfigured",
    "segredo curto",
  );
  assertEquals(
    resolveEvaTelemedicineConfig(env({ ...LIVE_ENV, EVA_SUPABASE_ANON_KEY: "" })).mode,
    "unconfigured",
    "sem anon",
  );
});

function recordingClient() {
  const calls: string[] = [];
  const client: WorkerClient = {
    rpc(name) {
      calls.push(`rpc:${name}`);
      return Promise.resolve({ data: [], error: null });
    },
    from(table) {
      calls.push(`from:${table}`);
      return {
        update: () => ({ eq: () => Promise.resolve({ error: null }) }),
        insert: () => Promise.resolve({ error: null }),
      };
    },
  };
  return { client, calls };
}

Deno.test("modo desligado ou incompleto: nada sai e a fila nem é lida", async () => {
  let fetched = 0;
  const fetchImpl = (() => {
    fetched += 1;
    return Promise.resolve(new Response("{}"));
  }) as typeof fetch;
  const disabledEnvs: Array<Record<string, string>> = [
    {},
    { MOBIMEDICAL_MODE: "fake" },
    { ...LIVE_ENV, EVA_SUPABASE_ANON_KEY: "" },
  ];
  for (const values of disabledEnvs) {
    const { client, calls } = recordingClient();
    const result = await processTelemedicineLifeJobs(client, env(values), {
      workerName: "teste",
      fetchImpl,
    });
    assert(result.mode !== "live", "não liga");
    assertEquals(calls, [], "nenhuma chamada ao banco");
  }
  assertEquals(fetched, 0, "nenhuma chamada à EVA");
});

// ---------------------------------------------------------------------------
// Plano das vidas
// ---------------------------------------------------------------------------
Deno.test("ativação: titular antes dos dependentes; criança vai sem CPF", () => {
  const plan = planLives(snapshot(family()), cpfs);
  assertEquals(plan.local, [], "sem erro local");
  assertEquals(
    plan.operations.map((item) => item.operation),
    [
      {
        external_life_id: "sg-member:titular",
        action: "ACTIVATE",
        role: "HOLDER",
        cpf: CPF_HOLDER,
      },
      {
        external_life_id: "sg-member:dep-adulto",
        action: "ACTIVATE",
        role: "DEPENDENT",
        holder_external_life_id: "sg-member:titular",
        cpf: CPF_ADULT,
      },
      {
        external_life_id: "sg-member:dep-crianca",
        action: "ACTIVATE",
        role: "DEPENDENT",
        holder_external_life_id: "sg-member:titular",
      },
    ],
  );
  assertEquals(
    activationCandidates(snapshot(family())).map((item) => item.subscriptionMemberId),
    ["dep-adulto", "titular"],
    "só lê CPF de quem tem CPF e vai ser ativado",
  );
});

Deno.test("suspensão e cancelamento: dependentes antes do titular", () => {
  const active = (m: LifeMember) => ({
    ...m,
    enrollment: {
      id: `e-${m.subscriptionMemberId}`,
      provider: "EVA",
      externalId: m.externalLifeId,
      status: "ACTIVE" as const,
      hasCpf: m.hasCpf,
    },
  });
  for (const status of ["SUSPENDED", "CANCELLED"]) {
    const plan = planLives(
      snapshot(family().map(active), {
        subscription: { id: SUB, status, productCode: "TELEMEDICINE" },
      }),
      new Map(),
    );
    assertEquals(
      plan.operations.map((item) => [
        item.operation.external_life_id,
        item.operation.action,
        item.target,
      ]),
      [
        ["sg-member:dep-adulto", "INACTIVATE", status],
        ["sg-member:dep-crianca", "INACTIVATE", status],
        ["sg-member:titular", "INACTIVATE", status],
      ],
      status,
    );
    assert(
      plan.operations.every((item) => !("cpf" in item.operation)),
      "inativação não leva CPF",
    );
  }
});

Deno.test("um dependente sai: só ele é inativado", () => {
  const members = family().map((m) => ({
    ...m,
    status: m.subscriptionMemberId === "dep-adulto" ? "CANCELLED" : "ACTIVE",
    enrollment: {
      id: `e-${m.subscriptionMemberId}`,
      provider: "EVA",
      externalId: m.externalLifeId,
      status: "ACTIVE" as const,
      hasCpf: m.hasCpf,
    },
  }));
  const plan = planLives(
    snapshot(members, { subscription: { id: SUB, status: "ACTIVE", productCode: "TELEMEDICINE" } }),
    new Map(),
  );
  assertEquals(
    plan.operations.map((item) => [item.operation.external_life_id, item.operation.action]),
    [["sg-member:dep-adulto", "INACTIVATE"]],
  );
});

Deno.test("não ativa duas vezes: vida já ativa e pessoa ativa em outro plano", () => {
  const members = family().map((m) =>
    m.subscriptionMemberId === "titular"
      ? {
          ...m,
          enrollment: {
            id: "e-titular",
            provider: "EVA",
            externalId: m.externalLifeId,
            status: "ACTIVE" as const,
            hasCpf: true,
          },
        }
      : m.subscriptionMemberId === "dep-adulto"
        ? { ...m, activeElsewhere: true }
        : m,
  );
  const plan = planLives(snapshot(members), cpfs);
  assertEquals(
    plan.operations.map((item) => item.operation.external_life_id),
    ["sg-member:dep-crianca"],
    "só a criança sai",
  );
  assertEquals(
    plan.local.map((item) => [item.subscriptionMemberId, item.errorCode]),
    [["dep-adulto", "person_already_active"]],
  );
  assert(
    !activationCandidates(snapshot(members)).some((m) => m.subscriptionMemberId === "titular"),
    "não lê o CPF de quem já está ativo",
  );
});

Deno.test("criança que ganhou CPF: manda ACTIVATE de novo com o CPF", () => {
  const members = [
    member("titular", {
      role: "PRIMARY_HOLDER",
      enrollment: {
        id: "e1",
        provider: "EVA",
        externalId: "sg-member:titular",
        status: "ACTIVE",
        hasCpf: true,
      },
    }),
    member("dep-crianca", {
      hasCpf: true,
      enrollment: {
        id: "e2",
        provider: "EVA",
        externalId: "sg-member:dep-crianca",
        status: "ACTIVE",
        hasCpf: false,
      },
    }),
  ];
  const plan = planLives(snapshot(members), new Map([["dep-crianca", "99988877766"]]));
  assertEquals(
    plan.operations.map((item) => item.operation),
    [
      {
        external_life_id: "sg-member:dep-crianca",
        action: "ACTIVATE",
        role: "DEPENDENT",
        holder_external_life_id: "sg-member:titular",
        cpf: "99988877766",
      },
    ],
  );
});

Deno.test("titular sem CPF: nada sai e os dependentes esperam o titular", () => {
  const members = family().map((m) => (m.role === "PRIMARY_HOLDER" ? { ...m, hasCpf: false } : m));
  const plan = planLives(snapshot(members), cpfs);
  assertEquals(plan.operations, [], "nada vai para a EVA");
  assertEquals(
    plan.local.map((item) => [item.subscriptionMemberId, item.status, item.errorCode]),
    [
      ["titular", "ERROR", "cpf_required_for_holder"],
      ["dep-adulto", "ERROR", "holder_not_active"],
      ["dep-crianca", "ERROR", "holder_not_active"],
    ],
  );
});

Deno.test("carência e empresa sem telemedicina: não ativa", () => {
  const waiting = [
    member("titular", {
      role: "PRIMARY_HOLDER",
      status: "WAITING_CARENCY",
      waitingPeriodEndsAt: "2026-11-01",
    }),
  ];
  assertEquals(planLives(snapshot(waiting), cpfs).operations, [], "carência em curso");
  const ended = [
    member("titular", {
      role: "PRIMARY_HOLDER",
      status: "WAITING_CARENCY",
      waitingPeriodEndsAt: "2026-10-20",
    }),
  ];
  assertEquals(planLives(snapshot(ended), cpfs).operations.length, 1, "carência terminou");
  assertEquals(
    planLives(snapshot(family(), { telemedicineEnabled: false }), cpfs).operations,
    [],
    "sem módulo",
  );
  assertEquals(
    planLives(
      snapshot(family(), { subscription: { id: SUB, status: "ACTIVE", productCode: "FUNERAL" } }),
      cpfs,
    ).operations,
    [],
    "plano funerário",
  );
});

// ---------------------------------------------------------------------------
// Conferência completa
// ---------------------------------------------------------------------------
function fakeStore(snap: LifeSnapshot | null) {
  const recorded: LifeRecord[][] = [];
  const reveals: string[] = [];
  const store: TelemedicineLifeStore = {
    snapshot: (organizationId, subscriptionId) =>
      Promise.resolve(
        snap && organizationId === snap.organizationId && subscriptionId === snap.subscription.id
          ? snap
          : null,
      ),
    record: (_org, _sub, records) => {
      recorded.push(records);
      return Promise.resolve({});
    },
    revealCpf: (_org, personId) => {
      reveals.push(personId);
      const id = personId.replace(/^p-/, "");
      const cpf = cpfs.get(id);
      return cpf ? Promise.resolve(cpf) : Promise.reject(new Error("sem CPF"));
    },
  };
  return { store, recorded, reveals };
}

const JOB = {
  id: "00000000-0000-4000-8118-0000000000f1",
  organization_id: ORG,
  subscription_id: SUB,
  attempts: 1,
};

function evaReply(body: Record<string, unknown>): EvaLivesResponse {
  const ops = (body.lives as Array<Record<string, unknown>>) ?? [];
  return {
    httpStatus: 200,
    body: {
      ok: true,
      operation: "APPLY",
      results: ops.map((op) => ({
        externalLifeId: op.external_life_id,
        result:
          op.action === "INACTIVATE" ? "INACTIVATED" : op.cpf ? "ACTIVATED" : "ACTIVATED_NO_CPF",
        status: op.action === "INACTIVATE" ? "INACTIVE" : "ACTIVE",
      })),
      refused: 0,
      retryable: false,
    },
  };
}

Deno.test("ativa a família, grava os status da L7 e nunca grava CPF", async () => {
  const { store, recorded, reveals } = fakeStore(snapshot(family()));
  const sent: Array<Record<string, unknown>> = [];
  const summary = await runTelemedicineLifeJob(
    {
      store,
      send: (body) => {
        sent.push(body);
        return Promise.resolve(evaReply(body));
      },
      firstAccessCiphertext: () => Promise.resolve("v1.link-cifrado-de-teste"),
    },
    JOB,
  );
  assertEquals(reveals.sort(), ["p-dep-adulto", "p-titular"], "CPF lido só de quem tem");
  assertEquals(sent.length, 1, "um lote");
  assertEquals(sent[0].tenant_slug, "luto-cruzeiro", "tenant");
  assertEquals(sent[0].organization_id, ORG, "empresa da conferência");
  assertEquals(sent[0].operation, "APPLY", "APPLY");
  assert(/^[A-Za-z0-9:._-]{8,200}$/.test(String(sent[0].request_id)), "request_id do contrato");
  assertEquals(recorded.length, 2, "em ativação e depois o resultado");
  assertEquals(
    recorded[0].map((r) => r.status),
    ["PROVISIONING", "PROVISIONING", "PROVISIONING"],
  );
  assertEquals(
    recorded[1].map((r) => [r.subscriptionMemberId, r.status, r.hasCpf, r.evaResult]),
    [
      ["titular", "ACTIVE", true, "ACTIVATED"],
      ["dep-adulto", "ACTIVE", true, "ACTIVATED"],
      ["dep-crianca", "ACTIVE", false, "ACTIVATED_NO_CPF"],
    ],
  );
  assertEquals(
    recorded[1].map((r) => r.firstAccessUrlCiphertext ?? null),
    ["v1.link-cifrado-de-teste", "v1.link-cifrado-de-teste", null],
    "criança sem CPF não tem acesso próprio",
  );
  const saved = JSON.stringify(recorded);
  assert(!saved.includes(CPF_HOLDER) && !saved.includes(CPF_ADULT), "nenhum CPF gravado");
  assertEquals(summary.sent, 3, "três vidas");
});

Deno.test("assinatura de outra empresa: nada sai", async () => {
  const { store } = fakeStore(snapshot(family(), { organizationId: OTHER_ORG }));
  let sent = 0;
  let error: unknown;
  try {
    await runTelemedicineLifeJob(
      {
        store,
        send: () => {
          sent += 1;
          return Promise.resolve(evaReply({}));
        },
      },
      JOB,
    );
  } catch (caught) {
    error = caught;
  }
  assert(error instanceof EvaLivesCallError && !error.retryable, "erro sem nova tentativa");
  assertEquals(sent, 0, "nenhuma chamada");
});

Deno.test("contrato fechado na EVA: vidas ficam com erro e não repete", async () => {
  const { store, recorded } = fakeStore(snapshot(family()));
  let error: unknown;
  try {
    await runTelemedicineLifeJob(
      {
        store,
        send: () =>
          Promise.resolve({
            httpStatus: 409,
            body: { ok: false, code: "lives_closed", retryable: false },
          }),
      },
      JOB,
    );
  } catch (caught) {
    error = caught;
  }
  assert(
    error instanceof EvaLivesCallError && error.code === "lives_closed" && !error.retryable,
    "lives_closed",
  );
  const last = recorded[recorded.length - 1];
  assertEquals(
    last.map((r) => [r.status, r.errorCode]),
    [
      ["ERROR", "lives_closed"],
      ["ERROR", "lives_closed"],
      ["ERROR", "lives_closed"],
    ],
  );
});

Deno.test("EVA fora do ar: repete depois, sem marcar erro", async () => {
  const { store, recorded } = fakeStore(snapshot(family()));
  let error: unknown;
  try {
    await runTelemedicineLifeJob(
      {
        store,
        send: () =>
          Promise.resolve({
            httpStatus: 503,
            body: { ok: false, code: "lives_store_unavailable", retryable: true },
          }),
      },
      JOB,
    );
  } catch (caught) {
    error = caught;
  }
  assert(error instanceof EvaLivesCallError && error.retryable, "repetível");
  assert(
    recorded.flat().every((r) => r.status === "PROVISIONING"),
    "só em ativação",
  );
});

Deno.test(
  "vida recusada: erro com o código da EVA; inativar vida que a EVA não conhece fica inativa",
  async () => {
    const members = family().map((m) => ({
      ...m,
      status: m.subscriptionMemberId === "dep-adulto" ? "CANCELLED" : "ACTIVE",
      enrollment:
        m.subscriptionMemberId === "dep-adulto"
          ? {
              id: "e",
              provider: "EVA",
              externalId: m.externalLifeId,
              status: "ACTIVE" as const,
              hasCpf: true,
            }
          : null,
    }));
    const { store, recorded } = fakeStore(snapshot(members));
    await runTelemedicineLifeJob(
      {
        store,
        send: () =>
          Promise.resolve({
            httpStatus: 200,
            body: {
              ok: true,
              results: [
                {
                  externalLifeId: "sg-member:dep-adulto",
                  result: "REFUSED",
                  code: "life_not_found",
                },
                {
                  externalLifeId: "sg-member:titular",
                  result: "REFUSED",
                  code: "cpf_in_use",
                  message: "CPF em uso.",
                },
                { externalLifeId: "sg-member:dep-crianca", result: "ACTIVATED_NO_CPF" },
              ],
            },
          }),
      },
      JOB,
    );
    const last = recorded[recorded.length - 1];
    assertEquals(
      last.map((r) => [r.subscriptionMemberId, r.status, r.errorCode ?? null]),
      [
        ["dep-adulto", "CANCELLED", null],
        ["titular", "ERROR", "cpf_in_use"],
        ["dep-crianca", "ACTIVE", null],
      ],
    );
  },
);

Deno.test("mais de 100 vidas: lotes de até 100, titular no primeiro", async () => {
  const many = [member("titular", { role: "PRIMARY_HOLDER" })];
  for (let i = 0; i < 150; i += 1)
    many.push(member(`d${String(i).padStart(3, "0")}`, { hasCpf: false }));
  const { store } = fakeStore(snapshot(many));
  const sent: Array<Record<string, unknown>> = [];
  await runTelemedicineLifeJob(
    {
      store,
      send: (body) => {
        sent.push(body);
        return Promise.resolve(evaReply(body));
      },
    },
    JOB,
  );
  assert(sent.length >= 2, "dois lotes ou mais");
  for (const body of sent) {
    const lives = body.lives as unknown[];
    assert(lives.length >= 1 && lives.length <= 100, "1 a 100 vidas");
    assert(new TextEncoder().encode(JSON.stringify(body)).byteLength <= 16 * 1024, "até 16 KB");
  }
  assertEquals(
    (sent[0].lives as Array<Record<string, unknown>>)[0].external_life_id,
    "sg-member:titular",
  );
  assertEquals(
    sent.reduce((n, b) => n + (b.lives as unknown[]).length, 0),
    151,
    "todas as vidas",
  );
  assertEquals(new Set(sent.map((b) => b.request_id)).size, sent.length, "request_id por lote");
});

// ---------------------------------------------------------------------------
// Fila em modo live: assinatura conferida como a EVA confere
// ---------------------------------------------------------------------------
Deno.test("fila live: assina como a EVA espera e fecha a conferência", async () => {
  const { store } = fakeStore(snapshot(family()));
  const updates: Array<Record<string, unknown>> = [];
  const client: WorkerClient = {
    rpc(name) {
      if (name === "claim_telemedicine_life_jobs") {
        return Promise.resolve({ data: [{ ...JOB }], error: null });
      }
      return Promise.resolve({ data: null, error: { message: `rpc inesperada ${name}` } });
    },
    from(table) {
      return {
        update: (values) => ({
          eq: () => {
            updates.push({ table, ...values });
            return Promise.resolve({ error: null });
          },
        }),
        insert: () => Promise.resolve({ error: null }),
      };
    },
  };
  const now = 1_790_000_000_000;
  const fetchImpl = (async (url: string | URL | Request, init?: RequestInit) => {
    assertEquals(String(url), LIVE_ENV.EVA_TELEMEDICINE_LIVES_ENDPOINT, "endereço");
    const headers = new Headers(init?.headers);
    const rawBody = String(init?.body);
    const canonical = [
      "POST",
      EVA_LIVES_PATH,
      headers.get("x-yatta-timestamp"),
      headers.get("x-yatta-nonce"),
      rawBody,
    ].join("\n");
    const expected = await hmacSha256(SECRET, new TextEncoder().encode(canonical));
    assertEquals(headers.get("x-yatta-signature"), expected, "assinatura");
    assertEquals(headers.get("x-yatta-timestamp"), String(Math.floor(now / 1000)), "timestamp");
    assertEquals(headers.get("apikey"), "anon-de-teste", "apikey");
    assertEquals(headers.get("authorization"), "Bearer anon-de-teste", "bearer");
    return new Response(JSON.stringify(evaReply(JSON.parse(rawBody)).body), { status: 200 });
  }) as typeof fetch;

  const result = await processTelemedicineLifeJobs(client, env(LIVE_ENV), {
    workerName: "teste",
    fetchImpl,
    nowMs: () => now,
    store,
  });
  assertEquals(result.mode, "live", "live");
  assertEquals(result.results, [{ id: JOB.id, status: "DONE" }], "conferência feita");
  assertEquals(updates[0].status, "DONE", "fila fechada");
});
