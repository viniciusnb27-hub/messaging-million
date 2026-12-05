// @vitest-environment jsdom
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { EVA_PATIENT_HOST, PATIENT_PUBLIC_PLANS_API_PATH } from "@/lib/patient-host";
import {
  forgetChosenPatientPlan,
  parsePatientPublicPlans,
  patientPublicPlanCards,
  patientSignupHref,
  readChosenPatientPlan,
  rememberChosenPatientPlanFromUrl,
} from "@/lib/patient-public-plans";
import {
  createPatientPublicPlansResponse,
  resetPatientPublicPlansCache,
} from "@/lib/patient-public-plans-server";

const catalog = {
  plans: [
    { planCode: "INDIVIDUAL", amountCents: 3990, totalLives: 1, dependentSlots: 0 },
    { planCode: "DUAL", amountCents: 5990, totalLives: 2, dependentSlots: 1 },
    { planCode: "FAMILY", amountCents: 8990, totalLives: 3, dependentSlots: 2 },
    { planCode: "COMPANY_1", amountCents: 3990, totalLives: 1, dependentSlots: 0 },
    { planCode: "COMPANY_4", amountCents: 15960, totalLives: 4, dependentSlots: 3 },
  ],
};
const env = { SUPABASE_URL: "https://db.example.invalid", SUPABASE_SERVICE_ROLE_KEY: "service" };
const request = (init: RequestInit & { host?: string } = {}) =>
  new Request(`https://runtime.invalid${PATIENT_PUBLIC_PLANS_API_PATH}`, {
    ...init,
    headers: { host: init.host ?? EVA_PATIENT_HOST },
  });

describe("public plan catalogue", () => {
  it("keeps only well-formed catalogue rows", () => {
    expect(
      parsePatientPublicPlans({
        plans: [
          ...catalog.plans,
          { planCode: "DUAL", amountCents: 1, totalLives: 2 },
          { planCode: "VIP", amountCents: 100, totalLives: 1 },
          { planCode: "FAMILY", amountCents: "8990", totalLives: 3 },
          { planCode: "COMPANY_2", amountCents: 7980, totalLives: 9 },
          null,
        ],
      }).map((plan) => plan.planCode),
    ).toEqual(["INDIVIDUAL", "DUAL", "FAMILY", "COMPANY_1", "COMPANY_4"]);
    expect(parsePatientPublicPlans(null)).toEqual([]);
  });

  it("builds one card per offer with the catalogue price and Empresa per life", () => {
    const cards = patientPublicPlanCards(parsePatientPublicPlans(catalog));
    expect(cards.map((card) => [card.name, card.priceLabel, card.lives])).toEqual([
      ["Individual", "R$ 39,90 por mês", "1 pessoa"],
      ["Duplo", "R$ 59,90 por mês", "2 pessoas"],
      ["Familiar", "R$ 89,90 por mês", "3 pessoas"],
      ["Empresa", "R$ 39,90 por vida, por mês", "1 a 4 vidas"],
    ]);
  });

  it("prices the Familiar extra person from the catalogue, on the Familiar card", () => {
    const cards = patientPublicPlanCards(
      parsePatientPublicPlans({
        plans: [
          ...catalog.plans,
          { planCode: "FAMILY_PLUS_1", amountCents: 10890, totalLives: 4 },
          { planCode: "FAMILY_PLUS_2", amountCents: 12790, totalLives: 5 },
        ],
      }),
    );
    expect(cards.map((card) => card.name)).toEqual(["Individual", "Duplo", "Familiar", "Empresa"]);
    expect(cards[2].extra).toBe("+ R$ 19,00 por pessoa adicional (até 2)");
    expect(patientPublicPlanCards(parsePatientPublicPlans(catalog))[2].extra).toBeUndefined();
  });

  it("shows only what the catalogue approved", () => {
    const cards = patientPublicPlanCards(
      parsePatientPublicPlans({ plans: [catalog.plans[0], catalog.plans[1]] }),
    );
    expect(cards.map((card) => card.name)).toEqual(["Individual", "Duplo"]);
  });

  it("shows the additional person on the Familiar card only from the catalogue", () => {
    const plus1 = { planCode: "FAMILY_PLUS_1", amountCents: 10890, totalLives: 4 };
    const plus2 = { planCode: "FAMILY_PLUS_2", amountCents: 12790, totalLives: 5 };
    const familyCard = (plans: unknown[]) =>
      patientPublicPlanCards(parsePatientPublicPlans({ plans })).find(
        (card) => card.planCode === "FAMILY",
      );
    const cards = patientPublicPlanCards(
      parsePatientPublicPlans({ plans: [...catalog.plans, plus1, plus2] }),
    );
    expect(cards.map((card) => card.name)).toEqual(["Individual", "Duplo", "Familiar", "Empresa"]);
    expect(familyCard([...catalog.plans, plus1, plus2])?.extra).toBe(
      "+ R$ 19,00 por pessoa adicional (até 2)",
    );
    expect(familyCard([...catalog.plans, plus1])?.extra).toBe(
      "+ R$ 19,00 por pessoa adicional (até 1)",
    );
    expect(familyCard(catalog.plans)?.extra).toBeUndefined();
    expect(familyCard([...catalog.plans, plus2])?.extra).toBeUndefined();
    expect(
      familyCard([...catalog.plans, { ...plus1, amountCents: 8990 }, plus2])?.extra,
    ).toBeUndefined();
    expect(familyCard([...catalog.plans, plus1, { ...plus2, amountCents: 13990 }])?.extra).toBe(
      "+ R$ 19,00 por pessoa adicional (até 1)",
    );
    expect(
      parsePatientPublicPlans({
        plans: [
          { ...plus2, totalLives: 6 },
          { ...catalog.plans[0], totalLives: 5 },
        ],
      }),
    ).toEqual([]);
  });

  it("carries the chosen plan from the sign-up link to the selector", () => {
    forgetChosenPatientPlan();
    expect(patientSignupHref("DUAL")).toBe("/login?cadastro=1&plano=DUAL");
    rememberChosenPatientPlanFromUrl("?cadastro=1&plano=VIP");
    expect(readChosenPatientPlan()).toBeNull();
    rememberChosenPatientPlanFromUrl("?cadastro=1&plano=DUAL");
    expect(readChosenPatientPlan()).toBe("DUAL");
    forgetChosenPatientPlan();
    expect(readChosenPatientPlan()).toBeNull();
  });
});

describe("public plan catalogue server route", () => {
  beforeEach(resetPatientPublicPlansCache);
  afterEach(() => vi.restoreAllMocks());

  it("answers only GET on the patient host", async () => {
    const fetchImpl = vi.fn();
    expect(
      (
        await createPatientPublicPlansResponse(request({ host: "crm.example.invalid" }), {
          env,
          fetchImpl,
        })
      ).status,
    ).toBe(404);
    expect(
      (await createPatientPublicPlansResponse(request({ method: "POST" }), { env, fetchImpl }))
        .status,
    ).toBe(405);
    expect(fetchImpl).not.toHaveBeenCalled();
  });

  it("answers on the runtime patient host instead of production", async () => {
    const fetchImpl = vi.fn();
    const homolog = { ...env, EVA_PATIENT_HOST: "paciente-homolog.yattatecnologia.com" };
    expect(
      (await createPatientPublicPlansResponse(request(), { env: homolog, fetchImpl })).status,
    ).toBe(404);
    expect(
      (
        await createPatientPublicPlansResponse(
          request({ method: "POST", host: "paciente-homolog.yattatecnologia.com" }),
          { env: homolog, fetchImpl },
        )
      ).status,
    ).toBe(405);
    expect(fetchImpl).not.toHaveBeenCalled();
  });

  it("reads the approved catalogue with the server key and caches it", async () => {
    const fetchImpl = vi.fn(async () => Response.json(catalog));
    let now = 1_000;
    const first = await createPatientPublicPlansResponse(request(), {
      env,
      fetchImpl,
      now: () => now,
    });
    expect(first.status).toBe(200);
    expect(first.headers.get("cache-control")).toBe("public, max-age=300");
    const body = await first.json();
    expect(body.noindex).toBe(false);
    expect(body.plans).toHaveLength(5);
    expect(JSON.stringify(body)).not.toMatch(/offer|empresa|provider/i);
    expect(fetchImpl).toHaveBeenCalledWith(
      "https://db.example.invalid/rest/v1/rpc/eva_patient_public_plan_catalog",
      expect.objectContaining({ method: "POST", body: "{}" }),
    );
    now += 60_000;
    await createPatientPublicPlansResponse(request(), { env, fetchImpl, now: () => now });
    expect(fetchImpl).toHaveBeenCalledTimes(1);
    now += 5 * 60_000;
    await createPatientPublicPlansResponse(request(), { env, fetchImpl, now: () => now });
    expect(fetchImpl).toHaveBeenCalledTimes(2);
  });

  it("reports the noindex flag", async () => {
    const response = await createPatientPublicPlansResponse(request(), {
      env: { ...env, EVA_PATIENT_PUBLIC_PLANS_NOINDEX: "true" },
      fetchImpl: vi.fn(async () => Response.json(catalog)),
    });
    expect((await response.json()).noindex).toBe(true);
  });

  it("fails closed without config or when the database fails", async () => {
    expect(
      (await createPatientPublicPlansResponse(request(), { env: {}, fetchImpl: vi.fn() })).status,
    ).toBe(503);
    const failed = await createPatientPublicPlansResponse(request(), {
      env,
      fetchImpl: vi.fn(async () => new Response("boom", { status: 500 })),
    });
    expect(failed.status).toBe(503);
    expect(failed.headers.get("cache-control")).toBe("no-store, max-age=0");
  });
});
