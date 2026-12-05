import { execFileSync } from "node:child_process";
import { copyFileSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { describe, expect, it } from "vitest";
import {
  annualAdjustmentRateBasisPoints,
  applyAnnualAdjustment,
  buildPlanPricingComponents,
  calculatePlanQuote,
  calculateQuote,
  EXAMPLE_LABEL,
  listPendingClientFields,
  PENDING_CLIENT,
  PendingClientDecisionError,
  PlanRuleViolationError,
  resolveAnnualAdjustmentRules,
  summarizePlanQuote,
  type PlanLifeInput,
  type PlanLifeRole,
  type PlanQuoteSummary,
} from "../src/pricing.js";
import type { ProductCode } from "../src/types.js";
import { validateJsonSchema } from "./support/json-schema-subset.js";

/**
 * Confere os arquivos de regras de negócio versionados:
 * - config/business-rules-v2.schema.json (compartilhado com Celomar e EVA Flow);
 * - config/tenants/luto-cruzeiro/business-rules.json e
 *   config/luto-cruzeiro/business-rules.v1.json (mesmo planRules);
 * - config/golden-tests/luto-cruzeiro.json (mesma conta de scripts/run-golden-tests.mjs);
 * - config/luto-cruzeiro/golden-pricing-cases.json (exemplos e, depois, valores reais).
 */

type JsonRecord = Record<string, unknown>;

function isRecord(value: unknown): value is JsonRecord {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

function readConfig(relative: string): unknown {
  return JSON.parse(readFileSync(new URL(`../../../config/${relative}`, import.meta.url), "utf8"));
}

function record(value: unknown, label: string): JsonRecord {
  if (!isRecord(value)) throw new Error(`${label} deveria ser um objeto.`);
  return value;
}

function at(value: unknown, path: string): unknown {
  return path
    .split(".")
    .reduce<unknown>((node, key) => (isRecord(node) ? node[key] : undefined), value);
}

function deepMerge(base: unknown, patch: unknown): unknown {
  if (isRecord(base) && isRecord(patch)) {
    const merged: JsonRecord = { ...base };
    for (const [key, value] of Object.entries(patch)) merged[key] = deepMerge(base[key], value);
    return merged;
  }
  return structuredClone(patch);
}

/** planRules com cada bloco `example` aplicado sobre a sua seção (só para testes). */
function withExampleValues(planRules: JsonRecord): JsonRecord {
  const merged: JsonRecord = {};
  for (const [key, section] of Object.entries(planRules)) {
    if (isRecord(section) && isRecord(section.example)) {
      const { example, ...rules } = section;
      const { label: _label, ...values } = record(example, `${key}.example`);
      merged[key] = deepMerge(rules, values);
    } else {
      merged[key] = section;
    }
  }
  return merged;
}

const schema = record(readConfig("business-rules-v2.schema.json"), "schema");
const planRulesSchema = { $ref: "#/$defs/planRules" };
const lutoRules = record(readConfig("tenants/luto-cruzeiro/business-rules.json"), "regras v2");
const lutoV1 = record(readConfig("luto-cruzeiro/business-rules.v1.json"), "regras v1");
const planRules = record(lutoRules.planRules, "planRules");
const examplePlanRules = withExampleValues(planRules);
const pendingFields = listPendingClientFields(planRules);
const POLICY_DEFINED = "DEFINIDO_EM_PLANRULES";

describe("esquema business-rules-v2", () => {
  const tenantSlugs = readdirSync(new URL("../../../config/tenants/", import.meta.url));

  it.each(tenantSlugs)("aceita config/tenants/%s/business-rules.json", (slug) => {
    const rules = readConfig(`tenants/${slug}/business-rules.json`);
    expect(validateJsonSchema(schema, rules)).toEqual([]);
  });

  it("continua aceitando arquivos sem planRules (Celomar e EVA Flow não mudam)", () => {
    const celomar = record(readConfig("tenants/celomar-patrimonio/business-rules.json"), "celomar");
    expect(celomar.planRules).toBeUndefined();
    const minimal = {
      schemaVersion: 2,
      tenantSlug: "novo",
      status: "DRAFT",
      receivables: {},
      delinquency: { lateFeeBasisPoints: "PER_CHARGE" },
      notifications: {},
      productionBlocked: true,
    };
    expect(validateJsonSchema(schema, minimal)).toEqual([]);
  });

  it("recusa multa acima de 2% e marcador de pendência diferente de PENDENTE_CLIENTE", () => {
    const tooHighFee = deepMerge(planRules, { lateCharges: { lateFeeBasisPoints: 201 } });
    expect(validateJsonSchema(schema, tooHighFee, planRulesSchema)).not.toEqual([]);
    const tooHighSuggestion = deepMerge(planRules, {
      lateCharges: { suggestion: { lateFeeBasisPoints: 300 } },
    });
    expect(validateJsonSchema(schema, tooHighSuggestion, planRulesSchema)).not.toEqual([]);
    const wrongMarker = deepMerge(planRules, {
      pricing: { adhesion: { installments: "PENDING" } },
    });
    expect(validateJsonSchema(schema, wrongMarker, planRulesSchema)).not.toEqual([]);
    const typo = deepMerge(planRules, { pricing: { adhesion: { instalments: 10 } } });
    expect(validateJsonSchema(schema, typo, planRulesSchema)).not.toEqual([]);
  });

  it("aceita os blocos example aplicados (o formato de resposta é válido)", () => {
    expect(validateJsonSchema(schema, examplePlanRules, planRulesSchema)).toEqual([]);
  });

  it("aceita idade por parentesco pendente em um só parentesco", () => {
    const partial = deepMerge(planRules, {
      dependents: { maxAgeYearsByRelationship: { CHILD: PENDING_CLIENT, SPOUSE: 99 } },
    });
    expect(validateJsonSchema(schema, partial, planRulesSchema)).toEqual([]);
    const wrong = deepMerge(planRules, {
      dependents: { maxAgeYearsByRelationship: { CHILD: "PENDING" } },
    });
    expect(validateJsonSchema(schema, wrong, planRulesSchema)).not.toEqual([]);
  });
});

describe("regras da Luto (planRules)", () => {
  it("tem todas as seções da frente L4", () => {
    expect(Object.keys(planRules)).toEqual(
      expect.arrayContaining([
        "pricing",
        "dependents",
        "waitingPeriods",
        "coverage",
        "annualAdjustment",
        "lateCharges",
        "delinquencyPolicy",
        "cancellation",
        "paymentOptions",
        "commission",
        "split",
      ]),
    );
  });

  it("rotula todo bloco example como EXEMPLO_ILUSTRATIVO", () => {
    expect(at(planRules, "markers.example")).toBe(EXAMPLE_LABEL);
    for (const [key, section] of Object.entries(planRules)) {
      if (key !== "markers" && isRecord(section) && section.example !== undefined) {
        expect(at(section, "example.label"), key).toBe(EXAMPLE_LABEL);
      }
    }
  });

  it("v1 e v2 têm exatamente o mesmo planRules", () => {
    expect(lutoV1.planRules).toEqual(planRules);
    expect(validateJsonSchema(schema, lutoV1.planRules, planRulesSchema)).toEqual([]);
  });

  it("mantém a produção bloqueada enquanto houver PENDENTE_CLIENTE", () => {
    if (pendingFields.length > 0) {
      expect(lutoRules.productionBlocked).toBe(true);
      expect(lutoV1.productionBlocked).toBe(true);
      expect(lutoRules.status).toBe("DRAFT");
    }
  });

  it("mantém divisão do pagamento desligada e telemedicina pós-paga pela EVA (decisão do dono)", () => {
    expect(at(planRules, "split.enabled")).toBe(false);
    expect(at(lutoRules, "split.enabled")).toBe(false);
    expect(at(planRules, "pricing.telemedicine.partnerBilling.model")).toBe(
      "POSTPAID_PER_ACTIVE_LIFE",
    );
    expect(at(planRules, "pricing.telemedicine.partnerBilling.automaticSplit")).toBe(false);
    expect(at(planRules, "paymentOptions.gateway.provider")).toBe("ASAAS");
  });

  it("os resumos antigos do arquivo v2 batem com planRules", () => {
    const same: Array<[string, string]> = [
      ["vertical.funeral.holderBillable", "pricing.billedPeople.primaryHolder"],
      ["vertical.funeral.secondaryHolderBillable", "pricing.billedPeople.secondaryHolder"],
      ["vertical.funeral.dependentsBillable", "pricing.billedPeople.dependents"],
      ["vertical.funeral.adhesionInstallments", "pricing.adhesion.installments"],
      ["vertical.funeral.maintenanceBasis", "pricing.maintenance.base"],
      ["vertical.funeral.waitingPeriodDays", "waitingPeriods.byBenefitDays.FUNERAL_ASSISTANCE"],
      ["vertical.telemedicine.pricePerLifeCents", "pricing.telemedicine.customerPricePerLifeCents"],
      ["delinquency.graceDays", "lateCharges.graceDays"],
      ["delinquency.lateFeeBasisPoints", "lateCharges.lateFeeBasisPoints"],
      ["delinquency.lateInterestMonthlyBasisPoints", "lateCharges.lateInterestMonthlyBasisPoints"],
      ["commissions.validationDays", "commission.payout.validationDays"],
      ["commissions.reverseOnRefund", "commission.reversal.onRefund"],
      ["split.enabled", "split.enabled"],
      ["split.status", "split.status"],
      ["split.roundingRecipient", "split.roundingRecipient"],
    ];
    for (const [summary, detail] of same) {
      expect(at(lutoRules, summary), `${summary} = planRules.${detail}`).toEqual(
        at(planRules, detail),
      );
    }
    const policies: Array<[string, string]> = [
      ["vertical.funeral.coverageArea", "coverage.area"],
      ["commissions.mode", "commission"],
    ];
    for (const [summary, detail] of policies) {
      const pending = listPendingClientFields(at(planRules, detail)).length > 0;
      expect(at(lutoRules, summary), summary).toBe(pending ? PENDING_CLIENT : POLICY_DEFINED);
    }
  });

  it("os resumos antigos do arquivo v1 batem com planRules", () => {
    const same: Array<[string, string]> = [
      ["funeral.billPrimaryHolder", "pricing.billedPeople.primaryHolder"],
      ["funeral.billSecondaryHolder", "pricing.billedPeople.secondaryHolder"],
      ["funeral.billDependents", "pricing.billedPeople.dependents"],
      ["funeral.adhesionInstallments", "pricing.adhesion.installments"],
      ["funeral.maintenanceStarts", "pricing.maintenance.startsAt"],
      ["funeral.maintenanceBasis", "pricing.maintenance.base"],
      ["funeral.waitingPeriodDays", "waitingPeriods.byBenefitDays.FUNERAL_ASSISTANCE"],
      [
        "telemedicine.channelPriceCents",
        "pricing.telemedicine.partnerBilling.pricePerActiveLifeCents",
      ],
      ["commission.reversalOnRefund", "commission.reversal.onRefund"],
      ["split.funeral", "split.status"],
      ["split.telemedicine", "split.status"],
    ];
    for (const [summary, detail] of same) {
      expect(at(lutoV1, summary), `${summary} = planRules.${detail}`).toEqual(
        at(planRules, detail),
      );
    }
    const policies: Array<[string, string]> = [
      ["funeral.delinquencyPolicy", "delinquencyPolicy"],
      ["telemedicine.suspensionPolicy", "delinquencyPolicy.suspendTelemedicineAfterDays"],
      ["commission.funeral", "commission.byProduct.FUNERAL"],
      ["commission.telemedicine", "commission.byProduct.TELEMEDICINE"],
    ];
    for (const [summary, detail] of policies) {
      const pending = listPendingClientFields(at(planRules, detail)).length > 0;
      expect(at(lutoV1, summary), summary).toBe(pending ? PENDING_CLIENT : POLICY_DEFINED);
    }
  });

  it("conteúdo da Cruzeiro (planRules, Pedro Fuss) não aparece nas regras de outros clientes", () => {
    const tenantSlugs = readdirSync(new URL("../../../config/tenants/", import.meta.url));
    for (const slug of tenantSlugs.filter((name) => name !== "luto-cruzeiro")) {
      const raw = readFileSync(
        new URL(`../../../config/tenants/${slug}/business-rules.json`, import.meta.url),
        "utf8",
      );
      expect(raw, slug).not.toMatch(/planRules|PEDRO_FUSS|Pedro Fuss|Cruzeiro/u);
    }
  });

  it.each(["plans", "assets"])(
    "scripts/new-tenant.mjs (--product=%s) não leva o conteúdo da Cruzeiro",
    (product) => {
      const root = new URL("../../../", import.meta.url);
      const work = mkdtempSync(path.join(tmpdir(), "l4-new-tenant-"));
      try {
        for (const file of [
          "tenants/_template.json",
          "tenants/luto-cruzeiro.json",
          "tenants/celomar-patrimonio.json",
          "config/tenants/luto-cruzeiro/business-rules.json",
          "config/tenants/celomar-patrimonio/business-rules.json",
        ]) {
          mkdirSync(path.dirname(path.join(work, file)), { recursive: true });
          copyFileSync(new URL(file, root), path.join(work, file));
        }
        execFileSync(
          process.execPath,
          [
            fileURLToPath(new URL("scripts/new-tenant.mjs", root)),
            "cliente-teste",
            "Cliente Teste",
            "admin@exemplo.test",
            `--product=${product}`,
          ],
          { cwd: work, stdio: "pipe" },
        );
        const raw = readFileSync(
          path.join(work, "config/tenants/cliente-teste/business-rules.json"),
          "utf8",
        );
        expect(raw).not.toMatch(/planRules|PEDRO_FUSS|Pedro Fuss|Cruzeiro|luto-cruzeiro/u);
        const generated = record(JSON.parse(raw), "regras geradas");
        expect(generated.tenantSlug).toBe("cliente-teste");
        expect(generated.productionBlocked).toBe(true);
        expect(validateJsonSchema(schema, generated)).toEqual([]);
      } finally {
        rmSync(work, { recursive: true, force: true });
      }
    },
  );
});

interface RunnerScenario {
  code: string;
  label?: string;
  inputs: {
    lives: number;
    adhesionPerLifeCents: number;
    installments: number;
    maintenanceBasisPoints: number;
    telemedicinePerLifeCents: number;
  };
  expected: Record<string, number>;
}

describe("config/golden-tests/luto-cruzeiro.json (mesma conta do run-golden-tests)", () => {
  const suite = record(readConfig("golden-tests/luto-cruzeiro.json"), "golden");
  const scenarios = suite.scenarios as RunnerScenario[];

  it("é marcado como exemplo", () => {
    expect(suite.valuesAreExamples).toBe(true);
    for (const scenario of scenarios) expect(scenario.label, scenario.code).toBe(EXAMPLE_LABEL);
  });

  it.each(scenarios.map((scenario) => [scenario.code, scenario] as const))(
    "%s confere no motor de preço",
    (_code, scenario) => {
      const { inputs } = scenario;
      const telemedicine = inputs.telemedicinePerLifeCents > 0;
      const allRoles: PlanLifeRole[] = ["PRIMARY_HOLDER", "SECONDARY_HOLDER", "DEPENDENT"];
      const quote = calculateQuote(
        buildPlanPricingComponents({
          funeral: {
            billedRoles: allRoles,
            adhesionPerLifeCents: BigInt(inputs.adhesionPerLifeCents),
            adhesionInstallments: inputs.installments,
            maintenanceBasisPoints: inputs.maintenanceBasisPoints,
            maintenanceStartsAt: "WITH_FIRST_ADHESION_INSTALLMENT",
          },
          telemedicine: telemedicine
            ? {
                pricePerLifeCents: BigInt(inputs.telemedicinePerLifeCents),
                eligibleRoles: allRoles,
                maxLivesPerContract: null,
              }
            : null,
          dependentInclusionFeeCents: null,
        }),
        {
          beneficiaries: [],
          selectedComponentCodes: [],
          quantityOverrides: {
            FUNERAL_ADHESION: inputs.lives,
            TELEMEDICINE_MONTHLY: telemedicine ? inputs.lives : 0,
          },
        },
      );
      const summary = summarizePlanQuote(quote, "WITH_FIRST_ADHESION_INSTALLMENT");
      const actual: Record<string, number> = {
        adhesionTotalCents: Number(summary.adhesionTotalCents),
        firstInstallmentCents: Number(summary.adhesionInstallmentCents),
        maintenanceCents: Number(summary.maintenanceMonthlyCents),
        ...(telemedicine ? { telemedicineCents: Number(summary.telemedicineMonthlyCents) } : {}),
        firstCycleCents: Number(summary.firstCycleCents),
      };
      expect(actual).toEqual(scenario.expected);
      expect(quote.grandFirstCycleCents).toBe(summary.firstCycleCents);
    },
  );
});

interface PricingCase {
  code: string;
  exampleOnly?: boolean;
  lives: number;
  products: ProductCode[];
  composition: PlanLifeInput[];
  existingDependents?: number;
  existingTelemedicineLives?: number;
  ruleOverrides?: JsonRecord;
  expectedFirstCycleCents?: number | null;
  expectedRecurringCents?: number | null;
  exampleExpected: { label: string; violations?: string[] } & Partial<
    Record<keyof PlanQuoteSummary, number>
  >;
}

interface AdjustmentCase {
  code: string;
  exampleOnly?: boolean;
  ruleOverrides?: JsonRecord;
  amountCents: number;
  indexRateBasisPoints?: number;
  expectedCents?: number | null;
  exampleExpectedCents: number;
}

const SUMMARY_KEYS = [
  "adhesionTotalCents",
  "adhesionInstallmentCents",
  "adhesionLastInstallmentCents",
  "maintenanceMonthlyCents",
  "telemedicineMonthlyCents",
  "oneTimeCents",
  "firstCycleCents",
  "monthlyDuringAdhesionCents",
  "monthlyAfterAdhesionCents",
] as const;

describe("config/luto-cruzeiro/golden-pricing-cases.json", () => {
  const golden = record(readConfig("luto-cruzeiro/golden-pricing-cases.json"), "casos");
  const referenceDate = String(golden.referenceDate);
  const cases = golden.cases as PricingCase[];
  const adjustmentCases = golden.adjustmentCases as AdjustmentCase[];

  function quote(rules: unknown, item: PricingCase) {
    return calculatePlanQuote(rules, {
      products: item.products,
      lives: item.composition,
      referenceDate,
      existingDependents: item.existingDependents,
      existingTelemedicineLives: item.existingTelemedicineLives,
    });
  }

  it("cada caso tem a quantidade de vidas declarada", () => {
    for (const item of cases) expect(item.composition, item.code).toHaveLength(item.lives);
  });

  it.each(cases.map((item) => [item.code, item] as const))(
    "%s com os valores de exemplo",
    (_code, item) => {
      expect(item.exampleExpected.label).toBe(EXAMPLE_LABEL);
      const rules = item.ruleOverrides
        ? deepMerge(examplePlanRules, item.ruleOverrides)
        : examplePlanRules;
      if (item.exampleExpected.violations) {
        let error: unknown;
        try {
          quote(rules, item);
        } catch (caught) {
          error = caught;
        }
        expect(error).toBeInstanceOf(PlanRuleViolationError);
        expect((error as PlanRuleViolationError).issues.map((issue) => issue.code)).toEqual(
          item.exampleExpected.violations,
        );
        return;
      }
      const { summary } = quote(rules, item);
      const actual = Object.fromEntries(SUMMARY_KEYS.map((key) => [key, Number(summary[key])]));
      const expected = Object.fromEntries(
        SUMMARY_KEYS.map((key) => [key, item.exampleExpected[key]]),
      );
      expect(actual).toEqual(expected);
    },
  );

  it.each(cases.filter((item) => !item.exampleOnly).map((item) => [item.code, item] as const))(
    "%s com os valores reais do cliente (null enquanto pendente)",
    (_code, item) => {
      let summary: PlanQuoteSummary | undefined;
      try {
        summary = quote(planRules, item).summary;
      } catch (error) {
        if (!(error instanceof PendingClientDecisionError)) throw error;
      }
      if (summary === undefined) {
        expect(item.expectedFirstCycleCents).toBeNull();
        expect(item.expectedRecurringCents).toBeNull();
        return;
      }
      expect(Number(summary.firstCycleCents)).toBe(item.expectedFirstCycleCents);
      expect(Number(summary.monthlyAfterAdhesionCents)).toBe(item.expectedRecurringCents);
    },
  );

  it.each(adjustmentCases.map((item) => [item.code, item] as const))(
    "reajuste %s",
    (_code, item) => {
      const exampleRules = resolveAnnualAdjustmentRules(
        item.ruleOverrides
          ? deepMerge(examplePlanRules, { annualAdjustment: item.ruleOverrides })
          : examplePlanRules,
      );
      const rate = annualAdjustmentRateBasisPoints(exampleRules, item.indexRateBasisPoints);
      expect(Number(applyAnnualAdjustment(BigInt(item.amountCents), rate))).toBe(
        item.exampleExpectedCents,
      );
      if (item.exampleOnly) return;
      let realRate: number | undefined;
      try {
        realRate = annualAdjustmentRateBasisPoints(
          resolveAnnualAdjustmentRules(planRules),
          item.indexRateBasisPoints,
        );
      } catch (error) {
        if (!(error instanceof PendingClientDecisionError)) throw error;
      }
      if (realRate === undefined) {
        expect(item.expectedCents).toBeNull();
      } else {
        expect(Number(applyAnnualAdjustment(BigInt(item.amountCents), realRate))).toBe(
          item.expectedCents,
        );
      }
    },
  );

  it("com as regras reais de hoje, a cotação recusa e lista o que falta responder", () => {
    let error: unknown;
    try {
      calculatePlanQuote(planRules, {
        products: ["FUNERAL", "TELEMEDICINE"],
        lives: [{ personId: "titular", role: "PRIMARY_HOLDER" }],
        referenceDate,
      });
    } catch (caught) {
      error = caught;
    }
    if (pendingFields.length === 0) {
      expect(error).toBeUndefined();
      return;
    }
    expect(error).toBeInstanceOf(PendingClientDecisionError);
    const paths = (error as PendingClientDecisionError).paths;
    expect(paths.every((path) => pendingFields.includes(path))).toBe(true);
    expect(paths).toContain("planRules.pricing.adhesion.perLifeCents");
  });
});
