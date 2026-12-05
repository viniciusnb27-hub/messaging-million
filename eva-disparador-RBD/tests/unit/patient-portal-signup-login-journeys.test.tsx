/**
 * Patient portal sign-up and login, end to end inside one process: the real
 * screens (PatientNativeLogin, the sign-up wizard (PatientSignupWizard) and
 * the PIN form), the real patient-auth client and the real patient BFF
 * (createPatientAuthResponse, cookies included). Only Supabase is replaced by
 * an in-memory fake that keeps the database, Auth and the two registration
 * Edges' contracts, and that "delivers" each WhatsApp code to an outbox the
 * test reads. No network, no provider, no real phone.
 *
 * Playwright (bun run test:e2e) cannot reach this flow: the BFF answers only
 * on the patient host over HTTPS with __Host- cookies.
 */
import { cleanup, fireEvent, render, screen, waitFor, within } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { MemoryRouter, Route, Routes } from "react-router-dom";
import { createPatientAuthResponse } from "@/lib/patient-auth-server";
import { patientAuthDigest } from "@/lib/patient-auth-crypto";
import { patientOtpClock } from "@/lib/patient-otp-timing";
import { PATIENT_PRIVACY_POLICY } from "@/lib/patient-privacy-policy";
import { PATIENT_TERMS_OF_USE } from "@/lib/patient-terms-of-use";
import {
  acceptLegalSteps,
  answerPhone,
  changeOnReview,
  chooseKind,
  createSignupPin,
  fillSignupWizard,
  sendFromReview,
  typeSignupCode,
} from "./patient-signup-steps";

const HOST = "app.mobimedical.com.br";
const ORIGIN = `https://${HOST}`;
const SUPABASE = "https://synthetic-project.supabase.co";
const ENV = {
  EVA_PATIENT_AUTH_ENABLED: "true",
  EVA_PATIENT_AUTH_ENCRYPTION_KEY: Buffer.alloc(32, 17).toString("base64"),
  EVA_PATIENT_AUTH_PEPPER: Buffer.alloc(32, 29).toString("base64url"),
  SUPABASE_URL: SUPABASE,
  SUPABASE_PUBLISHABLE_KEY: "synthetic-publishable-key",
  SUPABASE_SERVICE_ROLE_KEY: "synthetic-service-role-key",
} as NodeJS.ProcessEnv;
const CPF = "52998224725";
const OTHER_CPF = "11144477735";

// ---------------------------------------------------------------- the patient
// session the screens read (the real provider needs the whole app shell).
const store = vi.hoisted(() => {
  type Session = Record<string, unknown> & { enabled: boolean; state: string };
  let session: Session = { enabled: true, state: "anonymous" };
  const listeners = new Set<() => void>();
  return {
    get: () => session,
    set: (next: Session) => {
      session = next;
      listeners.forEach((listener) => listener());
    },
    subscribe: (listener: () => void) => {
      listeners.add(listener);
      return () => listeners.delete(listener);
    },
  };
});
vi.mock("@/hooks/usePatientAuth", async () => {
  const React = await import("react");
  const client = await import("@/lib/patient-auth-client");
  return {
    usePatientAuth: () => {
      const session = React.useSyncExternalStore(store.subscribe, store.get);
      return {
        session,
        accept: store.set,
        refresh: async () => store.set(await client.patientAuthRequest("/session")),
        lock: async () => store.set({ enabled: true, state: "locked" }),
        signOut: async () => {
          await client.patientAuthRequest("/logout", {});
          store.set({ enabled: true, state: "anonymous" });
        },
      };
    },
  };
});
const { PatientNativeLogin } = await import("@/components/patient/PatientNativeAuth");

// ------------------------------------------------------------ clock and fakes
let clockOffset = 0;
const realNow = Date.now.bind(Date);
const advance = (ms: number) => {
  clockOffset += ms;
};

type Account = {
  userId: string;
  cpf: string;
  phone: string; // 55 + DDD + 9 digits
  pinSecret: string | null;
  credentialVersion: number;
};
type Challenge = {
  userId: string;
  phone: string;
  browserHash: string;
  attempts: number;
  kind: "registration" | "login";
  cpf: string;
};

function createBackend() {
  const accounts: Account[] = [];
  const registrations = new Map<string, Challenge & { fullName: string; id: string }>();
  const logins = new Map<string, Challenge>();
  const otps = new Map<string, { code: string; at: number }>();
  const sessions = new Map<string, Record<string, unknown>>();
  const whatsapp: Array<{ phone: string; code: string; at: number }> = [];
  const edgeStarts: Array<Record<string, unknown>> = [];
  let codeCounter = 100_000;
  const phoneUser = new Map<string, string>();

  const json = (value: unknown, status = 200) =>
    new Response(JSON.stringify(value), {
      status,
      headers: { "content-type": "application/json" },
    });
  const digits = (value: unknown) => String(value ?? "").replace(/\D/g, "");
  const sendCode = (phone: string) => {
    codeCounter += 7919;
    const code = String(codeCounter).slice(-6);
    otps.set(phone, { code, at: Date.now() });
    whatsapp.push({ phone, code, at: Date.now() });
  };
  const token = (userId: string) => {
    const sessionId = crypto.randomUUID();
    const payload = Buffer.from(JSON.stringify({ session_id: sessionId, sub: userId })).toString(
      "base64url",
    );
    return {
      access_token: `header.${payload}.signature`,
      refresh_token: `refresh-${sessionId}`,
      expires_in: 3600,
      expires_at: Math.floor(Date.now() / 1000) + 3600,
      token_type: "bearer",
      user: { id: userId, phone: "", user_metadata: { full_name: "Paciente Sintético" } },
    };
  };
  const tokenUser = (authorization: string | null) => {
    const payload = (authorization ?? "").replace(/^Bearer /, "").split(".")[1] ?? "";
    try {
      return JSON.parse(Buffer.from(payload, "base64url").toString("utf8")).sub as string;
    } catch {
      return "";
    }
  };
  const accountByUser = (userId: unknown) => accounts.find((item) => item.userId === userId);
  const unlockedUntil = () => new Date(Date.now() + 15 * 60_000).toISOString();

  const command = (action: string, p: Record<string, unknown>): unknown => {
    switch (action) {
      case "registration_verify_reserve": {
        const reg = registrations.get(String(p.token_hash));
        if (!reg || reg.browserHash !== p.browser_hash || reg.attempts >= 5) return {};
        reg.attempts += 1;
        return { phone: `+${reg.phone}`, user_id: reg.userId, lease: crypto.randomUUID() };
      }
      case "request": {
        const account = accounts.find((item) => item.cpf === p.identifier);
        if (!account) return {};
        logins.set(String(p.token_hash), {
          userId: account.userId,
          phone: account.phone,
          browserHash: String(p.browser_hash),
          attempts: 0,
          kind: "login",
          cpf: account.cpf,
        });
        return { phone: `+${account.phone}` };
      }
      case "verify_reserve": {
        const login = logins.get(String(p.token_hash));
        if (!login || login.browserHash !== p.browser_hash || login.attempts >= 5) return {};
        login.attempts += 1;
        return { phone: `+${login.phone}`, user_id: login.userId, lease: crypto.randomUUID() };
      }
      case "verify_complete": {
        const account = accountByUser(p.user_id);
        if (!account || account.cpf !== p.cpf_digits) return {};
        logins.delete(String(p.token_hash));
        sessions.set(String(p.device_hash), {
          state: "authenticated",
          user_id: account.userId,
          native_session_id: p.native_session_id,
          ciphertext: p.ciphertext,
          pin_configured: account.pinSecret !== null,
          unlocked_until: unlockedUntil(),
        });
        return {
          completed: true,
          pin_configured: account.pinSecret !== null,
          unlocked_until: unlockedUntil(),
        };
      }
      case "session":
        return sessions.get(String(p.token_hash)) ?? {};
      case "pin_login": {
        const account = accounts.find((item) => item.cpf === p.identifier);
        if (!account || account.pinSecret === null || account.pinSecret !== p.pin_secret) return {};
        return {
          mode: "session",
          user_id: account.userId,
          login_id: crypto.randomUUID(),
          lease: crypto.randomUUID(),
          phone: `+${account.phone}`,
          credential_version: account.credentialVersion,
        };
      }
      case "pin_login_complete": {
        const account = accounts.find((item) => item.credentialVersion === p.credential_version);
        if (!account) return {};
        sessions.set(String(p.device_hash), {
          state: "authenticated",
          user_id: account.userId,
          native_session_id: p.native_session_id,
          ciphertext: p.ciphertext,
          pin_configured: true,
          unlocked_until: unlockedUntil(),
        });
        return { completed: true, unlocked_until: unlockedUntil() };
      }
      case "account_pin_prepare": {
        const stored = sessions.get(String(p.token_hash));
        const account = accountByUser(stored?.user_id);
        if (!account) return {};
        return {
          lease: crypto.randomUUID(),
          user_id: account.userId,
          phone: `+${account.phone}`,
          credential_version: account.credentialVersion + 1,
        };
      }
      case "account_pin_set": {
        const stored = sessions.get(String(p.token_hash));
        const account = accountByUser(stored?.user_id);
        if (!account || !stored) return {};
        account.pinSecret = String(p.pin_secret);
        account.credentialVersion = Number(p.credential_version);
        Object.assign(stored, {
          ciphertext: p.ciphertext,
          native_session_id: p.native_session_id,
          pin_configured: true,
        });
        return { completed: true };
      }
      case "logout":
        sessions.delete(String(p.token_hash));
        return {};
      default:
        return {};
    }
  };

  // The registration Edges, as the BFF sees them (service credential only).
  const edgeStart = (body: Record<string, unknown>) => {
    edgeStarts.push(body);
    const phone = digits(body.phone);
    const decoy = { challenge: `${crypto.randomUUID()}.${"d".repeat(43)}` };
    // The phone or the CPF already has an account: neutral 202 for the
    // browser, a private flag for the BFF (it sends the login code).
    if (accounts.some((item) => item.cpf === body.cpf || item.phone === phone))
      return json({ ...decoy, existingAccount: true }, 202);
    const tokenHash = String(body.registrationTokenHash);
    const existing = registrations.get(tokenHash);
    if (existing) {
      // A reservation is bound to its data: other data is refused in silence.
      if (existing.phone !== phone || existing.cpf !== body.cpf) return json(decoy, 202);
      if (body.resend === true) sendCode(phone);
      return json({ challenge: existing.id }, 202);
    }
    if (body.resend === true) return json(decoy, 202);
    const userId = crypto.randomUUID();
    const id = `${crypto.randomUUID()}.${"s".repeat(43)}`;
    registrations.set(tokenHash, {
      id,
      userId,
      phone,
      cpf: String(body.cpf),
      fullName: String(body.fullName),
      browserHash: String(body.browserHash),
      attempts: 0,
      kind: "registration",
    });
    phoneUser.set(phone, userId);
    sendCode(phone);
    return json({ challenge: id }, 202);
  };
  const edgeComplete = (body: Record<string, unknown>) => {
    const reg = registrations.get(String(body.registrationTokenHash));
    if (!reg || reg.userId !== body.userId) return json({ accepted: true }, 202);
    if (accounts.some((item) => item.cpf === reg.cpf))
      return json({ completed: false, reason: "cpf_in_use" });
    registrations.delete(String(body.registrationTokenHash));
    accounts.push({
      userId: reg.userId,
      cpf: reg.cpf,
      phone: reg.phone,
      pinSecret: null,
      credentialVersion: 0,
    });
    sessions.set(String(body.deviceHash), {
      state: "authenticated",
      user_id: reg.userId,
      native_session_id: body.nativeSessionId,
      ciphertext: body.ciphertext,
      pin_configured: false,
      unlocked_until: unlockedUntil(),
    });
    return json({ completed: true, unlocked_until: unlockedUntil() });
  };

  const accepted = { privacy: false, terms: false };
  const trialGrants: string[] = [];
  const fetchImpl: typeof fetch = async (input, init = {}) => {
    const url = new URL(String(input instanceof Request ? input.url : input));
    const headers = new Headers(init.headers);
    const body = typeof init.body === "string" && init.body ? JSON.parse(init.body) : {};
    const path = url.pathname;
    // The two legal acceptances and the first free consultation (20261028100000).
    if (path === "/rest/v1/rpc/eva_patient_privacy_policy_status")
      return json({ accepted: accepted.privacy, ...PATIENT_PRIVACY_POLICY });
    if (path === "/rest/v1/rpc/eva_patient_terms_status")
      return json({ accepted: accepted.terms, ...PATIENT_TERMS_OF_USE });
    if (path === "/rest/v1/rpc/eva_patient_privacy_policy_accept") {
      accepted.privacy = true;
      return json({
        accepted: true,
        ...PATIENT_PRIVACY_POLICY,
        acceptedAt: new Date().toISOString(),
      });
    }
    if (path === "/rest/v1/rpc/eva_patient_terms_accept") {
      accepted.terms = true;
      return json({
        accepted: true,
        ...PATIENT_TERMS_OF_USE,
        acceptedAt: new Date().toISOString(),
      });
    }
    if (path === "/rest/v1/rpc/eva_patient_clinic_trial_signup_grant") {
      trialGrants.push(tokenUser(headers.get("authorization")));
      return json({
        outcome: "GRANTED",
        status: "ATIVA",
        effectiveStatus: "ATIVA",
        kind: "CONSULTA",
        label: "Degustação: 1 consulta grátis",
        externalEffects: false,
      });
    }
    if (path === "/rest/v1/rpc/eva_patient_auth_command")
      return json(command(String(body.p_action), body.p_payload ?? {}));
    if (path === "/rest/v1/rpc/eva_patient_auth_session_gate") return json(true);
    if (path === "/functions/v1/eva-patient-self-registration-start") return edgeStart(body);
    if (path === "/functions/v1/eva-patient-self-registration-complete") return edgeComplete(body);
    if (path === "/functions/v1/eva-patient-auth-notify") return json({});
    if (path === "/auth/v1/otp") {
      sendCode(digits(body.phone));
      return json({});
    }
    if (path === "/auth/v1/verify") {
      const phone = digits(body.phone);
      const otp = otps.get(phone);
      if (!otp || otp.code !== body.token || Date.now() - otp.at > 10 * 60_000)
        return json({ code: 403, error_code: "otp_expired", msg: "Token has expired" }, 403);
      otps.delete(phone);
      const userId = accounts.find((item) => item.phone === phone)?.userId ?? phoneUser.get(phone);
      return json(token(String(userId)));
    }
    if (path === "/auth/v1/token") {
      const account = accounts.find((item) => item.phone === digits(body.phone));
      return account ? json(token(account.userId)) : json({ msg: "invalid" }, 400);
    }
    if (path.startsWith("/auth/v1/admin/users/")) return json({});
    if (path === "/auth/v1/user") {
      const userId = tokenUser(headers.get("authorization"));
      return json({ id: userId, user_metadata: { full_name: "Paciente Sintético" } });
    }
    if (path === "/auth/v1/logout") return new Response(null, { status: 204 });
    return json({ message: `unmocked ${path}` }, 404);
  };

  return {
    accounts,
    whatsapp,
    edgeStarts,
    fetchImpl,
    registrations,
    logins,
    accepted,
    trialGrants,
  };
}

// ------------------------------------------------- the browser side of the BFF
let backend: ReturnType<typeof createBackend>;
let jar: Map<string, string>;
let deferred: Array<Promise<void>>;

function installBrowser() {
  jar = new Map();
  deferred = [];
  vi.stubGlobal("fetch", async (input: RequestInfo | URL, init: RequestInit = {}) => {
    const url = new URL(String(input), ORIGIN);
    const headers = new Headers(init.headers);
    headers.set("host", HOST);
    if ((init.method ?? "GET") === "POST") {
      headers.set("origin", ORIGIN);
      headers.set("sec-fetch-site", "same-origin");
    }
    if (jar.size)
      headers.set("cookie", [...jar].map(([name, value]) => `${name}=${value}`).join("; "));
    const response = await createPatientAuthResponse(
      new Request(url, { method: init.method ?? "GET", headers, body: init.body ?? null }),
      {
        env: ENV,
        fetchImpl: backend.fetchImpl,
        defer: (task) => {
          deferred.push(task);
        },
      },
    );
    for (const line of response.headers.getSetCookie()) {
      const [pair, ...attributes] = line.split(";").map((part) => part.trim());
      const [name, value] = [pair.slice(0, pair.indexOf("=")), pair.slice(pair.indexOf("=") + 1)];
      if (attributes.includes("Max-Age=0") || !value) jar.delete(name);
      else jar.set(name, value);
    }
    return response;
  });
}

/** The WhatsApp messages Auth "sent", after the deferred sends finish. */
async function lastCodeTo(phone: string) {
  await Promise.all(deferred);
  const message = backend.whatsapp.filter((item) => item.phone === phone).at(-1);
  if (!message) throw new Error(`no code was sent to ${phone}`);
  return message.code;
}

function renderPortal(entry = "/login") {
  render(
    <MemoryRouter initialEntries={[entry]}>
      <Routes>
        <Route path="/login" element={<PatientNativeLogin />} />
        <Route path="/cliente/saude" element={<p>Portal do paciente aberto</p>} />
      </Routes>
    </MemoryRouter>,
  );
}

async function fillSignup(phone: string, cpf = CPF, name = "Maria da Silva") {
  await fillSignupWizard({ phone, cpf, name });
}

async function openSignup(phone: string, cpf = CPF) {
  renderPortal();
  fireEvent.click(screen.getByRole("button", { name: "Quero ser cliente" }));
  await fillSignup(phone, cpf);
  return screen.findByLabelText("Código de 6 dígitos");
}

async function createPin(pin: string) {
  await createSignupPin(pin);
}

function existingAccount(phone = "5541988887777", pin: string | null = "2580") {
  const account: Account = {
    userId: crypto.randomUUID(),
    cpf: CPF,
    phone,
    pinSecret: pin ? patientAuthDigest(ENV.EVA_PATIENT_AUTH_PEPPER!, "account-pin", pin) : null,
    credentialVersion: pin ? 1 : 0,
  };
  backend.accounts.push(account);
  return account;
}

beforeEach(() => {
  clockOffset = 0;
  vi.spyOn(Date, "now").mockImplementation(() => realNow() + clockOffset);
  vi.spyOn(console, "warn").mockImplementation(() => undefined);
  backend = createBackend();
  installBrowser();
  store.set({ enabled: true, state: "anonymous" });
});

afterEach(() => {
  cleanup();
  vi.unstubAllGlobals();
  vi.restoreAllMocks();
});

describe("patient portal sign-up", () => {
  // The longest walk (every step, both legal texts): give it room on a loaded runner.
  it(
    "new patient: code on WhatsApp, account created, PIN, portal",
    { timeout: 20_000 },
    async () => {
      await openSignup("+55 (41) 99234-5678");
      // Visible: the number the code goes to and when it was requested.
      expect(screen.getByText("(41) 99234-5678")).toBeInTheDocument();
      expect(
        screen.getByText(
          new RegExp(`Pedimos o código às ${patientOtpClock(Date.now())}.*até 1 minuto`),
        ),
      ).toBeInTheDocument();
      expect(backend.edgeStarts.at(-1)).toMatchObject({ phone: "5541992345678", cpf: CPF });

      typeSignupCode(await lastCodeTo("5541992345678"));
      // Signed in by the sign-up code itself: the next step is the PIN, no login.
      expect(
        await screen.findByRole("heading", { name: "Crie seu PIN de acesso" }),
      ).toBeInTheDocument();
      await createPin("4826");
      await acceptLegalSteps();
      await waitFor(() => expect(backend.accepted).toEqual({ privacy: true, terms: true }));
      // The end asks for the first free consultation once, with the new session.
      expect(
        await screen.findByText("Sua primeira consulta grátis está liberada."),
      ).toBeInTheDocument();
      expect(backend.trialGrants).toHaveLength(1);
      fireEvent.click(screen.getByRole("button", { name: "Entrar no portal" }));
      expect(await screen.findByText("Portal do paciente aberto")).toBeInTheDocument();
      expect(backend.accounts).toHaveLength(1);
      expect(backend.accounts[0]).toMatchObject({ cpf: CPF, phone: "5541992345678" });
    },
  );

  it.each([
    ["(41) 9234-5678", "without the 9"],
    ["+55 41 9234-5678", "with +55 and without the 9"],
    ["5541992345678", "with 55 and without the +"],
    ["041 99234-5678", "with the trunk 0"],
  ])("phone %s (%s) is the same mobile everywhere", async (typed) => {
    await openSignup(typed);
    expect(screen.getByText("(41) 99234-5678")).toBeInTheDocument();
    expect(backend.edgeStarts.at(-1)?.phone).toBe("5541992345678");
    typeSignupCode(await lastCodeTo("5541992345678"));
    expect(
      await screen.findByRole("heading", { name: "Crie seu PIN de acesso" }),
    ).toBeInTheDocument();
  });

  it("a landline is refused before any request, with the reason", async () => {
    renderPortal();
    fireEvent.click(screen.getByRole("button", { name: "Quero ser cliente" }));
    chooseKind();
    fireEvent.change(await screen.findByLabelText("Nome completo"), {
      target: { value: "Maria da Silva" },
    });
    fireEvent.click(screen.getByRole("button", { name: "Continuar" }));
    fireEvent.change(await screen.findByLabelText("CPF"), { target: { value: CPF } });
    fireEvent.click(screen.getByRole("button", { name: "Continuar" }));
    await answerPhone("(41) 3234-5678");
    // The reason stays on the phone step, next to the field.
    expect(await screen.findByRole("alert")).toHaveTextContent(/telefone fixo/);
    expect(screen.getByLabelText("Celular com DDD")).toHaveAttribute("aria-invalid", "true");
    expect(backend.edgeStarts).toHaveLength(0);
  });

  it("CPF already registered: the code goes to the WhatsApp on file and signs in", async () => {
    existingAccount("5541988887777", "2580");
    const browserCookiesBefore = new Set(jar.keys());
    await openSignup("(41) 99234-5678");
    // Same neutral screen as a new sign-up: nothing says the CPF exists.
    expect(screen.queryByRole("alert")).not.toBeInTheDocument();
    expect([...jar.keys()].filter((name) => !browserCookiesBefore.has(name)).sort()).toEqual(
      [
        "__Host-eva-patient-browser",
        "__Host-eva-patient-challenge",
        "__Host-eva-patient-registration",
        "__Host-eva-patient-registration-identity",
      ].sort(),
    );
    // No code to the typed number; the login code went to the registered one.
    await Promise.all(deferred);
    expect(backend.whatsapp.some((item) => item.phone === "5541992345678")).toBe(false);
    typeSignupCode(await lastCodeTo("5541988887777"));
    // Existing account with a PIN: the code signed in, straight to the portal.
    expect(await screen.findByText("Portal do paciente aberto")).toBeInTheDocument();
    expect(backend.accounts).toHaveLength(1);
    expect(backend.trialGrants).toHaveLength(0);
  });

  it("phone already registered to another CPF: no code to anyone, and the screen says what to do", async () => {
    backend.accounts.push({
      userId: crypto.randomUUID(),
      cpf: OTHER_CPF,
      phone: "5541992345678",
      pinSecret: null,
      credentialVersion: 0,
    });
    await openSignup("(41) 99234-5678");
    await Promise.all(deferred);
    expect(backend.whatsapp).toHaveLength(0);
    advance(61_000);
    expect(
      await screen.findByText(/Ainda não chegou\?.*Já tenho cadastro/, {}, { timeout: 3000 }),
    ).toBeInTheDocument();
  });

  it("wrong code, then expired code, each with its own message", async () => {
    await openSignup("(41) 99234-5678");
    const code = await lastCodeTo("5541992345678");
    typeSignupCode(code === "000000" ? "111111" : "000000");
    expect(await screen.findByRole("alert")).toHaveTextContent(/^Código incorreto\./);
    advance(11 * 60_000);
    typeSignupCode(code);
    expect(await screen.findByRole("alert")).toHaveTextContent(/venceu.*10 minutos/);
  });

  it("five wrong codes say the code stopped working", async () => {
    await openSignup("(41) 99234-5678");
    const code = await lastCodeTo("5541992345678");
    const wrong = code === "000000" ? "111111" : "000000";
    for (let attempt = 1; attempt <= 5; attempt += 1) {
      typeSignupCode(wrong);
      await waitFor(() => expect(screen.getByRole("alert")).toBeInTheDocument());
      await waitFor(() =>
        expect(screen.getByRole("button", { name: "Criar meu acesso" })).toBeEnabled(),
      );
    }
    expect(screen.getByRole("alert")).toHaveTextContent(/várias tentativas.*Reenviar/);
  });

  it("resend: a new code after one minute, the new time shown, the old code refused", async () => {
    await openSignup("(41) 99234-5678");
    const first = await lastCodeTo("5541992345678");
    const resend = () => screen.getByRole("button", { name: /Reenviar/ });
    await waitFor(() => expect(resend()).toHaveTextContent(/Reenviar código em \d+s/));
    expect(resend()).toBeDisabled();
    advance(61_000);
    await waitFor(() => expect(resend()).toHaveTextContent("Não recebeu o código? Reenviar"), {
      timeout: 3000,
    });
    fireEvent.click(resend());
    await new Promise((r) => setTimeout(r, 300));
    await waitFor(() =>
      expect(backend.whatsapp.filter((item) => item.phone === "5541992345678")).toHaveLength(2),
    );
    expect(
      screen.getByText(new RegExp(`Pedimos o código às ${patientOtpClock(Date.now())}`)),
    ).toBeInTheDocument();
    const second = await lastCodeTo("5541992345678");
    expect(second).not.toBe(first);
    typeSignupCode(first);
    expect(await screen.findByRole("alert")).toHaveTextContent(/Código incorreto/);
    typeSignupCode(second);
    expect(
      await screen.findByRole("heading", { name: "Crie seu PIN de acesso" }),
    ).toBeInTheDocument();
  });

  it("Voltar to fix a mistyped phone starts over with the right number", async () => {
    await openSignup("(41) 99234-0000");
    fireEvent.click(screen.getByRole("button", { name: "Voltar" }));
    await changeOnReview("celular", "(41) 99234-5678");
    await sendFromReview();
    await screen.findByLabelText("Código de 6 dígitos");
    expect(screen.getByText("(41) 99234-5678")).toBeInTheDocument();
    typeSignupCode(await lastCodeTo("5541992345678"));
    expect(
      await screen.findByRole("heading", { name: "Crie seu PIN de acesso" }),
    ).toBeInTheDocument();
  });

  it("Voltar and Continuar with the same data keeps the code already sent", async () => {
    await openSignup("(41) 99234-5678");
    fireEvent.click(screen.getByRole("button", { name: "Voltar" }));
    await sendFromReview();
    await screen.findByLabelText("Código de 6 dígitos");
    expect(backend.edgeStarts).toHaveLength(1);
    typeSignupCode(await lastCodeTo("5541992345678"));
    expect(
      await screen.findByRole("heading", { name: "Crie seu PIN de acesso" }),
    ).toBeInTheDocument();
  });
});

describe("patient portal login", () => {
  async function requestLoginCode(purpose = "Receber código no WhatsApp e criar novo PIN") {
    renderPortal();
    fireEvent.click(screen.getByRole("button", { name: "Já sou cliente" }));
    fireEvent.click(screen.getByRole("button", { name: purpose }));
    fireEvent.change(screen.getByLabelText("CPF"), { target: { value: CPF } });
    fireEvent.click(screen.getByRole("button", { name: "Receber código no WhatsApp" }));
    return screen.findByLabelText("Código de 6 dígitos");
  }
  function typeLoginCode(code: string) {
    fireEvent.change(screen.getByLabelText("Código de 6 dígitos"), { target: { value: code } });
    fireEvent.click(screen.getByRole("button", { name: "Confirmar código" }));
  }

  it("CPF + PIN opens the portal; a wrong PIN says how to recover", async () => {
    existingAccount("5541988887777", "2580");
    renderPortal();
    fireEvent.click(screen.getByRole("button", { name: "Já sou cliente" }));
    fireEvent.change(screen.getByLabelText("CPF"), { target: { value: CPF } });
    fireEvent.change(screen.getByLabelText("PIN de 4 números"), { target: { value: "9999" } });
    fireEvent.click(screen.getByRole("button", { name: "Entrar" }));
    expect(await screen.findByRole("alert")).toHaveTextContent(/Se esqueceu o PIN/);
    fireEvent.change(screen.getByLabelText("PIN de 4 números"), { target: { value: "2580" } });
    fireEvent.click(screen.getByRole("button", { name: "Entrar" }));
    expect(await screen.findByText("Portal do paciente aberto")).toBeInTheDocument();
  });

  it("login code shows when it was requested; wrong and expired codes are told apart", async () => {
    existingAccount("5541988887777", "2580");
    await requestLoginCode();
    expect(
      screen.getByText(new RegExp(`Pedimos o código às ${patientOtpClock(Date.now())}`)),
    ).toBeInTheDocument();
    const code = await lastCodeTo("5541988887777");
    typeLoginCode(code === "000000" ? "111111" : "000000");
    expect(await screen.findByRole("alert")).toHaveTextContent(/^Código incorreto\./);
    advance(11 * 60_000);
    typeLoginCode(code);
    expect(await screen.findByRole("alert")).toHaveTextContent(/venceu/);
  });

  it("forgotten PIN: WhatsApp code, new PIN, and only the new PIN works", async () => {
    existingAccount("5541988887777", "2580");
    await requestLoginCode();
    typeLoginCode(await lastCodeTo("5541988887777"));
    expect(await screen.findByText("Identidade confirmada")).toBeInTheDocument();
    await createPin("4826");
    expect(await screen.findByText("Portal do paciente aberto")).toBeInTheDocument();

    cleanup();
    jar.clear();
    store.set({ enabled: true, state: "anonymous" });
    renderPortal();
    fireEvent.click(screen.getByRole("button", { name: "Já sou cliente" }));
    const form = screen.getByRole("button", { name: "Entrar" }).closest("form")!;
    fireEvent.change(within(form).getByLabelText("CPF"), { target: { value: CPF } });
    fireEvent.change(within(form).getByLabelText("PIN de 4 números"), {
      target: { value: "2580" },
    });
    fireEvent.click(screen.getByRole("button", { name: "Entrar" }));
    expect(await screen.findByRole("alert")).toHaveTextContent(/CPF ou PIN não conferem/);
    fireEvent.change(within(form).getByLabelText("PIN de 4 números"), {
      target: { value: "4826" },
    });
    fireEvent.click(screen.getByRole("button", { name: "Entrar" }));
    expect(await screen.findByText("Portal do paciente aberto")).toBeInTheDocument();
  });
});
