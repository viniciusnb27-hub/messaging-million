import { describe, expect, it } from "vitest";
import { addDays } from "./rental-rules";
import { applyMockRentalAction, createMockRental, type MockRentalState } from "./rental-mock";
import { previewClose } from "./rental-preview";

// Segunda-feira; o contrato novo de demonstração começa 5 semanas antes da
// segunda anterior a "hoje".
const today = "2026-10-19";

function run(
  state: MockRentalState,
  action: Parameters<typeof applyMockRentalAction>[1],
  payload: Record<string, unknown>,
  day = today,
) {
  return applyMockRentalAction(state, action, payload, day);
}

function payAll(state: MockRentalState, day = today): MockRentalState {
  let next = state;
  for (const charge of state.charges) {
    if (charge.status !== "PAID" && charge.status !== "CANCELLED" && charge.dueDate <= day) {
      next = run(next, "simulate-payment", { installmentId: charge.id }, day);
    }
  }
  return next;
}

describe("operação de locação em modo demonstração", () => {
  it("mantém o calendário semanal sempre semanas à frente, sem duplicar", () => {
    const state = createMockRental("nova", today);
    const rent = state.charges.filter((charge) => charge.kind === "RENT");
    expect(rent.at(-1)?.dueDate).toBe(addDays(today, 7 * state.detail.weeksAhead));
    const again = run(state, "generate-charges", {});
    expect(again.charges.filter((charge) => charge.kind === "RENT")).toHaveLength(rent.length);
  });

  it("bloqueia após X dias de atraso e respeita o desbloqueio manual", () => {
    const start = "2026-10-05";
    let state = createMockRental("bloqueio", start);
    expect(state.detail.isBlocked).toBe(false);

    // 4 dias sem pagar a semana que venceu em 05/10 (limite de 3 dias)
    state = run(state, "generate-charges", {}, "2026-10-09");
    expect(state.detail.isBlocked).toBe(true);
    expect(state.detail.blockSource).toBe("AUTOMATIC");

    state = run(
      state,
      "set-block",
      { blocked: false, reason: "Acordo com o motorista" },
      "2026-10-09",
    );
    expect(state.detail.isBlocked).toBe(false);
    // o atraso antigo não volta a bloquear depois do desbloqueio manual
    state = run(state, "generate-charges", {}, "2026-10-10");
    expect(state.detail.isBlocked).toBe(false);

    // vencimento posterior ao desbloqueio, em atraso, bloqueia de novo
    state = run(state, "generate-charges", {}, "2026-10-16");
    expect(state.detail.isBlocked).toBe(true);

    // pagou tudo: o bloqueio automático sai sozinho
    state = payAll(state, "2026-10-16");
    expect(state.detail.isBlocked).toBe(false);
  });

  it("faz entrega, caução, excedente, multa, troca e acerto final", () => {
    const start = "2026-10-05";
    let state = createMockRental("fluxo", start);
    state = run(
      state,
      "update-settings",
      { weeksAhead: 2, fuelChargePerEighthCents: "2000" },
      start,
    );
    state = run(state, "record-delivery", { mileage: 40000, fuelLevelEighths: 8 }, start);
    expect(state.detail.operationalStatus).toBe("ON_RENT");

    state = run(state, "charge-deposit", { amountCents: "100000", firstDueDate: start }, start);
    state = payAll(state, start);
    expect(state.detail.deposit.paidCents).toBe(100000n);

    // semana 1: 1.900 km para franquia de 1.500 a R$ 0,35/km
    const week2 = "2026-10-12";
    state = run(state, "record-mileage", { mileage: 41900, chargeExcess: true }, week2);
    const excess = state.charges.find((charge) => charge.kind === "EXCESS_MILEAGE");
    expect(excess?.originalAmountCents).toBe(400n * 35n);

    state = run(
      state,
      "register-traffic-fine",
      {
        noticeNumber: "ait-777",
        infractionAt: "2026-10-10T20:00:00.000Z",
        description: "Excesso de velocidade",
        amountCents: "13016",
      },
      week2,
    );
    expect(state.fines[0]?.chargedAmountCents).toBe(13016n);
    // mesmo auto de infração não duplica
    expect(
      run(
        state,
        "register-traffic-fine",
        {
          noticeNumber: "AIT-777",
          infractionAt: "2026-10-10T20:00:00.000Z",
          description: "x",
          amountCents: "1",
        },
        week2,
      ).fines,
    ).toHaveLength(1);

    state = payAll(state, week2);
    state = run(
      state,
      "swap-vehicle",
      {
        newAssetId: "veiculo-onix-2023",
        outMileage: 42000,
        outFuelLevelEighths: 7,
        inFuelLevelEighths: 8,
        reason: "Revisão programada",
        newWeeklyAmountCents: "70000",
      },
      week2,
    );
    expect(state.detail.vehicle).toBe("Chevrolet Onix 2023");
    expect(state.detail.weeklyAmountCents).toBe(70000n);

    const returnDay = "2026-10-21";
    const preview = previewClose(state, {
      returnDate: returnDay,
      mileage: 21450 + 300,
      fuelLevelEighths: 6,
      extraChargesCents: [15000n],
      depositAction: "APPLY",
    });
    state = run(
      state,
      "close-rental",
      {
        returnedAt: returnDay,
        mileage: 21450 + 300,
        fuelLevelEighths: 6,
        extraCharges: [{ kind: "CLEANING", description: "Limpeza interna", amountCents: "15000" }],
        depositAction: "APPLY",
      },
      returnDay,
    );
    const settlement = state.settlement;
    expect(settlement).not.toBeNull();
    // combustível 8/8 -> 6/8 a R$ 20,00 por oitavo + limpeza; caução cobre o saldo em aberto
    expect(preview.fuelChargeCents).toBe(4000n);
    expect(settlement?.depositAppliedCents).toBe(preview.settlement.depositAppliedCents);
    expect(settlement?.depositRefundCents).toBe(preview.settlement.depositRefundCents);
    expect(
      (settlement?.depositAppliedCents ?? 0n) +
        (settlement?.depositRetainedCents ?? 0n) +
        (settlement?.depositRefundCents ?? 0n),
    ).toBe(100000n);
    expect(
      state.charges.some((charge) => charge.kind === "RENT" && charge.status === "CANCELLED"),
    ).toBe(true);
    if (settlement?.remainingDueCents === 0n) {
      expect(state.detail.operationalStatus).toBe("CLOSED");
      expect(state.detail.deposit.refundStatus).toBe("PENDING");
    }
  });

  it("monta as locações de demonstração da listagem", () => {
    const joao = createMockRental("rental-vehicle-1", today);
    expect(joao.detail.driver).toBe("João Ferreira");
    expect(joao.detail.isBlocked).toBe(false);
    expect(joao.detail.deposit.status).toBe("CHARGED");

    const pedro = createMockRental("rental-vehicle-2", today);
    expect(pedro.detail.isBlocked).toBe(true);
    expect(pedro.fines).toHaveLength(1);
    expect(pedro.detail.daysLate).toBeGreaterThanOrEqual(3);
  });
});
