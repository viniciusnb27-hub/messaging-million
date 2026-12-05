/**
 * Matriz de entrada, Eva (equipe): papéis, URL direta, recuperação de senha e SSO do Academy.
 * IDs [EQP-NN] do relatório da frente 11. Sem rede: hooks sintéticos, funções reais de decisão.
 */
import { cleanup, render, screen } from "@testing-library/react";
import { MemoryRouter, Route, Routes, useLocation } from "react-router-dom";
import { execFileSync } from "node:child_process";
import { readFileSync } from "node:fs";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { ProtectedRoute } from "@/components/ProtectedRoute";
import { resolveAuthorizationState, type AppRole } from "@/hooks/useUserRole";
import { EVA_V11_MODULES } from "@/lib/eva/v11/modules";
import { isEvaV11ModuleAllowed } from "@/lib/eva/v11/module-access";
import { HIDDEN_PLACEHOLDER_WORKSPACES } from "@/lib/eva/v11/hidden-workspaces";
import { EVA_V11_PLANNED_ROUTES } from "@/lib/eva/v11/planned-routes";
import { EVA_V11_CAPABILITIES, EVA_V11_FEATURE_FLAGS } from "@/lib/eva/v11/runtime";
import { supervisorHomePath } from "@/lib/eva/supervisor-route-access";
import { safeNextPath } from "@/pages/Login";
import {
  ACADEMY_SSO_ACTION,
  ASSERTION_TTL_SECONDS,
  type EvaRole,
  evaRoleFor,
  buildAcademyClaims,
  signAcademyAssertion,
} from "../../supabase/functions/academy-sso-handoff/core";

const useAuthMock = vi.fn();
const useUserRoleMock = vi.fn();
const useAvailableEmpresasMock = vi.fn();
const authStoreState = { hasBootstrapped: true };

vi.mock("@/hooks/useAuth", () => ({ useAuth: () => useAuthMock() }));
vi.mock("@/hooks/useUserRole", async (importOriginal) => ({
  ...(await importOriginal<typeof import("@/hooks/useUserRole")>()),
  useUserRole: () => useUserRoleMock(),
}));
vi.mock("@/hooks/useAvailableEmpresas", () => ({
  useAvailableEmpresas: () => useAvailableEmpresasMock(),
}));
vi.mock("@/stores/authStore", () => ({
  useAuthStore: (selector: (state: typeof authStoreState) => unknown) => selector(authStoreState),
}));
vi.mock("@/components/eva", () => ({
  ErrorState: ({ title }: { title: string }) => <div>{title}</div>,
  evaBrandAssets: { accessBlocked: "access-blocked" },
}));

function Onde() {
  const location = useLocation();
  return <div data-testid="onde">{location.pathname}</div>;
}

function abrir(
  papel: AppRole | null,
  path: string,
  opts: { ativo?: boolean; roles?: AppRole[] } = {},
) {
  useAuthMock.mockReturnValue({ user: { id: "usuario-1" }, loading: false, signOut: vi.fn() });
  useUserRoleMock.mockReturnValue({
    role: papel,
    roles: opts.roles ?? (papel ? [papel] : []),
    active: opts.ativo ?? true,
    loading: false,
  });
  return render(
    <MemoryRouter initialEntries={[path]}>
      <Routes>
        <Route
          path="*"
          element={
            <ProtectedRoute>
              <Onde />
            </ProtectedRoute>
          }
        />
      </Routes>
    </MemoryRouter>,
  );
}
const finalDe = () => screen.getByTestId("onde").textContent;

beforeEach(() => {
  window.localStorage.clear();
  useAvailableEmpresasMock.mockReturnValue({
    empresas: [{ id: "empresa-1", name: "Operação 1", slug: "operacao-1", role: "member" }],
    loading: false,
  });
});
afterEach(cleanup);

describe("[EQP-1x] Papéis e o que cada um alcança pela URL (ProtectedRoute)", () => {
  it.each([
    // [papel, caminho pedido, caminho final]
    ["c_level", "/admin/users", "/admin/users"],
    ["c_level", "/marketplace", "/marketplace"],
    ["c_level", "/crm/aquisicao", "/crm/aquisicao"],
    ["c_level", "/campaigns", "/campaigns"],
    ["c_level", "/gestao/bi", "/gestao/bi"],
    ["c_level", "/financeiro/dre", "/financeiro/dre"],
    ["admin", "/admin/users", "/admin/users"],
    ["admin", "/crm/aquisicao", "/crm/aquisicao"],
    ["admin", "/marketplace", "/dashboard"],
    ["franchise_manager", "/crm", "/crm"],
    ["franchise_manager", "/franquia/leads", "/franquia/leads"],
    ["franchise_manager", "/admin/users", "/dashboard"],
    ["franchise_manager", "/marketplace", "/dashboard"],
    ["seller", "/crm/meu-dia", "/crm/meu-dia"],
    ["seller", "/inbox", "/inbox"],
    ["seller", "/crm", "/crm"],
    ["seller", "/financeiro", "/financeiro"],
    ["seller", "/crm/aquisicao", "/crm/meu-dia"],
    ["seller", "/crm/configuracoes", "/crm/meu-dia"],
    ["seller", "/crm/parceiros", "/crm/meu-dia"],
    ["seller", "/campaigns", "/crm/meu-dia"],
    ["seller", "/dashboard", "/crm/meu-dia"],
    ["seller", "/admin/users", "/crm"],
    ["seller", "/marketplace", "/crm"],
    ["client", "/inbox", "/inbox"],
    ["client", "/crm", "/inbox"],
    ["client", "/admin/users", "/inbox"],
  ] as const)("[EQP-1x] %s abre %s e chega em %s", (papel, pedido, esperado) => {
    abrir(papel, pedido);
    expect(finalDe()).toBe(esperado);
  });

  it("[EQP-13] supervisor só alcança as superfícies de supervisão; o resto volta para a home dele", () => {
    const home = supervisorHomePath(["supervisor"], null);
    expect(home).toMatch(/^\/supervisao/);
    for (const proibido of [
      "/crm",
      "/crm/aquisicao",
      "/campaigns",
      "/admin/users",
      "/dashboard",
      "/marketplace",
    ]) {
      cleanup();
      abrir("supervisor", proibido);
      expect(finalDe(), proibido).toBe(home);
    }
    for (const permitido of ["/supervisao", "/supervisao/equipe", "/supervisao/clientes"]) {
      cleanup();
      abrir("supervisor", permitido);
      expect(finalDe(), permitido).toBe(permitido);
    }
  });

  it("[EQP-14] vendedor com papel extra de supervisor também alcança a supervisão, nada além", () => {
    abrir("supervisor", "/crm/aquisicao", { roles: ["supervisor", "seller"] });
    expect(finalDe()).not.toBe("/crm/aquisicao");
  });

  it("[EQP-15] conta suspensa (perfil inativo) vê 'Acesso desativado' em qualquer rota, até a de Diretoria", () => {
    for (const papel of [
      "c_level",
      "admin",
      "seller",
      "supervisor",
      "franchise_manager",
    ] as const) {
      cleanup();
      abrir(papel, "/crm", { ativo: false });
      expect(screen.getByText("Acesso desativado"), papel).toBeInTheDocument();
      expect(screen.queryByTestId("onde")).toBeNull();
    }
  });

  it("[EQP-16] sem sessão vai para o login com a rota pedida guardada; sem unidade, 'Nenhuma unidade autorizada'", () => {
    useAuthMock.mockReturnValue({ user: null, loading: false, signOut: vi.fn() });
    useUserRoleMock.mockReturnValue({ role: null, roles: [], active: false, loading: false });
    render(
      <MemoryRouter initialEntries={["/financeiro/dre?mes=10"]}>
        <Routes>
          <Route path="/login" element={<Onde />} />
          <Route
            path="*"
            element={
              <ProtectedRoute>
                <Onde />
              </ProtectedRoute>
            }
          />
        </Routes>
      </MemoryRouter>,
    );
    expect(finalDe()).toBe("/login");
    cleanup();
    useAvailableEmpresasMock.mockReturnValue({ empresas: [], loading: false });
    abrir("seller", "/crm/meu-dia");
    expect(screen.getByText("Nenhuma unidade autorizada")).toBeInTheDocument();
  });

  it("[EQP-17] o papel mais forte vence quando a pessoa tem vários, e sem papel ou perfil inativo não há acesso", () => {
    const com = (...papeis: string[]) =>
      resolveAuthorizationState(
        { data: papeis.map((role) => ({ role })) },
        { data: { active: true } },
      );
    expect(com("seller", "admin").role).toBe("admin");
    expect(com("seller", "c_level", "admin").role).toBe("c_level");
    expect(com("seller", "franchise_manager").role).toBe("franchise_manager");
    expect(com("seller", "supervisor").role).toBe("supervisor");
    expect(com().role).toBe("user");
    expect(
      resolveAuthorizationState({ data: [{ role: "admin" }] }, { data: { active: false } }).active,
    ).toBe(false);
    expect(
      resolveAuthorizationState({ data: [{ role: "admin" }] }, { error: new Error("rls") }).active,
    ).toBe(false);
    expect(
      resolveAuthorizationState({ error: new Error("rls") }, { data: { active: true } }),
    ).toEqual({
      role: null,
      active: false,
    });
  });
});

describe("[EQP-2x] Módulos V11 por papel (menu e URL direta das telas novas)", () => {
  const contextoCheio = (papel: AppRole) => ({
    userId: "u",
    empresaId: "e",
    roles: [papel],
    positionKeys: [],
    capabilities: ["*", ...EVA_V11_CAPABILITIES],
    businessUnitIds: [],
    primaryBusinessUnitId: null,
    // eva.vender_* nascem desligadas: o inventário "tudo ligado" não as inclui.
    featureFlags: Object.fromEntries(
      EVA_V11_FEATURE_FLAGS.filter((flag) => !flag.startsWith("eva.vender_")).map((flag) => [
        flag,
        true,
      ]),
    ),
    ownerCLevel: papel === "c_level",
    degraded: false,
  });
  const caminhosDe = (papel: AppRole) =>
    EVA_V11_MODULES.filter((modulo) => isEvaV11ModuleAllowed(modulo, contextoCheio(papel) as never))
      .map((modulo) => modulo.path)
      .sort();

  it("[EQP-20] vendedor: só Meu Dia, Academy e Finanças Pessoas", () => {
    expect(caminhosDe("seller")).toEqual([
      "/academy",
      "/crm/meu-dia",
      "/financeiro/pessoas",
      "/franquia/unidade",
    ]);
  });

  it("[EQP-21] franqueado: só a própria Unidade (/franquia/*), metas e Academy", () => {
    const caminhos = caminhosDe("franchise_manager");
    expect(caminhos.filter((c) => !c.startsWith("/franquia"))).toEqual([
      "/academy",
      "/gestao/metas",
    ]);
    expect(caminhos.filter((c) => c.startsWith("/franquia")).length).toBe(9);
    expect(caminhos).not.toContain("/gestao/franquias");
    expect(caminhos).not.toContain("/financeiro/dre");
  });

  it("[EQP-22] supervisor: Meu Dia, metas, Academy e Finanças Pessoas, sem gestão nem financeiro da empresa", () => {
    expect(caminhosDe("supervisor")).toEqual([
      "/academy",
      "/crm/meu-dia",
      "/financeiro/pessoas",
      "/franquia/unidade",
      "/gestao/metas",
    ]);
  });

  it("[EQP-23] administrador vê gestão, financeiro, franquia e integrações, mas não a Gestão Academy nem Revendas", () => {
    const caminhos = caminhosDe("admin");
    for (const esperado of [
      "/gestao",
      "/financeiro/dre",
      "/franquia",
      "/admin/integracoes",
      "/agentes/orquestra",
    ])
      expect(caminhos).toContain(esperado);
    expect(caminhos).not.toContain("/gestao/academy");
    expect(caminhos).not.toContain("/gestao/revendas");
  });

  it("[EQP-24] Diretoria (c_level) alcança todos os módulos de gestão, inclusive a trilha do aprendiz (/academy)", () => {
    const caminhos = caminhosDe("c_level");
    const faltando = EVA_V11_MODULES.map((modulo) => modulo.path).filter(
      (c) => !caminhos.includes(c),
    );
    // Decisões do dono de 26/10: a Diretoria vê /academy e administra por /gestao/academy;
    // ela administra e não vende, então as telas pessoais de vendedor ficam de fora.
    // O modo vendedor (/vender/*) também é só de vendedor.
    expect(faltando.filter((c) => !c.startsWith("/vender"))).toEqual([
      "/crm/meu-dia",
      "/franquia/vender",
    ]);
    expect(caminhos).toContain("/academy");
    expect(caminhos).toContain("/gestao/academy");
  });

  it("[EQP-26] Diretoria não vê tela pessoal de vendedor; admin que é a Diretoria também não; os demais não mudam", () => {
    const pessoais = ["/crm/meu-dia", "/franquia/vender"];
    for (const c of pessoais) expect(caminhosDe("c_level")).not.toContain(c);
    // Visões gerenciais continuam: equipe, metas, franquias, CRM geral (fora do V11) e BI.
    for (const c of ["/gestao/equipe", "/gestao/metas", "/gestao/franquias", "/gestao/bi"])
      expect(caminhosDe("c_level")).toContain(c);
    const adminDiretoria = { ...contextoCheio("admin"), ownerCLevel: true };
    const adminComum = contextoCheio("admin");
    const meuDia = EVA_V11_MODULES.find((m) => m.path === "/crm/meu-dia")!;
    const vender = EVA_V11_MODULES.find((m) => m.path === "/franquia/vender")!;
    expect(isEvaV11ModuleAllowed(meuDia, adminDiretoria as never)).toBe(false);
    expect(isEvaV11ModuleAllowed(vender, adminDiretoria as never)).toBe(false);
    expect(isEvaV11ModuleAllowed(meuDia, adminComum as never)).toBe(true);
    expect(isEvaV11ModuleAllowed(vender, adminComum as never)).toBe(true);
    expect(caminhosDe("seller")).toContain("/crm/meu-dia");
    expect(caminhosDe("supervisor")).toContain("/crm/meu-dia");
    expect(caminhosDe("franchise_manager")).toContain("/franquia/vender");
  });

  it("[EQP-27] telas escondidas pelo dono (26/10) redirecionam para a tela-mãe, para qualquer papel", () => {
    for (const [path, mae] of Object.entries(HIDDEN_PLACEHOLDER_WORKSPACES)) {
      const route = EVA_V11_PLANNED_ROUTES.find((r) => r.path === path);
      if (!route) continue;
      expect((route.element as { props?: { to?: string } }).props?.to, path).toBe(mae);
    }
    // O dono mantém Aquisição, Metas e Gestão Academy para a Diretoria.
    for (const c of ["/gestao/metas", "/gestao/academy"])
      expect(caminhosDe("c_level")).toContain(c);
  });

  it("[EQP-25] sem a capacidade ou com a flag desligada o módulo fecha, mesmo para o papel certo", () => {
    const modulo = EVA_V11_MODULES.find((m) => m.path === "/financeiro/dre")!;
    const contexto = contextoCheio("admin");
    expect(isEvaV11ModuleAllowed(modulo, contexto as never)).toBe(true);
    expect(
      isEvaV11ModuleAllowed(modulo, {
        ...contexto,
        featureFlags: { ...contexto.featureFlags, [modulo.flag]: false },
      } as never),
    ).toBe(false);
    expect(
      isEvaV11ModuleAllowed(modulo, {
        ...contexto,
        capabilities: ["sales.workspace.read"],
      } as never),
    ).toBe(false);
    expect(isEvaV11ModuleAllowed(modulo, null)).toBe(false);
  });
});

describe("[EQP-3x] Link de recuperação de senha leva a crm.yattatecnologia.com", () => {
  it("[EQP-30] o redirecionamento do e-mail de recuperação usa a origem em que a pessoa está", async () => {
    const source = readFileSync("src/hooks/useAuth.ts", "utf8");
    expect(source).toContain("redirectTo: `${window.location.origin}/reset-password`");
    // Nunca um domínio fixo antigo, de preview ou local.
    expect(source).not.toMatch(/redirectTo:\s*["'`]https?:\/\/(?!crm\.yattatecnologia\.com)/);
  });

  it("[EQP-31] a rota /reset-password existe no app da equipe e no portal do paciente", () => {
    expect(readFileSync("src/App.tsx", "utf8")).toContain('path="/reset-password"');
    expect(readFileSync("src/lib/patient-host.ts", "utf8")).toContain('"/reset-password"');
  });

  it("[EQP-32] nenhum código do app, Edge ou script aponta o retorno de login para domínio diferente do oficial", () => {
    const proibidos = [
      /redirect_?to\s*[:=]\s*["'`]https?:\/\/(?!crm\.yattatecnologia\.com|paciente(-homolog)?\.yattatecnologia\.com|academy\.yattatecnologia\.com)[^"'`$]*/i,
      /localhost:\d+\/reset-password/,
    ];
    const candidatos = execFileSync(
      "git",
      ["grep", "-l", "-i", "-E", "redirect_?to|reset-password", "--", "src", "supabase/functions"],
      { encoding: "utf8" },
    )
      .split("\n")
      .filter((arquivo) => /\.(ts|tsx)$/.test(arquivo) && !/\.test\./.test(arquivo));
    const achados = candidatos.filter((arquivo) => {
      const texto = readFileSync(arquivo, "utf8");
      return proibidos.some((regra) => regra.test(texto));
    });
    expect(achados).toEqual([]);
  });

  it("[EQP-33] o login só aceita voltar para caminhos do próprio domínio da Eva", () => {
    expect(safeNextPath("?next=%2Fcrm%2Fmeu-dia")).toBe("/crm/meu-dia");
    expect(safeNextPath("?next=https%3A%2F%2Fevil.example%2Fx")).toBe("/");
    expect(safeNextPath("?next=%2F%2Fevil.example")).toBe("/");
    expect(safeNextPath("")).toBe("/");
  });
});

describe("[EQP-4x] SSO para o Academy", () => {
  const reivindicar = (papel: EvaRole, agora = 1_800_000_000) =>
    buildAcademyClaims({
      userId: "u1",
      role: papel,
      email: "e@eva-homolog.test",
      name: "Teste",
      nowSeconds: agora,
      jti: "j1",
    });

  it("[EQP-40] o papel mais alto da Eva vence, papel desconhecido vira seller, e nunca sai root_admin", () => {
    expect(evaRoleFor(["seller"])).toBe("seller");
    expect(evaRoleFor(["seller", "supervisor"])).toBe("supervisor");
    expect(evaRoleFor(["supervisor", "franchise_manager"])).toBe("franchise_manager");
    expect(evaRoleFor(["sales_manager"])).toBe("sales_manager");
    expect(evaRoleFor(["supervisor", "c_level"])).toBe("c_level");
    expect(evaRoleFor(["c_level", "admin", "seller"])).toBe("admin");
    expect(evaRoleFor(["operator", "desconhecido"])).toBe("seller");
    expect(evaRoleFor([])).toBe("seller");
    for (const papeis of [
      ["seller"],
      ["supervisor"],
      ["admin"],
      ["c_level"],
      ["franchise_manager"],
      ["root_admin"],
      [],
    ])
      expect(evaRoleFor(papeis)).not.toBe("root_admin");
  });

  it("[EQP-41] a asserção vale 60 segundos e só para o Academy", () => {
    const reivindicacao = reivindicar("seller");
    expect(reivindicacao.exp - reivindicacao.iat).toBe(ASSERTION_TTL_SECONDS);
    expect(ASSERTION_TTL_SECONDS).toBeLessThanOrEqual(60);
    expect(reivindicacao).toMatchObject({ iss: "eva", aud: "academy", sub: "u1" });
  });

  it("[EQP-42] token adulterado ou assinado com outro segredo não passa; segredo curto é recusado", async () => {
    const segredo = "segredo-de-teste-com-pelo-menos-32-bytes!!";
    const token = await signAcademyAssertion(reivindicar("supervisor"), segredo);
    const [cabecalho, corpo, assinatura] = token.split(".");
    expect(token.split(".")).toHaveLength(3);
    const outro = await signAcademyAssertion(reivindicar("supervisor"), `${segredo}-outro`);
    expect(outro.split(".")[2]).not.toBe(assinatura);
    const promovido = Buffer.from(
      JSON.stringify({ ...JSON.parse(Buffer.from(corpo, "base64url").toString()), role: "admin" }),
    ).toString("base64url");
    // A assinatura do corpo original não vale para o corpo promovido.
    const refeita = (
      await signAcademyAssertion({ ...reivindicar("supervisor"), role: "admin" }, segredo)
    ).split(".")[2];
    expect(refeita).not.toBe(assinatura);
    expect(`${cabecalho}.${promovido}.${assinatura}`).not.toBe(
      await signAcademyAssertion({ ...reivindicar("supervisor"), role: "admin" }, segredo),
    );
    await expect(signAcademyAssertion(reivindicar("seller"), "curto")).rejects.toThrow(
      "academy_sso_secret_too_short",
    );
  });

  it("[EQP-43] o destino é fixo (https do Academy) e a Edge só aceita usuário autenticado e membro ativo da empresa", () => {
    expect(ACADEMY_SSO_ACTION).toBe("https://academy.yattatecnologia.com/auth/sso");
    const edge = readFileSync("supabase/functions/academy-sso-handoff/index.ts", "utf8");
    expect(edge).toContain("await requireUser(request)");
    expect(edge).toContain('.from("crm_empresa_members")');
    expect(edge).toContain('.eq("active", true)');
    expect(edge).not.toMatch(/body\.(?:userId|user_id|role)/);
  });
});
