-- Fatura mínima da LSX: greatest(mínimo, vidas x valor por vida), vence dia 25 do mês seguinte
-- ao uso (20261110350000). Synthetic only; no provider call.
begin;

create extension if not exists pgtap with schema extensions;
select plan(21);

insert into public.crm_empresas (id, name, slug, active) values
  ('f1300000-0000-4000-8000-000000000010', 'LSX fatura tenant', 'lsx-fatura-tenant', true)
on conflict (id) do update set active = true;

set local session_replication_role = replica;
-- Faixa única do contrato: R$ 6,90 por vida.
insert into private.eva_franchise_lsx_cost_references(id,empresa_id,version,tier_code,min_lives,max_lives,cost_per_life_cents,effective_from,reason,command_id,approved_by)
values (gen_random_uuid(), 'f1300000-0000-4000-8000-000000000010', 'ref-1', 'T1', 0, null, 690, date '2020-01-01',
        'pgTAP reference', 'f1300000-0000-4000-8000-000000000901', 'f1300000-0000-4000-8000-000000000902');
-- Mínimo do contrato: 500 vidas x R$ 6,90 = R$ 3.450,00.
insert into private.eva_lsx_contract_terms(id,empresa_id,version,monthly_minimum_cents,tier_basis,effective_from,reason,approved_by) values
  ('f1300000-0000-4000-8000-000000000701','f1300000-0000-4000-8000-000000000010','terms-v1',345000,'all_lives','2020-01-01','pgTAP terms v1','f1300000-0000-4000-8000-000000000902');
set local session_replication_role = origin;

select has_column('private', 'eva_lsx_contract_terms', 'due_day', 'the terms carry the due day');
select is((select due_day from private.eva_lsx_contract_terms where version = 'terms-v1'),
  25::smallint, 'existing terms default to day 25');

-- Flag desligada: a tela continua igual.
select is(private.eva_lsx_cost_status_extra('f1300000-0000-4000-8000-000000000010', 10, date '2026-11-07'),
  '{}'::jsonb, 'flag off: no invoice');

update private.eva_feature_flag_defaults set enabled = true where flag_key = 'eva.finance_lsx_minimum';

-- Antes do dia 25: vence dia 25 deste mês e cobra o mês anterior.
select is(private.eva_lsx_cost_status_extra('f1300000-0000-4000-8000-000000000010', 10, date '2026-11-07')#>>'{invoice,dueDate}',
  '2026-11-25', 'on 07/11 the next invoice is due on 25/11');
select is(private.eva_lsx_cost_status_extra('f1300000-0000-4000-8000-000000000010', 10, date '2026-11-07')#>>'{invoice,competenceMonth}',
  '2026-10-01', 'the invoice due on 25/11 charges October');
-- No próprio dia 25 ainda é a mesma fatura.
select is(private.eva_lsx_cost_status_extra('f1300000-0000-4000-8000-000000000010', 10, date '2026-11-25')#>>'{invoice,dueDate}',
  '2026-11-25', 'on the 25th the invoice is still the one due that day');
-- Depois do dia 25: a próxima vence no mês seguinte e cobra o mês corrente.
select is(private.eva_lsx_cost_status_extra('f1300000-0000-4000-8000-000000000010', 10, date '2026-11-26')#>>'{invoice,dueDate}',
  '2026-12-25', 'after the 25th the next invoice is due next month');
select is(private.eva_lsx_cost_status_extra('f1300000-0000-4000-8000-000000000010', 10, date '2026-12-30')#>>'{invoice,dueDate}',
  '2027-01-25', 'the due date crosses the year');

-- Abaixo do mínimo: paga o mínimo.
select is((private.eva_lsx_cost_status_extra('f1300000-0000-4000-8000-000000000010', 10, date '2026-11-07')#>>'{invoice,amountCents}')::bigint,
  345000::bigint, '10 lives pay the R$ 3.450,00 minimum');
select is((private.eva_lsx_cost_status_extra('f1300000-0000-4000-8000-000000000010', 10, date '2026-11-07')#>>'{invoice,minimumApplied}')::boolean,
  true, 'the minimum is flagged as applied');
-- Exatamente 500 vidas: igual ao mínimo.
select is((private.eva_lsx_cost_status_extra('f1300000-0000-4000-8000-000000000010', 500, date '2026-11-07')#>>'{invoice,amountCents}')::bigint,
  345000::bigint, '500 lives equal the minimum');
-- Acima do mínimo: paga o valor real.
select is((private.eva_lsx_cost_status_extra('f1300000-0000-4000-8000-000000000010', 600, date '2026-11-07')#>>'{invoice,amountCents}')::bigint,
  414000::bigint, '600 lives pay the real value (600 x R$ 6,90)');
select is((private.eva_lsx_cost_status_extra('f1300000-0000-4000-8000-000000000010', 600, date '2026-11-07')#>>'{invoice,minimumApplied}')::boolean,
  false, 'above the minimum it is not applied');

-- Contas a pagar: 12 faturas, dia 25, fornecedor LSX, só pendentes são atualizadas.
select is((private.eva_lsx_invoice_payables_sync('f1300000-0000-4000-8000-000000000010', date '2026-11-07')->>'written')::integer,
  12, 'the next 12 invoices become payables');
select is((select due_date::text||' '||amount_cents||' '||supplier_name||' '||status from public.eva_finance_payables
            where empresa_id='f1300000-0000-4000-8000-000000000010' and legacy_source='lsx_invoice' and legacy_id='2026-10'),
  '2026-11-25 345000 LSX pending', 'October usage is a pending R$ 3.450,00 payable due on 25/11');
select is((select max(due_date)::text from public.eva_finance_payables
            where empresa_id='f1300000-0000-4000-8000-000000000010' and legacy_source='lsx_invoice'),
  '2027-10-25', 'the last of the 12 is due on 25/10/2027');
select is((private.eva_lsx_invoice_payables_sync('f1300000-0000-4000-8000-000000000010', date '2026-11-07')->>'written')::integer,
  0, 'a replay with the same values writes nothing');
update public.eva_finance_payables set status='paid', amount_cents=1
 where empresa_id='f1300000-0000-4000-8000-000000000010' and legacy_source='lsx_invoice' and legacy_id='2026-10';
select private.eva_lsx_invoice_payables_sync('f1300000-0000-4000-8000-000000000010', date '2026-11-07');
select is((select amount_cents from public.eva_finance_payables
            where empresa_id='f1300000-0000-4000-8000-000000000010' and legacy_source='lsx_invoice' and legacy_id='2026-10'),
  1::bigint, 'a paid payable is never rewritten');
select is(private.eva_lsx_cost_status_extra('f1300000-0000-4000-8000-000000000010', 10, date '2026-11-07')#>>'{invoice,payableStatus}',
  'paid', 'the supplier screen shows the payable status');
select throws_ok($$select public.eva_lsx_invoice_payables_refresh('f1300000-0000-4000-8000-000000000010')$$,
  '42501', 'revenda_owner_required', 'refresh requires the owner');

-- O cadastro é só do dono: sem sessão, recusa.
select throws_ok($$select public.eva_lsx_minimum_invoice_setup('f1300000-0000-4000-8000-000000000010', 345000, date '2026-10-01', 25, 'pgTAP setup')$$,
  '42501', 'revenda_owner_required', 'setup requires the owner');

select * from finish();
rollback;
