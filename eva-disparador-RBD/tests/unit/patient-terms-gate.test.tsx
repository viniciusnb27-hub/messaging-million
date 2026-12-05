import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { afterEach, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";
import { PatientTermsGate } from "@/components/patient/PatientTermsOfUse";
import { PATIENT_TERMS_OF_USE } from "@/lib/patient-terms-of-use";

const mocks = vi.hoisted(() => ({
  status: vi.fn(),
  accept: vi.fn(),
  refresh: vi.fn(async () => undefined),
  signOut: vi.fn(async () => undefined),
  userId: "patient-1",
}));
vi.mock("@/hooks/usePatientAuth", () => ({
  usePatientAuth: () => ({
    session: {
      enabled: true,
      state: "authenticated",
      pinConfigured: true,
      user: { id: mocks.userId },
    },
    refresh: mocks.refresh,
    signOut: mocks.signOut,
  }),
}));
vi.mock("@/lib/patient-auth-client", () => ({
  patientDataRequest: (kind: string, name: string) => mocks.status(kind, name),
  patientAuthRequest: (path: string, body: unknown) => mocks.accept(path, body),
}));

const current = {
  versionId: PATIENT_TERMS_OF_USE.versionId,
  contentSha256: PATIENT_TERMS_OF_USE.contentSha256,
};

function renderGate() {
  return render(
    <PatientTermsGate>
      <p>Portal liberado</p>
    </PatientTermsGate>,
  );
}

beforeEach(() => {
  mocks.status.mockReset();
  mocks.accept.mockReset();
  mocks.refresh.mockClear();
  mocks.userId = "patient-1";
});
afterEach(() => cleanup());

describe("PatientTermsGate", () => {
  // The legal text renders through a lazily loaded react-markdown; load it once
  // up front so the first render does not race the module transform.
  beforeAll(async () => {
    await import("react-markdown");
  });

  it("blocks the portal until the patient checks the box and accepts", async () => {
    mocks.status.mockResolvedValue({ accepted: false, ...current });
    mocks.accept.mockResolvedValue({ accepted: true, ...current });
    renderGate();
    expect(await screen.findByRole("heading", { name: "Termos de Uso" })).toBeTruthy();
    expect(mocks.status).toHaveBeenCalledWith("rpc", "eva_patient_terms_status");
    expect(screen.queryByText("Portal liberado")).toBeNull();
    expect(
      screen.getByText(
        /Termos de Uso e Condições de Contratação do Portal do Paciente MobiMedical/,
      ),
    ).toBeTruthy();
    const button = screen.getByRole("button", { name: "Aceitar e continuar" });
    expect((button as HTMLButtonElement).disabled).toBe(true);
    fireEvent.click(button);
    expect(mocks.accept).not.toHaveBeenCalled();
    fireEvent.click(
      screen.getByLabelText("Li e aceito os Termos de Uso e as condições de contratação"),
    );
    expect((button as HTMLButtonElement).disabled).toBe(false);
    fireEvent.click(button);
    expect(await screen.findByText("Portal liberado")).toBeTruthy();
    expect(mocks.accept).toHaveBeenCalledWith("/terms/accept", { ...current, accepted: true });
  });

  it("passes straight through when the current version was already accepted", async () => {
    mocks.status.mockResolvedValue({
      accepted: true,
      ...current,
      acceptedAt: "2026-10-16T12:00:00Z",
    });
    renderGate();
    expect(await screen.findByText("Portal liberado")).toBeTruthy();
    expect(
      screen.queryByLabelText("Li e aceito os Termos de Uso e as condições de contratação"),
    ).toBeNull();
  });

  it("asks again when the server moved to a new version", async () => {
    mocks.status.mockResolvedValue({ accepted: true, ...current });
    const { unmount } = renderGate();
    expect(await screen.findByText("Portal liberado")).toBeTruthy();
    unmount();
    // New version, not accepted yet: the server reports a different id and hash.
    mocks.status.mockResolvedValue({
      accepted: false,
      versionId: "portal-paciente-termos-v2",
      contentSha256: "c".repeat(64),
    });
    renderGate();
    expect(await screen.findByText(/Os Termos de Uso foram atualizados/)).toBeTruthy();
    expect(screen.queryByText("Portal liberado")).toBeNull();
    expect(screen.getByRole("button", { name: "Recarregar" })).toBeTruthy();
  });

  it("stops offering Recarregar forever when the server and the build disagree after a reload", async () => {
    window.sessionStorage.setItem("eva-patient-terms-reloaded", "1");
    mocks.status.mockResolvedValue({
      accepted: false,
      versionId: "portal-paciente-termos-v2",
      contentSha256: "c".repeat(64),
    });
    renderGate();
    expect(await screen.findByText(/Estamos atualizando o portal/)).toBeTruthy();
    expect(screen.queryByRole("button", { name: "Recarregar" })).toBeNull();
    expect(screen.getByRole("link", { name: "Falar no WhatsApp" })).toBeTruthy();
    // Once the versions match again the marker is cleared.
    mocks.status.mockResolvedValue({ accepted: true, ...current });
    fireEvent.click(screen.getByRole("button", { name: "Tentar de novo" }));
    expect(await screen.findByText("Portal liberado")).toBeTruthy();
    expect(window.sessionStorage.getItem("eva-patient-terms-reloaded")).toBeNull();
  });

  it("re-reads the status when the version changes during acceptance", async () => {
    mocks.status.mockResolvedValueOnce({ accepted: false, ...current }).mockResolvedValueOnce({
      accepted: false,
      versionId: "portal-paciente-termos-v2",
      contentSha256: "c".repeat(64),
    });
    mocks.accept.mockRejectedValue(new Error("terms_version_changed"));
    renderGate();
    fireEvent.click(
      await screen.findByLabelText("Li e aceito os Termos de Uso e as condições de contratação"),
    );
    fireEvent.click(screen.getByRole("button", { name: "Aceitar e continuar" }));
    expect(await screen.findByText(/Os Termos de Uso foram atualizados/)).toBeTruthy();
    expect(mocks.status).toHaveBeenCalledTimes(2);
    expect(screen.queryByText("Portal liberado")).toBeNull();
  });

  it("keeps the portal blocked and the session alive when acceptance is refused", async () => {
    mocks.status.mockResolvedValue({ accepted: false, ...current });
    mocks.accept.mockRejectedValue(new Error("operation_denied"));
    renderGate();
    fireEvent.click(
      await screen.findByLabelText("Li e aceito os Termos de Uso e as condições de contratação"),
    );
    fireEvent.click(screen.getByRole("button", { name: "Aceitar e continuar" }));
    expect(
      await screen.findByText("Não foi possível registrar seu aceite. Tente novamente."),
    ).toBeTruthy();
    expect(screen.queryByText("Portal liberado")).toBeNull();
    expect(mocks.signOut).not.toHaveBeenCalled();
    expect(mocks.refresh).not.toHaveBeenCalled();
  });

  it("stays blocked with a retry when the status cannot be loaded", async () => {
    mocks.status.mockRejectedValueOnce(new Error("patient_operation_failed"));
    mocks.status.mockResolvedValueOnce({ accepted: true, ...current });
    renderGate();
    fireEvent.click(await screen.findByRole("button", { name: "Tentar novamente" }));
    await waitFor(() => expect(screen.getByText("Portal liberado")).toBeTruthy());
  });
});
