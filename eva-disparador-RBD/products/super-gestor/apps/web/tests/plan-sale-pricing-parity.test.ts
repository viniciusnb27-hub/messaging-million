import {
  calculateQuote as domainQuote,
  type PricingComponent as DomainComponent,
} from "@yatta/domain";
import { describe, expect, it } from "vitest";
import {
  calculateQuote as edgeQuote,
  type BeneficiaryInput,
  type PricingComponent as EdgeComponent,
} from "../../../supabase/functions/plan-sale/pricing";

/**
 * A Edge Function plan-sale usa uma cópia do motor de preço (o Deno não lê os
 * imports ".js" de packages/domain). Este teste garante que a cópia calcula
 * exatamente igual ao @yatta/domain em todos os tipos de componente.
 * Valores fictícios.
 */
const NOW = new Date("2026-10-17T12:00:00.000Z");

const holder: BeneficiaryInput = {
  personId: "p1",
  roles: ["PRIMARY_HOLDER", "TELEMEDICINE_BENEFICIARY"],
  billable: true,
  funeralCovered: true,
  telemedicineCovered: true,
};
const child: BeneficiaryInput = {
  personId: "p2",
  roles: ["DEPENDENT", "TELEMEDICINE_BENEFICIARY"],
  billable: true,
  funeralCovered: true,
  telemedicineCovered: true,
};
const spouse: BeneficiaryInput = {
  personId: "p3",
  roles: ["SECONDARY_HOLDER"],
  billable: true,
  funeralCovered: true,
  telemedicineCovered: false,
};
const grandparent: BeneficiaryInput = {
  personId: "p4",
  roles: ["DEPENDENT"],
  billable: false,
  funeralCovered: true,
  telemedicineCovered: false,
};

function component(
  code: string,
  type: EdgeComponent["type"],
  extra: Partial<EdgeComponent> = {},
): EdgeComponent {
  return {
    id: `id-${code}`,
    code,
    productCode: code.startsWith("TELE") ? "TELEMEDICINE" : "FUNERAL",
    label: code,
    type,
    selectedByDefault: false,
    required: false,
    ...extra,
  };
}

const allTypes: EdgeComponent[] = [
  component("ONE_FIXED", "ONE_TIME_FIXED", { amountCents: 12_345n, required: true }),
  component("ONE_PERSON", "ONE_TIME_PER_PERSON", {
    amountCents: 1_999n,
    appliesToRoles: ["PRIMARY_HOLDER", "DEPENDENT"],
    selectedByDefault: true,
  }),
  component("ADHESION", "INSTALLMENT_PER_PERSON", {
    amountCents: 50_001n,
    installments: 7,
    appliesToRoles: ["PRIMARY_HOLDER", "SECONDARY_HOLDER", "DEPENDENT"],
    required: true,
  }),
  component("MAINT_FIXED", "RECURRING_FIXED", { amountCents: 2_500n, required: true }),
  component("TELE_MONTHLY", "RECURRING_PER_PERSON", {
    amountCents: 3_990n,
    appliesToRoles: ["TELEMEDICINE_BENEFICIARY"],
    required: true,
  }),
  component("MAINT_PCT", "RECURRING_PERCENTAGE_OF_BASE", {
    basisPoints: 125,
    baseComponentCode: "ADHESION",
    required: true,
  }),
  component("ADDON_FIXED", "ADDON_FIXED", { amountCents: 990n }),
  component("ADDON_PERSON", "ADDON_PER_PERSON", { amountCents: 333n }),
  component("DISCOUNT_FIXED", "DISCOUNT_FIXED", { amountCents: 500n }),
  component("DISCOUNT_PCT", "DISCOUNT_PERCENTAGE", {
    basisPoints: 1_050,
    baseComponentCode: "MAINT_FIXED",
  }),
];

// Os tipos também batem: um componente da cópia serve direto no domínio.
const domainCompatible: DomainComponent[] = allTypes;

const scenarios: Array<{
  name: string;
  components: EdgeComponent[];
  beneficiaries: BeneficiaryInput[];
  selected: string[];
  overrides?: Record<string, number>;
}> = [
  {
    name: "catálogo de demonstração do provisionamento",
    components: [
      component("FUNERAL_ADHESION", "INSTALLMENT_PER_PERSON", {
        amountCents: 50_000n,
        installments: 10,
        appliesToRoles: ["PRIMARY_HOLDER", "SECONDARY_HOLDER", "DEPENDENT"],
        required: true,
        selectedByDefault: true,
      }),
      component("FUNERAL_MAINTENANCE", "RECURRING_PERCENTAGE_OF_BASE", {
        basisPoints: 100,
        baseComponentCode: "FUNERAL_ADHESION",
        required: true,
        selectedByDefault: true,
      }),
    ],
    beneficiaries: [holder, child, spouse],
    selected: [],
  },
  {
    name: "todos os tipos sem opcionais",
    components: allTypes,
    beneficiaries: [holder, child, spouse, grandparent],
    selected: [],
  },
  {
    name: "todos os tipos com opcionais e descontos",
    components: allTypes,
    beneficiaries: [holder, child, spouse, grandparent],
    selected: ["ADDON_FIXED", "ADDON_PERSON", "DISCOUNT_FIXED", "DISCOUNT_PCT"],
  },
  {
    name: "quantidade forçada",
    components: allTypes,
    beneficiaries: [holder],
    selected: ["ADDON_PERSON"],
    overrides: { ADDON_PERSON: 4, TELE_MONTHLY: 0 },
  },
  { name: "sem beneficiários", components: allTypes, beneficiaries: [], selected: [] },
];

describe("motor de preço da plan-sale igual ao @yatta/domain", () => {
  it.each(scenarios)("$name", ({ components, beneficiaries, selected, overrides }) => {
    const context = {
      beneficiaries,
      selectedComponentCodes: selected,
      ...(overrides ? { quantityOverrides: overrides } : {}),
    };
    const fromEdge = edgeQuote(components, context, NOW);
    const fromDomain = domainQuote(components, context, NOW);
    expect(fromEdge).toEqual(fromDomain);
    expect(fromEdge.lines.length).toBeGreaterThan(0);
  });

  it("cobre os dez tipos de componente do catálogo", () => {
    expect(new Set(domainCompatible.map((item) => item.type)).size).toBe(10);
  });

  it("os dois recusam o mesmo componente mal configurado", () => {
    const broken = [component("MAINT_PCT", "RECURRING_PERCENTAGE_OF_BASE", { required: true })];
    const context = { beneficiaries: [holder], selectedComponentCodes: [] };
    expect(() => edgeQuote(broken, context, NOW)).toThrow("requires baseComponentCode");
    expect(() => domainQuote(broken, context, NOW)).toThrow("requires baseComponentCode");
  });
});
