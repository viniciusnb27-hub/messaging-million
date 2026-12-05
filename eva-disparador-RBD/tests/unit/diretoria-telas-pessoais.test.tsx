import { cleanup, render, screen } from "@testing-library/react";
import { MemoryRouter, Route, Routes } from "react-router-dom";
import { readFileSync } from "node:fs";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import {
  DIRETORIA_TELAS_PESSOAIS,
  diretoriaRedirectPessoal,
  isDiretoria,
} from "@/lib/eva/diretoria-telas-pessoais";
import { C_LEVEL_SPACES } from "@/lib/eva/c-level-spaces";
import { CRM_WORKSPACE_NAVIGATION } from "@/components/eva/CrmWorkspaceShell";

// Decisão do dono de 26/10, item 8: a Diretoria administra e não vende.

const runtime = vi.hoisted(() => ({ value: { isLoading: false, data: null as unknown } }));
vi.mock("@/hooks/useEvaV11Runtime", () => ({ useEvaV11Runtime: () => runtime.value }));

const { DiretoriaTelaPessoalGuard } = await import("@/components/eva/DiretoriaTelaPessoalGuard");
const { V11ModuleRouteGuard } = await import("@/components/eva/V11ModuleRouteGuard");

const contexto = (roles: string[], ownerCLevel = false) => ({
  userId: "u",
  empresaId: "e",
  roles,
  positionKeys: [],
  capabilities: ["*"],
  businessUnitIds: [],
  primaryBusinessUnitId: null,
  featureFlags: { "eva.seller_workspace": true, "eva.franchise_workspace": true },
  ownerCLevel,
  degraded: false,
});

function abrir(path: string, element: React.ReactNode) {
  render(
    <MemoryRouter initialEntries={[path]}>
      <Routes>
        <Route path={path} element={element} />
        <Route path="*" element={<p>destino:{"x"}</p>} />
        {Object.values(DIRETORIA_TELAS_PESSOAIS).map((destino) => (
          <Route key={destino} path={destino} element={<p>gerencial:{destino}</p>} />
        ))}
      </Routes>
    </MemoryRouter>,
  );
}

beforeEach(() => {
  runtime.value = { isLoading: false, data: null };
});
afterEach(() => cleanup());

describe("telas pessoais de vendedor e a Diretoria", () => {
  it("cada tela pessoal tem uma visão gerencial equivalente", () => {
    expect(DIRETORIA_TELAS_PESSOAIS).toEqual({
      "/crm/meu-dia": "/dashboard",
      "/crm/vendas": "/empresa",
      "/franquia/vender": "/gestao/franquias",
    });
    expect(isDiretoria(contexto(["c_level"]))).toBe(true);
    expect(isDiretoria(contexto(["admin"], true))).toBe(true);
    expect(isDiretoria(contexto(["admin"]))).toBe(false);
    expect(isDiretoria(contexto(["seller"]))).toBe(false);
    expect(diretoriaRedirectPessoal("/crm/meu-dia", contexto(["seller"]))).toBeNull();
    expect(diretoriaRedirectPessoal("/crm/clientes", contexto(["c_level"]))).toBeNull();
  });

  it("o menu da Diretoria não leva a tela pessoal e mantém as visões gerenciais", () => {
    const hrefs = C_LEVEL_SPACES.flatMap((space) => [
      space.href,
      ...space.items.map((i) => i.href),
    ]);
    for (const pessoal of Object.keys(DIRETORIA_TELAS_PESSOAIS))
      expect(hrefs).not.toContain(pessoal);
    for (const gerencial of [
      "/crm",
      "/crm/clientes",
      "/crm/aquisicao",
      "/gestao/equipe",
      "/dashboard",
    ])
      expect(hrefs).toContain(gerencial);
  });

  it("o CRM da Diretoria esconde Meu Dia e Minhas vendas; o do vendedor não muda", () => {
    const shell = readFileSync("src/components/eva/CrmWorkspaceShell.tsx", "utf8");
    expect(shell).toContain(
      "CRM_WORKSPACE_NAVIGATION.filter((item) => !isTelaPessoalDeVendedor(item.href))",
    );
    expect(CRM_WORKSPACE_NAVIGATION.map((item) => item.href)).toEqual(
      expect.arrayContaining(["/crm/meu-dia", "/crm/vendas"]),
    );
  });

  it("URL direta de Minhas vendas leva a Diretoria à visão da Empresa", () => {
    runtime.value = { isLoading: false, data: contexto(["c_level"], true) };
    abrir(
      "/crm/vendas",
      <DiretoriaTelaPessoalGuard path="/crm/vendas">
        <p>minhas vendas</p>
      </DiretoriaTelaPessoalGuard>,
    );
    expect(screen.getByText("gerencial:/empresa")).toBeTruthy();
  });

  it("o vendedor continua abrindo Minhas vendas", () => {
    runtime.value = { isLoading: false, data: contexto(["seller"]) };
    abrir(
      "/crm/vendas",
      <DiretoriaTelaPessoalGuard path="/crm/vendas">
        <p>minhas vendas</p>
      </DiretoriaTelaPessoalGuard>,
    );
    expect(screen.getByText("minhas vendas")).toBeTruthy();
  });

  it("URL direta do Meu Dia leva a Diretoria à Visão geral; o vendedor fica no Meu Dia", () => {
    runtime.value = { isLoading: false, data: contexto(["c_level"], true) };
    abrir(
      "/crm/meu-dia",
      <V11ModuleRouteGuard moduleKey="seller.home">
        <p>meu dia</p>
      </V11ModuleRouteGuard>,
    );
    expect(screen.getByText("gerencial:/dashboard")).toBeTruthy();
    cleanup();
    runtime.value = { isLoading: false, data: contexto(["seller"]) };
    abrir(
      "/crm/meu-dia",
      <V11ModuleRouteGuard moduleKey="seller.home">
        <p>meu dia</p>
      </V11ModuleRouteGuard>,
    );
    expect(screen.getByText("meu dia")).toBeTruthy();
  });
});
