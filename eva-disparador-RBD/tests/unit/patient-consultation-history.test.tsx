// F11: histórico de consultas no portal (flag eva.portal_historico_consultas).
import { render, screen } from "@testing-library/react";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { beforeEach, describe, expect, it, vi } from "vitest";

const request = vi.fn();
vi.mock("@/lib/patient-auth-client", () => ({
  patientDataRequest: (...args: unknown[]) => request(...args),
}));
vi.mock("@/hooks/usePatientAuth", () => ({
  usePatientCompatibleAuth: () => ({ user: { id: "u1" } }),
}));

import PatientConsultationHistory, {
  consultationHistoryStatus,
} from "@/components/patient/PatientConsultationHistory";

function view() {
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
  return render(
    <QueryClientProvider client={client}>
      <PatientConsultationHistory />
    </QueryClientProvider>,
  );
}

describe("PatientConsultationHistory", () => {
  beforeEach(() => request.mockReset());

  it("flag desligada não mostra nada", async () => {
    request.mockResolvedValue({ enabled: false, items: [], externalEffects: false });
    const { container } = view();
    await vi.waitFor(() => expect(request).toHaveBeenCalled());
    expect(container.textContent).toBe("");
  });

  it("mostra consultas do paciente e o primeiro nome do dependente", async () => {
    request.mockResolvedValue({
      enabled: true,
      externalEffects: false,
      items: [
        {
          requestId: "r1",
          who: "self",
          firstName: null,
          specialty: "Dermatologia",
          at: "2099-10-30T13:00:00Z",
          status: "CONFIRMED",
        },
        {
          requestId: "r2",
          who: "dependent",
          firstName: "Ana",
          specialty: null,
          at: null,
          status: "PENDING",
        },
      ],
    });
    view();
    expect(await screen.findByText("Dermatologia")).toBeTruthy();
    expect(screen.getByText(/Ana/)).toBeTruthy();
    expect(screen.getByText("Confirmada")).toBeTruthy();
    expect(screen.getByText("Em andamento")).toBeTruthy();
  });

  it("consulta antiga nunca aparece como Em andamento", async () => {
    // Caso do dono: pedido de 29/10/2026 11:00 parado em AWAITING_PROVIDER_RECHECK (PENDING).
    request.mockResolvedValue({
      enabled: true,
      externalEffects: false,
      items: [
        {
          requestId: "r3",
          who: "self",
          firstName: null,
          specialty: "Nutricionista",
          at: "2026-10-29T14:00:00Z",
          status: "PENDING",
        },
      ],
    });
    const { container } = view();
    await vi.waitFor(() => expect(container.textContent).toContain("Não confirmada"));
    expect(container.textContent).not.toContain("Em andamento");
  });

  it("status pela data: passada confirmada é Realizada, passada pendente é Não confirmada", () => {
    const now = Date.parse("2026-11-09T12:00:00Z");
    const past = "2026-10-29T14:00:00Z";
    const future = "2026-11-17T16:00:00Z";
    expect(consultationHistoryStatus({ status: "PENDING", at: past }, now)).toBe("Não confirmada");
    expect(consultationHistoryStatus({ status: "CONFIRMED", at: past }, now)).toBe("Realizada");
    expect(consultationHistoryStatus({ status: "REJECTED", at: past }, now)).toBe("Não realizada");
    expect(consultationHistoryStatus({ status: "PENDING", at: future }, now)).toBe("Em andamento");
    expect(consultationHistoryStatus({ status: "CONFIRMED", at: future }, now)).toBe("Confirmada");
    expect(consultationHistoryStatus({ status: "PENDING", at: null }, now)).toBe("Em andamento");
  });

  it("resposta inválida não quebra a tela", async () => {
    request.mockResolvedValue({ enabled: true });
    const { container } = view();
    await vi.waitFor(() => expect(request).toHaveBeenCalled());
    expect(container.textContent).toBe("");
  });
});
