import { describe, expect, it, vi } from "vitest";
import { lookupConsultationHistory } from "../../supabase/functions/_shared/clinic-consultation-history";

const cpf = "52998224725";
const base = { base: "https://portal.mobimedical.com.br/", token: "synthetic" };
const row = (overrides: any = {}) => ({
  code: "ABC",
  type: "POOL",
  meeting_status: "FINISHED",
  start_at: "2026-10-07T14:00:00-03:00",
  end_at: "2026-10-07T14:30:00-03:00",
  patient: { name: "Paciente", cpf },
  doctor: { name: "Dra. A", cpf: "11144477735", crm: "CRM-1" },
  ...overrides,
});
const fetcher = (body: unknown) =>
  vi.fn(async () => new Response(JSON.stringify(body), { status: 200 }));

describe("clinic consultation history", () => {
  it("uses the server clock when the production worker does not pass a test clock", async () => {
    vi.useFakeTimers();
    vi.setSystemTime(new Date("2026-10-07T18:00:00Z"));
    try {
      const result = await lookupConsultationHistory(
        fetcher({ count: 1, next: null, results: [row()] }),
        base,
        { cpf, consultationCode: "ABC", attemptCreatedAt: "2026-10-07T16:00:00Z" },
      );
      expect(result).toMatchObject({ status: "FINISHED", clinicalCompleted: true });
    } finally {
      vi.useRealTimers();
    }
  });
  it("never attaches physician completion hashes to canceled rows even with a doctor present", async () => {
    const result = await lookupConsultationHistory(
      fetcher({ count: 1, next: null, results: [row({ meeting_status: "CANCELED" })] }),
      base,
      {
        cpf,
        consultationCode: "ABC",
        attemptCreatedAt: "2026-10-07T16:00:00Z",
        now: new Date("2026-10-07T18:00:00Z"),
      },
    );
    expect(result).toMatchObject({ status: "CANCELED", clinicalCompleted: false });
    expect(result).not.toHaveProperty("doctorCpfSha256");
    expect(result).not.toHaveProperty("doctorCrmSha256");
  });
  it("closes an ABANDONED visit (patient left the queue) as canceled, not open", async () => {
    const result = await lookupConsultationHistory(
      fetcher({
        count: 1,
        next: null,
        results: [
          row({
            meeting_status: "ABANDONED",
            start_at: "2026-10-07T16:40:15.754480+00:00",
            end_at: "2026-10-07T16:40:15.754480+00:00",
            doctor: null,
          }),
        ],
      }),
      base,
      {
        cpf,
        consultationCode: "ABC",
        attemptCreatedAt: "2026-10-07T16:30:00Z",
        now: new Date("2026-10-07T18:00:00Z"),
      },
    );
    expect(result).toMatchObject({ status: "CANCELED", clinicalCompleted: false, endedAt: null });
  });
  it("closes a canceled visit stamped with start_at === end_at instead of failing the time check", async () => {
    const result = await lookupConsultationHistory(
      fetcher({
        count: 1,
        next: null,
        results: [
          row({
            meeting_status: "CANCELED",
            start_at: "2026-10-07T16:54:00+00:00",
            end_at: "2026-10-07T16:54:00+00:00",
          }),
        ],
      }),
      base,
      {
        cpf,
        consultationCode: "ABC",
        attemptCreatedAt: "2026-10-07T16:30:00Z",
        now: new Date("2026-10-07T18:00:00Z"),
      },
    );
    expect(result).toMatchObject({ status: "CANCELED", clinicalCompleted: false, endedAt: null });
    expect(result).not.toHaveProperty("doctorCpfSha256");
  });
  it("keeps unknown provider states open", async () => {
    const result = await lookupConsultationHistory(
      fetcher({ count: 1, next: null, results: [row({ meeting_status: "WAITING" })] }),
      base,
      {
        cpf,
        consultationCode: "ABC",
        attemptCreatedAt: "2026-10-07T16:00:00Z",
        now: new Date("2026-10-07T18:00:00Z"),
      },
    );
    expect(result).toEqual({ status: "OPEN" });
  });
  it("returns finished with hashes and no raw doctor data", async () => {
    const result = await lookupConsultationHistory(
      fetcher({ count: 1, next: null, previous: null, results: [row()] }),
      base,
      {
        cpf,
        consultationCode: "ABC",
        attemptCreatedAt: "2026-10-07T16:00:00Z",
        now: new Date("2026-10-07T18:00:00Z"),
      },
    );
    expect(result.status).toBe("FINISHED");
    expect(result.clinicalCompleted).toBe(true);
    expect(result).not.toHaveProperty("doctorCpf");
  });
  it("rejects finished without a valid doctor", async () => {
    await expect(
      lookupConsultationHistory(
        fetcher({ count: 1, next: null, previous: null, results: [row({ doctor: {} })] }),
        base,
        {
          cpf,
          consultationCode: "ABC",
          attemptCreatedAt: "2026-10-07T16:00:00Z",
          now: new Date("2026-10-07T18:00:00Z"),
        },
      ),
    ).rejects.toThrow("doctor_missing");
  });
  it("closes canceled without clinical completion", async () => {
    const result = await lookupConsultationHistory(
      fetcher({
        count: 1,
        next: null,
        previous: null,
        results: [row({ meeting_status: "CANCELED", doctor: {} })],
      }),
      base,
      {
        cpf,
        consultationCode: "ABC",
        attemptCreatedAt: "2026-10-07T16:00:00Z",
        now: new Date("2026-10-07T18:00:00Z"),
      },
    );
    expect(result).toMatchObject({ status: "CANCELED", clinicalCompleted: false });
  });
  it("rejects mismatched patient, duplicate code, and malicious next", async () => {
    const opts = {
      cpf,
      consultationCode: "ABC",
      attemptCreatedAt: "2026-10-07T16:00:00Z",
      now: new Date("2026-10-07T18:00:00Z"),
    };
    await expect(
      lookupConsultationHistory(
        fetcher({
          count: 1,
          next: null,
          previous: null,
          results: [row({ patient: { cpf: "11144477735" } })],
        }),
        base,
        opts,
      ),
    ).rejects.toThrow("patient_mismatch");
    await expect(
      lookupConsultationHistory(
        fetcher({ count: 2, next: null, previous: null, results: [row(), row()] }),
        base,
        opts,
      ),
    ).rejects.toThrow("ambiguous");
    await expect(
      lookupConsultationHistory(
        fetcher({ count: 0, next: "https://evil.example/a", previous: null, results: [] }),
        base,
        opts,
      ),
    ).rejects.toThrow("pagination_invalid");
  });
  it("rejects an oversized streamed response", async () => {
    const fetcher = vi.fn(
      async () =>
        new Response(
          new ReadableStream({
            start(controller) {
              controller.enqueue(new Uint8Array(1_048_577));
              controller.close();
            },
          }),
          { status: 200 },
        ),
    );
    await expect(
      lookupConsultationHistory(fetcher, base, {
        cpf,
        consultationCode: "ABC",
        attemptCreatedAt: "2026-10-07T16:00:00Z",
        now: new Date("2026-10-07T18:00:00Z"),
      }),
    ).rejects.toThrow("too_large");
  });
  it("rejects inconsistent count and pagination query parameters", async () => {
    const opts = {
      cpf,
      consultationCode: "ABC",
      attemptCreatedAt: "2026-10-07T16:00:00Z",
      now: new Date("2026-10-07T18:00:00Z"),
    };
    await expect(
      lookupConsultationHistory(
        fetcher({ count: 2, next: null, previous: null, results: [row()] }),
        base,
        opts,
      ),
    ).rejects.toThrow("pagination_invalid");
    await expect(
      lookupConsultationHistory(
        fetcher({
          count: 1,
          next: "https://portal.mobimedical.com.br/api/clinic/consultation-history/?cpf=52998224725&type=POOL&page=2&page_size=50&extra=x",
          previous: null,
          results: [row()],
        }),
        base,
        opts,
      ),
    ).rejects.toThrow("pagination_invalid");
  });
  it("does not complete a canceled consultation without timestamps or doctor hashes", async () => {
    const result = await lookupConsultationHistory(
      fetcher({
        count: 1,
        next: null,
        previous: null,
        results: [row({ meeting_status: "CANCELED", start_at: null, end_at: null, doctor: null })],
      }),
      base,
      {
        cpf,
        consultationCode: "ABC",
        attemptCreatedAt: "2026-10-07T16:00:00Z",
        now: new Date("2026-10-07T18:00:00Z"),
      },
    );
    expect(result).toEqual(
      expect.objectContaining({ status: "CANCELED", clinicalCompleted: false, endedAt: null }),
    );
    expect(result).not.toHaveProperty("doctorCpfSha256");
    expect(result).not.toHaveProperty("doctorCrmSha256");
  });
  it("requires explicit timezone and attempt chronology for finished rows", async () => {
    const opts = {
      cpf,
      consultationCode: "ABC",
      attemptCreatedAt: "2026-10-07T18:00:00Z",
      now: new Date("2026-10-07T18:00:00Z"),
    };
    await expect(
      lookupConsultationHistory(
        fetcher({
          count: 1,
          next: null,
          previous: null,
          results: [row({ start_at: "2026-10-07T14:00:00", end_at: "2026-10-07T14:30:00-03:00" })],
        }),
        base,
        opts,
      ),
    ).rejects.toThrow("time_invalid");
    await expect(
      lookupConsultationHistory(
        fetcher({ count: 1, next: null, previous: null, results: [row()] }),
        base,
        opts,
      ),
    ).rejects.toThrow("time_invalid");
  });
});
