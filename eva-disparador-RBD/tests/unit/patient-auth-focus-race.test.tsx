import { act, cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { MemoryRouter } from "react-router-dom";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { PatientNativeLogin } from "@/components/patient/PatientNativeAuth";
import { PatientAuthProvider, usePatientAuth, type PatientSession } from "@/hooks/usePatientAuth";
import { invalidatePatientRequests, patientAuthRequest } from "@/lib/patient-auth-client";
import { fillSignupWizard, sendFromReview } from "./patient-signup-steps";

vi.mock("@/hooks/useAuth", () => ({ useAuth: () => ({ user: null }) }));

const anonymous: PatientSession = { enabled: true, state: "anonymous" };
const authenticated: PatientSession = {
  enabled: true,
  state: "authenticated",
  pinConfigured: false,
  user: {
    id: "synthetic-user",
    fullName: "Synthetic Patient",
    user_metadata: { full_name: "Synthetic Patient" },
  },
};
type PendingRequest = {
  signal: AbortSignal;
  body: Record<string, unknown>;
  complete: (value: unknown) => void;
};
let session: PatientSession;
let pendingPath: string;
let pendingRequest: PendingRequest | undefined;
let sessionReads: number;
let auth: ReturnType<typeof usePatientAuth>;
let sessionFailure: boolean;
let delaySession: boolean;
let completeSession: ((value: PatientSession) => void) | undefined;
let broadcast: { onmessage: ((event: { data: string }) => void) | null } | undefined;
let queryClient: QueryClient;
let registrationChallenge: string;
let registrationFailure: boolean;
let cooldownTick: (() => void) | undefined;

async function expireResendCooldown() {
  await waitFor(() => expect(cooldownTick).toBeTypeOf("function"));
  vi.spyOn(Date, "now").mockReturnValue(Date.now() + 61_000);
  act(() => cooldownTick!());
}

function AuthProbe() {
  auth = usePatientAuth();
  return <output data-testid="session-state">{auth?.session.state}</output>;
}

async function renderLogin() {
  render(
    <QueryClientProvider client={queryClient}>
      <MemoryRouter>
        <PatientAuthProvider legacy={<p>Legacy</p>}>
          <AuthProbe />
          <PatientNativeLogin />
        </PatientAuthProvider>
      </MemoryRouter>
    </QueryClientProvider>,
  );
  await screen.findByRole("heading", { name: "Bem-vindo ao Portal do paciente" });
  expect(screen.getByRole("button", { name: "Já sou cliente" })).toBeInTheDocument();
  expect(screen.getByRole("button", { name: "Quero ser cliente" })).toBeInTheDocument();
  fireEvent.click(screen.getByRole("button", { name: "Já sou cliente" }));
  await screen.findByRole("heading", { name: "Entre com CPF e PIN" });
}

async function startRegistration() {
  fireEvent.click(screen.getByRole("button", { name: "Voltar ao início" }));
  fireEvent.click(screen.getByRole("button", { name: "Quero ser cliente" }));
  await fillSignupWizard({ name: "Synthetic Patient", cpf: "52998224725", phone: "41999998888" });
}

async function startOtpLogin() {
  fireEvent.click(
    screen.getByRole("button", { name: "Receber código no WhatsApp e criar novo PIN" }),
  );
  fireEvent.change(screen.getByLabelText("CPF"), {
    target: { value: "52998224725" },
  });
  fireEvent.click(screen.getByRole("button", { name: "Receber código no WhatsApp" }));
  await screen.findByLabelText("Código de 6 dígitos");
}

describe("native patient focus refresh while an anonymous auth request is pending", () => {
  beforeEach(() => {
    session = anonymous;
    pendingPath = "";
    pendingRequest = undefined;
    sessionReads = 0;
    registrationChallenge = "synthetic.token";
    registrationFailure = false;
    cooldownTick = undefined;
    const setInterval = window.setInterval.bind(window);
    vi.spyOn(window, "setInterval").mockImplementation((handler, timeout, ...args) => {
      if (timeout !== 1000) return setInterval(handler, timeout, ...args);
      cooldownTick = () => {
        if (typeof handler === "function") handler();
      };
      return 2147483647;
    });
    auth = null;
    sessionFailure = false;
    delaySession = false;
    completeSession = undefined;
    broadcast = undefined;
    queryClient = new QueryClient({ defaultOptions: { queries: { retry: false } } });
    const mockChannel = {
      onmessage: null as ((event: { data: string }) => void) | null,
      postMessage: vi.fn(),
      close: vi.fn(),
    };
    broadcast = mockChannel;
    vi.stubGlobal(
      "BroadcastChannel",
      class {
        constructor() {
          return mockChannel;
        }
      },
    );
    vi.stubGlobal(
      "fetch",
      vi.fn(async (input: string, init: RequestInit) => {
        const path = input.replace("/api/patient-auth", "");
        if (path === "/session") {
          sessionReads += 1;
          if (sessionFailure) throw new Error("Synthetic unavailable session");
          if (delaySession)
            return new Promise<Response>((resolve) => {
              // Deliberately ignore abort to prove late successful responses cannot restore access.
              completeSession = (value) => resolve(Response.json(value));
            });
          return Response.json(session);
        }
        if (path === pendingPath) {
          return new Promise<Response>((resolve, reject) => {
            const signal = init.signal as AbortSignal;
            signal.addEventListener(
              "abort",
              () => reject(new DOMException("Synthetic request aborted", "AbortError")),
              { once: true },
            );
            pendingRequest = {
              signal,
              body: JSON.parse(String(init.body)),
              complete: (value) => resolve(Response.json(value)),
            };
          });
        }
        if (path === "/registration/start") {
          if (registrationFailure) throw new Error("Synthetic registration unavailable");
          return Response.json({ challenge: registrationChallenge }, { status: 202 });
        }
        if (path === "/otp/request") return Response.json({ accepted: true });
        if (path === "/lock" || path === "/logout") return Response.json({ ok: true });
        throw new Error(`Unexpected synthetic endpoint: ${path}`);
      }),
    );
  });

  afterEach(() => {
    cleanup();
    invalidatePatientRequests();
    vi.restoreAllMocks();
    vi.unstubAllGlobals();
  });

  it.each(["/registration/start", "/registration/complete", "/otp/verify"])(
    "preserves %s when focus confirms the same anonymous session",
    async (path) => {
      pendingPath = path;
      await renderLogin();
      if (path === "/otp/verify") {
        await startOtpLogin();
        fireEvent.change(screen.getByLabelText("Código de 6 dígitos"), {
          target: { value: "123456" },
        });
        fireEvent.click(screen.getByRole("button", { name: "Confirmar código" }));
      } else {
        await startRegistration();
        if (path === "/registration/complete") {
          fireEvent.change(await screen.findByLabelText("Código de 6 dígitos"), {
            target: { value: "123456" },
          });
          fireEvent.click(screen.getByRole("button", { name: "Criar meu acesso" }));
        }
      }
      await waitFor(() => expect(pendingRequest).toBeDefined());
      const request = pendingRequest!;
      expect(request.signal.aborted).toBe(false);
      const readsBeforeFocus = sessionReads;
      await act(async () => {
        window.dispatchEvent(new Event("focus"));
      });
      expect(sessionReads).toBe(readsBeforeFocus + 1);
      expect(request.signal.aborted).toBe(false);
      if (path === "/otp/verify")
        expect(request.body).toMatchObject({ code: "123456", cpf: "52998224725" });
      if (path === "/registration/complete") expect(request.body).not.toHaveProperty("password");
      await act(async () => {
        if (path === "/otp/verify") session = authenticated;
        request.complete(
          path === "/registration/start"
            ? { challenge: "synthetic.token" }
            : path === "/registration/complete"
              ? { ...authenticated, completed: true }
              : authenticated,
        );
      });
      if (path === "/registration/start")
        expect(await screen.findByLabelText("Código de 6 dígitos")).toBeInTheDocument();
      else
        expect(
          await screen.findByRole("heading", {
            name:
              path === "/otp/verify"
                ? /Acesso confirmado|Identidade confirmada/
                : "Crie seu PIN de acesso",
          }),
        ).toBeInTheDocument();
      expect(screen.queryByRole("alert")).not.toBeInTheDocument();
    },
  );

  it("preserves a registration resend when focus confirms the same anonymous session", async () => {
    await renderLogin();
    await startRegistration();
    await screen.findByLabelText("Código de 6 dígitos");
    const resend = screen.getByRole("button", { name: /Reenviar/ });
    await waitFor(() => expect(resend).toBeDisabled());
    await expireResendCooldown();
    expect(resend).toBeEnabled();
    pendingPath = "/registration/start";
    fireEvent.click(resend);
    await waitFor(() => expect(pendingRequest).toBeDefined());
    const request = pendingRequest!;
    expect(request.body).toMatchObject({ challenge: "synthetic.token", resend: true });
    await act(async () => {
      window.dispatchEvent(new Event("focus"));
    });
    expect(request.signal.aborted).toBe(false);
    await act(async () => request.complete({ challenge: "synthetic.token" }));
    expect(screen.queryByRole("alert")).not.toBeInTheDocument();
    await waitFor(() => expect(screen.getByRole("button", { name: /Reenviar/ })).toBeDisabled());
  });

  it.each(["202 decoy", "network failure"])(
    "offers an explicit neutral restart after resend %s without sending automatically",
    async (failure) => {
      await renderLogin();
      await startRegistration();
      fireEvent.change(await screen.findByLabelText("Código de 6 dígitos"), {
        target: { value: "123456" },
      });
      const resend = screen.getByRole("button", { name: /Reenviar/ });
      await expireResendCooldown();
      expect(resend).toBeEnabled();
      registrationChallenge = "synthetic.decoy";
      registrationFailure = failure === "network failure";
      fireEvent.click(resend);
      expect(await screen.findByRole("alert")).toHaveTextContent(
        "Não foi possível confirmar o reenvio",
      );
      expect(screen.getByRole("alert")).not.toHaveTextContent(/expir|exist|bloquead/i);
      const requests = () =>
        vi
          .mocked(fetch)
          .mock.calls.filter(([url]) => url === "/api/patient-auth/registration/start");
      expect(requests()).toHaveLength(2);
      expect(JSON.parse(String(requests()[1][1]?.body))).toMatchObject({
        challenge: "synthetic.token",
        resend: true,
      });
      fireEvent.click(screen.getByRole("button", { name: "Voltar e solicitar um novo código" }));
      expect(requests()).toHaveLength(2);
      // Back on the review, with every answer kept.
      expect(screen.getByText("Synthetic Patient")).toBeInTheDocument();
      expect(screen.getByText("529.982.247-25")).toBeInTheDocument();
      expect(screen.getByText("(41) 99999-8888")).toBeInTheDocument();
      expect(screen.getByRole("checkbox")).toBeChecked();
      expect(screen.queryByRole("alert")).not.toBeInTheDocument();
      registrationChallenge = "synthetic.fresh";
      registrationFailure = false;
      await sendFromReview();
      expect(await screen.findByLabelText("Código de 6 dígitos")).toHaveValue("");
      expect(requests()).toHaveLength(3);
      const freshBody = JSON.parse(String(requests()[2][1]?.body));
      expect(freshBody).not.toHaveProperty("resend");
      expect(freshBody).not.toHaveProperty("challenge");
      expect(freshBody).toMatchObject({ consentAccepted: true, cpf: "52998224725" });
      await waitFor(() => expect(screen.getByRole("button", { name: /Reenviar/ })).toBeDisabled());
      pendingPath = "/registration/complete";
      fireEvent.change(screen.getByLabelText("Código de 6 dígitos"), {
        target: { value: "654321" },
      });
      fireEvent.click(screen.getByRole("button", { name: "Criar meu acesso" }));
      await waitFor(() => expect(pendingRequest).toBeDefined());
      expect(pendingRequest!.body).toMatchObject({
        challenge: "synthetic.fresh",
        otp: "654321",
      });
      await act(async () => pendingRequest!.complete({ ...authenticated, completed: true }));
      expect(
        await screen.findByRole("heading", { name: "Crie seu PIN de acesso" }),
      ).toBeInTheDocument();
    },
  );

  it.each(["anonymous", "locked"] as const)(
    "still cancels protected requests when an authenticated session becomes %s",
    async (nextState) => {
      await renderLogin();
      act(() => auth!.accept(authenticated));
      queryClient.setQueryData(["synthetic-private-data"], { sensitive: true });
      pendingPath = "/protected-test";
      const request = patientAuthRequest(pendingPath, {}).catch(() => "cancelled");
      await waitFor(() => expect(pendingRequest).toBeDefined());
      session = { enabled: true, state: nextState };
      await act(async () => window.dispatchEvent(new Event("focus")));
      expect(pendingRequest!.signal.aborted).toBe(true);
      expect(await request).toBe("cancelled");
      expect(screen.getByTestId("session-state")).toHaveTextContent(nextState);
      expect(queryClient.getQueryData(["synthetic-private-data"])).toBeUndefined();
    },
  );

  it("warns one minute before the automatic lock", async () => {
    await renderLogin();
    act(() =>
      auth!.accept({
        ...authenticated,
        unlockedUntil: new Date(Date.now() + 60_400).toISOString(),
      }),
    );
    expect(screen.queryByText(/será bloqueado em 1 minuto/)).toBeNull();
    expect(
      await screen.findByText(/será bloqueado em 1 minuto/, {}, { timeout: 2000 }),
    ).toBeInTheDocument();
    expect(screen.getByTestId("session-state")).toHaveTextContent("authenticated");
  });

  it("keeps an authenticated session and its requests when /session has no connection", async () => {
    await renderLogin();
    act(() => auth!.accept(authenticated));
    queryClient.setQueryData(["synthetic-private-data"], { sensitive: true });
    pendingPath = "/protected-test";
    void patientAuthRequest(pendingPath, {}).catch(() => "cancelled");
    await waitFor(() => expect(pendingRequest).toBeDefined());
    sessionFailure = true;
    await act(async () => window.dispatchEvent(new Event("focus")));
    expect(pendingRequest!.signal.aborted).toBe(false);
    expect(screen.getByTestId("session-state")).toHaveTextContent("authenticated");
    expect(queryClient.getQueryData(["synthetic-private-data"])).toEqual({ sensitive: true });
    expect(await screen.findByText(/Sem conexão com o portal agora/)).toBeInTheDocument();
  });

  it.each(["lock", "logout", "broadcast-lock", "broadcast-logout", "expiry"])(
    "still cancels pending requests on explicit %s",
    async (action) => {
      await renderLogin();
      pendingPath = "/registration/complete";
      const request = patientAuthRequest(pendingPath, {}).catch(() => "cancelled");
      await waitFor(() => expect(pendingRequest).toBeDefined());
      await act(async () => {
        if (action === "lock") await auth!.lock();
        else if (action === "logout") await auth!.signOut();
        else if (action === "expiry")
          window.dispatchEvent(new Event("eva-patient-session-expired"));
        else broadcast!.onmessage!({ data: action === "broadcast-lock" ? "locked" : "logout" });
      });
      expect(pendingRequest!.signal.aborted).toBe(true);
      expect(await request).toBe("cancelled");
      expect(screen.getByTestId("session-state")).toHaveTextContent(
        action.includes("logout") ? "anonymous" : "locked",
      );
    },
  );

  it.each(["lock", "logout", "broadcast-lock", "broadcast-logout", "expiry"])(
    "does not restore an old successful refresh after %s",
    async (action) => {
      await renderLogin();
      act(() => auth!.accept(authenticated));
      delaySession = true;
      const refresh = auth!.refresh();
      await waitFor(() => expect(completeSession).toBeDefined());
      await act(async () => {
        if (action === "lock") await auth!.lock();
        else if (action === "logout") await auth!.signOut();
        else if (action === "expiry")
          window.dispatchEvent(new Event("eva-patient-session-expired"));
        else broadcast!.onmessage!({ data: action === "broadcast-lock" ? "locked" : "logout" });
        completeSession!(authenticated);
        await refresh;
      });
      expect(screen.getByTestId("session-state")).toHaveTextContent(
        action.includes("logout") ? "anonymous" : "locked",
      );
    },
  );
});
