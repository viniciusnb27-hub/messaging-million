// Revisão de segurança 25/10, item 1: o gestor de uma empresa (sem Super Admin)
// só altera o vínculo daquela empresa. Banimento e user_roles (globais) ficam
// com o Super Admin, e quem também atua em outra empresa é recusado.
import { afterAll, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";

type Handler = (request: Request) => Promise<Response>;
type Op = {
  table: string;
  op: "select" | "update" | "delete" | "insert" | "upsert";
  filters: [string, string, unknown][];
  payload?: unknown;
};

const EMPRESA = "11111111-1111-4111-8111-111111111111";
const OUTRA = "22222222-2222-4222-8222-222222222222";
const CALLER = "33333333-3333-4333-8333-333333333333";
const TARGET = "44444444-4444-4444-8444-444444444444";

const m = vi.hoisted(() => ({
  handler: null as Handler | null,
  ops: [] as Op[],
  callerRoles: [] as { role: string }[],
  memberships: [] as { empresa_id: string; user_id: string; role: string; active: boolean }[],
  banCalls: [] as unknown[],
}));

function builder(table: string, resolve: (op: Op) => { data: unknown; error: unknown }) {
  const state: Op = { table, op: "select", filters: [] };
  const chain: Record<string, unknown> = {};
  const self = () => chain;
  for (const name of ["select", "order", "limit", "single", "maybeSingle"]) chain[name] = self;
  for (const name of ["eq", "neq", "in", "gte", "lt"])
    chain[name] = (column: string, value: unknown) => {
      state.filters.push([name, column, value]);
      return chain;
    };
  for (const name of ["update", "delete", "insert", "upsert"] as const)
    chain[name] = (payload?: unknown) => {
      state.op = name;
      state.payload = payload;
      m.ops.push(state);
      return chain;
    };
  chain.then = (onFulfilled: (value: unknown) => unknown, onRejected?: (e: unknown) => unknown) =>
    Promise.resolve(resolve(state)).then(onFulfilled, onRejected);
  return chain;
}

function filter(op: Op, column: string) {
  return op.filters.filter(([, c]) => c === column);
}

function adminResolve(op: Op) {
  if (op.op !== "select") return { data: null, error: null };
  if (op.table === "crm_empresa_members") {
    let rows = m.memberships;
    for (const [kind, column, value] of op.filters) {
      rows = rows.filter((row) => {
        const field = (row as Record<string, unknown>)[column];
        return kind === "eq" ? field === value : kind === "neq" ? field !== value : true;
      });
    }
    return { data: rows, error: null };
  }
  if (op.table === "user_roles") return { data: [], error: null };
  if (op.table === "profiles") {
    const ids = (filter(op, "id")[0]?.[2] as string[]) ?? [];
    return {
      data: ids.map((id) => ({ id, name: "Pessoa", email: "p@example.invalid", active: true })),
      error: null,
    };
  }
  return { data: [], error: null };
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
          from: (table: string) => builder(table, adminResolve),
          auth: {
            admin: {
              updateUserById: async (...args: unknown[]) => {
                m.banCalls.push(args);
                return { error: null };
              },
            },
          },
        }
      : {
          from: (table: string) =>
            builder(table, () => ({
              data: table === "user_roles" ? m.callerRoles : [],
              error: null,
            })),
          rpc: async () => ({ data: true, error: null }),
        },
}));
vi.mock("../../supabase/functions/_shared/request-security.ts", () => ({
  corsHeaders: () => ({}),
  handlePreflight: () => null,
  errorResponse: () => new Response("{}", { status: 500 }),
  logEvent: () => undefined,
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
  m.ops = [];
  m.banCalls = [];
  m.callerRoles = [];
  m.memberships = [
    { empresa_id: EMPRESA, user_id: CALLER, role: "admin", active: true },
    { empresa_id: EMPRESA, user_id: TARGET, role: "seller", active: true },
  ];
});

const call = (body: Record<string, unknown>) =>
  m.handler!(
    new Request("https://unit.invalid", {
      method: "POST",
      headers: { Authorization: "Bearer token" },
      body: JSON.stringify({ empresaId: EMPRESA, ...body }),
    }),
  );
const writes = () => m.ops.filter((op) => op.op !== "select");

describe("admin-create-user no modo por empresa", () => {
  it("desativar muda só o vínculo da empresa, sem banir nem mexer no perfil", async () => {
    const response = await call({ action: "set-active", userId: TARGET, active: false });
    expect(response.status).toBe(200);
    expect(m.banCalls).toEqual([]);
    expect(writes().map((op) => [op.table, op.op, op.payload])).toEqual([
      ["crm_empresa_members", "update", { active: false }],
    ]);
    expect(filter(writes()[0], "empresa_id")[0][2]).toBe(EMPRESA);
  });

  it("trocar o papel muda só o papel na empresa, nunca user_roles", async () => {
    const response = await call({ action: "set-role", userId: TARGET, role: "supervisor" });
    expect(response.status).toBe(200);
    expect(writes().map((op) => [op.table, op.op, op.payload])).toEqual([
      ["crm_empresa_members", "update", { role: "supervisor" }],
    ]);
  });

  it("recusa quem também é membro ativo de outra empresa", async () => {
    m.memberships.push({ empresa_id: OUTRA, user_id: TARGET, role: "seller", active: true });
    const response = await call({ action: "set-active", userId: TARGET, active: false });
    expect(response.status).toBe(403);
    expect((await response.json()).error).toContain("outra empresa");
    expect(writes()).toEqual([]);
    expect(m.banCalls).toEqual([]);
  });

  it("a lista mostra o papel e o status do vínculo nesta empresa", async () => {
    m.memberships[1].active = false;
    const response = await call({ action: "list" });
    const { users } = await response.json();
    const target = users.find((user: { id: string }) => user.id === TARGET);
    expect(target).toMatchObject({ active: false, roles: ["seller"] });
  });

  it("o Super Admin continua banindo o login", async () => {
    m.callerRoles = [{ role: "admin" }];
    const response = await call({ action: "set-active", userId: TARGET, active: false });
    expect(response.status).toBe(200);
    expect(m.banCalls).toHaveLength(1);
  });
});
