// F50-U: a supervisora da franquia convida vendedor pela mesma edge da Diretoria
// (admin-create-user, ação franchise-invite-seller). A edge não decide permissão: confere,
// como quem chama, que é supervisora da unidade (eva_franquia_meu_acesso); pergunta ao banco
// com o service_role (preparar; F52-S: a supervisora não chama direto); cria o convite sem
// senha só quando o banco manda "criar", grava o papel sempre seller e pede ao banco
// (vincular, como quem chama) para pôr na equipe.
import { afterAll, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";
import {
  FRANCHISE_SUBMITTED_MESSAGE,
  franchiseCallerIsUnitSupervisor,
  franchiseInviteCreatedNow,
  franchiseInviteRedirect,
  franchiseInviteReferenceMs,
  parseFranchiseInvite,
} from "../../supabase/functions/admin-create-user/franchise-invite";

type Handler = (request: Request) => Promise<Response>;

const EMPRESA = "11111111-1111-4111-8111-111111111111";
const UNIT = "55555555-5555-4555-8555-555555555555";
const CALLER = "33333333-3333-4333-8333-333333333333";
const NEW_USER = "66666666-6666-4666-8666-666666666666";
const EXISTING = "44444444-4444-4444-8444-444444444444";

const m = vi.hoisted(() => ({
  handler: null as Handler | null,
  rpcCalls: [] as [string, Record<string, unknown>][],
  serviceRpcCalls: [] as [string, Record<string, unknown>][],
  rpcResults: {} as Record<string, { data: unknown; error: unknown }>,
  inserts: [] as [string, unknown][],
  invites: [] as [string, unknown][],
  inviteResult: { data: { user: { id: "" } }, error: null } as {
    data: {
      user: {
        id: string;
        created_at?: string;
        invited_at?: string;
        last_sign_in_at?: string | null;
      } | null;
    };
    error: unknown;
  },
  createUserCalls: 0,
  deleted: [] as string[],
  logs: [] as [string, unknown][],
}));

function writeBuilder(table: string) {
  const chain: Record<string, unknown> = {};
  for (const op of ["insert", "upsert", "update"])
    chain[op] = (payload: unknown) => {
      m.inserts.push([table, payload]);
      return chain;
    };
  for (const name of ["select", "eq", "in", "order"]) chain[name] = () => chain;
  chain.then = (ok: (v: unknown) => unknown) => Promise.resolve({ data: [], error: null }).then(ok);
  return chain;
}

vi.mock("https://deno.land/std@0.168.0/http/server.ts", () => ({
  serve: (handler: Handler) => {
    m.handler = handler;
  },
}));
vi.mock("https://esm.sh/@supabase/supabase-js@2.49.1", () => ({
  createClient: (_url: string, key: string) =>
    key === "service"
      ? {
          from: (table: string) => writeBuilder(table),
          rpc: async (name: string, args: Record<string, unknown>) => {
            m.serviceRpcCalls.push([name, args]);
            return m.rpcResults[name] ?? { data: null, error: null };
          },
          auth: {
            admin: {
              inviteUserByEmail: async (email: string, options: unknown) => {
                m.invites.push([email, options]);
                return m.inviteResult;
              },
              createUser: async () => {
                m.createUserCalls += 1;
                return { data: { user: null }, error: { message: "no" } };
              },
              deleteUser: async (id: string) => {
                m.deleted.push(id);
                return { error: null };
              },
            },
          },
        }
      : {
          from: () => writeBuilder("caller"),
          rpc: async (name: string, args: Record<string, unknown>) => {
            m.rpcCalls.push([name, args]);
            return m.rpcResults[name] ?? { data: null, error: null };
          },
        },
}));
vi.mock("../../supabase/functions/_shared/request-security.ts", () => ({
  corsHeaders: () => ({ "Access-Control-Allow-Origin": "https://eva.example.test" }),
  handlePreflight: () => null,
  errorResponse: () => new Response("{}", { status: 500 }),
  logEvent: (name: string, data: unknown) => m.logs.push([name, data]),
  requireUser: async () => ({ id: CALLER }),
}));

beforeAll(async () => {
  vi.stubGlobal("Deno", {
    env: {
      get: (name: string) =>
        ({
          SUPABASE_URL: "https://unit.invalid",
          SUPABASE_ANON_KEY: "anon",
          SUPABASE_SERVICE_ROLE_KEY: "service",
        })[name],
    },
  });
  await import("../../supabase/functions/admin-create-user/index.ts");
});
afterAll(() => vi.unstubAllGlobals());
beforeEach(() => {
  m.rpcCalls = [];
  m.serviceRpcCalls = [];
  m.rpcResults = {
    eva_franquia_meu_acesso: {
      data: { clevel: false, unidades: [{ businessUnitId: UNIT, papel: "supervisor" }] },
      error: null,
    },
  };
  m.inserts = [];
  m.invites = [];
  const now = new Date().toISOString();
  m.inviteResult = {
    data: { user: { id: NEW_USER, created_at: now, invited_at: now, last_sign_in_at: null } },
    error: null,
  };
  m.createUserCalls = 0;
  m.deleted = [];
  m.logs = [];
});

const valid = {
  action: "franchise-invite-seller",
  empresaId: EMPRESA,
  businessUnitId: UNIT,
  name: "Maria Vendedora",
  email: "Maria@Example.test",
  phone: "(11) 91234-5678",
  contractType: "mei",
};
const call = (body: Record<string, unknown>) =>
  m.handler!(
    new Request("https://unit.invalid", {
      method: "POST",
      headers: { Authorization: "Bearer token" },
      body: JSON.stringify(body),
    }),
  );

describe("admin-create-user: supervisora convida vendedor (F50-U)", () => {
  it("papel diferente de vendedor é recusado antes de falar com o banco", async () => {
    for (const role of ["supervisor", "franchise_manager", "c_level", "admin"]) {
      const response = await call({ ...valid, role });
      expect(response.status).toBe(403);
    }
    expect(m.rpcCalls).toEqual([]);
    expect(m.serviceRpcCalls).toEqual([]);
    expect(m.invites).toEqual([]);
  });

  it("senha vinda do cliente é recusada", async () => {
    const response = await call({ ...valid, password: "segredo123" });
    expect(response.status).toBe(400);
    expect(m.rpcCalls).toEqual([]);
  });

  it("flag desligada ou quem não é supervisor da unidade: o banco recusa e nada é criado", async () => {
    for (const code of ["franquia_supervisor_cadastro_desligado", "franquia_sem_acesso"]) {
      m.rpcResults.eva_franquia_supervisor_convite_preparar = {
        data: null,
        error: { message: code },
      };
      const response = await call(valid);
      expect(response.status).toBe(403);
    }
    expect(m.invites).toEqual([]);
    expect(m.inserts).toEqual([]);
    expect(m.createUserCalls).toBe(0);
  });

  it("e-mail de outra empresa: a MESMA resposta do convite novo, sem convite e sem dados", async () => {
    m.rpcResults.eva_franquia_supervisor_convite_preparar = {
      data: { acao: "indisponivel" },
      error: null,
    };
    const response = await call(valid);
    expect(response.status).toBe(200);
    expect(await response.json()).toEqual({
      status: "submitted",
      message: FRANCHISE_SUBMITTED_MESSAGE,
    });
    expect(m.invites).toEqual([]);
    expect(m.inserts).toEqual([]);
    expect(m.deleted).toEqual([]);
  });

  it("conta existente devolvida pelo convite (não criada agora): não provisiona nem apaga", async () => {
    m.rpcResults.eva_franquia_supervisor_convite_preparar = {
      data: { acao: "criar", dbNowMs: Date.now() },
      error: null,
    };
    m.rpcResults.eva_franquia_supervisor_vendedor_vincular = {
      data: null,
      error: { message: "franquia_vendedor_indisponivel" },
    };
    m.inviteResult = {
      data: { user: { id: EXISTING, created_at: "2026-01-01T00:00:00Z" } },
      error: null,
    };
    const response = await call(valid);
    expect(response.status).toBe(200);
    expect(await response.json()).toEqual({
      status: "submitted",
      message: FRANCHISE_SUBMITTED_MESSAGE,
    });
    expect(m.inserts).toEqual([]);
    expect(m.deleted).toEqual([]);
    expect(m.rpcCalls.map(([name]) => name)).toEqual(["eva_franquia_meu_acesso"]);
    expect(m.serviceRpcCalls.map(([name]) => name)).toEqual([
      "eva_franquia_supervisor_convite_preparar",
    ]);
  });

  it("vendedor já da mesma empresa: só vincula, sem convite novo", async () => {
    m.rpcResults.eva_franquia_supervisor_convite_preparar = {
      data: { acao: "vincular", userId: EXISTING },
      error: null,
    };
    const response = await call(valid);
    expect(response.status).toBe(200);
    expect(m.invites).toEqual([]);
    expect(m.rpcCalls.map(([name]) => name)).toEqual([
      "eva_franquia_meu_acesso",
      "eva_franquia_supervisor_vendedor_vincular",
    ]);
    expect(m.rpcCalls[1][1]).toMatchObject({ p_user_id: EXISTING, p_novo: false });
  });

  it("conta nova: convite de primeiro acesso sem senha, papel seller e vínculo pelo banco", async () => {
    m.rpcResults.eva_franquia_supervisor_convite_preparar = {
      data: { acao: "criar", dbNowMs: Date.now() },
      error: null,
    };
    const response = await call(valid);
    expect(response.status).toBe(200);
    expect(await response.json()).toEqual({
      status: "submitted",
      message: FRANCHISE_SUBMITTED_MESSAGE,
    });
    expect(m.createUserCalls).toBe(0);
    expect(m.invites).toEqual([
      [
        "maria@example.test",
        {
          redirectTo: "https://eva.example.test/reset-password",
          data: { full_name: "Maria Vendedora" },
        },
      ],
    ]);
    const byTable = Object.fromEntries(m.inserts) as Record<string, Record<string, unknown>>;
    expect(byTable.user_roles).toEqual({ user_id: NEW_USER, role: "seller" });
    expect(byTable.crm_empresa_members).toEqual({
      empresa_id: EMPRESA,
      user_id: NEW_USER,
      role: "seller",
      active: true,
    });
    expect(byTable.eva_identity_profiles).toMatchObject({
      phone: "11912345678",
      eva_role: "seller",
    });
    expect(m.rpcCalls[1]).toEqual([
      "eva_franquia_supervisor_vendedor_vincular",
      {
        p_empresa_id: EMPRESA,
        p_business_unit_id: UNIT,
        p_user_id: NEW_USER,
        p_tipo_contrato: "MEI",
        p_novo: true,
      },
    ]);
    // Log sem e-mail, nome nem celular.
    expect(JSON.stringify(m.logs)).not.toMatch(/maria|9123/i);
  });

  it("se o banco recusa o vínculo depois do convite, a conta criada é removida", async () => {
    m.rpcResults.eva_franquia_supervisor_convite_preparar = {
      data: { acao: "criar", dbNowMs: Date.now() },
      error: null,
    };
    m.rpcResults.eva_franquia_supervisor_vendedor_vincular = {
      data: null,
      error: { message: "franquia_supervisor_cadastro_desligado" },
    };
    const response = await call(valid);
    expect(response.status).toBe(403);
    expect(m.deleted).toEqual([NEW_USER]);
  });

  it("e-mail que já existe em outro lugar recebe a MESMA resposta do convite novo", async () => {
    m.rpcResults.eva_franquia_supervisor_convite_preparar = {
      data: { acao: "criar", dbNowMs: Date.now() },
      error: null,
    };
    m.inviteResult = { data: { user: null }, error: { message: "email_exists" } };
    const response = await call(valid);
    expect(response.status).toBe(200);
    expect(await response.json()).toEqual({
      status: "submitted",
      message: FRANCHISE_SUBMITTED_MESSAGE,
    });
    expect(m.inserts).toEqual([]);
  });
});

describe("admin-create-user: travas do convite (F52-S)", () => {
  const criar = () => {
    m.rpcResults.eva_franquia_supervisor_convite_preparar = {
      data: { acao: "criar", dbNowMs: Date.now() },
      error: null,
    };
  };

  it("quem não é supervisora da unidade é recusada antes do preparar (service_role)", async () => {
    criar();
    for (const access of [
      { clevel: false, unidades: [{ businessUnitId: UNIT, papel: "vendedor" }] },
      { clevel: false, unidades: [{ businessUnitId: EMPRESA, papel: "supervisor" }] },
      { clevel: true, unidades: [{ businessUnitId: UNIT, papel: "supervisor" }] },
      null,
    ]) {
      m.rpcResults.eva_franquia_meu_acesso = { data: access, error: null };
      const response = await call(valid);
      expect(response.status).toBe(403);
    }
    m.rpcResults.eva_franquia_meu_acesso = {
      data: null,
      error: { message: "franquia_sem_acesso" },
    };
    expect((await call(valid)).status).toBe(403);
    expect(m.serviceRpcCalls).toEqual([]);
    expect(m.invites).toEqual([]);
  });

  it("o preparar é chamado com o service_role e o id de quem chama validado no servidor", async () => {
    criar();
    await call(valid);
    expect(m.rpcCalls[0]).toEqual(["eva_franquia_meu_acesso", { p_empresa_id: EMPRESA }]);
    expect(m.serviceRpcCalls[0]).toEqual([
      "eva_franquia_supervisor_convite_preparar",
      {
        p_empresa_id: EMPRESA,
        p_business_unit_id: UNIT,
        p_email: "maria@example.test",
        p_actor_user_id: CALLER,
      },
    ]);
    expect(m.rpcCalls.map(([name]) => name)).not.toContain(
      "eva_franquia_supervisor_convite_preparar",
    );
  });

  it("conta criada agora mas com invited_at diferente de created_at: não provisiona nem apaga", async () => {
    criar();
    m.rpcResults.eva_franquia_supervisor_vendedor_vincular = {
      data: null,
      error: { message: "franquia_vendedor_indisponivel" },
    };
    const created = Date.now();
    m.inviteResult = {
      data: {
        user: {
          id: EXISTING,
          created_at: new Date(created).toISOString(),
          invited_at: new Date(created + 3_000).toISOString(),
          last_sign_in_at: null,
        },
      },
      error: null,
    };
    const response = await call(valid);
    expect(response.status).toBe(200);
    expect(m.inserts).toEqual([]);
    expect(m.deleted).toEqual([]);
  });

  it("conta que já entrou alguma vez (last_sign_in_at): não provisiona nem apaga", async () => {
    criar();
    const now = new Date().toISOString();
    m.inviteResult = {
      data: { user: { id: EXISTING, created_at: now, invited_at: now, last_sign_in_at: now } },
      error: null,
    };
    const response = await call(valid);
    expect(response.status).toBe(200);
    expect(m.inserts).toEqual([]);
    expect(m.deleted).toEqual([]);
  });

  it("horário de referência é o do banco: relógio da edge adiantado não muda a decisão", async () => {
    const dbNow = Date.now();
    m.rpcResults.eva_franquia_supervisor_convite_preparar = {
      data: { acao: "criar", dbNowMs: dbNow },
      error: null,
    };
    const created = new Date(dbNow + 200).toISOString();
    m.inviteResult = {
      data: {
        user: { id: NEW_USER, created_at: created, invited_at: created, last_sign_in_at: null },
      },
      error: null,
    };
    const realNow = Date.now;
    Date.now = () => realNow() + 3_600_000;
    try {
      const response = await call(valid);
      expect(response.status).toBe(200);
    } finally {
      Date.now = realNow;
    }
    expect(Object.fromEntries(m.inserts)).toHaveProperty("user_roles");
    const clock = m.logs.find(([name]) => name === "franchise_seller_invite_clock");
    expect(clock?.[1]).toMatchObject({ business_unit_id: UNIT });
    expect((clock?.[1] as { clock_skew_ms: number }).clock_skew_ms).toBeGreaterThan(3_500_000);
    expect(JSON.stringify(m.logs)).not.toMatch(/maria|9123/i);
  });

  it("conta antiga com o relógio do banco: created_at antes do preparar não provisiona", async () => {
    m.rpcResults.eva_franquia_supervisor_convite_preparar = {
      data: { acao: "criar", dbNowMs: Date.now() + 60_000 },
      error: null,
    };
    const response = await call(valid);
    expect(response.status).toBe(200);
    expect(m.inserts).toEqual([]);
  });

  it("sem o horário do banco no preparar: não convida ninguém", async () => {
    m.rpcResults.eva_franquia_supervisor_convite_preparar = {
      data: { acao: "criar" },
      error: null,
    };
    const response = await call(valid);
    expect(response.status).toBe(503);
    expect(m.invites).toEqual([]);
  });

  it("funções puras: criada agora, referência e supervisora da unidade", () => {
    const ref = Date.parse("2026-10-29T12:00:00Z");
    const ok = {
      created_at: "2026-10-29T12:00:01Z",
      invited_at: "2026-10-29T12:00:01.900Z",
      last_sign_in_at: null,
    };
    expect(franchiseInviteCreatedNow(ok, ref)).toBe(true);
    expect(franchiseInviteCreatedNow({ ...ok, invited_at: undefined }, ref)).toBe(false);
    expect(franchiseInviteCreatedNow({ ...ok, invited_at: "2026-10-29T12:00:02.100Z" }, ref)).toBe(
      false,
    );
    expect(franchiseInviteCreatedNow({ ...ok, last_sign_in_at: "2026-10-29T12:00:05Z" }, ref)).toBe(
      false,
    );
    expect(franchiseInviteCreatedNow(ok, ref + 60_000)).toBe(false);
    expect(franchiseInviteCreatedNow(ok, NaN)).toBe(false);
    expect(franchiseInviteReferenceMs({ dbNowMs: ref })).toBe(ref);
    expect(franchiseInviteReferenceMs({ dbNowMs: String(ref) })).toBe(ref);
    expect(franchiseInviteReferenceMs({ dbNowMs: "x" })).toBeNull();
    expect(franchiseInviteReferenceMs(null)).toBeNull();
    const access = { clevel: false, unidades: [{ businessUnitId: UNIT, papel: "supervisor" }] };
    expect(franchiseCallerIsUnitSupervisor(access, UNIT)).toBe(true);
    expect(franchiseCallerIsUnitSupervisor(access, EMPRESA)).toBe(false);
    expect(franchiseCallerIsUnitSupervisor({ ...access, clevel: true }, UNIT)).toBe(false);
    expect(franchiseCallerIsUnitSupervisor({ unidades: "x" }, UNIT)).toBe(false);
  });
});

describe("franchise-invite: entrada e redirecionamento", () => {
  it("normaliza e-mail, celular e contrato", () => {
    const parsed = parseFranchiseInvite({ ...valid, phone: "+55 (11) 91234-5678" });
    expect(parsed).toMatchObject({
      ok: true,
      value: { email: "maria@example.test", phoneDigits: "11912345678", contractType: "MEI" },
    });
  });

  it("recusa celular sem DDD e contrato fora da lista", () => {
    expect(parseFranchiseInvite({ ...valid, phone: "91234-5678" }).ok).toBe(false);
    expect(parseFranchiseInvite({ ...valid, contractType: "estagio" }).ok).toBe(false);
  });

  it("redireciona só para origem https permitida", () => {
    expect(franchiseInviteRedirect(undefined)).toBeNull();
    expect(franchiseInviteRedirect("http://evil.example")).toBeNull();
    expect(franchiseInviteRedirect("https://eva.example.test")).toBe(
      "https://eva.example.test/reset-password",
    );
  });
});
