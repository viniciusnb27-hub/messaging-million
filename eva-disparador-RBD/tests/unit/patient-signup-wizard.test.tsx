import { act, cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import type { PatientSession } from "@/hooks/usePatientAuth";
import PatientSignupWizard from "@/components/patient/PatientSignupWizard";
import { PATIENT_PRIVACY_POLICY } from "@/lib/patient-privacy-policy";
import { PATIENT_TERMS_OF_USE } from "@/lib/patient-terms-of-use";
import {
  answerCpf,
  createSignupPin,
  answerName,
  answerPhone,
  chooseKind,
  continueStep,
  sendFromReview,
  typeSignupCode,
} from "./patient-signup-steps";

const mocks = vi.hoisted(() => ({
  auth: {
    session: { enabled: true, state: "anonymous" as const } as PatientSession,
    refresh: vi.fn(),
    accept: vi.fn(),
    lock: vi.fn(),
    signOut: vi.fn(),
  },
  patientAuthRequest: vi.fn(),
  patientDataRequest: vi.fn(),
}));
vi.mock("@/hooks/usePatientAuth", () => ({ usePatientAuth: () => mocks.auth }));
vi.mock("@/lib/patient-auth-client", () => ({
  patientAuthRequest: mocks.patientAuthRequest,
  patientDataRequest: mocks.patientDataRequest,
}));

const reference = {
  cnpj: "11222333000181",
  companyName: "Empresa Exemplo Ltda",
  tradeName: "Exemplo",
  address: "Rua Um, 10",
  municipality: "Curitiba",
  uf: "PR",
  cep: "80000000",
  source: "YATTA_COFRE_CNPJ",
  referenceOnly: true,
};
const signedIn: PatientSession & { completed: true } = {
  completed: true,
  enabled: true,
  state: "authenticated",
  pinConfigured: false,
  user: {
    id: "synthetic",
    fullName: "Maria Exemplo",
    user_metadata: { full_name: "Maria Exemplo" },
  },
};

const handlers = {
  onCancel: vi.fn(),
  onExistingAccess: vi.fn(),
  onStarted: vi.fn(),
  onFinished: vi.fn(),
  onPinCodeExpired: vi.fn(),
};
function renderWizard(props: Partial<Parameters<typeof PatientSignupWizard>[0]> = {}) {
  return render(<PatientSignupWizard {...handlers} {...props} />);
}
function openCompany() {
  chooseKind(true);
}

beforeEach(() => {
  mocks.auth.session = { enabled: true, state: "anonymous" };
  mocks.auth.accept.mockReset().mockImplementation((session: PatientSession) => {
    mocks.auth.session = session;
  });
  mocks.patientAuthRequest.mockReset();
  mocks.patientDataRequest.mockReset();
  Object.values(handlers).forEach((handler) => handler.mockReset());
});
afterEach(() => {
  cleanup();
  vi.unstubAllGlobals();
  vi.restoreAllMocks();
});

describe("PatientSignupWizard: one question per step", () => {
  it("shows the step, goes back, and keeps every answer", async () => {
    renderWizard();
    expect(screen.getByText("Passo 1 de 9")).toBeInTheDocument();
    expect(screen.getByRole("heading", { name: "Para quem é o cadastro?" })).toBeInTheDocument();
    chooseKind();
    expect(screen.getByText("Passo 2 de 9")).toBeInTheDocument();
    await answerName("Maria   Exemplo ");
    await answerCpf("52998224725");
    fireEvent.click(screen.getByRole("button", { name: "Voltar" }));
    expect(await screen.findByLabelText("CPF")).toHaveValue("529.982.247-25");
    fireEvent.click(screen.getByRole("button", { name: "Voltar" }));
    expect(await screen.findByLabelText("Nome completo")).toHaveValue("Maria Exemplo");
    fireEvent.click(screen.getByRole("button", { name: "Voltar" }));
    fireEvent.click(screen.getByRole("button", { name: "Voltar" }));
    expect(handlers.onCancel).toHaveBeenCalledTimes(1);
    expect(mocks.patientAuthRequest).not.toHaveBeenCalled();
  });

  it("the phone's Back button goes one step back and keeps the answers", async () => {
    renderWizard();
    chooseKind();
    await answerName("Maria Exemplo");
    await answerCpf("52998224725");
    expect(window.history.state?.evaSignupStep).toBe(true);
    act(() => {
      window.dispatchEvent(new PopStateEvent("popstate"));
    });
    expect(await screen.findByLabelText("CPF")).toHaveValue("529.982.247-25");
    act(() => {
      window.dispatchEvent(new PopStateEvent("popstate"));
    });
    expect(await screen.findByLabelText("Nome completo")).toHaveValue("Maria Exemplo");
    expect(handlers.onCancel).not.toHaveBeenCalled();
  });

  it("refuses each field on its own step, next to the field, before any request", async () => {
    renderWizard();
    chooseKind();
    await answerName("A");
    expect(screen.getByRole("alert")).toHaveTextContent("Informe seu nome completo.");
    expect(screen.getByLabelText("Nome completo")).toHaveAttribute("aria-invalid", "true");
    await answerName("Maria Exemplo");
    await answerCpf("11111111111");
    expect(screen.getByRole("alert")).toHaveTextContent("CPF inválido");
    expect(screen.getByLabelText("CPF")).toHaveAttribute("aria-describedby");
    await answerCpf("52998224725");
    await answerPhone("(41) 3234-5678");
    expect(screen.getByRole("alert")).toHaveTextContent(/telefone fixo/);
    await answerPhone("(41) 9234-5678");
    // The review shows the number the code will go to, with the mobile 9.
    expect(await screen.findByText("(41) 99234-5678")).toBeInTheDocument();
    await sendFromReview(true);
    expect(screen.getByRole("alert")).toHaveTextContent("confirme a autorização");
    expect(mocks.patientAuthRequest).not.toHaveBeenCalled();
  });

  it("sends a server field refusal back to that step", async () => {
    mocks.patientAuthRequest.mockRejectedValueOnce(new Error("registration_phone_invalid"));
    renderWizard();
    chooseKind();
    await answerName("Maria Exemplo");
    await answerCpf("52998224725");
    await answerPhone("41999998888");
    await sendFromReview();
    expect(await screen.findByLabelText("Celular com DDD")).toHaveAttribute("aria-invalid", "true");
    expect(screen.getByRole("alert")).toHaveTextContent("Informe o celular com WhatsApp e DDD");
  });

  it("edits one answer from the review and returns to it", async () => {
    mocks.patientAuthRequest.mockResolvedValue({ challenge: "synthetic.challenge" });
    renderWizard();
    chooseKind();
    await answerName("Maria Exemplo");
    await answerCpf("52998224725");
    await answerPhone("41999998888");
    await screen.findByRole("heading", { name: "Confira seus dados" });
    fireEvent.click(screen.getByRole("button", { name: "Alterar nome" }));
    fireEvent.change(await screen.findByLabelText("Nome completo"), {
      target: { value: "Maria Exemplo Souza" },
    });
    continueStep();
    expect(await screen.findByText("Maria Exemplo Souza")).toBeInTheDocument();
    await sendFromReview();
    await screen.findByLabelText("Código de 6 dígitos");
    expect(mocks.patientAuthRequest).toHaveBeenCalledWith("/registration/start", {
      fullName: "Maria Exemplo Souza",
      cpf: "52998224725",
      phone: "41999998888",
      consentVersion: "portal-patient-registration-v2",
      consentAccepted: true,
    });
  });

  it("an account with a PIN that came in by the code goes straight to the portal", async () => {
    mocks.patientAuthRequest.mockImplementation(async (path: string) =>
      path === "/registration/start"
        ? { challenge: "synthetic.challenge" }
        : { ...signedIn, pinConfigured: true, existingAccount: true },
    );
    renderWizard();
    chooseKind();
    await answerName("Maria Exemplo");
    await answerCpf("52998224725");
    await answerPhone("41999998888");
    await sendFromReview();
    await screen.findByLabelText("Código de 6 dígitos");
    typeSignupCode("123456");
    await waitFor(() => expect(handlers.onFinished).toHaveBeenCalledTimes(1));
    expect(handlers.onStarted).toHaveBeenCalledTimes(1);
    expect(mocks.patientDataRequest).not.toHaveBeenCalled();
  });

  it.each([
    [
      { outcome: "GRANTED", status: "ATIVA", effectiveStatus: "ATIVA" },
      "Sua primeira consulta grátis está liberada.",
    ],
    [{ outcome: "SKIPPED", skipReason: "PROVIDER_PATIENT" }, /Seu acesso ao portal está pronto/],
    [{ outcome: "DISABLED" }, /Seu acesso ao portal está pronto/],
  ])("ends signed in and says what the trial answer %o allows", async (trial, text) => {
    mocks.patientAuthRequest.mockImplementation(async (path: string) =>
      path === "/registration/start"
        ? { challenge: "synthetic.challenge" }
        : path === "/registration/complete"
          ? signedIn
          : { ...signedIn, pinConfigured: true },
    );
    // Política and Termos already accepted: their steps pass on their own.
    mocks.patientDataRequest.mockImplementation(async (_kind: string, name: string) =>
      name === "eva_patient_clinic_trial_signup_grant"
        ? trial
        : name === "eva_patient_privacy_policy_status"
          ? { accepted: true, ...PATIENT_PRIVACY_POLICY }
          : { accepted: true, ...PATIENT_TERMS_OF_USE },
    );
    renderWizard();
    chooseKind();
    await answerName("Maria Exemplo");
    await answerCpf("52998224725");
    await answerPhone("41999998888");
    await sendFromReview();
    await screen.findByLabelText("Código de 6 dígitos");
    typeSignupCode("123456");
    await createSignupPin("4826");
    // The "done" step first renders with the trial not yet asked (same text as
    // DISABLED/SKIPPED); wait for the request and for "loading" to end.
    await waitFor(() =>
      expect(
        mocks.patientDataRequest.mock.calls.filter(
          ([, name]) => name === "eva_patient_clinic_trial_signup_grant",
        ),
      ).toHaveLength(1),
    );
    await waitFor(() =>
      expect(screen.queryByText("Liberando sua primeira consulta grátis…")).not.toBeInTheDocument(),
    );
    expect(await screen.findByText(text)).toBeInTheDocument();
    expect(screen.getByRole("heading", { name: "Tudo pronto, Maria!" })).toBeInTheDocument();
    expect(screen.getByText("Cadastro concluído")).toBeInTheDocument();
    expect(
      mocks.patientDataRequest.mock.calls.filter(
        ([, name]) => name === "eva_patient_clinic_trial_signup_grant",
      ),
    ).toHaveLength(1);
    fireEvent.click(screen.getByRole("button", { name: "Entrar no portal" }));
    expect(handlers.onFinished).toHaveBeenCalledTimes(1);
    // No step of the finished sign-up goes back.
    expect(screen.queryByRole("button", { name: "Voltar" })).not.toBeInTheDocument();
  });
});

describe("PatientSignupWizard: Pessoa jurídica", () => {
  it("gathers company data only after review and confirmation, then the responsible person", async () => {
    mocks.patientAuthRequest.mockImplementation(async (path: string) =>
      path === "/registration/start"
        ? { challenge: "synthetic.challenge" }
        : { ...signedIn, companyRequest: { status: "PENDING_DOCUMENTS" } },
    );
    const fetchMock = vi.fn().mockResolvedValue(Response.json({ reference }));
    vi.stubGlobal("fetch", fetchMock);
    renderWizard();

    openCompany();
    fireEvent.change(screen.getByLabelText("CNPJ"), { target: { value: "11222333000181" } });
    await waitFor(() =>
      expect(fetchMock).toHaveBeenCalledWith(
        "/api/patient-auth/company/lookup",
        expect.objectContaining({ body: JSON.stringify({ cnpj: "11222333000181" }) }),
      ),
    );
    expect(await screen.findByLabelText("Razão social")).toHaveValue("Empresa Exemplo Ltda");
    expect(screen.queryByLabelText("Nome completo")).not.toBeInTheDocument();
    fireEvent.click(screen.getByRole("button", { name: "Editar" }));
    fireEvent.change(screen.getByLabelText("Razão social"), {
      target: { value: "Nome informado pela responsável Ltda" },
    });
    expect(screen.getAllByText(/informado por você/i).length).toBeGreaterThan(1);
    fireEvent.click(screen.getByRole("button", { name: "Confirmar dados editados" }));
    fireEvent.click(screen.getByRole("button", { name: "Avançar" }));

    await answerName("Maria Exemplo");
    await answerCpf("52998224725", "CPF do responsável pelo cadastro");
    await answerPhone("41999998888");
    expect(await screen.findByText("Nome informado pela responsável Ltda")).toBeInTheDocument();
    await sendFromReview();
    await screen.findByLabelText("Código de 6 dígitos");
    expect(mocks.patientAuthRequest.mock.calls[0][1]).not.toHaveProperty("companyCnpj");

    typeSignupCode("123456");
    await waitFor(() =>
      expect(mocks.patientAuthRequest).toHaveBeenCalledWith(
        "/registration/complete",
        expect.objectContaining({
          cpf: "52998224725",
          otp: "123456",
          challenge: "synthetic.challenge",
          companyCnpj: "11222333000181",
          companyDetails: {
            companyName: "Nome informado pela responsável Ltda",
            tradeName: "Exemplo",
            address: "Rua Um, 10",
            municipality: "Curitiba",
            uf: "PR",
            cep: "80000000",
          },
        }),
      ),
    );
    expect(await screen.findByRole("status")).toHaveTextContent("não está aprovada");
    expect(screen.getByRole("heading", { name: "Crie seu PIN de acesso" })).toBeInTheDocument();
  });

  it("says when the CNPJ lookup is rate limited", async () => {
    vi.stubGlobal(
      "fetch",
      vi
        .fn()
        .mockResolvedValue(Response.json({ error: "company_lookup_limited" }, { status: 429 })),
    );
    renderWizard();
    openCompany();
    fireEvent.change(screen.getByLabelText("CNPJ"), { target: { value: "11222333000181" } });
    expect(await screen.findByText(/Muitas consultas de CNPJ seguidas/)).toBeInTheDocument();
  });

  it("gives up a stalled CNPJ lookup after 20 seconds instead of spinning forever", async () => {
    vi.useFakeTimers({ toFake: ["setTimeout", "clearTimeout"] });
    try {
      vi.stubGlobal(
        "fetch",
        vi.fn(
          (_url: string, init: RequestInit) =>
            new Promise((_resolve, reject) =>
              init.signal?.addEventListener("abort", () =>
                reject(new DOMException("aborted", "AbortError")),
              ),
            ),
        ),
      );
      renderWizard();
      openCompany();
      fireEvent.change(screen.getByLabelText("CNPJ"), { target: { value: "11222333000181" } });
      await act(async () => {
        await vi.advanceTimersByTimeAsync(21_000);
      });
      expect(screen.getByText(/demorou demais/)).toBeInTheDocument();
    } finally {
      vi.useRealTimers();
    }
  });

  it.each([
    { ...reference, cnpj: "00000000000000" },
    { ...reference, source: "USER_INPUT" },
    { ...reference, referenceOnly: false },
  ])(
    "rejects lookup result that does not attest the requested reference source: %o",
    async (badReference) => {
      vi.stubGlobal("fetch", vi.fn().mockResolvedValue(Response.json({ reference: badReference })));
      renderWizard();
      openCompany();
      fireEvent.change(screen.getByLabelText("CNPJ"), { target: { value: "11222333000181" } });
      expect(await screen.findByRole("alert")).toHaveTextContent(
        "Não foi possível consultar o CNPJ",
      );
      expect(screen.queryByLabelText("Nome completo")).not.toBeInTheDocument();
    },
  );

  it("aborts an obsolete lookup when the patient goes back and picks Pessoa física", async () => {
    let release!: (response: Response) => void;
    const fetchMock = vi.fn(
      (_input: string, init: RequestInit) =>
        new Promise<Response>((resolve) => {
          init.signal?.addEventListener(
            "abort",
            () => resolve(Response.json({ error: "aborted" })),
            { once: true },
          );
          release = resolve;
        }),
    );
    vi.stubGlobal("fetch", fetchMock);
    renderWizard();
    openCompany();
    fireEvent.change(screen.getByLabelText("CNPJ"), { target: { value: "11222333000181" } });
    await waitFor(() => expect(fetchMock).toHaveBeenCalledTimes(1));
    const firstSignal = fetchMock.mock.calls[0][1].signal;
    fireEvent.click(screen.getByRole("button", { name: "Voltar" }));
    fireEvent.click(screen.getByLabelText(/Pessoa física/));
    expect(firstSignal?.aborted).toBe(true);
    await act(async () => release(Response.json({ reference })));
    expect(screen.queryByText("Empresa Exemplo Ltda")).not.toBeInTheDocument();
  });

  it("keeps invalid edited company details from advancing", async () => {
    vi.stubGlobal("fetch", vi.fn().mockResolvedValue(Response.json({ reference })));
    renderWizard();
    openCompany();
    fireEvent.change(screen.getByLabelText("CNPJ"), { target: { value: "11222333000181" } });
    await screen.findByLabelText("Razão social");
    fireEvent.click(screen.getByRole("button", { name: "Editar" }));
    fireEvent.change(screen.getByLabelText("UF"), { target: { value: "pr" } });
    fireEvent.click(screen.getByRole("button", { name: "Confirmar dados editados" }));
    expect(await screen.findByRole("alert")).toHaveTextContent("Confira a razão social, UF e CEP");
    expect(screen.queryByRole("button", { name: "Avançar" })).not.toBeInTheDocument();
    expect(screen.queryByLabelText("Nome completo")).not.toBeInTheDocument();
  });
});
