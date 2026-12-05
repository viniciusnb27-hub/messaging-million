/**
 * Modo demonstração da operação de locação semanal. Reproduz no navegador as
 * mesmas regras do banco (rental-rules.ts) para a tela funcionar sem Supabase.
 */
import { create } from "zustand";
import {
  addDays,
  buildFinalSettlement,
  calculateExcessMileage,
  daysBetween,
  defaultDriverShareBasisPoints,
  drivenKm,
  fuelShortfallCents,
  isFutureRentPeriod,
  rentalBlockDecision,
  splitDeposit,
  trafficFineChargeCents,
  weeklyPeriod,
  weeklyPeriodsToGenerate,
  type DepositAction,
  type ExcessMileageMode,
  type RentalChargeKind,
} from "./rental-rules";
import type {
  RentalCharge,
  RentalDamage,
  RentalOperationAction,
  RentalOperationView,
  RentalReading,
} from "./rental-types";

export type MockRentalState = RentalOperationView;

export type MockOnlyAction = "issue-charge" | "simulate-payment";

/** Texto de um valor vindo de formulário/JSON (sem "[object Object]"). */
function asText(value: unknown, fallback = ""): string {
  if (typeof value === "string") return value;
  if (typeof value === "number" || typeof value === "bigint" || typeof value === "boolean") {
    return String(value);
  }
  return fallback;
}

let sequence = 0;
function id(prefix: string): string {
  sequence += 1;
  return `${prefix}-${Date.now().toString(36)}-${sequence}`;
}

function nowIso(today: string): string {
  return `${today}T12:00:00.000Z`;
}

function cents(value: unknown, field: string, allowZero = false): bigint {
  const text = asText(value).trim();
  if (!/^\d+$/.test(text)) throw new Error(`${field} inválido.`);
  const parsed = BigInt(text);
  if (!allowZero && parsed <= 0n) throw new Error(`${field} deve ser positivo.`);
  return parsed;
}

function integer(value: unknown, field: string): number {
  const parsed = typeof value === "number" ? value : Number(asText(value));
  if (!Number.isInteger(parsed) || parsed < 0) throw new Error(`${field} inválido.`);
  return parsed;
}

function text(value: unknown, field: string): string {
  const parsed = asText(value).trim();
  if (!parsed) throw new Error(`${field} é obrigatório.`);
  return parsed;
}

function lastMonday(today: string): string {
  const weekday = new Date(`${today}T00:00:00Z`).getUTCDay();
  return addDays(today, -((weekday + 6) % 7));
}

function rentCharge(
  periodIndex: number,
  startsAt: string,
  firstDueDate: string,
  amount: bigint,
  sequenceNumber: number,
): RentalCharge {
  const period = weeklyPeriod({ startsAt, firstDueDate, endsAt: null }, periodIndex);
  return {
    id: id("parcela"),
    sequence: sequenceNumber,
    kind: "RENT",
    periodIndex,
    periodStart: period.periodStart,
    periodEnd: period.periodEnd,
    description: `Aluguel semana ${periodIndex}`,
    dueDate: period.dueDate,
    originalAmountCents: amount,
    paidAmountCents: 0n,
    updatedAmountCents: amount,
    status: "OPEN",
    hasInvoice: false,
    paidAt: null,
    daysLate: 0,
  };
}

function avulsa(
  state: MockRentalState,
  kind: RentalChargeKind,
  description: string,
  amount: bigint,
  dueDate: string,
): RentalCharge {
  return {
    id: id("parcela"),
    sequence: Math.max(0, ...state.charges.map((charge) => charge.sequence)) + 1,
    kind,
    periodIndex: null,
    periodStart: null,
    periodEnd: null,
    description,
    dueDate,
    originalAmountCents: amount,
    paidAmountCents: 0n,
    updatedAmountCents: amount,
    status: "OPEN",
    hasInvoice: false,
    paidAt: null,
    daysLate: 0,
  };
}

function pay(charge: RentalCharge, amount: bigint, at: string): RentalCharge {
  const paid = charge.paidAmountCents + amount;
  const full = paid >= charge.originalAmountCents;
  return {
    ...charge,
    paidAmountCents: paid,
    status: full ? "PAID" : "PARTIALLY_PAID",
    paidAt: full ? at : charge.paidAt,
  };
}

function isOpen(charge: RentalCharge): boolean {
  return (
    !["PAID", "CANCELLED", "RENEGOTIATED"].includes(charge.status) &&
    charge.paidAmountCents < charge.originalAmountCents
  );
}

function log(state: MockRentalState, type: string, summary: string, at: string): MockRentalState {
  return {
    ...state,
    timeline: [{ id: id("evento"), type, summary, occurredAt: at }, ...state.timeline],
  };
}

/** Recalcula saldos, atraso, caução paga e bloqueio automático. */
export function refreshDerived(state: MockRentalState, today: string): MockRentalState {
  const charges = state.charges.map((charge) => {
    const open = isOpen(charge);
    const daysLate = open && charge.dueDate < today ? daysBetween(charge.dueDate, today) : 0;
    return {
      ...charge,
      status:
        open && charge.dueDate < today && charge.status === "OPEN" ? "OVERDUE" : charge.status,
      daysLate,
      updatedAmountCents: open ? charge.originalAmountCents - charge.paidAmountCents : 0n,
    };
  });
  const open = charges.filter(isOpen);
  const overdue = open.filter((charge) => charge.dueDate < today);
  const oldest = overdue.map((charge) => charge.dueDate).sort()[0] ?? null;
  // Igual ao SQL: só parcelas exigíveis e, após desbloqueio manual, só vencimentos posteriores.
  const manualFrom = state.detail.manualUnblockAt?.slice(0, 10) ?? null;
  const oldestForBlock =
    overdue
      .filter(
        (charge) => charge.status !== "PLANNED" && (!manualFrom || charge.dueDate >= manualFrom),
      )
      .map((charge) => charge.dueDate)
      .sort()[0] ?? null;
  const depositPaid = charges
    .filter((charge) => charge.kind === "SECURITY_DEPOSIT")
    .reduce((total, charge) => total + charge.paidAmountCents, 0n);

  let next: MockRentalState = {
    ...state,
    charges,
    detail: {
      ...state.detail,
      openBalanceCents: open.reduce(
        (total, charge) => total + charge.originalAmountCents - charge.paidAmountCents,
        0n,
      ),
      overdueBalanceCents: overdue.reduce(
        (total, charge) => total + charge.originalAmountCents - charge.paidAmountCents,
        0n,
      ),
      daysLate: oldest ? daysBetween(oldest, today) : 0,
      deposit: { ...state.detail.deposit, paidCents: depositPaid },
    },
  };

  if (next.detail.operationalStatus !== "CLOSED") {
    const decision = rentalBlockDecision({
      oldestOpenDueDate: oldestForBlock,
      asOf: today,
      blockAfterDaysLate: next.detail.blockAfterDaysLate,
      isBlocked: next.detail.isBlocked,
      blockSource: next.detail.blockSource,
    });
    if (decision.action === "BLOCK") {
      next = log(
        {
          ...next,
          detail: {
            ...next.detail,
            isBlocked: true,
            blockSource: "AUTOMATIC",
            blockedAt: nowIso(today),
            blockReason: `Atraso de ${decision.daysLate} dia(s) (limite de ${next.detail.blockAfterDaysLate})`,
          },
        },
        "BLOCKED",
        `Contrato bloqueado por atraso de ${decision.daysLate} dia(s)`,
        nowIso(today),
      );
    } else if (decision.action === "UNBLOCK") {
      next = log(
        {
          ...next,
          detail: {
            ...next.detail,
            isBlocked: false,
            blockSource: null,
            blockedAt: null,
            blockReason: null,
          },
        },
        "UNBLOCKED",
        "Desbloqueio automático: atraso regularizado",
        nowIso(today),
      );
    }
  }

  if (
    next.detail.operationalStatus === "SETTLEMENT_PENDING" &&
    next.detail.openBalanceCents === 0n
  ) {
    next = log(
      {
        ...next,
        detail: {
          ...next.detail,
          operationalStatus: "CLOSED",
          closedAt: nowIso(today),
          deposit:
            next.detail.deposit.refundStatus === "ON_HOLD"
              ? { ...next.detail.deposit, refundStatus: "PENDING" }
              : next.detail.deposit,
        },
        settlement: next.settlement ? { ...next.settlement, status: "SETTLED" } : null,
      },
      "CLOSED",
      "Contrato encerrado sem saldo em aberto",
      nowIso(today),
    );
  }
  return next;
}

function generateCharges(state: MockRentalState, today: string): MockRentalState {
  const detail = state.detail;
  if (!["AWAITING_DELIVERY", "ON_RENT"].includes(detail.operationalStatus)) return state;
  const last = Math.max(0, ...state.charges.map((charge) => charge.periodIndex ?? 0));
  const periods = weeklyPeriodsToGenerate({
    startsAt: detail.startsAt,
    firstDueDate: detail.firstDueDate,
    endsAt: detail.endsAt,
    asOf: today,
    weeksAhead: detail.weeksAhead,
    lastGeneratedIndex: last,
  });
  if (!periods.length) return state;
  let nextSequence = Math.max(0, ...state.charges.map((charge) => charge.sequence));
  const created = periods.map((period) => {
    nextSequence += 1;
    return rentCharge(
      period.index,
      detail.startsAt,
      detail.firstDueDate,
      detail.weeklyAmountCents,
      nextSequence,
    );
  });
  return log(
    { ...state, charges: [...state.charges, ...created] },
    "RENT_SCHEDULED",
    `${created.length} cobrança(s) semanal(is) gerada(s)`,
    nowIso(today),
  );
}

function addReading(
  state: MockRentalState,
  kind: RentalReading["kind"],
  assetId: string,
  mileage: number,
  at: string,
): { state: MockRentalState; reading: RentalReading } {
  const last = [...state.readings].reverse().find((reading) => reading.assetId === assetId);
  if (last && mileage < last.mileage) throw new Error("A quilometragem não pode diminuir.");
  const reading: RentalReading = { id: id("leitura"), assetId, kind, mileage, readAt: at };
  return {
    state: {
      ...state,
      readings: [...state.readings, reading],
      detail:
        assetId === state.detail.assetId
          ? { ...state.detail, currentMileage: Math.max(state.detail.currentMileage, mileage) }
          : state.detail,
    },
    reading,
  };
}

function billExcess(
  state: MockRentalState,
  reading: RentalReading,
  dueDate: string,
): MockRentalState {
  const fromIndex = state.billedThroughReadingId
    ? state.readings.findIndex((item) => item.id === state.billedThroughReadingId)
    : 0;
  const toIndex = state.readings.findIndex((item) => item.id === reading.id);
  const first = state.readings[0];
  if (!first || fromIndex < 0 || toIndex <= fromIndex) return state;
  const result = calculateExcessMileage({
    drivenKm: drivenKm(state.readings.slice(0, toIndex + 1)),
    daysSinceFirstReading: Math.max(
      daysBetween(first.readAt.slice(0, 10), reading.readAt.slice(0, 10)),
      0,
    ),
    alreadyBilledKm: state.billedExcessKm,
    limitPerPeriod: state.detail.mileageLimitPerPeriod,
    centsPerKm: state.detail.excessMileageAmountCents,
  });
  let next: MockRentalState = {
    ...state,
    billedThroughReadingId: reading.id,
    billedExcessKm: state.billedExcessKm + result.excessKm,
  };
  if (result.amountCents > 0n) {
    next = log(
      {
        ...next,
        charges: [
          ...next.charges,
          avulsa(
            next,
            "EXCESS_MILEAGE",
            `Excedente de ${result.excessKm} km (franquia de ${result.allowanceKm} km em ${result.periods} semana(s))`,
            result.amountCents,
            dueDate,
          ),
        ],
      },
      "EXCESS_MILEAGE",
      `Excedente de ${result.excessKm} km cobrado`,
      reading.readAt,
    );
  }
  return next;
}

function damages(value: unknown): RentalDamage[] {
  if (!Array.isArray(value)) return [];
  return value
    .map((item) => item as Partial<RentalDamage>)
    .filter((item) => item.area && item.description)
    .map((item) => ({
      area: asText(item.area),
      description: asText(item.description),
      severity: item.severity === "HIGH" || item.severity === "MEDIUM" ? item.severity : "LOW",
      estimatedCostCents: item.estimatedCostCents,
    }));
}

/** Aplica uma ação na locação de demonstração. Lança erro com a mesma mensagem da tela. */
export function applyMockRentalAction(
  current: MockRentalState,
  action: RentalOperationAction | MockOnlyAction,
  payload: Record<string, unknown>,
  today: string,
): MockRentalState {
  let state = current;
  const detail = state.detail;
  const at = nowIso(today);

  switch (action) {
    case "generate-charges":
      state = generateCharges(state, today);
      break;
    case "update-settings": {
      const weeksAhead = integer(payload.weeksAhead ?? detail.weeksAhead, "Semanas à frente");
      const blockAfterDaysLate = integer(
        payload.blockAfterDaysLate ?? detail.blockAfterDaysLate,
        "Dias para bloqueio",
      );
      if (weeksAhead < 1 || weeksAhead > 12) throw new Error("Semanas à frente: de 1 a 12.");
      if (blockAfterDaysLate < 1 || blockAfterDaysLate > 90) {
        throw new Error("Dias para bloqueio: de 1 a 90.");
      }
      state = log(
        {
          ...state,
          detail: {
            ...detail,
            weeksAhead,
            blockAfterDaysLate,
            excessMileageMode: (payload.excessMileageMode ??
              detail.excessMileageMode) as ExcessMileageMode,
            fuelChargePerEighthCents: cents(
              payload.fuelChargePerEighthCents ?? detail.fuelChargePerEighthCents.toString(),
              "Valor por oitavo",
              true,
            ),
          },
        },
        "SETTINGS_UPDATED",
        "Regras operacionais do contrato atualizadas",
        at,
      );
      break;
    }
    case "record-delivery": {
      if (detail.operationalStatus !== "AWAITING_DELIVERY") {
        throw new Error("O veículo já foi entregue nesta locação.");
      }
      const mileage = integer(payload.mileage ?? detail.startMileage, "Quilometragem");
      const fuelLevel = integer(payload.fuelLevelEighths, "Combustível");
      const withReading = addReading(state, "DELIVERY", detail.assetId, mileage, at);
      state = log(
        {
          ...withReading.state,
          detail: { ...withReading.state.detail, operationalStatus: "ON_RENT", deliveredAt: at },
          inspections: [
            {
              id: id("vistoria"),
              assetId: detail.assetId,
              vehicle: detail.vehicle,
              kind: "DELIVERY",
              performedAt: at,
              mileage,
              fuelLevelEighths: fuelLevel,
              damages: damages(payload.damages),
              notes: asText(payload.notes) || null,
              photos: [],
            },
            ...state.inspections,
          ],
        },
        "DELIVERED",
        `Veículo entregue com ${mileage.toLocaleString("pt-BR")} km`,
        at,
      );
      state = generateCharges(state, today);
      break;
    }
    case "record-inspection":
    case "record-mileage": {
      if (detail.operationalStatus !== "ON_RENT") {
        throw new Error("Registre a entrega antes de lançar leituras.");
      }
      const mileage = integer(payload.mileage, "Quilometragem");
      const withReading = addReading(state, "CHECKPOINT", detail.assetId, mileage, at);
      state = withReading.state;
      if (action === "record-inspection") {
        state = {
          ...state,
          inspections: [
            {
              id: id("vistoria"),
              assetId: detail.assetId,
              vehicle: detail.vehicle,
              kind: "PERIODIC",
              performedAt: at,
              mileage,
              fuelLevelEighths: integer(payload.fuelLevelEighths, "Combustível"),
              damages: damages(payload.damages),
              notes: asText(payload.notes) || null,
              photos: [],
            },
            ...state.inspections,
          ],
        };
      }
      if (detail.excessMileageMode === "PER_PERIOD" || payload.chargeExcess === true) {
        state = billExcess(state, withReading.reading, today);
      }
      state = log(state, "MILEAGE", `Leitura de ${mileage.toLocaleString("pt-BR")} km`, at);
      break;
    }
    case "charge-deposit": {
      if (!["NONE", "NOT_CHARGED"].includes(detail.deposit.status)) {
        throw new Error("A caução já foi cobrada.");
      }
      const amount = cents(
        payload.amountCents ?? detail.deposit.amountCents.toString(),
        "Valor da caução",
      );
      const parts = splitDeposit(amount, integer(payload.parts ?? 1, "Parcelas"));
      const firstDue = asText(payload.firstDueDate, today);
      let withDeposit = state;
      parts.forEach((part, index) => {
        withDeposit = {
          ...withDeposit,
          charges: [
            ...withDeposit.charges,
            avulsa(
              withDeposit,
              "SECURITY_DEPOSIT",
              parts.length === 1 ? "Caução" : `Caução parcela ${index + 1} de ${parts.length}`,
              part,
              addDays(firstDue, 7 * index),
            ),
          ],
        };
      });
      state = log(
        {
          ...withDeposit,
          detail: {
            ...withDeposit.detail,
            deposit: { ...withDeposit.detail.deposit, amountCents: amount, status: "CHARGED" },
          },
        },
        "DEPOSIT_CHARGED",
        `Caução lançada em ${parts.length} parcela(s)`,
        at,
      );
      break;
    }
    case "confirm-deposit-refund": {
      if (detail.deposit.refundStatus !== "PENDING") {
        throw new Error("Não há devolução de caução pendente.");
      }
      state = log(
        {
          ...state,
          detail: {
            ...detail,
            deposit: { ...detail.deposit, refundStatus: "DONE", refundedAt: at },
          },
        },
        "DEPOSIT_REFUNDED",
        "Devolução da caução confirmada",
        at,
      );
      break;
    }
    case "add-charge": {
      const kind = asText(payload.kind) as RentalChargeKind;
      if (!["DAMAGE", "FUEL", "CLEANING", "OTHER"].includes(kind)) {
        throw new Error("Tipo de cobrança inválido.");
      }
      const description = text(payload.description, "Descrição");
      state = log(
        {
          ...state,
          charges: [
            ...state.charges,
            avulsa(
              state,
              kind,
              description,
              cents(payload.amountCents, "Valor"),
              asText(payload.dueDate) || today,
            ),
          ],
          detail:
            detail.operationalStatus === "CLOSED"
              ? { ...detail, operationalStatus: "SETTLEMENT_PENDING", closedAt: null }
              : detail,
        },
        "CHARGE_ADDED",
        `Cobrança avulsa: ${description}`,
        at,
      );
      break;
    }
    case "register-traffic-fine": {
      const noticeNumber = text(payload.noticeNumber, "Auto de infração").toUpperCase();
      const existing = state.fines.find((fine) => fine.noticeNumber === noticeNumber);
      if (existing) return state;
      const infractionAt = text(payload.infractionAt, "Data da infração");
      if (infractionAt.slice(0, 10) < detail.startsAt) {
        throw new Error("A infração é anterior ao início da locação.");
      }
      if (detail.returnedAt && infractionAt > detail.returnedAt) {
        throw new Error("A infração é posterior à devolução do veículo.");
      }
      const amount = cents(payload.amountCents, "Valor da multa");
      const share =
        payload.driverShareBasisPoints != null && payload.driverShareBasisPoints !== ""
          ? integer(payload.driverShareBasisPoints, "Parte do motorista")
          : defaultDriverShareBasisPoints(detail.trafficFineResponsibility);
      const charged = trafficFineChargeCents(
        amount,
        share,
        cents(payload.adminFeeCents ?? "0", "Taxa administrativa", true),
      );
      const description = text(payload.description, "Descrição");
      const dueDate = asText(payload.dueDate) || addDays(today, 7);
      let charges = state.charges;
      let installmentId: string | null = null;
      if (charged > 0n) {
        const charge = avulsa(
          state,
          "TRAFFIC_FINE",
          `Multa AIT ${noticeNumber}: ${description}`,
          charged,
          dueDate,
        );
        installmentId = charge.id;
        charges = [...charges, charge];
      }
      state = log(
        {
          ...state,
          charges,
          fines: [
            {
              id: id("multa"),
              noticeNumber,
              infractionAt,
              description,
              location: asText(payload.location) || null,
              vehicle: detail.vehicle,
              amountCents: amount,
              chargedAmountCents: charged,
              status: charged > 0n ? "CHARGED" : "OWNER_RESPONSIBILITY",
              installmentId,
              dueDate,
            },
            ...state.fines,
          ],
          detail:
            charged > 0n && detail.operationalStatus === "CLOSED"
              ? { ...detail, operationalStatus: "SETTLEMENT_PENDING", closedAt: null }
              : detail,
        },
        "TRAFFIC_FINE",
        charged > 0n
          ? `Multa AIT ${noticeNumber} repassada ao motorista`
          : `Multa AIT ${noticeNumber} registrada sem repasse`,
        infractionAt,
      );
      break;
    }
    case "update-traffic-fine": {
      const status = asText(payload.status);
      if (!["CONTESTED", "CHARGED", "CANCELLED"].includes(status)) {
        throw new Error("Situação da multa inválida.");
      }
      const fine = state.fines.find((item) => item.id === payload.fineId);
      if (!fine) throw new Error("Multa não encontrada.");
      state = log(
        {
          ...state,
          fines: state.fines.map((item) => (item.id === fine.id ? { ...item, status } : item)),
          charges:
            status === "CANCELLED"
              ? state.charges.map((charge) =>
                  charge.id === fine.installmentId &&
                  charge.paidAmountCents === 0n &&
                  !charge.hasInvoice
                    ? { ...charge, status: "CANCELLED" }
                    : charge,
                )
              : state.charges,
        },
        "TRAFFIC_FINE_STATUS",
        `Multa AIT ${fine.noticeNumber}: ${status}`,
        at,
      );
      break;
    }
    case "set-block": {
      const blocked = payload.blocked === true;
      const reason = text(payload.reason, "Motivo");
      state = log(
        {
          ...state,
          detail: blocked
            ? {
                ...detail,
                isBlocked: true,
                blockSource: "MANUAL",
                blockedAt: detail.blockedAt ?? at,
                blockReason: reason,
              }
            : {
                ...detail,
                isBlocked: false,
                blockSource: null,
                blockedAt: null,
                blockReason: null,
                manualUnblockAt: at,
              },
        },
        blocked ? "BLOCKED" : "UNBLOCKED",
        blocked ? "Contrato bloqueado manualmente" : "Contrato desbloqueado manualmente",
        at,
      );
      break;
    }
    case "swap-vehicle": {
      if (detail.operationalStatus !== "ON_RENT") {
        throw new Error("A troca exige o veículo entregue.");
      }
      const target = state.availableVehicles.find((vehicle) => vehicle.id === payload.newAssetId);
      if (!target) throw new Error("Selecione um veículo disponível.");
      const reason = text(payload.reason, "Motivo da troca");
      const outMileage = integer(payload.outMileage, "Km de saída");
      const inMileage =
        payload.inMileage != null && payload.inMileage !== ""
          ? integer(payload.inMileage, "Km de entrada")
          : target.mileage;
      const newAmount =
        payload.newWeeklyAmountCents != null && payload.newWeeklyAmountCents !== ""
          ? cents(payload.newWeeklyAmountCents, "Novo valor semanal")
          : detail.weeklyAmountCents;
      let next = addReading(state, "SWAP_OUT", detail.assetId, outMileage, at).state;
      next = addReading(next, "SWAP_IN", target.id, inMileage, at).state;
      const outInspection = {
        id: id("vistoria"),
        assetId: detail.assetId,
        vehicle: detail.vehicle,
        kind: "SWAP_OUT" as const,
        performedAt: at,
        mileage: outMileage,
        fuelLevelEighths: integer(payload.outFuelLevelEighths, "Combustível de saída"),
        damages: damages(payload.outDamages),
        notes: null,
        photos: [],
      };
      const inInspection = {
        ...outInspection,
        id: id("vistoria"),
        assetId: target.id,
        vehicle: target.name,
        kind: "SWAP_IN" as const,
        mileage: inMileage,
        fuelLevelEighths: integer(payload.inFuelLevelEighths, "Combustível de entrada"),
        damages: [],
      };
      next = {
        ...next,
        inspections: [inInspection, outInspection, ...next.inspections],
        swaps: [
          {
            id: id("troca"),
            swappedAt: at,
            fromVehicle: detail.vehicle,
            toVehicle: target.name,
            reason,
            previousWeeklyAmountCents: detail.weeklyAmountCents,
            newWeeklyAmountCents: newAmount,
          },
          ...next.swaps,
        ],
        availableVehicles: [
          ...next.availableVehicles.filter((vehicle) => vehicle.id !== target.id),
          { id: detail.assetId, name: detail.vehicle, mileage: outMileage },
        ],
        charges: next.charges.map((charge) =>
          charge.kind === "RENT" &&
          charge.periodStart &&
          charge.periodStart >= today &&
          !charge.hasInvoice &&
          charge.paidAmountCents === 0n &&
          isOpen(charge)
            ? { ...charge, originalAmountCents: newAmount }
            : charge,
        ),
        detail: {
          ...next.detail,
          assetId: target.id,
          vehicle: target.name,
          currentMileage: inMileage,
          weeklyAmountCents: newAmount,
        },
      };
      state = log(next, "VEHICLE_SWAPPED", `Troca de veículo: ${reason}`, at);
      break;
    }
    case "close-rental": {
      if (detail.operationalStatus !== "ON_RENT") {
        throw new Error("Só uma locação em uso pode ser devolvida.");
      }
      const returnDate = (asText(payload.returnedAt) || today).slice(0, 10);
      const returnedAt = `${returnDate}T12:00:00.000Z`;
      const mileage = integer(payload.mileage, "Km de devolução");
      const fuelLevel = integer(payload.fuelLevelEighths, "Combustível na devolução");
      const depositAction = asText(payload.depositAction, "APPLY") as DepositAction;
      const withReading = addReading(state, "RETURN", detail.assetId, mileage, returnedAt);
      let next = billExcess(withReading.state, withReading.reading, returnDate);
      const lastDelivery = next.inspections.find(
        (inspection) =>
          inspection.assetId === detail.assetId &&
          (inspection.kind === "DELIVERY" || inspection.kind === "SWAP_IN"),
      );
      const fuelCharge = fuelShortfallCents(
        lastDelivery?.fuelLevelEighths ?? fuelLevel,
        fuelLevel,
        detail.fuelChargePerEighthCents,
      );
      if (fuelCharge > 0n) {
        next = {
          ...next,
          charges: [
            ...next.charges,
            avulsa(next, "FUEL", "Combustível faltante", fuelCharge, returnDate),
          ],
        };
      }
      const extras = Array.isArray(payload.extraCharges) ? payload.extraCharges : [];
      for (const extra of extras as Record<string, unknown>[]) {
        next = {
          ...next,
          charges: [
            ...next.charges,
            avulsa(
              next,
              asText(extra.kind, "OTHER") as RentalChargeKind,
              text(extra.description, "Descrição da cobrança"),
              cents(extra.amountCents, "Valor da cobrança"),
              returnDate,
            ),
          ],
        };
      }
      const before = next.charges.length;
      next = {
        ...next,
        charges: next.charges.map((charge) => {
          if (
            charge.kind === "RENT" &&
            charge.periodStart &&
            isFutureRentPeriod(charge.periodStart, returnDate) &&
            charge.paidAmountCents === 0n &&
            !charge.hasInvoice &&
            isOpen(charge)
          ) {
            return { ...charge, status: "CANCELLED" };
          }
          if (charge.kind === "SECURITY_DEPOSIT" && isOpen(charge)) {
            return { ...charge, status: "CANCELLED" };
          }
          return charge;
        }),
      };
      const depositPaid = next.charges
        .filter((charge) => charge.kind === "SECURITY_DEPOSIT")
        .reduce((total, charge) => total + charge.paidAmountCents, 0n);
      const settlement = buildFinalSettlement({
        openItems: next.charges.filter(isOpen).map((charge) => ({
          id: charge.id,
          kind: charge.kind,
          dueDate: charge.dueDate,
          sequence: charge.sequence,
          balanceCents: charge.originalAmountCents - charge.paidAmountCents,
          hasInvoice: charge.hasInvoice,
        })),
        depositPaidCents: depositPaid,
        depositAction,
      });
      const applied = new Map(
        settlement.applications.map((item) => [item.id, item.appliedCents] as const),
      );
      next = {
        ...next,
        charges: next.charges.map((charge) => {
          const amount = applied.get(charge.id);
          return amount ? pay(charge, amount, returnedAt) : charge;
        }),
        inspections: [
          {
            id: id("vistoria"),
            assetId: detail.assetId,
            vehicle: detail.vehicle,
            kind: "RETURN",
            performedAt: returnedAt,
            mileage,
            fuelLevelEighths: fuelLevel,
            damages: damages(payload.damages),
            notes: asText(payload.notes) || null,
            photos: [],
          },
          ...next.inspections,
        ],
        settlement: {
          returnedAt,
          depositAction,
          closingChargesCents: next.charges
            .slice(state.charges.length, before)
            .reduce((total, charge) => total + charge.originalAmountCents, 0n),
          openBalanceBeforeOffsetCents: settlement.openBalanceBeforeOffsetCents,
          depositPaidCents: depositPaid,
          depositAppliedCents: settlement.depositAppliedCents,
          depositRetainedCents: settlement.depositRetainedCents,
          depositRefundCents: settlement.depositRefundCents,
          remainingDueCents: settlement.remainingDueCents,
          status: settlement.closed ? "SETTLED" : "PENDING_PAYMENT",
          warnings: [],
        },
        detail: {
          ...next.detail,
          operationalStatus: "SETTLEMENT_PENDING",
          returnedAt,
          endsAt: returnDate,
          deposit: {
            ...next.detail.deposit,
            status:
              depositPaid > 0n
                ? "SETTLED"
                : next.detail.deposit.status === "NONE"
                  ? "NONE"
                  : "CANCELLED",
            appliedCents: settlement.depositAppliedCents,
            retainedCents: settlement.depositRetainedCents,
            refundCents: settlement.depositRefundCents,
            refundStatus:
              settlement.depositRefundCents === 0n
                ? "NOT_APPLICABLE"
                : settlement.refundOnHold
                  ? "ON_HOLD"
                  : "PENDING",
          },
        },
      };
      state = log(
        next,
        "RETURNED",
        `Veículo devolvido com ${mileage.toLocaleString("pt-BR")} km`,
        returnedAt,
      );
      break;
    }
    case "issue-charge": {
      state = {
        ...state,
        charges: state.charges.map((charge) =>
          charge.id === payload.installmentId ? { ...charge, hasInvoice: true } : charge,
        ),
      };
      break;
    }
    case "simulate-payment": {
      const charge = state.charges.find((item) => item.id === payload.installmentId);
      if (!charge || !isOpen(charge)) throw new Error("Parcela sem saldo em aberto.");
      state = log(
        {
          ...state,
          charges: state.charges.map((item) =>
            item.id === charge.id
              ? pay(item, item.originalAmountCents - item.paidAmountCents, at)
              : item,
          ),
        },
        "PAYMENT",
        `Pagamento de ${charge.description}`,
        at,
      );
      break;
    }
    default:
      throw new Error("Ação não disponível no modo demonstração.");
  }
  return refreshDerived(state, today);
}

// ---------------------------------------------------------------------------
// Dados de demonstração
// ---------------------------------------------------------------------------

const fleet = [
  { id: "veiculo-onix-2023", name: "Chevrolet Onix 2023", mileage: 21450 },
  { id: "veiculo-argo-2022", name: "Fiat Argo 2022", mileage: 38990 },
];

function baseState(
  rentalId: string,
  today: string,
  overrides: Partial<MockRentalState["detail"]>,
): MockRentalState {
  const startsAt = overrides.startsAt ?? addDays(lastMonday(today), -35);
  return {
    detail: {
      id: rentalId,
      number: "LOC-V-000099",
      agreementStatus: "ACTIVE",
      startsAt,
      endsAt: null,
      firstDueDate: startsAt,
      driver: "Motorista de demonstração",
      driverContact: "*******1234",
      rideHailingPlatform: "Uber",
      assetId: "veiculo-demo",
      vehicle: "Renault Kwid 2023",
      plateMasked: "***4E21",
      currentMileage: 43280,
      startMileage: 43280,
      weeklyAmountCents: 65000n,
      mileageLimitPerPeriod: 1500,
      excessMileageAmountCents: 35n,
      trafficFineResponsibility: "DRIVER",
      weeksAhead: 3,
      blockAfterDaysLate: 3,
      excessMileageMode: "ON_RETURN",
      fuelChargePerEighthCents: 2500n,
      operationalStatus: "AWAITING_DELIVERY",
      deliveredAt: null,
      returnedAt: null,
      closedAt: null,
      isBlocked: false,
      blockSource: null,
      blockedAt: null,
      blockReason: null,
      manualUnblockAt: null,
      deposit: {
        status: "NOT_CHARGED",
        amountCents: 100000n,
        paidCents: 0n,
        appliedCents: 0n,
        retainedCents: 0n,
        refundCents: 0n,
        refundStatus: "NOT_APPLICABLE",
        refundedAt: null,
      },
      openBalanceCents: 0n,
      overdueBalanceCents: 0n,
      daysLate: 0,
      ...overrides,
    },
    charges: [],
    inspections: [],
    fines: [],
    swaps: [],
    readings: [],
    timeline: [
      {
        id: id("evento"),
        type: "OPERATION_STARTED",
        summary: "Contrato de locação semanal cadastrado",
        occurredAt: `${startsAt}T09:00:00.000Z`,
      },
    ],
    settlement: null,
    availableVehicles: fleet,
    billedThroughReadingId: null,
    billedExcessKm: 0,
  };
}

function deliver(state: MockRentalState, deliveredOn: string, mileage: number): MockRentalState {
  return applyMockRentalAction(
    state,
    "record-delivery",
    {
      mileage,
      fuelLevelEighths: 8,
      damages: [{ area: "Para-choque traseiro", description: "Risco leve", severity: "LOW" }],
    },
    deliveredOn,
  );
}

function payWhere(
  state: MockRentalState,
  predicate: (charge: RentalCharge) => boolean,
  today: string,
): MockRentalState {
  let next = state;
  for (const charge of state.charges.filter((item) => predicate(item) && isOpen(item))) {
    next = applyMockRentalAction(next, "simulate-payment", { installmentId: charge.id }, today);
  }
  return next;
}

/** Locação de demonstração para o id informado, coerente com a data de hoje. */
export function createMockRental(rentalId: string, today: string): MockRentalState {
  if (rentalId === "rental-vehicle-1") {
    let state = baseState(rentalId, today, {
      number: "LOC-V-000030",
      driver: "João Ferreira",
      vehicle: "Renault Kwid 2023",
      assetId: "veiculo-kwid-2023",
      plateMasked: "***4E21",
      startMileage: 37100,
      currentMileage: 37100,
    });
    const startsAt = state.detail.startsAt;
    state = deliver(state, startsAt, 37100);
    state = applyMockRentalAction(
      state,
      "charge-deposit",
      { parts: 2, firstDueDate: startsAt },
      startsAt,
    );
    state = payWhere(state, () => true, startsAt);
    for (let week = 1; week <= 5; week += 1) {
      const day = addDays(startsAt, 7 * week);
      state = applyMockRentalAction(state, "generate-charges", {}, day);
      state = applyMockRentalAction(state, "record-mileage", { mileage: 37100 + week * 1240 }, day);
      state = payWhere(state, (charge) => charge.dueDate <= day, day);
    }
    return applyMockRentalAction(state, "generate-charges", {}, today);
  }

  if (rentalId === "rental-vehicle-2") {
    let state = baseState(rentalId, today, {
      number: "LOC-V-000028",
      driver: "Pedro Santos",
      vehicle: "Hyundai HB20 2022",
      assetId: "veiculo-hb20-2022",
      plateMasked: "***7K90",
      weeklyAmountCents: 68000n,
      startMileage: 58912,
      currentMileage: 58912,
      deposit: {
        status: "NONE",
        amountCents: 0n,
        paidCents: 0n,
        appliedCents: 0n,
        retainedCents: 0n,
        refundCents: 0n,
        refundStatus: "NOT_APPLICABLE",
        refundedAt: null,
      },
    });
    const startsAt = state.detail.startsAt;
    state = deliver(state, startsAt, 58912);
    for (let week = 1; week <= 3; week += 1) {
      const day = addDays(startsAt, 7 * week);
      state = applyMockRentalAction(state, "generate-charges", {}, day);
      state = payWhere(state, (charge) => charge.dueDate < day, day);
    }
    state = applyMockRentalAction(
      state,
      "register-traffic-fine",
      {
        noticeNumber: "SP12345678",
        infractionAt: `${addDays(startsAt, 10)}T22:14:00.000Z`,
        description: "Avançar o sinal vermelho",
        location: "Av. Paulista, 1000 - São Paulo",
        amountCents: "29347",
      },
      addDays(startsAt, 24),
    );
    return applyMockRentalAction(state, "generate-charges", {}, today);
  }

  // Contrato novo: começa na segunda-feira da semana atual, aguardando entrega.
  const startsAt = lastMonday(today);
  return refreshDerived(
    generateCharges(baseState(rentalId, today, { startsAt, firstDueDate: startsAt }), today),
    today,
  );
}

export function todayIso(): string {
  const now = new Date();
  const local = new Date(now.getTime() - now.getTimezoneOffset() * 60_000);
  return local.toISOString().slice(0, 10);
}

interface MockRentalStore {
  rentals: Record<string, MockRentalState>;
  get: (rentalId: string) => MockRentalState;
  apply: (
    rentalId: string,
    action: RentalOperationAction | MockOnlyAction,
    payload: Record<string, unknown>,
  ) => MockRentalState;
}

export const useMockRentalStore = create<MockRentalStore>((set, get) => ({
  rentals: {},
  get: (rentalId) => {
    const existing = get().rentals[rentalId];
    if (existing) return existing;
    const created = createMockRental(rentalId, todayIso());
    set((state) => ({ rentals: { ...state.rentals, [rentalId]: created } }));
    return created;
  },
  apply: (rentalId, action, payload) => {
    const next = applyMockRentalAction(get().get(rentalId), action, payload, todayIso());
    set((state) => ({ rentals: { ...state.rentals, [rentalId]: next } }));
    return next;
  },
}));
