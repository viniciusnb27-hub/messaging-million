import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { MemoryRouter, Route, Routes, useLocation } from "react-router-dom";
import PatientLimitedFirstAccess from "@/components/patient/PatientLimitedFirstAccess";

const mocks = vi.hoisted(() => ({ patientAuthRequest: vi.fn() }));

vi.mock("@/lib/patient-auth-client", () => ({ patientAuthRequest: mocks.patientAuthRequest }));

const challenge = `12345678-1234-1234-1234-1234567890ab.${"A".repeat(43)}`;
const onboarding = {
  state: "onboarding",
  limited: true,
  pinConfigured: false,
  unlocked: true,
  expiresAt: "2026-10-06T12:00:00.000Z",
};
const unlocked = {
  ...onboarding,
  pinConfigured: true,
  firstName: "Maria",
};

function LocationValue() {
  const location = useLocation();
  return <output data-testid="location-search">{location.search}</output>;
}

function renderEntry(path = `/entrada-clinica?challenge=${challenge}`) {
  return render(
    <MemoryRouter initialEntries={[path]}>
      <LocationValue />
      <Routes>
        <Route path="/entrada-clinica" element={<PatientLimitedFirstAccess />} />
        <Route path="/cliente/saude" element={<div>PHI portal must not mount</div>} />
        <Route path="*" element={<div>unexpected route</div>} />
      </Routes>
    </MemoryRouter>,
  );
}

async function waitForIdentityForm() {
  expect(await screen.findByLabelText("CPF")).toBeInTheDocument();
}

async function redeemValidCpf() {
  await waitForIdentityForm();
  fireEvent.change(screen.getByLabelText("CPF"), { target: { value: "529.982.247-25" } });
  fireEvent.click(screen.getByRole("button", { name: "Continuar" }));
  await screen.findByLabelText("Nome completo");
}

afterEach(() => cleanup());

describe("limited first access for someone who already has a portal account", () => {
  beforeEach(() => {
    mocks.patientAuthRequest.mockReset().mockImplementation(async (path: string) => {
      if (path === "/first-access/session") return { state: "unavailable" };
      if (path === "/first-access/redeem") return { ...onboarding, hasAccount: true };
      throw new Error(`Unexpected patient auth path: ${path}`);
    });
  });

  it("shows 'Entrar' (login) and never offers the sign-up or the free consultation again", async () => {
    renderEntry();
    await waitForIdentityForm();
    fireEvent.change(screen.getByLabelText("CPF"), { target: { value: "529.982.247-25" } });
    fireEvent.click(screen.getByRole("button", { name: "Continuar" }));
    const enter = await screen.findByRole("link", { name: "Entrar no Portal do paciente" });
    expect(enter.getAttribute("href")).toBe("/login");
    expect(screen.queryByLabelText("Nome completo")).toBeNull();
    expect(screen.queryByText(/Criar minha conta/)).toBeNull();
    expect(screen.queryByText(/cadastro inicial/i)).toBeNull();
  });
});

describe("limited first access from a WhatsApp handoff", () => {
  beforeEach(() => {
    mocks.patientAuthRequest.mockReset().mockImplementation(async (path: string) => {
      if (path === "/first-access/session") return { state: "unavailable" };
      if (path === "/first-access/redeem") return onboarding;
      if (path === "/first-access/pin") return unlocked;
      if (path === "/first-access/unlock") return unlocked;
      if (path === "/first-access/logout") return { state: "unavailable" };
      throw new Error(`Unexpected patient auth path: ${path}`);
    });
  });

  it("redeems a signed challenge with a checksum-valid CPF, strips the URL token, and creates only a limited PIN access", async () => {
    renderEntry();
    await waitForIdentityForm();

    fireEvent.change(screen.getByLabelText("CPF"), { target: { value: "52998224724" } });
    fireEvent.click(screen.getByRole("button", { name: "Continuar" }));
    expect(await screen.findByRole("alert")).toHaveTextContent("CPF válido com 11 dígitos");
    expect(mocks.patientAuthRequest).toHaveBeenCalledTimes(1);

    await redeemValidCpf();
    expect(mocks.patientAuthRequest).toHaveBeenCalledWith("/first-access/redeem", {
      challenge,
      cpf: "52998224725",
    });
    await waitFor(() => expect(screen.getByTestId("location-search")).toHaveTextContent(/^$/));

    fireEvent.change(screen.getByLabelText("Nome completo"), {
      target: { value: "Maria da Silva" },
    });
    fireEvent.change(screen.getByLabelText("PIN de 4 números"), { target: { value: "00a42" } });
    fireEvent.change(screen.getByLabelText("Repita o PIN"), { target: { value: "0042" } });
    expect(screen.getByLabelText("PIN de 4 números")).toHaveValue("0042");
    fireEvent.click(screen.getByLabelText("Autorizo o cadastro inicial"));
    fireEvent.click(screen.getByRole("button", { name: "Confirmar cadastro inicial" }));

    await waitFor(() =>
      expect(mocks.patientAuthRequest).toHaveBeenCalledWith("/first-access/pin", {
        fullName: "Maria da Silva",
        pin: "0042",
        confirmation: "0042",
        consentAccepted: true,
      }),
    );
    expect(await screen.findByText(/Cadastro inicial de Maria concluído/)).toBeInTheDocument();
    // The limited access is not a dead end: the next step is the full account with the plan.
    expect(
      screen.getByRole("link", { name: "Criar minha conta e escolher o plano" }),
    ).toHaveAttribute("href", "/login?cadastro=1");
    expect(JSON.parse(window.sessionStorage.getItem("eva-patient-signup-prefill") ?? "{}")).toEqual(
      {
        cpf: "52998224725",
        fullName: "Maria da Silva",
      },
    );
    expect(screen.queryByText("PHI portal must not mount")).not.toBeInTheDocument();
    expect(mocks.patientAuthRequest.mock.calls.map(([path]) => path)).toEqual([
      "/first-access/session",
      "/first-access/redeem",
      "/first-access/pin",
    ]);
  });

  it("does not redeem when PIN confirmation, name, or consent is invalid", async () => {
    renderEntry();
    await redeemValidCpf();

    fireEvent.change(screen.getByLabelText("Nome completo"), {
      target: { value: "Maria da Silva" },
    });
    fireEvent.change(screen.getByLabelText("PIN de 4 números"), { target: { value: "0583" } });
    fireEvent.change(screen.getByLabelText("Repita o PIN"), { target: { value: "0584" } });
    fireEvent.click(screen.getByRole("button", { name: "Confirmar cadastro inicial" }));
    expect(await screen.findByRole("alert")).toHaveTextContent("mesmo PIN de quatro números");
    expect(mocks.patientAuthRequest).not.toHaveBeenCalledWith(
      "/first-access/pin",
      expect.anything(),
    );

    fireEvent.change(screen.getByLabelText("Nome completo"), { target: { value: "A" } });
    fireEvent.change(screen.getByLabelText("Repita o PIN"), { target: { value: "0583" } });
    fireEvent.click(screen.getByRole("button", { name: "Confirmar cadastro inicial" }));
    expect(await screen.findByRole("alert")).toHaveTextContent("Informe seu nome completo");
    expect(mocks.patientAuthRequest).not.toHaveBeenCalledWith(
      "/first-access/pin",
      expect.anything(),
    );

    fireEvent.change(screen.getByLabelText("Nome completo"), {
      target: { value: "Maria da Silva" },
    });
    fireEvent.change(screen.getByLabelText("Repita o PIN"), { target: { value: "0583" } });
    fireEvent.click(screen.getByRole("button", { name: "Confirmar cadastro inicial" }));
    expect(await screen.findByRole("alert")).toHaveTextContent("Confirme a autorização");
    expect(mocks.patientAuthRequest).not.toHaveBeenCalledWith(
      "/first-access/pin",
      expect.anything(),
    );

    fireEvent.click(screen.getByLabelText("Autorizo o cadastro inicial"));
    fireEvent.click(screen.getByRole("button", { name: "Confirmar cadastro inicial" }));
    await waitFor(() =>
      expect(mocks.patientAuthRequest).toHaveBeenCalledWith(
        "/first-access/pin",
        expect.objectContaining({ fullName: "Maria da Silva", pin: "0583", confirmation: "0583" }),
      ),
    );
  });

  it("recovers an existing limited session after refresh and unlocks it with its scoped PIN", async () => {
    mocks.patientAuthRequest.mockResolvedValueOnce({
      ...unlocked,
      unlocked: false,
    });
    renderEntry("/entrada-clinica");

    expect(await screen.findByLabelText("PIN de 4 números")).toBeInTheDocument();
    fireEvent.change(screen.getByLabelText("PIN de 4 números"), { target: { value: "2468" } });
    fireEvent.click(screen.getByRole("button", { name: "Desbloquear acesso inicial" }));

    await waitFor(() =>
      expect(mocks.patientAuthRequest).toHaveBeenCalledWith("/first-access/unlock", {
        pin: "2468",
      }),
    );
    expect(await screen.findByText(/Cadastro inicial de Maria concluído/)).toBeInTheDocument();
    expect(screen.queryByText("PHI portal must not mount")).not.toBeInTheDocument();
    expect(mocks.patientAuthRequest).not.toHaveBeenCalledWith("/otp/request", expect.anything());
    expect(mocks.patientAuthRequest).not.toHaveBeenCalledWith("/otp/verify", expect.anything());
  });

  it("shows a new-link message for missing or malformed WhatsApp challenges without sending OTP", async () => {
    renderEntry("/entrada-clinica?challenge=bad-token");

    expect(await screen.findByRole("alert")).toHaveTextContent(/novo link pelo WhatsApp/);
    expect(
      screen.getByRole("link", { name: "Criar minha conta e escolher o plano" }),
    ).toHaveAttribute("href", "/login?cadastro=1");
    expect(screen.queryByLabelText("CPF")).not.toBeInTheDocument();
    expect(mocks.patientAuthRequest).toHaveBeenCalledTimes(1);
    expect(mocks.patientAuthRequest).toHaveBeenCalledWith("/first-access/session");
    expect(mocks.patientAuthRequest.mock.calls.map(([path]) => path)).not.toContain("/otp/request");
    expect(mocks.patientAuthRequest.mock.calls.map(([path]) => path)).not.toContain("/otp/verify");
  });

  it("keeps backend failures generic and never redirects to the full patient portal", async () => {
    mocks.patientAuthRequest.mockImplementation(async (path: string) => {
      if (path === "/first-access/session") return { state: "unavailable" };
      if (path === "/first-access/redeem") throw new Error("challenge_patient_exists_or_not");
      throw new Error(`Unexpected patient auth path: ${path}`);
    });
    renderEntry();
    await waitForIdentityForm();
    fireEvent.change(screen.getByLabelText("CPF"), { target: { value: "52998224725" } });
    fireEvent.click(screen.getByRole("button", { name: "Continuar" }));

    expect(await screen.findByRole("alert")).toHaveTextContent(/Peça um novo link pelo WhatsApp/);
    expect(screen.queryByText("PHI portal must not mount")).not.toBeInTheDocument();
    expect(mocks.patientAuthRequest.mock.calls.map(([path]) => path)).not.toContain("/otp/request");
    expect(mocks.patientAuthRequest.mock.calls.map(([path]) => path)).not.toContain("/otp/verify");
  });

  it("clears the limited capability on explicit exit", async () => {
    mocks.patientAuthRequest.mockResolvedValueOnce(unlocked);
    renderEntry("/entrada-clinica");
    expect(
      await screen.findByRole("button", { name: "Encerrar acesso inicial" }),
    ).toBeInTheDocument();
    fireEvent.click(screen.getByRole("button", { name: "Encerrar acesso inicial" }));

    await waitFor(() =>
      expect(mocks.patientAuthRequest).toHaveBeenCalledWith("/first-access/logout", {}),
    );
    expect(await screen.findByRole("alert")).toHaveTextContent(/novo link pelo WhatsApp/);
    expect(screen.queryByText(/Cadastro inicial de Maria concluído/)).not.toBeInTheDocument();
  });
});
