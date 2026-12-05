-- Matriz de entrada, portal do paciente (tipos): cada tipo de paciente cai no status certo e,
-- com ele, na tela certa (a tela é provada em tests/unit/matriz-entrada-portal-tipos.test.tsx).
-- Sintético, volta no rollback. IDs [PAC-3x]/[PAC-4x] do relatório da frente 11.
-- O estado financeiro por tipo vem de um stub desta transação (mesmo método de
-- eva_revisao_status_dinheiro_20261025); a derivação real do estado já tem prova em
-- eva_patient_monthly_subscription_lifecycle e eva_client_status.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

insert into auth.users(id,aud,role,email,created_at,updated_at) values
 ('a2010000-0000-4000-8000-000000000001','authenticated','authenticated','dono.tipos@example.invalid',now(),now()),
 ('a2010000-0000-4000-8000-000000000002','authenticated','authenticated','fora.tipos@example.invalid',now(),now());
insert into public.profiles(id,name,active) values
 ('a2010000-0000-4000-8000-000000000001','Dono',true),
 ('a2010000-0000-4000-8000-000000000002','Fora',true) on conflict(id) do update set active=true;
insert into public.user_roles(user_id,role) values ('a2010000-0000-4000-8000-000000000001','c_level') on conflict do nothing;
insert into private.eva_c_level_owner(singleton,user_id,appointed_by,appointment_reason)
 values(true,'a2010000-0000-4000-8000-000000000001','a2010000-0000-4000-8000-000000000001','Matriz de entrada: tipos; rollback')
 on conflict(singleton) do update set user_id=excluded.user_id,appointed_by=excluded.appointed_by,appointment_reason=excluded.appointment_reason;
insert into public.eva_identity_profiles(user_id,display_name,email,phone,cpf_digits,eva_role,status,identity_source) values
 ('a2010000-0000-4000-8000-000000000001','Dono','dono.tipos@example.invalid',null,null,'c_level','active','supabase');
insert into public.crm_empresas(id,name,slug,active) values ('a2020000-0000-4000-8000-000000000001','Matriz Tipos','matriz-tipos',true);
insert into public.crm_empresa_members(empresa_id,user_id,role,active) values
 ('a2020000-0000-4000-8000-000000000001','a2010000-0000-4000-8000-000000000001','admin',true);
insert into public.eva_products(code,name,status,sales_enabled,billing_enabled) values('MOBIMEDICAL','MobiMedical','active',true,true)
 on conflict(code) do update set status='active',sales_enabled=true,billing_enabled=true;
select set_config('test.product',(select id::text from public.eva_products where code='MOBIMEDICAL'),true);
select set_config('test.empresa','a2020000-0000-4000-8000-000000000001',true);
insert into public.agents(id,user_id,empresa_id,name,type,status)
 values ('a2030000-0000-4000-8000-000000000001','a2010000-0000-4000-8000-000000000001','a2020000-0000-4000-8000-000000000001','Agente','receptive','active');
insert into public.eva_clinic_product_config(empresa_id,product_id,provider_key,default_agent_id,base_url,enabled,effect_mode,metadata)
 values ('a2020000-0000-4000-8000-000000000001',current_setting('test.product')::uuid,'MOBIMEDICAL','a2030000-0000-4000-8000-000000000001','https://clinic.invalid',true,'ACTIVE','{}');
insert into public.pipelines(id,name,owner_id,empresa_id) values ('a2040000-0000-4000-8000-000000000001','Funil tipos','a2010000-0000-4000-8000-000000000001','a2020000-0000-4000-8000-000000000001');
insert into public.pipeline_stages(id,pipeline_id,name,empresa_id) values ('a2050000-0000-4000-8000-000000000001','a2040000-0000-4000-8000-000000000001','Novo','a2020000-0000-4000-8000-000000000001');
-- Um lead por tipo: 01 pagante, 02 dependente, 03 cortesia, 04 degustação, 05 inadimplente,
-- 06 suspenso, 07 cancelado, 08 oportunidade (cortesia que acabou), 09 lead sem nada (oportunidade).
insert into public.crm_leads(id,empresa_id,pipeline_id,stage_id,contact_name,contact_number)
 select ('a2060000-0000-4000-8000-0000000000'||lpad(n::text,2,'0'))::uuid,'a2020000-0000-4000-8000-000000000001','a2040000-0000-4000-8000-000000000001',
   'a2050000-0000-4000-8000-000000000001','Tipo '||n,'55119991000'||lpad(n::text,2,'0') from generate_series(1,9) n;
insert into public.eva_finance_tenant_legal_identities(empresa_id,cnpj,legal_name,verified_at,verified_by)
 values('a2020000-0000-4000-8000-000000000001','00000000000191','Sintético',now(),'a2010000-0000-4000-8000-000000000001');
insert into public.eva_finance_customers(id,empresa_id,person_kind,legal_name,document,source_lead_id,legacy_source,legacy_id)
 select ('a2080000-0000-4000-8000-0000000000'||lpad(n::text,2,'0'))::uuid,'a2020000-0000-4000-8000-000000000001','person','Cliente '||n,
   (array['52998224725','11144477735','39053344705','86288366757','52513127000','11122233396','01234567890'])[n],
   ('a2060000-0000-4000-8000-0000000000'||lpad(n::text,2,'0'))::uuid,'matriz-teste',n::text
 from generate_series(1,7) n where n in (1,5,6,7);
insert into public.eva_finance_contracts(id,empresa_id,customer_id,source_lead_id,contract_number,status,gross_amount_cents,legacy_source,legacy_id)
 select ('a2090000-0000-4000-8000-0000000000'||lpad(n::text,2,'0'))::uuid,'a2020000-0000-4000-8000-000000000001',
   ('a2080000-0000-4000-8000-0000000000'||lpad(n::text,2,'0'))::uuid,('a2060000-0000-4000-8000-0000000000'||lpad(n::text,2,'0'))::uuid,
   'matriz-'||n,(case n when 6 then 'suspended' when 7 then 'cancelled' else 'active' end),3990,'matriz-teste',n::text
 from generate_series(1,7) n where n in (1,5,6,7);
create function pg_temp.hoje() returns date language sql as $$ select (now() at time zone 'America/Sao_Paulo')::date $$;
insert into public.eva_finance_installments(id,empresa_id,contract_id,installment_number,due_date,amount_cents,status,legacy_source,legacy_id)
 select ('a20a0000-0000-4000-8000-0000000000'||lpad(n::text,2,'0'))::uuid,'a2020000-0000-4000-8000-000000000001',
   ('a2090000-0000-4000-8000-0000000000'||lpad(n::text,2,'0'))::uuid,1,pg_temp.hoje()-(case n when 5 then 5 else 30 end),3990,'overdue','matriz-teste',n::text
 from generate_series(1,7) n where n in (5,6);

-- Estado financeiro por tipo (stub só desta transação).
create schema matriz_test;
create table matriz_test.fin(client_id uuid primary key,state jsonb not null);
insert into matriz_test.fin(client_id,state) values
 ('a2060000-0000-4000-8000-000000000001','{"financialStatus":"PAGANTE","role":"holder","contractId":"a2090000-0000-4000-8000-000000000001","canConsultPaid":true}'),
 ('a2060000-0000-4000-8000-000000000002','{"financialStatus":"PAGANTE","role":"dependent","contractId":"a2090000-0000-4000-8000-000000000001","canConsultPaid":true}'),
 ('a2060000-0000-4000-8000-000000000003','{"financialStatus":"PAGANTE","role":"holder","billingMode":"COURTESY","clinicCourtesyId":"a20b0000-0000-4000-8000-000000000003","courtesyUntil":"2099-01-01T00:00:00Z","canConsultPaid":true}'),
 ('a2060000-0000-4000-8000-000000000005','{"financialStatus":"ATRASADO","role":"holder","contractId":"a2090000-0000-4000-8000-000000000005","canConsultPaid":false}'),
 ('a2060000-0000-4000-8000-000000000006','{"financialStatus":"ATRASADO","role":"holder","contractId":"a2090000-0000-4000-8000-000000000006","canConsultPaid":false}'),
 ('a2060000-0000-4000-8000-000000000007','{"financialStatus":"CANCELADO","role":"holder","contractId":"a2090000-0000-4000-8000-000000000007","canConsultPaid":false}'),
 ('a2060000-0000-4000-8000-000000000008','{"financialStatus":"CANCELADO","role":"holder","billingMode":"COURTESY","clinicCourtesyId":"a20b0000-0000-4000-8000-000000000008","courtesyUntil":"2020-01-01T00:00:00Z","canConsultPaid":false}');
create or replace function private.eva_patient_plan_financial_state(p_empresa_id uuid,p_product_id uuid,p_client_id uuid)
returns jsonb language sql stable security definer set search_path='' as $$
  select f.state from matriz_test.fin f where f.client_id=p_client_id $$;
-- Degustação ativa só para o tipo 04.
create or replace function private.eva_clinic_trial_active(p_empresa uuid)
returns table(client_id uuid,trial_until timestamptz,kind text)
language sql stable security definer set search_path='' as $$
  select 'a2060000-0000-4000-8000-000000000004'::uuid,(now()+interval '5 days'),'CONSULTA'::text $$;
-- O resolve de status lê a degustação por cliente (#849: eva_clinic_trial_active_one).
create or replace function private.eva_clinic_trial_active_one(p_empresa uuid,p_client uuid)
returns table(client_id uuid,trial_until timestamptz,kind text)
language sql stable security definer set search_path='' as $$
  select c.client_id,c.trial_until,c.kind from private.eva_clinic_trial_active(p_empresa) c
  where c.client_id=p_client $$;

create function pg_temp.como(p_user uuid) returns void language plpgsql as $$ begin
  perform set_config('request.jwt.claim.role','',true);
  perform set_config('request.jwt.claim.sub','',true);
  perform set_config('request.jwt.claims',jsonb_build_object('role','authenticated','sub',p_user)::text,true);
end $$;
create function pg_temp.status(p_n integer) returns text language sql as $$
  select s.status from public.eva_client_status(current_setting('test.empresa')::uuid,
    array[('a2060000-0000-4000-8000-0000000000'||lpad(p_n::text,2,'0'))::uuid]) s $$;
create function pg_temp.detalhe(p_n integer) returns jsonb language sql as $$
  select s.detail from public.eva_client_status(current_setting('test.empresa')::uuid,
    array[('a2060000-0000-4000-8000-0000000000'||lpad(p_n::text,2,'0'))::uuid]) s $$;

select pg_temp.como('a2010000-0000-4000-8000-000000000001');
set local role authenticated;
select extensions.is(pg_temp.status(1),'PAGANTE','[PAC-30] titular pagante');
select extensions.is(pg_temp.status(2),'DEPENDENTE','[PAC-31] dependente');
select extensions.is(pg_temp.status(3),'CORTESIA','[PAC-32] cortesia');
select extensions.is(pg_temp.status(4),'DEGUSTACAO','[PAC-33] degustação');
select extensions.is(pg_temp.status(5),'INADIMPLENTE','[PAC-34] inadimplente (5 dias de atraso, dentro da carência)');
select extensions.is(pg_temp.status(6),'SUSPENSO','[PAC-35] suspenso (contrato suspenso com parcela vencida)');
select extensions.is(pg_temp.status(7),'CANCELADO','[PAC-36] cancelado (teve plano pago e cancelou)');
select extensions.is(pg_temp.status(8),'OPORTUNIDADE','[PAC-37] cortesia que acabou sem pagamento vira oportunidade, nunca cancelado');
select extensions.is(pg_temp.status(9),'OPORTUNIDADE','[PAC-37] lead sem plano, cortesia nem degustação também é oportunidade (recebe oferta)');
select extensions.is(pg_temp.detalhe(9)->>'lsx_active','false','[PAC-37] e fica inativo na LSX');

-- Quem está ativo na LSX (e, portanto, quem recebe cobrança e atendimento) segue a regra do dono.
select extensions.is(pg_temp.detalhe(1)->>'lsx_active','true','[PAC-30] pagante ativo na LSX');
select extensions.is(pg_temp.detalhe(2)->>'lsx_active','true','[PAC-31] dependente ativo na LSX');
select extensions.is(pg_temp.detalhe(3)->>'lsx_active','true','[PAC-32] cortesia ativa na LSX');
select extensions.is(pg_temp.detalhe(4)->>'lsx_active','true','[PAC-33] degustação ativa na LSX');
select extensions.is(pg_temp.detalhe(5)->>'lsx_active','true','[PAC-34] inadimplente segue ativo durante a carência');
select extensions.is(pg_temp.detalhe(6)->>'lsx_active','false','[PAC-35] suspenso é inativado na LSX');
select extensions.is(pg_temp.detalhe(7)->>'lsx_active','false','[PAC-36] cancelado é inativo na LSX');
select extensions.is(pg_temp.detalhe(8)->>'lsx_active','false','[PAC-37] oportunidade é inativa na LSX');
select extensions.ok((pg_temp.detalhe(5)->>'overdue_since')::date = pg_temp.hoje()-5,'[PAC-34] o atraso conta desde a parcela mais antiga');
select extensions.is((pg_temp.detalhe(2))->>'holder_client_id', 'a2060000-0000-4000-8000-000000000001', '[PAC-31] o dependente aponta para o titular');
reset role;

-- Precedência: cancelado vence suspenso, que vence inadimplente, que vence pagante.
select extensions.is((select string_agg(status,',' order by precedence desc) from private.eva_client_status_lsx_map),
  'CANCELADO,SUSPENSO,INADIMPLENTE,PAGANTE,DEPENDENTE,CORTESIA,DEGUSTACAO,OPORTUNIDADE','[PAC-3x] precedência dos oito tipos');
-- Cobrança: cortesia, degustação e dependente nunca geram parcela própria.
select extensions.is((select count(*)::integer from public.eva_finance_contracts c
  where c.source_lead_id in ('a2060000-0000-4000-8000-000000000002','a2060000-0000-4000-8000-000000000003','a2060000-0000-4000-8000-000000000004')),0,
  '[PAC-31] dependente, cortesia e degustação não têm contrato de cobrança próprio');

-- Um estranho (outra empresa) não lê o status de ninguém.
select pg_temp.como('a2010000-0000-4000-8000-000000000002');
set local role authenticated;
select extensions.throws_ok($$select public.eva_client_status_resolve('a2020000-0000-4000-8000-000000000001','a2060000-0000-4000-8000-000000000001')$$,
  '42501','client_status_access_denied','[PAC-3x] quem não é da empresa não lê o status do paciente');
reset role;

-- [PAC-43] Link de vídeo: reaproveita até 45 minutos; depois expira (sem prova de estar aberto na LSX).
insert into public.crm_empresas(id,name,slug,active) values ('a20c0000-0000-4000-8000-000000000001','Link fresco','link-fresco-matriz',true);
create function pg_temp.sessao(p_age interval,p_open interval) returns uuid language plpgsql as $$
declare v uuid;
begin
 update private.eva_clinic_emergency_sessions set status='FINISHED' where status='ACTIVE';
 insert into private.eva_clinic_emergency_sessions(empresa_id,product_id,beneficiary_client_id,actor_user_id,idempotency_key,status,access_kind,consultation_code,magic_link,created_at,provider_open_confirmed_at)
 values('a2020000-0000-4000-8000-000000000001',current_setting('test.product')::uuid,'a2060000-0000-4000-8000-000000000001','a2010000-0000-4000-8000-000000000001',gen_random_uuid(),'ACTIVE','PAID','CODE1','https://clinic.invalid/s/x',now()-p_age,case when p_open is null then null else now()-p_open end)
 returning id into v;
 return v;
end $$;
create function pg_temp.sit(p uuid) returns text language sql as $$ select status from private.eva_clinic_emergency_sessions where id=p $$;
create function pg_temp.varre() returns integer language sql as $$
 select private.eva_clinic_emergency_session_expire_stale('a2020000-0000-4000-8000-000000000001',current_setting('test.product')::uuid,'a2060000-0000-4000-8000-000000000001') $$;
select set_config('test.s1',pg_temp.sessao(interval '10 minutes',null)::text,true);
select pg_temp.varre();
select extensions.is(pg_temp.sit(current_setting('test.s1')::uuid),'ACTIVE','[PAC-43] sessão de 10 minutos é reaproveitada');
select set_config('test.s2',pg_temp.sessao(interval '44 minutes',null)::text,true);
select pg_temp.varre();
select extensions.is(pg_temp.sit(current_setting('test.s2')::uuid),'ACTIVE','[PAC-43] sessão de 44 minutos ainda é reaproveitada');
select set_config('test.s3',pg_temp.sessao(interval '50 minutes',null)::text,true);
select pg_temp.varre();
select extensions.is(pg_temp.sit(current_setting('test.s3')::uuid),'EXPIRED','[PAC-43] sessão de 50 minutos sem prova de estar aberta expira');
select extensions.is((select magic_link from private.eva_clinic_emergency_sessions where id=current_setting('test.s3')::uuid),null,'[PAC-43] e o link antigo é apagado');
select set_config('test.s4',pg_temp.sessao(interval '2 hours',interval '5 minutes')::text,true);
select pg_temp.varre();
select extensions.is(pg_temp.sit(current_setting('test.s4')::uuid),'ACTIVE','[PAC-43] aberta na LSX há 5 minutos mantém a sessão');

select * from extensions.finish();
rollback;
