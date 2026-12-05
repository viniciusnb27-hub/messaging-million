-- 20261109110006 (trem vender, frente cobranca): multa automática só com aviso comprovado.
-- O caminho com aviso, de ponta a ponta, está em eva_cobranca_regras_dono.test.sql (caso 6). Aqui fica
-- a prova do aviso. O ramo sem aviso dentro do cancelamento é conferido pela definição.
-- Fixtures sintéticas, desfeitas no rollback; nenhum provedor é chamado.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

select extensions.ok((select not enabled from private.eva_feature_flag_defaults
  where flag_key = 'eva.cobranca_multa_sem_aviso'), 'the escape flag is born off: the protection holds with no action');
select extensions.ok((select bool_and(not has_function_privilege(r.rolname,
    'private.eva_billing_fine_notice_proven(uuid,uuid)', 'EXECUTE'))
  from (values ('anon'), ('authenticated'), ('service_role')) r(rolname)), 'no API role executes the proof');
select extensions.ok(strpos(pg_get_functiondef('private.eva_billing_nonpayment_cancel(uuid,uuid,uuid,text,integer,timestamptz)'::regprocedure),
    'private.eva_billing_fine_notice_proven(p_empresa, n.id)') > 0
  and strpos(pg_get_functiondef('private.eva_billing_nonpayment_cancel(uuid,uuid,uuid,text,integer,timestamptz)'::regprocedure),
    'multa_sem_aviso_comprovado') > 0, 'the cancel checks the proof and raises the alert');

insert into auth.users(id, email) values ('a1150000-0000-4000-8000-000000000001', 'aviso@example.invalid');
insert into public.profiles(id, active) values ('a1150000-0000-4000-8000-000000000001', true)
  on conflict (id) do update set active = true;
insert into public.crm_empresas(id, name, slug, active) values
  ('a1151000-0000-4000-8000-000000000001', 'Aviso fixture', 'aviso-fixture', true),
  ('a1151000-0000-4000-8000-000000000002', 'Aviso outra', 'aviso-outra', true);
insert into public.pipelines(id, name, owner_id, empresa_id)
  values ('a1152000-0000-4000-8000-000000000001', 'Aviso', 'a1150000-0000-4000-8000-000000000001', 'a1151000-0000-4000-8000-000000000001');
insert into public.pipeline_stages(id, pipeline_id, name, empresa_id)
  values ('a1152000-0000-4000-8000-000000000002', 'a1152000-0000-4000-8000-000000000001', 'Aviso', 'a1151000-0000-4000-8000-000000000001');
insert into public.crm_leads(id, empresa_id, pipeline_id, stage_id, contact_name)
  values ('a1153000-0000-4000-8000-000000000001', 'a1151000-0000-4000-8000-000000000001', 'a1152000-0000-4000-8000-000000000001',
    'a1152000-0000-4000-8000-000000000002', 'Paciente sintético');
insert into public.eva_finance_customers(id, empresa_id, person_kind, legal_name, source_lead_id, legacy_source, legacy_id)
  values ('a1154000-0000-4000-8000-000000000001', 'a1151000-0000-4000-8000-000000000001', 'person', 'Paciente sintético',
    'a1153000-0000-4000-8000-000000000001', 'aviso-test', 'cu1');
insert into public.eva_finance_contracts(id, empresa_id, customer_id, source_lead_id, contract_number, status, gross_amount_cents,
  legacy_source, legacy_id)
values ('a1155000-0000-4000-8000-000000000001', 'a1151000-0000-4000-8000-000000000001', 'a1154000-0000-4000-8000-000000000001',
  'a1153000-0000-4000-8000-000000000001', 'AVISO-1', 'active', 3990, 'aviso-test', 'k1');
insert into public.eva_finance_installments(id, empresa_id, contract_id, installment_number, due_date, amount_cents, status,
  legacy_source, legacy_id)
values ('a1156000-0000-4000-8000-000000000001', 'a1151000-0000-4000-8000-000000000001', 'a1155000-0000-4000-8000-000000000001',
  1, public.eva_today() - 30, 3990, 'overdue', 'aviso-test', 'i1');

create function pg_temp.proven(p_empresa uuid default 'a1151000-0000-4000-8000-000000000001') returns boolean language sql as $$
  select private.eva_billing_fine_notice_proven(p_empresa, 'a1156000-0000-4000-8000-000000000001')
$$;
create function pg_temp.message(p_status text, p_step text, p_sent timestamptz) returns void language sql as $$
  insert into private.eva_billing_dunning_messages(empresa_id, installment_id, contract_id, step, scheduled_for, status, sent_at)
  values ('a1151000-0000-4000-8000-000000000001', 'a1156000-0000-4000-8000-000000000001', 'a1155000-0000-4000-8000-000000000001',
    p_step, public.eva_today() - 29, p_status, p_sent)
$$;

select extensions.ok(not pg_temp.proven(), 'no reminder: not proven');
select pg_temp.message('PLANNED', 'D_PLUS_1', null);
select extensions.ok(not pg_temp.proven(), 'a planned reminder proves nothing');
select pg_temp.message('FAILED', 'D_PLUS_3', null);
select extensions.ok(not pg_temp.proven(), 'a failed reminder proves nothing');
select pg_temp.message('SENT', 'D0', now() - interval '29 days');
select extensions.ok(pg_temp.proven(), 'a sent reminder of this installment is the proof');
select extensions.ok(not pg_temp.proven('a1151000-0000-4000-8000-000000000002'), 'the proof never crosses companies');

delete from private.eva_billing_dunning_messages where installment_id = 'a1156000-0000-4000-8000-000000000001';
insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled)
values ('a1151000-0000-4000-8000-000000000001', 'eva.cobranca_multa_sem_aviso', true);
select extensions.ok(pg_temp.proven(), 'with the escape flag on, the old behavior returns');

select * from extensions.finish();
rollback;
