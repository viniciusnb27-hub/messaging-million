import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { afterEach, describe, expect, it, vi } from "vitest";

const mocks = vi.hoisted(() => ({
  preview: vi.fn(),
  confirm: vi.fn(),
  role: { active: true, isCLevel: true, loading: false },
}));
vi.mock("@/hooks/useUserRole", () => ({ useUserRole: () => mocks.role }));
vi.mock("@/hooks/useAvailableEmpresas", () => ({
  useAvailableEmpresas: () => ({
    empresas: [{ id: "empresa-1", name: "MobiMedical", slug: "mobimedical", role: "c_level" }],
    loading: false,
  }),
}));
vi.mock("@/stores/authStore", () => ({
  useAuthStore: (select: (state: { user: { id: string } }) => unknown) =>
    select({ user: { id: "user-1" } }),
}));
vi.mock("@/lib/empresa-selection", () => ({ getSelectedEmpresaId: () => "empresa-1" }));
vi.mock("@/lib/eva/clinic-auth-reconcile", async () => ({
  ...(await vi.importActual<typeof import("@/lib/eva/clinic-auth-reconcile")>(
    "@/lib/eva/clinic-auth-reconcile",
  )),
  previewAuthReconcile: mocks.preview,
  confirmAuthReconcile: mocks.confirm,
}));
vi.mock("sonner", () => ({ toast: { success: vi.fn() } }));
import MobiMedicalAuthReconcilePage from "@/pages/MobiMedicalAuthReconcilePage";

const preview = {
  empresaId: "empresa-1",
  userId: "11111111-1111-4111-8111-111111111111",
  displayName: "Pessoa",
  cpfMasked: "***.***.***-25",
  phoneMasked: null,
  fingerprint: "a".repeat(64),
  externalEffects: false as const,
  candidates: [
    {
      clientId: "22222222-2222-4222-8222-222222222222",
      name: "Cliente",
      phoneMasked: null,
      status: "active",
      blocked: false,
    },
    {
      clientId: "33333333-3333-4333-8333-333333333333",
      name: "Bloqueado",
      phoneMasked: null,
      status: "blocked",
      blocked: true,
    },
  ],
};
afterEach(() => {
  cleanup();
  vi.clearAllMocks();
  mocks.role = { active: true, isCLevel: true, loading: false };
});

describe("MobiMedical Auth reconciliation page", () => {
  it("fails closed without C-Level and does not call preview", () => {
    mocks.role.isCLevel = false;
    render(<MobiMedicalAuthReconcilePage />);
    expect(screen.getByRole("alert")).toHaveTextContent("Acesso restrito");
    expect(mocks.preview).not.toHaveBeenCalled();
  });
  it("previews, selects and confirms the explicit client", async () => {
    mocks.preview.mockResolvedValue(preview);
    mocks.confirm.mockResolvedValue({
      status: "COMPLETED",
      clientId: preview.candidates[0].clientId,
      userId: preview.userId,
      authLinkId: "44444444-4444-4444-8444-444444444444",
      commandId: "55555555-5555-4555-8555-555555555555",
      externalEffects: false,
    });
    render(<MobiMedicalAuthReconcilePage />);
    fireEvent.change(screen.getByLabelText("CPF"), { target: { value: "52998224725" } });
    fireEvent.click(screen.getByRole("button", { name: "Localizar" }));
    await waitFor(() =>
      expect(screen.getAllByText("Cliente", { exact: false }).length).toBeGreaterThan(1),
    );
    fireEvent.click(screen.getAllByRole("radio")[0]);
    fireEvent.change(screen.getByPlaceholderText(/Justificativa/), {
      target: { value: "Confirmação documental do mesmo paciente" },
    });
    fireEvent.click(screen.getByRole("checkbox"));
    fireEvent.click(screen.getByRole("button", { name: "Confirmar vínculo" }));
    await waitFor(() => expect(mocks.confirm).toHaveBeenCalledOnce());
    expect(screen.getByRole("alert")).toHaveTextContent("Vínculo concluído");
  });
  it("keeps blocked candidates disabled", async () => {
    mocks.preview.mockResolvedValue(preview);
    render(<MobiMedicalAuthReconcilePage />);
    fireEvent.change(screen.getByLabelText("CPF"), { target: { value: "52998224725" } });
    fireEvent.click(screen.getByRole("button", { name: "Localizar" }));
    await waitFor(() =>
      expect(screen.getByText("Bloqueado", { exact: false })).toBeInTheDocument(),
    );
    expect(
      screen.getByText("Bloqueado", { exact: false }).closest("label")?.querySelector("input"),
    ).toBeDisabled();
  });
  it("freezes an ambiguous decision and retries the same payload and key", async () => {
    mocks.preview.mockResolvedValue(preview);
    mocks.confirm.mockRejectedValueOnce(new Error("network unavailable")).mockResolvedValueOnce({
      status: "COMPLETED",
      clientId: preview.candidates[0].clientId,
      userId: preview.userId,
      authLinkId: "44444444-4444-4444-8444-444444444444",
      commandId: "55555555-5555-4555-8555-555555555555",
      externalEffects: false,
    });
    render(<MobiMedicalAuthReconcilePage />);
    fireEvent.change(screen.getByLabelText("CPF"), { target: { value: "52998224725" } });
    fireEvent.click(screen.getByRole("button", { name: "Localizar" }));
    await waitFor(() => expect(screen.getAllByRole("radio")).toHaveLength(2));
    fireEvent.click(screen.getAllByRole("radio")[0]);
    fireEvent.change(screen.getByLabelText("Justificativa"), {
      target: { value: "Confirmação documental do mesmo paciente" },
    });
    fireEvent.click(screen.getByRole("checkbox"));
    fireEvent.click(screen.getByRole("button", { name: "Confirmar vínculo" }));
    await waitFor(() => expect(screen.getByRole("alert")).toHaveTextContent("mesma tentativa"));
    expect(screen.getByLabelText("Justificativa")).toBeDisabled();
    expect(screen.getAllByRole("radio")[0]).toBeDisabled();
    fireEvent.click(screen.getByRole("button", { name: "Confirmar vínculo" }));
    await waitFor(() => expect(mocks.confirm).toHaveBeenCalledTimes(2));
    expect(mocks.confirm.mock.calls[0][0]).toEqual(mocks.confirm.mock.calls[1][0]);
    await waitFor(() => expect(screen.queryByRole("radio")).not.toBeInTheDocument());
  });
  it("prevents synchronous duplicate confirmations while the first call is pending", async () => {
    mocks.preview.mockResolvedValue(preview);
    let resolve!: (value: unknown) => void;
    mocks.confirm.mockImplementationOnce(
      () =>
        new Promise((done) => {
          resolve = done;
        }),
    );
    render(<MobiMedicalAuthReconcilePage />);
    fireEvent.change(screen.getByLabelText("CPF"), { target: { value: "52998224725" } });
    fireEvent.click(screen.getByRole("button", { name: "Localizar" }));
    await waitFor(() => expect(screen.getAllByRole("radio")).toHaveLength(2));
    fireEvent.click(screen.getAllByRole("radio")[0]);
    fireEvent.change(screen.getByLabelText("Justificativa"), {
      target: { value: "Confirmação documental do mesmo paciente" },
    });
    fireEvent.click(screen.getByRole("checkbox"));
    const button = screen.getByRole("button", { name: "Confirmar vínculo" });
    fireEvent.click(button);
    fireEvent.click(button);
    expect(mocks.confirm).toHaveBeenCalledTimes(1);
    expect(screen.getByLabelText("CPF")).toBeDisabled();
    resolve({
      status: "COMPLETED",
      clientId: preview.candidates[0].clientId,
      commandId: "55555555-5555-4555-8555-555555555555",
    });
    await waitFor(() => expect(screen.getByRole("alert")).toHaveTextContent("Vínculo concluído"));
  });
});
