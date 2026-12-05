import { cleanup, render, screen } from "@testing-library/react";
import { afterEach, describe, expect, it, vi } from "vitest";
import PatientPaidConsultation from "@/components/patient/PatientPaidConsultation";

// Cortesia paga consulta avulsa (20261115740000): o banco decide `payable`; o card só mostra.
const mocks = vi.hoisted(() => ({ context: vi.fn(), mutateAsync: vi.fn() }));
vi.mock("@/lib/patient-consultation-client", () => ({
  usePatientConsultationContext: () => ({
    data: mocks.context(),
    refetch: vi.fn(),
    isFetching: false,
  }),
  usePatientConsultationPay: () => ({ mutateAsync: mocks.mutateAsync, isPending: false }),
}));
vi.mock("@/lib/eva/clinic-client", () => ({
  usePrefetchClinicTimes: () => undefined,
  recheckClientAppointment: vi.fn(),
}));
vi.mock("@/components/patient/PatientFinanceSections", () => ({
  PatientSupportLink: () => <a href="https://wa.me/0">Falar com a equipe no WhatsApp</a>,
}));
vi.mock("@/components/patient/PatientPixPayment", () => ({
  PatientPixPayment: ({ paymentUrl }: { paymentUrl: string | null }) => (
    <div data-testid="pix">{paymentUrl}</div>
  ),
}));

const quoted = (extra: Record<string, unknown> = {}) => ({
  enabled: true,
  quoted: true,
  specialtyName: "Nutricionista",
  priceRule: "PSICOLOGIA_NUTRICAO",
  label: "Psicologia e Nutrição",
  subscriber: false,
  amountCents: 7500,
  payable: true,
  reason: null,
  courtesy: false,
  requestStatus: "AVAILABILITY_CONFIRMED",
  consultation: null,
  externalEffects: false,
  ...extra,
});

const renderCard = () =>
  render(<PatientPaidConsultation requestId="r1" onChanged={() => undefined} />);

afterEach(() => {
  cleanup();
  vi.clearAllMocks();
});

describe("consulta avulsa da cortesia no portal", () => {
  it("cortesia paga a consulta avulsa pelo preço cheio, sem desconto", () => {
    mocks.context.mockReturnValue(quoted({ courtesy: true }));
    renderCard();
    expect(screen.getByRole("button", { name: /Gerar PIX de R\$\s75,00/ })).toBeTruthy();
    expect(screen.queryByText(/preço de assinante/)).toBeNull();
    expect(screen.queryByText(/preciso ter um plano ativo/)).toBeNull();
  });

  it("cortesia: avisa que só a mensalidade é isenta", () => {
    mocks.context.mockReturnValue(quoted({ courtesy: true }));
    renderCard();
    expect(screen.getByText(/a mensalidade é isenta e a consulta avulsa é cobrada/)).toBeTruthy();
  });

  it("cortesia com PIX gerado mostra o pagamento no card", () => {
    mocks.context.mockReturnValue(
      quoted({
        courtesy: true,
        consultation: {
          consultationId: "k1",
          status: "AWAITING_PAYMENT",
          amountCents: 7500,
          paymentUrl: "https://www.asaas.com/i/abc",
        },
      }),
    );
    renderCard();
    expect(screen.getByTestId("pix").textContent).toBe("https://www.asaas.com/i/abc");
    expect(screen.getByRole("button", { name: "Já paguei" })).toBeTruthy();
  });

  it("cortesia com consulta paga mostra o pagamento confirmado", () => {
    mocks.context.mockReturnValue(
      quoted({
        courtesy: true,
        consultation: {
          consultationId: "k1",
          status: "PAID",
          amountCents: 7500,
          paymentUrl: null,
        },
      }),
    );
    renderCard();
    expect(screen.getByText("Pagamento confirmado.")).toBeTruthy();
    expect(screen.getByRole("button", { name: "Confirmar horário" })).toBeTruthy();
  });

  it("sem plano (ou plano vencido/cancelado) continua bloqueado", () => {
    mocks.context.mockReturnValue(quoted({ payable: false, reason: "REQUIRES_PLAN" }));
    renderCard();
    expect(screen.getByText(/preciso ter um plano ativo/)).toBeTruthy();
    expect(screen.getByText("Falar com a equipe no WhatsApp")).toBeTruthy();
    expect(screen.queryByRole("button", { name: /Gerar PIX/ })).toBeNull();
    expect(screen.queryByText(/mensalidade é isenta/)).toBeNull();
  });

  it("recusa do banco sem CPF no cadastro vira mensagem clara", async () => {
    mocks.context.mockReturnValue(quoted({ courtesy: true }));
    mocks.mutateAsync.mockRejectedValue(new Error("patient_consultation_identity_incomplete"));
    renderCard();
    screen.getByRole("button", { name: /Gerar PIX de R\$\s75,00/ }).click();
    expect(await screen.findByText(/precisamos do seu CPF e nome/)).toBeTruthy();
  });
});
