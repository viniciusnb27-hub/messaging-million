import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import PatientTestResetPanel from "@/components/patient/PatientTestResetPanel";

const mocks = vi.hoisted(() => ({ getSession: vi.fn() }));
vi.mock("@/integrations/supabase/client", () => ({
  supabase: { auth: { getSession: mocks.getSession } },
}));

const targets = [
  { id: "642b0f3a-48e5-489c-997f-b3cc9ef6d3a0", name: "Ederson" },
  { id: "25214032-b9b5-4e06-bb38-861ff0965660", name: "Gabriel" },
  { id: "1d4c16ba-7a0d-483a-9f48-02e0259243fb", name: "Michael" },
];
function selectTarget(name = "Ederson") {
  fireEvent.click(screen.getByRole("button", { name: `Selecionar ${name}` }));
}

function confirmForm(name = "Ederson") {
  fireEvent.change(screen.getByLabelText("Motivo do reset"), {
    target: { value: "Homologação sintética autorizada" },
  });
  fireEvent.click(screen.getByLabelText(`Confirmo o reset somente da conta de teste ${name}.`));
}

describe("PatientTestResetPanel", () => {
  beforeEach(() => {
    mocks.getSession.mockReset().mockResolvedValue({
      data: { session: { access_token: "synthetic-user-session-token" } },
      error: null,
    });
    vi.stubGlobal("fetch", vi.fn());
  });

  afterEach(() => {
    cleanup();
    vi.unstubAllGlobals();
  });

  it("renders only the three fixed targets and does not start a request on selection", () => {
    render(<PatientTestResetPanel />);
    expect(
      screen.getByText(/O acesso antigo e o PIN serão revogados de forma irreversível/),
    ).toBeInTheDocument();
    expect(screen.getByText(/histórico de auditoria será preservado/)).toBeInTheDocument();
    expect(screen.getByText(/Será necessário cadastrar novamente/)).toBeInTheDocument();
    expect(screen.getByRole("button", { name: "Selecionar Ederson" })).toBeInTheDocument();
    expect(screen.getByRole("button", { name: "Selecionar Gabriel" })).toBeInTheDocument();
    expect(screen.getByRole("button", { name: "Selecionar Michael" })).toBeInTheDocument();
    expect(
      screen.queryByRole("button", { name: "Executar reset de teste" }),
    ).not.toBeInTheDocument();
    selectTarget();
    expect(fetch).not.toHaveBeenCalled();
    expect(mocks.getSession).not.toHaveBeenCalled();
  });

  it.each(targets)(
    "requires reason and explicit checkbox, then sends fixed target $name",
    async (selected) => {
      const fetchMock = vi.mocked(fetch).mockResolvedValue(Response.json({ stage: "COMPLETED" }));
      render(<PatientTestResetPanel />);
      selectTarget(selected.name);
      const submit = screen.getByRole("button", { name: "Executar reset de teste" });
      expect(submit).toBeDisabled();
      confirmForm(selected.name);
      fireEvent.click(submit);
      await waitFor(() => expect(fetchMock).toHaveBeenCalledOnce());
      expect(fetchMock).toHaveBeenCalledWith(
        "/api/patient-test-reset",
        expect.objectContaining({
          method: "POST",
          cache: "no-store",
          headers: {
            Authorization: "Bearer synthetic-user-session-token",
            "Content-Type": "application/json",
          },
          body: JSON.stringify({
            targetId: selected.id,
            reason: "Homologação sintética autorizada",
            confirmed: true,
          }),
        }),
      );
      expect(await screen.findByRole("status")).toHaveTextContent("Reset de teste concluído");
    },
  );

  it("blocks a trimmed 7-character reason and accepts 8 characters", async () => {
    const fetchMock = vi.mocked(fetch).mockResolvedValue(Response.json({ stage: "COMPLETED" }));
    render(<PatientTestResetPanel />);
    selectTarget();
    const reason = screen.getByLabelText("Motivo do reset");
    expect(screen.getByText(/pelo menos 8 caracteres/)).toBeInTheDocument();
    fireEvent.change(reason, { target: { value: "1234567" } });
    fireEvent.click(screen.getByLabelText("Confirmo o reset somente da conta de teste Ederson."));
    const submit = screen.getByRole("button", { name: "Executar reset de teste" });
    expect(submit).toBeDisabled();
    fireEvent.click(submit);
    expect(fetchMock).not.toHaveBeenCalled();

    fireEvent.change(reason, { target: { value: "12345678" } });
    expect(submit).toBeEnabled();
    fireEvent.click(submit);
    await waitFor(() => expect(fetchMock).toHaveBeenCalledOnce());
    expect(fetchMock).toHaveBeenCalledWith(
      "/api/patient-test-reset",
      expect.objectContaining({
        body: JSON.stringify({ targetId: targets[0].id, reason: "12345678", confirmed: true }),
      }),
    );
  });

  it.each([
    [401, "não autorizou"],
    [403, "não está autorizada"],
    [409, "bloqueada"],
    [423, "bloqueada"],
  ])("shows a neutral non-success outcome for HTTP %s", async (status, text) => {
    vi.mocked(fetch).mockResolvedValue(Response.json({ stage: "COMPLETED" }, { status }));
    render(<PatientTestResetPanel />);
    selectTarget();
    confirmForm();
    fireEvent.click(screen.getByRole("button", { name: "Executar reset de teste" }));
    expect(await screen.findByRole("status")).toHaveTextContent(text as string);
    expect(screen.getByRole("status")).not.toHaveTextContent("Reset de teste concluído");
  });

  it("does not claim success for a pending receipt", async () => {
    vi.mocked(fetch).mockResolvedValue(Response.json({ stage: "PENDING" }));
    render(<PatientTestResetPanel />);
    selectTarget();
    confirmForm();
    fireEvent.click(screen.getByRole("button", { name: "Executar reset de teste" }));
    expect(await screen.findByRole("status")).toHaveTextContent("ainda pendente");
    expect(screen.getByRole("status")).not.toHaveTextContent("Reset de teste concluído");
  });

  it("allows only one in-flight request and disables target changes until it finishes", async () => {
    let finish!: (response: Response) => void;
    const fetchMock = vi
      .mocked(fetch)
      .mockImplementation(() => new Promise<Response>((resolve) => (finish = resolve)));
    render(<PatientTestResetPanel />);
    selectTarget();
    confirmForm();
    fireEvent.click(screen.getByRole("button", { name: "Executar reset de teste" }));
    await waitFor(() => expect(fetchMock).toHaveBeenCalledOnce());
    expect(screen.getByRole("button", { name: "Processando…" })).toBeDisabled();
    for (const name of ["Ederson", "Gabriel", "Michael"])
      expect(screen.getByRole("button", { name: `Selecionar ${name}` })).toBeDisabled();
    fireEvent.click(screen.getByRole("button", { name: "Processando…" }));
    expect(fetchMock).toHaveBeenCalledOnce();
    finish(Response.json({ stage: "COMPLETED" }));
    expect(await screen.findByRole("status")).toHaveTextContent("Reset de teste concluído");
  });

  it("does not call the CRM host without a current authenticated session", async () => {
    mocks.getSession.mockResolvedValueOnce({ data: { session: null }, error: null });
    render(<PatientTestResetPanel />);
    selectTarget();
    confirmForm();
    fireEvent.click(screen.getByRole("button", { name: "Executar reset de teste" }));
    expect(await screen.findByRole("status")).toHaveTextContent("confirmar a sessão atual");
    expect(fetch).not.toHaveBeenCalled();
  });
});
