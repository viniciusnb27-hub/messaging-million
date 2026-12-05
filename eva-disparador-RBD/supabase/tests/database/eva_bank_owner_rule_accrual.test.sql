begin;

create extension if not exists pgtap with schema extensions;
select plan(23);

select has_function('private', 'eva_bank_owner_rule_accrue', array['uuid'], 'regra do dono tem função de nascimento');
select ok(
  not has_function_privilege('authenticated', 'private.eva_bank_owner_rule_accrue(uuid)', 'execute'),
  'cliente não cria comissão'
);
select has_trigger('public', 'eva_finance_receivables', 'eva_bank_owner_rule_accrual', 'baixa dispara a regra do dono');

-- Fixtures sintéticas. Gatilhos e FKs ficam desligados só enquanto o cenário financeiro é montado.
set local session_replication_role = replica;
insert into auth.users (id) values
  ('cd000000-0000-0000-0000-000000000001'),
  ('cd000000-0000-0000-0000-000000000002'),
  ('cd000000-0000-0000-0000-000000000003')
on conflict (id) do nothing;
insert into public.profiles (id, name, email, active) values
  ('cd000000-0000-0000-0000-000000000001', 'Regra MEI', 'regra-mei@example.test', true),
  ('cd000000-0000-0000-0000-000000000002', 'Regra CLT', 'regra-clt@example.test', true),
  ('cd000000-0000-0000-0000-000000000003', 'Regra Sem Tipo', 'regra-sem-tipo@example.test', true)
on conflict (id) do update set active = true;
insert into public.crm_empresas (id, name, slug, active) values
  ('cd000000-0000-0000-0000-000000000010', 'Regra Tenant', 'regra-tenant', true)
on conflict (id) do update set active = true;
insert into public.commercial_teams (id, empresa_id, name, supervisor_user_id) values
  ('cd000000-0000-0000-0000-000000000021', 'cd000000-0000-0000-0000-000000000010', 'Regra Equipe',
   'cd000000-0000-0000-0000-000000000001');
insert into public.commercial_team_members (team_id, seller_user_id, active, contract_type) values
  ('cd000000-0000-0000-0000-000000000021', 'cd000000-0000-0000-0000-000000000001', true, 'MEI'),
  ('cd000000-0000-0000-0000-000000000021', 'cd000000-0000-0000-0000-000000000002', true, 'CLT'),
  ('cd000000-0000-0000-0000-000000000021', 'cd000000-0000-0000-0000-000000000003', true, null);
insert into private.eva_business_units (
  id, empresa_id, code, name, unit_type, consolidation_mode, ownership_percent, external_share_bps,
  source_commercial_team_id, commercial_model, active
) values (
  'cd000000-0000-0000-0000-000000000020', 'cd000000-0000-0000-0000-000000000010', 'REGRA', 'Regra Franquia',
  'franchise_external', 'management_only', 0, 3000,
  'cd000000-0000-0000-0000-000000000021', 'mobimedical_revenda_20261004', true
);
insert into public.eva_finance_customers (id, empresa_id, person_kind, legal_name, legacy_source, legacy_id) values
  ('cd000000-0000-0000-0000-000000000030', 'cd000000-0000-0000-0000-000000000010', 'person', 'Regra cliente', 'test', 'regra-cliente');
insert into public.eva_finance_contracts (
  id, empresa_id, customer_id, seller_user_id, contract_number, status, gross_amount_cents, legacy_source,
  legacy_id, business_unit_id, billing_interval, payment_terms, commercial_snapshot
)
select
  ('cd000000-0000-0000-0000-0000000000' || x.n)::uuid, 'cd000000-0000-0000-0000-000000000010',
  'cd000000-0000-0000-0000-000000000030', x.seller::uuid, 'REGRA-' || x.n, 'active', x.gross, 'test',
  'regra-' || x.n, 'cd000000-0000-0000-0000-000000000020', x.billing, x.terms, x.snapshot::jsonb
from (values
  ('41', 'cd000000-0000-0000-0000-000000000001', 3000::bigint, 'monthly', 'recurring', '{}'),
  ('42', 'cd000000-0000-0000-0000-000000000001', 120000::bigint, 'annual', 'upfront', '{}'),
  ('43', 'cd000000-0000-0000-0000-000000000002', 400000::bigint, 'monthly', 'recurring', '{}'),
  ('44', 'cd000000-0000-0000-0000-000000000002', 300000::bigint, 'monthly', 'recurring', '{}'),
  ('45', 'cd000000-0000-0000-0000-000000000003', 3000::bigint, 'monthly', 'recurring', '{}'),
  ('46', 'cd000000-0000-0000-0000-000000000001', 3000::bigint, 'monthly', 'recurring', '{}'),
  ('47', 'cd000000-0000-0000-0000-000000000001', 3000::bigint, 'monthly', 'recurring',
   '{"remunerationKind":"pj_gross_revenue"}')
) x(n, seller, gross, billing, terms, snapshot);
insert into public.eva_finance_payments (id, empresa_id, installment_id, provider, provider_payment_id, status, amount_cents, paid_at)
select
  ('cd000000-0000-0000-0000-0000000000' || x.n)::uuid, 'cd000000-0000-0000-0000-000000000010',
  ('cd000000-0000-0000-0000-0000000001' || x.n)::uuid, 'fixture', 'regra-pay-' || x.n, 'confirmed',
  x.amount, x.paid_at::timestamptz
from (values
  ('51', 3000::bigint, '2026-10-10 15:00:00+00'), ('52', 3000::bigint, '2026-11-10 15:00:00+00'),
  ('53', 3000::bigint, '2026-12-10 15:00:00+00'), ('54', 3000::bigint, '2027-01-10 15:00:00+00'),
  ('55', 120000::bigint, '2026-10-10 15:00:00+00'), ('56', 400000::bigint, '2026-10-10 15:00:00+00'),
  ('57', 300000::bigint, '2026-10-11 15:00:00+00'), ('58', 3000::bigint, '2026-10-10 15:00:00+00'),
  ('59', 3000::bigint, '2026-10-10 15:00:00+00'), ('60', 3000::bigint, '2026-11-10 15:00:00+00'),
  ('61', 3000::bigint, '2026-10-10 15:00:00+00')
) x(n, amount, paid_at);
insert into public.eva_finance_receivables (
  empresa_id, payment_id, gross_amount_cents, tax_amount_cents, net_amount_cents, status, available_at, source_contract_id
)
select
  'cd000000-0000-0000-0000-000000000010', p.id, p.amount_cents, 0, p.amount_cents, 'available', p.paid_at,
  ('cd000000-0000-0000-0000-0000000000' || x.contract)::uuid
from (values
  ('51', '41'), ('52', '41'), ('53', '41'), ('54', '41'), ('55', '42'), ('56', '43'), ('57', '44'),
  ('58', '45'), ('59', '46'), ('60', '46'), ('61', '47')
) x(payment, contract)
join public.eva_finance_payments p on p.id = ('cd000000-0000-0000-0000-0000000000' || x.payment)::uuid;
insert into private.eva_franchise_share_entries (
  id, empresa_id, business_unit_id, payment_id, gross_received_cents, tax_cents, eligible_base_cents, share_cents
) values (
  'cd000000-0000-0000-0000-000000000070', 'cd000000-0000-0000-0000-000000000010',
  'cd000000-0000-0000-0000-000000000020', 'cd000000-0000-0000-0000-000000000052',
  3000, 465, 1845, 555
);
insert into private.eva_sale_split_entries (
  empresa_id, business_unit_id, share_entry_id, payment_id, contract_id, competence_month,
  gross_cents, tax_cents, lsx_cents, seller_cents, franchise_share_cents, franchise_net_cents, yatta_cents
) values (
  'cd000000-0000-0000-0000-000000000010', 'cd000000-0000-0000-0000-000000000020',
  'cd000000-0000-0000-0000-000000000070', 'cd000000-0000-0000-0000-000000000052',
  'cd000000-0000-0000-0000-000000000041', '2026-11-01',
  3000, 465, 690, 0, 555, 555, 1290
);
set local session_replication_role = origin;

insert into private.eva_feature_flag_overrides (empresa_id, flag_key, enabled)
values ('cd000000-0000-0000-0000-000000000010', 'eva.bank_payouts', true);

-- MEI, mensal: 3 parcelas sem mínimo, uma por pagamento.
select is(
  private.eva_bank_owner_rule_accrue('cd000000-0000-0000-0000-000000000051') ->> 'amountCents', '1000',
  'MEI ganha a primeira parcela no primeiro pagamento'
);
select is(
  (select jsonb_array_length(e.snapshot->'installments') from private.eva_sales_commission_entitlements e
    where e.contract_id = 'cd000000-0000-0000-0000-000000000041' and e.status = 'owner_rule'),
  3, 'mensal congela 3 parcelas'
);
select is(
  (select w.status from public.eva_finance_wallet_entries w
    where w.source_payment_id = 'cd000000-0000-0000-0000-000000000051'),
  'available', 'parcela entra na carteira pela ponte'
);
select is(
  (select p.status from public.eva_finance_payouts p
    join public.eva_finance_wallet_entries w on w.id = p.wallet_entry_id
   where w.source_payment_id = 'cd000000-0000-0000-0000-000000000051'),
  'requested', 'ordem nasce esperando a aprovação da Diretoria'
);
select is(
  private.eva_bank_owner_rule_accrue('cd000000-0000-0000-0000-000000000051') ->> 'reason', 'already_accrued',
  'repetir o pagamento não paga de novo'
);
select is(
  private.eva_bank_owner_rule_accrue('cd000000-0000-0000-0000-000000000052') ->> 'sequence', '2',
  'segundo pagamento solta a segunda parcela'
);
select is(
  private.eva_bank_owner_rule_accrue('cd000000-0000-0000-0000-000000000053') ->> 'sequence', '3',
  'terceiro pagamento solta a terceira parcela'
);
select is(
  private.eva_bank_owner_rule_accrue('cd000000-0000-0000-0000-000000000054') ->> 'reason',
  'all_installments_accrued', 'quarto pagamento não gera comissão'
);

-- Anual: uma mensalidade, em 1 parcela.
select is(
  private.eva_bank_owner_rule_accrue('cd000000-0000-0000-0000-000000000055') ->> 'amountCents', '10000',
  'anual paga uma mensalidade de uma vez, sem terços'
);
select is(
  (select jsonb_array_length(e.snapshot->'installments') from private.eva_sales_commission_entitlements e
    where e.contract_id = 'cd000000-0000-0000-0000-000000000042' and e.status = 'owner_rule'),
  1, 'anual congela 1 parcela'
);

-- CLT: só o que passa do gatilho de R$ 5.000 no mês.
select is(
  private.eva_bank_owner_rule_accrue('cd000000-0000-0000-0000-000000000056') ->> 'reason', 'no_commission',
  'CLT abaixo do gatilho não gera comissão'
);
select is(
  private.eva_bank_owner_rule_accrue('cd000000-0000-0000-0000-000000000057') ->> 'amountCents', '66666',
  'CLT ganha a parcela do excedente'
);
select is(
  (select e.entitlement_cents from private.eva_sales_commission_entitlements e
    where e.contract_id = 'cd000000-0000-0000-0000-000000000044' and e.status = 'owner_rule'),
  200000::bigint, 'CLT congela só o excedente'
);

-- Vendedor sem tipo de contrato não perde a comissão em silêncio.
select throws_ok(
  $$select private.eva_bank_owner_rule_accrue('cd000000-0000-0000-0000-000000000058')$$,
  '55000', 'owner_rule_contract_type_missing', 'sem tipo de contrato recusa'
);
select private.eva_bank_bridge_safe(
  'owner_rule_accrue', 'cd000000-0000-0000-0000-000000000058', 'cd000000-0000-0000-0000-000000000010'
);
select is(
  (select count(*)::integer from private.eva_bank_bridge_failures f
    where f.action = 'owner_rule_accrue' and f.source_id = 'cd000000-0000-0000-0000-000000000058'
      and f.resolved_at is null),
  1, 'falha fica registrada para repetir'
);

-- Histórico e motor antigo.
select is(
  private.eva_bank_owner_rule_accrue('cd000000-0000-0000-0000-000000000060') ->> 'reason',
  'first_payment_before_flag', 'contrato pago antes da flag não entra'
);
select is(
  private.eva_bank_owner_rule_accrue('cd000000-0000-0000-0000-000000000061') ->> 'reason',
  'outside_owner_rule', 'contrato PJ de receita bruta fica no motor antigo'
);
select is(
  private.eva_sales_accrue_settlement_for_payment('cd000000-0000-0000-0000-000000000051') ->> 'reason',
  'entitlement_not_found', 'motor antigo não enxerga a comissão da regra do dono'
);
select throws_ok(
  $$insert into private.eva_sales_commission_entitlements (
      empresa_id, seller_user_id, period_month, plan_version, production_cents, excess_cents,
      multiplier_bps, entitlement_cents, contract_id
    ) values (
      'cd000000-0000-0000-0000-000000000010', 'cd000000-0000-0000-0000-000000000001', '2026-10-01',
      1, 3000, 0, 10000, 3000, 'cd000000-0000-0000-0000-000000000041'
    )$$,
  '23505', 'owner_rule_entitlement_exists', 'fechamento manual não abre segunda comissão'
);

-- Split acompanha a comissão ganha no pagamento.
update private.eva_sales_commission_settlements
   set status = 'earned'
 where payment_id = 'cd000000-0000-0000-0000-000000000052';
select is(
  (select e.franchise_net_cents from private.eva_sale_split_entries e
    where e.payment_id = 'cd000000-0000-0000-0000-000000000052'),
  (-445)::bigint, 'split desconta da franquia a comissão ganha'
);

select * from finish();
rollback;
