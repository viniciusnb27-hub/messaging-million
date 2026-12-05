import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { NativePatientOnboardingSection } from "@/components/clinic/NativePatientOnboardingSection";
const mocks = vi.hoisted(() => ({ invoke: vi.fn() }));
vi.mock("@/hooks/useAuth", () => ({ useAuth: () => ({ user: { id: "patient" } }) }));
vi.mock("@/integrations/supabase/client", () => ({
  supabase: { functions: { invoke: mocks.invoke } },
}));
const context = {
  empresaId: "company",
  productId: "product",
  contractId: "contract",
  consentVersion: "v1",
  consentDocumentUrl: "https://example.invalid/terms",
  onboardingId: null,
  status: "NOT_REGISTERED",
};
beforeEach(() => {
  mocks.invoke.mockReset();
});
afterEach(cleanup);
function mount() {
  const cache = new QueryClient({
    defaultOptions: { queries: { retry: false }, mutations: { retry: false } },
  });
  return render(
    <QueryClientProvider client={cache}>
      <NativePatientOnboardingSection />
    </QueryClientProvider>,
  );
}
describe("native patient onboarding UI", () => {
  it("loads confirmed-email contexts without company/member selection", async () => {
    mocks.invoke.mockResolvedValue({ data: { contexts: [] } });
    mount();
    await screen.findByText(/Ainda não encontramos/);
    expect(mocks.invoke).toHaveBeenCalledWith("eva-clinic-patient-onboarding", {
      body: { action: "context" },
    });
  });
  it("requires approved consent before registration", async () => {
    mocks.invoke.mockResolvedValue({
      data: { contexts: [{ ...context, consentDocumentUrl: null }] },
    });
    mount();
    await screen.findByText(/A equipe precisa publicar/);
    expect(
      screen.queryByRole("button", { name: "Conferir e vincular meu cadastro" }),
    ).not.toBeInTheDocument();
  });
  it("registers explicit contract and never automatically provisions", async () => {
    mocks.invoke.mockImplementation(async (_name, { body }) =>
      body.action === "context"
        ? { data: { contexts: [context] } }
        : { data: { onboardingId: "onboarding", status: "READY_TO_PROVISION" } },
    );
    mount();
    await screen.findByLabelText("CPF do titular");
    expect(screen.getByRole("button", { name: "Conferir e vincular meu cadastro" })).toBeDisabled();
    fireEvent.change(screen.getByLabelText("CPF do titular"), { target: { value: "52998224725" } });
    fireEvent.click(screen.getByRole("checkbox"));
    fireEvent.click(screen.getByRole("button", { name: "Conferir e vincular meu cadastro" }));
    await screen.findByRole("button", { name: "Solicitar ativação na clínica" });
    const actions = mocks.invoke.mock.calls.map((call) => call[1].body.action);
    expect(actions).toContain("register");
    expect(actions).not.toContain("provision");
    expect(
      mocks.invoke.mock.calls.find((call) => call[1].body.action === "register")?.[1].body,
    ).toEqual(
      expect.objectContaining({
        contract_id: "contract",
        cpf_digits: "52998224725",
        consent_version: "v1",
      }),
    );
    expect(screen.queryByLabelText("CPF do titular")).not.toBeInTheDocument();
  });
  it("recovers existing registration on refresh without sending CPF again", async () => {
    mocks.invoke.mockResolvedValue({
      data: { contexts: [{ ...context, onboardingId: "existing", status: "READY_TO_PROVISION" }] },
    });
    mount();
    await screen.findByRole("button", { name: "Solicitar ativação na clínica" });
    expect(screen.queryByLabelText("CPF do titular")).not.toBeInTheDocument();
    expect(mocks.invoke.mock.calls.every((call) => call[1].body.action === "context")).toBe(true);
  });
  it.each(["UNKNOWN", "CLAIMED"])(
    "does not repeat uncertain provider effect: %s",
    async (status) => {
      mocks.invoke.mockResolvedValue({
        data: { contexts: [{ ...context, onboardingId: "existing", status }] },
      });
      mount();
      await screen.findByText(/A ativação anterior está em conferência/);
      expect(
        screen.queryByRole("button", { name: "Solicitar ativação na clínica" }),
      ).not.toBeInTheDocument();
    },
  );
  it("does not choose silently between contracts", async () => {
    mocks.invoke.mockResolvedValue({
      data: { contexts: [context, { ...context, contractId: "other" }] },
    });
    mount();
    await screen.findByLabelText("Contrato MobiMedical");
    await waitFor(() => expect(screen.queryByLabelText("CPF do titular")).not.toBeInTheDocument());
  });
});
