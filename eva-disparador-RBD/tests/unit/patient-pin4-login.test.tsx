import { act, cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { MemoryRouter, Route, Routes } from "react-router-dom";
import type { PatientSession } from "@/hooks/usePatientAuth";
import { PatientNativeLogin, PatientPinForm } from "@/components/patient/PatientNativeAuth";
import { chooseKind, fillSignupWizard } from "./patient-signup-steps";

const mocks = vi.hoisted(() => ({
  auth: {
    session: { enabled: true, state: "anonymous" as const } as PatientSession,
    refresh: vi.fn(),
    accept: vi.fn(),
    lock: vi.fn(),
    signOut: vi.fn(),
  },
  patientAuthRequest: vi.fn(),
}));

vi.mock("@/hooks/usePatientAuth", () => ({ usePatientAuth: () => mocks.auth }));
vi.mock("@/lib/patient-auth-client", () => ({ patientAuthRequest: mocks.patientAuthRequest }));

const loginTree = () => (
  <MemoryRouter initialEntries={["/login"]}>
    <PatientNativeLogin />
  </MemoryRouter>
);

function renderLogin() {
  const view = render(loginTree());
  if (mocks.auth.session.state === "locked") {
    // A locked or expired browser skips the landing and opens CPF + PIN.
    expect(screen.queryByRole("button", { name: "Quero ser cliente" })).not.toBeInTheDocument();
    expect(screen.getByLabelText("CPF")).toBeInTheDocument();
  } else if (mocks.auth.session.state !== "authenticated") {
    expect(screen.getByRole("button", { name: "Já sou cliente" })).toBeInTheDocument();
    expect(screen.getByRole("button", { name: "Quero ser cliente" })).toBeInTheDocument();
    fireEvent.click(screen.getByRole("button", { name: "Já sou cliente" }));
  }
  return view;
}

function renderPinForm() {
  render(
    <MemoryRouter>
      <PatientPinForm />
    </MemoryRouter>,
  );
}

function openSignup() {
  fireEvent.click(screen.getByRole("button", { name: "Voltar ao início" }));
  fireEvent.click(screen.getByRole("button", { name: "Quero ser cliente" }));
}

/** The wizard opened with the CPF already typed on the login: name first, then the CPF. */
async function expectSignupWithCpf(cpf: string) {
  expect(screen.getByRole("heading", { name: "Para quem é o cadastro?" })).toBeInTheDocument();
  chooseKind();
  fireEvent.change(await screen.findByLabelText("Nome completo"), {
    target: { value: "Synthetic Patient" },
  });
  fireEvent.click(screen.getByRole("button", { name: "Continuar" }));
  expect(await screen.findByLabelText("CPF")).toHaveValue(cpf);
}

function requestWhatsAppCode(cpf = "52998224725") {
  fireEvent.click(
    screen.getByRole("button", { name: "Receber código no WhatsApp e criar novo PIN" }),
  );
  fireEvent.change(screen.getByLabelText("CPF"), { target: { value: cpf } });
  fireEvent.click(screen.getByRole("button", { name: "Receber código no WhatsApp" }));
}

describe("patient CPF + PIN and WhatsApp login UI", () => {
  beforeEach(() => {
    mocks.auth.session = { enabled: true, state: "anonymous" };
    mocks.auth.refresh.mockReset().mockResolvedValue(undefined);
    mocks.auth.accept.mockReset();
    mocks.auth.lock.mockReset().mockResolvedValue(undefined);
    mocks.auth.signOut.mockReset().mockResolvedValue(undefined);
    mocks.patientAuthRequest.mockReset().mockResolvedValue({
      enabled: true,
      state: "authenticated",
      pinConfigured: true,
      user: {
        id: "synthetic-user",
        fullName: "Synthetic Patient",
        user_metadata: { full_name: "Synthetic Patient" },
      },
    });
  });

  afterEach(() => cleanup());

  it("accepts four digits with leading zeroes, strips nondigits and caps input at four", async () => {
    renderPinForm();
    const pin = screen.getByLabelText("PIN de 4 números") as HTMLInputElement;
    const confirmation = screen.getByLabelText("Repita o PIN") as HTMLInputElement;
    fireEvent.change(pin, { target: { value: "05a83" } });
    fireEvent.change(confirmation, { target: { value: "0583" } });
    expect(pin.value).toBe("0583");
    expect(confirmation.value).toBe("0583");

    fireEvent.click(screen.getByRole("button", { name: "Salvar PIN" }));
    await waitFor(() =>
      expect(mocks.patientAuthRequest).toHaveBeenCalledWith("/pin", {
        pin: "0583",
        confirmation: "0583",
      }),
    );
    expect(mocks.auth.accept).toHaveBeenCalledOnce();
  });

  it("does not send a PIN when the confirmation differs", async () => {
    renderPinForm();
    fireEvent.change(screen.getByLabelText("PIN de 4 números"), { target: { value: "0583" } });
    fireEvent.change(screen.getByLabelText("Repita o PIN"), { target: { value: "0584" } });
    fireEvent.click(screen.getByRole("button", { name: "Salvar PIN" }));
    expect(await screen.findByRole("alert")).toHaveTextContent("Digite o mesmo PIN de 4 números");
    expect(mocks.patientAuthRequest).not.toHaveBeenCalled();
  });

  it.each(["0000", "1234", "4321", "1212", "1122", "1990"])(
    "refuses the easily guessed PIN %s before sending it",
    async (weak) => {
      renderPinForm();
      fireEvent.change(screen.getByLabelText("PIN de 4 números"), { target: { value: weak } });
      fireEvent.change(screen.getByLabelText("Repita o PIN"), { target: { value: weak } });
      fireEvent.click(screen.getByRole("button", { name: "Salvar PIN" }));
      expect(await screen.findByRole("alert")).toHaveTextContent("fácil de adivinhar");
      expect(mocks.patientAuthRequest).not.toHaveBeenCalled();
    },
  );

  it("explains a server-side weak PIN refusal", async () => {
    mocks.patientAuthRequest.mockRejectedValueOnce(new Error("pin_too_simple"));
    renderPinForm();
    fireEvent.change(screen.getByLabelText("PIN de 4 números"), { target: { value: "5307" } });
    fireEvent.change(screen.getByLabelText("Repita o PIN"), { target: { value: "5307" } });
    fireEvent.click(screen.getByRole("button", { name: "Salvar PIN" }));
    expect(await screen.findByRole("alert")).toHaveTextContent("fácil de adivinhar");
  });

  it("signs a returning patient in with CPF and PIN on any browser", async () => {
    renderLogin();
    expect(screen.getByRole("heading", { name: "Entre com CPF e PIN" })).toBeInTheDocument();
    fireEvent.change(screen.getByLabelText("CPF"), { target: { value: "52998224725" } });
    expect(screen.getByLabelText("CPF")).toHaveValue("529.982.247-25");
    fireEvent.change(screen.getByLabelText("PIN de 4 números"), { target: { value: "0a583" } });
    expect(screen.getByLabelText("PIN de 4 números")).toHaveValue("0583");
    fireEvent.click(screen.getByRole("button", { name: "Entrar" }));
    await waitFor(() =>
      expect(mocks.patientAuthRequest).toHaveBeenCalledWith("/pin/login", {
        cpf: "52998224725",
        pin: "0583",
      }),
    );
    expect(mocks.auth.accept).toHaveBeenCalledOnce();
    expect(mocks.patientAuthRequest).toHaveBeenCalledTimes(1);
    expect(screen.queryByLabelText("Código de 6 dígitos")).not.toBeInTheDocument();
  });

  it("opens CPF + PIN directly on a locked browser and uses the same login", async () => {
    mocks.auth.session = { enabled: true, state: "locked", pinConfigured: true };
    renderLogin();
    fireEvent.change(screen.getByLabelText("CPF"), { target: { value: "52998224725" } });
    fireEvent.change(screen.getByLabelText("PIN de 4 números"), { target: { value: "0042" } });
    fireEvent.click(screen.getByRole("button", { name: "Entrar" }));
    await waitFor(() =>
      expect(mocks.patientAuthRequest).toHaveBeenCalledWith("/pin/login", {
        cpf: "52998224725",
        pin: "0042",
      }),
    );
  });

  it.each([
    ["pin_invalid", "CPF ou PIN não conferem"],
    ["pin_locked", "pausado"],
    ["pin_rate_limited", "Muitas tentativas"],
  ])("shows a neutral message for %s and offers the WhatsApp code", async (code, text) => {
    mocks.patientAuthRequest.mockRejectedValueOnce(new Error(code));
    renderLogin();
    fireEvent.change(screen.getByLabelText("CPF"), { target: { value: "52998224725" } });
    fireEvent.change(screen.getByLabelText("PIN de 4 números"), { target: { value: "0583" } });
    fireEvent.click(screen.getByRole("button", { name: "Entrar" }));
    expect(await screen.findByRole("alert")).toHaveTextContent(text);
    expect(screen.getByRole("alert")).not.toHaveTextContent(/não cadastrado|não existe/i);
    expect(screen.getByLabelText("PIN de 4 números")).toHaveValue("");
    expect(mocks.patientAuthRequest).toHaveBeenCalledTimes(1);
    // After a refusal the WhatsApp code is the main way in, keeping the CPF.
    expect(
      screen.getByRole("button", { name: "Receber código no WhatsApp e criar novo PIN" }),
    ).toBeInTheDocument();
    // A refused PIN is usually a forgotten one: the code leads to a new PIN.
    fireEvent.click(
      screen.getByRole("button", { name: "Receber código no WhatsApp e criar novo PIN" }),
    );
    expect(screen.getByRole("heading", { name: "Esqueci meu PIN" })).toBeInTheDocument();
    expect(screen.getByLabelText("CPF")).toHaveValue("529.982.247-25");
    fireEvent.click(screen.getByRole("button", { name: "Receber código no WhatsApp" }));
    await waitFor(() =>
      expect(mocks.patientAuthRequest).toHaveBeenNthCalledWith(2, "/otp/request", {
        identifier: "52998224725",
      }),
    );
  });

  it("goes back one login step with the browser Back button instead of leaving", async () => {
    mocks.patientAuthRequest.mockResolvedValue({ ok: true });
    renderLogin();
    requestWhatsAppCode();
    expect(await screen.findByLabelText("Código de 6 dígitos")).toBeInTheDocument();
    await act(async () => {
      window.history.back();
      await new Promise((resolve) => setTimeout(resolve, 50));
    });
    expect(
      await screen.findByRole("button", { name: "Receber código no WhatsApp" }),
    ).toBeInTheDocument();
    expect(screen.queryByLabelText("Código de 6 dígitos")).toBeNull();
  });

  it("never promises a 15-minute pause for a PIN lock that can last 24 h", async () => {
    mocks.patientAuthRequest.mockRejectedValueOnce(new Error("pin_locked"));
    renderLogin();
    fireEvent.change(screen.getByLabelText("CPF"), { target: { value: "52998224725" } });
    fireEvent.change(screen.getByLabelText("PIN de 4 números"), { target: { value: "0583" } });
    fireEvent.click(screen.getByRole("button", { name: "Entrar" }));
    expect(await screen.findByRole("alert")).toHaveTextContent(/código no WhatsApp/);
    expect(screen.getByRole("alert")).not.toHaveTextContent(/15 minutos/);
  });

  it("confirms a resent code and states the hourly limit", async () => {
    mocks.patientAuthRequest.mockResolvedValue({ ok: true });
    renderLogin();
    requestWhatsAppCode();
    // The button counts down the minute before it can be used again.
    expect(await screen.findByRole("button", { name: /Reenviar código em \d+s/ })).toBeDisabled();
    vi.spyOn(Date, "now").mockReturnValue(Date.now() + 120_000);
    const resend = await screen.findByRole(
      "button",
      { name: "Reenviar código" },
      { timeout: 3000 },
    );
    expect(resend).toBeEnabled();
    fireEvent.click(resend);
    expect(await screen.findByRole("status")).toHaveTextContent(/novo código.*3 códigos por hora/);
    vi.restoreAllMocks();
  });

  it("tells a patient with a refused PIN how to create a new one", async () => {
    mocks.patientAuthRequest.mockRejectedValueOnce(new Error("pin_invalid"));
    renderLogin();
    fireEvent.change(screen.getByLabelText("CPF"), { target: { value: "52998224725" } });
    fireEvent.change(screen.getByLabelText("PIN de 4 números"), { target: { value: "0583" } });
    fireEvent.click(screen.getByRole("button", { name: "Entrar" }));
    expect(await screen.findByRole("alert")).toHaveTextContent(
      /Se esqueceu o PIN, receba um código no WhatsApp e crie um novo PIN/,
    );
  });

  it("uses a six-digit WhatsApp code as the alternative login, not the PIN", async () => {
    renderLogin();
    requestWhatsAppCode();
    await waitFor(() =>
      expect(mocks.patientAuthRequest).toHaveBeenCalledWith("/otp/request", {
        identifier: "52998224725",
      }),
    );
    expect(await screen.findByLabelText("Código de 6 dígitos")).toBeInTheDocument();
    expect(screen.queryByLabelText("PIN de 4 números")).not.toBeInTheDocument();
    expect(screen.getByText(/diferente do seu PIN/i)).toBeInTheDocument();
    fireEvent.change(screen.getByLabelText("Código de 6 dígitos"), {
      target: { value: "123456" },
    });
    fireEvent.click(screen.getByRole("button", { name: "Confirmar código" }));
    await waitFor(() =>
      expect(mocks.patientAuthRequest).toHaveBeenCalledWith("/otp/verify", {
        code: "123456",
        cpf: "52998224725",
      }),
    );
  });

  it("always offers the WhatsApp code and new PIN, plus first access, on the PIN screen", () => {
    renderLogin();
    expect(
      screen.getByRole("button", { name: "Receber código no WhatsApp e criar novo PIN" }),
    ).toBeInTheDocument();
    expect(screen.getByRole("button", { name: "Primeiro acesso" })).toBeInTheDocument();
    expect(screen.queryByText(/equipe (define|cria)/i)).not.toBeInTheDocument();
    expect(mocks.patientAuthRequest).not.toHaveBeenCalled();
  });

  it("sends a CPF without a reachable phone to the Eva on WhatsApp and to first access, never to a manual PIN", async () => {
    mocks.patientAuthRequest.mockRejectedValueOnce(new Error("otp_delivery_unavailable"));
    renderLogin();
    requestWhatsAppCode();
    const alert = await screen.findByRole("alert");
    expect(alert).toHaveTextContent("Não foi possível enviar o código");
    expect(alert).toHaveTextContent("fale com a Eva pelo WhatsApp");
    expect(alert).toHaveTextContent("Primeiro acesso");
    expect(screen.getByRole("link", { name: /Fale com a Eva pelo WhatsApp/ })).toHaveAttribute(
      "href",
      expect.stringContaining("wa.me/"),
    );
    expect(
      screen.getByRole("button", { name: "Primeiro acesso: criar meu cadastro" }),
    ).toBeInTheDocument();
    expect(screen.queryByText(/definir (o )?PIN|PIN manual/i)).not.toBeInTheDocument();
  });

  it("goes from the PIN screen straight to first access", () => {
    renderLogin();
    fireEvent.click(screen.getByRole("button", { name: "Primeiro acesso" }));
    expect(screen.getByRole("heading", { name: "Para quem é o cadastro?" })).toBeInTheDocument();
    expect(screen.getByLabelText(/Pessoa física/)).toBeChecked();
  });

  it("highlights the code and new PIN button on an expired session", () => {
    mocks.auth.session = { enabled: true, state: "locked", pinConfigured: true } as PatientSession;
    renderLogin();
    expect(screen.getByRole("status")).toHaveTextContent("seu acesso neste aparelho expirou");
    expect(
      screen.getByRole("button", { name: "Receber código no WhatsApp e criar novo PIN" }),
    ).toBeInTheDocument();
  });

  it("starts with explicit choices and sends nothing before a choice", () => {
    render(loginTree());
    expect(screen.getByRole("button", { name: "Já sou cliente" })).toBeInTheDocument();
    expect(screen.getByRole("button", { name: "Quero ser cliente" })).toBeInTheDocument();
    expect(mocks.patientAuthRequest).not.toHaveBeenCalled();
  });

  it("lets a patient retry after a neutral request and failed code", async () => {
    mocks.patientAuthRequest
      .mockResolvedValueOnce({ ok: true, message: "neutral" })
      .mockRejectedValueOnce(new Error("authentication_required"))
      .mockResolvedValueOnce({ ok: true, message: "neutral" });
    renderLogin();
    requestWhatsAppCode();
    fireEvent.change(await screen.findByLabelText("Código de 6 dígitos"), {
      target: { value: "123456" },
    });
    fireEvent.click(screen.getByRole("button", { name: "Confirmar código" }));
    expect(await screen.findByRole("alert")).toHaveTextContent("Código incorreto");

    fireEvent.click(screen.getByRole("button", { name: "Voltar para CPF e PIN" }));
    expect(screen.queryByLabelText("Código de 6 dígitos")).not.toBeInTheDocument();
    expect(screen.queryByRole("alert")).not.toBeInTheDocument();
    fireEvent.click(
      screen.getByRole("button", { name: "Receber código no WhatsApp e criar novo PIN" }),
    );
    fireEvent.click(screen.getByRole("button", { name: "Receber código no WhatsApp" }));
    await waitFor(() =>
      expect(mocks.patientAuthRequest).toHaveBeenNthCalledWith(3, "/otp/request", {
        identifier: "52998224725",
      }),
    );
    expect(await screen.findByLabelText("Código de 6 dígitos")).toHaveValue("");
  });

  it("resets a forgotten PIN: WhatsApp code to the registered number, then a new PIN", async () => {
    const view = renderLogin();
    fireEvent.click(
      screen.getByRole("button", { name: "Receber código no WhatsApp e criar novo PIN" }),
    );
    expect(screen.getByRole("heading", { name: "Esqueci meu PIN" })).toBeInTheDocument();
    fireEvent.change(screen.getByLabelText("CPF"), { target: { value: "52998224725" } });
    fireEvent.click(screen.getByRole("button", { name: "Receber código no WhatsApp" }));
    fireEvent.change(await screen.findByLabelText("Código de 6 dígitos"), {
      target: { value: "123456" },
    });
    fireEvent.click(screen.getByRole("button", { name: "Confirmar código" }));
    await waitFor(() => expect(mocks.auth.accept).toHaveBeenCalledOnce());
    // The provider now reports the authenticated account, which already has a PIN.
    mocks.auth.session = mocks.auth.accept.mock.calls[0][0] as PatientSession;
    view.rerender(loginTree());
    expect(await screen.findByRole("heading", { name: "Crie um novo PIN" })).toBeInTheDocument();
    expect(screen.getByText(/outros aparelhos/)).toBeInTheDocument();
    fireEvent.change(screen.getByLabelText("PIN de 4 números"), { target: { value: "5307" } });
    fireEvent.change(screen.getByLabelText("Repita o PIN"), { target: { value: "5307" } });
    fireEvent.click(screen.getByRole("button", { name: "Salvar PIN" }));
    await waitFor(() =>
      expect(mocks.patientAuthRequest).toHaveBeenCalledWith("/pin", {
        pin: "5307",
        confirmation: "5307",
      }),
    );
  });

  it("offers a neutral patient-registration fallback after OTP verification fails", async () => {
    mocks.patientAuthRequest
      .mockResolvedValueOnce({ ok: true, message: "neutral" })
      .mockRejectedValueOnce(new Error("authentication_required"));
    renderLogin();
    requestWhatsAppCode();
    fireEvent.change(await screen.findByLabelText("Código de 6 dígitos"), {
      target: { value: "123456" },
    });
    fireEvent.click(screen.getByRole("button", { name: "Confirmar código" }));

    expect(await screen.findByRole("alert")).toHaveTextContent("Código incorreto");
    expect(screen.queryByText(/CPF não cadastrado/i)).not.toBeInTheDocument();
    fireEvent.click(screen.getByRole("button", { name: "Primeiro acesso: criar meu cadastro" }));
    await expectSignupWithCpf("529.982.247-25");
    expect(mocks.patientAuthRequest).not.toHaveBeenCalledWith(
      "/registration/complete",
      expect.anything(),
    );
  });

  it("offers a neutral patient-registration fallback when the WhatsApp request fails", async () => {
    mocks.patientAuthRequest.mockRejectedValueOnce(new Error("otp_delivery_unavailable"));
    renderLogin();
    requestWhatsAppCode();
    expect(await screen.findByRole("alert")).toHaveTextContent("Não foi possível enviar o código");
    fireEvent.click(
      await screen.findByRole("button", {
        name: "Primeiro acesso: criar meu cadastro",
      }),
    );
    await expectSignupWithCpf("529.982.247-25");
  });

  it("rejects an invalid CPF before sending anything", async () => {
    renderLogin();
    fireEvent.change(screen.getByLabelText("CPF"), { target: { value: "11111111111" } });
    fireEvent.change(screen.getByLabelText("PIN de 4 números"), { target: { value: "0583" } });
    fireEvent.click(screen.getByRole("button", { name: "Entrar" }));
    expect(await screen.findByRole("alert")).toHaveTextContent("CPF válido");
    expect(mocks.patientAuthRequest).not.toHaveBeenCalled();
  });

  it("asks a first-access account to create its four-digit PIN before continuing", () => {
    mocks.auth.session = {
      enabled: true,
      state: "authenticated",
      pinConfigured: false,
      user: {
        id: "synthetic-user",
        fullName: "Synthetic Patient",
        user_metadata: { full_name: "Synthetic Patient" },
      },
    };
    renderLogin();
    expect(screen.getByRole("button", { name: "Salvar PIN" })).toBeInTheDocument();
    expect(screen.getByText(/Para finalizar seu primeiro acesso/)).toBeInTheDocument();
    expect(screen.getByRole("heading", { name: "Acesso confirmado" })).toBeInTheDocument();
    expect(screen.getByText(/em qualquer aparelho/)).toBeInTheDocument();
    expect(mocks.patientAuthRequest).not.toHaveBeenCalled();
  });

  it("offers a new WhatsApp code when the confirmation behind PIN creation expired", async () => {
    mocks.auth.session = {
      enabled: true,
      state: "authenticated",
      pinConfigured: false,
      user: {
        id: "synthetic-user",
        fullName: "Synthetic Patient",
        user_metadata: { full_name: "Synthetic Patient" },
      },
    };
    mocks.patientAuthRequest.mockRejectedValueOnce(new Error("authentication_required"));
    renderLogin();
    fireEvent.change(screen.getByLabelText("PIN de 4 números"), { target: { value: "5307" } });
    fireEvent.change(screen.getByLabelText("Repita o PIN"), { target: { value: "5307" } });
    fireEvent.click(screen.getByRole("button", { name: "Salvar PIN" }));
    expect(await screen.findByRole("alert")).toHaveTextContent("vale por 10 minutos");
    fireEvent.click(screen.getByRole("button", { name: "Receber novo código no WhatsApp" }));
    expect(mocks.auth.signOut).toHaveBeenCalledOnce();
  });

  it("says the system is unstable instead of blaming the typed data", async () => {
    mocks.patientAuthRequest.mockRejectedValueOnce(new Error("patient_auth_unavailable"));
    renderLogin();
    fireEvent.change(screen.getByLabelText("CPF"), { target: { value: "52998224725" } });
    fireEvent.change(screen.getByLabelText("PIN de 4 números"), { target: { value: "0583" } });
    fireEvent.click(screen.getByRole("button", { name: "Entrar" }));
    expect(await screen.findByRole("alert")).toHaveTextContent("O sistema está instável agora");
  });

  it("keeps new self-registration passwordless and presents six-digit phone confirmation", async () => {
    mocks.patientAuthRequest.mockResolvedValue({ challenge: "synthetic-challenge" });
    renderLogin();
    openSignup();
    await fillSignupWizard({ name: "Synthetic Patient", cpf: "52998224725", phone: "41999998888" });

    expect(await screen.findByLabelText("Código de 6 dígitos")).toBeInTheDocument();
    expect(screen.queryByLabelText(/senha/i)).not.toBeInTheDocument();
    expect(mocks.patientAuthRequest).toHaveBeenCalledWith(
      "/registration/start",
      expect.objectContaining({
        fullName: "Synthetic Patient",
        cpf: "52998224725",
        phone: "41999998888",
        consentAccepted: true,
      }),
    );
  });

  it("returns a cancelled signup to the initial choices", async () => {
    renderLogin();
    openSignup();
    // "Voltar" on the first question leaves the sign-up.
    fireEvent.click(screen.getByRole("button", { name: "Voltar" }));
    expect(screen.getByRole("button", { name: "Já sou cliente" })).toBeInTheDocument();
    expect(screen.getByRole("button", { name: "Quero ser cliente" })).toBeInTheDocument();
    expect(mocks.patientAuthRequest).not.toHaveBeenCalled();
  });

  it("from registration existing access uses the login WhatsApp code instead of registration", async () => {
    mocks.patientAuthRequest.mockResolvedValue({ challenge: "synthetic-challenge" });
    renderLogin();
    openSignup();
    chooseKind();
    fireEvent.change(await screen.findByLabelText("Nome completo"), {
      target: { value: "Synthetic Patient" },
    });

    fireEvent.click(screen.getByRole("button", { name: "Já tenho cadastro: entrar com código" }));

    expect(screen.getByLabelText("CPF")).toHaveValue("");
    expect(mocks.patientAuthRequest).not.toHaveBeenCalled();
    fireEvent.change(screen.getByLabelText("CPF"), { target: { value: "52998224725" } });
    fireEvent.click(screen.getByRole("button", { name: "Receber código no WhatsApp" }));

    await waitFor(() =>
      expect(mocks.patientAuthRequest).toHaveBeenCalledWith("/otp/request", {
        identifier: "52998224725",
      }),
    );
    expect(await screen.findByLabelText("Código de 6 dígitos")).toBeInTheDocument();
    expect(mocks.patientAuthRequest).not.toHaveBeenCalledWith(
      "/registration/start",
      expect.anything(),
    );
  });

  describe("Trocar PIN from the portal", () => {
    const changeTree = () => (
      <MemoryRouter initialEntries={[{ pathname: "/login", state: { changePin: true } }]}>
        <Routes>
          <Route path="/login" element={<PatientNativeLogin />} />
          <Route path="/cliente/saude" element={<p>synthetic portal</p>} />
        </Routes>
      </MemoryRouter>
    );

    beforeEach(() => {
      mocks.auth.session = { enabled: true, state: "authenticated", pinConfigured: true };
    });

    it("asks for the WhatsApp code first, then for the new PIN", async () => {
      render(changeTree());
      expect(screen.getByRole("heading", { name: "Trocar PIN" })).toBeInTheDocument();
      expect(screen.queryByText("synthetic portal")).not.toBeInTheDocument();
      expect(
        screen.queryByRole("button", { name: "Primeiro acesso: criar meu cadastro" }),
      ).not.toBeInTheDocument();

      mocks.patientAuthRequest.mockResolvedValueOnce({ ok: true });
      fireEvent.change(screen.getByLabelText("CPF"), { target: { value: "52998224725" } });
      fireEvent.click(screen.getByRole("button", { name: "Receber código no WhatsApp" }));
      fireEvent.change(await screen.findByLabelText("Código de 6 dígitos"), {
        target: { value: "123456" },
      });
      fireEvent.click(screen.getByRole("button", { name: "Confirmar código" }));

      await waitFor(() =>
        expect(mocks.patientAuthRequest).toHaveBeenCalledWith("/otp/verify", {
          code: "123456",
          cpf: "52998224725",
        }),
      );
      expect(await screen.findByText("Identidade confirmada")).toBeInTheDocument();
      expect(screen.getByLabelText("Repita o PIN")).toBeInTheDocument();
      expect(mocks.patientAuthRequest).not.toHaveBeenCalledWith("/pin", expect.anything());
    });

    it("goes back to the portal without changing anything", () => {
      render(changeTree());
      fireEvent.click(screen.getByRole("button", { name: "Manter o PIN atual" }));
      expect(screen.getByText("synthetic portal")).toBeInTheDocument();
      expect(mocks.patientAuthRequest).not.toHaveBeenCalled();
    });
  });
});

describe("sign-up link from the public plans page", () => {
  beforeEach(() => {
    mocks.auth.session = { enabled: true, state: "anonymous" };
  });
  it("opens “Quero ser cliente” directly for /login?cadastro=1", () => {
    render(
      <MemoryRouter initialEntries={["/login?cadastro=1&plano=DUAL"]}>
        <PatientNativeLogin />
      </MemoryRouter>,
    );
    expect(screen.queryByRole("button", { name: "Já sou cliente" })).not.toBeInTheDocument();
    expect(screen.getByLabelText(/Pessoa física/)).toBeInTheDocument();
  });
  it("fills CPF and name typed on the WhatsApp first-access link", async () => {
    cleanup();
    window.sessionStorage.setItem(
      "eva-patient-signup-prefill",
      JSON.stringify({ cpf: "52998224725", fullName: "Maria da Silva" }),
    );
    render(
      <MemoryRouter initialEntries={["/login?cadastro=1"]}>
        <PatientNativeLogin />
      </MemoryRouter>,
    );
    chooseKind();
    expect(await screen.findByLabelText("Nome completo")).toHaveValue("Maria da Silva");
    fireEvent.click(screen.getByRole("button", { name: "Continuar" }));
    expect(await screen.findByLabelText("CPF")).toHaveValue("529.982.247-25");
    window.sessionStorage.clear();
  });
});
