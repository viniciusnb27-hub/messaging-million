import { cleanup, render, screen } from "@testing-library/react";
import { MemoryRouter, Route, Routes } from "react-router-dom";
import { afterEach, describe, expect, it, vi } from "vitest";
import {
  CLINICA_GESTAO_TABS,
  ClinicaGestaoShell,
  ClinicaPendenciesRoute,
} from "@/components/eva/clinica-gestao/Shell";
import { ClinicaFlagRoute } from "@/components/eva/clinica-gestao/ClinicaFlagRoute";
import { FLAG_CLINIC_BACKOFFICE } from "@/lib/eva/clinic-backoffice";
import { getEvaV11Module } from "@/lib/eva/v11/modules";

const state = vi.hoisted(() => ({ flags: {} as Record<string, boolean>, loading: false }));

vi.mock("@/hooks/useEvaV11Runtime", () => ({
  useEvaV11Runtime: () => ({
    isLoading: state.loading,
    data: { empresaId: "e1", roles: ["c_level"], featureFlags: state.flags },
  }),
}));

afterEach(() => {
  cleanup();
  state.flags = {};
  state.loading = false;
});

describe("casca da Gestão da Clínica", () => {
  it("mostra as seis abas, com link para cada rota", () => {
    render(
      <MemoryRouter initialEntries={["/clinica"]}>
        <ClinicaGestaoShell>
          <p>conteúdo</p>
        </ClinicaGestaoShell>
      </MemoryRouter>,
    );
    expect(CLINICA_GESTAO_TABS.map((tab) => tab.label)).toEqual([
      "Visão geral",
      "Pendências",
      "Pacientes",
      "Consultas",
      "Integração LSX",
      "Ajustes",
    ]);
    const nav = screen.getByRole("navigation", { name: "Gestão da Clínica" });
    expect(nav.querySelectorAll("a")).toHaveLength(6);
    expect(screen.getByRole("link", { name: "Pacientes" }).getAttribute("href")).toBe(
      "/clinica/pacientes",
    );
    expect(screen.getByRole("link", { name: "Visão geral" }).getAttribute("aria-current")).toBe(
      "page",
    );
    expect(screen.getByRole("link", { name: "Ajustes" }).getAttribute("aria-current")).toBeNull();
  });

  it("marca a aba da rota aberta", async () => {
    render(
      <MemoryRouter initialEntries={["/clinica/pendencias"]}>
        <Routes>
          <Route path="/clinica/pendencias" element={<ClinicaPendenciesRoute />} />
        </Routes>
      </MemoryRouter>,
    );
    expect(screen.getByRole("link", { name: "Pendências" }).getAttribute("aria-current")).toBe(
      "page",
    );
    expect(
      screen.getByRole("link", { name: "Visão geral" }).getAttribute("aria-current"),
    ).toBeNull();
  });

  it("registra o módulo só para a Diretoria", () => {
    const module = getEvaV11Module("clinic.admin");
    expect(module?.path).toBe("/clinica");
    expect(module?.roles).toEqual(["c_level"]);
  });

  describe("flag eva.clinic_backoffice", () => {
    const tree = (path: string) => (
      <MemoryRouter initialEntries={[path]}>
        <Routes>
          <Route
            path="/clinica"
            element={<ClinicaFlagRoute legacy={<p>tela de hoje</p>} casca={<p>casca</p>} />}
          />
          <Route
            path="/clinica/pacientes"
            element={<ClinicaFlagRoute legacy={<p>redirecionou</p>} casca={<p>aba pacientes</p>} />}
          />
        </Routes>
      </MemoryRouter>
    );

    it("desligada: a página de hoje, sem casca", () => {
      render(tree("/clinica"));
      expect(screen.getByText("tela de hoje")).toBeTruthy();
      expect(screen.queryByText("casca")).toBeNull();
    });

    it("ligada: a casca", () => {
      state.flags = { [FLAG_CLINIC_BACKOFFICE]: true };
      render(tree("/clinica"));
      expect(screen.getByText("casca")).toBeTruthy();
      expect(screen.queryByText("tela de hoje")).toBeNull();
    });

    it("desligada: a rota filha cai no ramo de redirecionamento; ligada, abre a aba", () => {
      render(tree("/clinica/pacientes"));
      expect(screen.getByText("redirecionou")).toBeTruthy();
      cleanup();
      state.flags = { [FLAG_CLINIC_BACKOFFICE]: true };
      render(tree("/clinica/pacientes"));
      expect(screen.getByText("aba pacientes")).toBeTruthy();
    });

    it("carregando: não decide antes de saber a flag", () => {
      state.loading = true;
      render(tree("/clinica"));
      expect(screen.queryByText("tela de hoje")).toBeNull();
      expect(screen.queryByText("casca")).toBeNull();
    });
  });
});
