import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import {
  cancelEmergencyConsultation,
  MobMedicalError,
} from "../../supabase/functions/_shared/mobmedical.ts";

// Provider mocked: no test reaches the real clinic.
const base = "https://portal.mobimedical.com.br";
const cfg = { base, token: "unit-test-token" };
const url = `${base}/api/clinic/cancel-emergency-consultation/`;

function reply(status: number, body: unknown) {
  return new Response(typeof body === "string" ? body : JSON.stringify(body), { status });
}

describe("cancelEmergencyConsultation (provider cancel-emergency-consultation)", () => {
  const fetchMock = vi.fn();

  beforeEach(() => {
    fetchMock.mockReset();
    vi.stubGlobal("fetch", fetchMock);
    vi.spyOn(console, "log").mockImplementation(() => undefined);
  });
  afterEach(() => {
    vi.unstubAllGlobals();
    vi.restoreAllMocks();
  });

  it("posts only the consultation code to the documented route with the clinic token", async () => {
    fetchMock.mockResolvedValueOnce(
      reply(200, {
        consultation_code: "ABC123",
        status: "ABANDONED",
        canceled: true,
        message: "Pronto atendimento encerrado",
      }),
    );
    await expect(
      cancelEmergencyConsultation({ consultation_code: "ABC123" }, cfg),
    ).resolves.toEqual({
      outcome: "ENDED",
      consultation_code: "ABC123",
      status: "ABANDONED",
      canceled: true,
    });
    expect(fetchMock).toHaveBeenCalledTimes(1);
    const [calledUrl, init] = fetchMock.mock.calls[0] as [string, RequestInit];
    expect(calledUrl).toBe(url);
    expect(init.method).toBe("POST");
    expect(init.body).toBe(JSON.stringify({ consultation_code: "ABC123" }));
    expect(init.redirect).toBe("error");
    expect(init.signal).toBeInstanceOf(AbortSignal);
    expect(init.headers).toEqual({
      Authorization: "Bearer unit-test-token",
      "Content-Type": "application/json",
    });
  });

  it("is retry-safe: an already ended consultation answers 200 canceled=false with its status", async () => {
    fetchMock
      .mockResolvedValueOnce(
        reply(200, { consultation_code: "ABC123", status: "ABANDONED", canceled: true }),
      )
      .mockResolvedValueOnce(
        reply(200, { consultation_code: "ABC123", status: "ABANDONED", canceled: false }),
      )
      .mockResolvedValueOnce(
        reply(200, { consultation_code: "ABC123", status: "FINISHED", canceled: false }),
      );
    const first = await cancelEmergencyConsultation({ consultation_code: "ABC123" }, cfg);
    const repeat = await cancelEmergencyConsultation({ consultation_code: "ABC123" }, cfg);
    const finished = await cancelEmergencyConsultation({ consultation_code: "ABC123" }, cfg);
    expect(first).toMatchObject({ outcome: "ENDED", canceled: true, status: "ABANDONED" });
    expect(repeat).toMatchObject({ outcome: "ENDED", canceled: false, status: "ABANDONED" });
    expect(finished).toMatchObject({ outcome: "ENDED", canceled: false, status: "FINISHED" });
  });

  it.each([
    [409, "IN_CARE"],
    [400, "NOT_EMERGENCY"],
    [404, "NOT_FOUND"],
  ] as const)("maps documented %i to %s", async (status, outcome) => {
    fetchMock.mockResolvedValueOnce(reply(status, { detail: "Paciente Fulano CPF 52998224725" }));
    await expect(
      cancelEmergencyConsultation({ consultation_code: "ABC123" }, cfg),
    ).resolves.toEqual({ outcome });
  });

  it.each([401, 403, 429, 500, 502, 503])(
    "throws a retryable MobMedicalError without the provider body for %i",
    async (status) => {
      fetchMock.mockResolvedValueOnce(reply(status, { detail: "Paciente CPF 52998224725" }));
      const error = await cancelEmergencyConsultation({ consultation_code: "ABC123" }, cfg).catch(
        (caught: unknown) => caught,
      );
      expect(error).toBeInstanceOf(MobMedicalError);
      expect((error as MobMedicalError).status).toBe(status);
      expect((error as MobMedicalError).raw).toBe("");
      expect(String((error as Error).message)).not.toContain("52998224725");
    },
  );

  it.each([
    ["timeout", Object.assign(new Error("signal timed out"), { name: "TimeoutError" })],
    ["network", new TypeError("fetch failed")],
  ])("turns a %s into a retryable 503 MobMedicalError", async (_label, failure) => {
    fetchMock.mockRejectedValueOnce(failure);
    const error = await cancelEmergencyConsultation({ consultation_code: "ABC123" }, cfg).catch(
      (caught: unknown) => caught,
    );
    expect(error).toBeInstanceOf(MobMedicalError);
    expect((error as MobMedicalError).status).toBe(503);
  });

  it.each([
    ["without consultation_code", "ABC123", { status: "ABANDONED", canceled: true }],
    [
      "with consultation_code null",
      "ABC123",
      { consultation_code: null, status: "ABANDONED", canceled: true },
    ],
    [
      "with a numeric consultation_code",
      "12345",
      { consultation_code: 12345, status: "ABANDONED", canceled: true },
    ],
    [
      "with spaces around the code",
      "ABC123",
      { consultation_code: " ABC123 ", status: "ABANDONED", canceled: false },
    ],
  ])("accepts a 200 %s and keeps the code EVA sent", async (_label, sent, body) => {
    fetchMock.mockResolvedValueOnce(reply(200, body));
    await expect(cancelEmergencyConsultation({ consultation_code: sent }, cfg)).resolves.toEqual({
      outcome: "ENDED",
      consultation_code: sent,
      status: "ABANDONED",
      canceled: (body as { canceled: boolean }).canceled,
    });
  });

  it.each([
    [
      "another consultation code",
      { consultation_code: "OTHER", status: "ABANDONED", canceled: true },
    ],
    [
      "another numeric consultation code",
      { consultation_code: 54321, status: "ABANDONED", canceled: true },
    ],
    [
      "an object as consultation code",
      { consultation_code: { code: "ABC123" }, status: "ABANDONED", canceled: true },
    ],
    [
      "canceled not boolean",
      { consultation_code: "ABC123", status: "ABANDONED", canceled: "true" },
    ],
    ["missing status", { consultation_code: "ABC123", canceled: true }],
    [
      "status with spaces",
      { consultation_code: "ABC123", status: "EM ATENDIMENTO", canceled: false },
    ],
    ["array body", ["ABC123"]],
    ["not JSON", "<html>proxy</html>"],
  ])("rejects a malformed 200 (%s) as a 502 MobMedicalError", async (_label, body) => {
    fetchMock.mockResolvedValueOnce(reply(200, body));
    const error = await cancelEmergencyConsultation({ consultation_code: "ABC123" }, cfg).catch(
      (caught: unknown) => caught,
    );
    expect(error).toBeInstanceOf(MobMedicalError);
    expect((error as MobMedicalError).status).toBe(502);
  });

  it.each(["", "ABC 123", "ABC\n123", "A".repeat(181)])(
    "refuses an invalid consultation code before any request: %j",
    async (code) => {
      await expect(
        cancelEmergencyConsultation({ consultation_code: code }, cfg),
      ).rejects.toBeInstanceOf(MobMedicalError);
      expect(fetchMock).not.toHaveBeenCalled();
    },
  );

  it.each(["https://attacker.invalid", "http://portal.mobimedical.com.br", "https://localhost"])(
    "keeps the clinic token away from an unapproved base %s",
    async (untrusted) => {
      await expect(
        cancelEmergencyConsultation(
          { consultation_code: "ABC123" },
          { base: untrusted, token: "t" },
        ),
      ).rejects.toBeInstanceOf(MobMedicalError);
      expect(fetchMock).not.toHaveBeenCalled();
    },
  );

  it("never logs the token, the code or the provider body", async () => {
    const log = vi.spyOn(console, "log").mockImplementation(() => undefined);
    fetchMock.mockResolvedValueOnce(
      reply(200, { consultation_code: "ABC123", status: "ABANDONED", canceled: true }),
    );
    await cancelEmergencyConsultation({ consultation_code: "ABC123" }, cfg);
    const logged = log.mock.calls.map((call) => call.join(" ")).join("\n");
    expect(logged).toContain("cancelEmergencyConsultation");
    expect(logged).not.toContain("unit-test-token");
    expect(logged).not.toContain("ABC123");
  });
});
