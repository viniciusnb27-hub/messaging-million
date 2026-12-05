// Revisão de segurança 25/10, item 17: eva-auth-login não revela o estado da
// conta antes da senha, e o balde da conta não trava o dono vindo de outro
// endereço; o endereço que erra muito espera cada vez mais.
import { afterAll, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";

type Handler = (request: Request) => Promise<Response>;
type Attempt = { attempt_key: string; successful: boolean; attempted_at: string };

const m = vi.hoisted(() => ({
  handler: null as Handler | null,
  attempts: [] as Attempt[],
  status: "active",
  passwordOk: true,
  signOuts: 0,
}));

function attemptsQuery() {
  const filters: [string, string, unknown][] = [];
  let head = false;
  const chain: Record<string, unknown> = {};
  chain.select = (_columns: string, options?: { head?: boolean }) => {
    head = Boolean(options?.head);
    return chain;
  };
  for (const name of ["eq", "gte", "lt"])
    chain[name] = (column: string, value: unknown) => {
      filters.push([name, column, value]);
      return chain;
    };
  chain.order = () => chain;
  chain.limit = () => chain;
  chain.delete = () => chain;
  chain.insert = (rows: Omit<Attempt, "attempted_at">[] | Omit<Attempt, "attempted_at">) => {
    const now = new Date().toISOString();
    for (const row of Array.isArray(rows) ? rows : [rows])
      m.attempts.push({ ...row, attempted_at: now });
    return Promise.resolve({ error: null });
  };
  chain.then = (resolve: (value: unknown) => unknown) => {
    const rows = m.attempts
      .filter((row) =>
        filters.every(([kind, column, value]) => {
          const field = (row as Record<string, unknown>)[column];
          return kind === "eq"
            ? field === value
            : kind === "gte"
              ? String(field) >= String(value)
              : true;
        }),
      )
      .sort((a, b) => b.attempted_at.localeCompare(a.attempted_at));
    return Promise.resolve({ data: head ? null : rows.slice(0, 1), count: rows.length }).then(
      resolve,
    );
  };
  return chain;
}

vi.mock("https://esm.sh/@supabase/supabase-js@2.49.4", () => ({
  createClient: (_url: string, key: string) =>
    key === "service"
      ? {
          from: () => attemptsQuery(),
          rpc: async () => ({
            data: { outcome: "AVAILABLE", email: "pessoa@example.invalid", status: m.status },
            error: null,
          }),
          auth: {
            admin: {
              signOut: async () => {
                m.signOuts += 1;
                return { error: null };
              },
            },
          },
        }
      : {
          auth: {
            signInWithPassword: async () =>
              m.passwordOk
                ? {
                    data: {
                      session: {
                        access_token: "a",
                        refresh_token: "r",
                        expires_in: 3600,
                        token_type: "bearer",
                      },
                      user: { id: "u1", email: "pessoa@example.invalid" },
                    },
                    error: null,
                  }
                : { data: { session: null }, error: { name: "AuthApiError", status: 400 } },
          },
        },
}));

beforeAll(async () => {
  vi.stubGlobal("Deno", {
    serve: (handler: Handler) => {
      m.handler = handler;
    },
    env: {
      get: (name: string) =>
        ({
          SUPABASE_URL: "https://unit.invalid",
          SUPABASE_ANON_KEY: "anon",
          SUPABASE_SERVICE_ROLE_KEY: "service",
        })[name],
    },
  });
  vi.spyOn(console, "error").mockImplementation(() => undefined);
  await import("../../supabase/functions/eva-auth-login/index.ts");
});
afterAll(() => vi.unstubAllGlobals());
beforeEach(() => {
  m.attempts = [];
  m.status = "active";
  m.passwordOk = true;
  m.signOuts = 0;
});

const login = (ip: string, identifier = "pessoa@example.invalid") =>
  m.handler!(
    new Request("https://unit.invalid", {
      method: "POST",
      headers: { "cf-connecting-ip": ip },
      body: JSON.stringify({ identifier, password: "senha-qualquer" }),
    }),
  );

describe("eva-auth-login", () => {
  it("conta suspensa com senha errada responde igual a qualquer senha errada", async () => {
    m.status = "suspended";
    m.passwordOk = false;
    const response = await login("198.51.100.1");
    expect(response.status).toBe(401);
    expect(await response.json()).toEqual({ error: "Credenciais invalidas." });
  });

  it("conta suspensa com senha certa recebe 401 genérico e a sessão é revogada", async () => {
    m.status = "suspended";
    const response = await login("198.51.100.1");
    expect(response.status).toBe(401);
    const body = await response.json();
    expect(body).toEqual({ error: "Credenciais invalidas." });
    expect(body.session).toBeUndefined();
    expect(m.signOuts).toBe(1);
  });

  it("o dono entra de um endereço limpo mesmo com a conta atacada de muitos endereços", async () => {
    m.passwordOk = false;
    for (let i = 0; i < 30; i += 1) await login(`203.0.113.${i}`);
    m.passwordOk = true;
    const owner = await login("198.51.100.77");
    expect(owner.status).toBe(200);
    m.passwordOk = false;
    const attacker = await login("203.0.113.1");
    expect(attacker.status).toBe(429);
  });

  it("o mesmo endereço espera cada vez mais ao varrer contas", async () => {
    m.passwordOk = false;
    for (let i = 0; i < 5; i += 1) {
      const response = await login("192.0.2.9", `conta${i}@example.invalid`);
      expect(response.status).toBe(401);
    }
    const blocked = await login("192.0.2.9", "outra@example.invalid");
    expect(blocked.status).toBe(429);
    const otherAddress = await login("192.0.2.10", "outra@example.invalid");
    expect(otherAddress.status).toBe(401);
  });
});
