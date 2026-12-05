-- Synthetic database contract only: no patient, provider, or production data.
-- Números do CRM ao vivo (20261027060000, public.eva_crm_funil_resumo): valor por etapa,
-- em negociação, conversão, tempo até a venda, tempo na etapa e "o que mudou hoje".
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

select ok((select p.prosecdef and p.proconfig=array['search_path=""'] from pg_proc p
  where p.oid='public.eva_crm_funil_resumo(uuid,uuid[])'::regprocedure),
  'a função é DEFINER com search_path vazio');
select ok(has_function_privilege('authenticated','public.eva_crm_funil_resumo(uuid,uuid[])','execute')
  and not has_function_privilege('anon','public.eva_crm_funil_resumo(uuid,uuid[])','execute')
  and not has_function_privilege('service_role','public.eva_crm_funil_resumo(uuid,uuid[])','execute'),
  'só authenticated executa; anon e service_role não');

insert into auth.users(id,aud,role,email,created_at,updated_at) values
 ('fa100000-0000-4000-8000-000000000001','authenticated','authenticated','diretoria.resumo@example.invalid',now(),now()),
 ('fa100000-0000-4000-8000-000000000002','authenticated','authenticated','vendedor.resumo@example.invalid',now(),now()),
 ('fa100000-0000-4000-8000-000000000003','authenticated','authenticated','fora.resumo@example.invalid',now(),now());
insert into public.profiles(id,name,active) values
 ('fa100000-0000-4000-8000-000000000001','Synthetic diretoria',true),
 ('fa100000-0000-4000-8000-000000000002','Synthetic vendedor',true),
 ('fa100000-0000-4000-8000-000000000003','Synthetic fora',true) on conflict(id) do update set active=true;
insert into public.crm_empresas(id,name,slug,active) values ('fa200000-0000-4000-8000-000000000001','Resumo sintético','resumo-sintetico',true);
insert into public.crm_empresa_members(empresa_id,user_id,role,active) values
 ('fa200000-0000-4000-8000-000000000001','fa100000-0000-4000-8000-000000000001','admin',true),
 ('fa200000-0000-4000-8000-000000000001','fa100000-0000-4000-8000-000000000002','admin',true);
insert into public.pipelines(id,name,owner_id,empresa_id) values
 ('fa300000-0000-4000-8000-000000000001','Funil sintético','fa100000-0000-4000-8000-000000000001','fa200000-0000-4000-8000-000000000001');
select set_config('eva.funil_sync','on',true);
insert into public.pipeline_stages(id,pipeline_id,name,position,empresa_id,funnel_key,funnel_block,funnel_mode) values
 ('fa400000-0000-4000-8000-000000000001','fa300000-0000-4000-8000-000000000001','Novo lead',0,'fa200000-0000-4000-8000-000000000001','NOVO_LEAD','VENDA','LIVRE'),
 ('fa400000-0000-4000-8000-000000000002','fa300000-0000-4000-8000-000000000001','Em contato',1,'fa200000-0000-4000-8000-000000000001','EM_CONTATO','VENDA','LIVRE'),
 ('fa400000-0000-4000-8000-000000000003','fa300000-0000-4000-8000-000000000001','Cliente ativo',2,'fa200000-0000-4000-8000-000000000001','CLIENTE_ATIVO','CLIENTES','AUTOMATICA');
select set_config('eva.funil_sync','',true);
insert into public.pipeline_sellers(pipeline_id,seller_id,position,empresa_id) values
 ('fa300000-0000-4000-8000-000000000001','fa100000-0000-4000-8000-000000000002',0,'fa200000-0000-4000-8000-000000000001');
-- Lead 1: Novo lead, R$ 100, do vendedor. Lead 2: Em contato, R$ 50, sem vendedor.
-- Lead 3: virou cliente depois de passar por Em contato (venda real).
-- Lead 4: já entrou como cliente (importação), fora da coorte.
insert into public.crm_leads(id,empresa_id,pipeline_id,stage_id,contact_name,contact_number,value,assigned_seller_id,created_at) values
 ('fa500000-0000-4000-8000-000000000001','fa200000-0000-4000-8000-000000000001','fa300000-0000-4000-8000-000000000001','fa400000-0000-4000-8000-000000000001','Synthetic 1',null,100,'fa100000-0000-4000-8000-000000000002',now()-interval '5 days'),
 ('fa500000-0000-4000-8000-000000000002','fa200000-0000-4000-8000-000000000001','fa300000-0000-4000-8000-000000000001','fa400000-0000-4000-8000-000000000002','Synthetic 2',null,50,null,now()-interval '5 days'),
 ('fa500000-0000-4000-8000-000000000003','fa200000-0000-4000-8000-000000000001','fa300000-0000-4000-8000-000000000001','fa400000-0000-4000-8000-000000000003','Synthetic 3',null,80,null,now()-interval '10 days'),
 ('fa500000-0000-4000-8000-000000000004','fa200000-0000-4000-8000-000000000001','fa300000-0000-4000-8000-000000000001','fa400000-0000-4000-8000-000000000003','Synthetic 4',null,80,null,now()-interval '30 days');
delete from public.crm_lead_audit_events where lead_id in (select id from public.crm_leads where empresa_id='fa200000-0000-4000-8000-000000000001');
insert into public.crm_lead_audit_events(empresa_id,lead_id,actor_user_id,source,action,metadata,created_at) values
 ('fa200000-0000-4000-8000-000000000001','fa500000-0000-4000-8000-000000000002','fa100000-0000-4000-8000-000000000002','crm','lead_updated',
   jsonb_build_object('from_stage_id','fa400000-0000-4000-8000-000000000001','to_stage_id','fa400000-0000-4000-8000-000000000002'),now()-interval '2 days'),
 ('fa200000-0000-4000-8000-000000000001','fa500000-0000-4000-8000-000000000003','fa100000-0000-4000-8000-000000000002','crm','lead_updated',
   jsonb_build_object('from_stage_id','fa400000-0000-4000-8000-000000000001','to_stage_id','fa400000-0000-4000-8000-000000000002'),now()-interval '8 days'),
 ('fa200000-0000-4000-8000-000000000001','fa500000-0000-4000-8000-000000000003',null,'crm','lead_updated',
   jsonb_build_object('from_stage_id','fa400000-0000-4000-8000-000000000002','to_stage_id','fa400000-0000-4000-8000-000000000003'),now()-interval '4 days'),
 ('fa200000-0000-4000-8000-000000000001','fa500000-0000-4000-8000-000000000004',null,'crm','lead_updated',
   jsonb_build_object('from_stage_id','fa400000-0000-4000-8000-000000000001','to_stage_id','fa400000-0000-4000-8000-000000000003'),now()-interval '1 day'),
 ('fa200000-0000-4000-8000-000000000001','fa500000-0000-4000-8000-000000000001',null,'crm','lead_updated',
   jsonb_build_object('to_stage_id','fa400000-0000-4000-8000-000000000001'),now());

create function pg_temp.as_user(p_user uuid) returns void language plpgsql as $$ begin
  perform set_config('request.jwt.claim.role','',true);
  perform set_config('request.jwt.claim.sub','',true);
  perform set_config('request.jwt.claims',jsonb_build_object('role','authenticated','sub',p_user)::text,true);
end; $$;
create function pg_temp.sem_jwt() returns void language plpgsql as $$ begin
  perform set_config('request.jwt.claims','',true);
  perform set_config('request.jwt.claim.role','',true);
  perform set_config('request.jwt.claim.sub','',true);
end; $$;

select pg_temp.sem_jwt();
select throws_ok($$select public.eva_crm_funil_resumo('fa300000-0000-4000-8000-000000000001')$$,
  '42501','Entre na sua conta para ver o funil.','sem login é recusado');

select pg_temp.as_user('fa100000-0000-4000-8000-000000000003');
select throws_ok($$select public.eva_crm_funil_resumo('fa300000-0000-4000-8000-000000000001')$$,
  '42501','Funil não encontrado ou fora da sua empresa.','quem não é da empresa é recusado');

-- Dublê: só o usuário 1 é Diretoria neste teste.
create or replace function private.eva_patient_principal_assert(p_empresa uuid)
returns uuid language plpgsql stable security definer set search_path='' as $$
begin
  if auth.uid() is distinct from 'fa100000-0000-4000-8000-000000000001'::uuid then
    raise exception 'patient_principal_access_denied' using errcode='42501'; end if;
  return gen_random_uuid();
end; $$;

select pg_temp.as_user('fa100000-0000-4000-8000-000000000002');
select is(public.eva_crm_funil_resumo('fa300000-0000-4000-8000-000000000001')->>'escopo','CARTEIRA','vendedor vê a própria carteira');
select is((public.eva_crm_funil_resumo('fa300000-0000-4000-8000-000000000001')->'em_negociacao'->>'leads')::integer,1,
  'vendedor tem 1 lead em negociação (o dele)');

select pg_temp.as_user('fa100000-0000-4000-8000-000000000001');
select is(public.eva_crm_funil_resumo('fa300000-0000-4000-8000-000000000001')->>'escopo','EMPRESA','Diretoria vê a empresa');
select is((public.eva_crm_funil_resumo('fa300000-0000-4000-8000-000000000001')->'em_negociacao'->>'leads')::integer,2,
  'em negociação: os 2 leads do bloco Venda');
select is((public.eva_crm_funil_resumo('fa300000-0000-4000-8000-000000000001')->'em_negociacao'->>'valor')::numeric,150::numeric,
  'em negociação: R$ 150 (100 + 50)');
select is((select (e->>'leads')::integer from jsonb_array_elements(public.eva_crm_funil_resumo('fa300000-0000-4000-8000-000000000001')->'etapas') e
  where e->>'funnel_key'='CLIENTE_ATIVO'),2,'a coluna Cliente ativo tem 2 leads');
select is((public.eva_crm_funil_resumo('fa300000-0000-4000-8000-000000000001')->>'coorte')::integer,2,
  'a coorte tem só quem passou por etapa de trabalho (leads 2 e 3)');
select is((public.eva_crm_funil_resumo('fa300000-0000-4000-8000-000000000001')->'alcancaram'->>'CLIENTE_ATIVO')::integer,1,
  'da coorte, 1 virou cliente (a importação direta não conta)');
select is((public.eva_crm_funil_resumo('fa300000-0000-4000-8000-000000000001')->>'dias_ate_venda')::numeric,6.0::numeric,
  'tempo até a venda: criado há 10 dias, cliente há 4 dias = 6 dias');
select is((public.eva_crm_funil_resumo('fa300000-0000-4000-8000-000000000001',array['fa500000-0000-4000-8000-000000000002'::uuid])
  ->'desde'->>'fa500000-0000-4000-8000-000000000002') is not null,true,'devolve há quanto tempo o lead está na etapa');
select is(public.eva_crm_funil_resumo('fa300000-0000-4000-8000-000000000001')->'hoje'->>'total','1',
  'o que mudou hoje: 1 troca de etapa hoje');
select is(public.eva_crm_funil_resumo('fa300000-0000-4000-8000-000000000001')->'hoje'->'itens'->0->>'quem','Eva',
  'troca sem pessoa aparece como feita pela Eva');

select * from finish();
rollback;
