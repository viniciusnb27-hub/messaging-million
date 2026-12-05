import { act, cleanup, fireEvent, render, screen, waitFor, within } from "@testing-library/react";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { MemoryRouter } from "react-router-dom";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

// Request budget of the patient portal. Every patient call crosses the BFF
// proxy (/api/patient-auth/proxy), which costs several server round trips, so
// the number of calls and how many of them run in series is what the patient
// feels on a phone. The real clinic and plan clients run against a fake proxy
// with a fixed latency per call.

const LATENCY = 40;
const EMPRESA = "22222222-2222-4222-8222-222222222222";
const PRODUCT = "33333333-3333-4333-8333-333333333333";
const HOLDER = "44444444-4444-4444-8444-444444444444";
const DEPENDENT = "55555555-5555-4555-8555-555555555555";

type Call = { name: string; start: number; end: number };
let calls: Call[] = [];
let t0 = 0;
let dependents: string[] = [];

function fixture(name: string): unknown {
  switch (name) {
    case "eva_clinic_patient_self_context":
      return {
        contexts: [{ empresaId: EMPRESA, productId: PRODUCT, beneficiaryClientId: HOLDER }],
        externalEffects: false,
      };
    case "eva_clinic_patient_readiness":
      return {
        status: "READY_TO_REQUEST",
        beneficiaryClientId: HOLDER,
        authLinked: true,
        identityPresent: true,
        providerVerified: true,
        providerConfigured: true,
        trialAvailable: false,
        paidBenefitRecorded: false,
        sessionStatus: null,
        canRequest: true,
        eligibilityConfirmed: false,
        externalEffects: false,
      };
    case "eva_client_health_snapshot":
      return {
        snapshotClass: "EVA_CLIENT_HEALTH",
        empresaId: EMPRESA,
        productId: PRODUCT,
        accessRole: "HOLDER",
        canViewPayments: true,
        responsibleClientId: HOLDER,
        beneficiaryClientId: HOLDER,
        relationships: dependents.map((id) => ({
          responsible_client_id: HOLDER,
          beneficiary_client_id: id,
        })),
        entitlements: [],
        appointmentRequests: [],
        appointments: [],
        clinicalDataBoundary: "MINIMUM_OPERATIONAL_ONLY",
        externalEffects: false,
        generatedAt: "2026-10-24T00:00:00Z",
      };
    case "eva_client_payment_snapshot":
      return {
        snapshotClass: "EVA_CLIENT_PAYMENTS",
        empresaId: EMPRESA,
        productId: PRODUCT,
        open: [],
        paid: [],
        externalEffects: false,
        generatedAt: "2026-10-24T00:00:00Z",
      };
    case "eva_patient_plan_self_context":
      return { plans: [], contracts: [], externalEffects: false, identityRequired: false };
    case "eva_patient_plan_financial_context":
      return {
        role: "holder",
        contractId: null,
        financialStatus: "PAGANTE",
        coverageUntil: "2099-12-31T00:00:00.000Z",
        canConsultPaid: true,
        contracts: [],
      };
    case "eva_patient_sales_proposals":
      return { proposals: [] };
    case "eva_patient_clinic_paid_prepare":
      return {
        syncId: "11111111-1111-4111-8111-111111111111",
        status: "READY",
        empresaId: EMPRESA,
        productId: PRODUCT,
        clientId: HOLDER,
        financialVersion: "a".repeat(64),
        externalEffects: false,
      };
    case "eva-clinic-emergency-session":
      return { ok: true, status: "ACTIVE", sessionUrl: "https://clinica.example/sala" };
    case "eva-clinic-catalog":
      return { ok: true, result: [{ id: 1, name: "Cardiologia" }] };
    default:
      return null;
  }
}

vi.mock("@/hooks/usePatientAuth", () => ({
  usePatientCompatibleAuth: () => ({ user: { id: "patient" }, signOut: vi.fn() }),
}));
vi.mock("@/components/patient/PatientPlansPanel", () => ({ default: () => null }));
vi.mock("@/lib/patient-auth-client", () => ({
  isPatientBffEnabled: () => true,
  patientAuthRequest: vi.fn(async () => ({})),
  patientDataRequest: async (_kind: string, name: string) => {
    const start = performance.now() - t0;
    await new Promise((resolve) => setTimeout(resolve, LATENCY));
    calls.push({ name, start, end: performance.now() - t0 });
    return fixture(name);
  },
}));

import ClientHealthPortalPage from "@/pages/ClientHealthPortalPage";

const assign = vi.fn();
const originalLocation = window.location;

beforeEach(() => {
  calls = [];
  dependents = [];
  assign.mockReset();
  try {
    window.localStorage.clear();
  } catch {
    /* ignore */
  }
  Object.defineProperty(window, "location", {
    configurable: true,
    value: {
      ...originalLocation,
      hostname: "paciente.local",
      search: "",
      assign,
      replace: vi.fn(),
    },
  });
});
afterEach(() => {
  cleanup();
  Object.defineProperty(window, "location", { configurable: true, value: originalLocation });
});

function renderPortal() {
  t0 = performance.now();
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

/** Longest chain of calls where each one started after the previous ended. */
function serialDepth(list: Call[]) {
  const sorted = [...list].sort((a, b) => a.start - b.start);
  const depth = new Map<Call, number>();
  for (const call of sorted) {
    let best = 0;
    for (const earlier of sorted)
      if (earlier.end <= call.start + 1) best = Math.max(best, depth.get(earlier) ?? 0);
    depth.set(call, best + 1);
  }
  return Math.max(0, ...depth.values());
}

function count(name: string, list = calls) {
  return list.filter((call) => call.name === name).length;
}

async function settle() {
  await act(async () => {
    await new Promise((resolve) => setTimeout(resolve, LATENCY * 12));
  });
}

function report(label: string, list: Call[]) {
  if (process.env.PATIENT_BUDGET_REPORT)
    process.stderr.write(
      `[budget] ${label}: ${list.length} calls, serial depth ${serialDepth(list)}: ${list
        .map((call) => call.name)
        .join(", ")}\n`,
    );
}

describe("patient portal request budget", () => {
  it("loads the home without repeated scope reads, catalog or payments", async () => {
    renderPortal();
    await settle();
    report("home", calls);
    expect(count("eva_clinic_patient_self_context")).toBeLessThanOrEqual(1);
    expect(count("eva-clinic-catalog")).toBe(0);
    expect(count("eva_client_payment_snapshot")).toBe(0);
    expect(serialDepth(calls)).toBeLessThanOrEqual(3);
  });

  it("opens pronto atendimento with prepare and session only (no scope re-read)", async () => {
    renderPortal();
    await settle();
    const before = calls.length;
    const consent = screen.queryByRole("checkbox", { name: /Autorizo compartilhar/i });
    if (consent) fireEvent.click(consent);
    const button = await screen.findByTestId("patient-emergency-start");
    await waitFor(() => expect(button).toBeEnabled());
    const tap = performance.now() - t0;
    fireEvent.click(button);
    await waitFor(() => expect(assign).toHaveBeenCalledWith("https://clinica.example/sala"));
    const tapCalls = calls.slice(before).filter((call) => call.start >= tap - 1);
    report("pronto atendimento tap", tapCalls);
    expect(tapCalls.map((call) => call.name)).toEqual([
      "eva_patient_clinic_paid_prepare",
      "eva-clinic-emergency-session",
    ]);
  });

  it("remembers the accepted paid consent so the next visit is one tap", async () => {
    const first = renderPortal();
    await settle();
    // Consent by action: no checkbox; the tap is the authorization.
    expect(screen.queryByRole("checkbox")).toBeNull();
    fireEvent.click(screen.getByTestId("patient-emergency-start"));
    expect(await screen.findByRole("status")).toHaveTextContent("Preparando seu acesso…");
    expect(await screen.findByText("Conectando ao médico…", { selector: "p" })).toBeInTheDocument();
    await waitFor(() => expect(assign).toHaveBeenCalledTimes(1));
    expect(screen.getByRole("link", { name: "Se não abrir, toque aqui" })).toHaveAttribute(
      "href",
      "https://clinica.example/sala",
    );
    first.unmount();

    const second = renderPortal();
    await settle();
    expect(screen.queryByText(/Ao iniciar, você autoriza/)).toBeNull();
    expect(screen.getByText(/já autorizado/)).toBeInTheDocument();
    const button = screen.getByTestId("patient-emergency-start");
    expect(button).toBeEnabled();
    expect(button).not.toHaveAttribute("aria-describedby");
    fireEvent.click(button);
    await waitFor(() => expect(assign).toHaveBeenCalledTimes(2));
    second.unmount();

    // The patient can take the remembered consent back.
    renderPortal();
    await settle();
    fireEvent.click(screen.getByRole("button", { name: "Rever autorização" }));
    // Back to asking: the line quotes the consent again before the next tap.
    expect(screen.getByTestId("patient-emergency-start")).toHaveAccessibleDescription(
      /Ao iniciar, você autoriza: “Autorizo compartilhar/,
    );
  });

  it("holder without dependents gets the minimal home: no selector, no family link", async () => {
    renderPortal();
    await settle();
    expect(screen.getByRole("heading", { name: "Pronto atendimento." })).toBeInTheDocument();
    expect(screen.queryByRole("group", { name: "Quem vai ser atendido?" })).toBeNull();
    expect(screen.queryByRole("button", { name: "Gerenciar dependentes" })).toBeNull();
    expect(screen.queryByRole("button", { name: "Dependentes" })).toBeNull();
    expect(screen.getByRole("button", { name: "Agendar consulta" })).toBeInTheDocument();
  });

  it("holder with dependents picks who is seen on the home and manages them apart", async () => {
    dependents = [DEPENDENT];
    renderPortal();
    await settle();
    const who = screen.getByRole("group", { name: "Quem vai ser atendido?" });
    const holder = within(who).getByRole("button", { name: "Titular" });
    const dependent = within(who).getByRole("button", { name: "Dependente 1" });
    expect(holder).toHaveAttribute("aria-pressed", "true");
    expect(dependent).toHaveAttribute("aria-pressed", "false");
    expect(screen.getByRole("button", { name: "Gerenciar dependentes" })).toBeInTheDocument();

    const before = calls.length;
    fireEvent.click(dependent);
    await settle();
    expect(
      within(screen.getByRole("group", { name: "Quem vai ser atendido?" })).getByRole("button", {
        name: "Dependente 1",
      }),
    ).toHaveAttribute("aria-pressed", "true");
    // Another person re-reads readiness and the snapshot, never the scope.
    expect(calls.slice(before).map((call) => call.name)).toEqual([
      "eva_clinic_patient_readiness",
      "eva_client_health_snapshot",
    ]);

    fireEvent.click(screen.getByRole("button", { name: "Gerenciar dependentes" }));
    expect(screen.getByRole("heading", { name: "Meus dependentes" })).toBeInTheDocument();
  });

  it("asks the specialty catalog once, and only on Consultas", async () => {
    renderPortal();
    await settle();
    expect(count("eva-clinic-catalog")).toBe(0);
    fireEvent.click(screen.getByRole("button", { name: "Consultas" }));
    await settle();
    fireEvent.click(screen.getByRole("button", { name: "Início" }));
    await settle();
    fireEvent.click(screen.getByRole("button", { name: "Consultas" }));
    await settle();
    report("consultas x2", calls);
    expect(count("eva-clinic-catalog")).toBe(1);
  });
});
