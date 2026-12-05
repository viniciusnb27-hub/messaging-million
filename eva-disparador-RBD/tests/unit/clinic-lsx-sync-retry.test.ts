// @vitest-environment node
// G1 do Trem Vendas MVP (20261120700000): a sincronia LSX depois da baixa não desiste em silêncio.
// Só fakes: nenhuma chamada à LSX, ao Asaas ou ao banco. O SQL real é coberto pelo pgTAP
// eva_lsx_sync_retentativa.test.sql; aqui o fake segue o mesmo contrato da RPC.
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import {
  clinicLsxSyncPendingReason,
  resetClinicLsxSyncRetryLogGuard,
  runClinicLsxSyncRetryTick,
} from "../../supabase/functions/_shared/clinic-lsx-sync-retry.ts";
import { createAsaasInboxWorkerHandler } from "../../supabase/functions/_shared/asaas-payment-inbox-worker-handler.ts";

const scope = {
  empresaId: "8669ed16-61bf-41e1-a95a-35d27ea2972e",
  productId: "60b8234a-cc43-4976-81ed-2919b3fde541",
};

type Row = { status: "READY" | "UNKNOWN" | "VERIFIED"; attempts: number; ageMin: number };
type Issue = { entityId: string; status: "OPEN" | "RESOLVED"; alerted: boolean; reason: string };

/** Fake de public.eva_clinic_lsx_sync_pendencias_tick com o mesmo contrato do SQL. */
function fakeDatabase(options: { flag: boolean; alertsAccepted?: boolean }) {
  const rows = new Map<string, Row>();
  const issues: Issue[] = [];
  const alerts: string[] = [];
  const calls: Array<{ name: string; args?: Record<string, unknown> }> = [];
  const config = { tentativas: 6, minutos: 30, carencia: 5 };
  const rpc = async (name: string, args?: Record<string, unknown>) => {
    calls.push({ name, args });
    if (name !== "eva_clinic_lsx_sync_pendencias_tick")
      return { data: null, error: { code: "42883" } };
    if (!options.flag) return { data: { ran: false, reason: "flag_off" }, error: null };
    const reason = String(args?.p_reason);
    let resolved = 0;
    for (const issue of issues)
      if (issue.status === "OPEN" && rows.get(issue.entityId)?.status === "VERIFIED") {
        issue.status = "RESOLVED";
        resolved++;
      }
    let pending = 0;
    let opened = 0;
    const due: Issue[] = [];
    for (const [id, row] of rows) {
      if (!(row.status === "UNKNOWN" || (row.status === "READY" && row.ageMin >= config.carencia)))
        continue;
      pending++;
      let issue = issues.find((item) => item.entityId === id && item.status === "OPEN");
      if (!issue) {
        issue = { entityId: id, status: "OPEN", alerted: false, reason };
        issues.push(issue);
        opened++;
      } else issue.reason = reason;
      if (!issue.alerted && (row.attempts >= config.tentativas || row.ageMin >= config.minutos))
        due.push(issue);
    }
    let alertsQueued = 0;
    if (due.length > 0 && options.alertsAccepted !== false) {
      alerts.push(`${due.length} pagamento(s) sem liberação na LSX. Motivo: ${reason}.`);
      alertsQueued = 1;
      for (const issue of due) issue.alerted = true;
    }
    return {
      data: { ran: true, reason, pending, opened, resolved, alertDue: due.length, alertsQueued },
      error: null,
    };
  };
  return { rows, issues, alerts, calls, client: { rpc } };
}

const baseReceipt = {
  processed: 1,
  posted: 1,
  duplicates: 0,
  blocked: 0,
  failed: 0,
  externalEffects: false,
};

function handlerWith(afterProcess: () => Promise<Record<string, unknown>>) {
  return createAsaasInboxWorkerHandler({
    authorize: () => true,
    process: async () => baseReceipt as never,
    afterProcess: afterProcess as never,
  });
}

let fetchSpy: ReturnType<typeof vi.fn>;
beforeEach(() => {
  resetClinicLsxSyncRetryLogGuard();
  fetchSpy = vi.fn(async () => {
    throw new Error("network_forbidden_in_test");
  });
  vi.stubGlobal("fetch", fetchSpy);
  vi.spyOn(console, "error").mockImplementation(() => {});
  vi.spyOn(console, "warn").mockImplementation(() => {});
});
afterEach(() => {
  expect(fetchSpy).not.toHaveBeenCalled();
  vi.unstubAllGlobals();
  vi.restoreAllMocks();
});

describe("motivo da pendência", () => {
  it("separa env ausente, configuração inválida, erro da LSX e lote que falhou", () => {
    expect(clinicLsxSyncPendingReason({ enabled: false, error: null })).toBe(
      "clinic_financial_sync_env_off",
    );
    expect(
      clinicLsxSyncPendingReason({
        enabled: false,
        error: "clinic_financial_sync_authorization_invalid",
      }),
    ).toBe("clinic_financial_sync_authorization_invalid");
    const on = { enabled: true, suspension: "provider_toggle", error: null } as const;
    expect(clinicLsxSyncPendingReason(on, { unknown: 2 })).toBe("lsx_sync_failed");
    expect(clinicLsxSyncPendingReason(on, { failed: true })).toBe(
      "clinic_financial_sync_batch_failed",
    );
    expect(clinicLsxSyncPendingReason(on, { unknown: 0 })).toBe("lsx_sync_waiting");
  });
});

describe("eva.lsx_sync_retentativa desligada", () => {
  it("não muda nada: sem pendência, sem aviso e recibo do worker idêntico", async () => {
    const db = fakeDatabase({ flag: false });
    db.rows.set("r1", { status: "UNKNOWN", attempts: 9, ageMin: 120 });
    const off = { claimed: 0, verified: 0, unknown: 0, superseded: 0, externalEffects: false };
    const plain = await handlerWith(async () => off)(new Request("https://x", { method: "POST" }));
    const withTick = await handlerWith(async () => {
      const lsxSyncRetry = await runClinicLsxSyncRetryTick(
        db.client,
        scope,
        clinicLsxSyncPendingReason({ enabled: false, error: null }),
      );
      return { ...off, ...(lsxSyncRetry ? { lsxSyncRetry } : {}) };
    })(new Request("https://x", { method: "POST" }));
    expect(await withTick.json()).toEqual(await plain.json());
    expect(db.issues).toHaveLength(0);
    expect(db.alerts).toHaveLength(0);
  });
});

describe("eva.lsx_sync_retentativa ligada", () => {
  it("falha gera uma pendência por pagamento e não duplica nas rodadas seguintes", async () => {
    const db = fakeDatabase({ flag: true });
    db.rows.set("r1", { status: "UNKNOWN", attempts: 1, ageMin: 1 });
    db.rows.set("r2", { status: "READY", attempts: 0, ageMin: 2 }); // ainda na carência
    const first = await runClinicLsxSyncRetryTick(db.client, scope, "lsx_sync_failed");
    expect(first).toMatchObject({ ran: true, pending: 1, opened: 1, alertsQueued: 0 });
    const second = await runClinicLsxSyncRetryTick(db.client, scope, "lsx_sync_failed");
    expect(second).toMatchObject({ pending: 1, opened: 0 });
    expect(db.issues.filter((issue) => issue.status === "OPEN")).toHaveLength(1);
    expect(db.calls[0]).toEqual({
      name: "eva_clinic_lsx_sync_pendencias_tick",
      args: {
        p_empresa_id: scope.empresaId,
        p_product_id: scope.productId,
        p_reason: "lsx_sync_failed",
      },
    });
  });

  it("env ausente também vira pendência depois da carência", async () => {
    const db = fakeDatabase({ flag: true });
    db.rows.set("r1", { status: "READY", attempts: 0, ageMin: 10 });
    const receipt = await runClinicLsxSyncRetryTick(
      db.client,
      scope,
      clinicLsxSyncPendingReason({ enabled: false, error: null }),
    );
    expect(receipt).toMatchObject({ opened: 1, reason: "clinic_financial_sync_env_off" });
    expect(db.issues[0]?.reason).toBe("clinic_financial_sync_env_off");
  });

  it("sucesso fecha a pendência", async () => {
    const db = fakeDatabase({ flag: true });
    db.rows.set("r1", { status: "UNKNOWN", attempts: 2, ageMin: 3 });
    await runClinicLsxSyncRetryTick(db.client, scope, "lsx_sync_failed");
    db.rows.set("r1", { status: "VERIFIED", attempts: 2, ageMin: 4 });
    const receipt = await runClinicLsxSyncRetryTick(db.client, scope, "lsx_sync_waiting");
    expect(receipt).toMatchObject({ resolved: 1, pending: 0 });
    expect(db.issues.every((issue) => issue.status === "RESOLVED")).toBe(true);
  });

  it("o aviso à Diretoria sai uma vez só, ao passar de N tentativas ou X minutos", async () => {
    const db = fakeDatabase({ flag: true });
    db.rows.set("r1", { status: "UNKNOWN", attempts: 5, ageMin: 10 });
    expect(await runClinicLsxSyncRetryTick(db.client, scope, "lsx_sync_failed")).toMatchObject({
      alertDue: 0,
      alertsQueued: 0,
    });
    db.rows.set("r1", { status: "UNKNOWN", attempts: 6, ageMin: 20 });
    db.rows.set("r2", { status: "READY", attempts: 0, ageMin: 45 });
    expect(await runClinicLsxSyncRetryTick(db.client, scope, "lsx_sync_failed")).toMatchObject({
      alertDue: 2,
      alertsQueued: 1,
    });
    expect(await runClinicLsxSyncRetryTick(db.client, scope, "lsx_sync_failed")).toMatchObject({
      alertDue: 0,
      alertsQueued: 0,
    });
    expect(db.alerts).toHaveLength(1);
    expect(db.alerts[0]).not.toMatch(/\d{11}/); // sem CPF ou telefone
  });

  it("fila de avisos recusada: nada é marcado e a próxima rodada tenta de novo", async () => {
    const db = fakeDatabase({ flag: true, alertsAccepted: false });
    db.rows.set("r1", { status: "UNKNOWN", attempts: 7, ageMin: 60 });
    await runClinicLsxSyncRetryTick(db.client, scope, "lsx_sync_failed");
    expect(db.issues[0]?.alerted).toBe(false);
  });
});

describe("falha da própria pendência", () => {
  it("nunca derruba a rodada: devolve null e registra uma vez por isolate", async () => {
    const broken = { rpc: vi.fn(async () => ({ data: null, error: { code: "42883" } })) };
    expect(await runClinicLsxSyncRetryTick(broken, scope, "lsx_sync_failed")).toBeNull();
    expect(await runClinicLsxSyncRetryTick(broken, scope, "lsx_sync_failed")).toBeNull();
    const throwing = () => {
      throw new Error("supabase_env_missing");
    };
    expect(await runClinicLsxSyncRetryTick(throwing, scope, "lsx_sync_failed")).toBeNull();
    expect(console.error).toHaveBeenCalledTimes(1);
  });

  it("motivo fora do formato vira unknown e contadores inválidos viram zero", async () => {
    const rpc = vi.fn(async () => ({
      data: { ran: true, reason: "x".repeat(200), pending: -1, opened: "2" },
      error: null,
    }));
    const receipt = await runClinicLsxSyncRetryTick({ rpc }, scope, "Motivo com CPF 52998224725");
    expect(rpc.mock.calls[0]?.[1]).toMatchObject({ p_reason: "unknown" });
    expect(receipt).toEqual({
      ran: true,
      reason: "unknown",
      pending: 0,
      opened: 0,
      resolved: 0,
      alertDue: 0,
      alertsQueued: 0,
    });
  });
});
