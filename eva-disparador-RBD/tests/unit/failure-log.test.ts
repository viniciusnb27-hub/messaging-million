import { afterEach, describe, expect, it, vi } from "vitest";
import {
  countFailureInLedger,
  failureReason,
  functionNameFromRequest,
  logFailure,
  normalizeReasonCode,
  prefixedReason,
  sanitizeFailureContext,
} from "../../supabase/functions/_shared/failure-log";
import { failureSentence } from "../../supabase/functions/_shared/failure-messages";

afterEach(() => {
  vi.restoreAllMocks();
  vi.unstubAllGlobals();
});

function captured(spy: ReturnType<typeof vi.spyOn>) {
  return spy.mock.calls.map((call) => JSON.parse(String(call[0])) as Record<string, unknown>);
}

describe("structured failure log", () => {
  it("uses the call site's sentence in Portuguese, or falls back to the catalog", () => {
    const error = vi.spyOn(console, "error").mockImplementation(() => undefined);
    logFailure({
      fn: "x",
      event: "x_failed",
      reason: "lsx_outcome_unknown",
      message: "Não ativei o paciente na LSX porque o telefone difere.",
    });
    logFailure({ fn: "x", event: "x_failed", reason: "codigo_inventado_zzz" });
    logFailure({ fn: "x", event: "x_failed", reason: "r", message: "Ligue para 11 99999-8888." });
    const [own, generic, redacted] = captured(error);
    expect(own.message).toBe("Não ativei o paciente na LSX porque o telefone difere.");
    expect(generic.message).toContain("ainda não sabe explicar");
    expect(redacted.message).not.toContain("99999");
  });

  it("writes one JSON line with event, function, reason and status", () => {
    const error = vi.spyOn(console, "error").mockImplementation(() => undefined);
    logFailure({
      fn: "asaas-webhook",
      event: "asaas_webhook_rejected",
      reason: "invalid_webhook_auth",
      status: 401,
      context: { stage: "auth", attempt: 2 },
    });
    expect(captured(error)).toEqual([
      {
        level: "error",
        event: "asaas_webhook_rejected",
        function: "asaas-webhook",
        reason_code: "invalid_webhook_auth",
        message: failureSentence("invalid_webhook_auth", "asaas_webhook_rejected"),
        status: 401,
        stage: "auth",
        attempt: 2,
      },
    ]);
  });

  it("drops personal-data keys and redacts values that look like phone, CPF, e-mail or JWT", () => {
    expect(
      sanitizeFailureContext({
        cpf: "12345678909",
        phone: "5511999998888",
        full_name: "Maria",
        email: "a@b.com",
        token: "x",
        otp: "123456",
        message: "hello",
        device_id: "0f8fad5b-d9cb-469f-a165-70867728950e",
        note: "ligar 11 99999-8888",
        mail_hint: "maria@example.com",
        auth_hint: "eyJhbGciOiJIUzI1NiJ9.payload",
        stage: "send",
        nested: { a: 1 } as unknown as string,
      }),
    ).toEqual({
      device_id: "0f8fad5b-d9cb-469f-a165-70867728950e",
      note: "[redacted]",
      mail_hint: "[redacted]",
      auth_hint: "[redacted]",
      stage: "send",
    });
  });

  it("never lets the context override the fixed fields", () => {
    const error = vi.spyOn(console, "error").mockImplementation(() => undefined);
    logFailure({
      fn: "x",
      event: "e",
      reason: "r1",
      context: { reason_code: "spoofed", event: "spoofed", level: "info" },
    });
    expect(captured(error)[0]).toEqual({
      level: "error",
      event: "e",
      function: "x",
      reason_code: "r1",
      message: expect.any(String),
    });
  });

  it("keeps only stable codes from errors, never free-text messages", () => {
    expect(failureReason({ code: "PGRST116", message: "JSON object requested" })).toBe("pgrst116");
    expect(failureReason({ code: "P0001", message: "patient_plan_existing_coverage" })).toBe(
      "patient_plan_existing_coverage",
    );
    expect(failureReason(new Error("clinic_paid_receipt_unconfirmed"))).toBe(
      "clinic_paid_receipt_unconfirmed",
    );
    expect(failureReason(new Error("Falhou para CPF 123.456.789-09"))).toBe("error");
    expect(failureReason(new DOMException("t", "TimeoutError"))).toBe("timeout");
    expect(failureReason({ category: "rate_limit" })).toBe("rate_limit");
    expect(failureReason(null, "fallback")).toBe("fallback");
    expect(prefixedReason("rpc_error", { code: "42501" })).toBe("rpc_error_42501");
    expect(prefixedReason("rpc_error", {})).toBe("rpc_error");
  });

  it("normalises reason codes and function names", () => {
    expect(normalizeReasonCode("Identity Phone Len 11")).toBe("identity_phone_len_11");
    expect(normalizeReasonCode("")).toBe("unclassified");
    expect(
      functionNameFromRequest(
        new Request("https://x.supabase.co/functions/v1/eva-patient-plan-checkout"),
      ),
    ).toBe("eva-patient-plan-checkout");
    expect(functionNameFromRequest(new Request("http://localhost/asaas-webhook"))).toBe(
      "asaas-webhook",
    );
  });

  it("counts in the ledger only inside the Edge runtime, fire-and-forget", async () => {
    const fetchMock = vi.fn(async () => new Response("null", { status: 200 }));
    vi.stubGlobal("fetch", fetchMock);
    countFailureInLedger({ fn: "f", event: "e", reason: "r" });
    expect(fetchMock).not.toHaveBeenCalled();

    const tasks: Promise<unknown>[] = [];
    vi.stubGlobal("EdgeRuntime", { waitUntil: (task: Promise<unknown>) => tasks.push(task) });
    vi.stubGlobal("Deno", {
      env: {
        get: (name: string) =>
          ({
            SUPABASE_URL: "https://p.supabase.co/",
            SUPABASE_SERVICE_ROLE_KEY: "service",
            EVA_FAILURE_LEDGER_ENABLED: "true",
          })[name],
      },
    });
    countFailureInLedger({ fn: "Asaas Webhook", event: "e", reason: "R 1", status: 503 });
    await Promise.all(tasks);
    expect(fetchMock).toHaveBeenCalledTimes(1);
    const [url, init] = fetchMock.mock.calls[0] as unknown as [string, RequestInit];
    expect(url).toBe("https://p.supabase.co/rest/v1/rpc/eva_edge_failure_record");
    expect(JSON.parse(String(init.body))).toEqual({
      p_function_name: "asaas_webhook",
      p_event: "e",
      p_reason_code: "r_1",
      p_http_status: 503,
    });
  });

  it("never throws when the ledger or the runtime fails", () => {
    vi.spyOn(console, "error").mockImplementation(() => undefined);
    vi.stubGlobal("EdgeRuntime", {
      waitUntil: () => {
        throw new Error("boom");
      },
    });
    vi.stubGlobal("Deno", {
      env: { get: () => "https://p.supabase.co" },
    });
    vi.stubGlobal(
      "fetch",
      vi.fn(async () => {
        throw new Error("offline");
      }),
    );
    expect(() => logFailure({ fn: "f", event: "e", reason: "r" })).not.toThrow();
  });

  it("stays off unless EVA_FAILURE_LEDGER_ENABLED=true", () => {
    const fetchMock = vi.fn(async () => new Response("null"));
    vi.stubGlobal("fetch", fetchMock);
    vi.stubGlobal("EdgeRuntime", { waitUntil: () => undefined });
    for (const enabled of [undefined, "false", "1"]) {
      vi.stubGlobal("Deno", {
        env: {
          get: (name: string) =>
            name === "EVA_FAILURE_LEDGER_ENABLED" ? enabled : "https://p.supabase.co",
        },
      });
      countFailureInLedger({ fn: "f", event: "e", reason: "r" });
    }
    expect(fetchMock).not.toHaveBeenCalled();
  });

  it("never turns a provider code with a phone, e-mail or JWT into a reason", () => {
    expect(normalizeReasonCode("5511999998888@s.whatsapp.net not exists")).toBe("unclassified");
    expect(normalizeReasonCode("patient_cpf_12345678901", "x")).toBe("x");
    expect(normalizeReasonCode("user@example.com")).toBe("unclassified");
    expect(normalizeReasonCode("eyJhbGciOiJIUzI1NiJ9")).toBe("unclassified");
    expect(failureReason({ code: "5511999998888@s.whatsapp.net" }, "provider")).toBe("provider");
    expect(failureReason({ code: "P0001", message: "patient_cpf_12345678901" }, "f")).toBe("f");
    expect(normalizeReasonCode("rpc_error_pgrst116")).toBe("rpc_error_pgrst116");
    expect(normalizeReasonCode("http_503")).toBe("http_503");
  });
});
