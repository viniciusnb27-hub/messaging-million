// @vitest-environment node
// S7 (28/10): suspensão e cancelamento por falta de pagamento (migration 20261031210000).
// O comportamento no banco (prazo, idempotência, pagamento no último minuto, flag desligada e
// isolamento por empresa) é provado no pgTAP eva_cobranca_cancelamento_automatico; aqui ficam o
// gate do agendador e as travas do contrato que não podem regredir.
import { readFileSync } from "node:fs";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";

const read = (path: string) => readFileSync(resolve(process.cwd(), path), "utf8");
const migration = read(
  "supabase/migrations/20261031210000_eva_cobranca_cancelamento_automatico.sql",
);
const scheduler = read("scripts/eva-scheduler.mjs");
const envExample = read("deploy/env/scheduler.env.example");
const pgtap = read("supabase/tests/database/eva_cobranca_cancelamento_automatico.test.sql");
// Só o código, sem comentários: as travas valem para o que roda.
const code = migration.replace(/--[^\n]*/g, "");

const fn = (name: string) => {
  const start = code.indexOf(`create function ${name}(`);
  expect(start, name).toBeGreaterThan(-1);
  const end = code.indexOf("$$;", code.indexOf("$$", code.indexOf("$$", start) + 2));
  return code.slice(start, end);
};

describe("agendador: eva-billing-nonpayment-tick", () => {
  it("nasce desligado e só chama a RPC de hora em hora", () => {
    expect(scheduler).toContain('env.EVA_BILLING_NONPAYMENT_WORKER_ENABLED === "true"');
    expect(scheduler).toContain("const DEFAULT_BILLING_NONPAYMENT_INTERVAL_MS = 60 * 60_000;");
    expect(scheduler).toMatch(
      /"eva-billing-nonpayment-tick": \{\s*rpc: "eva_billing_nonpayment_tick",\s*body: \{ p_limit: 20 \},/,
    );
    expect(envExample).toContain("EVA_BILLING_NONPAYMENT_WORKER_ENABLED=false");
    expect(envExample).toContain("EVA_BILLING_NONPAYMENT_WORKER_INTERVAL_MS=3600000");
  });

  it("o corpo do job nunca pede dry-run=false explícito nem outra empresa", () => {
    const job = scheduler.slice(scheduler.indexOf('"eva-billing-nonpayment-tick": {'));
    expect(job.slice(0, job.indexOf("},") + 2)).not.toMatch(/p_dry_run|p_empresa/);
  });
});

describe("banco: travas do cancelamento automático", () => {
  it("a flag nasce desligada, com dono", () => {
    expect(migration).toMatch(
      /values \('eva\.cobranca_cancelamento_automatico', false, '\{\}'::jsonb\)/,
    );
    expect(migration).toMatch(/-- dono: /);
  });

  it("prazos padrão 3/15/30 e 'depois de N dias' é estritamente maior", () => {
    expect(code).toContain("'newPurchaseCancelDays', 3, 'suspendDays', 15, 'cancelDays', 30");
    expect(code).toContain("pk.days_overdue > v_new");
    expect(code).toContain("pk.days_overdue > v_suspend");
    expect(code).toContain("r.days_overdue > v_cancel");
    expect(code).not.toMatch(/days_overdue >= v_(new|suspend|cancel)/);
  });

  it("não chama provedor nem envia mensagem", () => {
    expect(code).not.toMatch(
      /net\.http|http_post|http_get|pg_net|asaas\.com|whatsapp_outbox|eva_outbound/i,
    );
    expect(code).not.toMatch(/insert into public\.eva_finance_installments/);
    expect(code).toContain("'patientMessage', false");
  });

  it("o tick é só do service_role e confere o papel", () => {
    const tick = fn("public.eva_billing_nonpayment_tick");
    expect(tick).toContain("auth.role() is distinct from 'service_role'");
    expect(code).toMatch(
      /revoke all on function public\.eva_billing_nonpayment_tick\(integer, timestamptz, boolean\) from public, anon, authenticated;/,
    );
    expect(code).toMatch(
      /grant execute on function public\.eva_billing_nonpayment_tick\(integer, timestamptz, boolean\) to service_role;/,
    );
    // Sem dry-run só entra empresa com a flag ligada.
    expect(tick).toContain(
      "else private.eva_chips_flag(ce.id, 'eva.cobranca_cancelamento_automatico') end",
    );
  });

  it("a rodada exige empresa, para com a flag desligada e trava por empresa", () => {
    const run = fn("private.eva_billing_nonpayment_run");
    expect(run).toContain("if p_empresa is null or p_at is null or p_dry_run is null then");
    expect(run).toContain("if not p_dry_run and not v_flag then");
    expect(run).toContain("'reason', 'flag_off'");
    expect(run).toContain("pg_advisory_xact_lock");
    // Toda leitura de contrato, parcela e assinatura é da empresa da rodada.
    expect(run).toContain("c.empresa_id = p_empresa");
    expect(run).toContain("s.empresa_id = p_empresa");
    expect(run).toContain("n.empresa_id = p_empresa");
  });

  it("nunca cancela com sinal de pagamento e recheca com o contrato travado", () => {
    const signal = fn("private.eva_billing_nonpayment_payment_signal");
    for (const reason of [
      "installment_not_open",
      "payment_confirmed",
      "period_received",
      "payment_in_inbox",
      "payment_seen_at_provider",
    ]) {
      expect(signal).toContain(`'${reason}'`);
    }
    expect(signal).toContain("private.eva_finance_asaas_event_inbox");
    expect(signal).toContain("private.eva_finance_asaas_provider_payments");
    const cancel = fn("private.eva_billing_nonpayment_cancel");
    expect(cancel).toContain("for update");
    expect(cancel).toContain("v_signal := private.eva_billing_nonpayment_payment_signal(");
    expect(cancel).toContain("if v_signal is not null then return null; end if;");
  });

  it("sem assinatura Asaas conhecida não cancela às cegas (caso S1): vai para revisão", () => {
    const cancel = fn("private.eva_billing_nonpayment_cancel");
    expect(cancel).toContain("'provider_subscription_unknown'");
    expect(cancel).toContain("'cobranca_cancelamento_revisar'");
    // O Asaas só é cancelado pela fila que já existe (asaas-payment-inbox-worker).
    expect(cancel).toContain("v_pending := s.provider_subscription_id is not null;");
    expect(code).not.toMatch(/insert into private\.eva_finance_contract_provider_cancels/);
  });

  it("idempotente: uma ação por contrato, parcela e tipo", () => {
    expect(code).toContain("unique (contract_id, installment_id, kind)");
    expect(
      code.match(/on conflict \(contract_id, installment_id, kind\) do nothing/g)?.length,
    ).toBe(3);
  });

  it("não cobra multa automática", () => {
    expect(code).toContain("fine_reason = 'NONPAYMENT' and fine_cents = 0 and not fee_waived");
    expect(code).toContain("'fidelity_fine_cents_not_charged'");
  });

  it("o pgTAP cobre prazo, idempotência, último minuto, flag e isolamento", () => {
    for (const marker of [
      "flag off",
      "boundary",
      "idempotent",
      "last-minute",
      "other company",
      "dry-run",
    ]) {
      expect(pgtap).toContain(marker);
    }
  });
});
