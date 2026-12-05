// Matriz de entrada, Eva (equipe): SSO para o Academy pela Edge academy-sso-handoff.
// Cada papel recebe o papel certo no Academy; conta suspensa, sem vínculo e SSO desligado são recusados.
// IDs [EQP-5x] do relatório da frente 11. Auth, banco e segredo são sintéticos.
import { afterAll, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";

type Handler = (request: Request) => Promise<Response>;

const m = vi.hoisted(() => ({
  handler: null as Handler | null,
  enabled: "true" as string | undefined,
  secret: "segredo-de-teste-com-pelo-menos-32-bytes!!" as string | undefined,
  profile: { name: "Pessoa", email: "pessoa@eva-homolog.test", active: true } as Record<
    string,
    unknown
  > | null,
  member: { role: "seller" } as Record<string, unknown> | null,
  empresa: {
    id: "8669ed16-0000-4000-8000-000000000001",
    name: "MobiMedical",
    slug: "mobimedical",
    active: true,
  } as Record<string, unknown> | null,
  roles: ["seller"] as string[],
}));

class HttpError extends Error {
  constructor(
    public status: number,
    public code: string,
    message: string,
  ) {
    super(message);
  }
}

function consulta(tabela: string) {
  const resposta = () => {
    if (tabela === "profiles") return { data: m.profile, error: null };
    if (tabela === "crm_empresa_members") return { data: m.member ? [m.member] : [], error: null };
    if (tabela === "crm_empresas") return { data: m.empresa, error: null };
    return { data: m.roles.map((role) => ({ role })), error: null };
  };
  const cadeia: Record<string, unknown> = {};
  for (const nome of ["select", "eq", "limit"]) cadeia[nome] = () => cadeia;
  cadeia.maybeSingle = () => Promise.resolve(resposta());
  cadeia.then = (resolve: (value: unknown) => unknown) => Promise.resolve(resposta()).then(resolve);
  return cadeia;
}

vi.mock("../../supabase/functions/_shared/request-security.ts", async () => {
  const { z } = await import("zod");
  return {
    HttpError,
    z,
    createServiceClient: () => ({ from: (tabela: string) => consulta(tabela) }),
    errorResponse: (_request: Request, error: unknown) =>
      error instanceof HttpError
        ? Response.json({ error: error.code }, { status: error.status })
        : Response.json({ error: "internal" }, { status: 500 }),
    handlePreflight: () => null,
    jsonResponse: (_request: Request, status: number, body: unknown) =>
      Response.json(body, { status }),
    logEvent: () => undefined,
    readValidatedJson: async (request: Request, schema: { parse: (v: unknown) => unknown }) =>
      schema.parse(await request.json()),
    requirePost: () => undefined,
    requireUser: async () => ({ id: "u1", email: "pessoa@eva-homolog.test" }),
  };
});

beforeAll(async () => {
  vi.stubGlobal("Deno", {
    serve: (handler: Handler) => {
      m.handler = handler;
    },
    env: {
      get: (nome: string) =>
        nome === "ACADEMY_SSO_ENABLED"
          ? m.enabled
          : nome === "EVA_SSO_SIGNING_SECRET"
            ? m.secret
            : undefined,
    },
  });
  await import("../../supabase/functions/academy-sso-handoff/index.ts");
});
afterAll(() => vi.unstubAllGlobals());
beforeEach(() => {
  m.enabled = "true";
  m.secret = "segredo-de-teste-com-pelo-menos-32-bytes!!";
  m.profile = { name: "Pessoa", email: "pessoa@eva-homolog.test", active: true };
  m.member = { role: "seller" };
  m.empresa = {
    id: "8669ed16-0000-4000-8000-000000000001",
    name: "MobiMedical",
    slug: "mobimedical",
    active: true,
  };
  m.roles = ["seller"];
});

const pedir = () =>
  m.handler!(
    new Request("https://unit.invalid", {
      method: "POST",
      body: JSON.stringify({ empresaId: "8669ed16-0000-4000-8000-000000000001" }),
    }),
  );
const papelNaAsercao = async (r: Response) => {
  const corpo = await r.json();
  const claims = JSON.parse(
    Buffer.from(String(corpo.assertion).split(".")[1], "base64url").toString(),
  );
  return { corpo, claims };
};

describe("[EQP-5x] SSO para o Academy, por papel", () => {
  it.each([
    ["[EQP-50] vendedor", ["seller"], "seller"],
    ["[EQP-51] supervisor", ["supervisor"], "supervisor"],
    ["[EQP-52] franqueado", ["franchise_manager"], "franchise_manager"],
    ["[EQP-53] administrador", ["admin"], "admin"],
    ["[EQP-54] Diretoria (c_level)", ["c_level"], "c_level"],
  ] as const)("%s entra no Academy com o papel %s", async (_nome, papeis, esperado) => {
    m.member = { role: "seller" };
    m.roles = [...papeis];
    const r = await pedir();
    expect(r.status).toBe(200);
    const { corpo, claims } = await papelNaAsercao(r);
    expect(corpo.action).toBe("https://academy.yattatecnologia.com/auth/sso");
    expect(claims.role).toBe(esperado);
    expect(claims.role).not.toBe("root_admin");
    expect(claims).toMatchObject({ iss: "eva", aud: "academy", sub: "u1" });
    expect(claims.exp - claims.iat).toBeLessThanOrEqual(60);
  });

  it("[EQP-55] conta suspensa (perfil inativo) não recebe asserção", async () => {
    m.profile = { name: "Pessoa", email: "pessoa@eva-homolog.test", active: false };
    const r = await pedir();
    expect(r.status).toBe(403);
    expect(await r.json()).toEqual({ error: "academy_user_inactive" });
  });

  it("[EQP-56] quem não é membro ativo, ou só tem papel client, é recusado", async () => {
    m.member = null;
    const semVinculo = await pedir();
    expect(semVinculo.status).toBe(403);
    expect(await semVinculo.json()).toEqual({ error: "academy_no_active_membership" });
    m.member = { role: "seller" };
    m.roles = ["client"];
    const soCliente = await pedir();
    expect(soCliente.status).toBe(403);
    expect(await soCliente.json()).toEqual({ error: "academy_client_not_allowed" });
  });

  it("[EQP-57] SSO desligado ou sem segredo responde 503 e nunca emite asserção", async () => {
    m.enabled = "false";
    const desligado = await pedir();
    expect(desligado.status).toBe(503);
    expect(JSON.stringify(await desligado.json())).not.toContain("assertion");
    m.enabled = "true";
    m.secret = undefined;
    expect((await pedir()).status).toBe(503);
    m.secret = "curto";
    expect((await pedir()).status).toBe(503);
  });

  it("[EQP-58] o corpo é ignorado: userId e role enviados não escolhem a identidade", async () => {
    const r = await m.handler!(
      new Request("https://unit.invalid", {
        method: "POST",
        body: JSON.stringify({
          empresaId: "8669ed16-0000-4000-8000-000000000001",
          userId: "outro",
          role: "admin",
        }),
      }),
    );
    expect(r.status).toBe(200);
    const { claims } = await papelNaAsercao(r);
    expect(claims.sub).toBe("u1");
    expect(claims.role).toBe("seller");
  });
});
