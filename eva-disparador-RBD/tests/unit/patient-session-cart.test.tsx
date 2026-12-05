// @vitest-environment jsdom
import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import PatientSessionCart from "@/components/patient/PatientSessionCart";

const hooks = vi.hoisted(() => ({
  context: vi.fn(),
  buy: vi.fn(),
  times: vi.fn(),
}));

vi.mock("@/lib/patient-session-package-client", () => ({
  usePatientSessionPackageContext: (name?: string) => hooks.context(name),
  usePatientSessionPackageBuy: () => ({ mutateAsync: hooks.buy, isPending: false }),
}));
vi.mock("@/lib/eva/clinic-client", () => ({
  usePrefetchClinicTimes: () => undefined,
  fetchClinicAvailableTimes: hooks.times,
  useClinicCatalog: (_scope: unknown, action: string) => ({
    data:
      action === "business_days"
        ? ["2026-11-10", "2026-11-17"]
        : action === "available_times"
          ? ["10:00", "11:00"]
          : [],
    isFetching: false,
    isSuccess: true,
  }),
}));

const scope = { empresaId: "e", productId: "p", beneficiaryClientId: "b1" };
const specialties = [
  { id: 8, name: "Psicologia" },
  { id: 9, name: "Psiquiatria" },
] as never;
const quote = (unitCents: number) => ({
  data: {
    enabled: true,
    payable: true,
    unitCents,
    subscriber: false,
    matchingCredits: 0,
    options: Array.from({ length: 12 }, (_, index) => ({
      sessions: index + 1,
      totalCents: (index + 1) * unitCents,
    })),
  },
  isFetching: false,
  isError: false,
});

const mount = (onCreated = vi.fn()) =>
  render(
    <PatientSessionCart
      scope={scope}
      beneficiaryClientId="b1"
      specialties={specialties}
      usualDoctorFor={() => ""}
      onCreated={onCreated}
      onBookWithCredit={vi.fn()}
    />,
  );
const pick = (label: string, value: string) =>
  fireEvent.change(screen.getByLabelText(label), { target: { value } });
const pickSlot = (index: number, date: string, time: string) => {
  fireEvent.change(screen.getAllByLabelText("Data")[index], { target: { value: date } });
  fireEvent.change(screen.getAllByLabelText("Horário")[index], { target: { value: time } });
};
const adjust = (name: string) => fireEvent.click(screen.getByRole("button", { name }));

describe("PatientSessionCart", () => {
  beforeEach(() => {
    vi.clearAllMocks();
    hooks.context.mockImplementation((name?: string) =>
      name === "Psiquiatria" ? quote(14990) : name ? quote(4990) : { data: undefined },
    );
    hooks.times.mockResolvedValue(["10:00", "11:00"]);
  });
  afterEach(cleanup);

  it("antes da especialidade não mostra quantidade nem valor", () => {
    mount();
    expect(screen.queryByRole("group", { name: "Quantidade" })).toBeNull();
    expect(screen.queryByText(/Total/)).toBeNull();
  });

  it("+ e - mudam o total vindo do servidor e o número de horários", () => {
    mount();
    pick("Especialidade", "9");
    expect(screen.getByText(/R\$\s149,90/, { selector: "strong" })).toBeInTheDocument();
    adjust("Adicionar uma sessão");
    adjust("Adicionar uma sessão");
    expect(screen.getAllByLabelText("Data")).toHaveLength(3);
    expect(screen.getByText(/R\$\s449,70/, { selector: "strong" })).toBeInTheDocument();
    adjust("Tirar uma sessão");
    expect(screen.getAllByLabelText("Data")).toHaveLength(2);
    expect(screen.getByText(/R\$\s299,80/, { selector: "strong" })).toBeInTheDocument();
  });

  it("não passa de 12 nem de 1", () => {
    mount();
    pick("Especialidade", "8");
    expect(screen.getByRole("button", { name: "Tirar uma sessão" })).toBeDisabled();
    for (let count = 1; count < 12; count += 1) adjust("Adicionar uma sessão");
    expect(screen.getByRole("button", { name: "Adicionar uma sessão" })).toBeDisabled();
  });

  it("só paga com um horário em cada sessão, numa cobrança só", async () => {
    const onCreated = vi.fn();
    hooks.buy.mockResolvedValue({ status: "CREATED", packageId: "p1" });
    mount(onCreated);
    pick("Especialidade", "8");
    adjust("Adicionar uma sessão");
    pickSlot(0, "2026-11-10", "10:00");
    const pay = screen.getByRole("button", { name: /Pagar R\$\s99,80 com PIX/ });
    expect(pay).toBeDisabled();
    pickSlot(1, "2026-11-17", "11:00");
    expect(pay).toBeEnabled();
    fireEvent.click(pay);
    await waitFor(() => expect(onCreated).toHaveBeenCalledOnce());
    expect(hooks.buy).toHaveBeenCalledOnce();
    expect(hooks.buy).toHaveBeenCalledWith({
      sessions: 2,
      totalCents: 9980,
      specialtyName: "Psicologia",
      slots: [
        {
          beneficiaryClientId: "b1",
          specialty: "8",
          date: "2026-11-10",
          time: "10:00",
          doctor: null,
        },
        {
          beneficiaryClientId: "b1",
          specialty: "8",
          date: "2026-11-17",
          time: "11:00",
          doctor: null,
        },
      ],
    });
  });

  it("horário que sumiu antes de pagar: não cobra e pede outro", async () => {
    hooks.times.mockResolvedValue(["11:00"]);
    mount();
    pick("Especialidade", "8");
    pickSlot(0, "2026-11-10", "10:00");
    fireEvent.click(screen.getByRole("button", { name: /Pagar/ }));
    expect(await screen.findByRole("status")).toHaveTextContent("nada foi cobrado");
    expect(hooks.buy).not.toHaveBeenCalled();
    expect(screen.getByLabelText("Horário")).toHaveValue("");
  });

  it("no mesmo dia não oferece duas vezes o mesmo horário", () => {
    mount();
    pick("Especialidade", "8");
    adjust("Adicionar uma sessão");
    pickSlot(0, "2026-11-10", "10:00");
    fireEvent.change(screen.getAllByLabelText("Data")[1], { target: { value: "2026-11-10" } });
    const options = [...screen.getAllByLabelText("Horário")[1].querySelectorAll("option")];
    expect(options.map((item) => item.value)).toEqual(["", "11:00"]);
  });

  it("recusa do banco vira texto claro", async () => {
    hooks.buy.mockRejectedValue(new Error("patient_session_package_quote_changed"));
    mount();
    pick("Especialidade", "8");
    pickSlot(0, "2026-11-10", "10:00");
    fireEvent.click(screen.getByRole("button", { name: /Pagar/ }));
    expect(await screen.findByRole("status")).toHaveTextContent("O valor mudou");
  });
});
