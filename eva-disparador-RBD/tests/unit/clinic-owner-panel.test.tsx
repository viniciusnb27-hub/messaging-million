import { cleanup, render, screen, within } from "@testing-library/react";
import { MemoryRouter } from "react-router-dom";
import { afterEach, describe, expect, it, vi } from "vitest";
import ClinicAdminWorkspaceV11Page from "@/pages/v11/ClinicAdminWorkspaceV11Page";
import { buildOwnerActions, parseClinicUsage } from "@/lib/eva/clinic-owner-panel";

const mocks = vi.hoisted(() => ({
  readiness: { isFetching: false, isError: false, data: null as any, refetch: vi.fn() },
  usage: { isError: false, data: null as any },
  atencao: { data: null as any },
  devices: { data: { total: 2, connected: 1, down: 1 } },
}));

vi.mock("@/components/clinic/ClinicaGestaoResumo", () => ({ ClinicaGestaoResumo: () => null }));
vi.mock("@/hooks/useEvaV11Runtime", () => ({
  useEvaV11Runtime: () => ({ data: { empresaId: "empresa-1" } }),
}));
vi.mock("@/lib/eva/clinic-admin", () => ({
  useClinicAdmin: () => ({
    readiness: mocks.readiness,
    usage: mocks.usage,
    atencao: mocks.atencao,
    devices: mocks.devices,
    onboarding: { isFetching: false, isError: false, data: null, refetch: vi.fn() },
    query: {
      data: { product: { name: "MobiMedical" }, relationships: [], entitlements: [], requests: [] },
    },
    configureProvider: { isPending: false, mutate: vi.fn() },
    upsertRelationship: { isPending: false, mutate: vi.fn() },
    upsertEntitlement: { isPending: false, mutate: vi.fn() },
  }),
}));

afterEach(cleanup);

const usage = parseClinicUsage({
  consultationsDone: 12,
  consultationsCanceled: 3,
  activeLives: 4,
  freeGranted: 5,
  freeUsed: 2,
  freeUnused: 3,
  flags: { clinicTrial: false, clinicTrialSignup: false },
});

function ready(value: boolean) {
  return {
    ok: true,
    config: { present: value, enabled: value, effectMode: value ? "ACTIVE" : "OFF" },
    agentScopeValid: value,
    credentialConfigured: value,
    realEffectsEnabled: value,
    approvedReturnOrigin: value,
    providerBaseApproved: value,
    financialSync: { enabled: value, error: null },
    externalEffects: false,
  };
}

function renderPage() {
  return render(
    <MemoryRouter>
      <ClinicAdminWorkspaceV11Page />
    </MemoryRouter>,
  );
}

describe("clinic owner panel", () => {
  it("shows monthly usage and no English jargon", () => {
    mocks.readiness.data = ready(true);
    mocks.usage.data = usage;
    renderPage();
    expect(screen.getByText("Consultas realizadas").nextElementSibling).toHaveTextContent("12");
    expect(screen.getByText("Consultas por vida").nextElementSibling).toHaveTextContent("3,0");
    expect(screen.getByText("Consultas grátis usadas").nextElementSibling).toHaveTextContent("2");
    expect(screen.getByText("Consultas grátis não usadas").nextElementSibling).toHaveTextContent(
      "3",
    );
    expect(screen.getByText("Cancelamentos").nextElementSibling).toHaveTextContent("3");
    const text = document.body.textContent ?? "";
    for (const word of ["CLIENT", "Payer", "ClinicProvider", "Entitlement", "Requests"]) {
      expect(text).not.toContain(word);
    }
    expect(screen.getByText("Titulares e dependentes")).toBeInTheDocument();
    expect(screen.getByText("Direitos")).toBeInTheDocument();
    expect(screen.getByText("Pedidos de consulta")).toBeInTheDocument();
  });

  it("collapses the technical check to OK when nothing is pending", () => {
    mocks.readiness.data = ready(true);
    mocks.usage.data = { ...usage, flags: { clinicTrial: true, clinicTrialSignup: true } };
    mocks.devices.data = { total: 1, connected: 1, down: 0 };
    renderPage();
    expect(screen.getByText(/Integração com a clínica:/)).toHaveTextContent("OK");
    expect(document.querySelector("details")?.hasAttribute("open")).toBe(false);
    expect(screen.getByText("Nada esperando por você.")).toBeInTheDocument();
    expect(screen.getByRole("button", { name: "Verificar novamente" })).toBeInTheDocument();
  });

  it("lists pending items with explanation and Resolver links", () => {
    mocks.readiness.data = ready(false);
    mocks.usage.data = usage;
    mocks.atencao.data = { overdue: { graceDays: 10, inGrace: 2, suspended: 0 } };
    mocks.devices.data = { total: 2, connected: 1, down: 1 };
    renderPage();
    expect(document.querySelector("details")?.hasAttribute("open")).toBe(true);
    const list = screen.getByRole("heading", { name: "Precisa de você" }).parentElement!;
    expect(within(list).getByText(/Agente da unidade: pendente/)).toBeInTheDocument();
    expect(within(list).getByText(/chave de acesso que autoriza/)).toBeInTheDocument();
    expect(within(list).getByText("Consulta grátis desligada")).toBeInTheDocument();
    expect(within(list).getByText("2 PIX vencidos sem pagamento")).toBeInTheDocument();
    expect(within(list).getByText("1 chip desconectado")).toBeInTheDocument();
    const links = within(list)
      .getAllByRole("link", { name: /Resolver/ })
      .map((a) => a.getAttribute("href"));
    expect(links).toContain("/integracoes");
    expect(links).toContain("/financeiro");
    expect(links).toContain("/devices");
  });

  it("never claims nothing is pending before readiness is known", () => {
    mocks.readiness.data = null;
    mocks.usage.data = null;
    renderPage();
    expect(screen.queryByText("Nada esperando por você.")).not.toBeInTheDocument();
    expect(screen.getByText("Conferindo o que está pendente…")).toBeInTheDocument();
  });

  it("buildOwnerActions only informs about flags and ignores missing data", () => {
    expect(
      buildOwnerActions({ readiness: null, usage: null, atencao: null, chipsDown: 0 }),
    ).toEqual([]);
  });
});
