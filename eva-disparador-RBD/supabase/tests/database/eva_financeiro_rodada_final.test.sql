-- 20261026650000_eva_financeiro_rodada_final: rascunho não é atraso, base da carência sem o
-- anual, valor antigo depois de dois upgrades, régua sem PIX avulso, NFS-e sem fila presa e
-- sem nota em dobro, DRE em São Paulo e vencimento da cobrança avulsa.
-- Fixtures sintéticas, desfeitas no rollback; nenhum provedor, token, paciente ou nota real.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

create function pg_temp.today() returns date language sql as $$ select (now() at time zone 'America/Sao_Paulo')::date $$;
create function pg_temp.as_service() returns void language plpgsql as $$ begin
  perform set_config('request.jwt.claims','{"role":"service_role"}',true);
  perform set_config('request.jwt.claim.role','service_role',true);
end; $$;

-- ── Contrato das funções remendadas ──────────────────────────────────────────────────────
select extensions.ok(position($$(period.status='OVERDUE' and c.status<>'draft')$$ in
  pg_get_functiondef('private.eva_patient_plan_financial_state_base(uuid,uuid,uuid)'::regprocedure))>0
  and position($$elsif c.status<>'draft' and exists(select 1 from public.eva_finance_installments n$$ in
  pg_get_functiondef('private.eva_patient_plan_financial_state_base(uuid,uuid,uuid)'::regprocedure))>0,
  'o estado financeiro ignora parcela e período vencidos de contrato em rascunho');
select extensions.ok(position($$not private.eva_patient_plan_annual_covers(v_contract.id,i.due_date)$$ in
  pg_get_functiondef('public.eva_client_status_resolve(uuid,uuid)'::regprocedure))>0
  and position($$i.legacy_source is distinct from 'eva_patient_plan_annual'$$ in
  pg_get_functiondef('public.eva_client_status_resolve(uuid,uuid)'::regprocedure))>0,
  'a base da carência ignora o PIX anual e as parcelas cobertas pelo ano pago');
select extensions.ok(position($$x.from_monthly_cents=v_gross and n.amount_cents>v_gross$$ in
  pg_get_functiondef('private.eva_patient_plan_upgrade_accept_old_value(uuid,uuid,uuid)'::regprocedure))>0
  and position('to_monthly_cents>=n.amount_cents' in
  pg_get_functiondef('private.eva_patient_plan_upgrade_accept_old_value(uuid,uuid,uuid)'::regprocedure))=0,
  'o valor antigo é aceito também depois de dois upgrades sem sincronizar');
select extensions.ok(position($$i.legacy_source is distinct from 'eva_patient_plan_annual'$$ in
  pg_get_functiondef('public.eva_billing_dunning_plan(uuid,timestamp with time zone)'::regprocedure))>0
  and position($$not private.eva_patient_plan_annual_covers(c.id,i.due_date)$$ in
  pg_get_functiondef('public.eva_billing_dunning_plan(uuid,timestamp with time zone)'::regprocedure))>0
  and position('eva_patient_plan_annual_covers(m.contract_id,m.due_date)' in
  pg_get_functiondef('public.eva_billing_dunning_claim(uuid,integer,timestamp with time zone)'::regprocedure))>0,
  'a régua não cobra PIX avulso de upgrade/anual nem parcela coberta pelo ano pago');
select extensions.ok(position('eva_client_status_grace_days' in
  pg_get_functiondef('private.eva_billing_suspension_date(uuid,date,private.eva_billing_dunning_settings)'::regprocedure))>0,
  'a data de suspensão da régua usa a carência do status');
select extensions.ok(position($$if v_mode='DISPATCH' and g.due_date<private.eva_cobranca_pix_min_due(g.empresa_id) then$$ in
  pg_get_functiondef('public.eva_finance_contract_provider_claim(uuid,uuid,text,integer)'::regprocedure))>0,
  'a cobrança avulsa retomada no dia seguinte sai com vencimento de hoje');
select extensions.ok((select bool_and(p.prosecdef and p.proconfig=array['search_path=""'] and not has_function_privilege('anon',p.oid,'execute')
    and not has_function_privilege('authenticated',p.oid,'execute'))
  from pg_proc p where p.oid in ('public.eva_nfse_sweep(integer)'::regprocedure,'public.eva_nfse_claim(integer,text)'::regprocedure,
    'public.eva_nfse_report(uuid,text,jsonb)'::regprocedure,'public.eva_finance_contract_provider_claim(uuid,uuid,text,integer)'::regprocedure,
    'public.eva_billing_dunning_plan(uuid,timestamp with time zone)'::regprocedure,'private.eva_patient_plan_financial_state_base(uuid,uuid,uuid)'::regprocedure)),
  'as funções remendadas continuam DEFINER, com search_path vazio e sem anon/authenticated');
select extensions.ok(not has_function_privilege(r,'private.eva_nfse_payer_eligible(uuid,uuid)','execute'),
  format('%s não executa eva_nfse_payer_eligible',r)) from unnest(array['anon','authenticated','service_role']) r;
select extensions.ok(not exists(select 1 from pg_proc where proname='eva_financeiro_rf_patch'),'o ajudante do remendo foi removido');

-- ── Fixture comum ────────────────────────────────────────────────────────────────────────
insert into auth.users(id,email) values ('f9000000-0000-4000-8000-000000000001','fin-rf-dono@example.invalid');
insert into public.crm_empresas(id,name,slug,active) values ('f9100000-0000-4000-8000-000000000001','Financeiro RF','financeiro-rf',true);
insert into public.eva_products(code,name,status,sales_enabled,billing_enabled) values('MOBIMEDICAL','MobiMedical','active',true,true)
 on conflict(code) do update set status='active';
select set_config('test.product',(select id::text from public.eva_products where code='MOBIMEDICAL'),true);
insert into public.pipelines(id,name,owner_id,position,empresa_id) values
 ('f9700000-0000-4000-8000-000000000001','Funil','f9000000-0000-4000-8000-000000000001',0,'f9100000-0000-4000-8000-000000000001');
insert into public.pipeline_stages(id,pipeline_id,name,position,color,empresa_id) values
 ('f9710000-0000-4000-8000-000000000001','f9700000-0000-4000-8000-000000000001','Novo',0,'#64748b','f9100000-0000-4000-8000-000000000001');
insert into public.crm_leads(id,empresa_id,pipeline_id,stage_id,contact_name,contact_number)
select ('f9600000-0000-4000-8000-00000000000'||n)::uuid,'f9100000-0000-4000-8000-000000000001','f9700000-0000-4000-8000-000000000001',
  'f9710000-0000-4000-8000-000000000001','Cliente '||n,'554198888700'||n from generate_series(1,8) n;
insert into public.eva_finance_customers(id,empresa_id,person_kind,legal_name,document,source_lead_id,legacy_source,legacy_id)
select ('f9400000-0000-4000-8000-00000000000'||n)::uuid,'f9100000-0000-4000-8000-000000000001','person','Cliente '||n,lpad(n::text,11,'0'),
  ('f9600000-0000-4000-8000-00000000000'||n)::uuid,'fin-rf','c'||n from generate_series(1,8) n;

-- ═══ 1. Rascunho não é atraso ═══════════════════════════════════════════════════════════
-- Cliente 1 clicou em "contratar" (rascunho com a parcela 1 vencida ontem) e não pagou.
insert into public.eva_finance_contracts(id,empresa_id,customer_id,source_lead_id,contract_number,status,gross_amount_cents,commercial_snapshot,legacy_source,legacy_id)
values ('f9500000-0000-4000-8000-000000000001','f9100000-0000-4000-8000-000000000001','f9400000-0000-4000-8000-000000000001',
  'f9600000-0000-4000-8000-000000000001','FIN-RF-1','draft',3990,
  jsonb_build_object('patientPlan',jsonb_build_object('planCode','INDIVIDUAL'),'offer',jsonb_build_object('sale_product_id',current_setting('test.product'))),
  'fin-rf','k1');
insert into public.eva_finance_installments(id,empresa_id,contract_id,installment_number,due_date,amount_cents,status,legacy_source,legacy_id)
values ('f9800000-0000-4000-8000-000000000001','f9100000-0000-4000-8000-000000000001','f9500000-0000-4000-8000-000000000001',1,
  pg_temp.today()-1,3990,'pending','eva_patient_plan','i1');
create function pg_temp.base(p_client uuid) returns jsonb language sql as $$
  select private.eva_patient_plan_financial_state_base('f9100000-0000-4000-8000-000000000001',current_setting('test.product')::uuid,p_client) $$;
select extensions.is(pg_temp.base('f9600000-0000-4000-8000-000000000001')->>'financialStatus','PENDENTE',
  'rascunho com a parcela 1 vencida e sem pagamento: PENDENTE, nunca ATRASADO');
update public.eva_finance_contracts set status='active' where id='f9500000-0000-4000-8000-000000000001';
select extensions.is(pg_temp.base('f9600000-0000-4000-8000-000000000001')->>'financialStatus','ATRASADO',
  'contrato ativo com parcela vencida continua ATRASADO');
update public.eva_finance_contracts set status='draft' where id='f9500000-0000-4000-8000-000000000001';
update public.eva_finance_installments set due_date=pg_temp.today()+1 where id='f9800000-0000-4000-8000-000000000001';
select extensions.is(pg_temp.base('f9600000-0000-4000-8000-000000000001')->>'financialStatus','PENDENTE',
  'rascunho a vencer: PENDENTE como antes');

-- ═══ 4. Régua: data de suspensão fora do plano do paciente não muda ═════════════════════
select extensions.is(private.eva_billing_suspension_date('f9800000-0000-4000-8000-000000000001',pg_temp.today(),
  private.eva_billing_settings_for('f9100000-0000-4000-8000-000000000001')),pg_temp.today()+5,
  'parcela sem período do plano: vencimento + suspend_after_days, como antes');

-- ═══ 5. NFS-e ═══════════════════════════════════════════════════════════════════════════
-- Clientes 2..8 com contrato ativo e pagamento confirmado de 1 hora atrás.
insert into public.eva_finance_contracts(id,empresa_id,customer_id,source_lead_id,contract_number,status,gross_amount_cents,legacy_source,legacy_id)
select ('f9500000-0000-4000-8000-00000000000'||n)::uuid,'f9100000-0000-4000-8000-000000000001',('f9400000-0000-4000-8000-00000000000'||n)::uuid,
  ('f9600000-0000-4000-8000-00000000000'||n)::uuid,'FIN-RF-'||n,'active',3990,'fin-rf','k'||n from generate_series(2,8) n;
insert into public.eva_finance_installments(id,empresa_id,contract_id,installment_number,due_date,amount_cents,status,legacy_source,legacy_id)
select ('f9800000-0000-4000-8000-00000000000'||n)::uuid,'f9100000-0000-4000-8000-000000000001',('f9500000-0000-4000-8000-00000000000'||n)::uuid,
  1,pg_temp.today(),3990,'paid','fin-rf','i'||n from generate_series(2,8) n;
-- Os pagamentos de quem não gera nota são os mais antigos: antes, com LIMIT 1, travavam a fila.
insert into public.eva_finance_payments(id,empresa_id,installment_id,provider,provider_payment_id,status,amount_cents,paid_at)
select ('f9900000-0000-4000-8000-00000000000'||n)::uuid,'f9100000-0000-4000-8000-000000000001',('f9800000-0000-4000-8000-00000000000'||n)::uuid,
  'asaas','fin-rf-pay-'||n,'confirmed',3990,now()-make_interval(hours=>10-n) from generate_series(2,8) n;
create table public.zz_fin_rf_status(lead_id uuid primary key, status text);
insert into public.zz_fin_rf_status values
 ('f9600000-0000-4000-8000-000000000002','CORTESIA'),('f9600000-0000-4000-8000-000000000003','DEGUSTACAO'),
 ('f9600000-0000-4000-8000-000000000004','DEPENDENTE'),('f9600000-0000-4000-8000-000000000005','INADIMPLENTE'),
 ('f9600000-0000-4000-8000-000000000006','PAGANTE'),('f9600000-0000-4000-8000-000000000007','CANCELADO'),
 ('f9600000-0000-4000-8000-000000000008','PAGANTE');
create or replace function public.eva_client_status_resolve(p_empresa uuid, p_client_id uuid)
returns jsonb language sql stable as $$
  select jsonb_build_object('status',(select z.status from public.zz_fin_rf_status z where z.lead_id=p_client_id)) $$;
insert into public.eva_nfse_settings(empresa_id,cnpj_prestador,inscricao_municipal,item_lista_servico,codigo_cnae,
  municipio_prestacao_ibge,aliquota_iss_bps,regime_tributario,emit_from)
values ('f9100000-0000-4000-8000-000000000001','12345678000195','12345','040101','8630504','4106902',300,'SIMPLES_NACIONAL',pg_temp.today()-2);
insert into private.eva_feature_flag_overrides(empresa_id,flag_key,enabled) values ('f9100000-0000-4000-8000-000000000001','eva.nfse_emission',true);

set local role service_role;
select pg_temp.as_service();
select extensions.is((public.eva_nfse_sweep(1)->>'enqueued')::int,1,
  'com LIMIT 1, os pagamentos que não geram nota não ocupam a vez: a fila anda');
select extensions.is((public.eva_nfse_sweep(50)->>'enqueued')::int,3,'a varredura seguinte enfileira o resto');
reset role;
select extensions.is((select array_agg(c.source_lead_id order by c.source_lead_id) from public.eva_nfse_invoices n
  join public.eva_finance_contracts c on c.id=n.contract_id),
  array['f9600000-0000-4000-8000-000000000005','f9600000-0000-4000-8000-000000000006',
        'f9600000-0000-4000-8000-000000000007','f9600000-0000-4000-8000-000000000008']::uuid[],
  'nota para todo pagamento de quem paga (PAGANTE, INADIMPLENTE, CANCELADO); nunca CORTESIA, DEGUSTACAO nem DEPENDENTE');

-- Claim sem resultado gravado: na volta, consulta antes de emitir.
create function pg_temp.inv(p_lead text) returns uuid language sql as $$
  select n.id from public.eva_nfse_invoices n join public.eva_finance_contracts c on c.id=n.contract_id
   where c.source_lead_id=('f9600000-0000-4000-8000-00000000000'||p_lead)::uuid $$;
select pg_temp.inv('6') as inv6, pg_temp.inv('8') as inv8 \gset
update public.eva_nfse_invoices set next_attempt_at=now()+interval '1 day' where id<>pg_temp.inv('6');
set local role service_role;
select pg_temp.as_service();
select extensions.is(public.eva_nfse_claim(10)->0->>'operation','EMITIR','primeira reserva: emitir');
reset role;
update public.eva_nfse_invoices set claimed_at=now()-interval '11 minutes' where id=pg_temp.inv('6');
set local role service_role;
select pg_temp.as_service();
create temp table fin_rf_job on commit drop as select public.eva_nfse_claim(10) as jobs;
reset role;
select extensions.is((select jobs->0->>'operation' from fin_rf_job),'CONSULTAR',
  'reserva antiga sem resultado (worker caiu ou o relatório falhou): consulta, nunca emite de novo');
select extensions.is((select phase from public.eva_nfse_invoices where id=pg_temp.inv('6')),'CONSULTAR','a fase gravada é CONSULTAR');
set local role service_role;
select pg_temp.as_service();
select public.eva_nfse_report(:'inv6'::uuid,'NOT_FOUND','{}'::jsonb);
reset role;
select extensions.is((select phase from public.eva_nfse_invoices where id=pg_temp.inv('6')),'EMITIR','não achou no provedor: volta a emitir');

-- Estorno enquanto a nota está em voo: o resultado ISSUED vira pedido de cancelamento.
update public.eva_nfse_invoices set claimed_at=now(),attempts=1 where id=pg_temp.inv('8');
update public.eva_finance_payments set status='refunded',reversed_at=now(),reversal_reason='teste'
 where id='f9900000-0000-4000-8000-000000000008';
set local role service_role;
select pg_temp.as_service();
select extensions.is((public.eva_nfse_sweep(50)->>'cancelledDirect')::int,0,'nota em voo não é cancelada às cegas');
select public.eva_nfse_report(:'inv8'::uuid,'ISSUED',jsonb_build_object('invoiceNumber','77'));
reset role;
select extensions.is((select status||'/'||phase||'/'||(cancel_requested_at is not null)::text from public.eva_nfse_invoices where id=pg_temp.inv('8')),
  'EMITIDA/CANCELAR/true','a nota que saiu depois do estorno vai para cancelamento');

-- Nota em ERRO de consulta com estorno volta à fila para consultar e cancelar.
update public.eva_nfse_invoices set status='ERRO',phase='CONSULTAR',claimed_at=null where id=pg_temp.inv('7');
update public.eva_finance_payments set status='refunded',reversed_at=now(),reversal_reason='teste'
 where id='f9900000-0000-4000-8000-000000000007';
set local role service_role;
select pg_temp.as_service();
select public.eva_nfse_sweep(50);
reset role;
select extensions.is((select status||'/'||phase||'/'||(cancel_requested_at is not null)::text from public.eva_nfse_invoices where id=pg_temp.inv('7')),
  'PENDENTE/CONSULTAR/true','ERRO com estorno volta à fila com pedido de cancelamento');

-- Reemitir sempre consulta antes.
select extensions.is(
  (select pg_get_functiondef('public.eva_nfse_retry(uuid,uuid)'::regprocedure) like $$%phase = 'CONSULTAR',%$$),true,
  'Reemitir manda consultar antes de emitir');

-- ═══ 6. DRE em São Paulo ════════════════════════════════════════════════════════════════
insert into public.eva_finance_receivables(id,empresa_id,payment_id,gross_amount_cents,tax_amount_cents,provider_fee_amount_cents,
  net_amount_cents,status,available_at,reversed_at,reversal_reason)
values ('f9a00000-0000-4000-8000-000000000001','f9100000-0000-4000-8000-000000000001','f9900000-0000-4000-8000-000000000008',
  3990,0,0,3990,'reversed','2026-10-30 12:00:00-03','2026-10-31 22:30:00-03','teste');
select private.eva_finance_post_receivable('f9900000-0000-4000-8000-000000000008');
select extensions.is((select entry_date::text||' '||competence_month::text from private.eva_finance_management_entries
  where event_key='receivable_reversal:f9a00000-0000-4000-8000-000000000001' and line_key='gross'),
  '2026-10-31 2026-10-01','estorno às 22h30 do último dia fica no mês dele (São Paulo), não no seguinte');

select * from extensions.finish();
rollback;
