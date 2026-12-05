// @vitest-environment jsdom
import { afterEach, describe, expect, it, vi } from "vitest";
import { patientAuthRequest, patientDataRequest } from "@/lib/patient-auth-client";

function respondWith(status: number, error: string) {
  vi.stubGlobal(
    "fetch",
    vi.fn(
      async () =>
        new Response(JSON.stringify({ error }), {
          status,
          headers: { "content-type": "application/json" },
        }),
    ),
  );
}

afterEach(() => vi.unstubAllGlobals());

describe("patient proxy session expiry", () => {
  it("expires the session on a real 401", async () => {
    const expired = vi.fn();
    window.addEventListener("eva-patient-session-expired", expired);
    respondWith(401, "patient_operation_failed");
    await expect(patientDataRequest("rpc", "eva_patient_plan_self_context", {})).rejects.toThrow(
      "patient_operation_failed",
    );
    window.removeEventListener("eva-patient-session-expired", expired);
    expect(expired).toHaveBeenCalledTimes(1);
  });

  it("keeps the session when one operation is refused with 403", async () => {
    const expired = vi.fn();
    window.addEventListener("eva-patient-session-expired", expired);
    respondWith(403, "operation_denied");
    await expect(patientDataRequest("rpc", "eva_patient_plan_claim_dependent", {})).rejects.toThrow(
      "operation_denied",
    );
    window.removeEventListener("eva-patient-session-expired", expired);
    expect(expired).not.toHaveBeenCalled();
  });

  it.each([
    ["a proxy error page", async () => new Response("<html>502</html>", { status: 502 })],
    [
      "no connection",
      async () => {
        throw new TypeError("Failed to fetch");
      },
    ],
  ])("reports %s as an unavailable system, not as wrong data", async (_label, impl) => {
    vi.stubGlobal("fetch", vi.fn(impl));
    await expect(patientAuthRequest("/pin/login", { cpf: "x", pin: "1" })).rejects.toThrow(
      "patient_auth_unavailable",
    );
  });
});

describe("patient request deadlines", () => {
  function hangUntilAborted() {
    const signals: AbortSignal[] = [];
    vi.stubGlobal(
      "fetch",
      vi.fn(
        (_url: string, init: RequestInit) =>
          new Promise((_resolve, reject) => {
            signals.push(init.signal!);
            init.signal?.addEventListener("abort", () =>
              reject(new DOMException("aborted", "AbortError")),
            );
          }),
      ),
    );
    return signals;
  }

  it.each([
    ["/pin/login", false],
    ["/otp/verify", false],
    ["/registration/complete", false],
    ["/session", true],
  ])("%s: aborted after 40 s = %s, always by 80 s", async (path, abortedAt40s) => {
    vi.useFakeTimers({ toFake: ["setTimeout", "clearTimeout"] });
    try {
      const signals = hangUntilAborted();
      const request = patientAuthRequest(path, path === "/session" ? undefined : {}).catch(
        (error: Error) => error.message,
      );
      await vi.advanceTimersByTimeAsync(40_000);
      expect(signals[0].aborted).toBe(abortedAt40s);
      await vi.advanceTimersByTimeAsync(40_000);
      expect(signals[0].aborted).toBe(true);
      expect(await request).toBe("patient_auth_unavailable");
    } finally {
      vi.useRealTimers();
    }
  });
});
