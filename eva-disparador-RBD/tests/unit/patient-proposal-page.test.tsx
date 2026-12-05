// F50-P: página /proposta/:token no portal do paciente e o aceite.
import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { MemoryRouter, Route, Routes } from "react-router-dom";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

const auth = vi.hoisted(() => ({
  value: { session: { state: "anonymous", pinConfigured: false } } as {
    session: { state: string; pinConfigured?: boolean };
  } | null,
}));
const request = vi.hoisted(() => ({ fn: vi.fn() }));
vi.mock("@/hooks/usePatientAuth", () => ({ usePatientAuth: () => auth.value }));
vi.mock("@/lib/patient-auth-client", () => ({
  patientAuthRequest: (...args: unknown[]) => request.fn(...args),
}));

import { PatientProposalPage } from "@/components/patient/PatientProposalPage";
import { PATIENT_TERMS_OF_USE } from "@/lib/patient-terms-of-use";

const TOKEN = "A".repeat(40) + "b_-";
const SHA = "a".repeat(64);
const content = {
  proposalId: "00000000-0000-4000-8000-000000000001",
  firstName: "Maria",
  customerKind: "PERSON",
  planCode: "DUAL",
  planLabel: "Dual",
  lives: 2,
  livesList: [{ role: "Titular", firstName: "Maria" }],
  unitAmountCents: 5990,
  monthlyAmountCents: 5990,
  priceMatches: true,
  billingMode: "PREPAID",
  included: {
    description: "Pronto atendimento por vídeo do cadastro do plano.",
    items: ["Item do banco"],
  },
  rules: {
    items: [
      { key: "first_consultation", text: "A primeira consulta é grátis." },
      { key: "setup_fee", text: "Sem taxa de adesão." },
      { key: "fidelity", text: "Fidelidade de 12 meses. Multa de 30% do período não usado." },
      {
        key: "payment",
        text: "PIX com vencimento no mínimo em D+1, ou cartão pela fatura do Asaas.",
      },
    ],
  },
  validUntil: "2026-11-05",
  attendedBy: { kind: "SELLER", firstName: "Carla" },
  billingAccount: { legalName: "MOBIMEDICAL LTDA", cnpj: "67.043.320/0001-08" },
  holderCpfMasked: "***.982.***-25",
  company: null,
  termsVersionId: "portal-paciente-termos-v3",
  termsPath: "/termos",
  privacyPath: "/privacidade",
};

function mockView(view: Record<string, unknown>, status = 200) {
  const fetchMock = vi.fn(async () => Response.json(view, { status }));
  vi.stubGlobal("fetch", fetchMock);
  return fetchMock;
}

function renderPage() {
  return render(
    <MemoryRouter initialEntries={[`/proposta/${TOKEN}`]}>
      <Routes>
        <Route path="/proposta/:token" element={<PatientProposalPage />} />
        <Route path="/login" element={<p>Tela de login</p>} />
      </Routes>
    </MemoryRouter>,
  );
}

beforeEach(() => {
  auth.value = { session: { state: "anonymous", pinConfigured: false } };
  request.fn.mockReset();
  window.sessionStorage.clear();
});
afterEach(() => {
  cleanup();
  vi.unstubAllGlobals();
});

describe("PatientProposalPage", () => {
  it("mostra a proposta completa vinda do servidor, sem CPF aberto", async () => {
    const fetchMock = mockView({
      state: "OPEN",
      content,
      contentSha256: SHA,
      supportWhatsapp: "5511988887777",
    });
    renderPage();
    expect(screen.getByRole("status")).toHaveTextContent("Carregando sua proposta");
    expect(await screen.findByRole("heading", { name: "Proposta para Maria" })).toBeInTheDocument();
    expect(fetchMock).toHaveBeenCalledWith(
      "/api/patient-public/proposal",
      expect.objectContaining({
        method: "POST",
        body: JSON.stringify({ token: TOKEN }),
        credentials: "omit",
      }),
    );
    expect(screen.getByText(/Plano Dual · 2 vidas/)).toBeInTheDocument();
    expect(screen.getByLabelText("Valor mensal")).toHaveTextContent("R$ 59,90");
    expect(screen.getByText("Item do banco")).toBeInTheDocument();
    expect(screen.getByText(/Fidelidade de 12 meses/)).toBeInTheDocument();
    expect(screen.getByText(/Sem taxa de adesão/)).toBeInTheDocument();
    expect(screen.getByText(/D\+1/)).toBeInTheDocument();
    expect(screen.getByText("05/11/2026")).toBeInTheDocument();
    expect(screen.getByText("Carla")).toBeInTheDocument();
    expect(screen.getByText(/67\.043\.320\/0001-08/)).toBeInTheDocument();
    expect(screen.getByText(/\*\*\*\.982\.\*\*\*-25/)).toBeInTheDocument();
    expect(screen.getByText(/1 vida a cadastrar/)).toBeInTheDocument();
    const doubt = screen.getByRole("link", { name: /Tenho dúvidas/ });
    expect(doubt.getAttribute("href")).toContain("https://wa.me/5511988887777");
    expect(screen.getAllByRole("link", { name: "Termos de Uso" }).length).toBeGreaterThan(0);
  });

  it("exige o checkbox e, sem login, leva ao login do portal guardando a proposta", async () => {
    mockView({ state: "OPEN", content, contentSha256: SHA });
    renderPage();
    const button = await screen.findByRole("button", { name: "Aceitar e pagar" });
    expect(button).toBeDisabled();
    fireEvent.click(screen.getByRole("checkbox"));
    expect(button).toBeEnabled();
    fireEvent.click(button);
    expect(await screen.findByText("Tela de login")).toBeInTheDocument();
    expect(window.sessionStorage.getItem("mobimedical-proposal-pending")).toBe(TOKEN);
    expect(request.fn).not.toHaveBeenCalled();
  });

  it("logado, grava o aceite com o hash do conteúdo exibido e manda para o pagamento", async () => {
    auth.value = { session: { state: "authenticated", pinConfigured: true } };
    mockView({ state: "OPEN", content, contentSha256: SHA });
    request.fn.mockResolvedValue({ accepted: true, next: "PAY" });
    renderPage();
    fireEvent.click(await screen.findByRole("checkbox"));
    fireEvent.click(screen.getByRole("button", { name: "Aceitar e pagar" }));
    await waitFor(() =>
      expect(request.fn).toHaveBeenCalledWith("/proposal/accept", {
        token: TOKEN,
        contentSha256: SHA,
        termsVersionId: PATIENT_TERMS_OF_USE.versionId,
        accepted: true,
      }),
    );
    expect(await screen.findByRole("heading", { name: "Proposta aceita" })).toBeInTheDocument();
    expect(screen.getByRole("link", { name: "Ir para o pagamento" })).toHaveAttribute(
      "href",
      "/cliente/saude",
    );
  });

  it("aceite recusado mostra o motivo em português", async () => {
    auth.value = { session: { state: "authenticated", pinConfigured: true } };
    mockView({ state: "OPEN", content, contentSha256: SHA });
    request.fn.mockRejectedValue(new Error("sales_proposal_content_changed"));
    renderPage();
    fireEvent.click(await screen.findByRole("checkbox"));
    fireEvent.click(screen.getByRole("button", { name: "Aceitar e pagar" }));
    expect(await screen.findByRole("alert")).toHaveTextContent("A proposta mudou");
  });

  it("proposta aceita ou vencida mostra o estado, sem botão de aceite", async () => {
    mockView({ state: "EXPIRED", content, contentSha256: SHA });
    renderPage();
    expect(await screen.findByRole("heading", { name: "Proposta vencida" })).toBeInTheDocument();
    expect(screen.queryByRole("button", { name: "Aceitar e pagar" })).toBeNull();
    cleanup();
    mockView({ state: "ACCEPTED", content, contentSha256: SHA });
    renderPage();
    expect(await screen.findByRole("heading", { name: "Proposta aceita" })).toBeInTheDocument();
    expect(screen.queryByRole("checkbox")).toBeNull();
  });

  it("proposta atualizada aponta para a nova", async () => {
    const next = "B".repeat(43);
    mockView({ state: "SUPERSEDED", nextToken: next, content, contentSha256: SHA });
    renderPage();
    expect(await screen.findByRole("link", { name: "Ver a proposta atualizada" })).toHaveAttribute(
      "href",
      `/proposta/${next}`,
    );
  });

  it("token desconhecido não revela nada", async () => {
    mockView({ state: "NOT_FOUND" }, 404);
    renderPage();
    expect(
      await screen.findByRole("heading", { name: "Proposta não encontrada" }),
    ).toBeInTheDocument();
  });
});
