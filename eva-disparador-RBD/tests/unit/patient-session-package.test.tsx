// @vitest-environment jsdom
import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import PatientSessionPackage from "@/components/patient/PatientSessionPackage";

const hooks = vi.hoisted(() => ({
  context: vi.fn(),
  buy: vi.fn(),
  refund: vi.fn(),
  cancel: vi.fn(),
  confirm: vi.fn(),
}));

vi.mock("@/lib/patient-session-package-client", () => ({
  usePatientSessionPackageContext: () => hooks.context(),
  usePatientSessionSlotsConfirm: () => ({ mutateAsync: hooks.confirm, isPending: false }),
  usePatientSessionPackageRefund: () => ({ mutateAsync: hooks.refund, isPending: false }),
  usePatientSessionCancel: () => ({ mutateAsync: hooks.cancel, isPending: false }),
}));
vi.mock("@/components/patient/PatientFinanceSections", () => ({
  PatientSupportLink: () => null,
}));
vi.mock("@/components/patient/PatientPixPayment", () => ({
  PatientPixPayment: () => <p>PIX do pacote</p>,
}));
vi.mock("@/components/patient/PatientSessionCart", () => ({
  default: () => <p>Carrinho</p>,
}));

const base = {
  enabled: true,
  payable: true,
  reason: null,
  unitCents: 4990,
  subscriber: true,
  options: [
    { sessions: 1, totalCents: 4990 },
    { sessions: 4, totalCents: 19960 },
    { sessions: 8, totalCents: 39920 },
    { sessions: 12, totalCents: 59880 },
  ],
  availableCredits: 0,
  matchingCredits: 0,
  pendingSlots: [],
  paymentReview: false,
  reservedCredits: 0,
  packages: [],
  statement: [],
  sessions: [],
  externalEffects: false,
};
const paid = {
  packageId: "p1",
  sessions: 4,
  unitCents: 4990,
  totalCents: 19960,
  status: "PAID",
  expiresAt: "2027-11-03T12:00:00Z",
  availableCredits: 3,
  refundableCredits: 2,
  paymentUrl: null,
  own: true,
  specialtyName: "Psiquiatria",
  slots: [],
};

describe("PatientSessionPackage", () => {
  beforeEach(() => vi.clearAllMocks());
  afterEach(cleanup);

  it("flag desligada: não mostra nada", () => {
    hooks.context.mockReturnValue({ data: { enabled: false, externalEffects: false } });
    const { container } = render(<PatientSessionPackage onBookNext={vi.fn()} />);
    expect(container.innerHTML).toBe("");
  });

  it("compra liberada: mostra o carrinho", () => {
    hooks.context.mockReturnValue({ data: base });
    render(<PatientSessionPackage onBookNext={vi.fn()} />);
    expect(screen.getByText("Carrinho")).toBeInTheDocument();
  });

  it("PIX aberto: mostra os horários e não abre outro carrinho", () => {
    hooks.context.mockReturnValue({
      data: {
        ...base,
        packages: [
          {
            ...paid,
            status: "AWAITING_PAYMENT",
            slots: [{ date: "2026-11-10", time: "10:00" }],
          },
        ],
      },
    });
    render(<PatientSessionPackage onBookNext={vi.fn()} />);
    expect(screen.getByText("10/11/2026 às 10:00")).toBeInTheDocument();
    expect(screen.queryByText("Carrinho")).toBeNull();
  });

  it("pago: confirma os horários sozinho, uma vez, e não oferece reembolso nem marcar", async () => {
    hooks.confirm.mockResolvedValue({ confirmed: 1, lost: 1, waiting: 0 });
    hooks.context.mockReturnValue({
      data: {
        ...base,
        availableCredits: 2,
        packages: [paid],
        pendingSlots: [
          { slotId: "s1", date: "2026-11-10", time: "10:00" },
          { slotId: "s2", date: "2026-11-17", time: "10:00" },
        ],
      },
    });
    const view = render(<PatientSessionPackage onBookNext={vi.fn()} />);
    expect(await screen.findByRole("status")).toHaveTextContent("o crédito fica no saldo");
    view.rerender(<PatientSessionPackage onBookNext={vi.fn()} />);
    expect(hooks.confirm).toHaveBeenCalledOnce();
    expect(hooks.confirm).toHaveBeenCalledWith(["s1", "s2"]);
    expect(screen.queryByRole("button", { name: /reembolso/ })).toBeNull();
    expect(screen.queryByRole("button", { name: "Marcar próxima sessão" })).toBeNull();
  });

  it("pagamento em revisão: avisa que não gerou crédito", () => {
    hooks.context.mockReturnValue({ data: { ...base, paymentReview: true } });
    render(<PatientSessionPackage onBookNext={vi.fn()} />);
    expect(screen.getByText(/nenhum crédito foi gerado/)).toBeInTheDocument();
  });

  it("com saldo: mostra o saldo e marca a próxima sessão", () => {
    const onBookNext = vi.fn();
    hooks.context.mockReturnValue({
      data: { ...base, availableCredits: 3, packages: [paid] },
    });
    render(<PatientSessionPackage onBookNext={onBookNext} />);
    expect(screen.getByText("3 sessões")).toBeInTheDocument();
    fireEvent.click(screen.getByRole("button", { name: "Marcar próxima sessão" }));
    expect(onBookNext).toHaveBeenCalledWith("Psiquiatria");
  });

  it("sem saldo: não oferece marcar sessão", () => {
    hooks.context.mockReturnValue({ data: base });
    render(<PatientSessionPackage onBookNext={vi.fn()} />);
    expect(screen.queryByRole("button", { name: "Marcar próxima sessão" })).toBeNull();
  });

  it("menos de 24 h: não oferece cancelar", () => {
    hooks.context.mockReturnValue({
      data: {
        ...base,
        sessions: [{ requestId: "r1", scheduledAt: "2026-11-04T12:00:00Z", cancelable: false }],
      },
    });
    render(<PatientSessionPackage onBookNext={vi.fn()} />);
    expect(screen.queryByRole("button", { name: /Cancelar/ })).toBeNull();
    expect(screen.getByText(/o crédito é consumido/)).toBeInTheDocument();
  });

  it("com 24 h: cancelar avisa que o crédito já voltou", async () => {
    hooks.context.mockReturnValue({
      data: {
        ...base,
        sessions: [{ requestId: "r1", scheduledAt: "2026-11-10T12:00:00Z", cancelable: true }],
      },
    });
    hooks.cancel.mockResolvedValue({ cancelled: true, creditRestored: true });
    render(<PatientSessionPackage onBookNext={vi.fn()} />);
    fireEvent.click(screen.getByRole("button", { name: "Cancelar para remarcar" }));
    expect(hooks.cancel).toHaveBeenCalledWith("r1");
    expect(await screen.findByRole("status")).toHaveTextContent("já voltou para o seu saldo");
  });

  it("reembolso: confirma antes e pede só o crédito comprado", async () => {
    hooks.context.mockReturnValue({
      data: { ...base, availableCredits: 3, packages: [paid] },
    });
    hooks.refund.mockResolvedValue({ refunded: true, refundCents: 9980 });
    render(<PatientSessionPackage onBookNext={vi.fn()} />);
    fireEvent.click(screen.getByRole("button", { name: "Pedir reembolso do que não agendei" }));
    expect(hooks.refund).not.toHaveBeenCalled();
    fireEvent.click(screen.getByRole("button", { name: "Confirmar reembolso" }));
    expect(hooks.refund).toHaveBeenCalledWith({ packageId: "p1", quantity: 2 });
    expect(await screen.findByRole("status")).toHaveTextContent("A equipe faz o estorno");
  });

  it("só crédito restaurado: não oferece reembolso", () => {
    hooks.context.mockReturnValue({
      data: {
        ...base,
        availableCredits: 1,
        packages: [{ ...paid, availableCredits: 1, refundableCredits: 0 }],
      },
    });
    render(<PatientSessionPackage onBookNext={vi.fn()} />);
    expect(screen.queryByRole("button", { name: /reembolso/ })).toBeNull();
  });

  it("flag desligada depois da compra: mostra o saldo, sem comprar", () => {
    hooks.context.mockReturnValue({
      data: { ...base, payable: false, reason: "DISABLED", availableCredits: 3, packages: [paid] },
    });
    render(<PatientSessionPackage onBookNext={vi.fn()} />);
    expect(screen.getByText("3 sessões")).toBeInTheDocument();
    expect(screen.queryByText("Carrinho")).toBeNull();
  });

  it("pacote de dependente: não oferece reembolso", () => {
    hooks.context.mockReturnValue({
      data: { ...base, availableCredits: 3, packages: [{ ...paid, own: false }] },
    });
    render(<PatientSessionPackage onBookNext={vi.fn()} />);
    expect(screen.queryByRole("button", { name: /reembolso/ })).toBeNull();
  });
});
