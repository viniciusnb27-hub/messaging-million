// Matriz de entrada, Eva (equipe): login pela Edge eva-auth-login, com Auth e banco sintéticos.
// Senha certa e errada, bloqueio por tentativas, conta suspensa e troca obrigatória de senha.
// IDs [EQP-0N] do relatório da frente 11. Nada sai da máquina.
import { afterAll, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";

type Handler = (request: Request) => Promise<Response>;
type Attempt = { attempt_key: string; successful: boolean; attempted_at: string };

const m = vi.hoisted(() => ({
  handler: null as Handler | null,
  attempts: [] as Attempt[],
  status: "active",
  outcome: "AVAILABLE",
  passwordOk: true,
  signOuts: 0,
  signIns: 0,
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
            data: { outcome: m.outcome, email: "equipe@eva-homolog.test", status: m.status },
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
            signInWithPassword: async () => {
              m.signIns += 1;
              return m.passwordOk
                ? {
                    data: {
                      session: {
                        access_token: "a",
                        refresh_token: "r",
                        expires_in: 3600,
                        token_type: "bearer",
                      },
                      user: { id: "u1", email: "equipe@eva-homolog.test" },
                    },
                    error: null,
                  }
                : { data: { session: null }, error: { name: "AuthApiError", status: 400 } };
            },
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
  Object.assign(m, {
    attempts: [],
    status: "active",
    outcome: "AVAILABLE",
    passwordOk: true,
    signOuts: 0,
    signIns: 0,
  });
});

const entrar = (ip: string, body: Record<string, unknown> = {}) =>
  m.handler!(
    new Request("https://unit.invalid", {
      method: "POST",
      headers: { "cf-connecting-ip": ip },
      body: JSON.stringify({
        identifier: "equipe@eva-homolog.test",
        password: "senha-de-teste-1",
        ...body,
      }),
    }),
  );

describe("[EQP-0x] Login da equipe Eva", () => {
  it("[EQP-01] senha certa devolve a sessão e o usuário, sem segredo extra", async () => {
    const r = await entrar("198.51.100.1");
    expect(r.status).toBe(200);
    const corpo = await r.json();
    expect(corpo.session).toMatchObject({
      access_token: "a",
      refresh_token: "r",
      token_type: "bearer",
    });
    expect(corpo.user).toEqual({ id: "u1", email: "equipe@eva-homolog.test" });
  });

  it("[EQP-02] senha errada: 401 genérico, sem dizer se o e-mail existe", async () => {
    m.passwordOk = false;
    const r = await entrar("198.51.100.1");
    expect(r.status).toBe(401);
    expect(await r.json()).toEqual({ error: "Credenciais invalidas." });
    // E-mail que não existe responde igual.
    m.outcome = "NOT_FOUND";
    const r2 = await entrar("198.51.100.1");
    expect(r2.status).toBe(401);
    expect(await r2.json()).toEqual({ error: "Credenciais invalidas." });
  });

  it("[EQP-03] bloqueio por tentativas: a 5ª senha errada do mesmo endereço já faz a próxima esperar; outro endereço ainda entra", async () => {
    m.passwordOk = false;
    for (let i = 0; i < 5; i += 1) expect((await entrar("203.0.113.5")).status).toBe(401);
    const travado = await entrar("203.0.113.5");
    expect(travado.status).toBe(429);
    expect((await travado.json()).error).toMatch(/Muitas tentativas/);
    // A senha certa também espera, e nem chega ao Auth.
    m.passwordOk = true;
    const signIns = m.signIns;
    expect((await entrar("203.0.113.5")).status).toBe(429);
    expect(m.signIns).toBe(signIns);
    // O dono, de outro endereço, entra.
    expect((await entrar("198.51.100.77")).status).toBe(200);
  });

  it("[EQP-04] conta suspensa: senha certa recebe 401 genérico e a sessão emitida é revogada", async () => {
    m.status = "suspended";
    const r = await entrar("198.51.100.1");
    expect(r.status).toBe(401);
    const corpo = await r.json();
    expect(corpo).toEqual({ error: "Credenciais invalidas." });
    expect(corpo.session).toBeUndefined();
    expect(m.signOuts).toBe(1);
  });

  it("[EQP-05] troca obrigatória de senha: 403 com código próprio só depois da senha certa, e a sessão emitida é revogada", async () => {
    m.status = "pending_reset";
    const r = await entrar("198.51.100.1");
    expect(r.status).toBe(403);
    const corpo = await r.json();
    expect(corpo).toMatchObject({ code: "PASSWORD_RESET_REQUIRED" });
    expect(corpo.session).toBeUndefined();
    expect(m.signIns).toBe(1);
    expect(m.signOuts).toBe(1);
  });

  it("[EQP-05b] pente fino auth: troca obrigatória com senha errada recebe 401 genérico e grava a tentativa", async () => {
    m.status = "pending_reset";
    m.passwordOk = false;
    const r = await entrar("198.51.100.1");
    expect(r.status).toBe(401);
    expect(await r.json()).toEqual({ error: "Credenciais invalidas." });
    expect(m.attempts.some((row) => row.successful === false)).toBe(true);
  });

  it("[EQP-06] pedido malformado (sem senha, senha curta, identificador gigante) é recusado antes do banco", async () => {
    for (const body of [
      { password: "" },
      { password: "12345" },
      { identifier: "" },
      { identifier: "x".repeat(400) },
    ])
      expect((await entrar("198.51.100.1", body)).status).toBe(400);
    expect(m.signIns).toBe(0);
    expect(m.attempts).toHaveLength(0);
  });
});
