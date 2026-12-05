-- Lead do Instagram/Facebook (20261031237600) e marco Cliente ativo (20261031237500): gate por flag,
-- página em duas empresas, limite diário de DM e ClienteAtivo sem retroativo. Sintético, com rollback.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

select extensions.is((select enabled from private.eva_feature_flag_defaults where flag_key='eva.meta_social_inbound'),false,'flag nasce desligada');
select extensions.ok(has_function_privilege('service_role',f,'EXECUTE')
 and not has_function_privilege('anon',f,'EXECUTE') and not has_function_privilege('authenticated',f,'EXECUTE'),format('%s só service_role',f))
 from unnest(array['public.eva_meta_social_gate(text[])','public.eva_meta_social_dm_allow(uuid,text)']) f;
select extensions.ok((select relrowsecurity from pg_class where oid='private.eva_meta_social_dm_hits'::regclass),'hits com RLS');
select extensions.ok(not has_table_privilege(r,'private.eva_meta_social_dm_hits','SELECT'),format('%s não lê hits',r))
 from unnest(array['anon','authenticated','service_role']) r;

-- Fixture: duas empresas, uma fonte em cada.
insert into auth.users(id,aud,role,email,created_at,updated_at) values
 ('f1500000-0000-4000-8000-000000000001','authenticated','authenticated','owner.social@example.invalid',now(),now());
insert into public.crm_empresas(id,name,slug,active) values
 ('f1510000-0000-4000-8000-000000000001','Social A','social-a',true),
 ('f1510000-0000-4000-8000-000000000002','Social B','social-b',true);
insert into public.pipelines(id,name,owner_id,empresa_id) values
 ('f1540000-0000-4000-8000-000000000001','A','f1500000-0000-4000-8000-000000000001','f1510000-0000-4000-8000-000000000001'),
 ('f1540000-0000-4000-8000-000000000002','B','f1500000-0000-4000-8000-000000000001','f1510000-0000-4000-8000-000000000002');
insert into private.eva_lead_intake_sources(source_key,empresa_id,pipeline_id,meta_page_ids,active) values
 ('social-a','f1510000-0000-4000-8000-000000000001','f1540000-0000-4000-8000-000000000001','{"111","17841400000000001"}',true);

create function pg_temp.as_service() returns void language plpgsql as $$ begin
 perform set_config('request.jwt.claims','{"role":"service_role"}',true);
 perform set_config('request.jwt.claim.role','service_role',true);
end; $$;
select pg_temp.as_service();

-- Flag desligada: gate fechado.
select extensions.is(public.eva_meta_social_gate(null)->>'enabled','false','flag off: gate geral fechado');
select extensions.is(public.eva_meta_social_gate('{"111"}')->>'enabled','false','flag off: gate da página fechado');

insert into private.eva_feature_flag_overrides(empresa_id,flag_key,enabled)
 values('f1510000-0000-4000-8000-000000000001','eva.meta_social_inbound',true);
select extensions.is(public.eva_meta_social_gate(null)->>'enabled','true','flag on: gate geral aberto');
select extensions.is(public.eva_meta_social_gate('{"111"}')->>'source_key','social-a','flag on: página da fonte abre');
select extensions.is(public.eva_meta_social_gate('{"999"}')->>'enabled','false','página desconhecida fechada');

-- Mesma página em outra empresa: o cadastro é recusado.
select extensions.throws_ok(
 $q$insert into private.eva_lead_intake_sources(source_key,empresa_id,pipeline_id,meta_page_ids,active)
    values('social-b','f1510000-0000-4000-8000-000000000002','f1540000-0000-4000-8000-000000000002','{"111"}',true)$q$,
 '23505','meta_page_id_em_outra_empresa','page id repetido em outra empresa é recusado');
-- Página própria da outra empresa entra, e a duplicada que já existia (inserida sem gatilho) fecha o gate.
insert into private.eva_lead_intake_sources(source_key,empresa_id,pipeline_id,meta_page_ids,active)
 values('social-b','f1510000-0000-4000-8000-000000000002','f1540000-0000-4000-8000-000000000002','{"222"}',true);
alter table private.eva_lead_intake_sources disable trigger eva_meta_page_ids_unique;
update private.eva_lead_intake_sources set meta_page_ids='{"111"}' where source_key='social-b';
alter table private.eva_lead_intake_sources enable trigger eva_meta_page_ids_unique;
insert into private.eva_feature_flag_overrides(empresa_id,flag_key,enabled)
 values('f1510000-0000-4000-8000-000000000002','eva.meta_social_inbound',true);
select extensions.is(public.eva_meta_social_gate('{"111"}')->>'enabled','false','página em duas empresas: gate recusa');

-- Limite diário de DM por remetente: 3 passam, a 4ª não; outro remetente passa.
select extensions.is(public.eva_meta_social_dm_allow('f1510000-0000-4000-8000-000000000001','9001'),true,'DM 1 passa');
select public.eva_meta_social_dm_allow('f1510000-0000-4000-8000-000000000001','9001');
select public.eva_meta_social_dm_allow('f1510000-0000-4000-8000-000000000001','9001');
select extensions.is(public.eva_meta_social_dm_allow('f1510000-0000-4000-8000-000000000001','9001'),false,'DM 4 do mesmo remetente barra');
select extensions.is(public.eva_meta_social_dm_allow('f1510000-0000-4000-8000-000000000001','9002'),true,'outro remetente passa');
select extensions.ok(not exists(select 1 from private.eva_meta_social_dm_hits where sender_hash in ('9001','9002')),'remetente só como hash');

-- Cliente ativo: só PAGANTE, uma vez, sem retroativo.
insert into public.pipeline_stages(id,pipeline_id,name,empresa_id) values
 ('f1550000-0000-4000-8000-000000000001','f1540000-0000-4000-8000-000000000001','Novo','f1510000-0000-4000-8000-000000000001');
insert into public.crm_leads(id,empresa_id,pipeline_id,stage_id,contact_name,contact_number) values
 ('f1560000-0000-4000-8000-000000000001','f1510000-0000-4000-8000-000000000001','f1540000-0000-4000-8000-000000000001','f1550000-0000-4000-8000-000000000001','Lead Ativo','41991110001'),
 ('f1560000-0000-4000-8000-000000000002','f1510000-0000-4000-8000-000000000001','f1540000-0000-4000-8000-000000000001','f1550000-0000-4000-8000-000000000001','Lead Antigo','41991110002');
insert into private.eva_feature_flag_overrides(empresa_id,flag_key,enabled)
 values('f1510000-0000-4000-8000-000000000001','eva.ads_conversions',true),
       -- Google só entra na fila com a flag própria (20261101110000).
       ('f1510000-0000-4000-8000-000000000001','eva.ads_conversions_google',true);
create function pg_temp.status(p_lead uuid,p_before text,p_after text,p_reason text) returns void language sql as $$
 insert into public.eva_event_ledger(empresa_id,aggregate_type,aggregate_id,event_type,reason_code,payload)
 values('f1510000-0000-4000-8000-000000000001','client',p_lead,'status.changed',p_reason,
  jsonb_build_object('client_id',p_lead,'status_before',p_before,'status_after',p_after));
$$;
create function pg_temp.jobs(p_lead uuid) returns integer language sql as $$
 select count(*)::integer from private.eva_ads_conversion_jobs where lead_id=p_lead and conversion='ClienteAtivo';
$$;
select pg_temp.status('f1560000-0000-4000-8000-000000000001','DEGUSTACAO','DEGUSTACAO','SYSTEM_RECONCILIATION');
select extensions.is(pg_temp.jobs('f1560000-0000-4000-8000-000000000001'),0,'status que não é PAGANTE não conta');
select pg_temp.status('f1560000-0000-4000-8000-000000000001','DEGUSTACAO','PAGANTE','SYSTEM_RECONCILIATION');
select pg_temp.status('f1560000-0000-4000-8000-000000000001','EM_ATRASO','PAGANTE','SYSTEM_RECONCILIATION');
select extensions.is(pg_temp.jobs('f1560000-0000-4000-8000-000000000001'),2,'virou PAGANTE: um pedido Meta e um Google, 2ª virada não duplica');
select pg_temp.status('f1560000-0000-4000-8000-000000000002',null,'PAGANTE','SYSTEM_RECONCILIATION');
select extensions.is(pg_temp.jobs('f1560000-0000-4000-8000-000000000002'),0,'primeira reconciliação de cliente antigo não é retroativa');

select * from extensions.finish();
rollback;
