import { act, cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { afterEach, describe, expect, it, vi } from "vitest";
import PatientSelfRegistrationForm from "@/components/clinic/PatientSelfRegistrationForm";

const TEST_PASSWORD = ["senha", "de", "teste", "123"].join("-");

describe("PatientSelfRegistrationForm", () => {
  afterEach(() => {
    cleanup();
    vi.restoreAllMocks();
  });

  it("requests the phone code only after consent and keeps the patient on the portal", async () => {
    const user = userEvent.setup();
    const onRequestOtp = vi.fn().mockResolvedValue({ challenge: "opaque-challenge" });
    const onComplete = vi.fn();
    render(
      <PatientSelfRegistrationForm
        onRequestOtp={onRequestOtp}
        onComplete={onComplete}
        onCancel={vi.fn()}
      />,
    );

    fireEvent.change(screen.getByLabelText("Nome completo"), {
      target: { value: "  Maria   da Silva " },
    });
    fireEvent.change(screen.getByLabelText("CPF"), { target: { value: "529.982.247-25" } });
    expect(screen.getByLabelText("CPF")).toHaveValue("529.982.247-25");
    fireEvent.change(screen.getByLabelText("Celular com DDD"), {
      target: { value: "+55 (41) 99234-5678" },
    });
    expect(screen.getByLabelText("Celular com DDD")).toHaveValue("(41) 99234-5678");
    // Without the consent, "Continuar" explains what is missing instead of staying grey.
    await user.click(screen.getByRole("button", { name: "Continuar" }));
    expect(await screen.findByRole("alert")).toHaveTextContent("confirme a autorização");
    expect(onRequestOtp).not.toHaveBeenCalled();

    await user.click(screen.getByRole("checkbox"));
    await user.click(screen.getByRole("button", { name: "Continuar" }));

    expect(await screen.findByLabelText("Código de 6 dígitos")).toBeInTheDocument();
    expect(screen.getByText(/sem sair do portal/)).toBeInTheDocument();
    expect(onRequestOtp).toHaveBeenCalledWith({
      fullName: "Maria da Silva",
      cpf: "52998224725",
      phone: "41992345678",
      consentVersion: "portal-patient-registration-v2",
    });
    expect(onComplete).not.toHaveBeenCalled();
  });

  it("keeps backspace across the mask separator attached to the preceding digit", () => {
    render(
      <PatientSelfRegistrationForm
        onRequestOtp={vi.fn()}
        onComplete={vi.fn()}
        onCancel={vi.fn()}
      />,
    );
    const input = screen.getByLabelText("Celular com DDD") as HTMLInputElement;
    fireEvent.change(input, { target: { value: "41992345678" } });
    input.focus();
    input.setSelectionRange(11, 11);
    fireEvent.keyDown(input, { key: "Backspace" });
    expect(input).toHaveValue("(41) 9923-5678");
  });

  it("requires matching 12-character passwords and submits verified data", async () => {
    const user = userEvent.setup();
    const onRequestOtp = vi.fn().mockResolvedValue({ challenge: "opaque-challenge" });
    const onComplete = vi.fn().mockResolvedValue(undefined);
    render(
      <PatientSelfRegistrationForm
        onRequestOtp={onRequestOtp}
        onComplete={onComplete}
        onCancel={vi.fn()}
      />,
    );

    fireEvent.change(screen.getByLabelText("Nome completo"), { target: { value: "Ana Maria" } });
    fireEvent.change(screen.getByLabelText("CPF"), { target: { value: "52998224725" } });
    fireEvent.change(screen.getByLabelText("Celular com DDD"), {
      target: { value: "41999998888" },
    });
    await user.click(screen.getByRole("checkbox"));
    await user.click(screen.getByRole("button", { name: "Continuar" }));

    fireEvent.change(await screen.findByPlaceholderText("Digite o código"), {
      target: { value: "123456" },
    });
    fireEvent.change(screen.getByLabelText("Crie uma senha"), {
      target: { value: TEST_PASSWORD },
    });
    fireEvent.change(screen.getByLabelText("Digite a senha novamente"), {
      target: { value: "Senha-diferente-456" },
    });
    fireEvent.submit(screen.getByLabelText("Digite a senha novamente").closest("form")!);
    expect(
      await screen.findByText("As senhas não coincidem. Confira e tente novamente."),
    ).toBeInTheDocument();
    expect(onComplete).not.toHaveBeenCalled();

    fireEvent.change(screen.getByLabelText("Digite a senha novamente"), {
      target: { value: TEST_PASSWORD },
    });
    await user.click(screen.getByRole("button", { name: "Criar meu acesso" }));

    await waitFor(() =>
      expect(onComplete).toHaveBeenCalledWith({
        challenge: "opaque-challenge",
        fullName: "Ana Maria",
        cpf: "52998224725",
        phone: "41999998888",
        consentVersion: "portal-patient-registration-v2",
        otp: "123456",
        password: TEST_PASSWORD,
      }),
    );
    expect(await screen.findByRole("heading", { name: "Cadastro recebido" })).toBeInTheDocument();
    expect(screen.getByRole("status")).toHaveTextContent(
      "entre com o celular confirmado e a senha. O CPF informado ainda não foi validado com a clínica",
    );
  });

  it("keeps the next step neutral when requesting a code fails", async () => {
    const user = userEvent.setup();
    render(
      <PatientSelfRegistrationForm
        onRequestOtp={vi.fn().mockRejectedValue(new Error("account exists"))}
        onComplete={vi.fn()}
        onCancel={vi.fn()}
      />,
    );
    fireEvent.change(screen.getByLabelText("Nome completo"), { target: { value: "João Silva" } });
    fireEvent.change(screen.getByLabelText("CPF"), { target: { value: "52998224725" } });
    fireEvent.change(screen.getByLabelText("Celular com DDD"), {
      target: { value: "41999998888" },
    });
    await user.click(screen.getByRole("checkbox"));
    await user.click(screen.getByRole("button", { name: "Continuar" }));

    expect(await screen.findByLabelText("Código de 6 dígitos")).toBeInTheDocument();
    expect(
      screen.getByText(/não informamos nesta tela se já existe um cadastro/i),
    ).toBeInTheDocument();
    expect(screen.queryByText(/account exists/i)).not.toBeInTheDocument();
  });

  it("says the CPF already has another access when the verified completion is refused for it", async () => {
    const onRequestOtp = vi.fn().mockResolvedValue({ challenge: "opaque-challenge" });
    const onComplete = vi.fn().mockRejectedValue(new Error("registration_cpf_in_use"));
    render(
      <PatientSelfRegistrationForm
        passwordless
        onRequestOtp={onRequestOtp}
        onComplete={onComplete}
        onCancel={vi.fn()}
      />,
    );
    fireEvent.change(screen.getByLabelText("Nome completo"), {
      target: { value: "Synthetic Patient" },
    });
    fireEvent.change(screen.getByLabelText("CPF"), { target: { value: "52998224725" } });
    fireEvent.change(screen.getByLabelText("Celular com DDD"), {
      target: { value: "41999998888" },
    });
    fireEvent.click(screen.getByRole("checkbox"));
    fireEvent.click(screen.getByRole("button", { name: "Continuar" }));
    const code = await screen.findByLabelText("Código de 6 dígitos");
    fireEvent.change(code, { target: { value: "123456" } });
    fireEvent.submit(code.closest("form")!);
    expect(await screen.findByRole("alert")).toHaveTextContent(
      "Este CPF já tem cadastro no sistema.",
    );
    expect(onComplete).toHaveBeenCalledTimes(1);
  });

  it("keeps passwordless registration on identity when the first request rejects", async () => {
    const onRequestOtp = vi.fn().mockRejectedValue(new Error("synthetic_upstream_failure"));
    render(
      <PatientSelfRegistrationForm
        passwordless
        onRequestOtp={onRequestOtp}
        onComplete={vi.fn()}
        onCancel={vi.fn()}
      />,
    );

    fireEvent.change(screen.getByLabelText("Nome completo"), {
      target: { value: "Synthetic Patient" },
    });
    fireEvent.change(screen.getByLabelText("CPF"), { target: { value: "52998224725" } });
    fireEvent.change(screen.getByLabelText("Celular com DDD"), {
      target: { value: "41999998888" },
    });
    fireEvent.click(screen.getByRole("checkbox"));
    fireEvent.click(screen.getByRole("button", { name: "Continuar" }));

    expect(await screen.findByRole("alert")).toHaveTextContent(
      "Não foi possível solicitar o código agora. Tente novamente.",
    );
    expect(screen.getByLabelText("Nome completo")).toHaveValue("Synthetic Patient");
    expect(screen.queryByLabelText("Código de 6 dígitos")).not.toBeInTheDocument();
    expect(screen.queryByText(/synthetic_upstream_failure/i)).not.toBeInTheDocument();
    expect(onRequestOtp).toHaveBeenCalledTimes(1);
  });

  it("keeps passwordless registration on identity when the first response is an unavailable challenge", async () => {
    const onRequestOtp = vi.fn().mockResolvedValue({ challenge: "unavailable.synthetic" });
    render(
      <PatientSelfRegistrationForm
        passwordless
        onRequestOtp={onRequestOtp}
        onComplete={vi.fn()}
        onCancel={vi.fn()}
      />,
    );

    fireEvent.change(screen.getByLabelText("Nome completo"), {
      target: { value: "Synthetic Patient" },
    });
    fireEvent.change(screen.getByLabelText("CPF"), { target: { value: "52998224725" } });
    fireEvent.change(screen.getByLabelText("Celular com DDD"), {
      target: { value: "41999998888" },
    });
    fireEvent.click(screen.getByRole("checkbox"));
    fireEvent.click(screen.getByRole("button", { name: "Continuar" }));

    expect(await screen.findByRole("alert")).toHaveTextContent(
      "Não foi possível solicitar o código agora. Tente novamente.",
    );
    expect(screen.getByLabelText("Nome completo")).toHaveValue("Synthetic Patient");
    expect(screen.queryByLabelText("Código de 6 dígitos")).not.toBeInTheDocument();
    expect(onRequestOtp).toHaveBeenCalledTimes(1);
  });

  it("offers existing passwordless access with the entered phone without requesting an OTP", async () => {
    const onRequestOtp = vi.fn();
    const onExistingAccess = vi.fn();
    render(
      <PatientSelfRegistrationForm
        passwordless
        onRequestOtp={onRequestOtp}
        onComplete={vi.fn()}
        onCancel={vi.fn()}
        onExistingAccess={onExistingAccess}
      />,
    );

    fireEvent.change(screen.getByLabelText("Celular com DDD"), {
      target: { value: "+55 (41) 99999-8888" },
    });
    fireEvent.click(screen.getByRole("button", { name: "Já tenho cadastro: entrar com código" }));

    expect(onExistingAccess).toHaveBeenCalledWith("41999998888", expect.any(String));
    expect(onRequestOtp).not.toHaveBeenCalled();
  });

  it("preserves the original challenge after a passwordless resend decoy and offers existing access", async () => {
    let cooldownTick: (() => void) | undefined;
    const setInterval = window.setInterval.bind(window);
    vi.spyOn(window, "setInterval").mockImplementation((handler, timeout, ...args) => {
      if (timeout !== 1000) return setInterval(handler, timeout, ...args);
      cooldownTick = () => {
        if (typeof handler === "function") handler();
      };
      return 2147483647;
    });
    const onRequestOtp = vi
      .fn()
      .mockResolvedValueOnce({ challenge: "synthetic.original" })
      .mockResolvedValueOnce({ challenge: "synthetic.decoy" });
    const onComplete = vi.fn().mockResolvedValue(undefined);
    const onExistingAccess = vi.fn();
    render(
      <PatientSelfRegistrationForm
        passwordless
        onRequestOtp={onRequestOtp}
        onComplete={onComplete}
        onCancel={vi.fn()}
        onExistingAccess={onExistingAccess}
      />,
    );

    fireEvent.change(screen.getByLabelText("Nome completo"), {
      target: { value: "Synthetic Patient" },
    });
    fireEvent.change(screen.getByLabelText("CPF"), { target: { value: "52998224725" } });
    fireEvent.change(screen.getByLabelText("Celular com DDD"), {
      target: { value: "41999998888" },
    });
    fireEvent.click(screen.getByRole("checkbox"));
    fireEvent.click(screen.getByRole("button", { name: "Continuar" }));
    await screen.findByLabelText("Código de 6 dígitos");
    fireEvent.change(screen.getByLabelText("Código de 6 dígitos"), {
      target: { value: "123456" },
    });

    vi.spyOn(Date, "now").mockReturnValue(Date.now() + 61_000);
    const resend = screen.getByRole("button", { name: /Reenviar/ });
    await waitFor(() => expect(cooldownTick).toBeTypeOf("function"));
    act(() => cooldownTick!());
    expect(resend).toBeEnabled();
    fireEvent.click(resend);

    expect(await screen.findByRole("alert")).toHaveTextContent(
      "Não foi possível confirmar o reenvio.",
    );
    expect(screen.getByLabelText("Código de 6 dígitos")).toHaveValue("123456");
    expect(
      screen.getByRole("button", { name: "Voltar e solicitar um novo código" }),
    ).toBeInTheDocument();
    fireEvent.click(screen.getByRole("button", { name: "Já tenho cadastro: entrar com código" }));
    expect(onExistingAccess).toHaveBeenCalledWith("41999998888", expect.any(String));
    expect(onRequestOtp).toHaveBeenCalledTimes(2);

    fireEvent.click(screen.getByRole("button", { name: "Criar meu acesso" }));
    await waitFor(() =>
      expect(onComplete).toHaveBeenCalledWith({
        challenge: "synthetic.original",
        fullName: "Synthetic Patient",
        cpf: "52998224725",
        phone: "41999998888",
        consentVersion: "portal-patient-registration-v2",
        otp: "123456",
        password: "",
      }),
    );
  });

  it("keeps legacy password registration unchanged after a resend decoy", async () => {
    let cooldownTick: (() => void) | undefined;
    const setInterval = window.setInterval.bind(window);
    vi.spyOn(window, "setInterval").mockImplementation((handler, timeout, ...args) => {
      if (timeout !== 1000) return setInterval(handler, timeout, ...args);
      cooldownTick = () => {
        if (typeof handler === "function") handler();
      };
      return 2147483647;
    });
    const onRequestOtp = vi
      .fn()
      .mockResolvedValueOnce({ challenge: "synthetic.original" })
      .mockResolvedValueOnce({ challenge: "synthetic.decoy" });
    render(
      <PatientSelfRegistrationForm
        onRequestOtp={onRequestOtp}
        onComplete={vi.fn()}
        onCancel={vi.fn()}
      />,
    );
    fireEvent.change(screen.getByLabelText("Nome completo"), {
      target: { value: "Synthetic Patient" },
    });
    fireEvent.change(screen.getByLabelText("CPF"), { target: { value: "52998224725" } });
    fireEvent.change(screen.getByLabelText("Celular com DDD"), {
      target: { value: "41999998888" },
    });
    fireEvent.click(screen.getByRole("checkbox"));
    fireEvent.click(screen.getByRole("button", { name: "Continuar" }));
    await screen.findByLabelText("Código de 6 dígitos");
    vi.spyOn(Date, "now").mockReturnValue(Date.now() + 61_000);
    const resend = screen.getByRole("button", { name: /Reenviar/ });
    await waitFor(() => expect(cooldownTick).toBeTypeOf("function"));
    act(() => cooldownTick!());
    expect(resend).toBeEnabled();
    fireEvent.click(resend);
    expect(await screen.findByRole("alert")).toHaveTextContent(
      "Não foi possível concluir esta etapa. Confira os dados e tente novamente.",
    );
    expect(screen.getByLabelText("Crie uma senha")).toBeInTheDocument();
    expect(screen.getByLabelText("Digite a senha novamente")).toBeInTheDocument();
    expect(screen.getByRole("button", { name: "Voltar" })).toBeInTheDocument();
    expect(
      screen.queryByRole("button", { name: "Voltar e solicitar um novo código" }),
    ).not.toBeInTheDocument();
    expect(onRequestOtp).toHaveBeenCalledTimes(2);
  });

  it.each([
    ["Jo", "52998224725", "41999998888", "Informe seu nome completo."],
    ["João Silva", "52998224700", "41999998888", "CPF inválido"],
    ["João Silva", "52998224725", "4133334444", "telefone fixo"],
    ["João Silva", "52998224725", "419999", "com ou sem o 9 na frente"],
  ])(
    "explains which field to fix instead of sending a code that never arrives (%s, %s, %s)",
    async (name, cpf, phone, message) => {
      const user = userEvent.setup();
      const onRequestOtp = vi.fn();
      render(
        <PatientSelfRegistrationForm
          onRequestOtp={onRequestOtp}
          onComplete={vi.fn()}
          onCancel={vi.fn()}
        />,
      );
      fireEvent.change(screen.getByLabelText("Nome completo"), { target: { value: name } });
      fireEvent.change(screen.getByLabelText("CPF"), { target: { value: cpf } });
      fireEvent.change(screen.getByLabelText("Celular com DDD"), { target: { value: phone } });
      await user.click(screen.getByRole("checkbox"));
      await user.click(screen.getByRole("button", { name: "Continuar" }));

      expect(await screen.findByRole("alert")).toHaveTextContent(message);
      expect(onRequestOtp).not.toHaveBeenCalled();
    },
  );

  it.each([
    [
      "a landline (10 digits starting with 2-5)",
      "Maria da Silva",
      "529.982.247-25",
      "(41) 3234-5678",
      /telefone fixo/,
    ],
    ["an empty name", "", "529.982.247-25", "(41) 99234-5678", /nome completo/],
    [
      "a CPF with a wrong digit",
      "Maria da Silva",
      "529.982.247-26",
      "(41) 99234-5678",
      /CPF inválido/,
    ],
  ])("says what is wrong, next to the button, for %s", async (_label, name, cpf, phone, text) => {
    const onRequestOtp = vi.fn();
    render(
      <PatientSelfRegistrationForm
        passwordless
        onRequestOtp={onRequestOtp}
        onComplete={vi.fn()}
        onCancel={vi.fn()}
      />,
    );
    fireEvent.change(screen.getByLabelText("Nome completo"), { target: { value: name } });
    fireEvent.change(screen.getByLabelText("CPF"), { target: { value: cpf } });
    fireEvent.change(screen.getByLabelText("Celular com DDD"), { target: { value: phone } });
    fireEvent.click(screen.getByRole("checkbox"));
    // The form relies on its own checks, never on a browser bubble a phone may hide.
    expect(screen.getByRole("button", { name: "Continuar" }).closest("form")).toHaveAttribute(
      "novalidate",
    );
    fireEvent.click(screen.getByRole("button", { name: "Continuar" }));
    expect(await screen.findByRole("alert")).toHaveTextContent(text);
    expect(onRequestOtp).not.toHaveBeenCalled();
  });

  it("accepts a CPF pasted with mask and a phone pasted with +55", async () => {
    const onRequestOtp = vi.fn().mockResolvedValue({ challenge: "opaque-challenge" });
    render(
      <PatientSelfRegistrationForm
        passwordless
        onRequestOtp={onRequestOtp}
        onComplete={vi.fn()}
        onCancel={vi.fn()}
      />,
    );
    fireEvent.change(screen.getByLabelText("Nome completo"), {
      target: { value: "Maria da Silva" },
    });
    fireEvent.change(screen.getByLabelText("CPF"), { target: { value: "529.982.247-25" } });
    fireEvent.change(screen.getByLabelText("Celular com DDD"), {
      target: { value: "+55 (41) 99234-5678" },
    });
    fireEvent.click(screen.getByRole("checkbox"));
    fireEvent.click(screen.getByRole("button", { name: "Continuar" }));
    await waitFor(() =>
      expect(onRequestOtp).toHaveBeenCalledWith(
        expect.objectContaining({ cpf: "52998224725", phone: "41992345678" }),
      ),
    );
  });
});
