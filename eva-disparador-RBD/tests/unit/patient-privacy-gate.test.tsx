import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { afterEach, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";
import { PatientPrivacyGate } from "@/components/patient/PatientPrivacyPolicy";
import { PATIENT_PRIVACY_POLICY } from "@/lib/patient-privacy-policy";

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
  versionId: PATIENT_PRIVACY_POLICY.versionId,
  contentSha256: PATIENT_PRIVACY_POLICY.contentSha256,
};

function renderGate() {
  return render(
    <PatientPrivacyGate>
      <p>Portal liberado</p>
    </PatientPrivacyGate>,
  );
}

beforeEach(() => {
  mocks.status.mockReset();
  mocks.accept.mockReset();
  mocks.refresh.mockClear();
  mocks.userId = "patient-1";
});
afterEach(() => cleanup());

describe("PatientPrivacyGate", () => {
  // The legal text renders through a lazily loaded react-markdown; load it once
  // up front so the first render does not race the module transform.
  beforeAll(async () => {
    await import("react-markdown");
  });

  it("blocks the portal until the patient checks the box and accepts", async () => {
    mocks.status.mockResolvedValue({ accepted: false, ...current });
    mocks.accept.mockResolvedValue({ accepted: true, ...current });
    renderGate();
    expect(await screen.findByRole("heading", { name: "Antes de continuar" })).toBeTruthy();
    expect(mocks.status).toHaveBeenCalledWith("rpc", "eva_patient_privacy_policy_status");
    expect(screen.queryByText("Portal liberado")).toBeNull();
    expect(
      screen.getByText(/Política de Privacidade do Portal do Paciente MobiMedical/),
    ).toBeTruthy();
    const button = screen.getByRole("button", { name: "Aceitar e continuar" });
    expect((button as HTMLButtonElement).disabled).toBe(true);
    fireEvent.click(button);
    expect(mocks.accept).not.toHaveBeenCalled();
    fireEvent.click(screen.getByLabelText("Li e aceito a Política de Privacidade"));
    expect((button as HTMLButtonElement).disabled).toBe(false);
    fireEvent.click(button);
    expect(await screen.findByText("Portal liberado")).toBeTruthy();
    expect(mocks.accept).toHaveBeenCalledWith("/privacy/accept", { ...current, accepted: true });
  });

  it("passes straight through when the current version was already accepted", async () => {
    mocks.status.mockResolvedValue({
      accepted: true,
      ...current,
      acceptedAt: "2026-10-16T12:00:00Z",
    });
    renderGate();
    expect(await screen.findByText("Portal liberado")).toBeTruthy();
    expect(screen.queryByLabelText("Li e aceito a Política de Privacidade")).toBeNull();
  });

  it("asks again when the server moved to a new version", async () => {
    mocks.status.mockResolvedValue({ accepted: true, ...current });
    const { unmount } = renderGate();
    expect(await screen.findByText("Portal liberado")).toBeTruthy();
    unmount();
    // New version, not accepted yet: the server reports a different id and hash.
    mocks.status.mockResolvedValue({
      accepted: false,
      versionId: "portal-paciente-privacidade-v2",
      contentSha256: "c".repeat(64),
    });
    renderGate();
    expect(await screen.findByText(/A Política de Privacidade foi atualizada/)).toBeTruthy();
    expect(screen.queryByText("Portal liberado")).toBeNull();
    expect(screen.getByRole("button", { name: "Recarregar" })).toBeTruthy();
  });

  it("re-reads the status when the version changes during acceptance", async () => {
    mocks.status.mockResolvedValueOnce({ accepted: false, ...current }).mockResolvedValueOnce({
      accepted: false,
      versionId: "portal-paciente-privacidade-v2",
      contentSha256: "c".repeat(64),
    });
    mocks.accept.mockRejectedValue(new Error("policy_version_changed"));
    renderGate();
    fireEvent.click(await screen.findByLabelText("Li e aceito a Política de Privacidade"));
    fireEvent.click(screen.getByRole("button", { name: "Aceitar e continuar" }));
    expect(await screen.findByText(/A Política de Privacidade foi atualizada/)).toBeTruthy();
    expect(mocks.status).toHaveBeenCalledTimes(2);
    expect(screen.queryByText("Portal liberado")).toBeNull();
  });

  it("keeps the portal blocked and the session alive when acceptance is refused", async () => {
    mocks.status.mockResolvedValue({ accepted: false, ...current });
    mocks.accept.mockRejectedValue(new Error("operation_denied"));
    renderGate();
    fireEvent.click(await screen.findByLabelText("Li e aceito a Política de Privacidade"));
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
