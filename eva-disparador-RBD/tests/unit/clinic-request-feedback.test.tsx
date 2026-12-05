import { cleanup, fireEvent, render, screen, waitFor, within } from "@testing-library/react";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { MemoryRouter } from "react-router-dom";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import ClientHealthPortalPage from "@/pages/ClientHealthPortalPage";
import { recheckClientAppointment } from "@/lib/eva/clinic-client";

const mocks = vi.hoisted(() => ({ rpc: vi.fn(), invoke: vi.fn(), signOut: vi.fn() }));
vi.mock("@/integrations/supabase/client", () => ({
  supabase: { rpc: mocks.rpc, functions: { invoke: mocks.invoke } },
}));
vi.mock("@/lib/eva/operating-core", () => ({
  fetchEvaProductByCode: vi.fn(async () => ({ id: "product", code: "MOBIMEDICAL" })),
}));
vi.mock("@/hooks/useAuth", () => ({
  useAuth: () => ({ user: { id: "user" }, signOut: mocks.signOut }),
}));

beforeEach(() => {
  window.localStorage.setItem("eva:selected-empresa:user", "company");
  mocks.rpc.mockImplementation(async (name: string) => ({
    data:
      name === "eva_clinic_patient_self_context"
        ? { contexts: [], externalEffects: false }
        : name === "eva_my_operations"
          ? [{ empresa_id: "company" }]
          : name === "eva_patient_portal_self_registration_status"
            ? { accountOnly: false, clinicLinkPending: false, externalEffects: false }
            : name === "eva_clinic_patient_readiness"
              ? {
                  status: "READY_TO_REQUEST",
                  authLinked: true,
                  identityPresent: true,
                  providerVerified: true,
                  trialAvailable: false,
                  paidBenefitRecorded: true,
                  canRequest: true,
                  externalEffects: false,
                }
              : name === "eva_client_health_snapshot"
                ? {
                    empresaId: "company",
                    productId: "product",
                    accessRole: "HOLDER",
                    canViewPayments: true,
                    beneficiaryClientId: "patient",
                    responsibleClientId: "patient",
                    relationships: [],
                    entitlements: [{ status: "ACTIVE", entitlement_type: "PA" }],
                    appointmentRequests: [],
                    appointments: [],
                  }
                : name === "eva_client_payment_snapshot"
                  ? {
                      snapshotClass: "EVA_CLIENT_PAYMENTS",
                      empresaId: "company",
                      productId: "product",
                      responsibleClientId: "patient",
                      open: [],
                      paid: [],
                      externalEffects: false,
                      generatedAt: "2026-09-14T00:00:00.000Z",
                    }
                  : { request: { status: "AWAITING_PROVIDER_RECHECK" } },
    error: null,
  }));
  mocks.invoke.mockImplementation(async (name, { body }) => ({
    error: null,
    data: {
      ...(name === "eva-clinic-patient-onboarding" && body.action === "context"
        ? { contexts: [], externalEffects: false }
        : {}),
      ok: name === "eva-clinic-emergency-session" ? false : true,
      status: name === "eva-clinic-emergency-session" ? "IN_PROGRESS" : undefined,
      result:
        body.action === "specialties"
          ? [
              { id: "1", name: "Cardiologia" },
              { id: "2", name: "Clínica médica" },
            ]
          : body.action === "business_days"
            ? ["2026-10-01"]
            : body.action === "doctors"
              ? [{ id: "7", name: "Profissional de teste", is_real: true }]
              : ["10:00"],
    },
  }));
});

function expectNoPatientOnboardingInvocation() {
  expect(mocks.invoke.mock.calls.some(([name]) => name === "eva-clinic-patient-onboarding")).toBe(
    false,
  );
}

function expectOnlyReadClinicCalls() {
  expect(
    mocks.invoke.mock.calls.every(
      ([name, input]) =>
        name === "eva-clinic-catalog" ||
        (name === "eva-clinic-patient-onboarding" && input?.body?.action === "context"),
    ),
  ).toBe(true);
}
afterEach(() => {
  cleanup();
  window.localStorage.clear();
  vi.resetAllMocks();
});

function renderPortal(initialEntries = ["/"]) {
  const client = new QueryClient({
    defaultOptions: { queries: { retry: false }, mutations: { retry: 3, retryDelay: 0 } },
  });
  render(
    <MemoryRouter initialEntries={initialEntries}>
      <QueryClientProvider client={client}>
        <ClientHealthPortalPage />
      </QueryClientProvider>
    </MemoryRouter>,
  );
}

function holderChoice() {
  return within(screen.getByRole("group", { name: "Quem vai ser atendido?" })).getByRole("button", {
    name: "Titular",
  });
}

async function openTab(name: "Início" | "Consultas" | "Dependentes" | "Financeiro" | "Perfil") {
  fireEvent.click(await screen.findByRole("button", { name }));
}

async function submit() {
  await openTab("Consultas");
  await waitFor(() =>
    expect(mocks.rpc).toHaveBeenCalledWith("eva_client_health_snapshot", expect.anything()),
  );
  await screen.findByRole("option", { name: "Cardiologia" });
  fireEvent.change(screen.getByLabelText("Especialidade"), {
    target: { value: "1" },
  });
  await screen.findByRole("option", { name: "01/10/2026" });
  fireEvent.change(screen.getByLabelText("Data solicitada"), { target: { value: "2026-10-01" } });
  await screen.findByRole("option", { name: "10:00" });
  fireEvent.change(screen.getByLabelText("Horário solicitado"), { target: { value: "10:00" } });
  await waitFor(() =>
    expect(screen.getByRole("button", { name: "Solicitar consulta" })).toBeEnabled(),
  );
  fireEvent.click(screen.getByRole("button", { name: "Solicitar consulta" }));
}

describe("clinic request feedback", () => {
  it("shows paid coverage before an unused trial, without a free-consultation prompt", async () => {
    const original = mocks.rpc.getMockImplementation()!;
    mocks.rpc.mockImplementation(async (name: string, args: unknown) => {
      const result = await original(name, args);
      return name === "eva_clinic_patient_readiness"
        ? { ...result, data: { ...result.data, trialAvailable: true, paidBenefitRecorded: true } }
        : result;
    });
    renderPortal();
    expect(await screen.findByRole("button", { name: "Iniciar pronto atendimento" })).toBeEnabled();
    expect(screen.getByText("Pronto atendimento disponível no plano")).toBeInTheDocument();
    expect(
      screen.queryByRole("button", { name: "Fazer primeira consulta gratuita" }),
    ).not.toBeInTheDocument();
    expect(screen.queryByText("Uma consulta gratuita")).not.toBeInTheDocument();
    expect(screen.queryByText(/Ilimitado/)).not.toBeInTheDocument();
  });

  it("lets a covered dependent request only their own paid P.A.", async () => {
    const original = mocks.rpc.getMockImplementation()!;
    mocks.rpc.mockImplementation(async (name: string, args: unknown) => {
      if (name === "eva_clinic_patient_self_context")
        return {
          data: {
            contexts: [
              { empresaId: "company", productId: "product", beneficiaryClientId: "dependent" },
            ],
            externalEffects: false,
          },
          error: null,
        };
      const result = await original(name, args);
      if (name === "eva_client_health_snapshot")
        return {
          ...result,
          data: {
            ...result.data,
            accessRole: "DEPENDENT",
            beneficiaryClientId: "dependent",
            responsibleClientId: "holder",
            canViewPayments: false,
          },
        };
      if (name === "eva_clinic_patient_readiness")
        return {
          ...result,
          data: {
            ...result.data,
            beneficiaryClientId: "dependent",
            paidBenefitRecorded: true,
            trialAvailable: true,
          },
        };
      return result;
    });
    renderPortal();
    fireEvent.click(await screen.findByRole("button", { name: "Iniciar pronto atendimento" }));
    await waitFor(() =>
      expect(mocks.invoke).toHaveBeenCalledWith("eva-clinic-emergency-session", {
        body: {
          empresa_id: "company",
          product_id: "product",
          beneficiary_client_id: "dependent",
          idempotency_key: expect.any(String),
        },
      }),
    );
    expect(
      screen.queryByRole("button", { name: "Fazer primeira consulta gratuita" }),
    ).not.toBeInTheDocument();
    expect(mocks.rpc.mock.calls.some(([name]) => name === "eva_client_payment_snapshot")).toBe(
      false,
    );
  });

  it("does not advertise a new P.A. when both server-derived benefits are unavailable", async () => {
    const original = mocks.rpc.getMockImplementation()!;
    mocks.rpc.mockImplementation(async (name: string, args: unknown) => {
      const result = await original(name, args);
      return name === "eva_clinic_patient_readiness"
        ? {
            ...result,
            data: {
              ...result.data,
              status: "PAYMENT_REQUIRED",
              paidBenefitRecorded: false,
              trialAvailable: false,
              sessionStatus: null,
              canRequest: false,
            },
          }
        : result;
    });
    renderPortal();
    expect(await screen.findByText("Benefício ainda não disponível")).toBeInTheDocument();
    await waitFor(() =>
      expect(mocks.rpc).toHaveBeenCalledWith("eva_clinic_patient_readiness", expect.anything()),
    );
    expect(
      screen.queryByRole("button", { name: /pronto atendimento|consulta gratuita/i }),
    ).not.toBeInTheDocument();
    expect(mocks.invoke.mock.calls.some(([name]) => name === "eva-clinic-emergency-session")).toBe(
      false,
    );
  });

  it("reopens an existing active session without requiring a new paid quota or trial", async () => {
    const original = mocks.rpc.getMockImplementation()!;
    mocks.rpc.mockImplementation(async (name: string, args: unknown) => {
      const result = await original(name, args);
      return name === "eva_clinic_patient_readiness"
        ? {
            ...result,
            data: {
              ...result.data,
              paidBenefitRecorded: false,
              trialAvailable: false,
              sessionStatus: "ACTIVE",
              canRequest: true,
            },
          }
        : result;
    });
    renderPortal();
    const button = await screen.findByRole("button", { name: "Continuar pronto atendimento" });
    expect(button).toBeEnabled();
    expect(screen.getByText("Continue seu pronto atendimento")).toBeInTheDocument();
    fireEvent.click(button);
    await waitFor(() =>
      expect(mocks.invoke).toHaveBeenCalledWith("eva-clinic-emergency-session", expect.anything()),
    );
  });

  it("starts in light theme regardless of the legacy EVA theme and persists patient theme changes", async () => {
    window.localStorage.setItem("eva-theme-v3", "dark");
    window.localStorage.removeItem("mobimedical-patient-theme");
    renderPortal();
    expect(await screen.findByRole("button", { name: "Ativar tema escuro" })).toBeInTheDocument();
    expect(document.querySelector(".patient-portal")).toHaveClass("patient-light");
    fireEvent.click(screen.getByRole("button", { name: "Ativar tema escuro" }));
    expect(screen.getByRole("button", { name: "Ativar tema claro" })).toBeInTheDocument();
    expect(window.localStorage.getItem("mobimedical-patient-theme")).toBe("dark");
    fireEvent.click(screen.getByRole("button", { name: "Ativar tema claro" }));
    expect(window.localStorage.getItem("mobimedical-patient-theme")).toBe("light");
  });

  it.each([
    ["CANCELED", "consulta foi cancelada", "solicite um novo atendimento"],
    ["COMPLETED", "Recebemos o retorno do serviço", "confirmar a conclusão"],
  ])(
    "shows a display-only %s callback without performing writes",
    async (status, first, second) => {
      renderPortal([`/cliente/saude?consultation_code=PA123&status=${status}`]);
      expect(await screen.findByRole("status")).toHaveTextContent(first);
      expect(screen.getByRole("status")).toHaveTextContent(second);
      expect(mocks.rpc.mock.calls.some(([name]) => name === "eva_clinic_appointment_request")).toBe(
        false,
      );
      expect(mocks.invoke).not.toHaveBeenCalled();
    },
  );

  it("opens on the pronto atendimento home and keeps appointment scheduling in its tab", async () => {
    renderPortal();
    expect(await screen.findByRole("heading", { name: "Minha saúde" })).toBeInTheDocument();
    expect(
      screen.getByRole("img", { name: "MobiMedical — Saúde Digital, Cuidado Real" }),
    ).toHaveAttribute("src", "/brand/mobimedical/logo-full.png");
    // The slogan lives in the logo; the page heading no longer repeats it.
    expect(screen.queryByText("Saúde Digital, Cuidado Real")).not.toBeInTheDocument();
    expect(screen.getByRole("heading", { name: "Pronto atendimento." })).toBeInTheDocument();
    // While the access loads the panel says so, never "não disponível" to a covered patient.
    expect(await screen.findByText("Pronto atendimento disponível no plano")).toBeInTheDocument();
    expect(
      screen.queryByRole("button", { name: "Fazer primeira consulta gratuita" }),
    ).not.toBeInTheDocument();
    expect(screen.getByRole("button", { name: "Agendar consulta" })).toBeInTheDocument();
    expect(screen.queryByLabelText("Especialidade")).not.toBeInTheDocument();
    fireEvent.click(screen.getByRole("button", { name: "Agendar consulta" }));
    expect(await screen.findByLabelText("Especialidade")).toBeInTheDocument();
  });

  it("shows account-only pending access without querying clinic benefits, agenda, or provider", async () => {
    const original = mocks.rpc.getMockImplementation()!;
    mocks.rpc.mockImplementation((name: string, args: unknown) =>
      name === "eva_patient_portal_self_registration_status"
        ? Promise.resolve({
            data: { accountOnly: true, clinicLinkPending: true, externalEffects: false },
            error: null,
          })
        : original(name, args),
    );

    renderPortal();
    expect(
      await screen.findByRole("heading", { name: "Seu acesso está pronto" }),
    ).toBeInTheDocument();
    expect(screen.getByText(/Estamos conferindo qual opção está disponível/i)).toBeInTheDocument();
    expect(screen.queryByText(/integração da clínica/i)).not.toBeInTheDocument();
    expect(
      screen.queryByRole("button", { name: "Iniciar pronto atendimento" }),
    ).not.toBeInTheDocument();
    expect(screen.queryByRole("button", { name: "Agendar consulta" })).not.toBeInTheDocument();
    expect(screen.queryByText("Benefícios ativos")).not.toBeInTheDocument();
    expect(
      mocks.rpc.mock.calls.some(([name]) =>
        [
          "eva_my_operations",
          "eva_clinic_patient_readiness",
          "eva_client_health_snapshot",
          "eva_client_payment_snapshot",
        ].includes(name),
      ),
    ).toBe(false);
    expect(mocks.invoke).not.toHaveBeenCalled();

    fireEvent.click(screen.getByRole("button", { name: "Consultas" }));
    expect(
      await screen.findByRole("heading", { name: "Agendamentos ainda indisponíveis" }),
    ).toBeInTheDocument();
    expect(
      screen.getByText(/Ainda não foi possível abrir a agenda para este acesso/i),
    ).toBeInTheDocument();
    expect(screen.queryByLabelText("Especialidade")).not.toBeInTheDocument();

    fireEvent.click(within(screen.getByRole("banner")).getByRole("button", { name: "Meu perfil" }));
    expect(await screen.findByRole("button", { name: "Trocar acesso" })).toBeInTheDocument();
    fireEvent.click(screen.getByRole("button", { name: "Trocar acesso" }));
    await waitFor(() => expect(mocks.signOut).toHaveBeenCalledTimes(1));
  });

  it("keeps account-status provider errors distinct from account-only pending state", async () => {
    const original = mocks.rpc.getMockImplementation()!;
    mocks.rpc.mockImplementation((name: string, args: unknown) =>
      name === "eva_patient_portal_self_registration_status"
        ? Promise.resolve({ data: null, error: { message: "provider lookup unavailable" } })
        : original(name, args),
    );

    renderPortal();
    expect(await screen.findByRole("alert")).toHaveTextContent(
      "Não foi possível conferir seu acesso clínico.",
    );
    expect(
      screen.queryByRole("heading", { name: "Seu acesso está pronto" }),
    ).not.toBeInTheDocument();
    expect(screen.queryByText(/integração da clínica/i)).not.toBeInTheDocument();
    expect(mocks.rpc).not.toHaveBeenCalledWith("eva_my_operations");
    expect(mocks.invoke).not.toHaveBeenCalled();
  });

  it("offers an explicit account switch instead of leaving a previous session ambiguous", async () => {
    renderPortal();
    await openTab("Perfil");
    expect(await screen.findByRole("button", { name: "Trocar acesso" })).toBeEnabled();
    expect(mocks.signOut).not.toHaveBeenCalled();
  });

  it.each([
    ["AUTH_LINK_REQUIRED", "Seu acesso está sendo preparado"],
    ["PROVIDER_VERIFICATION_REQUIRED", "ainda precisa de verificação"],
    ["IDENTITY_REQUIRED", "identificação deste beneficiário"],
  ])("shows actionable %s without invoking a provider", async (status, message) => {
    const original = mocks.rpc.getMockImplementation()!;
    mocks.rpc.mockImplementation((name: string, args: unknown) =>
      name === "eva_clinic_patient_readiness"
        ? Promise.resolve({
            data: {
              status,
              authLinked: status !== "AUTH_LINK_REQUIRED",
              identityPresent: status === "PROVIDER_VERIFICATION_REQUIRED",
              providerVerified: false,
              canRequest: false,
              externalEffects: false,
            },
            error: null,
          })
        : original(name, args),
    );
    renderPortal();
    await openTab("Consultas");
    await openTab("Início");
    await screen.findByText(new RegExp(message));
    await openTab("Consultas");
    expect(screen.getByRole("button", { name: "Solicitar consulta" })).toBeDisabled();
    const emergency = screen.queryByRole("button", { name: "Iniciar pronto atendimento" });
    if (emergency) {
      expect(emergency).toBeDisabled();
      fireEvent.click(emergency);
    }
    // The normal portal is read-only while blocked and never starts the
    // assisted native-patient onboarding flow on its own.
    expectNoPatientOnboardingInvocation();
    if (status === "AUTH_LINK_REQUIRED")
      expect(mocks.rpc.mock.calls.some(([name]) => name === "eva_client_health_snapshot")).toBe(
        false,
      );
  });

  it("shows a skeleton at once and the specialties as soon as they arrive", async () => {
    let release: () => void = () => undefined;
    const base = mocks.invoke.getMockImplementation()!;
    mocks.invoke.mockImplementation(async (name, input) => {
      if (name === "eva-clinic-catalog" && input?.body?.action === "specialties")
        await new Promise<void>((resolve) => {
          release = resolve;
        });
      return base(name, input);
    });
    renderPortal();
    // Pointing at "Consultas" already starts the (non-personal) specialty list.
    const tab = await screen.findByRole("button", { name: "Consultas" });
    fireEvent.pointerEnter(tab);
    await waitFor(
      () =>
        expect(
          mocks.invoke.mock.calls.some(
            ([name, input]) =>
              name === "eva-clinic-catalog" && input?.body?.action === "specialties",
          ),
        ).toBe(true),
      { timeout: 5000 },
    );
    fireEvent.click(tab);
    expect(await screen.findByTestId("patient-specialties-skeleton")).toBeInTheDocument();
    expect(screen.getByRole("option", { name: "Carregando especialidades…" })).toBeInTheDocument();
    release();
    await screen.findByRole("option", { name: "Cardiologia" }, { timeout: 5000 });
    expect(screen.queryByTestId("patient-specialties-skeleton")).toBeNull();
    expect(screen.getByLabelText("Especialidade")).toBeEnabled();
  });

  it("clears downstream selections when the specialty changes", async () => {
    renderPortal();
    await openTab("Consultas");
    // The initial catalog waits for operation, product and health-snapshot queries.
    // Keep the assertion intact while allowing the cold render on a busy runner.
    await screen.findByRole("option", { name: "Cardiologia" }, { timeout: 5000 });
    fireEvent.change(screen.getByLabelText("Especialidade"), { target: { value: "1" } });
    await screen.findByRole("option", { name: "01/10/2026" });
    fireEvent.change(screen.getByLabelText("Data solicitada"), { target: { value: "2026-10-01" } });
    await screen.findByRole("option", { name: "10:00" });
    fireEvent.change(screen.getByLabelText("Horário solicitado"), { target: { value: "10:00" } });
    await screen.findByRole("option", { name: "Profissional de teste" });
    fireEvent.change(screen.getByLabelText("Médico"), { target: { value: "7" } });
    fireEvent.change(screen.getByLabelText("Especialidade"), { target: { value: "2" } });
    expect(screen.getByLabelText("Data solicitada")).toHaveValue("");
    expect(screen.getByLabelText("Horário solicitado")).toHaveValue("");
    expect(screen.queryByLabelText("Médico")).not.toBeInTheDocument();
    expect(screen.getByRole("button", { name: "Solicitar consulta" })).toBeDisabled();
    expect(mocks.rpc.mock.calls.some(([name]) => name === "eva_clinic_appointment_request")).toBe(
      false,
    );
  });

  it("reads the catalog and registers a request without committing a consultation", async () => {
    renderPortal();
    await submit();
    expect(
      await screen.findByText(/Solicitação registrada\. Consulte o estado/),
    ).toBeInTheDocument();
    expect(mocks.rpc).toHaveBeenCalledWith(
      "eva_clinic_appointment_request",
      expect.objectContaining({
        p_empresa_id: "company",
        p_product_id: "product",
        p_beneficiary_client_id: "patient",
        p_specialty: "1",
        p_date: "2026-10-01",
        p_time: "10:00",
        p_doctor: null,
        p_idempotency_key: expect.any(String),
      }),
    );
    expectOnlyReadClinicCalls();
  });

  it("shows mutation failures and overrides automatic retry defaults", async () => {
    const original = mocks.rpc.getMockImplementation()!;
    mocks.rpc.mockImplementation((name: string, args: unknown) =>
      name === "eva_clinic_appointment_request"
        ? Promise.resolve({
            data: null,
            error: { message: "internal detail: private.clinic_patient_records constraint failed" },
          })
        : original(name, args),
    );
    renderPortal();
    await submit();
    expect(await screen.findByRole("alert")).toHaveTextContent(
      "Não foi possível registrar a solicitação",
    );
    expect(screen.queryByText(/private\.clinic_patient_records/)).not.toBeInTheDocument();
    expect(
      mocks.rpc.mock.calls.filter(([name]) => name === "eva_clinic_appointment_request"),
    ).toHaveLength(1);
    expect(
      screen.queryByText(/Solicitação registrada\. Consulte o estado/),
    ).not.toBeInTheDocument();
    expectOnlyReadClinicCalls();
  });

  it.each(["UNKNOWN", "REJECTED"])(
    "rejects successful HTTP transport with logical %s without retry",
    async (status) => {
      mocks.invoke.mockResolvedValue({
        data: { ok: false, status, error: "private-provider-detail" },
        error: null,
      });
      await expect(recheckClientAppointment("request-id")).rejects.toMatchObject({
        name: "ClinicAppointmentCheckError",
        status: status === "UNKNOWN" ? "UNKNOWN" : "NOT_CONFIRMED",
      });
      expect(mocks.invoke).toHaveBeenCalledTimes(1);
      expect(mocks.invoke).toHaveBeenCalledWith("eva-clinic-appointment", {
        body: { request_id: "request-id", action: "recheck" },
      });
    },
  );

  it("returns confirmed responses without turning a recheck into commit", async () => {
    mocks.invoke.mockResolvedValue({
      data: { ok: true, status: "AVAILABILITY_CONFIRMED" },
      error: null,
    });
    await expect(recheckClientAppointment("request-id")).resolves.toMatchObject({
      status: "AVAILABILITY_CONFIRMED",
    });
    expect(mocks.invoke).toHaveBeenCalledTimes(1);
  });

  it("starts pronto atendimento only through the authenticated canonical scope", async () => {
    const original = mocks.rpc.getMockImplementation()!;
    mocks.rpc.mockImplementation((name: string, args: unknown) =>
      name === "eva_clinic_patient_self_context"
        ? Promise.resolve({
            data: {
              contexts: [
                {
                  empresaId: "company",
                  productId: "product",
                  beneficiaryClientId: "patient",
                },
              ],
              externalEffects: false,
            },
            error: null,
          })
        : original(name, args),
    );
    renderPortal();
    await openTab("Início");
    const button = await screen.findByRole("button", { name: "Iniciar pronto atendimento" });
    fireEvent.click(button);
    await waitFor(() =>
      expect(mocks.invoke).toHaveBeenCalledWith("eva-clinic-emergency-session", {
        body: {
          empresa_id: "company",
          product_id: "product",
          beneficiary_client_id: "patient",
          idempotency_key: expect.any(String),
        },
      }),
    );
    expect(await screen.findByText(/Sua solicitação está sendo preparada/)).toBeInTheDocument();
    expect(mocks.invoke).toHaveBeenCalledWith("eva-clinic-emergency-session", {
      body: {
        empresa_id: "company",
        product_id: "product",
        beneficiary_client_id: "patient",
        idempotency_key: expect.any(String),
      },
    });
    expect(mocks.rpc).not.toHaveBeenCalledWith("eva_patient_portal_self_registration_status");
    const emergencyCall = mocks.invoke.mock.calls.find(
      ([name]) => name === "eva-clinic-emergency-session",
    );
    expect(JSON.stringify(emergencyCall)).not.toMatch(/cpf|token|provider|lsx/i);
  });

  it("shows safe guidance and never navigates when pronto atendimento returns an unsafe URL", async () => {
    mocks.invoke.mockImplementation(async (name, { body }) => ({
      error: null,
      data:
        name === "eva-clinic-emergency-session"
          ? {
              ok: true,
              status: "ACTIVE",
              sessionUrl: "javascript:alert(1)",
              reused: false,
            }
          : {
              ...(name === "eva-clinic-patient-onboarding" && body.action === "context"
                ? { contexts: [], externalEffects: false }
                : {}),
              ok: true,
              result:
                body.action === "specialties"
                  ? [{ id: "1", name: "Cardiologia" }]
                  : body.action === "business_days"
                    ? ["2026-10-01"]
                    : body.action === "doctors"
                      ? [{ id: "7", name: "Profissional de teste", is_real: true }]
                      : ["10:00"],
            },
    }));
    const originalPath = window.location.pathname;
    renderPortal();
    await openTab("Início");
    fireEvent.click(await screen.findByRole("button", { name: "Iniciar pronto atendimento" }));
    expect(await screen.findByRole("alert")).toHaveTextContent(
      "O pronto atendimento não está disponível agora. Atualize o portal e tente novamente.",
    );
    expect(window.location.pathname).toBe(originalPath);
  });

  it("ignores a late pronto atendimento result after switching beneficiaries", async () => {
    let resolveEmergency!: (value: { error: null; data: { ok: false; status: "UNKNOWN" } }) => void;
    const original = mocks.rpc.getMockImplementation()!;
    mocks.rpc.mockImplementation((name: string, args: unknown) =>
      name === "eva_client_health_snapshot"
        ? Promise.resolve({
            data: {
              empresaId: "company",
              productId: "product",
              accessRole: "HOLDER",
              canViewPayments: true,
              beneficiaryClientId: "patient",
              responsibleClientId: "patient",
              relationships: [{ beneficiary_client_id: "dependent" }],
              entitlements: [{ status: "ACTIVE", entitlement_type: "PA" }],
              appointmentRequests: [],
              appointments: [],
            },
            error: null,
          })
        : original(name, args),
    );
    mocks.invoke.mockImplementation((name, { body }) =>
      name === "eva-clinic-emergency-session"
        ? new Promise((resolve) => {
            resolveEmergency = resolve;
          })
        : Promise.resolve({
            error: null,
            data: {
              ...(name === "eva-clinic-patient-onboarding" && body.action === "context"
                ? { contexts: [], externalEffects: false }
                : {}),
              ok: true,
              result:
                body.action === "specialties"
                  ? [{ id: "1", name: "Cardiologia" }]
                  : body.action === "business_days"
                    ? ["2026-10-01"]
                    : body.action === "doctors"
                      ? [{ id: "7", name: "Profissional de teste", is_real: true }]
                      : ["10:00"],
            },
          }),
    );
    renderPortal();
    await openTab("Início");
    fireEvent.click(await screen.findByRole("button", { name: "Iniciar pronto atendimento" }));
    await waitFor(() => expect(resolveEmergency).toBeTypeOf("function"));
    await openTab("Dependentes");
    fireEvent.click(await screen.findByRole("button", { name: /^Dependente 1/ }));
    await waitFor(() =>
      expect(mocks.rpc).toHaveBeenCalledWith("eva_clinic_patient_readiness", {
        p_empresa_id: "company",
        p_product_id: "product",
        p_beneficiary_client_id: "dependent",
      }),
    );
    resolveEmergency({ error: null, data: { ok: false, status: "UNKNOWN" } });
    await waitFor(() =>
      expect(mocks.invoke).toHaveBeenCalledWith(
        "eva-clinic-emergency-session",
        expect.objectContaining({
          body: expect.objectContaining({ beneficiary_client_id: "patient" }),
        }),
      ),
    );
    await new Promise((resolve) => setTimeout(resolve, 0));
    expect(screen.queryByText(/A EVA fará a reconciliação/)).not.toBeInTheDocument();
    expect(
      screen.queryByText(/Não foi possível confirmar o estado da sessão/),
    ).not.toBeInTheDocument();
  });

  it("offers the server-checked trial without requiring an active entitlement", async () => {
    const original = mocks.rpc.getMockImplementation()!;
    mocks.rpc.mockImplementation((name: string, args: unknown) =>
      name === "eva_clinic_patient_readiness"
        ? Promise.resolve({
            data: {
              status: "READY_TO_REQUEST",
              authLinked: true,
              identityPresent: true,
              providerVerified: true,
              providerConfigured: true,
              trialAvailable: true,
              paidBenefitRecorded: false,
              canRequest: true,
              externalEffects: false,
            },
            error: null,
          })
        : name === "eva_client_health_snapshot"
          ? Promise.resolve({
              data: {
                empresaId: "company",
                productId: "product",
                accessRole: "HOLDER",
                canViewPayments: true,
                beneficiaryClientId: "patient",
                responsibleClientId: "patient",
                relationships: [],
                entitlements: [{ status: "INACTIVE" }],
                appointmentRequests: [],
                appointments: [],
              },
              error: null,
            })
          : original(name, args),
    );
    renderPortal();
    await openTab("Início");
    await waitFor(() =>
      expect(mocks.rpc).toHaveBeenCalledWith("eva_client_health_snapshot", expect.anything()),
    );
    const trialButton = await screen.findByRole("button", {
      name: "Fazer primeira consulta gratuita",
    });
    // Consent by action: no checkbox; the line under the button quotes it.
    expect(screen.queryByRole("checkbox")).toBeNull();
    expect(trialButton).toBeEnabled();
    expect(trialButton).toHaveAccessibleDescription(/Ao iniciar, você autoriza: “Autorizo/);
    expect(mocks.invoke.mock.calls.some(([name]) => name === "eva-clinic-emergency-session")).toBe(
      false,
    );
  });

  it("uses the selected authorized operation, never the first returned company", async () => {
    const original = mocks.rpc.getMockImplementation()!;
    mocks.rpc.mockImplementation((name: string, args: unknown) =>
      name === "eva_my_operations"
        ? Promise.resolve({
            data: [{ empresa_id: "other" }, { empresa_id: "company" }],
            error: null,
          })
        : original(name, args),
    );
    renderPortal();
    await waitFor(() =>
      expect(mocks.rpc).toHaveBeenCalledWith(
        "eva_client_health_snapshot",
        expect.objectContaining({ p_empresa_id: "company" }),
      ),
    );
  });

  it.each(["company", "unrelated-backoffice-company"])(
    "uses patient context despite selected company %s",
    async (selectedCompany) => {
      window.localStorage.setItem("eva:selected-empresa:user", selectedCompany);
      const original = mocks.rpc.getMockImplementation()!;
      mocks.rpc.mockImplementation((name: string, args: unknown) =>
        name === "eva_clinic_patient_self_context"
          ? Promise.resolve({
              data: {
                contexts: [
                  { empresaId: "company", productId: "product", beneficiaryClientId: "patient" },
                ],
                externalEffects: false,
              },
              error: null,
            })
          : original(name, args),
      );
      renderPortal();
      await openTab("Início");
      await waitFor(() =>
        expect(mocks.rpc).toHaveBeenCalledWith(
          "eva_client_health_snapshot",
          expect.objectContaining({ p_empresa_id: "company", p_beneficiary_client_id: null }),
        ),
      );
      expect(mocks.rpc.mock.calls.some(([name]) => name === "eva_my_operations")).toBe(false);
      expectNoPatientOnboardingInvocation();
      expectOnlyReadClinicCalls();
      fireEvent.click(await screen.findByRole("button", { name: "Iniciar pronto atendimento" }));
      await waitFor(() =>
        expect(mocks.invoke).toHaveBeenCalledWith("eva-clinic-emergency-session", {
          body: {
            empresa_id: "company",
            product_id: "product",
            beneficiary_client_id: "patient",
            idempotency_key: expect.any(String),
          },
        }),
      );
      expect(mocks.rpc.mock.calls.some(([name]) => name === "eva_my_operations")).toBe(false);
    },
  );

  it("does not fall back to staff access when patient contexts are ambiguous", async () => {
    window.localStorage.setItem("eva:selected-empresa:user", "staff-only-company");
    mocks.rpc.mockResolvedValue({
      data: {
        contexts: [
          { empresaId: "company", productId: "product", beneficiaryClientId: "patient" },
          {
            empresaId: "other-company",
            productId: "product",
            beneficiaryClientId: "other-patient",
          },
        ],
        externalEffects: false,
      },
      error: null,
    });
    renderPortal();
    await screen.findByRole("alert");
    expect(mocks.rpc.mock.calls.some(([name]) => name === "eva_my_operations")).toBe(false);
    expect(mocks.rpc.mock.calls.some(([name]) => name === "eva_clinic_patient_readiness")).toBe(
      false,
    );
    expect(mocks.invoke).not.toHaveBeenCalled();
  });

  it("shows only the persisted Asaas Pix link and confirmed payment history", async () => {
    const original = mocks.rpc.getMockImplementation()!;
    mocks.rpc.mockImplementation((name: string, args: unknown) =>
      name === "eva_client_payment_snapshot"
        ? Promise.resolve({
            data: {
              snapshotClass: "EVA_CLIENT_PAYMENTS",
              empresaId: "company",
              productId: "product",
              responsibleClientId: "patient",
              open: [
                {
                  installmentNumber: 1,
                  dueDate: "2026-10-01",
                  amountCents: 3990,
                  status: "pending",
                  paymentUrl: "https://www.asaas.com/i/synthetic",
                  reusedExistingCharge: true,
                },
              ],
              paid: [
                {
                  installmentNumber: 0,
                  amountCents: 3990,
                  paidAt: "2026-09-01T12:00:00.000Z",
                  status: "confirmed",
                },
              ],
              externalEffects: false,
              generatedAt: "2026-09-14T00:00:00.000Z",
            },
            error: null,
          })
        : original(name, args),
    );
    renderPortal();
    await openTab("Financeiro");
    const pay = await screen.findByRole("link", { name: /Pagar parcela [0-9]+ com PIX/ });
    expect(pay).toHaveAttribute("href", "https://www.asaas.com/i/synthetic");
    expect(pay).toHaveAttribute("target", "_blank");
    expect(pay).toHaveAttribute("rel", expect.stringContaining("noopener"));
    expect(
      screen.getByRole("heading", { name: "Extrato de pagamentos realizados" }),
    ).toBeInTheDocument();
    const receipt = screen.getByText(/pago em 01\/09\/2026/).closest("li");
    expect(receipt).toHaveTextContent(/Parcela 0.*R\$ 39,90.*Confirmado/);
    expect(mocks.rpc).toHaveBeenCalledWith("eva_client_payment_snapshot", {
      p_empresa_id: "company",
      p_product_id: "product",
    });
    expect(
      mocks.invoke.mock.calls.some(([name]) => /finance-sale-checkout|asaas/i.test(name)),
    ).toBe(false);
  });

  it("does not present a zero payment balance when the household snapshot fails", async () => {
    const original = mocks.rpc.getMockImplementation()!;
    mocks.rpc.mockImplementation((name: string, args: unknown) =>
      name === "eva_client_payment_snapshot"
        ? Promise.resolve({ data: null, error: { message: "private payment snapshot failure" } })
        : original(name, args),
    );
    renderPortal();
    await openTab("Financeiro");
    expect(await screen.findByRole("alert")).toHaveTextContent(
      "Não foi possível carregar seus pagamentos.",
    );
    expect(screen.queryByText(/Pagamentos realizados:\s*0/)).not.toBeInTheDocument();
    expect(screen.queryByText("Nenhum pagamento encontrado.")).not.toBeInTheDocument();
  });

  it.each([
    "https://evil.invalid/pay",
    "https://www.asaas.com.evil.invalid/pay",
    "https://user@www.asaas.com/pay",
  ])("does not render an unapproved persisted payment URL: %s", async (paymentUrl) => {
    const original = mocks.rpc.getMockImplementation()!;
    mocks.rpc.mockImplementation((name: string, args: unknown) =>
      name === "eva_client_payment_snapshot"
        ? Promise.resolve({
            data: {
              snapshotClass: "EVA_CLIENT_PAYMENTS",
              empresaId: "company",
              productId: "product",
              responsibleClientId: "patient",
              open: [
                {
                  installmentNumber: 1,
                  dueDate: "2026-10-01",
                  amountCents: 3990,
                  status: "pending",
                  paymentUrl,
                  reusedExistingCharge: true,
                },
              ],
              paid: [],
              externalEffects: false,
              generatedAt: "2026-09-14T00:00:00.000Z",
            },
            error: null,
          })
        : original(name, args),
    );
    renderPortal();
    await openTab("Financeiro");
    expect(await screen.findByText(/PIX desta parcela ainda não gerado/)).toBeInTheDocument();
    expect(
      screen.queryByRole("link", { name: /Pagar parcela [0-9]+ com PIX/ }),
    ).not.toBeInTheDocument();
  });

  it("does not request household payments or family navigation for a dependent", async () => {
    const original = mocks.rpc.getMockImplementation()!;
    mocks.rpc.mockImplementation((name: string, args: unknown) =>
      name === "eva_client_health_snapshot"
        ? Promise.resolve({
            data: {
              empresaId: "company",
              productId: "product",
              accessRole: "DEPENDENT",
              canViewPayments: false,
              beneficiaryClientId: "dependent",
              responsibleClientId: "dependent",
              relationships: [],
              entitlements: [{ status: "ACTIVE", entitlement_type: "PA" }],
              appointmentRequests: [],
              appointments: [],
            },
            error: null,
          })
        : original(name, args),
    );
    renderPortal();
    await waitFor(() =>
      expect(mocks.rpc).toHaveBeenCalledWith("eva_client_health_snapshot", expect.anything()),
    );
    expect(screen.queryByRole("heading", { name: "Meus pagamentos" })).not.toBeInTheDocument();
    expect(screen.queryByRole("button", { name: "Dependentes" })).not.toBeInTheDocument();
    expect(screen.queryByRole("button", { name: "Financeiro" })).not.toBeInTheDocument();
    expect(screen.queryByText("Beneficiário")).not.toBeInTheDocument();
    expect(screen.queryByRole("button", { name: /^Dependente/ })).not.toBeInTheDocument();
    expect(screen.queryByRole("button", { name: "Titular" })).not.toBeInTheDocument();
    expect(screen.getByRole("heading", { name: "Pronto atendimento." })).toBeInTheDocument();
    expect(mocks.rpc.mock.calls.some(([name]) => name === "eva_client_payment_snapshot")).toBe(
      false,
    );
  });

  it("keeps a return-to-holder action when a dependent has no linked snapshot", async () => {
    const original = mocks.rpc.getMockImplementation()!;
    mocks.rpc.mockImplementation((name: string, args: { p_beneficiary_client_id?: string } = {}) =>
      name === "eva_clinic_patient_readiness"
        ? Promise.resolve({
            data: {
              status:
                args.p_beneficiary_client_id === "dependent"
                  ? "AUTH_LINK_REQUIRED"
                  : "READY_TO_REQUEST",
              authLinked: args.p_beneficiary_client_id !== "dependent",
              identityPresent: args.p_beneficiary_client_id !== "dependent",
              providerVerified: args.p_beneficiary_client_id !== "dependent",
              canRequest: args.p_beneficiary_client_id !== "dependent",
              externalEffects: false,
            },
            error: null,
          })
        : name === "eva_client_health_snapshot"
          ? Promise.resolve({
              data: {
                snapshotClass: "EVA_CLIENT_HEALTH",
                empresaId: "company",
                productId: "product",
                accessRole: "HOLDER",
                canViewPayments: true,
                beneficiaryClientId: "patient",
                responsibleClientId: "patient",
                relationships: [{ beneficiary_client_id: "dependent" }],
                entitlements: [{ status: "ACTIVE", entitlement_type: "PA" }],
                appointmentRequests: [],
                appointments: [],
              },
              error: null,
            })
          : original(name, args),
    );
    renderPortal();
    await openTab("Dependentes");
    fireEvent.click(await screen.findByRole("button", { name: /^Dependente 1/ }));
    await waitFor(() =>
      expect(mocks.rpc).toHaveBeenCalledWith("eva_clinic_patient_readiness", {
        p_empresa_id: "company",
        p_product_id: "product",
        p_beneficiary_client_id: "dependent",
      }),
    );
    // The "who is seen" choice keeps the holder one tap away.
    expect(holderChoice()).toHaveAttribute("aria-pressed", "false");
    fireEvent.click(holderChoice());

    await waitFor(() =>
      expect(mocks.rpc).toHaveBeenCalledWith("eva_clinic_patient_readiness", {
        p_empresa_id: "company",
        p_product_id: "product",
        p_beneficiary_client_id: null,
      }),
    );
    await openTab("Dependentes");
    expect(screen.getByRole("button", { name: /^Dependente 1/ })).toBeInTheDocument();
  });

  it("keeps cached holder data hidden after failed return refresh and retries safely", async () => {
    let holderSnapshotCalls = 0;
    const original = mocks.rpc.getMockImplementation()!;
    mocks.rpc.mockImplementation(
      (name: string, args: { p_beneficiary_client_id?: string } = {}) => {
        if (name === "eva_clinic_patient_readiness") {
          return Promise.resolve({
            data: {
              status:
                args.p_beneficiary_client_id === "dependent"
                  ? "AUTH_LINK_REQUIRED"
                  : "READY_TO_REQUEST",
              authLinked: args.p_beneficiary_client_id !== "dependent",
              identityPresent: args.p_beneficiary_client_id !== "dependent",
              providerVerified: args.p_beneficiary_client_id !== "dependent",
              canRequest: args.p_beneficiary_client_id !== "dependent",
              externalEffects: false,
            },
            error: null,
          });
        }
        if (name === "eva_client_health_snapshot") {
          holderSnapshotCalls += 1;
          if (holderSnapshotCalls === 2 && args.p_beneficiary_client_id === null)
            return Promise.reject(new Error("holder refresh failed"));
          return Promise.resolve({
            data: {
              snapshotClass: "EVA_CLIENT_HEALTH",
              empresaId: "company",
              productId: "product",
              accessRole: "HOLDER",
              canViewPayments: true,
              beneficiaryClientId: "patient",
              responsibleClientId: "patient",
              relationships: [{ beneficiary_client_id: "dependent" }],
              entitlements: [{ status: "ACTIVE", entitlement_type: "PA" }],
              appointmentRequests: [],
              appointments: [],
            },
            error: null,
          });
        }
        return original(name, args);
      },
    );
    renderPortal();
    await openTab("Financeiro");
    expect(await screen.findByRole("heading", { name: "Meus pagamentos" })).toBeInTheDocument();
    await openTab("Dependentes");
    fireEvent.click(await screen.findByRole("button", { name: /^Dependente 1/ }));
    await waitFor(() =>
      expect(mocks.rpc).toHaveBeenCalledWith("eva_clinic_patient_readiness", {
        p_empresa_id: "company",
        p_product_id: "product",
        p_beneficiary_client_id: "dependent",
      }),
    );
    expect(holderChoice()).toHaveAttribute("aria-pressed", "false");
    fireEvent.click(holderChoice());

    await waitFor(() => expect(holderSnapshotCalls).toBe(2));
    expect(screen.queryByRole("heading", { name: "Meus pagamentos" })).not.toBeInTheDocument();
    expect(screen.getByRole("button", { name: "Atualizar" })).toBeEnabled();
    fireEvent.click(screen.getByRole("button", { name: "Atualizar" }));
    await waitFor(() => expect(holderSnapshotCalls).toBe(3));
    await openTab("Financeiro");
    expect(await screen.findByRole("heading", { name: "Meus pagamentos" })).toBeInTheDocument();
  });

  it("fails closed when the selected operation is no longer authorized", async () => {
    window.localStorage.setItem("eva:selected-empresa:user", "revoked-company");
    renderPortal();
    await screen.findByRole("alert");
    expect(mocks.rpc.mock.calls.some(([name]) => name === "eva_client_health_snapshot")).toBe(
      false,
    );
    expectNoPatientOnboardingInvocation();
  });
});

describe("saúde mental no portal", () => {
  function mentalHealthCatalog(requests: Array<Record<string, unknown>> = []) {
    const rpc = mocks.rpc.getMockImplementation()!;
    mocks.rpc.mockImplementation(async (name: string, args: unknown) => {
      const result = await rpc(name, args);
      return name === "eva_client_health_snapshot"
        ? { ...result, data: { ...result.data, appointmentRequests: requests } }
        : result;
    });
    const invoke = mocks.invoke.getMockImplementation()!;
    mocks.invoke.mockImplementation(async (name: string, input: { body: { action?: string } }) => {
      const result = await invoke(name, input);
      return input.body.action === "specialties"
        ? {
            ...result,
            data: {
              ...result.data,
              result: [
                { id: "1", name: "Cardiologia" },
                { id: "3", name: "Psicologia" },
                { id: "4", name: "Psiquiatria Infantil" },
                { id: "5", name: "Nutrição" },
              ],
            },
          }
        : result;
    });
  }

  async function pickPsychologySlot() {
    fireEvent.click(await screen.findByRole("button", { name: "Saúde mental" }));
    await screen.findByRole("option", { name: "Psicologia" });
    fireEvent.change(screen.getByLabelText("Especialidade"), { target: { value: "3" } });
    await screen.findByRole("option", { name: "01/10/2026" });
    fireEvent.change(screen.getByLabelText("Data solicitada"), { target: { value: "2026-10-01" } });
    await screen.findByRole("option", { name: "10:00" });
    fireEvent.change(screen.getByLabelText("Horário solicitado"), { target: { value: "10:00" } });
  }

  async function submittedDoctor() {
    await waitFor(() =>
      expect(screen.getByRole("button", { name: "Solicitar consulta" })).toBeEnabled(),
    );
    fireEvent.click(screen.getByRole("button", { name: "Solicitar consulta" }));
    await waitFor(() =>
      expect(mocks.rpc.mock.calls.some(([, args]) => Object.hasOwn(Object(args), "p_doctor"))).toBe(
        true,
      ),
    );
    const call = mocks.rpc.mock.calls.find(([, args]) => Object.hasOwn(Object(args), "p_doctor"));
    return (call?.[1] as { p_doctor: string | null }).p_doctor;
  }

  const usualRequest = {
    id: "previous",
    requested_specialty: "3",
    requested_date: "2026-09-01",
    requested_time: "09:00",
    requested_doctor: "7",
    status: "CONFIRMED",
  };

  it("separates mental health specialties and requests from Consultas", async () => {
    mentalHealthCatalog([usualRequest]);
    renderPortal();
    await openTab("Consultas");
    await screen.findByRole("option", { name: "Cardiologia" });
    expect(screen.getByRole("option", { name: "Nutrição" })).toBeInTheDocument();
    expect(screen.queryByRole("option", { name: "Psicologia" })).toBeNull();
    expect(screen.queryByRole("option", { name: "Psiquiatria Infantil" })).toBeNull();
    expect(screen.getByText("Nenhuma solicitação ainda.")).toBeInTheDocument();

    fireEvent.click(screen.getByRole("button", { name: "Saúde mental" }));
    await screen.findByRole("option", { name: "Psicologia" });
    expect(screen.getByRole("option", { name: "Psiquiatria Infantil" })).toBeInTheDocument();
    expect(screen.queryByRole("option", { name: "Cardiologia" })).toBeNull();
    expect(screen.queryByText("Nenhuma solicitação ainda.")).toBeNull();
  });

  it("clears the choice when the patient moves to the other area", async () => {
    mentalHealthCatalog();
    renderPortal();
    await pickPsychologySlot();
    await openTab("Consultas");
    expect(screen.getByLabelText("Especialidade")).toHaveValue("");
  });

  it("keeps the same psychologist on the next session", async () => {
    mentalHealthCatalog([usualRequest]);
    renderPortal();
    await pickPsychologySlot();
    expect(await screen.findByTestId("patient-usual-doctor")).toHaveTextContent(
      "Profissional de teste",
    );
    expect(await submittedDoctor()).toBe("7");
  });

  it("lets the patient change psychologist", async () => {
    mentalHealthCatalog([usualRequest]);
    renderPortal();
    await pickPsychologySlot();
    fireEvent.click(await screen.findByRole("button", { name: "Trocar psicólogo" }));
    expect(screen.getByLabelText("Psicólogo")).toHaveValue("");
    expect(await submittedDoctor()).toBeNull();
  });

  it("warns when the usual psychologist has no opening in the slot", async () => {
    mentalHealthCatalog([{ ...usualRequest, requested_doctor: "9" }]);
    renderPortal();
    await pickPsychologySlot();
    expect(await screen.findByTestId("patient-usual-doctor-busy")).toBeInTheDocument();
    expect(screen.queryByRole("button", { name: "Trocar psicólogo" })).toBeNull();
  });

  it("no opening for the usual psychologist: sends only after an explicit change", async () => {
    mentalHealthCatalog([{ ...usualRequest, requested_doctor: "9" }]);
    renderPortal();
    await pickPsychologySlot();
    await screen.findByTestId("patient-usual-doctor-busy");
    expect(screen.getByRole("button", { name: "Solicitar consulta" })).toBeDisabled();
    fireEvent.click(screen.getByRole("button", { name: "Aceitar outro profissional" }));
    expect(await submittedDoctor()).toBeNull();
  });

  it("a rejected request does not preselect its doctor", async () => {
    mentalHealthCatalog([{ ...usualRequest, id: "rejected", status: "REJECTED" }]);
    renderPortal();
    await pickPsychologySlot();
    expect(await screen.findByLabelText("Psicólogo")).toHaveValue("");
    expect(screen.queryByTestId("patient-usual-doctor")).toBeNull();
    expect(screen.queryByTestId("patient-usual-doctor-busy")).toBeNull();
  });

  it("the latest session without a doctor wins over an older one with doctor", async () => {
    mentalHealthCatalog([{ ...usualRequest, id: "latest", requested_doctor: null }, usualRequest]);
    renderPortal();
    await pickPsychologySlot();
    expect(await screen.findByLabelText("Psicólogo")).toHaveValue("");
    expect(screen.queryByTestId("patient-usual-doctor")).toBeNull();
  });

  it("forgets the change of psychologist after a request is sent", async () => {
    mentalHealthCatalog([usualRequest]);
    renderPortal();
    await pickPsychologySlot();
    fireEvent.click(await screen.findByRole("button", { name: "Trocar psicólogo" }));
    await submittedDoctor();
    await waitFor(() => expect(screen.getByLabelText("Especialidade")).toHaveValue(""));
    await pickPsychologySlot();
    expect(await screen.findByTestId("patient-usual-doctor")).toBeInTheDocument();
  });

  it("area with no specialty: says so and points to Consultas", async () => {
    mentalHealthCatalog();
    const invoke = mocks.invoke.getMockImplementation()!;
    mocks.invoke.mockImplementation(async (name: string, input: { body: { action?: string } }) => {
      const result = await invoke(name, input);
      return input.body.action === "specialties"
        ? { ...result, data: { ...result.data, result: [{ id: "1", name: "Cardiologia" }] } }
        : result;
    });
    renderPortal();
    fireEvent.click(await screen.findByRole("button", { name: "Saúde mental" }));
    expect(await screen.findByTestId("patient-area-empty")).toHaveTextContent("Saúde mental");
    fireEvent.click(screen.getByRole("button", { name: "Ver Consultas" }));
    await screen.findByRole("option", { name: "Cardiologia" });
  });

  it("catalog failure: shows every request instead of hiding them", async () => {
    mentalHealthCatalog([usualRequest]);
    const invoke = mocks.invoke.getMockImplementation()!;
    mocks.invoke.mockImplementation(async (name: string, input: { body: { action?: string } }) =>
      input.body.action === "specialties"
        ? { data: null, error: new Error("catalog_down") }
        : invoke(name, input),
    );
    renderPortal();
    await openTab("Consultas");
    expect(await screen.findByText("Confirmada")).toBeInTheDocument();
    expect(screen.queryByText("Nenhuma solicitação ainda.")).toBeNull();
  });
});
