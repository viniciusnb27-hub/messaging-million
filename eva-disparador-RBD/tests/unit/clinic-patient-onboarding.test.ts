import { describe, expect, it, vi } from "vitest";
import {
  providerEnrollmentReceipt,
  patientLookupReceipt,
  nativePatientProviderRequest,
} from "../../supabase/functions/_shared/clinic-patient-onboarding";

describe("native patient provider receipt", () => {
  it("requires provider-issued reference and exact echoed CPF", () => {
    expect(providerEnrollmentReceipt({ id: "provider-1", cpf: "52998224725" }, "52998224725")).toBe(
      "provider-1",
    );
    expect(providerEnrollmentReceipt({ id: "provider-1" }, "52998224725")).toBeNull();
    expect(
      providerEnrollmentReceipt({ id: "provider-1", cpf: "11144477735" }, "52998224725"),
    ).toBeNull();
  });
});

const match = {
  count: 1,
  next: null,
  previous: null,
  results: [{ id: 7, cpf: "529.982.247-25", status: "ACTIVE", is_holder: true }],
};
describe("documented LSX lookup", () => {
  it("matches the complete exact active holder without trusting creation JSON", () => {
    expect(patientLookupReceipt(match, "52998224725")).toEqual({
      outcome: "VERIFIED",
      reference: "7",
    });
    expect(
      patientLookupReceipt({ count: 0, next: null, previous: null, results: [] }, "52998224725"),
    ).toEqual({ outcome: "ABSENT" });
  });
  it("requires the approved provider plan when a governed mapping is supplied", () => {
    expect(
      patientLookupReceipt(
        { ...match, results: [{ ...match.results[0], plan_id: 42 }] },
        "52998224725",
        { providerPlanId: 42 },
      ),
    ).toEqual({ outcome: "VERIFIED", reference: "7" });
    expect(() =>
      patientLookupReceipt(
        { ...match, results: [{ ...match.results[0], plan_id: 7 }] },
        "52998224725",
        { providerPlanId: 42 },
      ),
    ).toThrow("patient_lookup_plan_mismatch");
  });
  it("validates a dependent against the exact holder CPF without weakening identity checks", () => {
    const dependent = {
      ...match,
      results: [
        {
          id: 8,
          cpf: "529.982.247-25",
          status: "ACTIVE",
          is_holder: false,
          holder_cpf: "111.444.777-35",
          plan_id: 42,
        },
      ],
    };
    expect(
      patientLookupReceipt(dependent, "52998224725", {
        providerPlanId: 42,
        holderCpf: "11144477735",
      }),
    ).toEqual({ outcome: "VERIFIED", reference: "8" });
    expect(() =>
      patientLookupReceipt(dependent, "52998224725", {
        providerPlanId: 42,
        holderCpf: "52998224725",
      }),
    ).toThrow("patient_lookup_holder_mismatch");
  });
  it.each([
    { ...match, count: 2 },
    { ...match, next: "https://evil.invalid/next" },
    { ...match, previous: "https://example.invalid/previous" },
    { ...match, results: [] },
    { patients: match.results },
    { ...match, results: [{ ...match.results[0], cpf: "11144477735" }] },
    { ...match, results: [{ ...match.results[0], status: "INACTIVE" }] },
    { ...match, results: [{ ...match.results[0], is_holder: false }] },
    { ...match, results: [{ ...match.results[0], id: "7" }] },
    { ...match, results: [{ ...match.results[0], id: 0 }] },
  ])("rejects incomplete, ambiguous or non-self results %#", (value) => {
    expect(() => patientLookupReceipt(value, "52998224725")).toThrow();
  });
  it("uses the CPF query and never follows provider pagination URLs", async () => {
    const fetcher = vi.fn().mockResolvedValue(Response.json(match));
    await nativePatientProviderRequest(
      fetcher,
      { base: "https://portal.mobimedical.com.br", token: "fixture" },
      { action: "lookup", cpf: "52998224725" },
    );
    const [url, init] = fetcher.mock.calls[0];
    expect(new URL(url).searchParams.get("cpf")).toBe("52998224725");
    expect(init).toMatchObject({ method: "GET", redirect: "error" });
    expect(fetcher).toHaveBeenCalledOnce();
  });
  it("enforces no welcome email and does not use the creation body as proof", async () => {
    const fetcher = vi
      .fn()
      .mockResolvedValue(Response.json({ magic_link: "discarded", password: "discarded" }));
    expect(
      await nativePatientProviderRequest(
        fetcher,
        { base: "https://portal.mobimedical.com.br", token: "fixture" },
        { action: "create", patient: { name: "Synthetic", cpf: "52998224725" } },
      ),
    ).toBeNull();
    expect(JSON.parse(fetcher.mock.calls[0][1].body)).toEqual({
      name: "Synthetic",
      cpf: "52998224725",
      no_email: true,
    });
  });
  it("maps only a positive approved providerPlanId to plan_id", async () => {
    const fetcher = vi.fn().mockResolvedValue(Response.json({}));
    await nativePatientProviderRequest(
      fetcher,
      { base: "https://portal.mobimedical.com.br", token: "fixture" },
      { action: "create", patient: { name: "Synthetic", cpf: "52998224725", providerPlanId: 42 } },
    );
    expect(JSON.parse(fetcher.mock.calls[0][1].body)).toMatchObject({
      name: "Synthetic",
      cpf: "52998224725",
      plan_id: 42,
      no_email: true,
    });
    expect(JSON.parse(fetcher.mock.calls[0][1].body)).not.toHaveProperty("providerPlanId");
  });
  it("caps streamed responses before buffering the complete body", async () => {
    const cancel = vi.fn();
    const stream = new ReadableStream({
      start(controller) {
        controller.enqueue(new Uint8Array(1_048_577));
      },
      cancel,
    });
    const fetcher = vi.fn().mockResolvedValue(new Response(stream));
    await expect(
      nativePatientProviderRequest(
        fetcher,
        { base: "https://portal.mobimedical.com.br", token: "fixture" },
        { action: "lookup", cpf: "52998224725" },
      ),
    ).rejects.toThrow("patient_response_too_large");
    expect(cancel).toHaveBeenCalledOnce();
  });
});
