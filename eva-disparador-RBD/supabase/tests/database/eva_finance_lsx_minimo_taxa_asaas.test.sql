-- Custo mínimo da LSX (parâmetro por contrato) e taxa do Asaas no razão (20261109120000).
-- Synthetic only; no provider call.
begin;

create extension if not exists pgtap with schema extensions;
select plan(27);

insert into public.crm_empresas (id, name, slug, active) values
  ('f1200000-0000-4000-8000-000000000010', 'LSX min tenant', 'lsx-min-tenant', true),
  ('f1200000-0000-4000-8000-000000000020', 'LSX no terms tenant', 'lsx-no-terms', true),
  ('f1200000-0000-4000-8000-000000000030', 'LSX nothing tenant', 'lsx-nothing', true)
on conflict (id) do update set active = true;

-- Synthetic fixtures. Ordinary triggers/FKs are off only while inserting them.
set local session_replication_role = replica;
insert into private.eva_finance_chart_accounts(empresa_id,code,name,active,version,dre_section,account_group) values
  ('f1200000-0000-4000-8000-000000000010','3.01','Custo direto do serviço',true,1,'direct_costs','direct_cost'),
  ('f1200000-0000-4000-8000-000000000010','5.03','Tarifas e encargos financeiros',true,1,'financial_result','financial');
-- Faixas da LSX: 1-100 a R$ 20,00; 101-300 a R$ 15,00; 301+ a R$ 10,00 por vida.
insert into private.eva_franchise_lsx_cost_references(id,empresa_id,version,tier_code,min_lives,max_lives,cost_per_life_cents,effective_from,reason,command_id,approved_by)
select gen_random_uuid(), e.id, 'ref-1', t.code, t.min_l, t.max_l, t.cost, date '2020-01-01', 'pgTAP reference',
       'f1200000-0000-4000-8000-000000000901', 'f1200000-0000-4000-8000-000000000902'
  from (values ('f1200000-0000-4000-8000-000000000010'::uuid), ('f1200000-0000-4000-8000-000000000020'::uuid)) e(id)
 cross join (values ('T1',1,100,2000), ('T2',101,300,1500), ('T3',301,null::integer,1000)) t(code,min_l,max_l,cost);
-- Termos: R$ 3.500 por mês; v1 lê todas as vidas, v2 (vigência futura) lê progressivo.
insert into private.eva_lsx_contract_terms(id,empresa_id,version,monthly_minimum_cents,tier_basis,effective_from,reason,approved_by) values
  ('f1200000-0000-4000-8000-000000000701','f1200000-0000-4000-8000-000000000010','terms-v1',350000,'all_lives','2020-01-01','pgTAP terms v1','f1200000-0000-4000-8000-000000000902'),
  ('f1200000-0000-4000-8000-000000000702','f1200000-0000-4000-8000-000000000010','terms-v2',350000,'progressive','2099-01-01','pgTAP terms v2','f1200000-0000-4000-8000-000000000902');
insert into public.eva_finance_customers(id,empresa_id,person_kind,legal_name,legacy_source,legacy_id) values
  ('f1200000-0000-4000-8000-000000000301','f1200000-0000-4000-8000-000000000010','person','Fee customer','test','fee-customer');
insert into public.eva_finance_contracts(id,empresa_id,customer_id,contract_number,status,gross_amount_cents,legacy_source,legacy_id,commercial_snapshot) values
  ('f1200000-0000-4000-8000-000000000401','f1200000-0000-4000-8000-000000000010','f1200000-0000-4000-8000-000000000301','FEE-1','active',3990,'test','fee-1','{}');
insert into public.eva_finance_payments(id,empresa_id,installment_id,provider,provider_payment_id,status,amount_cents,paid_at) values
  ('f1200000-0000-4000-8000-000000000501','f1200000-0000-4000-8000-000000000010','f1200000-0000-4000-8000-000000000591','fixture','fee-pay-1','confirmed',3990,'2026-11-01 02:30:00+00'),
  ('f1200000-0000-4000-8000-000000000502','f1200000-0000-4000-8000-000000000010','f1200000-0000-4000-8000-000000000592','fixture','fee-pay-2','confirmed',3990,'2026-11-01 02:30:00+00');
-- 23:30 de 31/10 em São Paulo = 02:30 de 01/11 em UTC. O segundo recebível não tem taxa.
insert into public.eva_finance_receivables(id,empresa_id,payment_id,gross_amount_cents,tax_amount_cents,net_amount_cents,provider_fee_amount_cents,status,available_at,source_contract_id) values
  ('f1200000-0000-4000-8000-000000000601','f1200000-0000-4000-8000-000000000010','f1200000-0000-4000-8000-000000000501',3990,0,3791,199,'available','2026-10-31 23:30:00-03','f1200000-0000-4000-8000-000000000401'),
  ('f1200000-0000-4000-8000-000000000602','f1200000-0000-4000-8000-000000000010','f1200000-0000-4000-8000-000000000502',3990,0,3990,0,'available','2026-10-31 23:30:00-03','f1200000-0000-4000-8000-000000000401');
set local session_replication_role = origin;

-- ── Tabela de termos ────────────────────────────────────────────────────────────────────────
select has_table('private', 'eva_lsx_contract_terms', 'the LSX contract terms table exists');
select ok(not has_table_privilege('authenticated', 'private.eva_lsx_contract_terms', 'select'),
  'authenticated users cannot read the terms table directly');
select ok(not has_function_privilege('anon', 'public.eva_lsx_contract_terms_register(uuid,text,bigint,text,date,date,text)', 'execute'),
  'anon cannot register LSX terms');
select ok(has_function_privilege('authenticated', 'public.eva_lsx_contract_terms_register(uuid,text,bigint,text,date,date,text)', 'execute'),
  'the owner path is reachable by authenticated (owner check happens inside)');
select throws_ok($$update private.eva_lsx_contract_terms set monthly_minimum_cents = 1 where version = 'terms-v1'$$,
  '42501', 'lsx_contract_terms_immutable', 'terms are evidence and cannot be edited');

-- ── greatest(mínimo, vidas x referência) ────────────────────────────────────────────────────
-- 10 vidas x R$ 20,00 = R$ 200,00: o piso de R$ 3.500 vale.
select is((private.eva_lsx_monthly_cost('f1200000-0000-4000-8000-000000000010', date '2026-01-15', 10)->>'costCents')::bigint,
  350000::bigint, 'few lives: the monthly minimum is the cost');
select is((private.eva_lsx_monthly_cost('f1200000-0000-4000-8000-000000000010', date '2026-01-15', 10)->>'minimumApplied')::boolean,
  true, 'few lives: the minimum is flagged as applied');
-- 507 vidas na faixa 301+ x R$ 10,00 = R$ 5.070,00: acima do piso.
select is((private.eva_lsx_monthly_cost('f1200000-0000-4000-8000-000000000010', date '2026-01-15', 507)->>'costCents')::bigint,
  507000::bigint, 'many lives: the per-life cost wins over the minimum');
select is((private.eva_lsx_monthly_cost('f1200000-0000-4000-8000-000000000010', date '2026-01-15', 507)->>'minimumApplied')::boolean,
  false, 'many lives: the minimum is not applied');
-- Progressivo (termos v2): 100 x R$ 20,00 + 150 x R$ 15,00 = R$ 4.250,00.
select is((private.eva_lsx_monthly_cost('f1200000-0000-4000-8000-000000000010', date '2099-06-01', 250)->>'costCents')::bigint,
  425000::bigint, 'progressive basis charges each tier only for the lives inside it');
-- Sem termos: o custo é só vidas x referência e não há piso.
select is((private.eva_lsx_monthly_cost('f1200000-0000-4000-8000-000000000020', date '2026-01-15', 5)->>'costCents')::bigint,
  10000::bigint, 'without terms the cost is lives x reference, as before');
-- Sem termos e sem referência: nada a afirmar.
select is(private.eva_lsx_monthly_cost('f1200000-0000-4000-8000-000000000030', date '2026-01-15', 5)->'costCents',
  'null'::jsonb, 'without terms and reference the cost stays unknown (fail closed)');

-- ── Tela do fornecedor e flag ───────────────────────────────────────────────────────────────
select is(private.eva_lsx_cost_status_extra('f1200000-0000-4000-8000-000000000010', 10, date '2026-01-15'),
  '{}'::jsonb, 'flag off: the supplier status gets no extra fields');
select ok(position('eva_lsx_cost_status_extra' in pg_get_functiondef('public.eva_lsx_supplier_status(uuid)'::regprocedure)) > 0,
  'the supplier status carries the minimum when the flag is on');

-- ── Lançamento do mês no razão ──────────────────────────────────────────────────────────────
select is(private.eva_finance_post_lsx_monthly_cost('f1200000-0000-4000-8000-000000000010', date_trunc('month', now())::date)->>'reason',
  'lsx_minimum_flag_disabled', 'flag off: nothing is posted');
update private.eva_feature_flag_defaults set enabled = true where flag_key = 'eva.finance_lsx_minimum';
select is(private.eva_finance_post_lsx_monthly_cost('f1200000-0000-4000-8000-000000000010', date_trunc('month', now())::date)->>'posted',
  '1', 'flag on: the month cost is posted');
select is((select account_code||'/'||direction||'/'||amount_cents from private.eva_finance_management_entries
            where empresa_id='f1200000-0000-4000-8000-000000000010' and line_key='lsx_cost'),
  '3.01/debit/350000', 'the entry is a debit of the minimum to Custo direto do serviço');
select is((select -sum(signed_cents)::bigint from private.eva_finance_monthly_aggregates
            where empresa_id='f1200000-0000-4000-8000-000000000010' and dre_section='direct_costs'
              and competence_month = date_trunc('month', (now() at time zone 'America/Sao_Paulo'))::date),
  350000::bigint, 'the DRE direct costs of the month carry the LSX minimum');
select private.eva_finance_post_lsx_monthly_cost('f1200000-0000-4000-8000-000000000010', date_trunc('month', now())::date);
select is((select count(*)::integer from private.eva_finance_management_entries
            where empresa_id='f1200000-0000-4000-8000-000000000010' and line_key='lsx_cost'),
  1, 'a replay does not post the month twice');

-- ── Taxa do Asaas: data de São Paulo, sem lançar em dobro ──────────────────────────────────
insert into private.eva_v11_runtime_activation_gates(empresa_id,gate_key,enabled,reason)
values ('f1200000-0000-4000-8000-000000000010','finance_posting',true,'pgTAP enable');
select private.eva_finance_post_provider_fee('f1200000-0000-4000-8000-000000000501');
select is((select entry_date::text||' '||competence_month::text||' '||amount_cents from private.eva_finance_management_entries
            where event_key='receivable:f1200000-0000-4000-8000-000000000601' and line_key='provider_fee'),
  '2026-10-31 2026-10-01 199', 'a 23:30 receipt of the last day books the fee in that month (São Paulo), not the next');
select private.eva_finance_post_provider_fee('f1200000-0000-4000-8000-000000000501');
select is((select count(*)::integer from private.eva_finance_management_entries
            where event_key='receivable:f1200000-0000-4000-8000-000000000601' and line_key='provider_fee'),
  1, 'a replay does not post the fee twice');

-- ── Estorno compensatório da taxa ───────────────────────────────────────────────────────────
select is(private.eva_finance_reverse_provider_fee('f1200000-0000-4000-8000-000000000501', 'Asaas devolveu a taxa')->>'reason',
  'provider_fee_reversal_flag_disabled', 'flag off: the fee is not compensated');
update private.eva_feature_flag_defaults set enabled = true where flag_key = 'eva.finance_provider_fee_reversal';
select is(private.eva_finance_reverse_provider_fee('f1200000-0000-4000-8000-000000000501', 'Asaas devolveu a taxa')->>'posted',
  '1', 'flag on: the fee is compensated');
select is((select sum(case direction when 'debit' then amount_cents else -amount_cents end)::bigint
             from private.eva_finance_management_entries
            where source_entity_id='f1200000-0000-4000-8000-000000000601' and account_code='5.03'),
  0::bigint, 'after the compensation the fee leaves no balance in 5.03');
select private.eva_finance_reverse_provider_fee('f1200000-0000-4000-8000-000000000501', 'Asaas devolveu a taxa');
select is((select count(*)::integer from private.eva_finance_management_entries
            where event_key='provider_fee_reversal:f1200000-0000-4000-8000-000000000601'),
  1, 'a replay does not compensate twice');
select is(private.eva_finance_reverse_provider_fee('f1200000-0000-4000-8000-000000000502', 'Asaas devolveu a taxa')->>'reason',
  'provider_fee_not_posted', 'a fee that was never posted is not compensated');
select ok(not has_function_privilege('service_role', 'private.eva_finance_post_lsx_monthly_cost(uuid,date)', 'execute'),
  'service_role cannot post the LSX cost directly');

select * from finish();
rollback;
