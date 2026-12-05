import { afterEach, describe, expect, it, vi } from "vitest";
import { createPatientAuthResponse } from "@/lib/patient-auth-server";
import { hashBrowserToken } from "@/lib/patient-auth-crypto";

const ORIGIN = "https://app.mobimedical.com.br";
const SUPABASE_URL = "https://synthetic-project.supabase.co";
const SERVICE_KEY = "synthetic-service-role-key";
const PUBLISHABLE_KEY = "synthetic-publishable-key";
const SECRET_DETAIL = "SYNTHETIC_AUTH_DETAIL_MUST_NOT_ESCAPE";
const IDENTIFIER = "41900000001";
const NEUTRAL_RECEIPT = {
  ok: true,
  message:
    "Se houver uma conta com esse CPF, enviamos o código para o contato cadastrado: o WhatsApp (e também o e-mail cadastrado, se houver).",
};

const env = {
  EVA_PATIENT_AUTH_ENABLED: "true",
  EVA_PATIENT_AUTH_ENCRYPTION_KEY: Buffer.alloc(32, 17).toString("base64"),
  EVA_PATIENT_AUTH_PEPPER: Buffer.alloc(32, 29).toString("base64url"),
  EVA_PATIENT_AUTH_PUBLISHABLE_KEY: PUBLISHABLE_KEY,
  EVA_PATIENT_AUTH_SERVICE_KEY: SERVICE_KEY,
  SUPABASE_URL,
} as NodeJS.ProcessEnv;

type Call = { url: URL; headers: Headers; body: Record<string, unknown> | null };
type HarnessOptions = {
  reserved?: Record<string, unknown>;
  authStatus?: number;
  authNetworkError?: boolean;
  authGate?: Promise<void>;
  requestCommandFailure?: boolean;
  requestFailCommandFailure?: boolean;
};

function harness(options: HarnessOptions = {}) {
  const calls: Call[] = [];
  const fetchImpl: typeof fetch = async (input, init = {}) => {
    const request = input instanceof Request ? new Request(input, init) : new Request(input, init);
    const url = new URL(request.url);
    const rawBody = await request
      .clone()
      .text()
      .catch(() => "");
    let body: Record<string, unknown> | null = null;
    try {
      body = rawBody ? (JSON.parse(rawBody) as Record<string, unknown>) : null;
    } catch {
      body = null;
    }
    calls.push({ url, headers: new Headers(request.headers), body });

    if (url.pathname.endsWith("/rest/v1/rpc/eva_patient_auth_command")) {
      const action = body?.p_action;
      if (action === "request" && options.requestCommandFailure)
        return new Response(JSON.stringify({ message: SECRET_DETAIL }), { status: 503 });
      if (action === "request_fail" && options.requestFailCommandFailure)
        return new Response(JSON.stringify({ message: SECRET_DETAIL }), { status: 503 });
      return Response.json(action === "request" ? (options.reserved ?? {}) : {});
    }
    if (url.pathname.endsWith("/auth/v1/otp")) {
      if (options.authGate) await options.authGate;
      if (options.authNetworkError) throw new Error(SECRET_DETAIL);
      return new Response(JSON.stringify({ message: SECRET_DETAIL }), {
        status: options.authStatus ?? 200,
        headers: { "content-type": "application/json" },
      });
    }
    throw new Error(`Unexpected synthetic request: ${url.pathname}`);
  };
  const deferred: Promise<void>[] = [];
  const defer = (task: Promise<void>) => void deferred.push(task);
  const settled = () => Promise.all(deferred);
  return { calls, fetchImpl, defer, settled };
}

function request() {
  return new Request(`${ORIGIN}/api/patient-auth/otp/request`, {
    method: "POST",
    headers: {
      origin: ORIGIN,
      "sec-fetch-site": "same-origin",
      "content-type": "application/json",
    },
    body: JSON.stringify({ identifier: IDENTIFIER }),
  });
}

function rpcCalls(calls: Call[], action: string) {
  return calls.filter(
    ({ url, body }) =>
      url.pathname.endsWith("/rest/v1/rpc/eva_patient_auth_command") && body?.p_action === action,
  );
}

function otpCalls(calls: Call[]) {
  return calls.filter(({ url }) => url.pathname.endsWith("/auth/v1/otp"));
}

function cookieValue(response: Response, name: string): string {
  const header = response.headers.get("set-cookie") ?? "";
  const value = header
    .split(/,(?=\s*__Host-)/)
    .find((part) => part.trim().startsWith(`${name}=`))
    ?.trim()
    .slice(name.length + 1)
    .split(";", 1)[0];
  if (!value) throw new Error(`Missing synthetic cookie ${name}`);
  return value;
}

afterEach(() => vi.restoreAllMocks());

describe("patient OTP request outcome privacy", () => {
  it("returns a neutral 202 after one successful Auth request", async () => {
    const fetcher = harness({ reserved: { phone: "+5541900000001" } });
    const response = await createPatientAuthResponse(request(), {
      env,
      fetchImpl: fetcher.fetchImpl,
      defer: fetcher.defer,
    });
    await fetcher.settled();

    expect(response.status).toBe(202);
    expect(await response.json()).toEqual(NEUTRAL_RECEIPT);
    expect(otpCalls(fetcher.calls)).toHaveLength(1);
    expect(rpcCalls(fetcher.calls, "request_fail")).toHaveLength(0);
  });

  it("answers before the WhatsApp send finishes, so timing does not reveal the CPF", async () => {
    let release = () => undefined as void;
    const authGate = new Promise<void>((resolve) => (release = resolve));
    const fetcher = harness({ reserved: { phone: "+5541900000001" }, authGate });
    const response = await createPatientAuthResponse(request(), {
      env,
      fetchImpl: fetcher.fetchImpl,
      defer: fetcher.defer,
    });

    expect(response.status).toBe(202);
    expect(await response.json()).toEqual(NEUTRAL_RECEIPT);
    release();
    await fetcher.settled();
    expect(otpCalls(fetcher.calls)).toHaveLength(1);
    expect(rpcCalls(fetcher.calls, "request_fail")).toHaveLength(0);
  });

  it("returns neutral success without calling Auth when no account is reserved", async () => {
    const fetcher = harness({ reserved: {} });
    const response = await createPatientAuthResponse(request(), {
      env,
      fetchImpl: fetcher.fetchImpl,
      defer: fetcher.defer,
    });
    await fetcher.settled();

    expect(response.status).toBe(202);
    expect(await response.json()).toEqual(NEUTRAL_RECEIPT);
    expect(otpCalls(fetcher.calls)).toHaveLength(0);
    expect(rpcCalls(fetcher.calls, "request_fail")).toHaveLength(0);
  });

  it.each([
    ["Auth rejection 400", { authStatus: 400 }],
    ["Auth rejection 429", { authStatus: 429 }],
    ["Auth rejection 500", { authStatus: 500 }],
    ["Auth network exception", { authNetworkError: true }],
  ] as const)("records an unconfirmed request privately after %s", async (_label, options) => {
    const warning = vi.spyOn(console, "warn").mockImplementation(() => undefined);
    const errorLog = vi.spyOn(console, "error").mockImplementation(() => undefined);
    const fetcher = harness({ reserved: { phone: "+5541900000001" }, ...options });
    const response = await createPatientAuthResponse(request(), {
      env,
      fetchImpl: fetcher.fetchImpl,
      defer: fetcher.defer,
    });
    await fetcher.settled();
    const receipt = await response.text();

    expect(response.status).toBe(202);
    expect(JSON.parse(receipt)).toEqual(NEUTRAL_RECEIPT);
    expect(otpCalls(fetcher.calls)).toHaveLength(1);
    const failed = rpcCalls(fetcher.calls, "request_fail");
    expect(failed).toHaveLength(1);
    const payload = failed[0].body?.p_payload as Record<string, unknown>;
    expect(payload).toMatchObject({
      token_hash: hashBrowserToken(cookieValue(response, "__Host-eva-patient-challenge")),
      browser_hash: hashBrowserToken(cookieValue(response, "__Host-eva-patient-browser")),
    });
    expect(warning).toHaveBeenCalledWith("patient_auth_otp_request_unconfirmed");
    expect(warning.mock.calls.flat().join(" ")).not.toContain(SECRET_DETAIL);
    expect(errorLog.mock.calls.flat().join(" ")).not.toContain(SECRET_DETAIL);
    expect(receipt).not.toContain(SECRET_DETAIL);
    expect(JSON.stringify(failed[0].body)).not.toContain(SECRET_DETAIL);
    expect(JSON.stringify(failed[0].headers)).not.toContain(SERVICE_KEY);
  });

  it("keeps command transport failure generic and does not call Auth", async () => {
    const warning = vi.spyOn(console, "warn").mockImplementation(() => undefined);
    const fetcher = harness({ requestCommandFailure: true });
    const response = await createPatientAuthResponse(request(), {
      env,
      fetchImpl: fetcher.fetchImpl,
      defer: fetcher.defer,
    });
    await fetcher.settled();
    const receipt = await response.text();

    expect(response.status).toBe(503);
    expect(JSON.parse(receipt)).toEqual({ error: "patient_auth_unavailable" });
    expect(otpCalls(fetcher.calls)).toHaveLength(0);
    expect(rpcCalls(fetcher.calls, "request_fail")).toHaveLength(0);
    expect(warning.mock.calls.flat().join(" ")).not.toContain(SECRET_DETAIL);
    expect(receipt).not.toContain(SECRET_DETAIL);
    expect(receipt).not.toContain(SERVICE_KEY);
  });

  it("keeps the neutral response when private failure recording also fails", async () => {
    const warning = vi.spyOn(console, "warn").mockImplementation(() => undefined);
    const errorLog = vi.spyOn(console, "error").mockImplementation(() => undefined);
    const fetcher = harness({
      reserved: { phone: "+5541900000001" },
      authStatus: 429,
      requestFailCommandFailure: true,
    });
    const response = await createPatientAuthResponse(request(), {
      env,
      fetchImpl: fetcher.fetchImpl,
      defer: fetcher.defer,
    });
    await fetcher.settled();
    const receipt = await response.text();

    expect(response.status).toBe(202);
    expect(JSON.parse(receipt)).toEqual(NEUTRAL_RECEIPT);
    expect(otpCalls(fetcher.calls)).toHaveLength(1);
    expect(rpcCalls(fetcher.calls, "request_fail")).toHaveLength(1);
    expect(warning).toHaveBeenCalledWith("patient_auth_otp_request_unconfirmed");
    expect(warning.mock.calls.flat().join(" ")).not.toContain(SECRET_DETAIL);
    expect(errorLog.mock.calls.flat().join(" ")).not.toContain(SECRET_DETAIL);
    expect(receipt).not.toContain(SECRET_DETAIL);
  });
});
