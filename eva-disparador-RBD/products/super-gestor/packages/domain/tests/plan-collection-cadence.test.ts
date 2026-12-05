import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";
import {
  COLLECTION_TEMPLATE_CODES,
  DEFAULT_COLLECTION_SETTINGS,
  DEFAULT_COLLECTION_STEPS,
  PLAN_COLLECTION_FORBIDDEN_WORDS,
  PLAN_COLLECTION_KIND,
  PLAN_COLLECTION_TEMPLATE_CODES,
  planCollectionDispatchKey,
  planCollectionMessageValues,
  planCollectionText,
  planMonthlyCollectionDispatches,
  renderCollectionTemplate,
  resolvePlanCollectionCadence,
  zonedTimeToUtc,
} from "../src/index.js";

/**
 * Régua das mensalidades do plano (frente H31). Lê o planRules versionado da
 * Luto e confere: tudo desligado enquanto pendente, textos do formato de
 * exemplo sem "parcela"/"veículo"/"aluguel", mesmo planejamento da régua das
 * parcelas e a régua de veículos intacta.
 */

type JsonRecord = Record<string, unknown>;

const luto = JSON.parse(
  readFileSync(
    new URL("../../../config/luto-cruzeiro/business-rules.v1.json", import.meta.url),
    "utf8",
  ),
) as { planRules: JsonRecord };
const section = luto.planRules.collectionCadence as JsonRecord;

/** planRules com o bloco example aplicado e a aprovação do dono (só para testes). */
function answered(approvedByOwner: boolean): JsonRecord {
  const { example, ...rules } = section;
  const { label: _label, ...values } = example as JsonRecord;
  const exampleMessages = (values.messages ?? {}) as JsonRecord;
  return {
    collectionCadence: {
      ...rules,
      ...values,
      messages: { ...(rules.messages as JsonRecord), ...exampleMessages },
      approvedByOwner,
    },
  };
}

function sp(date: string, hour: number, minute = 0): Date {
  return new Date(zonedTimeToUtc(date, hour, "America/Sao_Paulo").getTime() + minute * 60_000);
}

describe("régua das mensalidades: planRules da Luto", () => {
  it("nasce desligada: dias e textos pendentes do cliente, sem aprovação do dono", () => {
    expect(section.approvedByOwner).toBe(false);
    const cadence = resolvePlanCollectionCadence(luto.planRules);
    expect(cadence.approvedByOwner).toBe(false);
    expect(cadence.steps.map((step) => step.stepCode)).toEqual([
      "LEMBRETE_ANTES",
      "VENCE_HOJE",
      "ATRASO_PRIMEIRO_AVISO",
      "ATRASO_COM_TAREFA",
      "REVISAO_MANUAL",
    ]);
    for (const step of cadence.steps) {
      expect(step.enabled).toBe(false);
      expect(step.offsetDays).toBeNull();
      expect(step.pending).toEqual(
        expect.arrayContaining(["offsetDays", "enabled", "approvedByOwner"]),
      );
    }
    for (const code of PLAN_COLLECTION_TEMPLATE_CODES) {
      expect(cadence.messages[code]).toEqual({ subject: null, whatsapp: null, email: null });
    }
  });

  it("aprovação do dono sem os dias do cliente não liga nada", () => {
    const rules = { collectionCadence: { ...section, approvedByOwner: true } };
    expect(resolvePlanCollectionCadence(rules).steps.some((step) => step.enabled)).toBe(false);
  });

  it("com as respostas (formato do exemplo) e a aprovação, os cinco passos ligam", () => {
    const cadence = resolvePlanCollectionCadence(answered(true));
    expect(cadence.steps.filter((step) => step.enabled)).toHaveLength(5);
    expect(cadence.steps.map((step) => step.offsetDays)).toEqual([-3, 0, 1, 7, 15]);
    expect(resolvePlanCollectionCadence(answered(false)).steps.some((step) => step.enabled)).toBe(
      false,
    );
  });

  it("os textos de exemplo falam de mensalidade, plano e família, nunca de parcela ou veículo", () => {
    const cadence = resolvePlanCollectionCadence(answered(true));
    for (const code of PLAN_COLLECTION_TEMPLATE_CODES) {
      const message = cadence.messages[code];
      for (const text of [message.subject, message.whatsapp, message.email]) {
        expect(text, code).not.toBeNull();
        expect(text).not.toMatch(PLAN_COLLECTION_FORBIDDEN_WORDS);
        expect(text).not.toMatch(/celomar|placa|contrato de venda/iu);
      }
      expect(message.whatsapp).toMatch(/mensalidade/u);
      expect(message.whatsapp).toContain("{{plan.name}}");
    }
  });

  it("texto com parcela, veículo ou aluguel é recusado", () => {
    expect(planCollectionText("Sua parcela vence hoje")).toBeNull();
    expect(planCollectionText("Aluguel do veículo")).toBeNull();
    expect(planCollectionText("PENDENTE_CLIENTE")).toBeNull();
    expect(planCollectionText(" A mensalidade do plano vence hoje ")).toBe(
      "A mensalidade do plano vence hoje",
    );
  });

  it("monta a mensagem com o primeiro nome e o valor somado da mensalidade", () => {
    const cadence = resolvePlanCollectionCadence(answered(true));
    const text = renderCollectionTemplate(
      cadence.messages.PLAN_REMINDER_BEFORE_DUE.whatsapp ?? "",
      planCollectionMessageValues({
        customerDisplayName: "Maria da Silva",
        organizationName: "Funerária Exemplo",
        planName: "Plano funerário e Telemedicina",
        dueDate: "2026-11-10",
        daysLate: 0,
        originalCents: 18_980n,
        lateFeeCents: 0n,
        interestCents: 0n,
        updatedCents: 18_980n,
        portalBaseUrl: "https://portal.exemplo.test/",
      }),
    );
    expect(text).toContain("Olá, Maria!");
    expect(text).not.toContain("Silva");
    expect(text).toContain("Plano funerário e Telemedicina");
    expect(text).toContain("10/11/2026");
    expect(text).toContain("R$ 189,80");
    expect(text).toContain("https://portal.exemplo.test/segunda-via");
    expect(text).not.toContain("{{");
  });
});

describe("régua das mensalidades: planejamento", () => {
  const steps = resolvePlanCollectionCadence(answered(true)).steps;
  const fee = { customerAccountId: "familia-1", dueDate: "2026-11-10", open: true };

  it("lembrete 3 dias antes fica para as 8h quando a rotina roda de madrugada", () => {
    const planned = planMonthlyCollectionDispatches({
      now: sp("2026-11-07", 5),
      settings: DEFAULT_COLLECTION_SETTINGS,
      steps,
      monthlyFees: [fee],
      existingKeys: new Set(),
    });
    expect(planned).toHaveLength(1);
    expect(planned[0]).toMatchObject({
      customerAccountId: "familia-1",
      dueDate: "2026-11-10",
      cadenceKind: PLAN_COLLECTION_KIND,
      stepCode: "LEMBRETE_ANTES",
      status: "SCHEDULED",
      templateCode: "PLAN_REMINDER_BEFORE_DUE",
    });
    expect(planned[0].scheduledAt.toISOString()).toBe("2026-11-07T11:00:00.000Z");
  });

  it("não repete passo já agendado e pula o aviso cujo dia passou", () => {
    const planned = planMonthlyCollectionDispatches({
      now: sp("2026-11-17", 10),
      settings: DEFAULT_COLLECTION_SETTINGS,
      steps,
      monthlyFees: [fee],
      existingKeys: new Set([
        planCollectionDispatchKey("familia-1", "2026-11-10", "LEMBRETE_ANTES"),
      ]),
    });
    const byStep = Object.fromEntries(planned.map((item) => [item.stepCode, item]));
    expect(byStep.LEMBRETE_ANTES).toBeUndefined();
    expect(byStep.VENCE_HOJE).toMatchObject({ status: "SKIPPED", statusReason: "JANELA_PERDIDA" });
    expect(byStep.ATRASO_COM_TAREFA).toMatchObject({
      status: "SCHEDULED",
      action: "NOTIFY_AND_TASK",
    });
  });

  it("mensalidade paga ou régua pendente não agenda nada", () => {
    const base = {
      now: sp("2026-11-10", 10),
      settings: DEFAULT_COLLECTION_SETTINGS,
      existingKeys: new Set<string>(),
    };
    expect(
      planMonthlyCollectionDispatches({ ...base, steps, monthlyFees: [{ ...fee, open: false }] }),
    ).toEqual([]);
    expect(
      planMonthlyCollectionDispatches({
        ...base,
        steps: resolvePlanCollectionCadence(luto.planRules).steps,
        monthlyFees: [fee],
      }),
    ).toEqual([]);
  });

  it("régua de veículos continua a mesma e só para veículos", () => {
    expect(DEFAULT_COLLECTION_STEPS).toHaveLength(7);
    for (const step of DEFAULT_COLLECTION_STEPS) {
      expect(["INSTALLMENT", "WEEKLY_RENTAL"]).toContain(step.cadenceKind);
      if (step.templateCode) expect(COLLECTION_TEMPLATE_CODES).toContain(step.templateCode);
    }
    for (const code of PLAN_COLLECTION_TEMPLATE_CODES) {
      expect(COLLECTION_TEMPLATE_CODES as readonly string[]).not.toContain(code);
    }
  });
});
