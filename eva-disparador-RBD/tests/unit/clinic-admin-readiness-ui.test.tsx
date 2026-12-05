import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { MemoryRouter } from "react-router-dom";
import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { afterEach, describe, expect, it, vi } from "vitest";
import ClinicAdminWorkspaceV11Page from "@/pages/v11/ClinicAdminWorkspaceV11Page";

const mocks = vi.hoisted(() => ({
  readiness: { isFetching: false, isError: false, data: null as any, refetch: vi.fn() },
  onboarding: {
    isFetching: false,
    isError: false,
    data: {
      authLinkedClients: 0,
      verifiedProviderBindings: 0,
      identityReadyClients: 0,
      externalEffects: false,
    },
    refetch: vi.fn(),
  },
}));

vi.mock("@/components/clinic/ClinicaGestaoResumo", () => ({ ClinicaGestaoResumo: () => null }));
vi.mock("@/hooks/useEvaV11Runtime", () => ({
  useEvaV11Runtime: () => ({ data: { empresaId: "empresa-1" } }),
}));
vi.mock("@/lib/eva/clinic-admin", () => ({
  useClinicAdmin: () => ({
    readiness: mocks.readiness,
    onboarding: mocks.onboarding,
    query: {
      data: { product: { name: "MobiMedical" }, relationships: [], entitlements: [], requests: [] },
    },
    configureProvider: { isPending: false, mutate: vi.fn() },
    upsertRelationship: { isPending: false, mutate: vi.fn() },
    upsertEntitlement: { isPending: false, mutate: vi.fn() },
  }),
}));

afterEach(() => {
  cleanup();
  mocks.readiness.refetch.mockClear();
  mocks.onboarding.refetch.mockClear();
});

function readyData(value: boolean) {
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

describe("clinic admin readiness UI", () => {
  it("keeps zero patient bindings visible despite a ready provider", () => {
    mocks.readiness.data = readyData(true);
    mocks.readiness.isError = false;
    render(<ClinicAdminWorkspaceV11Page />, { wrapper: MemoryRouter });
    expect(screen.getByText("Contas vinculadas ao cliente").nextElementSibling).toHaveTextContent(
      "0",
    );
    expect(
      screen.getByText("Identidades compatíveis com o atendimento").nextElementSibling,
    ).toHaveTextContent("0");
    expect(screen.getByRole("link", { name: "Abrir clientes no CRM" })).toHaveAttribute(
      "href",
      "/crm",
    );
    fireEvent.click(screen.getByRole("button", { name: "Conferir cadastros" }));
    expect(mocks.onboarding.refetch).toHaveBeenCalledOnce();
    expect(mocks.readiness.refetch).not.toHaveBeenCalled();
  });

  it("does not show green while loading or when the check errors", () => {
    mocks.readiness.data = null;
    mocks.readiness.isError = false;
    render(<ClinicAdminWorkspaceV11Page />, { wrapper: MemoryRouter });
    expect(screen.getByText("Aguardando verificação.")).toBeInTheDocument();
    expect(screen.queryAllByText("Verificado")).toHaveLength(0);

    cleanup();
    mocks.readiness.isError = true;
    render(<ClinicAdminWorkspaceV11Page />, { wrapper: MemoryRouter });
    expect(screen.getByRole("alert")).toHaveTextContent("Prontidão não verificada");
    expect(screen.queryAllByText("Verificado")).toHaveLength(0);
    mocks.readiness.isError = false;
  });

  it.each([false, true])(
    "renders seven readiness states without configuring provider (%s)",
    (value) => {
      mocks.readiness.data = readyData(value);
      render(<ClinicAdminWorkspaceV11Page />, { wrapper: MemoryRouter });
      expect(screen.getAllByText(value ? "Verificado" : "Pendente")).toHaveLength(7);
      expect(screen.getByRole("button", { name: "Verificar novamente" })).toBeEnabled();
    },
  );

  it("refreshes readiness only and does not invoke provider configuration", () => {
    mocks.readiness.data = readyData(true);
    render(<ClinicAdminWorkspaceV11Page />, { wrapper: MemoryRouter });
    fireEvent.click(screen.getByRole("button", { name: "Verificar novamente" }));
    expect(mocks.readiness.refetch).toHaveBeenCalledOnce();
  });

  it("keeps readiness auth fail-closed before service or credential lookup", async () => {
    const source = await readFile(
      resolve(process.cwd(), "supabase/functions/eva-clinic-readiness/index.ts"),
      "utf8",
    );
    expect(source.indexOf("await requireUser(request)")).toBeLessThan(
      source.indexOf("createServiceClient()"),
    );
    expect(source).toContain('return jsonResponse(request, 403, { ok: false, code: "forbidden" })');
    expect(source).not.toContain("api_token:");
  });
});
