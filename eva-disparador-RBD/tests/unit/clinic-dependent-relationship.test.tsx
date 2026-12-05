import {
  act,
  cleanup,
  fireEvent,
  render,
  renderHook,
  screen,
  waitFor,
} from "@testing-library/react";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { createElement, type ReactNode } from "react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

const m = vi.hoisted(() => ({
  rpc: vi.fn(),
  toastError: vi.fn(),
  mutate: vi.fn(),
}));

vi.mock("@/components/clinic/ClinicaGestaoResumo", () => ({ ClinicaGestaoResumo: () => null }));
vi.mock("@/integrations/supabase/client", () => ({
  supabase: { rpc: m.rpc, functions: { invoke: vi.fn() } },
}));
vi.mock("sonner", () => ({ toast: { error: m.toastError, success: vi.fn() } }));

import { useClinicAdmin } from "@/lib/eva/clinic-admin";

const client = () => new QueryClient({ defaultOptions: { queries: { retry: false } } });
const wrapper = ({ children }: { children: ReactNode }) =>
  createElement(QueryClientProvider, { client: client(), children });

const input = {
  productId: "product-1",
  responsibleClientId: "holder-1",
  beneficiaryClientId: "dependent-1",
  relationshipType: "DEPENDENT" as const,
};

describe("Eva/CRM: relação de dependente exige CPF e celular", () => {
  beforeEach(() => {
    m.rpc.mockImplementation(async (name: string) =>
      name === "eva_clinic_relationship_upsert"
        ? { data: { relationship: {}, externalEffects: false }, error: null }
        : { data: null, error: null },
    );
  });
  afterEach(() => {
    cleanup();
    vi.clearAllMocks();
  });

  it("sends the CPF and the mobile phone to the database as plain digits", async () => {
    const { result } = renderHook(() => useClinicAdmin("empresa-1"), { wrapper });
    await act(async () => {
      await result.current.upsertRelationship.mutateAsync({
        ...input,
        dependentCpf: "529.982.247-25",
        dependentPhone: "(41) 99234-5678",
      });
    });
    expect(m.rpc).toHaveBeenCalledWith(
      "eva_clinic_relationship_upsert",
      expect.objectContaining({
        p_relationship_type: "DEPENDENT",
        p_dependent_cpf: "52998224725",
        p_dependent_phone: "41992345678",
      }),
    );
  });

  it("does not call the database without a valid CPF and a phone, and says why", async () => {
    const { result } = renderHook(() => useClinicAdmin("empresa-1"), { wrapper });
    await act(async () => {
      await result.current.upsertRelationship
        .mutateAsync({ ...input, dependentCpf: "52998224725" })
        .catch(() => undefined);
    });
    await waitFor(() =>
      expect(m.toastError).toHaveBeenCalledWith(expect.stringContaining("celular do dependente")),
    );
    await act(async () => {
      await result.current.upsertRelationship
        .mutateAsync({ ...input, dependentCpf: "11111111111", dependentPhone: "41992345678" })
        .catch(() => undefined);
    });
    await waitFor(() =>
      expect(m.toastError).toHaveBeenCalledWith(expect.stringContaining("CPF válido")),
    );
    expect(m.rpc).not.toHaveBeenCalledWith("eva_clinic_relationship_upsert", expect.anything());
  });

  it("shows the database refusal in Portuguese", async () => {
    m.rpc.mockImplementation(async (name: string) =>
      name === "eva_clinic_relationship_upsert"
        ? { data: null, error: { message: "patient_dependent_phone_invalid" } }
        : { data: null, error: null },
    );
    const { result } = renderHook(() => useClinicAdmin("empresa-1"), { wrapper });
    await act(async () => {
      await result.current.upsertRelationship
        .mutateAsync({ ...input, dependentCpf: "52998224725", dependentPhone: "41992345678" })
        .catch(() => undefined);
    });
    await waitFor(() =>
      expect(m.toastError).toHaveBeenCalledWith(expect.stringContaining("Confira o celular")),
    );
  });

  it("does not ask for CPF or phone when the relation is not a dependent", async () => {
    const { result } = renderHook(() => useClinicAdmin("empresa-1"), { wrapper });
    await act(async () => {
      await result.current.upsertRelationship.mutateAsync({
        ...input,
        relationshipType: "PAYER",
      });
    });
    const call = m.rpc.mock.calls.find(([name]) => name === "eva_clinic_relationship_upsert");
    expect(call?.[1]).not.toHaveProperty("p_dependent_cpf");
    expect(call?.[1]).not.toHaveProperty("p_dependent_phone");
  });
});

describe("Eva/CRM: formulário Salvar dependente", () => {
  afterEach(() => {
    cleanup();
    vi.resetModules();
  });

  async function renderPage() {
    vi.doMock("@/hooks/useEvaV11Runtime", () => ({
      useEvaV11Runtime: () => ({ data: { empresaId: "empresa-1" } }),
    }));
    vi.doMock("@/lib/eva/clinic-admin", () => ({
      useClinicAdmin: () => ({
        readiness: { isFetching: false, isError: false, data: null, refetch: vi.fn() },
        onboarding: { isFetching: false, isError: false, data: null, refetch: vi.fn() },
        query: {
          data: {
            productId: "product-1",
            product: { name: "MobiMedical" },
            relationships: [],
            entitlements: [],
            requests: [],
          },
        },
        configureProvider: { isPending: false, mutate: vi.fn() },
        upsertRelationship: { isPending: false, mutate: m.mutate },
        upsertEntitlement: { isPending: false, mutate: vi.fn() },
      }),
    }));
    const { default: Page } = await import("@/pages/v11/ClinicAdminWorkspaceV11Page");
    return render(
      <QueryClientProvider client={client()}>
        <Page />
      </QueryClientProvider>,
    );
  }

  it("asks for CPF and mobile phone, with masks, and only enables Salvar when both are filled", async () => {
    await renderPage();
    fireEvent.change(screen.getByPlaceholderText("Código do cliente titular (responsável)"), {
      target: { value: "holder-1" },
    });
    fireEvent.change(screen.getByPlaceholderText("Código do cliente dependente (beneficiário)"), {
      target: { value: "dependent-1" },
    });
    const save = screen.getByRole("button", { name: "Salvar dependente" });
    const cpf = screen.getByLabelText("CPF do dependente");
    const phone = screen.getByLabelText("Celular do dependente");
    expect(cpf).toBeRequired();
    expect(phone).toBeRequired();
    expect(save).toBeDisabled();
    fireEvent.change(cpf, { target: { value: "52998224725" } });
    expect(cpf).toHaveValue("529.982.247-25");
    expect(save).toBeDisabled();
    fireEvent.change(phone, { target: { value: "41992345678" } });
    expect(phone).toHaveValue("(41) 99234-5678");
    expect(save).toBeEnabled();
    expect(screen.getByText(/use o celular do titular/)).toBeInTheDocument();
    fireEvent.click(save);
    expect(m.mutate).toHaveBeenCalledWith(
      expect.objectContaining({
        relationshipType: "DEPENDENT",
        dependentCpf: "52998224725",
        dependentPhone: "41992345678",
      }),
      expect.anything(),
    );
  });
});
