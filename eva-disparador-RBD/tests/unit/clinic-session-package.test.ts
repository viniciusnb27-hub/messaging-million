// Carrinho de sessões de Saúde mental (20261106160000): trava no texto da migration o que não pode
// mudar sem o dono. O comportamento fica em supabase/tests/database/eva_clinic_session_package.test.sql.
import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";
import { isMentalHealthSpecialty } from "../../supabase/functions/_shared/clinic-catalog";

const migration = readFileSync(
  "supabase/migrations/20261106160000_eva_clinic_session_package.sql",
  "utf8",
);
const checkout = readFileSync("supabase/functions/eva-patient-plan-checkout/index.ts", "utf8");

describe("pacote de sessões", () => {
  it("a flag nasce desligada", () => {
    expect(migration).toContain("values('eva.clinic_session_package',false)");
  });

  it("vende de 1 a 12 sessões, com um horário para cada", () => {
    expect(migration).toContain("check(sessions between 1 and 12)");
    expect(migration).toContain("jsonb_array_length(p_slots)<>p_sessions");
    expect(checkout).toContain("session_package_sessions: z.number().int().min(1).max(12)");
    expect(checkout).toContain("p_slots: input.session_package_slots");
  });

  it("o valor de cada quantidade vem do banco, sem desconto", () => {
    expect(migration).toContain("'totalCents',n*v_unit) order by n) from generate_series(1,12) n");
    expect(migration).toContain("if v_unit*p_sessions<>p_expected_total_cents then");
  });

  it("o preço é o da especialidade escolhida e o crédito não paga outra regra", () => {
    expect(migration).toContain(
      "private.eva_clinic_paid_consultation_price(c.empresa_id,v_product,v_client,v_name)",
    );
    expect(migration).toContain(
      "(private.eva_consultation_price_rule(q.specialty_name)).rule_code=p.price_rule",
    );
  });

  it("o pedido do horário só nasce com o pacote pago", () => {
    expect(migration).toContain(
      "if k.status<>'PAID' then raise exception 'patient_session_slot_unavailable'",
    );
  });

  it("pagamento parcial não gera crédito e não fica aberto calado", () => {
    expect(migration).toContain("new.status='paid' and old.status is distinct from 'paid'");
    expect(migration).toContain("review_reason='partial_payment'");
  });

  it("o preço do pacote é N vezes o preço congelado", () => {
    expect(migration).toContain("check(total_cents=sessions*unit_cents)");
  });

  it("crédito vale 12 meses", () => {
    expect(migration).toContain("credits_expire_at=v_now+interval '12 months'");
  });

  it("sessão cancelada não segue confirmada e libera as chaves do pedido", () => {
    expect(migration).toContain("set status='CANCELLED',logical_key=logical_key||");
    expect(migration).toContain("update public.appointments set status='cancelled'");
  });

  it("estorno do pagamento tira o crédito livre", () => {
    expect(migration).toContain("new.status in ('refunded','cancelled')");
    expect(migration).toContain("'REVERSAL',-v_left");
  });

  it("toda RPC nova tem o acesso fechado", () => {
    const rpcs = [...migration.matchAll(/create function public\.(eva_[a-z_]+)\(/g)].map(
      (match) => match[1],
    );
    expect(rpcs.length).toBeGreaterThanOrEqual(5);
    for (const rpc of rpcs)
      expect(migration).toMatch(
        new RegExp(`revoke all on function public\\.${rpc}\\([^)]*\\) from public,anon`),
      );
  });

  it("toda tabela nova tem RLS", () => {
    const tables = [...migration.matchAll(/create table (private\.[a-z_]+)/g)].map(
      (match) => match[1],
    );
    expect(tables).toHaveLength(4);
    for (const table of tables)
      expect(migration).toContain(`alter table ${table} enable row level security`);
  });

  it("banco e catálogo concordam em quem é Saúde mental", () => {
    expect(migration).toContain("~ 'psico|psican|psiquiat|saude mental'");
    expect(isMentalHealthSpecialty("Psicóloga")).toBe(true);
    expect(isMentalHealthSpecialty("Psicoterapia")).toBe(true);
    expect(isMentalHealthSpecialty("Psiquiatria")).toBe(true);
    expect(isMentalHealthSpecialty("Nutrição")).toBe(false);
  });
});
