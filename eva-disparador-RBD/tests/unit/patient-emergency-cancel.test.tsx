import { act, cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

// "Encerrar consulta" in the patient portal. The server call is mocked at the
// clinic-client boundary; the hooks, react-query and the component are real.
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
vi.mock("@/components/patient/PatientFinanceSections", () => ({
  PatientSupportLink: () => <a href="https://wa.invalid">Falar com a equipe no WhatsApp</a>,
}));

import PatientEmergencyCancel from "@/components/patient/PatientEmergencyCancel";
import { EMERGENCY_CANCEL_CONFIRM_TEXT } from "@/lib/eva/clinic-emergency-cancel-text";

const scope = { empresaId: "company", productId: "product", beneficiaryClientId: "holder" };

function renderCancel(props: Partial<Parameters<typeof PatientEmergencyCancel>[0]> = {}) {
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
  const invalidate = vi.spyOn(client, "invalidateQueries");
  const onClosed = vi.fn();
  const onPendingChange = vi.fn();
  const view = render(
    <QueryClientProvider client={client}>
      <PatientEmergencyCancel
        scope={scope}
        active
        onClosed={onClosed}
        onPendingChange={onPendingChange}
        {...props}
      />
    </QueryClientProvider>,
  );
  return { ...view, client, invalidate, onClosed, onPendingChange };
}

async function openAndConfirm() {
  fireEvent.click(await screen.findByRole("button", { name: "Encerrar consulta" }));
  fireEvent.click(screen.getByRole("button", { name: "Sim, encerrar consulta" }));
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

describe("PatientEmergencyCancel", () => {
  it("shows nothing and asks nothing when there is no open visit", () => {
    renderCancel({ active: false });
    expect(screen.queryByRole("button", { name: "Encerrar consulta" })).toBeNull();
    expect(m.status).not.toHaveBeenCalled();
  });

  it("asks the server first and sends only the scope", async () => {
    renderCancel();
    await screen.findByRole("button", { name: "Encerrar consulta" });
    expect(m.status).toHaveBeenCalledWith("eva-clinic-emergency-session", {
      body: {
        action: "cancel_status",
        empresa_id: "company",
        product_id: "product",
        beneficiary_client_id: "holder",
      },
    });
  });

  it.each([
    [
      "the company flag is off or it is the old free 207 visit",
      { data: { ok: true, available: false }, error: null },
    ],
    ["the check failed", { data: null, error: new Error("patient_operation_failed") }],
  ])("hides the button when %s", async (_label, answer) => {
    m.status.mockResolvedValue(answer);
    renderCancel();
    await waitFor(() => expect(m.status).toHaveBeenCalled());
    await act(async () => undefined);
    expect(screen.queryByRole("button", { name: "Encerrar consulta" })).toBeNull();
  });

  it("asks for confirmation first and sends nothing until confirmed", async () => {
    renderCancel();
    fireEvent.click(await screen.findByRole("button", { name: "Encerrar consulta" }));
    expect(screen.getByText(EMERGENCY_CANCEL_CONFIRM_TEXT)).toBeTruthy();
    expect(EMERGENCY_CANCEL_CONFIRM_TEXT).toBe(
      "Você vai sair da fila. Se o médico ainda não entrou, a consulta é encerrada.",
    );
    expect(document.activeElement).toBe(
      screen.getByRole("button", { name: "Sim, encerrar consulta" }),
    );
    expect(m.cancel).not.toHaveBeenCalled();
    fireEvent.click(screen.getByRole("button", { name: "Continuar na fila" }));
    expect(screen.queryByText(EMERGENCY_CANCEL_CONFIRM_TEXT)).toBeNull();
    expect(document.activeElement).toBe(screen.getByRole("button", { name: "Encerrar consulta" }));
    expect(m.cancel).not.toHaveBeenCalled();
  });

  it("ends the visit: scope only, button gone at once, focus on the persistent status", async () => {
    const { invalidate, onClosed } = renderCancel();
    const region = await screen.findByRole("status");
    await openAndConfirm();
    await screen.findByText(/Consulta encerrada\. Você saiu da fila e pode iniciar/);
    expect(m.cancel).toHaveBeenCalledTimes(1);
    expect(m.cancel).toHaveBeenCalledWith("eva-clinic-emergency-session", {
      body: {
        action: "cancel",
        empresa_id: "company",
        product_id: "product",
        beneficiary_client_id: "holder",
      },
    });
    // Same live region before and after: it is never re-created.
    expect(screen.getByRole("status")).toBe(region);
    expect(document.activeElement).toBe(region);
    expect(screen.queryByRole("button", { name: "Encerrar consulta" })).toBeNull();
    expect(onClosed).toHaveBeenCalledTimes(1);
    expect(invalidate).toHaveBeenCalledWith({ queryKey: ["eva-client-health"] });
  });

  it("does not promise a new visit the server did not confirm", async () => {
    m.cancel.mockResolvedValueOnce({
      data: { ok: true, outcome: "CANCELED", newVisitAvailable: false },
      error: null,
    });
    renderCancel();
    await openAndConfirm();
    const status = await screen.findByText("Consulta encerrada. Você saiu da fila.");
    expect(status.textContent).not.toMatch(/novo atendimento/);
  });

  it("keeps the result on screen after the visit is gone", async () => {
    const view = renderCancel();
    await openAndConfirm();
    await screen.findByText(/Consulta encerrada/);
    view.rerender(
      <QueryClientProvider client={view.client}>
        <PatientEmergencyCancel scope={scope} active={false} />
      </QueryClientProvider>,
    );
    expect(screen.getByText(/Consulta encerrada/)).toBeTruthy();
    expect(screen.queryByRole("button", { name: "Encerrar consulta" })).toBeNull();
  });

  it("shows a loading state and ignores a double click", async () => {
    let resolve: (value: unknown) => void = () => undefined;
    m.cancel.mockReturnValueOnce(new Promise((done) => (resolve = done)));
    const { onPendingChange } = renderCancel();
    await openAndConfirm();
    const confirm = await screen.findByRole("button", { name: "Encerrando…" });
    expect((confirm as HTMLButtonElement).disabled).toBe(true);
    expect(screen.getByRole("button", { name: "Continuar na fila" })).toHaveProperty(
      "disabled",
      true,
    );
    expect(screen.getByRole("status").textContent).toBe("Encerrando sua consulta…");
    fireEvent.click(confirm);
    fireEvent.click(confirm);
    await waitFor(() => expect(onPendingChange).toHaveBeenCalledWith(true));
    await act(async () =>
      resolve({ data: { ok: true, outcome: "CANCELED", newVisitAvailable: true }, error: null }),
    );
    await screen.findByText(/Consulta encerrada/);
    expect(m.cancel).toHaveBeenCalledTimes(1);
    expect(onPendingChange).toHaveBeenLastCalledWith(false);
  });

  it("a doctor already attending: says so, keeps the visit and the button", async () => {
    m.cancel.mockResolvedValueOnce({ data: { ok: false, outcome: "IN_CARE" }, error: null });
    const { onClosed } = renderCancel();
    await openAndConfirm();
    const alert = await screen.findByRole("alert");
    expect(alert.textContent).toMatch(/Um médico já está atendendo você/);
    expect(alert.textContent).toMatch(/Continuar pronto atendimento/);
    expect(onClosed).not.toHaveBeenCalled();
    expect(screen.getByRole("button", { name: "Encerrar consulta" })).toBeTruthy();
  });

  it("not allowed here (flag turned off meanwhile, old free visit): neutral alert, nothing released", async () => {
    m.cancel.mockResolvedValueOnce({ data: { ok: false, outcome: "UNAVAILABLE" }, error: null });
    const { onClosed } = renderCancel();
    await openAndConfirm();
    const alert = await screen.findByRole("alert");
    expect(alert.textContent).toMatch(/Não é possível encerrar esta consulta por aqui/);
    expect(onClosed).not.toHaveBeenCalled();
  });

  it("already ended: plain message without a promise, and the visit is released", async () => {
    m.cancel.mockResolvedValueOnce({ data: { ok: true, outcome: "ALREADY_ENDED" }, error: null });
    const { onClosed } = renderCancel();
    await openAndConfirm();
    await screen.findByText("Esta consulta já estava encerrada.");
    expect(onClosed).toHaveBeenCalledTimes(1);
  });

  it("not confirmed: neutral message with support, nothing released", async () => {
    m.cancel.mockResolvedValueOnce({ data: { ok: false, outcome: "NOT_CONFIRMED" }, error: null });
    const { onClosed } = renderCancel();
    await openAndConfirm();
    const alert = await screen.findByRole("alert");
    expect(alert.textContent).toMatch(/Não conseguimos encerrar a consulta agora/);
    expect(screen.getByRole("link", { name: /WhatsApp/ })).toBeTruthy();
    expect(onClosed).not.toHaveBeenCalled();
  });

  it.each([
    ["a network failure", { data: null, error: new Error("patient_auth_unavailable") }],
    ["an unknown answer", { data: { ok: true, outcome: "DONE" }, error: null }],
  ])("%s: 'tente de novo', and a second try is allowed", async (_label, answer) => {
    m.cancel.mockResolvedValueOnce(answer);
    renderCancel();
    await openAndConfirm();
    const alert = await screen.findByRole("alert");
    expect(alert.textContent).toMatch(/Confira sua conexão e tente de novo/);
    fireEvent.click(screen.getByRole("button", { name: "Sim, encerrar consulta" }));
    await screen.findByText(/Consulta encerrada/);
    expect(m.cancel).toHaveBeenCalledTimes(2);
  });

  it("refuses to call for a scope that is not the patient's own", async () => {
    m.scope.mockResolvedValue({ empresaId: "other-company", productId: "product" });
    renderCancel();
    await waitFor(() => expect(m.scope).toHaveBeenCalled());
    await act(async () => undefined);
    expect(screen.queryByRole("button", { name: "Encerrar consulta" })).toBeNull();
    expect(m.status).not.toHaveBeenCalled();
    expect(m.cancel).not.toHaveBeenCalled();
  });

  it("never names the clinical provider to the patient", async () => {
    const outcomes = [
      "CANCELED",
      "ALREADY_ENDED",
      "IN_CARE",
      "NOT_OPEN",
      "UNAVAILABLE",
      "NOT_CONFIRMED",
    ];
    for (const outcome of outcomes) {
      m.cancel.mockResolvedValueOnce({ data: { ok: false, outcome }, error: null });
      const view = renderCancel();
      await openAndConfirm();
      await waitFor(() =>
        expect(
          view.container.querySelector(".patient-pa-cancel-result") ??
            (screen.getByRole("status").textContent ? screen.getByRole("status") : null),
        ).not.toBeNull(),
      );
      expect(view.container.textContent).not.toMatch(/lsx/i);
      cleanup();
    }
  });
});
