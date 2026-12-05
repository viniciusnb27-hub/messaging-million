import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { describe, expect, it } from "vitest";
import {
  COLLECTION_TEMPLATES,
  COLLECTION_TEMPLATE_CODES,
  DEFAULT_COLLECTION_SETTINGS,
  DEFAULT_COLLECTION_STEPS,
  addDaysIso,
  collectionCadenceKindFor,
  collectionDispatchKey,
  collectionMessageValues,
  collectionStepCode,
  isWithinSendWindow,
  planCollectionDispatches,
  renderCollectionTemplate,
  stopCollectionAfterPayment,
  validateCollectionCadence,
  zonedParts,
  zonedTimeToUtc,
  type CollectionDispatchState,
  type CollectionInstallment,
  type PlannedCollectionDispatch,
} from "../src/index.js";

const settings = DEFAULT_COLLECTION_SETTINGS;
const steps = DEFAULT_COLLECTION_STEPS;

function sale(id: string, dueDate: string, extra: Partial<CollectionInstallment> = {}) {
  return {
    id,
    dueDate,
    status: "OPEN",
    frequency: "MONTHLY",
    originalAmountCents: 150_000n,
    paidAmountCents: 0n,
    ...extra,
  } satisfies CollectionInstallment;
}

function rental(id: string, dueDate: string, extra: Partial<CollectionInstallment> = {}) {
  return sale(id, dueDate, { frequency: "WEEKLY", originalAmountCents: 60_000n, ...extra });
}

/** Instante a partir da hora local de São Paulo (UTC-3). */
function sp(date: string, hour: number, minute = 0): Date {
  return new Date(zonedTimeToUtc(date, hour, "America/Sao_Paulo").getTime() + minute * 60_000);
}

function plan(now: Date, installments: CollectionInstallment[], existing: string[] = []) {
  return planCollectionDispatches({
    now,
    settings,
    steps,
    installments,
    existingKeys: new Set(existing),
  });
}

function byStep(items: PlannedCollectionDispatch[]) {
  return Object.fromEntries(items.map((item) => [item.stepCode, item]));
}

describe("régua de cobrança: datas e fuso", () => {
  it("usa a data local de São Paulo, não a data UTC", () => {
    // 01:30 UTC do dia 10 ainda é dia 9 em São Paulo.
    const instant = new Date("2026-11-10T01:30:00Z");
    expect(zonedParts(instant, "America/Sao_Paulo")).toMatchObject({
      date: "2026-11-09",
      hour: 22,
    });
    expect(zonedTimeToUtc("2026-11-10", 8, "America/Sao_Paulo").toISOString()).toBe(
      "2026-11-10T11:00:00.000Z",
    );
  });

  it("janela comercial das 8h às 20h, fim exclusivo", () => {
    expect(isWithinSendWindow(sp("2026-11-10", 7, 59), settings)).toBe(false);
    expect(isWithinSendWindow(sp("2026-11-10", 8), settings)).toBe(true);
    expect(isWithinSendWindow(sp("2026-11-10", 19, 59), settings)).toBe(true);
    expect(isWithinSendWindow(sp("2026-11-10", 20), settings)).toBe(false);
  });

  it("calcula datas atravessando mês e ano", () => {
    expect(addDaysIso("2026-12-30", 3)).toBe("2027-01-02");
    expect(addDaysIso("2027-03-01", -3)).toBe("2027-02-26");
    expect(() => addDaysIso("2026-02-30", 1)).toThrow();
  });

  it("gera o código do passo pelo deslocamento", () => {
    expect(collectionStepCode(-3)).toBe("D_MINUS_3");
    expect(collectionStepCode(0)).toBe("D_0");
    expect(collectionStepCode(15)).toBe("D_PLUS_15");
  });

  it("aluguel semanal usa a régua curta", () => {
    expect(collectionCadenceKindFor("WEEKLY")).toBe("WEEKLY_RENTAL");
    expect(collectionCadenceKindFor("MONTHLY")).toBe("INSTALLMENT");
    expect(collectionCadenceKindFor("ONCE")).toBe("INSTALLMENT");
  });
});

describe("régua de cobrança: agendamento", () => {
  it("lembra 3 dias antes, no início da janela quando o worker roda de madrugada", () => {
    const now = sp("2026-11-07", 2);
    const [item] = plan(now, [sale("i1", "2026-11-10")]);
    expect(item).toMatchObject({
      stepCode: "D_MINUS_3",
      status: "SCHEDULED",
      plannedDate: "2026-11-07",
    });
    expect(item.scheduledAt.toISOString()).toBe("2026-11-07T11:00:00.000Z");
  });

  it("no horário comercial agenda para agora", () => {
    const now = sp("2026-11-10", 9, 15);
    const items = plan(now, [sale("i1", "2026-11-10")], ["i1:D_MINUS_3"]);
    expect(items).toHaveLength(1);
    expect(items[0]).toMatchObject({ stepCode: "D_0", status: "SCHEDULED" });
    expect(items[0].scheduledAt).toEqual(now);
  });

  it("depois das 20h o aviso do dia é perdido e nunca reenviado", () => {
    const items = plan(sp("2026-11-10", 20, 5), [sale("i1", "2026-11-10")], ["i1:D_MINUS_3"]);
    expect(items[0]).toMatchObject({
      stepCode: "D_0",
      status: "SKIPPED",
      statusReason: "JANELA_PERDIDA",
    });
  });

  it("não envia aviso no dia seguinte por atraso do worker, mas cria a tarefa de 7 dias", () => {
    // Worker parado: primeira execução 9 dias depois do vencimento.
    const items = byStep(plan(sp("2026-11-19", 10), [sale("i1", "2026-11-10")]));
    expect(items.D_MINUS_3.status).toBe("SKIPPED");
    expect(items.D_0.status).toBe("SKIPPED");
    expect(items.D_PLUS_1.status).toBe("SKIPPED");
    expect(items.D_PLUS_7).toMatchObject({ status: "SCHEDULED", action: "NOTIFY_AND_TASK" });
    expect(items.D_PLUS_15).toBeUndefined();
  });

  it("tarefa atrasada mais de 30 dias não é criada; parcela muito antiga fica fora", () => {
    const items = byStep(plan(sp("2027-01-20", 10), [sale("i1", "2026-11-10")]));
    expect(items.D_PLUS_7).toMatchObject({ status: "SKIPPED", statusReason: "FORA_DO_PRAZO" });
    expect(items.D_PLUS_15).toMatchObject({ status: "SKIPPED", statusReason: "FORA_DO_PRAZO" });
    expect(plan(sp("2027-04-01", 10), [sale("i1", "2026-11-10")])).toEqual([]);
  });

  it("revisão manual em 15 dias, sem canal", () => {
    const existing = ["D_MINUS_3", "D_0", "D_PLUS_1", "D_PLUS_7"].map((step) => `i1:${step}`);
    const [item] = plan(sp("2026-11-25", 6), [sale("i1", "2026-11-10")], existing);
    expect(item).toMatchObject({
      stepCode: "D_PLUS_15",
      action: "MANUAL_REVIEW",
      status: "SCHEDULED",
    });
    expect(item.channels).toEqual([]);
    // Tarefa interna não espera a janela comercial.
    expect(item.scheduledAt).toEqual(sp("2026-11-25", 6));
  });

  it("aluguel semanal: lembrete 1 dia antes e aviso no dia, sem passos de atraso", () => {
    const first = plan(sp("2026-11-09", 12), [rental("r1", "2026-11-10")]);
    expect(first.map((item) => item.stepCode)).toEqual(["D_MINUS_1"]);
    const later = plan(
      sp("2026-11-20", 12),
      [rental("r1", "2026-11-10")],
      ["r1:D_MINUS_1", "r1:D_0"],
    );
    expect(later).toEqual([]);
  });

  it("não agenda passos futuros", () => {
    expect(plan(sp("2026-11-01", 12), [sale("i1", "2026-11-10")])).toEqual([]);
  });

  it("régua desligada não agenda nada", () => {
    const items = planCollectionDispatches({
      now: sp("2026-11-10", 12),
      settings: { ...settings, enabled: false },
      steps,
      installments: [sale("i1", "2026-11-10")],
      existingKeys: new Set(),
    });
    expect(items).toEqual([]);
  });

  it("passo desligado pelo parceiro não é agendado", () => {
    const items = planCollectionDispatches({
      now: sp("2026-11-10", 12),
      settings,
      steps: steps.map((step) => (step.stepCode === "D_0" ? { ...step, enabled: false } : step)),
      installments: [sale("i1", "2026-11-10")],
      existingKeys: new Set(["i1:D_MINUS_3"]),
    });
    expect(items).toEqual([]);
  });
});

describe("régua de cobrança: idempotência", () => {
  it("rodar de novo não duplica o mesmo passo para a mesma parcela", () => {
    const installments = [sale("i1", "2026-11-10"), rental("r1", "2026-11-11")];
    const existing = new Set<string>();
    const runs = [sp("2026-11-10", 8), sp("2026-11-10", 8, 15), sp("2026-11-10", 14)];
    const created: PlannedCollectionDispatch[] = [];
    for (const now of runs) {
      for (const item of planCollectionDispatches({
        now,
        settings,
        steps,
        installments,
        existingKeys: existing,
      })) {
        const key = collectionDispatchKey(item.installmentId, item.stepCode);
        expect(existing.has(key)).toBe(false);
        existing.add(key);
        created.push(item);
      }
    }
    expect(
      created.map((item) => collectionDispatchKey(item.installmentId, item.stepCode)).sort(),
    ).toEqual(["i1:D_0", "i1:D_MINUS_3", "r1:D_MINUS_1"].sort());
  });
});

describe("régua de cobrança: parada após pagamento", () => {
  it("parcela paga não recebe novos passos", () => {
    expect(
      plan(sp("2026-11-11", 9), [
        sale("i1", "2026-11-10", { status: "PAID", paidAmountCents: 150_000n }),
      ]),
    ).toEqual([]);
  });

  it("parcela parcialmente paga continua na régua", () => {
    const items = plan(
      sp("2026-11-11", 9),
      [sale("i1", "2026-11-10", { status: "PARTIALLY_PAID", paidAmountCents: 50_000n })],
      ["i1:D_MINUS_3", "i1:D_0"],
    );
    expect(items.map((item) => item.stepCode)).toEqual(["D_PLUS_1"]);
  });

  it("cancela passos pendentes ao receber a baixa e preserva o histórico", () => {
    const dispatches: CollectionDispatchState[] = [
      { installmentId: "i1", stepCode: "D_0", status: "DISPATCHED", statusReason: null },
      { installmentId: "i1", stepCode: "D_PLUS_1", status: "SCHEDULED", statusReason: null },
      { installmentId: "i2", stepCode: "D_PLUS_1", status: "SCHEDULED", statusReason: null },
    ];
    const result = stopCollectionAfterPayment(
      dispatches,
      sale("i1", "2026-11-10", { status: "PAID", paidAmountCents: 150_000n }),
    );
    expect(result.map((item) => item.status)).toEqual(["DISPATCHED", "CANCELLED", "SCHEDULED"]);
    expect(result[1].statusReason).toBe("PARCELA_PAGA");
  });

  it("renegociação encerra a régua com outro motivo", () => {
    const [item] = stopCollectionAfterPayment(
      [{ installmentId: "i1", stepCode: "D_PLUS_7", status: "SCHEDULED", statusReason: null }],
      sale("i1", "2026-11-10", { status: "RENEGOTIATED" }),
    );
    expect(item).toMatchObject({ status: "CANCELLED", statusReason: "PARCELA_ENCERRADA" });
  });
});

describe("régua de cobrança: configuração", () => {
  it("régua padrão é válida", () => {
    expect(validateCollectionCadence(settings, steps)).toEqual([]);
  });

  it("recusa janela invertida, passo repetido e aviso sem canal", () => {
    const errors = validateCollectionCadence(
      {
        ...settings,
        sendWindowStartHour: 20,
        sendWindowEndHour: 8,
        portalBaseUrl: "http://x.test",
      },
      [steps[0], steps[0], { ...steps[1], channels: [] }, { ...steps[2], offsetDays: 120 }],
    );
    expect(errors).toEqual(
      expect.arrayContaining([
        expect.stringContaining("janela"),
        expect.stringContaining("https"),
        expect.stringContaining("repetido"),
        expect.stringContaining("canal"),
        expect.stringContaining("90 dias"),
      ]),
    );
  });
});

describe("régua de cobrança: mensagens", () => {
  const values = collectionMessageValues({
    customerDisplayName: "Maria Aparecida da Silva",
    organizationName: "Celomar",
    installmentLabel: "3 de 24",
    dueDate: "2026-11-10",
    daysLate: 7,
    originalCents: 150_000n,
    lateFeeCents: 3_000n,
    interestCents: 350n,
    updatedCents: 153_350n,
    portalBaseUrl: "https://cliente.celomar.yatta.app.br/",
  });

  it("leva valor atualizado e link da segunda via sem dados pessoais completos", () => {
    const text = renderCollectionTemplate(
      COLLECTION_TEMPLATES.COLLECTION_OVERDUE_FOLLOW_UP.whatsapp,
      values,
    );
    expect(text).toContain("Olá, Maria.");
    expect(text).not.toContain("Silva");
    expect(text).toContain("R$ 1.533,50");
    expect(text).toContain("10/11/2026");
    expect(text).toContain("https://cliente.celomar.yatta.app.br/segunda-via");
    expect(text).not.toMatch(/\d{3}\.?\d{3}\.?\d{3}-?\d{2}/);
    const email = renderCollectionTemplate(
      COLLECTION_TEMPLATES.COLLECTION_OVERDUE_FIRST.email,
      values,
    );
    expect(email).toContain("Multa: R$ 30,00. Juros: R$ 3,50.");
  });

  it("todo template usado na régua padrão existe nos dois canais e no SQL", () => {
    const migration = readFileSync(
      fileURLToPath(
        new URL(
          "../../../supabase/migrations/202610170014_collection_cadence.sql",
          import.meta.url,
        ),
      ),
      "utf8",
    );
    for (const step of steps) {
      if (step.templateCode) expect(COLLECTION_TEMPLATE_CODES).toContain(step.templateCode);
    }
    for (const code of COLLECTION_TEMPLATE_CODES) {
      const template = COLLECTION_TEMPLATES[code];
      for (const text of [template.subject, template.whatsapp, template.email]) {
        expect(migration).toContain(text.replace(/'/g, "''").replace(/\n/g, "\\n"));
      }
    }
  });
});
