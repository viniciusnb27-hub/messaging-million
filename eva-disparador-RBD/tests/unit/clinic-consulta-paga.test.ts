// A tabela única de preço da consulta vive no banco (20261027200000) e no módulo do catálogo
// (portal e agente). Este teste trava as duas iguais e a regra de nome igual.
import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";
import {
  CONSULTATION_PRICE_RULES,
  consultationPriceRule,
} from "../../supabase/functions/_shared/clinic-catalog";

const migration = readFileSync(
  "supabase/migrations/20261027200000_eva_clinic_consulta_paga.sql",
  "utf8",
);

function seededRules() {
  const block =
    /insert into private\.eva_consultation_price_rules[^;]+;/.exec(migration)?.[0] ?? "";
  const rows = [...block.matchAll(/\('([A-Z_]+)','([^']+)',(\d+),(\d+),(null|'[^']*')\)/g)];
  return Object.fromEntries(
    rows.map(([, code, label, full, subscriber, pattern]) => [
      code,
      { label, nonSubscriberCents: Number(full), subscriberCents: Number(subscriber), pattern },
    ]),
  );
}

describe("tabela única de preço da consulta", () => {
  it("banco e código têm os mesmos valores", () => {
    const seeded = seededRules();
    expect(Object.keys(seeded).sort()).toEqual(Object.keys(CONSULTATION_PRICE_RULES).sort());
    for (const [code, rule] of Object.entries(CONSULTATION_PRICE_RULES)) {
      expect(seeded[code]).toMatchObject({
        label: rule.label,
        nonSubscriberCents: rule.nonSubscriberCents,
        subscriberCents: rule.subscriberCents,
      });
    }
  });

  it("valores aprovados pelo dono", () => {
    expect(CONSULTATION_PRICE_RULES.ESPECIALISTA).toMatchObject({
      nonSubscriberCents: 14990,
      subscriberCents: 9990,
    });
    expect(CONSULTATION_PRICE_RULES.PSICOLOGIA_NUTRICAO).toMatchObject({
      nonSubscriberCents: 7500,
      subscriberCents: 4990,
    });
  });

  it("a regra de nome do banco é a mesma do código", () => {
    expect(seededRules().PSICOLOGIA_NUTRICAO.pattern).toBe("'psico|nutri'");
    expect(seededRules().ESPECIALISTA.pattern).toBe("null");
    for (const name of ["Psicologia", "Nutrição", "NUTRICIONISTA", "Psicólogo"])
      expect(consultationPriceRule(name)).toBe("PSICOLOGIA_NUTRICAO");
    for (const name of ["Cardiologia", "Dermatologia", "Clínico geral"])
      expect(consultationPriceRule(name)).toBe("ESPECIALISTA");
  });

  it("a parcela avulsa fica fora do status, da régua e do painel", () => {
    for (const fn of [
      "public.eva_client_status_resolve(uuid,uuid)",
      "public.eva_billing_dunning_plan(uuid,timestamp with time zone)",
      "private.eva_billing_suspension_date(uuid,date,private.eva_billing_dunning_settings)",
      "public.eva_diretoria_atencao(uuid)",
      "private.eva_patient_plan_financial_state_base(uuid,uuid,uuid)",
      "public.eva_patient_plan_financial_context()",
    ])
      expect(migration).toContain(`eva_clinic_consulta_paga_patch('${fn}'`);
  });

  it("nasce desligada", () => {
    expect(migration).toMatch(
      /insert into private\.eva_feature_flag_defaults\(flag_key,enabled\)\s*values\('eva\.clinic_paid_consultation',false\)/,
    );
  });
});
