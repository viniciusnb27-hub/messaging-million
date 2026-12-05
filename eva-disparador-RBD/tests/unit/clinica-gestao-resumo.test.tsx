import { MemoryRouter } from "react-router-dom";
import { cleanup, render, screen, within } from "@testing-library/react";
import { afterEach, describe, expect, it, vi } from "vitest";
import { ClinicaGestaoResumo } from "@/components/clinic/ClinicaGestaoResumo";
import { ClinicaGestaoErro, isClinicaGestaoSemAcesso } from "@/lib/eva/clinica-gestao-client";

const m = vi.hoisted(() => ({
  state: {
    isLoading: false,
    isPending: false,
    isError: false,
    error: null as unknown,
    data: null as unknown,
    refetch: vi.fn(),
  },
}));

vi.mock("@/lib/eva/clinica-gestao-client", async (importOriginal) => ({
  ...(await importOriginal<typeof import("@/lib/eva/clinica-gestao-client")>()),
  useClinicaGestaoResumo: () => m.state,
}));

afterEach(() => {
  cleanup();
  m.state.isLoading = false;
  m.state.isPending = false;
  m.state.isError = false;
  m.state.error = null;
  m.state.data = null;
});

const resumo = {
  empresaId: "e1",
  mes: "2026-10-01",
  resultado: {
    vidasAtivas: 120,
    vidasMesAnterior: 100,
    variacaoVidas: 20,
    receitaCentavos: 1_000_000,
    custoPorVidaCentavos: 690,
    custoLsxCentavos: 82_800,
    referenciaLsx: "v1 / DE_0_A_499",
    repasseCentavos: 150_000,
    repasseCongeladoCentavos: 0,
    repasseLinhasSemBase: 2,
    repasseBps: 3000,
    margemCentavos: 767_200,
  },
  funil: { preCadastro: 40, cadastroPortal: 20, consultaGratis: 10, planoPago: 5 },
  porOrigem: [
    {
      origem: "site_mobimedical",
      canal: "organico",
      utmSource: "google",
      site: true,
      preCadastro: 40,
      cadastroPortal: 20,
      consultaGratis: 10,
      planoPago: 5,
    },
  ],
  porUnidade: [
    {
      unidadeId: "u1",
      nome: "Revenda Sul",
      codigo: "SUL",
      vidas: 60,
      receitaCentavos: 500_000,
      leadsRecebidos: 20,
      clientesPagantes: 5,
      conversaoPct: 25,
    },
  ],
  somenteLeitura: true,
  externalEffects: false,
};

describe("ClinicaGestaoResumo", () => {
  it("mostra resultado, funil e franquias com atalhos para o Financeiro", () => {
    m.state.data = resumo;
    render(
      <MemoryRouter>
        <ClinicaGestaoResumo empresaId="e1" />
      </MemoryRouter>,
    );
    expect(screen.getByText("Resultado da MobiMedical")).toBeInTheDocument();
    expect(screen.getByText("Vidas ativas")).toBeInTheDocument();
    expect(screen.getByText("+20 no mês")).toBeInTheDocument();
    expect(screen.getAllByText("Receita do mês").length).toBeGreaterThan(0);
    expect(screen.getByText(/120 vidas/)).toBeInTheDocument();
    expect(screen.getByText(/Repasse das franquias \(30% do lucro\)/)).toBeInTheDocument();
    expect(screen.getByText(/2 pagamento\(s\) ainda sem base/)).toBeInTheDocument();
    // Rótulo igual ao destino real: nada de "Ver no Financeiro" levando às revendas.
    const href = (nome: RegExp) =>
      screen.getAllByRole("link", { name: nome }).map((l) => l.getAttribute("href"));
    expect(href(/Ver no Financeiro/)).toEqual(["/financeiro"]);
    expect(href(/Ver o DRE/)).toEqual(["/financeiro/dre", "/financeiro/dre"]);
    expect(href(/Ver as revendas/)).toEqual([
      "/gestao/equipe?aba=revendas",
      "/gestao/equipe?aba=revendas",
    ]);

    expect(screen.getByText("Funil")).toBeInTheDocument();
    expect(screen.getAllByText("50% da etapa anterior")).toHaveLength(3);
    expect(screen.getAllByText("Revenda Sul").length).toBeGreaterThan(0);
    expect(screen.getAllByText("25%").length).toBeGreaterThan(0);
  });

  it("sem referência LSX não inventa custo nem margem", () => {
    m.state.data = {
      ...resumo,
      resultado: { ...resumo.resultado, custoLsxCentavos: null, margemCentavos: null },
    };
    render(
      <MemoryRouter>
        <ClinicaGestaoResumo empresaId="e1" />
      </MemoryRouter>,
    );
    expect(screen.getAllByText("Sem referência")).toHaveLength(2);
    expect(screen.getByText("Falta aprovar o custo LSX por vida")).toBeInTheDocument();
  });

  it("mostra erro em português e permite tentar de novo", () => {
    m.state.isError = true;
    render(
      <MemoryRouter>
        <ClinicaGestaoResumo empresaId="e1" />
      </MemoryRouter>,
    );
    const alerta = screen.getByRole("alert");
    expect(within(alerta.parentElement as HTMLElement).getByText("Tentar novamente")).toBeTruthy();
    expect(screen.queryByText("Resultado da MobiMedical")).toBeNull();
  });

  it("não mostra nada (nem erro) sem empresa carregada", () => {
    m.state.isPending = true;
    const { container } = render(
      <MemoryRouter>
        <ClinicaGestaoResumo empresaId={null} />
      </MemoryRouter>,
    );
    expect(container).toBeEmptyDOMElement();
  });

  it("não mostra nada (nem erro) para quem não tem acesso gerencial", () => {
    m.state.isError = true;
    m.state.error = new ClinicaGestaoErro("clinica_gestao_sem_acesso", "42501");
    const { container } = render(
      <MemoryRouter>
        <ClinicaGestaoResumo empresaId="e1" />
      </MemoryRouter>,
    );
    expect(container).toBeEmptyDOMElement();
    expect(screen.queryByRole("alert")).toBeNull();
  });

  it("query desabilitada ou pendente (TanStack v5, isLoading=false) mostra carregando", () => {
    m.state.isPending = true;
    m.state.isLoading = false;
    render(
      <MemoryRouter>
        <ClinicaGestaoResumo empresaId="e1" />
      </MemoryRouter>,
    );
    expect(screen.getByRole("status", { name: /Carregando a gestão/ })).toBeInTheDocument();
    expect(screen.queryByRole("alert")).toBeNull();
  });

  it("percentual entre etapas nunca passa de 100%", () => {
    m.state.data = {
      ...resumo,
      funil: { preCadastro: 2, cadastroPortal: 5, consultaGratis: 1, planoPago: 1 },
    };
    render(
      <MemoryRouter>
        <ClinicaGestaoResumo empresaId="e1" />
      </MemoryRouter>,
    );
    expect(screen.getAllByText("100% da etapa anterior").length).toBeGreaterThan(0);
    expect(screen.queryByText(/250%/)).toBeNull();
  });

  it("isClinicaGestaoSemAcesso reconhece o código e a mensagem", () => {
    expect(isClinicaGestaoSemAcesso({ code: "42501" })).toBe(true);
    expect(isClinicaGestaoSemAcesso(new Error("clinica_gestao_sem_acesso"))).toBe(true);
    expect(isClinicaGestaoSemAcesso(new Error("timeout"))).toBe(false);
    expect(isClinicaGestaoSemAcesso(null)).toBe(false);
  });

  it("mostra estado vazio sem franquias", () => {
    m.state.data = { ...resumo, porUnidade: [], porOrigem: [] };
    render(
      <MemoryRouter>
        <ClinicaGestaoResumo empresaId="e1" />
      </MemoryRouter>,
    );
    expect(screen.getByText("Nenhuma franquia ou revenda ativa cadastrada.")).toBeInTheDocument();
  });
});
