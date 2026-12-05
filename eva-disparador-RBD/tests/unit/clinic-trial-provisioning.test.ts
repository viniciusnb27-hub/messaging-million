import { describe, expect, it, vi } from "vitest";
import { provisionClinicalTrial } from "../../supabase/functions/_shared/clinic-trial-provisioning";

const cfg = { base: "https://portal.mobimedical.com.br", token: "secret" };
const patient = {
  trialId: "91000000-0000-4000-8000-000000000001",
  name: "Synthetic Patient",
  cpf: "52998224725",
  providerPlanId: 207,
};
const absent = { count: 0, next: null, previous: null, results: [] };
const tags = { count: 1, next: null, previous: null, results: [{ id: 9, name: "Degustação" }] };
const row = (extra = {}) => ({
  id: 44,
  cpf: "529.982.247-25",
  status: "ACTIVE",
  is_holder: true,
  plan_id: 207,
  tags: [2],
  ...extra,
});
const page = (value: unknown) => ({ count: 1, next: null, previous: null, results: [value] });

describe("clinical trial provisioning", () => {
  it("creates an absent patient once with plan 207 and Degustação", async () => {
    const fetcher = vi
      .fn()
      .mockResolvedValueOnce(Response.json({ count: 0, next: null, previous: null, results: [] }))
      .mockResolvedValueOnce(Response.json(tags))
      .mockResolvedValueOnce(Response.json({ id: 44, name: patient.name }))
      .mockResolvedValueOnce(Response.json(page(row({ tags: [9] }))))
      .mockResolvedValueOnce(Response.json(page(row({ tags: [9] }))));
    await provisionClinicalTrial(fetcher, cfg, patient, "provision");
    expect(fetcher).toHaveBeenCalledTimes(5);
    expect(fetcher.mock.calls[2][1].body).toContain('"plan_id":207');
    expect(fetcher.mock.calls[2][1].body).toContain('"tags":[9]');
    expect(JSON.parse(fetcher.mock.calls[2][1].body).extra_fields).toEqual({
      eva_trial_id: patient.trialId,
    });
    expect(fetcher.mock.calls[3][0]).toContain(`extra_fields__eva_trial_id=${patient.trialId}`);
  });
  it("merges the managed tag without removing existing tags", async () => {
    const fetcher = vi
      .fn()
      .mockResolvedValueOnce(Response.json(absent))
      .mockResolvedValueOnce(Response.json(tags))
      .mockResolvedValueOnce(Response.json({ id: 44 }))
      .mockResolvedValueOnce(Response.json(page(row())))
      .mockResolvedValueOnce(Response.json({ ok: true }))
      .mockResolvedValueOnce(Response.json(page(row({ tags: [2, 9] }))));
    await provisionClinicalTrial(fetcher, cfg, patient, "provision");
    expect(JSON.parse(fetcher.mock.calls[4][1].body)).toEqual({ cpf: patient.cpf, tags: [2, 9] });
  });
  it("never adopts an existing LSX trial account by matching CPF alone", async () => {
    const fetcher = vi.fn().mockResolvedValue(Response.json(page(row({ tags: [9] }))));
    await expect(provisionClinicalTrial(fetcher, cfg, patient, "provision")).rejects.toThrow(
      "clinic_trial_preexisting_patient_denied",
    );
    expect(fetcher).toHaveBeenCalledOnce();
  });
  it("fails closed for paid plans", async () => {
    const fetcher = vi.fn().mockResolvedValue(Response.json(tags));
    await expect(
      provisionClinicalTrial(fetcher, cfg, { ...patient, providerPlanId: 1 }, "provision"),
    ).rejects.toThrow("clinic_trial_input_invalid");
    expect(fetcher).not.toHaveBeenCalled();
  });
  it("does not mutate an existing patient on another plan", async () => {
    const fetcher = vi.fn().mockResolvedValue(Response.json(page(row({ plan_id: 203 }))));
    await expect(provisionClinicalTrial(fetcher, cfg, patient, "provision")).rejects.toThrow(
      "patient_lookup_plan_mismatch",
    );
    expect(fetcher).toHaveBeenCalledOnce();
  });
  it("rejects missing or duplicate numeric tags", async () => {
    const missing = vi
      .fn()
      .mockResolvedValueOnce(Response.json(page(row({ tags: undefined }))))
      .mockResolvedValueOnce(Response.json(tags));
    await expect(provisionClinicalTrial(missing, cfg, patient, "reconcile")).rejects.toThrow(
      "clinic_patient_tags_missing",
    );
    const duplicate = vi
      .fn()
      .mockResolvedValueOnce(Response.json(page(row({ tags: [2, 2] }))))
      .mockResolvedValueOnce(Response.json(tags));
    await expect(provisionClinicalTrial(duplicate, cfg, patient, "reconcile")).rejects.toThrow(
      "clinic_patient_tags_ambiguous",
    );
  });
  it("rejects an oversized streamed response", async () => {
    const stream = new ReadableStream({
      start(controller) {
        controller.enqueue(new Uint8Array(1_048_577));
      },
    });
    const fetcher = vi.fn().mockResolvedValue(new Response(stream));
    await expect(provisionClinicalTrial(fetcher, cfg, patient, "provision")).rejects.toThrow(
      "clinic_provider_response_too_large",
    );
  });
  it("fails closed when the tag catalog is paginated or ambiguous", async () => {
    const fetcher = vi
      .fn()
      .mockResolvedValueOnce(Response.json(absent))
      .mockResolvedValueOnce(Response.json({ ...tags, next: 2 }));
    await expect(provisionClinicalTrial(fetcher, cfg, patient, "provision")).rejects.toThrow(
      "clinic_tags_ambiguous",
    );
    expect(fetcher).toHaveBeenCalledTimes(2);
  });
  it("reconcile performs GET-only and requires the managed tag", async () => {
    const fetcher = vi
      .fn()
      .mockResolvedValueOnce(Response.json(page(row({ tags: [9] }))))
      .mockResolvedValueOnce(Response.json(tags))
      .mockResolvedValueOnce(Response.json(page(row({ tags: [9] }))));
    await provisionClinicalTrial(fetcher, cfg, patient, "reconcile");
    expect(fetcher.mock.calls[0][0]).toContain(`extra_fields__eva_trial_id=${patient.trialId}`);
    expect(fetcher.mock.calls.every(([, init]) => !init?.method || init.method === "GET")).toBe(
      true,
    );
  });
  it("rejects invalid origin and never fetches", async () => {
    const fetcher = vi.fn();
    await expect(
      provisionClinicalTrial(
        fetcher,
        { ...cfg, base: "https://evil.invalid" },
        patient,
        "provision",
      ),
    ).rejects.toThrow("clinic_provider_origin_invalid");
    expect(fetcher).not.toHaveBeenCalled();
  });
  it.each([
    row({ tags: [2] }),
    row({ tags: [9] }),
    row({ tags: [2, 9], id: 45 }),
    row({ tags: [2, 9], cpf: "11144477735" }),
    row({ tags: [2, 9], plan_id: 203 }),
  ])("does not certify an unreflected PATCH or divergent final identity %#", async (final) => {
    const fetcher = vi
      .fn()
      .mockResolvedValueOnce(Response.json(absent))
      .mockResolvedValueOnce(Response.json(tags))
      .mockResolvedValueOnce(Response.json({ id: 44 }))
      .mockResolvedValueOnce(Response.json(page(row())))
      .mockResolvedValueOnce(Response.json({ ok: true }))
      .mockResolvedValueOnce(Response.json(page(final)));
    await expect(provisionClinicalTrial(fetcher, cfg, patient, "provision")).rejects.toThrow();
    expect(fetcher.mock.calls.filter(([, init]) => init?.method === "POST")).toHaveLength(1);
  });
  it("does not mutate missing patients while reconciling an unknown result", async () => {
    const fetcher = vi
      .fn()
      .mockResolvedValueOnce(Response.json({ count: 0, next: null, previous: null, results: [] }))
      .mockResolvedValueOnce(Response.json(tags));
    await expect(provisionClinicalTrial(fetcher, cfg, patient, "reconcile")).rejects.toThrow(
      "clinic_trial_patient_missing",
    );
    expect(fetcher.mock.calls.every(([, init]) => !init?.method || init.method === "GET")).toBe(
      true,
    );
  });
});
