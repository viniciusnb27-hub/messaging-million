/**
 * Matriz de entrada, portal do paciente: cada tipo de paciente vê a tela certa.
 * Renderiza a ClientHealthPortalPage real com o estado que o servidor devolve
 * para cada tipo (a regra de status vive em eva_client_status; o pgTAP
 * matriz_entrada_portal_tipos prova a derivação no banco).
 * IDs [PAC-3x] para a tabela caso -> resultado.
 */
import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { MemoryRouter } from "react-router-dom";
import { afterEach, describe, expect, it, vi } from "vitest";

type Financeiro = {
  status: string;
  canConsultPaid: boolean;
  coverageUntil?: string | null;
  role?: "holder" | "dependent";
};
const cenario = vi.hoisted(() => ({
  financeiro: null as null | Record<string, unknown>,
  dependente: false,
  degustacaoDisponivel: false,
  degustacaoElegivel: null as null | { eligible: boolean; trialAvailable: boolean },
  pagamentos: null as unknown,
  sessao: "INACTIVE",
  semPlano: false,
}));

vi.mock("@/hooks/usePatientAuth", () => ({
  usePatientCompatibleAuth: () => ({ user: { id: "paciente" }, signOut: vi.fn() }),
}));
vi.mock("@/lib/patient-auth-client", () => ({ isPatientBffEnabled: () => true }));
vi.mock("@/components/patient/PatientPlansPanel", () => ({ default: () => null }));
vi.mock("@/lib/patient-plan-client", async (importOriginal) => ({
  ...(await importOriginal<typeof import("@/lib/patient-plan-client")>()),
  usePatientPlanContext: () => ({
    data: {
      identityRequired: false,
      dependent: cenario.dependente,
      financial: cenario.semPlano
        ? { status: "PENDENTE", canConsultPaid: false }
        : cenario.financeiro,
      pendingContracts: [],
    },
    isLoading: false,
    error: null,
  }),
}));
vi.mock("@/lib/eva/clinic-client", async (importOriginal) => ({
  ...(await importOriginal<typeof import("@/lib/eva/clinic-client")>()),
  useClientHealthPortal: () => ({
    data: {
      readiness: {
        identityPresent: true,
        providerVerified: true,
        paidBenefitRecorded: false,
        trialAvailable: cenario.degustacaoDisponivel,
        canRequest: true,
        sessionStatus: cenario.sessao,
      },
      snapshot: {
        snapshotClass: "EVA_CLIENT_HEALTH",
        empresaId: "empresa",
        productId: "produto",
        beneficiaryClientId: "cliente",
        accessRole: cenario.dependente ? "DEPENDENT" : "HOLDER",
        canViewPayments: !cenario.dependente,
        appointmentRequests: [],
      },
      product: { code: "MOBIMEDICAL" },
    },
    isLoading: false,
    isFetching: false,
    error: null,
    refetch: vi.fn(),
  }),
  useClientPaymentPortal: () => ({
    data: cenario.pagamentos,
    error: null,
    isLoading: false,
    isFetching: false,
    refetch: vi.fn(),
  }),
  useClientAppointmentRequest: () => ({ mutate: vi.fn(), isPending: false, reset: vi.fn() }),
  useClinicPatientTrialEligibility: () => ({
    data: cenario.degustacaoElegivel ?? { eligible: false, trialAvailable: false },
    refetch: vi.fn(),
  }),
  useClinicPatientTrial: () => ({ mutate: vi.fn(), isPending: false, error: null }),
  useClinicPatientPaidPreparation: () => ({ mutate: vi.fn(), isPending: false, error: null }),
  useClinicEmergencySession: () => ({
    mutate: vi.fn(),
    isPending: false,
    reset: vi.fn(),
    data: null,
    error: null,
  }),
  useClinicCatalog: () => ({ data: [], error: null, isFetching: false }),
}));

import ClientHealthPortalPage from "@/pages/ClientHealthPortalPage";

const futuro = "2099-12-31T00:00:00.000Z";
const pago: Financeiro = {
  status: "PAGANTE",
  canConsultPaid: true,
  coverageUntil: futuro,
  role: "holder",
};

function abrirPortal() {
  return render(
    <MemoryRouter>
      <QueryClientProvider
        client={new QueryClient({ defaultOptions: { queries: { retry: false } } })}
      >
        <ClientHealthPortalPage />
      </QueryClientProvider>
    </MemoryRouter>,
  );
}
const botaoConsulta = () => screen.queryByTestId("patient-emergency-start");

afterEach(() => {
  cleanup();
  window.localStorage.clear();
  Object.assign(cenario, {
    financeiro: null,
    dependente: false,
    degustacaoDisponivel: false,
    degustacaoElegivel: null,
    pagamentos: null,
    sessao: "INACTIVE",
    semPlano: false,
  });
});

describe("[PAC-3x] Cada tipo de paciente vê a tela certa", () => {
  it("[PAC-30] Titular pagante: consulta disponível no plano, sem oferta de plano", () => {
    cenario.financeiro = pago;
    abrirPortal();
    expect(screen.getByText("Pronto atendimento disponível no plano")).toBeTruthy();
    expect(botaoConsulta()).toBeTruthy();
    expect(screen.queryByText("Contrate um plano para usar")).toBeNull();
    expect(screen.queryByText("Pagamento do plano em atraso")).toBeNull();
    expect(screen.getByRole("button", { name: /Financeiro/ })).toBeTruthy();
  });

  it("[PAC-31] Dependente com titular em dia: usa o plano do titular e não vê o Financeiro", () => {
    cenario.dependente = true;
    cenario.financeiro = { ...pago, role: "dependent" };
    abrirPortal();
    expect(screen.getByText("Plano de dependente")).toBeTruthy();
    expect(screen.getByText("Pronto atendimento disponível no plano")).toBeTruthy();
    expect(botaoConsulta()).toBeTruthy();
    expect(screen.queryByRole("button", { name: /Financeiro/ })).toBeNull();
    expect(screen.queryByText("Escolher um plano")).toBeNull();
  });

  it("[PAC-31b] Dependente com titular em atraso: sem consulta e manda falar com o titular", () => {
    cenario.dependente = true;
    cenario.financeiro = { status: "ATRASADO", canConsultPaid: false, role: "dependent" };
    abrirPortal();
    expect(screen.getByText("Plano do titular sem cobertura agora")).toBeTruthy();
    expect(botaoConsulta()).toBeNull();
    expect(screen.queryByRole("button", { name: /Financeiro/ })).toBeNull();
    expect(screen.queryByText("Escolher um plano")).toBeNull();
  });

  it("[PAC-32] Cortesia: consulta disponível como o plano pago, sem cobrança em tela", () => {
    cenario.financeiro = { ...pago, billingMode: "COURTESY" } as Financeiro;
    abrirPortal();
    expect(screen.getByText("Pronto atendimento disponível no plano")).toBeTruthy();
    expect(botaoConsulta()).toBeTruthy();
    expect(screen.queryByText("Pagamento do plano em atraso")).toBeNull();
    expect(screen.queryByText("Contrate um plano para usar")).toBeNull();
  });

  it("[PAC-33] Degustação: uma consulta grátis, sem pedir plano", () => {
    cenario.semPlano = true;
    cenario.degustacaoDisponivel = true;
    abrirPortal();
    expect(screen.getByText("Uma consulta gratuita")).toBeTruthy();
    expect(botaoConsulta()).toBeTruthy();
    expect(screen.queryByText("Contrate um plano para usar")).toBeNull();
  });

  it("[PAC-34] Inadimplente: sem consulta, aviso de atraso e atalho para o Financeiro", () => {
    cenario.financeiro = { status: "ATRASADO", canConsultPaid: false, role: "holder" };
    abrirPortal();
    expect(screen.getByText("Pagamento do plano em atraso")).toBeTruthy();
    expect(screen.getByRole("button", { name: "Abrir Financeiro" })).toBeTruthy();
    expect(botaoConsulta()).toBeNull();
    expect(screen.queryByText("Pronto atendimento disponível no plano")).toBeNull();
  });

  it("[PAC-34b] Inadimplente abre o Financeiro e encontra o PIX da parcela em aberto", () => {
    cenario.financeiro = { status: "ATRASADO", canConsultPaid: false, role: "holder" };
    cenario.pagamentos = {
      snapshotClass: "EVA_CLIENT_PAYMENTS",
      empresaId: "empresa",
      productId: "produto",
      open: [
        {
          installmentNumber: 1,
          dueDate: "2026-10-01",
          amountCents: 3990,
          status: "overdue",
          paymentUrl: "https://www.asaas.com/i/sintetico",
          reusedExistingCharge: false,
        },
      ],
      paid: [],
      externalEffects: false,
      generatedAt: "2026-10-25T12:00:00.000Z",
    };
    abrirPortal();
    fireEvent.click(screen.getByRole("button", { name: "Abrir Financeiro" }));
    expect(screen.getByRole("heading", { name: "Meu plano" })).toBeTruthy();
    expect(screen.getByRole("link", { name: "Pagar parcela 1 com PIX" })).toHaveAttribute(
      "href",
      "https://www.asaas.com/i/sintetico",
    );
  });

  it("[PAC-35] Suspenso (portal enxerga como atrasado): mesma tela de atraso, sem consulta", () => {
    // O banco entrega ATRASADO ao portal; SUSPENSO é o mesmo atraso depois da carência.
    cenario.financeiro = { status: "ATRASADO", canConsultPaid: false, role: "holder" };
    abrirPortal();
    expect(screen.getByText("Pagamento do plano em atraso")).toBeTruthy();
    expect(botaoConsulta()).toBeNull();
  });

  it("[PAC-36] Cancelado: sem consulta e oferta para contratar de novo", () => {
    cenario.financeiro = { status: "CANCELADO", canConsultPaid: false, role: "holder" };
    abrirPortal();
    expect(screen.getByText("Contrate um plano para usar")).toBeTruthy();
    expect(screen.getByRole("button", { name: "Escolher um plano" })).toBeTruthy();
    expect(botaoConsulta()).toBeNull();
    expect(screen.queryByText("Pronto atendimento disponível no plano")).toBeNull();
  });

  it("[PAC-37] Oportunidade (cortesia ou degustação acabou): sem consulta, oferta de plano", () => {
    cenario.semPlano = true;
    cenario.degustacaoElegivel = { eligible: false, trialAvailable: false };
    abrirPortal();
    expect(screen.getByText("Contrate um plano para usar")).toBeTruthy();
    expect(screen.getByRole("button", { name: "Escolher um plano" })).toBeTruthy();
    expect(botaoConsulta()).toBeNull();
    expect(screen.queryByText("Uma consulta gratuita")).toBeNull();
  });

  it("[PAC-38] Plano pago com cobertura vencida não libera a consulta", () => {
    cenario.financeiro = { ...pago, coverageUntil: "2020-01-01T00:00:00.000Z" };
    abrirPortal();
    expect(botaoConsulta()).toBeNull();
    expect(screen.queryByText("Pronto atendimento disponível no plano")).toBeNull();
  });
});
