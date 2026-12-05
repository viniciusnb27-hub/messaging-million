import { cleanup, render, screen } from "@testing-library/react";
import { MemoryRouter, Route, Routes } from "react-router-dom";
import { afterEach, describe, expect, it, vi } from "vitest";
import { FinanceWorkspaceShell } from "@/components/eva/FinanceWorkspaceShell";
import {
  destinoDaFranquia,
  ehSomenteFranquia,
  filtrarNavParaFranquia,
  rotaYattaBloqueadaParaFranquia,
  rotuloPapelFranquia,
  type FranquiaAcesso,
} from "@/lib/eva/franquia-acesso";

const { useEvaV11Runtime, useFranquiaAcesso } = vi.hoisted(() => ({
  useEvaV11Runtime: vi.fn(),
  useFranquiaAcesso: vi.fn(),
}));
vi.mock("@/hooks/useEvaV11Runtime", () => ({ useEvaV11Runtime }));
vi.mock("@/hooks/useFranquiaAcesso", () => ({ useFranquiaAcesso }));

const vendedorFranquia: FranquiaAcesso = {
  vinculado: true,
  unidades: [{ businessUnitId: "u1", nome: "Franquia A", papel: "vendedor" }],
  businessUnitId: "u1",
  papel: "vendedor",
  clevel: false,
  somenteFranquia: true,
  ocultarRotas: ["/financeiro", "/operacao", "/pessoas", "/produtos", "/trabalho", "/agents"],
  menuFranquia: ["/crm/meu-dia", "/inbox", "/crm/clientes", "/crm/vendas", "/academy"],
};

const nav = [
  { href: "/financeiro", title: "Financeiro" },
  { href: "/crm/clientes", title: "Clientes" },
  { href: "/operacao", title: "Operação" },
  { href: "/franquia", title: "Minha Unidade" },
];

describe("franquia-acesso (helper)", () => {
  it("gestor de franquia sem papel da Yatta é só de franquia, mesmo sem a RPC", () => {
    expect(ehSomenteFranquia(["franchise_manager", "supervisor", "seller"], null)).toBe(true);
    expect(rotaYattaBloqueadaParaFranquia("/financeiro/gestao", ["franchise_manager"], null)).toBe(
      true,
    );
    expect(destinoDaFranquia(["franchise_manager"], null)).toBe("/franquia");
  });

  it("Diretoria, admin e o dono nunca perdem o Financeiro", () => {
    expect(ehSomenteFranquia(["franchise_manager", "c_level"], null)).toBe(false);
    expect(ehSomenteFranquia(["admin"], vendedorFranquia)).toBe(false);
    expect(ehSomenteFranquia(["franchise_manager"], null, true)).toBe(false);
    expect(ehSomenteFranquia(["seller"], { ...vendedorFranquia, clevel: true })).toBe(false);
  });

  it("vendedor da Yatta (sem vínculo de franquia) continua com o Financeiro", () => {
    expect(rotaYattaBloqueadaParaFranquia("/financeiro", ["seller"], null)).toBe(false);
    expect(
      rotaYattaBloqueadaParaFranquia("/financeiro", ["seller"], {
        ...vendedorFranquia,
        vinculado: false,
        somenteFranquia: false,
        ocultarRotas: [],
      }),
    ).toBe(false);
  });

  it("vendedor de franquia perde as áreas da Yatta do menu e vai para Minhas vendas", () => {
    expect(filtrarNavParaFranquia(nav, ["seller"], vendedorFranquia).map((i) => i.href)).toEqual([
      "/crm/clientes",
      "/franquia",
    ]);
    expect(destinoDaFranquia(["seller"], vendedorFranquia)).toBe("/crm/vendas");
    expect(rotaYattaBloqueadaParaFranquia("/financeiros", ["seller"], vendedorFranquia)).toBe(
      false,
    );
    expect(rotuloPapelFranquia("supervisor")).toBe("Supervisor");
  });
});

describe("FinanceWorkspaceShell para quem é só de franquia", () => {
  afterEach(() => cleanup());

  function renderAt(path: string) {
    return render(
      <MemoryRouter initialEntries={[path]}>
        <Routes>
          <Route
            path="/financeiro/*"
            element={
              <FinanceWorkspaceShell>
                <div>Conteúdo financeiro</div>
              </FinanceWorkspaceShell>
            }
          />
          <Route path="/crm/vendas" element={<div>Minhas vendas</div>} />
          <Route path="/franquia" element={<div>Minha unidade</div>} />
        </Routes>
      </MemoryRouter>,
    );
  }

  it("manda o vendedor de franquia para Minhas vendas", () => {
    useEvaV11Runtime.mockReturnValue({
      data: { roles: ["seller"], capabilities: [], featureFlags: {} },
    });
    useFranquiaAcesso.mockReturnValue({ acesso: vendedorFranquia, loading: false });
    renderAt("/financeiro/pessoas");
    expect(screen.getByText("Minhas vendas")).toBeInTheDocument();
    expect(screen.queryByText("Conteúdo financeiro")).not.toBeInTheDocument();
  });

  it("manda o gestor de franquia para a unidade, mesmo sem resposta da RPC", () => {
    useEvaV11Runtime.mockReturnValue({
      data: { roles: ["franchise_manager"], capabilities: [], featureFlags: {} },
    });
    useFranquiaAcesso.mockReturnValue({ acesso: null, loading: false });
    renderAt("/financeiro");
    expect(screen.getByText("Minha unidade")).toBeInTheDocument();
  });

  it("deixa a Diretoria no Financeiro", () => {
    useEvaV11Runtime.mockReturnValue({
      data: { roles: ["c_level"], capabilities: [], featureFlags: {} },
    });
    useFranquiaAcesso.mockReturnValue({ acesso: null, loading: false });
    renderAt("/financeiro/gestao");
    expect(screen.getByText("Conteúdo financeiro")).toBeInTheDocument();
  });
});
