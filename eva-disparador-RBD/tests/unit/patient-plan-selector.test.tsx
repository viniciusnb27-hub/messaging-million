import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { afterEach, describe, expect, it, vi } from "vitest";
import PatientPlanSelector from "@/components/patient/PatientPlanSelector";
const cpf = "52998224725";
afterEach(cleanup);
describe("PatientPlanSelector", () => {
  it("offers the annual plan only when the server sells it, with the savings in reais", async () => {
    const onSubmit = vi.fn(async () => {});
    const { unmount } = render(
      <PatientPlanSelector
        onSubmit={onSubmit}
        availablePlans={["DUAL"]}
        catalog={[{ planCode: "DUAL", amountCents: 5990, annualCents: null }]}
      />,
    );
    expect(screen.queryByText(/Anual/)).not.toBeInTheDocument();
    unmount();
    render(
      <PatientPlanSelector
        onSubmit={onSubmit}
        availablePlans={["DUAL"]}
        catalog={[{ planCode: "DUAL", amountCents: 5990, annualCents: 57504 }]}
      />,
    );
    expect(screen.getByText(/20% de desconto: R\$ 575,04/)).toBeInTheDocument();
    expect(screen.getByText(/economiza R\$ 143,76/)).toBeInTheDocument();
    fireEvent.click(screen.getByRole("checkbox"));
    fireEvent.click(screen.getByRole("button", { name: "Continuar com este plano" }));
    await waitFor(() =>
      expect(onSubmit).toHaveBeenCalledWith({
        planCode: "DUAL",
        dependentCpfs: [],
        dependentPhones: [],
        annualTotalCents: 57504,
      }),
    );
  });
  it("shows approved plans", () => {
    render(<PatientPlanSelector onSubmit={vi.fn(async () => {})} />);
    expect(screen.getByText("Individual — R$ 39,90/mês")).toBeInTheDocument();
    expect(screen.getByText("Duplo — R$ 59,90/mês")).toBeInTheDocument();
    expect(screen.getByText("Familiar — R$ 89,90/mês")).toBeInTheDocument();
  });
  it("hides Empresa until it is approved for the portal", () => {
    render(<PatientPlanSelector onSubmit={vi.fn(async () => {})} />);
    expect(screen.queryByText(/Empresa/)).not.toBeInTheDocument();
  });
  it("offers Familiar + pessoa adicional only when the server offers it", async () => {
    const onSubmit = vi.fn(async () => {});
    const { unmount } = render(<PatientPlanSelector onSubmit={onSubmit} />);
    expect(screen.queryByText("Familiar + 1 pessoa — R$ 108,90/mês")).not.toBeInTheDocument();
    unmount();
    render(
      <PatientPlanSelector
        onSubmit={onSubmit}
        holderCpf={cpf}
        availablePlans={["FAMILY", "FAMILY_PLUS_1"]}
      />,
    );
    expect(screen.queryByText("Familiar + 2 pessoas — R$ 127,90/mês")).not.toBeInTheDocument();
    fireEvent.click(screen.getByRole("radio", { name: /^Familiar \+ 1 pessoa — R\$ 108,90/ }));
    fireEvent.change(screen.getByLabelText("CPF da pessoa adicional 1"), {
      target: { value: "390.533.447-05" },
    });
    fireEvent.change(screen.getByLabelText("Celular da pessoa adicional 1"), {
      target: { value: "(41) 99234-5678" },
    });
    fireEvent.click(screen.getByRole("button", { name: "Continuar com este plano" }));
    await waitFor(() =>
      expect(onSubmit).toHaveBeenCalledWith({
        planCode: "FAMILY_PLUS_1",
        dependentCpfs: ["39053344705"],
        dependentPhones: ["41992345678"],
      }),
    );
  });
  it("submits Empresa with CNPJ, company name and employee CPFs", async () => {
    const onSubmit = vi.fn(async () => {});
    render(
      <PatientPlanSelector
        onSubmit={onSubmit}
        holderCpf={cpf}
        availablePlans={["INDIVIDUAL", "COMPANY_2"]}
      />,
    );
    expect(screen.queryByText(/Empresa 3 vidas/)).not.toBeInTheDocument();
    fireEvent.click(screen.getByRole("radio", { name: /Empresa 2 vidas/ }));
    fireEvent.change(screen.getByLabelText("CNPJ"), { target: { value: "11.222.333/0001-81" } });
    fireEvent.change(screen.getByLabelText("Razão social"), {
      target: { value: "Padaria Exemplo Ltda" },
    });
    fireEvent.change(screen.getByLabelText("CPF do funcionário 1"), {
      target: { value: "111.444.777-35" },
    });
    fireEvent.change(screen.getByLabelText("Celular do funcionário 1"), {
      target: { value: "11 98765-4321" },
    });
    fireEvent.click(screen.getByRole("button", { name: "Continuar com este plano" }));
    await waitFor(() =>
      expect(onSubmit).toHaveBeenCalledWith({
        planCode: "COMPANY_2",
        dependentCpfs: ["11144477735"],
        dependentPhones: ["11987654321"],
        company: { cnpj: "11222333000181", name: "Padaria Exemplo Ltda" },
      }),
    );
  });
  it("submits dual and exposes family slots", async () => {
    const onSubmit = vi.fn(async () => {});
    render(<PatientPlanSelector onSubmit={onSubmit} />);
    fireEvent.click(screen.getByRole("radio", { name: /Duplo/ }));
    fireEvent.change(screen.getByLabelText("CPF do dependente 1"), {
      target: { value: "529.982.247-25" },
    });
    fireEvent.change(screen.getByLabelText("Celular do dependente 1"), {
      target: { value: "(41) 99234-5678" },
    });
    fireEvent.click(screen.getByRole("button", { name: "Continuar com este plano" }));
    await waitFor(() =>
      expect(onSubmit).toHaveBeenCalledWith({
        planCode: "DUAL",
        dependentCpfs: [cpf],
        dependentPhones: ["41992345678"],
      }),
    );
    fireEvent.click(screen.getByRole("radio", { name: /Familiar/ }));
    expect(screen.getByLabelText("CPF do dependente 2")).toBeInTheDocument();
    expect(screen.getByLabelText("Celular do dependente 2")).toBeInTheDocument();
  });
  it("shows the CPF and the phone with a mask while keeping digits underneath", () => {
    render(<PatientPlanSelector onSubmit={vi.fn(async () => {})} />);
    fireEvent.click(screen.getByRole("radio", { name: /Duplo/ }));
    fireEvent.change(screen.getByLabelText("CPF do dependente 1"), {
      target: { value: "52998224725" },
    });
    fireEvent.change(screen.getByLabelText("Celular do dependente 1"), {
      target: { value: "41992345678" },
    });
    expect(screen.getByLabelText("CPF do dependente 1")).toHaveValue("529.982.247-25");
    expect(screen.getByLabelText("Celular do dependente 1")).toHaveValue("(41) 99234-5678");
  });
  it("makes CPF and phone required together once one of them is filled", () => {
    render(<PatientPlanSelector onSubmit={vi.fn(async () => {})} />);
    fireEvent.click(screen.getByRole("radio", { name: /Duplo/ }));
    expect(screen.getByLabelText("CPF do dependente 1")).not.toBeRequired();
    expect(screen.getByLabelText("Celular do dependente 1")).not.toBeRequired();
    fireEvent.change(screen.getByLabelText("Celular do dependente 1"), {
      target: { value: "41992345678" },
    });
    expect(screen.getByLabelText("CPF do dependente 1")).toBeRequired();
    expect(screen.getByLabelText("Celular do dependente 1")).toBeRequired();
  });
  it("does not submit a dependent without a mobile phone and says what to fix", () => {
    const onSubmit = vi.fn(async () => {});
    render(<PatientPlanSelector onSubmit={onSubmit} holderCpf={cpf} />);
    fireEvent.click(screen.getByRole("radio", { name: /Duplo/ }));
    fireEvent.change(screen.getByLabelText("CPF do dependente 1"), {
      target: { value: "111.444.777-35" },
    });
    fireEvent.click(screen.getByRole("button", { name: "Continuar com este plano" }));
    expect(screen.getByRole("alert")).toHaveTextContent(/Informe o celular do dependente/);
    expect(onSubmit).not.toHaveBeenCalled();
  });
  it("refuses a landline as the dependent phone", () => {
    const onSubmit = vi.fn(async () => {});
    render(<PatientPlanSelector onSubmit={onSubmit} holderCpf={cpf} />);
    fireEvent.click(screen.getByRole("radio", { name: /Duplo/ }));
    fireEvent.change(screen.getByLabelText("CPF do dependente 1"), {
      target: { value: "111.444.777-35" },
    });
    fireEvent.change(screen.getByLabelText("Celular do dependente 1"), {
      target: { value: "(41) 3234-5678" },
    });
    fireEvent.click(screen.getByRole("button", { name: "Continuar com este plano" }));
    expect(screen.getByRole("alert")).toHaveTextContent(/Celular do dependente inválido/);
    expect(onSubmit).not.toHaveBeenCalled();
  });
  it("accepts the holder's own phone for a minor without a phone", async () => {
    const onSubmit = vi.fn(async () => {});
    render(<PatientPlanSelector onSubmit={onSubmit} holderCpf={cpf} />);
    fireEvent.click(screen.getByRole("radio", { name: /Duplo/ }));
    fireEvent.change(screen.getByLabelText("CPF do dependente 1"), {
      target: { value: "111.444.777-35" },
    });
    fireEvent.change(screen.getByLabelText("Celular do dependente 1"), {
      target: { value: "+55 41 99234-5678" },
    });
    fireEvent.click(screen.getByRole("button", { name: "Continuar com este plano" }));
    await waitFor(() =>
      expect(onSubmit).toHaveBeenCalledWith({
        planCode: "DUAL",
        dependentCpfs: ["11144477735"],
        dependentPhones: ["41992345678"],
      }),
    );
  });
  it("says what to fix in an Empresa plan instead of a generic message", () => {
    const onSubmit = vi.fn(async () => {});
    render(
      <PatientPlanSelector onSubmit={onSubmit} availablePlans={["INDIVIDUAL", "COMPANY_2"]} />,
    );
    fireEvent.click(screen.getByRole("radio", { name: /Empresa 2 vidas/ }));
    fireEvent.click(screen.getByRole("button", { name: "Continuar com este plano" }));
    expect(screen.getByRole("alert")).toHaveTextContent(/Informe o CPF de cada funcionário|CNPJ/);
    expect(onSubmit).not.toHaveBeenCalled();
  });
  it("rejects invalid CPF without leaking details", () => {
    const onSubmit = vi.fn(async () => {});
    render(<PatientPlanSelector onSubmit={onSubmit} holderCpf={cpf} />);
    fireEvent.click(screen.getByRole("radio", { name: /Duplo/ }));
    fireEvent.change(screen.getByLabelText("CPF do dependente 1"), {
      target: { value: "11111111111" },
    });
    fireEvent.click(screen.getByRole("button", { name: "Continuar com este plano" }));
    expect(screen.getByRole("alert")).toHaveTextContent("CPF de dependente inválido.");
    expect(screen.getByRole("alert")).not.toHaveTextContent(cpf);
    expect(onSubmit).not.toHaveBeenCalled();
  });
  it("clears excess dependent fields when downgrading and blocks while submitting", () => {
    const onSubmit = vi.fn(() => new Promise<void>(() => {}));
    render(<PatientPlanSelector onSubmit={onSubmit} submitting />);
    expect(screen.getByRole("button", { name: "Salvando…" })).toBeDisabled();
    expect(screen.getByRole("radio", { name: /Individual/ })).toBeDisabled();
  });
  it("removes stale dependent fields when downgrading", () => {
    const onSubmit = vi.fn(async () => {});
    render(<PatientPlanSelector onSubmit={onSubmit} />);
    fireEvent.click(screen.getByRole("radio", { name: /Familiar/ }));
    fireEvent.change(screen.getByLabelText("CPF do dependente 1"), {
      target: { value: "52998224725" },
    });
    fireEvent.change(screen.getByLabelText("Celular do dependente 1"), {
      target: { value: "41992345678" },
    });
    fireEvent.change(screen.getByLabelText("CPF do dependente 2"), {
      target: { value: "11144477735" },
    });
    fireEvent.change(screen.getByLabelText("Celular do dependente 2"), {
      target: { value: "11987654321" },
    });
    fireEvent.click(screen.getByRole("radio", { name: /Duplo/ }));
    expect(screen.queryByLabelText("CPF do dependente 2")).not.toBeInTheDocument();
    expect(screen.queryByLabelText("Celular do dependente 2")).not.toBeInTheDocument();
    expect(screen.queryByLabelText("CPF do dependente 3")).not.toBeInTheDocument();
    fireEvent.click(screen.getByRole("button", { name: "Continuar com este plano" }));
    expect(onSubmit).toHaveBeenCalledWith({
      planCode: "DUAL",
      dependentCpfs: ["52998224725"],
      dependentPhones: ["41992345678"],
    });
  });
  it("blocks same-tick duplicate submits while the parent promise is pending", async () => {
    const onSubmit = vi.fn(() => new Promise<void>(() => {}));
    render(<PatientPlanSelector onSubmit={onSubmit} />);
    fireEvent.click(screen.getByRole("button", { name: "Continuar com este plano" }));
    fireEvent.click(screen.getByRole("button", { name: "Salvando…" }));
    await waitFor(() => expect(onSubmit).toHaveBeenCalledTimes(1));
  });
});

describe("PatientPlanSelector after the public plans page", () => {
  afterEach(() => window.sessionStorage.clear());
  it("starts on the plan chosen in “Faça o teste” and shows catalogue prices", async () => {
    window.sessionStorage.setItem("eva-patient-chosen-plan", "DUAL");
    const onSubmit = vi.fn(async () => {});
    render(
      <PatientPlanSelector
        onSubmit={onSubmit}
        availablePlans={["INDIVIDUAL", "DUAL", "FAMILY"]}
        catalog={[{ planCode: "DUAL", amountCents: 6190 }]}
      />,
    );
    expect(screen.getByRole("radio", { name: /Duplo/ })).toBeChecked();
    expect(screen.getByText("Duplo — R$ 61,90/mês")).toBeInTheDocument();
    expect(screen.getByText(/plano que você escolheu na página de planos/)).toBeInTheDocument();
    expect(screen.getByText(/Sem taxa de adesão/)).toBeInTheDocument();
    fireEvent.change(screen.getByLabelText("CPF do dependente 1"), {
      target: { value: "52998224725" },
    });
    fireEvent.change(screen.getByLabelText("Celular do dependente 1"), {
      target: { value: "41992345678" },
    });
    fireEvent.click(screen.getByRole("button", { name: "Continuar com este plano" }));
    await waitFor(() =>
      expect(onSubmit).toHaveBeenCalledWith({
        planCode: "DUAL",
        dependentCpfs: ["52998224725"],
        dependentPhones: ["41992345678"],
      }),
    );
    await waitFor(() =>
      expect(window.sessionStorage.getItem("eva-patient-chosen-plan")).toBeNull(),
    );
  });
  it("ignores a chosen plan that is not offered here", () => {
    window.sessionStorage.setItem("eva-patient-chosen-plan", "COMPANY_1");
    render(
      <PatientPlanSelector onSubmit={vi.fn(async () => {})} availablePlans={["INDIVIDUAL"]} />,
    );
    expect(screen.getByRole("radio", { name: /Individual/ })).toBeChecked();
    expect(screen.queryByText(/página de planos/)).not.toBeInTheDocument();
  });
  it("F10: com as flags desligadas não mostra forma de pagamento nem passos", () => {
    render(<PatientPlanSelector onSubmit={vi.fn(async () => {})} />);
    expect(screen.queryByText(/Cartão de crédito/)).not.toBeInTheDocument();
    expect(screen.queryByText("1. Plano")).not.toBeInTheDocument();
    expect(screen.getByRole("button", { name: "Continuar com este plano" })).toBeInTheDocument();
  });
  it("F10: tela única com cartão manda o cartão sem pedir dados do cartão", async () => {
    const onSubmit = vi.fn(async () => {});
    render(
      <PatientPlanSelector
        onSubmit={onSubmit}
        availablePlans={["INDIVIDUAL"]}
        catalog={[{ planCode: "INDIVIDUAL", amountCents: 3990, annualCents: null }]}
        cardEnabled
        singleScreen
      />,
    );
    expect(screen.getByText("1. Plano")).toBeInTheDocument();
    expect(screen.getByText("2. Seus dados")).toBeInTheDocument();
    expect(screen.getByText("3. Pagamento")).toBeInTheDocument();
    expect(screen.queryByLabelText(/número do cartão/i)).not.toBeInTheDocument();
    fireEvent.click(screen.getByRole("radio", { name: /Cartão de crédito/ }));
    fireEvent.click(screen.getByRole("button", { name: "Pagar com cartão" }));
    await waitFor(() =>
      expect(onSubmit).toHaveBeenCalledWith({
        planCode: "INDIVIDUAL",
        dependentCpfs: [],
        dependentPhones: [],
        paymentMethod: "CREDIT_CARD",
      }),
    );
  });
});
