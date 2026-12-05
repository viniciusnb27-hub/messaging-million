import { describe, expect, it } from "vitest";
import {
  annualAdjustmentNoticeDate,
  annualAdjustmentRateBasisPoints,
  applyAnnualAdjustment,
  calculatePlanQuote,
  calculateQuote,
  CDC_MAX_LATE_FEE_BASIS_POINTS,
  firstAnnualAdjustmentDate,
  listPendingClientFields,
  PENDING_CLIENT,
  PendingClientDecisionError,
  PlanRuleViolationError,
  resolveAnnualAdjustmentRules,
  resolveFuneralPricingRules,
  resolvePlanLateChargeRules,
  type PlanAnnualAdjustmentRules,
  type PlanLifeInput,
  type PricingComponent,
} from "../src/pricing.js";

/**
 * Regras fictícias, só para os testes do motor. Os valores repetem os de
 * demonstração de tests/pricing.test.ts; não são preços da Cruzeiro do Sul.
 */
function answeredRules(): Record<string, unknown> {
  return {
    pricing: {
      billedPeople: { primaryHolder: true, secondaryHolder: true, dependents: true },
      adhesion: { perLifeCents: 50_000, installments: 10 },
      maintenance: {
        basisPoints: 100,
        base: "ADHESION_TOTAL",
        startsAt: "WITH_FIRST_ADHESION_INSTALLMENT",
      },
      telemedicine: {
        customerPricePerLifeCents: 3_990,
        eligibleRoles: ["PRIMARY_HOLDER", "SECONDARY_HOLDER", "DEPENDENT"],
        maxLivesPerContract: null,
      },
    },
    dependents: {
      acceptedRelationships: ["SPOUSE", "CHILD"],
      maxDependents: 3,
      maxAgeYears: null,
      maxAgeYearsByRelationship: { CHILD: 21 },
      inclusionFeeCents: 2_500,
      requiresBirthDate: true,
    },
    annualAdjustment: {
      index: "IPCA",
      fixedRateBasisPoints: null,
      month: "CONTRACT_ANNIVERSARY",
      noticeDays: 30,
      appliesTo: ["MAINTENANCE", "TELEMEDICINE"],
      negativeIndex: "KEEP_PRICE",
    },
    lateCharges: { lateFeeBasisPoints: 200, lateInterestMonthlyBasisPoints: 100, graceDays: 0 },
  };
}

function withValue(
  rules: Record<string, unknown>,
  path: string,
  value: unknown,
): Record<string, unknown> {
  const copy = structuredClone(rules);
  const keys = path.split(".");
  const last = keys.pop() as string;
  let node: Record<string, unknown> = copy;
  for (const key of keys) node = node[key] as Record<string, unknown>;
  node[last] = value;
  return copy;
}

const holder: PlanLifeInput = { personId: "titular", role: "PRIMARY_HOLDER" };
const child: PlanLifeInput = {
  personId: "filho",
  role: "DEPENDENT",
  relationship: "CHILD",
  birthDate: "2015-05-10",
};
const referenceDate = "2026-10-17";

describe("cotação a partir de planRules", () => {
  it("dá o mesmo resultado do calculateQuote com componentes feitos à mão", () => {
    const components: PricingComponent[] = [
      {
        id: "00000000-0000-4000-8000-000000000001",
        code: "FUNERAL_ADHESION",
        productCode: "FUNERAL",
        label: "Adesão por vida",
        type: "INSTALLMENT_PER_PERSON",
        amountCents: 50_000n,
        installments: 10,
        selectedByDefault: true,
        required: true,
      },
      {
        id: "00000000-0000-4000-8000-000000000002",
        code: "FUNERAL_MAINTENANCE",
        productCode: "FUNERAL",
        label: "Manutenção",
        type: "RECURRING_PERCENTAGE_OF_BASE",
        basisPoints: 100,
        baseComponentCode: "FUNERAL_ADHESION",
        selectedByDefault: true,
        required: true,
      },
      {
        id: "00000000-0000-4000-8000-000000000003",
        code: "TELEMEDICINE_MONTHLY",
        productCode: "TELEMEDICINE",
        label: "Telemedicina por vida",
        type: "RECURRING_PER_PERSON",
        amountCents: 3_990n,
        selectedByDefault: true,
        required: false,
        appliesToRoles: ["TELEMEDICINE_BENEFICIARY"],
      },
    ];
    const manual = calculateQuote(components, {
      beneficiaries: [
        {
          personId: "p1",
          roles: ["PRIMARY_HOLDER", "TELEMEDICINE_BENEFICIARY"],
          billable: true,
          funeralCovered: true,
          telemedicineCovered: true,
        },
        {
          personId: "p2",
          roles: ["DEPENDENT", "TELEMEDICINE_BENEFICIARY"],
          billable: true,
          funeralCovered: true,
          telemedicineCovered: true,
        },
      ],
      selectedComponentCodes: ["TELEMEDICINE_MONTHLY"],
    });

    const plan = calculatePlanQuote(answeredRules(), {
      products: ["FUNERAL", "TELEMEDICINE"],
      lives: [holder, child],
      referenceDate,
    });

    expect(plan.quote.installmentTotalCents).toBe(manual.installmentTotalCents);
    expect(plan.quote.recurringTotalCents).toBe(manual.recurringTotalCents);
    expect(plan.quote.grandFirstCycleCents).toBe(manual.grandFirstCycleCents);
    expect(plan.summary.firstCycleCents).toBe(18_980n);
    expect(plan.summary.monthlyAfterAdhesionCents).toBe(8_980n);
  });

  it("recusa calcular com PENDENTE_CLIENTE e lista todos os campos pendentes", () => {
    let rules = withValue(answeredRules(), "pricing.adhesion.perLifeCents", PENDING_CLIENT);
    rules = withValue(rules, "pricing.telemedicine.customerPricePerLifeCents", PENDING_CLIENT);
    rules = withValue(rules, "dependents.acceptedRelationships", PENDING_CLIENT);

    let error: unknown;
    try {
      calculatePlanQuote(rules, {
        products: ["FUNERAL", "TELEMEDICINE"],
        lives: [holder, child],
        referenceDate,
      });
    } catch (caught) {
      error = caught;
    }
    expect(error).toBeInstanceOf(PendingClientDecisionError);
    expect((error as PendingClientDecisionError).paths).toEqual([
      "planRules.pricing.adhesion.perLifeCents",
      "planRules.pricing.telemedicine.customerPricePerLifeCents",
      "planRules.dependents.acceptedRelationships",
    ]);
  });

  it("só lê o que o pedido usa: telemedicina sozinha não depende do preço do funeral", () => {
    const rules = withValue(answeredRules(), "pricing.adhesion.perLifeCents", PENDING_CLIENT);
    const plan = calculatePlanQuote(rules, {
      products: ["TELEMEDICINE"],
      lives: [holder],
      referenceDate,
    });
    expect(plan.summary.firstCycleCents).toBe(3_990n);
    expect(plan.summary.adhesionTotalCents).toBe(0n);
  });

  it("titular sem adesão continua com telemedicina por vida", () => {
    const rules = withValue(answeredRules(), "pricing.billedPeople.primaryHolder", false);
    const plan = calculatePlanQuote(rules, {
      products: ["FUNERAL", "TELEMEDICINE"],
      lives: [holder, child],
      referenceDate,
    });
    expect(plan.counts).toEqual({ adhesionLives: 1, telemedicineLives: 2, inclusionFeeLives: 0 });
    expect(plan.summary.adhesionTotalCents).toBe(50_000n);
    expect(plan.summary.telemedicineMonthlyCents).toBe(7_980n);
  });

  it("manutenção depois da adesão fica fora do 1º ciclo", () => {
    const rules = withValue(answeredRules(), "pricing.maintenance.startsAt", "AFTER_ADHESION_PAID");
    const plan = calculatePlanQuote(rules, {
      products: ["FUNERAL"],
      lives: [holder],
      referenceDate,
    });
    expect(plan.summary.firstCycleCents).toBe(5_000n);
    expect(plan.summary.monthlyDuringAdhesionCents).toBe(5_000n);
    expect(plan.summary.monthlyAfterAdhesionCents).toBe(500n);
    // calculateQuote não conhece startsAt; a cotação devolvida já sai igual ao resumo.
    expect(plan.quote.grandFirstCycleCents).toBe(plan.summary.firstCycleCents);
    expect(plan.quote.recurringTotalCents).toBe(500n);
  });

  it("cobra a taxa de inclusão só do dependente incluído depois", () => {
    const plan = calculatePlanQuote(answeredRules(), {
      products: ["FUNERAL"],
      lives: [{ ...child, addedAfterStart: true }],
      referenceDate,
      existingDependents: 2,
    });
    expect(plan.summary.oneTimeCents).toBe(2_500n);
    expect(plan.summary.firstCycleCents).toBe(5_000n + 500n + 2_500n);
  });

  it("recusa dependente fora das regras", () => {
    const lives: PlanLifeInput[] = [
      holder,
      holder,
      { personId: "irmao", role: "DEPENDENT", relationship: "SIBLING", birthDate: "1990-01-01" },
      {
        personId: "filho-maior",
        role: "DEPENDENT",
        relationship: "CHILD",
        birthDate: "2004-01-10",
      },
      { personId: "sem-data", role: "DEPENDENT", relationship: "SPOUSE" },
      { personId: "sem-parentesco", role: "DEPENDENT", birthDate: "2010-01-01" },
      { personId: "titular-depois", role: "SECONDARY_HOLDER", addedAfterStart: true },
    ];
    let error: unknown;
    try {
      calculatePlanQuote(answeredRules(), { products: ["FUNERAL"], lives, referenceDate });
    } catch (caught) {
      error = caught;
    }
    expect(error).toBeInstanceOf(PlanRuleViolationError);
    expect((error as PlanRuleViolationError).issues.map((issue) => issue.code).sort()).toEqual(
      [
        "ADDED_AFTER_START_NOT_DEPENDENT",
        "AGE_ABOVE_LIMIT",
        "BIRTH_DATE_REQUIRED",
        "DUPLICATE_HOLDER",
        "DUPLICATE_PERSON",
        "RELATIONSHIP_NOT_ACCEPTED",
        "RELATIONSHIP_REQUIRED",
        "TOO_MANY_DEPENDENTS",
      ].sort(),
    );
  });

  it("idade máxima vale até o dia do aniversário (inclusive)", () => {
    const rules = answeredRules();
    const turns21 = { ...child, birthDate: "2005-10-17" };
    const turns22 = { ...child, birthDate: "2004-10-17" };
    expect(() =>
      calculatePlanQuote(rules, {
        products: ["FUNERAL"],
        lives: [holder, turns21],
        referenceDate,
      }),
    ).not.toThrow();
    expect(() =>
      calculatePlanQuote(rules, {
        products: ["FUNERAL"],
        lives: [holder, turns22],
        referenceDate,
      }),
    ).toThrow(PlanRuleViolationError);
  });

  function issueCodes(run: () => unknown): string[] {
    try {
      run();
    } catch (caught) {
      if (caught instanceof PlanRuleViolationError) {
        return caught.issues.map((issue) => issue.code).sort();
      }
      throw caught;
    }
    return [];
  }

  it("contrato novo precisa de titular; inclusão posterior não", () => {
    expect(
      issueCodes(() =>
        calculatePlanQuote(answeredRules(), {
          products: ["FUNERAL"],
          lives: [child],
          referenceDate,
        }),
      ),
    ).toEqual(["PRIMARY_HOLDER_REQUIRED"]);
    expect(
      issueCodes(() =>
        calculatePlanQuote(answeredRules(), {
          products: ["FUNERAL"],
          lives: [{ ...child, addedAfterStart: true }],
          referenceDate,
        }),
      ),
    ).toEqual([]);
  });

  it("avisa quando pedem telemedicina para quem não tem direito", () => {
    const rules = withValue(answeredRules(), "pricing.telemedicine.eligibleRoles", [
      "PRIMARY_HOLDER",
    ]);
    expect(
      issueCodes(() =>
        calculatePlanQuote(rules, {
          products: ["FUNERAL", "TELEMEDICINE"],
          lives: [holder, { ...child, telemedicine: true }],
          referenceDate,
        }),
      ),
    ).toEqual(["TELEMEDICINE_NOT_ELIGIBLE"]);
    // Sem pedir explicitamente, o dependente só fica fora da telemedicina.
    const plan = calculatePlanQuote(rules, {
      products: ["FUNERAL", "TELEMEDICINE"],
      lives: [holder, child],
      referenceDate,
    });
    expect(plan.counts.telemedicineLives).toBe(1);
    expect(
      issueCodes(() =>
        calculatePlanQuote(answeredRules(), {
          products: ["FUNERAL"],
          lives: [{ ...holder, telemedicine: true }],
          referenceDate,
        }),
      ),
    ).toEqual(["TELEMEDICINE_NOT_ELIGIBLE"]);
  });

  it("limite de idade pendente em um só parentesco entra na lista de pendências", () => {
    const rules = withValue(answeredRules(), "dependents.maxAgeYearsByRelationship", {
      CHILD: PENDING_CLIENT,
      SPOUSE: 99,
    });
    let error: unknown;
    try {
      calculatePlanQuote(rules, { products: ["FUNERAL"], lives: [holder, child], referenceDate });
    } catch (caught) {
      error = caught;
    }
    expect(error).toBeInstanceOf(PendingClientDecisionError);
    expect((error as PendingClientDecisionError).paths).toEqual([
      "planRules.dependents.maxAgeYearsByRelationship.CHILD",
    ]);
  });

  it("respeita o limite de vidas da telemedicina", () => {
    const rules = withValue(answeredRules(), "pricing.telemedicine.maxLivesPerContract", 2);
    expect(() =>
      calculatePlanQuote(rules, {
        products: ["TELEMEDICINE"],
        lives: [holder, child],
        referenceDate,
        existingTelemedicineLives: 1,
      }),
    ).toThrow(PlanRuleViolationError);
  });

  it("valida tipos dos campos respondidos", () => {
    const rules = withValue(answeredRules(), "pricing.adhesion.installments", "10");
    expect(() => resolveFuneralPricingRules(rules)).toThrow(
      "planRules.pricing.adhesion.installments: esperado inteiro entre 1 e 120.",
    );
  });
});

describe("listPendingClientFields", () => {
  it("ignora blocos de exemplo, sugestões e anotações", () => {
    expect(
      listPendingClientFields({
        pricing: {
          adhesion: { perLifeCents: PENDING_CLIENT, installments: 10 },
          notes: [PENDING_CLIENT],
          example: { label: "EXEMPLO_ILUSTRATIVO", perLifeCents: PENDING_CLIENT },
        },
        lateCharges: { suggestion: { lateFeeBasisPoints: PENDING_CLIENT } },
        list: [1, PENDING_CLIENT],
      }),
    ).toEqual(["planRules.pricing.adhesion.perLifeCents", "planRules.list[1]"]);
  });
});

describe("atraso do plano", () => {
  it("aceita multa até 2% e recusa acima do teto do CDC", () => {
    expect(CDC_MAX_LATE_FEE_BASIS_POINTS).toBe(200);
    expect(resolvePlanLateChargeRules(answeredRules())).toEqual({
      lateFeeBasisPoints: 200,
      lateInterestMonthlyBasisPoints: 100,
      graceDays: 0,
    });
    const rules = withValue(answeredRules(), "lateCharges.lateFeeBasisPoints", 250);
    expect(() => resolvePlanLateChargeRules(rules)).toThrow("teto de 2% do CDC");
  });
});

describe("reajuste anual", () => {
  const ipca: PlanAnnualAdjustmentRules = {
    index: "IPCA",
    fixedRateBasisPoints: null,
    month: "CONTRACT_ANNIVERSARY",
    noticeDays: 30,
    appliesTo: ["MAINTENANCE", "TELEMEDICINE"],
    negativeIndex: "KEEP_PRICE",
  };

  it("lê a regra de reajuste e exige taxa quando o índice é fixo", () => {
    expect(resolveAnnualAdjustmentRules(answeredRules())).toEqual(ipca);
    const fixedWithoutRate = withValue(answeredRules(), "annualAdjustment.index", "FIXED");
    expect(() => resolveAnnualAdjustmentRules(fixedWithoutRate)).toThrow(
      "obrigatório com index FIXED",
    );
  });

  it("calcula a taxa por índice, percentual fixo ou sem reajuste", () => {
    expect(annualAdjustmentRateBasisPoints(ipca, 450)).toBe(450);
    expect(annualAdjustmentRateBasisPoints(ipca, -120)).toBe(0);
    expect(annualAdjustmentRateBasisPoints({ ...ipca, negativeIndex: "REDUCE_PRICE" }, -120)).toBe(
      -120,
    );
    expect(
      annualAdjustmentRateBasisPoints({ ...ipca, index: "FIXED", fixedRateBasisPoints: 500 }),
    ).toBe(500);
    expect(annualAdjustmentRateBasisPoints({ ...ipca, index: "NONE" })).toBe(0);
    expect(() => annualAdjustmentRateBasisPoints(ipca)).toThrow("Informe o IPCA");
  });

  it("aplica o reajuste com arredondamento meio-para-cima", () => {
    expect(applyAnnualAdjustment(3_990n, 450)).toBe(4_170n);
    expect(applyAnnualAdjustment(2_500n, 450)).toBe(2_613n);
    expect(applyAnnualAdjustment(3_990n, -120)).toBe(3_942n);
    expect(applyAnnualAdjustment(3_990n, 0)).toBe(3_990n);
  });

  it("nunca reajusta antes de 12 meses de contrato", () => {
    expect(firstAnnualAdjustmentDate("2026-03-15", { month: "CONTRACT_ANNIVERSARY" })).toBe(
      "2027-03-15",
    );
    expect(firstAnnualAdjustmentDate("2026-03-15", { month: 3 })).toBe("2027-03-15");
    expect(firstAnnualAdjustmentDate("2026-03-15", { month: 7 })).toBe("2027-07-01");
    expect(firstAnnualAdjustmentDate("2026-03-15", { month: 1 })).toBe("2028-01-01");
    expect(firstAnnualAdjustmentDate("2024-02-29", { month: "CONTRACT_ANNIVERSARY" })).toBe(
      "2025-02-28",
    );
    expect(() => firstAnnualAdjustmentDate("2026-02-30", { month: 1 })).toThrow("data inexistente");
  });

  it("calcula o último dia para avisar o cliente", () => {
    expect(annualAdjustmentNoticeDate("2027-03-15", { noticeDays: 30 })).toBe("2027-02-13");
  });
});
