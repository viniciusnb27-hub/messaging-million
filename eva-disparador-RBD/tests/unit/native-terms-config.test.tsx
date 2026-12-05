import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { NativePatientTermsConfig } from "@/components/clinic/NativePatientTermsConfig";
const mocks = vi.hoisted(() => ({ rpc: vi.fn() }));
vi.mock("@/hooks/useAuth", () => ({ useAuth: () => ({ user: { id: "owner" } }) }));
vi.mock("@/integrations/supabase/client", () => ({ supabase: { rpc: mocks.rpc } }));
beforeEach(() => {
  mocks.rpc.mockReset().mockResolvedValue({
    data: { version: null, documentUrl: null, externalEffects: false },
    error: null,
  });
});
afterEach(cleanup);
function mount() {
  const cache = new QueryClient({ defaultOptions: { queries: { retry: false } } });
  return render(
    <QueryClientProvider client={cache}>
      <NativePatientTermsConfig empresaId="company" productId="product" />
    </QueryClientProvider>,
  );
}
function fill() {
  fireEvent.change(screen.getByLabelText("Versão aprovada"), { target: { value: "v1" } });
  fireEvent.change(screen.getByLabelText("Documento aprovado (HTTPS)"), {
    target: { value: "https://example.invalid/terms-v1" },
  });
  fireEvent.change(screen.getByLabelText("Motivo da configuração"), {
    target: { value: "Documento aprovado pelo responsável" },
  });
}
describe("native terms configuration", () => {
  it("reads current scoped terms and requires explicit approval", async () => {
    mount();
    await screen.findByText("Versão atual: Pendente");
    fill();
    expect(screen.getByRole("button", { name: "Salvar termos aprovados" })).toBeDisabled();
    expect(mocks.rpc).toHaveBeenCalledWith("eva_clinic_native_terms_get", {
      p_empresa_id: "company",
      p_product_id: "product",
    });
    fireEvent.click(screen.getByRole("checkbox"));
    fireEvent.click(screen.getByRole("button", { name: "Salvar termos aprovados" }));
    await screen.findByText(/Termos configurados/);
    const writes = mocks.rpc.mock.calls.filter(
      (call) => call[0] === "eva_clinic_native_terms_configure",
    );
    expect(writes).toHaveLength(1);
    expect(writes[0][1]).toEqual(
      expect.objectContaining({
        p_empresa_id: "company",
        p_product_id: "product",
        p_version: "v1",
        p_document_url: "https://example.invalid/terms-v1",
        p_idempotency_key: expect.any(String),
      }),
    );
    expect(writes[0][1]).not.toHaveProperty("p_enabled");
  });
  it("cannot configure when authorization read fails", async () => {
    mocks.rpc.mockResolvedValue({ data: null, error: {} });
    mount();
    await screen.findByRole("alert");
    fill();
    fireEvent.click(screen.getByRole("checkbox"));
    expect(screen.getByRole("button", { name: "Salvar termos aprovados" })).toBeDisabled();
    expect(mocks.rpc).toHaveBeenCalledTimes(1);
  });
  it("reuses idempotency key after an uncertain response", async () => {
    mocks.rpc.mockImplementation(async (name) =>
      name === "eva_clinic_native_terms_get"
        ? { data: { version: null, documentUrl: null, externalEffects: false } }
        : { error: {} },
    );
    mount();
    await screen.findByText("Versão atual: Pendente");
    fill();
    fireEvent.click(screen.getByRole("checkbox"));
    fireEvent.click(screen.getByRole("button", { name: "Salvar termos aprovados" }));
    await screen.findByText(/Não foi possível confirmar/);
    await waitFor(() =>
      expect(screen.getByRole("button", { name: "Salvar termos aprovados" })).toBeEnabled(),
    );
    fireEvent.click(screen.getByRole("button", { name: "Salvar termos aprovados" }));
    await waitFor(() =>
      expect(
        mocks.rpc.mock.calls.filter((call) => call[0] === "eva_clinic_native_terms_configure"),
      ).toHaveLength(2),
    );
    const writes = mocks.rpc.mock.calls.filter(
      (call) => call[0] === "eva_clinic_native_terms_configure",
    );
    expect(writes[0][1].p_idempotency_key).toBe(writes[1][1].p_idempotency_key);
  });
});
