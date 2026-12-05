import { useState } from "react";
import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

// Popup "Conectando você com o médico". The server is mocked at the clinic-client
// boundary; the cancel hooks, react-query and the component are real.
const m = vi.hoisted(() => ({
  status: vi.fn(),
  cancel: vi.fn(),
  scope: vi.fn(),
}));
vi.mock("@/hooks/usePatientAuth", () => ({
  usePatientCompatibleAuth: () => ({ user: { id: "patient" } }),
}));
vi.mock("@/lib/empresa-selection", () => ({ getSelectedEmpresaId: () => null }));
vi.mock("@/lib/eva/clinic-client", () => ({
  usePrefetchClinicTimes: () => undefined,
  fetchClientScope: m.scope,
  invokePatientFunction: (name: string, options: { body: { action?: string } }) =>
    options.body.action === "cancel_status" ? m.status(name, options) : m.cancel(name, options),
  isPatientPortalAccountOnlyState: (value: { accountOnly?: boolean }) =>
    value?.accountOnly === true,
}));

import PatientQueueModal, { type PatientQueuePhase } from "@/components/patient/PatientQueueModal";

const scope = { empresaId: "company", productId: "product", beneficiaryClientId: "holder" };

function Harness({
  initial,
  onRetry = () => {},
  onCancelled = () => {},
  onClose = () => {},
}: {
  initial: PatientQueuePhase | null;
  onRetry?: () => void;
  onCancelled?: () => void;
  onClose?: () => void;
}) {
  // Same shape as the page: the modal exists while a phase is set.
  const [phase, setPhase] = useState<PatientQueuePhase | null>(initial);
  return (
    <>
      <button type="button" onClick={() => setPhase("waiting")}>
        entrar na fila
      </button>
      <button type="button" onClick={() => setPhase("ready")}>
        video chegou
      </button>
      <button type="button" onClick={() => setPhase(null)}>
        fechar sozinho
      </button>
      {phase ? (
        <PatientQueueModal
          phase={phase}
          scope={scope}
          onRetry={onRetry}
          onClose={onClose}
          onCancelled={onCancelled}
        />
      ) : null}
    </>
  );
}

function renderHarness(props: Parameters<typeof Harness>[0]) {
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
  return render(
    <QueryClientProvider client={client}>
      <Harness {...props} />
    </QueryClientProvider>,
  );
}

beforeEach(() => {
  m.scope.mockResolvedValue({ empresaId: "company", productId: "product" });
  m.status.mockResolvedValue({ data: { ok: true, available: true }, error: null });
  m.cancel.mockResolvedValue({
    data: { ok: true, outcome: "CANCELED", newVisitAvailable: true },
    error: null,
  });
});
afterEach(() => {
  cleanup();
  vi.clearAllMocks();
});

describe("PatientQueueModal", () => {
  it("opens when the request enters the queue, with the texts, tips and an accessible dialog", () => {
    renderHarness({ initial: null });
    expect(screen.queryByRole("dialog")).toBeNull();
    fireEvent.click(screen.getByRole("button", { name: "entrar na fila" }));
    const dialog = screen.getByRole("dialog", { name: "Conectando você com o médico" });
    expect(dialog.getAttribute("aria-modal")).toBe("true");
    expect(screen.getByText("Você está na fila. Não feche esta tela.")).toBeTruthy();
    expect(screen.getByRole("status").textContent).toContain("Você está na fila");
    expect(screen.getByTestId("patient-queue-position").textContent).toBe(
      "Aguardando o próximo médico disponível",
    );
    expect(screen.getByText(/câmera e do microfone/)).toBeTruthy();
    expect(screen.getByText(/boa internet/)).toBeTruthy();
    expect(screen.getByText(/documento com foto/)).toBeTruthy();
  });

  it("keeps the focus inside the dialog (Tab wraps)", async () => {
    renderHarness({ initial: "waiting" });
    const open = await screen.findByTestId("patient-queue-cancel-open");
    open.focus();
    fireEvent.keyDown(open, { key: "Tab" });
    expect(document.activeElement).toBe(open);
    fireEvent.keyDown(open, { key: "Tab", shiftKey: true });
    expect(document.activeElement).toBe(open);
    expect(screen.getByRole("dialog").contains(document.activeElement)).toBe(true);
  });

  it("turns into 'Médico pronto! Abrindo o vídeo…' when the video link arrives", () => {
    renderHarness({ initial: "waiting" });
    fireEvent.click(screen.getByRole("button", { name: "video chegou" }));
    expect(screen.getByRole("dialog", { name: "Médico pronto!" })).toBeTruthy();
    expect(screen.getByRole("status").textContent).toBe("Médico pronto! Abrindo o vídeo…");
    expect(screen.queryByTestId("patient-queue-cancel-open")).toBeNull();
  });

  it("closes by itself when the page drops the phase", () => {
    renderHarness({ initial: "ready" });
    fireEvent.click(screen.getByRole("button", { name: "fechar sozinho" }));
    expect(screen.queryByRole("dialog")).toBeNull();
  });

  it("'Cancelar atendimento' asks for confirmation, then calls the existing cancel", async () => {
    const onCancelled = vi.fn();
    renderHarness({ initial: "waiting", onCancelled });
    fireEvent.click(await screen.findByRole("button", { name: "Cancelar atendimento" }));
    expect(m.cancel).not.toHaveBeenCalled();
    fireEvent.click(screen.getByRole("button", { name: "Sim, cancelar atendimento" }));
    await waitFor(() => expect(onCancelled).toHaveBeenCalledTimes(1));
    expect(m.cancel).toHaveBeenCalledTimes(1);
    expect(m.cancel.mock.calls[0][1].body).toEqual({
      action: "cancel",
      empresa_id: "company",
      product_id: "product",
      beneficiary_client_id: "holder",
    });
  });

  it("'Continuar na fila' backs out of the confirmation without cancelling", async () => {
    renderHarness({ initial: "waiting" });
    fireEvent.click(await screen.findByRole("button", { name: "Cancelar atendimento" }));
    fireEvent.click(screen.getByRole("button", { name: "Continuar na fila" }));
    expect(m.cancel).not.toHaveBeenCalled();
    expect(screen.getByRole("button", { name: "Cancelar atendimento" })).toBeTruthy();
  });

  it("a doctor already attending keeps the modal and explains it", async () => {
    m.cancel.mockResolvedValue({
      data: { ok: true, outcome: "IN_CARE", newVisitAvailable: false },
      error: null,
    });
    const onCancelled = vi.fn();
    renderHarness({ initial: "waiting", onCancelled });
    fireEvent.click(await screen.findByRole("button", { name: "Cancelar atendimento" }));
    fireEvent.click(screen.getByRole("button", { name: "Sim, cancelar atendimento" }));
    expect((await screen.findByRole("alert")).textContent).toContain("médico já está atendendo");
    expect(onCancelled).not.toHaveBeenCalled();
  });

  it("hides the cancel button when the server does not offer it", async () => {
    m.status.mockResolvedValue({ data: { ok: true, available: false }, error: null });
    renderHarness({ initial: "waiting" });
    await waitFor(() => expect(m.status).toHaveBeenCalled());
    expect(screen.queryByRole("button", { name: "Cancelar atendimento" })).toBeNull();
  });

  it("on failure shows a clear message with 'Tentar de novo' and a way out", () => {
    const onRetry = vi.fn();
    const onClose = vi.fn();
    renderHarness({ initial: "error", onRetry, onClose });
    expect(screen.getByRole("dialog", { name: "Não foi possível conectar" })).toBeTruthy();
    expect(screen.getByRole("status").textContent).toContain("Tente de novo");
    fireEvent.click(screen.getByRole("button", { name: "Tentar de novo" }));
    expect(onRetry).toHaveBeenCalledTimes(1);
    fireEvent.keyDown(screen.getByRole("dialog"), { key: "Escape" });
    expect(onClose).toHaveBeenCalledTimes(1);
    fireEvent.click(screen.getByRole("button", { name: "Fechar" }));
    expect(onClose).toHaveBeenCalledTimes(2);
  });

  it("does not let Escape leave the queue while waiting", () => {
    const onClose = vi.fn();
    renderHarness({ initial: "waiting", onClose });
    fireEvent.keyDown(screen.getByRole("dialog"), { key: "Escape" });
    expect(onClose).not.toHaveBeenCalled();
  });
});
