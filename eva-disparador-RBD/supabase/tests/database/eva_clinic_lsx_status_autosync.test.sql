-- Status do cliente -> LSX (20261026250000): flag desligado não muda nada; com ele ligado cada
-- transição de status passa, ou é segurada, antes da reconciliação financeira; pagante em dia
-- nunca é inativado; conflitos e recusas da LSX chegam ao painel de saúde. A projeção financeira
-- e a função de status são trocadas por stubs da própria transação. Sintético, com rollback.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

-- ── Estrutura ────────────────────────────────────────────────────────────────────────────
select extensions.is((select enabled from private.eva_feature_flag_defaults where flag_key='eva.lsx_status_autoapply'),false,
 'flag eva.lsx_status_autoapply nasce desligado');
select extensions.ok((select prosecdef and proconfig @> array['search_path=""'] from pg_proc where oid=f::regprocedure),format('%s é definer com search_path vazio',f))
 from unnest(array['private.eva_clinic_lsx_status_projection(uuid,uuid,uuid)','private.eva_clinic_lsx_client_status(uuid,uuid)',
  'private.eva_clinic_lsx_status_active(text)']) f;
select extensions.ok(not has_function_privilege(r,f,'EXECUTE'),format('%s não executa %s',r,f))
 from unnest(array['anon','authenticated','service_role']) r,
  unnest(array['private.eva_clinic_lsx_status_projection(uuid,uuid,uuid)','private.eva_clinic_lsx_client_status(uuid,uuid)',
   'private.eva_clinic_lsx_status_active(text)','private.eva_system_health_signals()','private.eva_system_health_signals_before_lsx_status()']) f;
select extensions.ok(position('private.eva_clinic_lsx_status_projection(b.empresa_id,b.product_id,b.client_id)' in
  pg_get_functiondef('public.eva_clinic_financial_sync_claim_batch(uuid,uuid,integer)'::regprocedure))>0,'o claim lê a projeção com status');
select extensions.ok(position('private.eva_clinic_access_projection(' in
  pg_get_functiondef('public.eva_clinic_financial_sync_claim_batch(uuid,uuid,integer)'::regprocedure))=0,'o claim não lê mais a projeção sem status');
select extensions.ok(position('private.eva_clinic_lsx_status_projection(q.empresa_id,q.product_id,q.client_id)' in
  pg_get_functiondef('public.eva_clinic_financial_sync_complete(uuid,text,text,text,text,text)'::regprocedure))>0,'o recibo confere a mesma projeção');
select extensions.ok(position($$not in ('PAGANTE','ATRASADO','CANCELADO')$$ in
  pg_get_functiondef('public.eva_clinic_financial_sync_claim_batch(uuid,uuid,integer)'::regprocedure))>0,'o claim pula HOLD (fora de PAGANTE/ATRASADO/CANCELADO)');
select extensions.ok(position($$state->>'clinicalAccessReason' is distinct from 'CLIENT_STATUS_INACTIVE'$$ in
  pg_get_functiondef('public.eva_clinic_financial_sync_claim_batch(uuid,uuid,integer)'::regprocedure))>0,'o claim aceita a inativação pedida pelo status sem contrato');
select extensions.has_trigger('public','eva_event_ledger','trg_eva_clinic_lsx_status_changed','status.changed acorda a reconciliação');
select extensions.ok(not has_function_privilege(r,'private.eva_clinic_lsx_status_changed()','EXECUTE'),format('%s não executa o gatilho',r))
 from unnest(array['anon','authenticated','service_role']) r;

-- ── Stubs: estado financeiro e status por cliente ────────────────────────────────────────
create schema lsx_status_test;
create table lsx_status_test.fin(client_id uuid primary key,state jsonb not null);
create table lsx_status_test.st(client_id uuid primary key,status text not null,detail jsonb not null default '{}');
create or replace function private.eva_clinic_access_projection(p_empresa_id uuid,p_product_id uuid,p_client_id uuid)
returns jsonb language sql stable security definer set search_path='' as $$
 select f.state from lsx_status_test.fin f where f.client_id=p_client_id $$;
create or replace function public.eva_client_status(p_empresa uuid,p_client_ids uuid[] default null)
returns table(client_id uuid,status text,status_since timestamptz,detail jsonb) language sql stable as $$
 select s.client_id,s.status,now(),s.detail from lsx_status_test.st s where p_client_ids is null or s.client_id=any(p_client_ids) $$;

-- Mapa da frente Cortesia: usa o real quando existe (20261026200000 já grava os valores do
-- contrato, com tag e precedência obrigatórias); sem ele, um mapa mínimo com os mesmos valores.
create table if not exists private.eva_client_status_lsx_map(status text primary key,lsx_active boolean not null,lsx_plan_tag text);
do $$ begin
 if not exists(select 1 from private.eva_client_status_lsx_map) then
  insert into private.eva_client_status_lsx_map(status,lsx_active) values
   ('DEGUSTACAO',true),('CORTESIA',true),('PAGANTE',true),('DEPENDENTE',true),('INADIMPLENTE',true),
   ('SUSPENSO',false),('CANCELADO',false),('OPORTUNIDADE',false);
 end if;
end $$;
select is((select m.lsx_active from private.eva_client_status_lsx_map m where m.status='OPORTUNIDADE'),false,
 'OPORTUNIDADE fica inativa na LSX');

insert into public.crm_empresas(id,name,slug,active) values ('ca100000-0000-4000-8000-000000000001','LSX Status Test','lsx-status-test',true);
insert into public.eva_products(code,name,status) values('MOBIMEDICAL','MobiMedical','active') on conflict(code) do update set status='active';
select set_config('test.product',(select id::text from public.eva_products where code='MOBIMEDICAL'),true);
select set_config('test.empresa','ca100000-0000-4000-8000-000000000001',true);

create function lsx_status_test.pagante(v text) returns jsonb language sql as $$
 select jsonb_build_object('financialStatus','PAGANTE','contractId','ca200000-0000-4000-8000-000000000001','providerPlanId',203,
  'coverageUntil','2026-11-26T02:59:59Z','version',encode(extensions.digest(v,'sha256'),'hex')) $$;
create function lsx_status_test.fin_state(s text,v text) returns jsonb language sql as $$
 select jsonb_build_object('financialStatus',s,'contractId','ca200000-0000-4000-8000-000000000001','providerPlanId',null,
  'coverageUntil',null,'version',encode(extensions.digest(v,'sha256'),'hex')) $$;
create function lsx_status_test.set(c text,s text,f jsonb,d jsonb default '{}') returns void language sql as $$
 insert into lsx_status_test.fin values(c::uuid,f) on conflict(client_id) do update set state=excluded.state;
 insert into lsx_status_test.st values(c::uuid,s,d) on conflict(client_id) do update set status=excluded.status,detail=excluded.detail $$;
create function lsx_status_test.proj(c text) returns jsonb language sql as $$
 select private.eva_clinic_lsx_status_projection(current_setting('test.empresa')::uuid,current_setting('test.product')::uuid,c::uuid) $$;
create function lsx_status_test.issue(c text,code text) returns text language sql as $$
 select coalesce((select string_agg(i.status,',' order by i.status) from public.eva_data_quality_issues i
  where i.empresa_id=current_setting('test.empresa')::uuid and i.entity_type='clinic.client_status' and i.entity_id=c::uuid and i.issue_code=code),'none') $$;

-- Cliente 1: o titular que passa por todas as transições.
select lsx_status_test.set('ca300000-0000-4000-8000-000000000001','INADIMPLENTE',lsx_status_test.fin_state('ATRASADO','v-atrasado'));

-- ── Flag desligado: exatamente o estado de hoje ──────────────────────────────────────────
select extensions.is(lsx_status_test.proj('ca300000-0000-4000-8000-000000000001'),lsx_status_test.fin_state('ATRASADO','v-atrasado'),
 'flag desligado: a projeção é o estado financeiro, sem carência');

insert into private.eva_feature_flag_overrides(empresa_id,flag_key,enabled)
 values(current_setting('test.empresa')::uuid,'eva.lsx_status_autoapply',true)
 on conflict(empresa_id,flag_key) do update set enabled=true;

-- ── Transições ───────────────────────────────────────────────────────────────────────────
select lsx_status_test.set('ca300000-0000-4000-8000-000000000001','PAGANTE',lsx_status_test.pagante('v-pago-1'));
select extensions.is(lsx_status_test.proj('ca300000-0000-4000-8000-000000000001'),lsx_status_test.pagante('v-pago-1'),
 'PAGANTE em dia: ativa na LSX com plano e validade do estado');

select lsx_status_test.set('ca300000-0000-4000-8000-000000000001','INADIMPLENTE',lsx_status_test.fin_state('ATRASADO','v-atrasado'));
select extensions.is(lsx_status_test.proj('ca300000-0000-4000-8000-000000000001')->>'financialStatus','HOLD',
 'PAGANTE -> INADIMPLENTE: segura (mantém acesso na carência)');
select extensions.is(lsx_status_test.proj('ca300000-0000-4000-8000-000000000001')->>'lsxHold','GRACE_PERIOD','o motivo é a carência');
select extensions.is(lsx_status_test.issue('ca300000-0000-4000-8000-000000000001','lsx_status_conflict'),'none','carência não é conflito');
select extensions.isnt(lsx_status_test.proj('ca300000-0000-4000-8000-000000000001')->>'version',lsx_status_test.fin_state('ATRASADO','v-atrasado')->>'version',
 'HOLD tem versão própria (nunca casa com um pedido de inativação)');
select extensions.is(lsx_status_test.proj('ca300000-0000-4000-8000-000000000001'),lsx_status_test.proj('ca300000-0000-4000-8000-000000000001'),
 'HOLD é determinístico (idempotente)');

select lsx_status_test.set('ca300000-0000-4000-8000-000000000001','SUSPENSO',lsx_status_test.fin_state('ATRASADO','v-atrasado'));
select extensions.is(lsx_status_test.proj('ca300000-0000-4000-8000-000000000001'),lsx_status_test.fin_state('ATRASADO','v-atrasado'),
 'fim da carência -> SUSPENSO: inativa na LSX');

select lsx_status_test.set('ca300000-0000-4000-8000-000000000001','PAGANTE',lsx_status_test.pagante('v-pago-2'));
select extensions.is(lsx_status_test.proj('ca300000-0000-4000-8000-000000000001'),lsx_status_test.pagante('v-pago-2'),
 'pagou -> PAGANTE: reativa com o novo período');

select lsx_status_test.set('ca300000-0000-4000-8000-000000000001','CANCELADO',lsx_status_test.fin_state('CANCELADO','v-cancelado'));
select extensions.is(lsx_status_test.proj('ca300000-0000-4000-8000-000000000001'),lsx_status_test.fin_state('CANCELADO','v-cancelado'),
 'CANCELADO: inativa na LSX');

-- Cortesia e degustação ativas.
select lsx_status_test.set('ca300000-0000-4000-8000-000000000002','CORTESIA',lsx_status_test.pagante('v-cortesia'));
select extensions.is(lsx_status_test.proj('ca300000-0000-4000-8000-000000000002'),lsx_status_test.pagante('v-cortesia'),'CORTESIA: ativa com o plano da cortesia');
select lsx_status_test.set('ca300000-0000-4000-8000-000000000003','DEGUSTACAO',lsx_status_test.pagante('v-degustacao'));
select extensions.is(lsx_status_test.proj('ca300000-0000-4000-8000-000000000003'),lsx_status_test.pagante('v-degustacao'),'DEGUSTACAO: ativa');

-- ── Nunca inativa pagante em dia ─────────────────────────────────────────────────────────
select lsx_status_test.set('ca300000-0000-4000-8000-000000000004','SUSPENSO',lsx_status_test.pagante('v-pago-em-dia'));
select extensions.is(lsx_status_test.proj('ca300000-0000-4000-8000-000000000004')->>'lsxHold','PAYING_NEVER_INACTIVATED',
 'status inativo com financeiro PAGANTE: segura, não inativa');
select extensions.is(lsx_status_test.issue('ca300000-0000-4000-8000-000000000004','lsx_status_conflict'),'OPEN','o conflito abre item C-Level');
select lsx_status_test.proj('ca300000-0000-4000-8000-000000000004');
select extensions.is((select count(*)::integer from public.eva_data_quality_issues where entity_id='ca300000-0000-4000-8000-000000000004'::uuid),1,
 'repetir a leitura não duplica o item');
select extensions.ok((private.eva_system_health_signals()->'critical') @> '[{"key":"lsx:status_conflict"}]','o conflito aparece no painel de saúde');
select lsx_status_test.set('ca300000-0000-4000-8000-000000000004','PAGANTE',lsx_status_test.pagante('v-pago-em-dia'));
select extensions.is(lsx_status_test.proj('ca300000-0000-4000-8000-000000000004'),lsx_status_test.pagante('v-pago-em-dia'),'status corrigido: segue');
select extensions.is(lsx_status_test.issue('ca300000-0000-4000-8000-000000000004','lsx_status_conflict'),'RESOLVED','e o item fecha');
select lsx_status_test.set('ca300000-0000-4000-8000-000000000004','SUSPENSO',lsx_status_test.pagante('v-pago-em-dia'));
select lsx_status_test.proj('ca300000-0000-4000-8000-000000000004');
select lsx_status_test.set('ca300000-0000-4000-8000-000000000004','PAGANTE',lsx_status_test.pagante('v-pago-em-dia'));
select lsx_status_test.proj('ca300000-0000-4000-8000-000000000004');
select extensions.is(lsx_status_test.issue('ca300000-0000-4000-8000-000000000004','lsx_status_conflict'),'RESOLVED',
 'conflito que volta e fecha de novo não quebra a chave única');

select lsx_status_test.set('ca300000-0000-4000-8000-000000000005','CORTESIA',lsx_status_test.fin_state('CANCELADO','v-cortesia-cancelada'));
select extensions.is(lsx_status_test.proj('ca300000-0000-4000-8000-000000000005')->>'lsxHold','STATUS_ACTIVE_FINANCE_INACTIVE',
 'status ativo com financeiro de inativação (fora da carência): segura e alerta');

-- ── DEPENDENTE segue o titular ───────────────────────────────────────────────────────────
select lsx_status_test.set('ca300000-0000-4000-8000-000000000010','INADIMPLENTE',lsx_status_test.fin_state('ATRASADO','v-titular'));
select lsx_status_test.set('ca300000-0000-4000-8000-000000000011','DEPENDENTE',lsx_status_test.fin_state('ATRASADO','v-dependente'),
 '{"holder_client_id":"ca300000-0000-4000-8000-000000000010"}');
select extensions.is(lsx_status_test.proj('ca300000-0000-4000-8000-000000000011')->>'lsxHold','GRACE_PERIOD','titular na carência: dependente mantém acesso');
select lsx_status_test.set('ca300000-0000-4000-8000-000000000010','SUSPENSO',lsx_status_test.fin_state('ATRASADO','v-titular'));
select extensions.is(lsx_status_test.proj('ca300000-0000-4000-8000-000000000011'),lsx_status_test.fin_state('ATRASADO','v-dependente'),
 'titular SUSPENSO: dependente inativa');
select lsx_status_test.set('ca300000-0000-4000-8000-000000000010','PAGANTE',lsx_status_test.pagante('v-titular-pago'));
select lsx_status_test.set('ca300000-0000-4000-8000-000000000011','DEPENDENTE',lsx_status_test.pagante('v-dependente-pago'),
 '{"holder_client_id":"ca300000-0000-4000-8000-000000000010"}');
select extensions.is(lsx_status_test.proj('ca300000-0000-4000-8000-000000000011'),lsx_status_test.pagante('v-dependente-pago'),
 'titular PAGANTE: dependente ativa');
select lsx_status_test.set('ca300000-0000-4000-8000-000000000011','DEPENDENTE',lsx_status_test.fin_state('CANCELADO','v-dependente-fora'),
 '{"holder_client_id":"ca300000-0000-4000-8000-000000000010"}');
select extensions.is(lsx_status_test.proj('ca300000-0000-4000-8000-000000000011')->>'lsxHold','STATUS_ACTIVE_FINANCE_INACTIVE',
 'titular pagante e dependente com financeiro cancelado: segura e alerta');

-- ── Sem status, fora da sync e consulta grátis encerrada ─────────────────────────────────
insert into lsx_status_test.fin values('ca300000-0000-4000-8000-000000000020',lsx_status_test.fin_state('ATRASADO','v-sem-status'));
select extensions.is(lsx_status_test.proj('ca300000-0000-4000-8000-000000000020')->>'lsxHold','STATUS_UNAVAILABLE','sem status: segura');
select extensions.is(lsx_status_test.issue('ca300000-0000-4000-8000-000000000020','lsx_status_unavailable'),'OPEN','e avisa');
select lsx_status_test.set('ca300000-0000-4000-8000-000000000021','DEGUSTACAO',jsonb_build_object('financialStatus','PENDENTE','version','x'));
select extensions.is(lsx_status_test.proj('ca300000-0000-4000-8000-000000000021'),jsonb_build_object('financialStatus','PENDENTE','version','x'),
 'estado que a sync não leva à LSX: inalterado');
select lsx_status_test.set('ca300000-0000-4000-8000-000000000022','DEGUSTACAO',
 lsx_status_test.fin_state('CANCELADO','v-trial')||jsonb_build_object('clinicalAccessReason','TRIAL_TERMINAL'));
select extensions.is(lsx_status_test.proj('ca300000-0000-4000-8000-000000000022')->>'financialStatus','CANCELADO','consulta grátis encerrada: segue como hoje');

-- ── OPORTUNIDADE (degustação ou cortesia encerrada sem pagar): inativa ───────────────────
select lsx_status_test.set('ca300000-0000-4000-8000-000000000023','OPORTUNIDADE',jsonb_build_object('financialStatus','PENDENTE','version','y'));
select extensions.is(lsx_status_test.proj('ca300000-0000-4000-8000-000000000023')->>'financialStatus','CANCELADO',
 'OPORTUNIDADE sem cobrança: inativa na LSX');
select extensions.is(lsx_status_test.proj('ca300000-0000-4000-8000-000000000023')->>'clinicalAccessReason','CLIENT_STATUS_INACTIVE',
 'com o motivo que o claim aceita sem contrato');
select extensions.ok(lsx_status_test.proj('ca300000-0000-4000-8000-000000000023')->'providerPlanId'='null'::jsonb
 and lsx_status_test.proj('ca300000-0000-4000-8000-000000000023')->'coverageUntil'='null'::jsonb,'sem plano nem validade');
select extensions.is(lsx_status_test.proj('ca300000-0000-4000-8000-000000000023'),lsx_status_test.proj('ca300000-0000-4000-8000-000000000023'),
 'inativação pelo status é determinística (idempotente)');
select lsx_status_test.set('ca300000-0000-4000-8000-000000000024','OPORTUNIDADE',lsx_status_test.fin_state('CANCELADO','v-oportunidade'));
select extensions.is(lsx_status_test.proj('ca300000-0000-4000-8000-000000000024'),lsx_status_test.fin_state('CANCELADO','v-oportunidade'),
 'OPORTUNIDADE com financeiro CANCELADO: inativa pelo estado');
select lsx_status_test.set('ca300000-0000-4000-8000-000000000025','OPORTUNIDADE',lsx_status_test.pagante('v-oportunidade-pago'));
select extensions.is(lsx_status_test.proj('ca300000-0000-4000-8000-000000000025')->>'lsxHold','PAYING_NEVER_INACTIVATED',
 'OPORTUNIDADE com financeiro PAGANTE: segura');

-- ── Status fora do mapa: segura ──────────────────────────────────────────────────────────
select lsx_status_test.set('ca300000-0000-4000-8000-000000000026','DESCONHECIDO',lsx_status_test.fin_state('ATRASADO','v-fora-do-mapa'));
select extensions.is(lsx_status_test.proj('ca300000-0000-4000-8000-000000000026')->>'lsxHold','STATUS_UNAVAILABLE','status sem linha no mapa: segura');

-- ── status.changed: o gatilho nunca derruba o evento ─────────────────────────────────────
select extensions.lives_ok($q$insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,payload)
 values(current_setting('test.empresa')::uuid,current_setting('test.product')::uuid,'client','ca300000-0000-4000-8000-000000000001',
  'status.changed','{"from":"INADIMPLENTE","to":"SUSPENSO"}')$q$,'status.changed é gravado com o gatilho ligado');

-- ── LSX recusou (403): item crítico no painel de saúde ───────────────────────────────────
insert into public.eva_data_quality_issues(empresa_id,product_id,entity_type,entity_id,issue_code,severity,evidence)
 values(current_setting('test.empresa')::uuid,current_setting('test.product')::uuid,'clinic.financial_reconciliation',gen_random_uuid(),
  'lsx_suspension_forbidden','BLOCKING','{}');
select extensions.ok((private.eva_system_health_signals()->'critical') @> '[{"key":"lsx:refused"}]','recusa da LSX aparece no painel de saúde');
select extensions.ok((private.eva_system_health_signals()->'lsxStatus'->>'refused')::integer>=1,'e é contada no resumo');

-- ── Flag desligado de novo: volta ao estado de hoje ──────────────────────────────────────
update private.eva_feature_flag_overrides set enabled=false where empresa_id=current_setting('test.empresa')::uuid and flag_key='eva.lsx_status_autoapply';
select extensions.is(lsx_status_test.proj('ca300000-0000-4000-8000-000000000005'),lsx_status_test.fin_state('CANCELADO','v-cortesia-cancelada'),
 'flag desligado: sem efeito (volta ao estado financeiro)');

select * from extensions.finish();
rollback;
