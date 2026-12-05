// Revisão de segurança 25/10, item 7: device-register não entrega instância
// UAZAPI de outra empresa. Pede gestão da empresa, busca por nome exato e só
// aceita instância que a Eva criou (o Super Admin é a exceção).
import { afterAll, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";
import { z } from "zod";

type Handler = (request: Request) => Promise<Response>;
const EMPRESA = "11111111-1111-4111-8111-111111111111";
const USER = "33333333-3333-4333-8333-333333333333";

const m = vi.hoisted(() => ({
  handler: null as Handler | null,
  access: { allowed: true, super_admin: false } as Record<string, unknown>,
  devices: [] as Record<string, unknown>[],
  filters: [] as [string, string, unknown][],
  inserts: [] as string[],
  fetches: 0,
}));

vi.mock("../../supabase/functions/_shared/request-security.ts", () => {
  class HttpError extends Error {
    constructor(
      public status: number,
      public code: string,
      message: string,
    ) {
      super(message);
    }
  }
  const builder = (table: string) => {
    const chain: Record<string, unknown> = {};
    let insert = false;
    const self = () => chain;
    for (const name of ["select", "limit", "is", "or", "single", "maybeSingle", "delete"])
      chain[name] = self;
    for (const name of ["eq", "ilike"])
      chain[name] = (column: string, value: unknown) => {
        if (table === "devices") m.filters.push([name, column, value]);
        return chain;
      };
    chain.insert = () => {
      insert = true;
      m.inserts.push(table);
      return chain;
    };
    chain.update = self;
    chain.then = (resolve: (value: unknown) => unknown) =>
      Promise.resolve(
        table === "profiles"
          ? { data: { id: USER }, error: null }
          : table === "devices" && !insert
            ? { data: m.devices, error: null }
            : table === "devices"
              ? { data: { id: "d1", user_id: USER }, error: null }
              : { data: null, error: null },
      ).then(resolve);
    return chain;
  };
  return {
    HttpError,
    z,
    createUserClient: () => ({
      auth: { getUser: async () => ({ data: { user: { id: USER } }, error: null }) },
      rpc: async (name: string) =>
        name === "eva_my_operations"
          ? { data: [{ empresa_id: EMPRESA }], error: null }
          : { data: m.access, error: null },
    }),
    createServiceClient: () => ({
      from: builder,
      rpc: async () => ({ data: null, error: null }),
    }),
    fetchWithTimeout: async () => {
      m.fetches += 1;
      return new Response(JSON.stringify({ token: "tok" }), { status: 200 });
    },
    getDeviceCredentials: async () => ({ instance_token: "tok" }),
    handlePreflight: () => null,
    jsonResponse: (_request: Request, status: number, body: unknown) =>
      new Response(JSON.stringify(body), { status }),
    errorResponse: (_request: Request, error: unknown) =>
      new Response(JSON.stringify({ code: error instanceof HttpError ? error.code : "internal" }), {
        status: error instanceof HttpError ? error.status : 500,
      }),
    logEvent: () => undefined,
    readValidatedJson: async (request: Request, schema: z.ZodTypeAny) =>
      schema.parse(await request.json()),
    requirePost: () => undefined,
  };
});

beforeAll(async () => {
  vi.stubGlobal("Deno", {
    serve: (handler: Handler) => {
      m.handler = handler;
    },
    env: {
      get: (name: string) =>
        ({ UAZAPI_URL: "https://provider.invalid", UAZAPI_ADMIN_TOKEN: "admin" })[name],
    },
  });
  await import("../../supabase/functions/device-register/index.ts");
});
afterAll(() => vi.unstubAllGlobals());
beforeEach(() => {
  m.access = { allowed: true, super_admin: false };
  m.devices = [];
  m.filters = [];
  m.inserts = [];
  m.fetches = 0;
});

const register = (instance = "clinica-a") =>
  m.handler!(
    new Request("https://unit.invalid", {
      method: "POST",
      body: JSON.stringify({
        empresa_id: EMPRESA,
        provider: "uazapi",
        name: "Recepção",
        instance_name: instance,
      }),
    }),
  );

describe("device-register por empresa", () => {
  it("membro sem gestão da empresa não conecta instância existente", async () => {
    m.access = { allowed: false };
    const response = await register();
    expect(response.status).toBe(403);
    expect((await response.json()).code).toBe("device_register_forbidden");
    expect(m.fetches).toBe(0);
  });

  it("recusa instância que a Eva não criou, sem buscar o token no provedor", async () => {
    const response = await register("%");
    expect(response.status).toBe(403);
    expect((await response.json()).code).toBe("instance_not_created_by_eva");
    expect(m.fetches).toBe(0);
    expect(m.inserts).toEqual([]);
    expect(m.filters).toContainEqual(["eq", "instance_name", "%"]);
    expect(m.filters.some(([kind]) => kind === "ilike")).toBe(false);
  });

  it("o Super Admin ainda traz uma instância de fora", async () => {
    m.access = { allowed: true, super_admin: true };
    const response = await register();
    expect(response.status).toBe(201);
    expect(m.fetches).toBeGreaterThan(0);
  });

  it("reconecta a instância criada pela Eva do próprio usuário", async () => {
    m.devices = [{ id: "d1", user_id: USER }];
    const response = await register();
    expect(response.status).toBe(200);
    expect(m.fetches).toBe(0);
  });

  it("recadastra chip digitado com maiúsculas: busca pelo nome gravado e atualiza", async () => {
    m.devices = [{ id: "d1", user_id: USER }];
    const response = await register("Chip-4160");
    expect(response.status).toBe(200);
    expect((await response.json()).existing).toBe(true);
    expect(m.filters).toContainEqual(["eq", "instance_name", "chip-4160"]);
    expect(m.inserts).not.toContain("devices");
  });
});
