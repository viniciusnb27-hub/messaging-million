/**
 * Matriz de entrada, portal do paciente: consulta por vídeo (pronto atendimento).
 * Usa a política pura decideClinicAccess, a mesma que o Edge de sessão de vídeo
 * aplica antes de reservar a cota no banco. IDs [PAC-4x].
 */
import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";
import {
  decideClinicAccess,
  type ClinicAccessPolicyInput,
} from "../../supabase/functions/_shared/clinic-access-policy.ts";

const scope = { empresaId: "empresa", productId: "MOBIMEDICAL", beneficiaryClientId: "paciente" };
const base = (): ClinicAccessPolicyInput => ({
  scope,
  ownActiveSession: null,
  trialState: "CONSUMED",
  payment: { scope, status: "NONE" },
  paidEntitlement: null,
});
const plano = (remainingUses: number | null = null) => ({
  scope,
  status: "ACTIVE",
  validNow: true,
  remainingUses,
});
const pago = { payment: { scope, status: "RECEIVED" as const } };
const liberado = {
  decision: "ALLOW_PAID_ACCESS",
  reason: "PAYMENT_RECEIVED_AND_ENTITLED",
  atomicQuotaClaimRequired: true,
};

describe("[PAC-4x] Consulta por vídeo", () => {
  it("[PAC-40] 1ª consulta paga: pagamento recebido e plano vigente liberam, mesmo com a degustação já usada", () => {
    expect(decideClinicAccess({ ...base(), ...pago, paidEntitlement: plano() })).toEqual(liberado);
    expect(
      decideClinicAccess({ ...base(), trialState: "UNUSED", ...pago, paidEntitlement: plano() }),
    ).toEqual(liberado);
  });

  it("[PAC-41] 2ª consulta paga e pronto atendimento ilimitado: sem limite de usos, cada nova consulta continua liberada", () => {
    for (let consulta = 1; consulta <= 5; consulta += 1)
      expect(decideClinicAccess({ ...base(), ...pago, paidEntitlement: plano(null) })).toEqual(
        liberado,
      );
    // Com limite, a última consulta libera e a seguinte não.
    expect(decideClinicAccess({ ...base(), ...pago, paidEntitlement: plano(1) })).toEqual(liberado);
    expect(decideClinicAccess({ ...base(), ...pago, paidEntitlement: plano(0) })).toEqual({
      decision: "DENY",
      reason: "PAID_ENTITLEMENT_QUOTA_UNAVAILABLE",
    });
    // Plano vencido ou suspenso não libera.
    expect(
      decideClinicAccess({
        ...base(),
        ...pago,
        paidEntitlement: { ...plano(), validNow: false },
      }),
    ).toEqual({ decision: "DENY", reason: "PAID_ENTITLEMENT_INACTIVE" });
    expect(
      decideClinicAccess({
        ...base(),
        ...pago,
        paidEntitlement: { ...plano(), status: "SUSPENDED" },
      }),
    ).toEqual({ decision: "DENY", reason: "PAID_ENTITLEMENT_INACTIVE" });
  });

  it("[PAC-42] Degustação limitada: só a primeira consulta, com reserva atômica; depois de usada, sem plano pago, nega", () => {
    expect(decideClinicAccess({ ...base(), trialState: "UNUSED" })).toEqual({
      decision: "REQUIRE_ATOMIC_TRIAL_CLAIM",
      reason: "TRIAL_UNUSED",
      atomicClaimRequired: true,
    });
    expect(decideClinicAccess({ ...base(), trialState: "RESERVED" })).toEqual({
      decision: "PENDING",
      reason: "TRIAL_RESERVATION_PENDING",
    });
    const usada = decideClinicAccess({ ...base(), trialState: "CONSUMED" });
    expect(usada.decision).toBe("DENY");
    expect(decideClinicAccess({ ...base(), trialState: "estado-novo" })).toEqual({
      decision: "DENY",
      reason: "TRIAL_STATE_UNKNOWN",
    });
  });

  it("[PAC-43] Link reaproveitado: sessão ativa do próprio paciente é reaproveitada; de outro paciente ou encerrada, não", () => {
    expect(
      decideClinicAccess({ ...base(), ownActiveSession: { scope, status: "ACTIVE" } }),
    ).toEqual({ decision: "REUSE_ACTIVE_SESSION", reason: "OWN_ACTIVE_SESSION" });
    expect(
      decideClinicAccess({
        ...base(),
        ownActiveSession: { scope: { ...scope, beneficiaryClientId: "outro" }, status: "ACTIVE" },
      }),
    ).toEqual({ decision: "DENY", reason: "SESSION_SCOPE_MISMATCH" });
    expect(
      decideClinicAccess({ ...base(), ownActiveSession: { scope, status: "FINISHED" } }),
    ).toEqual({ decision: "DENY", reason: "SESSION_NOT_ACTIVE" });
  });

  it("[PAC-43b] A janela de reaproveitamento de 45 minutos é a mesma no banco e na mensagem do Edge", () => {
    const edge = readFileSync("supabase/functions/eva-clinic-emergency-session/index.ts", "utf8");
    const migration = readFileSync(
      "supabase/migrations/20261026300000_eva_clinic_emergency_session_fresh_link.sql",
      "utf8",
    );
    expect(edge).toContain("menos de 45 minutos");
    expect(edge).toContain("passou de 45 minutos");
    expect(migration).toContain("interval '45 minutes'");
  });

  it("[PAC-44] Pagamento estornado ou com chargeback: nunca libera, nem cai na degustação", () => {
    for (const status of ["REFUNDED", "CHARGEBACK"] as const)
      for (const trialState of ["UNUSED", "CONSUMED"])
        expect(
          decideClinicAccess({
            ...base(),
            trialState,
            payment: { scope, status },
            paidEntitlement: plano(),
          }),
        ).toEqual({ decision: "DENY", reason: "PAYMENT_REVERSED" });
  });

  it("[PAC-45] Pagamento só pendente ou confirmado (ainda não recebido) não libera", () => {
    for (const status of ["PENDING", "CONFIRMED"] as const)
      expect(
        decideClinicAccess({
          ...base(),
          payment: { scope, status },
          paidEntitlement: plano(),
        }),
      ).toEqual({ decision: "DENY", reason: "PAYMENT_NOT_RECEIVED" });
  });

  it("[PAC-46] Dependente usa o próprio escopo: pagamento do titular não vale para outro beneficiário", () => {
    const dependente = { ...scope, beneficiaryClientId: "dependente" };
    expect(
      decideClinicAccess({
        ...base(),
        scope: dependente,
        payment: { scope: dependente, status: "RECEIVED" },
        paidEntitlement: { ...plano(), scope: dependente },
      }),
    ).toEqual(liberado);
    expect(
      decideClinicAccess({
        ...base(),
        scope: dependente,
        payment: { scope, status: "RECEIVED" },
        paidEntitlement: plano(),
      }),
    ).toEqual({ decision: "DENY", reason: "PAYMENT_SCOPE_MISMATCH" });
  });
});
