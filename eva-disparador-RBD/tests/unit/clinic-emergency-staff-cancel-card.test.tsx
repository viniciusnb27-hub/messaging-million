import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

// "Encerrar pronto atendimento" on the CRM client card (20261031232910). The Edge call is
// mocked at the supabase client; the lib, react-query and the component are real.
const m = vi.hoisted(() => ({ invoke: vi.fn() }));
vi.mock("@/integrations/supabase/client", () => ({
  supabase: { functions: { invoke: m.invoke } },
}));

import { ClinicEmergencyStaffCancelCard } from "@/components/eva/ClinicEmergencyStaffCancelCard";
import {
  staffCancelMessage,
  staffCancelOpenPa,
  staffCancelReason,
  StaffCancelRetryError,
} from "@/lib/eva/clinic-emergency-staff-cancel";

const empresaId = "11111111-1111-4111-8111-111111111111";
const clientId = "33333333-3333-4333-8333-333333333333";
const reason = "Paciente avisou que não vai entrar";

type Body = { action?: string; reason?: string };
let cancelAnswer: { data: unknown; error: unknown };
let available = true;

beforeEach(() => {
  available = true;
  cancelAnswer = { data: { ok: true, outcome: "CANCELED", newVisitAvailable: true }, error: null };
  m.invoke.mockImplementation(async (_name: string, options: { body: Body }) =>
    options.body.action === "staff_cancel_status"
      ? { data: { ok: true, available }, error: null }
      : cancelAnswer,
  );
});
afterEach(() => {
  cleanup();
  vi.clearAllMocks();
});

function renderCard(enabled = true) {
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
  return render(
    <QueryClientProvider client={client}>
      <ClinicEmergencyStaffCancelCard empresaId={empresaId} clientId={clientId} enabled={enabled} />
    </QueryClientProvider>,
  );
}

async function openDialog() {
  fireEvent.click(await screen.findByRole("button", { name: "Encerrar pronto atendimento" }));
  return screen.findByRole("alertdialog");
}

function confirmButton(dialog: HTMLElement) {
  return Array.from(dialog.querySelectorAll("button")).find(
    (button) => button.textContent === "Encerrar pronto atendimento",
  ) as HTMLButtonElement;
}

describe("ClinicEmergencyStaffCancelCard", () => {
  it("renders nothing and never calls the server without the capability", async () => {
    const view = renderCard(false);
    await new Promise((resolve) => setTimeout(resolve, 20));
    expect(view.container.innerHTML).toBe("");
    expect(m.invoke).not.toHaveBeenCalled();
  });

  it("renders nothing when there is no open visit to end", async () => {
    available = false;
    const view = renderCard();
    await waitFor(() => expect(m.invoke).toHaveBeenCalledTimes(1));
    expect(view.container.innerHTML).toBe("");
  });

  it("asks only with the company and the client", async () => {
    renderCard();
    await screen.findByRole("button", { name: "Encerrar pronto atendimento" });
    expect(m.invoke).toHaveBeenCalledWith("eva-clinic-emergency-session", {
      body: {
        action: "staff_cancel_status",
        empresa_id: empresaId,
        beneficiary_client_id: clientId,
      },
    });
  });

  it("needs a reason of 10 to 300 characters before confirming", async () => {
    renderCard();
    const dialog = await openDialog();
    const field = screen.getByLabelText("Motivo (obrigatório)");
    expect(confirmButton(dialog).disabled).toBe(true);
    fireEvent.change(field, { target: { value: "   curto   " } });
    expect(confirmButton(dialog).disabled).toBe(true);
    fireEvent.change(field, { target: { value: reason } });
    expect(confirmButton(dialog).disabled).toBe(false);
    expect(field.getAttribute("maxlength")).toBe("300");
  });

  it("ends the visit with the trimmed reason and says so in plain Portuguese", async () => {
    renderCard();
    const dialog = await openDialog();
    fireEvent.change(screen.getByLabelText("Motivo (obrigatório)"), {
      target: { value: `  ${reason}  ` },
    });
    fireEvent.click(confirmButton(dialog));
    expect(
      await screen.findByText(
        "Pronto atendimento encerrado. O paciente saiu da fila e pode iniciar um novo atendimento.",
      ),
    ).toBeTruthy();
    expect(m.invoke).toHaveBeenCalledWith("eva-clinic-emergency-session", {
      body: {
        action: "staff_cancel",
        empresa_id: empresaId,
        beneficiary_client_id: clientId,
        reason,
      },
    });
  });

  it("keeps the outcome on screen after the visit closes", async () => {
    renderCard();
    const dialog = await openDialog();
    fireEvent.change(screen.getByLabelText("Motivo (obrigatório)"), { target: { value: reason } });
    available = false;
    fireEvent.click(confirmButton(dialog));
    const status = await screen.findByRole("status");
    expect(status.textContent).toContain("Pronto atendimento encerrado");
    await waitFor(() =>
      expect(screen.queryByRole("button", { name: "Encerrar pronto atendimento" })).toBeNull(),
    );
    expect(screen.getByRole("status")).toBeTruthy();
  });

  it.each([
    [
      { ok: false, outcome: "IN_CARE", externalEffects: true },
      "O médico já está atendendo este paciente, então o pronto atendimento não foi encerrado.",
    ],
    [{ ok: true, outcome: "ALREADY_ENDED" }, "Este pronto atendimento já estava encerrado."],
    [
      { ok: false, outcome: "UNAVAILABLE" },
      "Encerrar por aqui está indisponível para este atendimento. Nada mudou.",
    ],
    [
      { ok: false, outcome: "NOT_CONFIRMED" },
      "Não foi possível confirmar o encerramento. Nada mudou. Tente de novo em alguns instantes.",
    ],
  ])("shows the outcome %o", async (data, text) => {
    cancelAnswer = { data, error: null };
    renderCard();
    const dialog = await openDialog();
    fireEvent.change(screen.getByLabelText("Motivo (obrigatório)"), { target: { value: reason } });
    fireEvent.click(confirmButton(dialog));
    expect(await screen.findByText(text)).toBeTruthy();
  });

  it("a failure (503) asks to try again", async () => {
    cancelAnswer = { data: null, error: { status: 503 } };
    renderCard();
    const dialog = await openDialog();
    fireEvent.change(screen.getByLabelText("Motivo (obrigatório)"), { target: { value: reason } });
    fireEvent.click(confirmButton(dialog));
    expect((await screen.findByRole("alert")).textContent).toBe(
      "Não foi possível encerrar agora. Nada mudou. Tente de novo em alguns instantes.",
    );
  });
});

describe("clinic-emergency-staff-cancel lib", () => {
  it("validates the reason like the server", () => {
    expect(staffCancelReason("  curto  ")).toBeNull();
    expect(staffCancelReason("x".repeat(301))).toBeNull();
    expect(staffCancelReason(`  ${"x".repeat(300)}  `)).toBe("x".repeat(300));
    expect(staffCancelReason("0123456789")).toBe("0123456789");
  });

  it("never sends an invalid reason", async () => {
    await expect(staffCancelOpenPa(empresaId, clientId, "curto")).rejects.toBeInstanceOf(
      StaffCancelRetryError,
    );
    expect(m.invoke).not.toHaveBeenCalled();
  });

  it("an unknown outcome is a retry, not a success", async () => {
    cancelAnswer = { data: { ok: true, outcome: "DELETED" }, error: null };
    await expect(staffCancelOpenPa(empresaId, clientId, reason)).rejects.toBeInstanceOf(
      StaffCancelRetryError,
    );
  });

  it("never promises a new visit the server did not confirm", async () => {
    cancelAnswer = {
      data: { ok: true, outcome: "ALREADY_ENDED", newVisitAvailable: true },
      error: null,
    };
    expect(await staffCancelOpenPa(empresaId, clientId, reason)).toEqual({
      outcome: "ALREADY_ENDED",
      newVisitAvailable: false,
    });
    expect(staffCancelMessage({ outcome: "CANCELED", newVisitAvailable: false }).text).toBe(
      "Pronto atendimento encerrado. O paciente saiu da fila.",
    );
  });

  it("never names the clinic provider", () => {
    const outcomes = [
      "CANCELED",
      "ALREADY_ENDED",
      "IN_CARE",
      "NOT_OPEN",
      "UNAVAILABLE",
      "NOT_CONFIRMED",
    ] as const;
    const texts = [
      ...outcomes.map((outcome) => staffCancelMessage({ outcome, newVisitAvailable: true }).text),
      staffCancelMessage("RETRY").text,
    ];
    for (const text of texts) expect(text).not.toMatch(/lsx|mobmedical|provedor|clínica parceira/i);
  });
});
