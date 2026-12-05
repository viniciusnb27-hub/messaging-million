-- Synthetic database contract only: no patient, provider, or production data.
-- Funil único da MobiMedical ligado ao status do cliente (20261026910000 e 20261026910100):
-- 12 etapas em 3 blocos, status -> etapa automático por evento, opt-out, parcela e
-- reconciliador, e etapa -> status com bloqueio no banco das etapas que só o pagamento muda.
-- O status vem de um dublê de public.eva_client_status_resolve (tabela sintética), para testar
-- só a regra do funil; a regra do status tem os próprios testes (eva_client_status*).
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

-- ── Contrato de segurança ──────────────────────────────────────────────────────────────────
select ok((select bool_and(p.prosecdef and p.proconfig=array['search_path=""']) from pg_proc p
  where p.oid in ('public.eva_funil_acao_etapa(uuid,text,text,boolean)'::regprocedure,
    'public.eva_funil_reconciliar(uuid,uuid,integer)'::regprocedure,
    'private.eva_funil_sync_lead(uuid)'::regprocedure,'private.eva_funil_lead_status(uuid,uuid)'::regprocedure,
    'private.eva_funil_guarda_etapa()'::regprocedure,'private.eva_funil_instalar(uuid)'::regprocedure)),
  'as funções do funil são DEFINER com search_path vazio');
select ok(has_function_privilege('authenticated','public.eva_funil_acao_etapa(uuid,text,text,boolean)','execute')
  and not has_function_privilege('anon','public.eva_funil_acao_etapa(uuid,text,text,boolean)','execute')
  and not has_function_privilege('service_role','public.eva_funil_acao_etapa(uuid,text,text,boolean)','execute')
  and has_function_privilege('authenticated','public.eva_funil_reconciliar(uuid,uuid,integer)','execute')
  and has_function_privilege('service_role','public.eva_funil_reconciliar(uuid,uuid,integer)','execute')
  and not has_function_privilege('anon','public.eva_funil_reconciliar(uuid,uuid,integer)','execute'),
  'só authenticated chama a ação; o reconciliador também aceita service_role; anon nunca');
select ok(not exists(select 1 from pg_proc p join pg_namespace n on n.oid=p.pronamespace
  where n.nspname='private' and p.proname like 'eva_funil_%'
    and (has_function_privilege('anon',p.oid,'execute') or has_function_privilege('authenticated',p.oid,'execute')
      or has_function_privilege('service_role',p.oid,'execute'))),
  'as funções private do funil não têm EXECUTE para os papéis da API');
select ok(exists(select 1 from pg_trigger where tgname='eva_funil_guarda_etapa' and tgrelid='public.crm_leads'::regclass)
  and exists(select 1 from pg_trigger where tgname='eva_funil_on_evento' and tgrelid='public.eva_event_ledger'::regclass)
  and exists(select 1 from pg_trigger where tgname='eva_funil_on_optout' and tgrelid='public.crm_contact_suppressions'::regclass)
  and exists(select 1 from pg_trigger where tgname='eva_funil_on_parcela' and tgrelid='public.eva_finance_installments'::regclass)
  and exists(select 1 from pg_trigger where tgname='eva_funil_on_contrato' and tgrelid='public.eva_finance_contracts'::regclass),
  'os gatilhos de sincronia e a guarda existem');

-- ── Decisão status -> etapa (função pura) ──────────────────────────────────────────────────
select is(private.eva_funil_etapa_alvo('PAGANTE','NOVO_LEAD',false,false,false),'CLIENTE_ATIVO','PAGANTE vai para Cliente ativo');
select is(private.eva_funil_etapa_alvo('DEPENDENTE',null,false,false,false),'CLIENTE_ATIVO','DEPENDENTE fica junto do titular, em Cliente ativo');
select is(private.eva_funil_etapa_alvo('CORTESIA','PROPOSTA',false,false,false),'CORTESIA','CORTESIA vai para Cortesia');
select is(private.eva_funil_etapa_alvo('DEGUSTACAO','EM_CONTATO',false,false,false),'DEGUSTACAO','DEGUSTACAO vai para Degustação');
select is(private.eva_funil_etapa_alvo('INADIMPLENTE','CLIENTE_ATIVO',false,false,false),'EM_ATRASO','INADIMPLENTE vai para Em atraso');
select is(private.eva_funil_etapa_alvo('SUSPENSO','EM_ATRASO',false,false,false),'SUSPENSO','SUSPENSO vai para Suspenso');
select is(private.eva_funil_etapa_alvo('CANCELADO','SUSPENSO',false,false,false),'CANCELADO','CANCELADO vai para Cancelado');
select is(private.eva_funil_etapa_alvo('PAGANTE','PERDIDO',true,true,false),'CLIENTE_ATIVO','cliente pagante sai de Perdido mesmo com opt-out');
select is(private.eva_funil_etapa_alvo('OPORTUNIDADE','QUALIFICADO',true,false,false),'PERDIDO','OPORTUNIDADE com opt-out vai para Perdido');
select is(private.eva_funil_etapa_alvo('OPORTUNIDADE','PROPOSTA',false,true,false),'PERDIDO','OPORTUNIDADE marcada como perdida vai para Perdido');
select is(private.eva_funil_etapa_alvo(null,'NOVO_LEAD',false,false,false),'PERDIDO','sem status (arquivado) vai para Perdido');
select is(private.eva_funil_etapa_alvo('OPORTUNIDADE','PROPOSTA',false,false,true),'AGUARDANDO_PAGAMENTO','contrato em rascunho com PIX vai para Aguardando pagamento');
select is(private.eva_funil_etapa_alvo('OPORTUNIDADE','QUALIFICADO',false,false,false),'QUALIFICADO','OPORTUNIDADE em etapa livre fica onde está');
select is(private.eva_funil_etapa_alvo('OPORTUNIDADE','PERDIDO',false,false,false),'PERDIDO','perdido à mão fica em Perdido');
select is(private.eva_funil_etapa_alvo('OPORTUNIDADE','DEGUSTACAO',false,false,false),'EM_CONTATO','degustação que acabou sem pagamento volta para Em contato');
select is(private.eva_funil_etapa_alvo('OPORTUNIDADE','CORTESIA',false,false,false),'EM_CONTATO','cortesia que acabou sem pagamento volta para Em contato');
select is(private.eva_funil_etapa_alvo('OPORTUNIDADE','AGUARDANDO_PAGAMENTO',false,false,false),'EM_CONTATO','PIX cancelado sem pagamento volta para Em contato');
select is(private.eva_funil_etapa_alvo('OPORTUNIDADE',null,false,false,false),'NOVO_LEAD','fora de etapa do funil começa em Novo lead');

-- ── Fixture ────────────────────────────────────────────────────────────────────────────────
insert into auth.users(id,aud,role,email,created_at,updated_at) values
 ('f9100000-0000-4000-8000-000000000001','authenticated','authenticated','diretoria.funil@example.invalid',now(),now()),
 ('f9100000-0000-4000-8000-000000000002','authenticated','authenticated','vendedor.funil@example.invalid',now(),now()),
 ('f9100000-0000-4000-8000-000000000003','authenticated','authenticated','fora.funil@example.invalid',now(),now());
insert into public.profiles(id,name,active) values
 ('f9100000-0000-4000-8000-000000000001','Synthetic diretoria',true),
 ('f9100000-0000-4000-8000-000000000002','Synthetic vendedor',true),
 ('f9100000-0000-4000-8000-000000000003','Synthetic fora',true) on conflict(id) do update set active=true;
insert into public.crm_empresas(id,name,slug,active) values ('f9200000-0000-4000-8000-000000000001','Funil sintético','funil-sintetico',true);
insert into public.crm_empresa_members(empresa_id,user_id,role,active) values
 ('f9200000-0000-4000-8000-000000000001','f9100000-0000-4000-8000-000000000001','admin',true),
 ('f9200000-0000-4000-8000-000000000001','f9100000-0000-4000-8000-000000000002','admin',true);
insert into public.pipelines(id,name,owner_id,empresa_id) values
 ('f9300000-0000-4000-8000-000000000001','Comercial sintético','f9100000-0000-4000-8000-000000000001','f9200000-0000-4000-8000-000000000001'),
 ('f9300000-0000-4000-8000-000000000002','Outro produto','f9100000-0000-4000-8000-000000000001','f9200000-0000-4000-8000-000000000001');
insert into public.pipeline_stages(id,pipeline_id,name,position,empresa_id) values
 ('f9400000-0000-4000-8000-000000000001','f9300000-0000-4000-8000-000000000001','Importado',0,'f9200000-0000-4000-8000-000000000001'),
 ('f9400000-0000-4000-8000-000000000002','f9300000-0000-4000-8000-000000000001','Qualificacao',1,'f9200000-0000-4000-8000-000000000001'),
 ('f9400000-0000-4000-8000-000000000003','f9300000-0000-4000-8000-000000000001','Proposta',2,'f9200000-0000-4000-8000-000000000001'),
 ('f9400000-0000-4000-8000-000000000011','f9300000-0000-4000-8000-000000000002','Novo',0,'f9200000-0000-4000-8000-000000000001'),
 ('f9400000-0000-4000-8000-000000000012','f9300000-0000-4000-8000-000000000002','Fechado',1,'f9200000-0000-4000-8000-000000000001');
insert into public.crm_leads(id,empresa_id,pipeline_id,stage_id,contact_name,contact_number)
select ('f9500000-0000-4000-8000-0000000000'||lpad(g::text,2,'0'))::uuid,'f9200000-0000-4000-8000-000000000001',
  'f9300000-0000-4000-8000-000000000001','f9400000-0000-4000-8000-000000000001','Synthetic '||g,null
from generate_series(1,12) g;
insert into public.crm_leads(id,empresa_id,pipeline_id,stage_id,contact_name,contact_number) values
 ('f9500000-0000-4000-8000-000000000099','f9200000-0000-4000-8000-000000000001','f9300000-0000-4000-8000-000000000002',
  'f9400000-0000-4000-8000-000000000011','Synthetic outro',null);

-- Dublês: status único, Diretoria, degustação e cortesia (só nesta transação).
create table public.funil_teste_status(client_id uuid primary key, status text not null);
create table public.funil_teste_chamadas(acao text not null, via text);
create or replace function public.eva_client_status_resolve(p_empresa uuid, p_client_id uuid)
returns jsonb language sql stable security definer set search_path='' as $$
  select jsonb_build_object('status',(select case when t.status='NULO' then null else coalesce(t.status,'OPORTUNIDADE') end
    from (select (select s.status from public.funil_teste_status s where s.client_id=p_client_id) status) t))
$$;
create or replace function private.eva_patient_principal_assert(p_empresa uuid)
returns uuid language plpgsql stable security definer set search_path='' as $$
begin
  if auth.uid() is distinct from 'f9100000-0000-4000-8000-000000000001'::uuid then
    raise exception 'patient_principal_access_denied' using errcode='42501'; end if;
  return gen_random_uuid();
end; $$;
create or replace function public.eva_clinic_degustacao_grant(p_empresa uuid, p_client_id uuid, p_via text,
  p_granted_by_ref text, p_reason text)
returns jsonb language plpgsql security definer set search_path='' as $$
begin
  insert into public.funil_teste_chamadas values('degustacao',p_via);
  insert into public.funil_teste_status values(p_client_id,'DEGUSTACAO') on conflict(client_id) do update set status='DEGUSTACAO';
  return jsonb_build_object('clientId',p_client_id,'outcome','GRANTED');
end; $$;
create or replace function public.eva_clinic_courtesy_set(p_empresa uuid, p_client_ids uuid[], p_enabled boolean,
  p_reason text, p_days integer default 30)
returns jsonb language plpgsql security definer set search_path='' as $$
begin
  insert into public.funil_teste_chamadas values('cortesia',p_days::text);
  insert into public.funil_teste_status select x,'CORTESIA' from unnest(p_client_ids) x
    on conflict(client_id) do update set status='CORTESIA';
  return jsonb_build_object('outcome','GRANTED');
end; $$;

create function pg_temp.as_service() returns void language plpgsql as $$ begin
  perform set_config('request.jwt.claims','{"role":"service_role"}',true);
  perform set_config('request.jwt.claim.role','service_role',true);
  perform set_config('request.jwt.claim.sub','',true);
end; $$;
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
create function pg_temp.lead(n integer) returns uuid language sql immutable as $$
  select ('f9500000-0000-4000-8000-0000000000'||lpad(n::text,2,'0'))::uuid $$;
create function pg_temp.etapa(n integer) returns text language sql as $$
  select s.funnel_key from public.crm_leads l join public.pipeline_stages s on s.id=l.stage_id where l.id=pg_temp.lead(n) $$;
create function pg_temp.stage(k text) returns uuid language sql as $$
  select id from public.pipeline_stages where pipeline_id='f9300000-0000-4000-8000-000000000001' and funnel_key=k $$;
create function pg_temp.st(n integer, s text) returns void language sql as $$
  insert into public.funil_teste_status values(pg_temp.lead(n),s) on conflict(client_id) do update set status=excluded.status $$;
create function pg_temp.evento(n integer, t text) returns void language sql as $$
  insert into public.eva_event_ledger(empresa_id,aggregate_type,aggregate_id,event_type,payload)
  values('f9200000-0000-4000-8000-000000000001','client',pg_temp.lead(n),t,
    jsonb_build_object('empresa_id','f9200000-0000-4000-8000-000000000001','client_id',pg_temp.lead(n),'source','pgtap')) $$;

-- ── Instalação: 12 etapas, 3 blocos, ids mantidos, idempotente ─────────────────────────────
select pg_temp.sem_jwt();
select is(private.eva_funil_instalar('f9300000-0000-4000-8000-000000000001'),10,'a instalação cria as 10 etapas que faltam (com Com vendedor, 20261029400000)');
select is(private.eva_funil_instalar('f9300000-0000-4000-8000-000000000001'),0,'instalar de novo não cria nada');
select is((select count(*)::integer from public.pipeline_stages where pipeline_id='f9300000-0000-4000-8000-000000000001' and funnel_key is not null),
  13,'o funil tem 13 etapas (Com vendedor entrou no bloco Venda)');
select is((select string_agg(name,' | ' order by position) from public.pipeline_stages where pipeline_id='f9300000-0000-4000-8000-000000000001'),
  'Novo lead | Em contato | Qualificado | Proposta enviada | Com vendedor | Degustação | Aguardando pagamento | Cliente ativo | Cortesia | Em atraso | Suspenso | Cancelado | Perdido / sem interesse',
  'as etapas estão na ordem aprovada');
select is((select string_agg(funnel_block||'='||n,',' order by funnel_block) from (select funnel_block,count(*) n from public.pipeline_stages
  where pipeline_id='f9300000-0000-4000-8000-000000000001' group by 1) x),'CLIENTES=4,ENCERRADOS=2,VENDA=7','3 blocos: Venda 7, Clientes 4, Encerrados 2');
select is((select string_agg(funnel_key,',' order by position) from public.pipeline_stages
  where pipeline_id='f9300000-0000-4000-8000-000000000001' and funnel_mode='AUTOMATICA'),
  'AGUARDANDO_PAGAMENTO,CLIENTE_ATIVO,EM_ATRASO,SUSPENSO','as etapas automáticas são as do pagamento');
select is(array[pg_temp.stage('NOVO_LEAD'),pg_temp.stage('QUALIFICADO'),pg_temp.stage('PROPOSTA')],
  array['f9400000-0000-4000-8000-000000000001','f9400000-0000-4000-8000-000000000002','f9400000-0000-4000-8000-000000000003']::uuid[],
  'Importado, Qualificacao e Proposta foram renomeadas com o mesmo id');
select is((select count(*)::integer from public.pipeline_stages where pipeline_id='f9300000-0000-4000-8000-000000000002' and funnel_key is not null),
  0,'o pipeline de outro produto fica como está');

-- ── Status -> etapa, automático ────────────────────────────────────────────────────────────
select pg_temp.as_service();
select pg_temp.st(1,'PAGANTE'); select pg_temp.evento(1,'payment.received');
select is(pg_temp.etapa(1),'CLIENTE_ATIVO','payment.received leva o pagante para Cliente ativo');
select pg_temp.st(1,'INADIMPLENTE'); select pg_temp.evento(1,'payment.overdue');
select is(pg_temp.etapa(1),'EM_ATRASO','payment.overdue leva o inadimplente para Em atraso');
select pg_temp.st(1,'SUSPENSO');
select is((public.eva_funil_reconciliar('f9200000-0000-4000-8000-000000000001')->>'movidos')::integer,1,
  'o reconciliador acha a mudança que veio só com o tempo (fim da carência)');
select is(pg_temp.etapa(1),'SUSPENSO','fim da carência leva para Suspenso');
select is((public.eva_funil_reconciliar('f9200000-0000-4000-8000-000000000001')->>'movidos')::integer,0,
  'o reconciliador é idempotente');
select pg_temp.st(1,'PAGANTE'); select pg_temp.evento(1,'payment.received');
select is(pg_temp.etapa(1),'CLIENTE_ATIVO','pagou de novo: volta para Cliente ativo');
select pg_temp.st(1,'CANCELADO'); select pg_temp.evento(1,'status.changed');
select is(pg_temp.etapa(1),'CANCELADO','status.changed leva o cancelado para Cancelado');

select pg_temp.st(2,'DEPENDENTE'); select pg_temp.evento(2,'status.changed');
select is(pg_temp.etapa(2),'CLIENTE_ATIVO','o dependente fica em Cliente ativo, junto do titular');

select pg_temp.st(3,'DEGUSTACAO'); select pg_temp.evento(3,'trial.started');
select is(pg_temp.etapa(3),'DEGUSTACAO','trial.started leva para Degustação');
select pg_temp.st(3,'OPORTUNIDADE'); select pg_temp.evento(3,'trial.ended');
select is(pg_temp.etapa(3),'EM_CONTATO','trial.ended sem pagamento volta para Em contato');

select pg_temp.st(4,'CORTESIA'); select pg_temp.evento(4,'courtesy.granted');
select is(pg_temp.etapa(4),'CORTESIA','courtesy.granted leva para Cortesia');
select pg_temp.st(4,'OPORTUNIDADE'); select pg_temp.evento(4,'courtesy.revoked');
select is(pg_temp.etapa(4),'EM_CONTATO','courtesy.revoked sem pagamento volta para Em contato');

-- Evento de outro agregado com o cliente no payload também sincroniza; payload ruim não derruba.
select pg_temp.st(6,'PAGANTE');
insert into public.eva_event_ledger(empresa_id,aggregate_type,aggregate_id,event_type,payload)
 values('f9200000-0000-4000-8000-000000000001','contract',gen_random_uuid(),'payment.received',
  jsonb_build_object('client_id',pg_temp.lead(6)));
select is(pg_temp.etapa(6),'CLIENTE_ATIVO','payment.received com o cliente no payload sincroniza');
select lives_ok($$insert into public.eva_event_ledger(empresa_id,aggregate_type,aggregate_id,event_type,payload)
  values('f9200000-0000-4000-8000-000000000001','contract',gen_random_uuid(),'payment.received','{"client_id":"nao-e-uuid"}')$$,
  'payload inválido nunca derruba o evento');

-- Opt-out.
insert into public.crm_contact_suppressions(empresa_id,lead_id,channel,reason,source,active)
 values('f9200000-0000-4000-8000-000000000001',pg_temp.lead(5),'whatsapp','pgtap','pgtap',true);
select is(pg_temp.etapa(5),'PERDIDO','opt-out leva a oportunidade para Perdido');

-- Sem status (arquivado) vai para Perdido pelo reconciliador.
select pg_temp.st(7,'NULO');
select public.eva_funil_reconciliar('f9200000-0000-4000-8000-000000000001');
select is(pg_temp.etapa(7),'PERDIDO','sem status (arquivado) fica em Perdido');

-- Contrato em rascunho + PIX gerado: Aguardando pagamento; PIX cancelado: Em contato.
set local session_replication_role = replica;
insert into public.eva_finance_customers(id,empresa_id,person_kind,legal_name,legacy_source,legacy_id)
  values('f9600000-0000-4000-8000-000000000001','f9200000-0000-4000-8000-000000000001','person','Synthetic draft','funil-fixture','customer');
insert into public.eva_finance_contracts(id,empresa_id,customer_id,source_lead_id,contract_number,status,gross_amount_cents,legacy_source,legacy_id)
  values('f9700000-0000-4000-8000-000000000001','f9200000-0000-4000-8000-000000000001','f9600000-0000-4000-8000-000000000001',
    pg_temp.lead(8),'FUNIL-A','draft',3990,'funil-fixture','A');
insert into public.eva_finance_installments(id,empresa_id,contract_id,installment_number,due_date,amount_cents,status,legacy_source,legacy_id)
  values('f9800000-0000-4000-8000-000000000001','f9200000-0000-4000-8000-000000000001','f9700000-0000-4000-8000-000000000001',
    1,current_date+3,3990,'pending','funil-fixture','A');
set local session_replication_role = origin;
select is(pg_temp.etapa(8),'NOVO_LEAD','rascunho sem PIX ainda não muda a etapa');
update public.eva_finance_installments set external_charge_id='pay_funil_sintetico' where id='f9800000-0000-4000-8000-000000000001';
select is(pg_temp.etapa(8),'AGUARDANDO_PAGAMENTO','PIX gerado leva para Aguardando pagamento');
update public.eva_finance_installments set status='cancelled' where id='f9800000-0000-4000-8000-000000000001';
select is(pg_temp.etapa(8),'EM_CONTATO','PIX cancelado sem pagamento volta para Em contato');

-- Outro pipeline nunca é tocado.
select pg_temp.st(99,'PAGANTE'); select pg_temp.evento(99,'payment.received');
select is((select stage_id from public.crm_leads where id=pg_temp.lead(99)),'f9400000-0000-4000-8000-000000000011'::uuid,
  'lead de outro produto não muda de etapa');

-- ── Etapa -> status: movimento à mão ───────────────────────────────────────────────────────
select pg_temp.as_user('f9100000-0000-4000-8000-000000000002');
select lives_ok(format('update public.crm_leads set stage_id=%L where id=%L',pg_temp.stage('EM_CONTATO'),pg_temp.lead(9)),
  'oportunidade vai livre para Em contato');
select lives_ok(format('update public.crm_leads set stage_id=%L where id=%L',pg_temp.stage('QUALIFICADO'),pg_temp.lead(9)),
  'oportunidade vai livre para Qualificado');
select lives_ok(format('update public.crm_leads set stage_id=%L where id=%L',pg_temp.stage('PROPOSTA'),pg_temp.lead(9)),
  'oportunidade vai livre para Proposta enviada');
select lives_ok(format('update public.crm_leads set stage_id=%L where id=%L',pg_temp.stage('PERDIDO'),pg_temp.lead(9)),
  'oportunidade vai livre para Perdido');
select lives_ok(format('update public.crm_leads set stage_id=%L where id=%L',pg_temp.stage('NOVO_LEAD'),pg_temp.lead(9)),
  'oportunidade volta livre para Novo lead');
select throws_ok(format('update public.crm_leads set stage_id=%L where id=%L',pg_temp.stage('CLIENTE_ATIVO'),pg_temp.lead(9)),
  '42501','A etapa "Cliente ativo" muda sozinha pelo pagamento. Não dá para mover à mão.','Cliente ativo à mão é recusado');
select throws_ok(format('update public.crm_leads set stage_id=%L where id=%L',pg_temp.stage('EM_ATRASO'),pg_temp.lead(9)),
  '42501','A etapa "Em atraso" muda sozinha pelo pagamento. Não dá para mover à mão.','Em atraso à mão é recusado');
select throws_ok(format('update public.crm_leads set stage_id=%L where id=%L',pg_temp.stage('SUSPENSO'),pg_temp.lead(9)),
  '42501','A etapa "Suspenso" muda sozinha pelo pagamento. Não dá para mover à mão.','Suspenso à mão é recusado');
select throws_ok(format('update public.crm_leads set stage_id=%L where id=%L',pg_temp.stage('AGUARDANDO_PAGAMENTO'),pg_temp.lead(9)),
  '42501','A etapa "Aguardando pagamento" muda sozinha pelo pagamento. Não dá para mover à mão.','Aguardando pagamento à mão é recusado');
select throws_ok(format('update public.crm_leads set stage_id=%L where id=%L',pg_temp.stage('DEGUSTACAO'),pg_temp.lead(9)),
  '42501','Para levar o contato a "Degustação", use a ação da etapa no quadro do CRM.','Degustação por update direto é recusada');
select throws_ok(format('update public.crm_leads set stage_id=%L where id=%L',pg_temp.stage('CORTESIA'),pg_temp.lead(9)),
  '42501','Para levar o contato a "Cortesia", use a ação da etapa no quadro do CRM.','Cortesia por update direto é recusada');
select throws_ok(format('update public.crm_leads set stage_id=%L where id=%L',pg_temp.stage('CANCELADO'),pg_temp.lead(9)),
  '42501','Para levar o contato a "Cancelado", use a ação da etapa no quadro do CRM.','Cancelado por update direto é recusado');
select throws_ok(format('update public.crm_leads set stage_id=%L where id=%L',pg_temp.stage('NOVO_LEAD'),pg_temp.lead(2)),
  '42501','Este contato está como dependente de um cliente ativo e a etapa segue o status. Ela não muda à mão.',
  'cliente não sai da etapa do status à mão');
select throws_ok(format('update public.crm_leads set stage_id=%L where id=%L',pg_temp.stage('NOVO_LEAD'),pg_temp.lead(5)),
  '42501','Este contato pediu para não receber mensagens. Ele fica em "Perdido / sem interesse".',
  'contato com opt-out não sai de Perdido à mão');
select lives_ok($$update public.crm_leads set stage_id='f9400000-0000-4000-8000-000000000012' where id='f9500000-0000-4000-8000-000000000099'$$,
  'pipeline de outro produto continua livre');
select throws_ok(format('delete from public.pipeline_stages where id=%L',pg_temp.stage('CORTESIA')),
  '42501','A etapa "Cortesia" faz parte do funil da MobiMedical e não pode ser apagada.','etapa do funil não é apagada');
select throws_ok(format('update public.pipeline_stages set funnel_mode=%L where id=%L','LIVRE',pg_temp.stage('CLIENTE_ATIVO')),
  '42501','O papel das etapas do funil da MobiMedical é fixo.','o papel da etapa não muda pela configuração');

-- ── Etapa -> status: ações (RPC existente) ─────────────────────────────────────────────────
select is(public.eva_funil_acao_etapa(pg_temp.lead(10),'DEGUSTACAO','Pediu para conhecer')->>'etapaAtual','DEGUSTACAO',
  'mover para Degustação inicia a degustação pela RPC e a etapa segue o status');
select is((select via from public.funil_teste_chamadas where acao='degustacao'),'VENDEDOR','o vendedor concede como VENDEDOR');
select throws_ok(format('select public.eva_funil_acao_etapa(%L,%L,%L)',pg_temp.lead(11),'CORTESIA','Parceiro'),
  '42501','Só a Diretoria concede cortesia.','vendedor não concede cortesia');
select throws_ok(format('select public.eva_funil_acao_etapa(%L,%L,%L,true)',pg_temp.lead(11),'CANCELADO','Pedido'),
  '42501','Só a Diretoria cancela um cliente.','vendedor não cancela');
select throws_ok(format('select public.eva_funil_acao_etapa(%L,%L)',pg_temp.lead(11),'CLIENTE_ATIVO'),
  '42501','A etapa "Cliente ativo" muda sozinha pelo pagamento. Não dá para mover à mão.','a ação recusa etapa automática');
select throws_ok(format('select public.eva_funil_acao_etapa(%L,%L)',pg_temp.lead(11),'QUALIFICADO'),
  '22023','A etapa "Qualificado" é livre: mova o contato direto no quadro.','a ação não serve para etapa livre');

select pg_temp.as_user('f9100000-0000-4000-8000-000000000001');
select is(public.eva_funil_acao_etapa(pg_temp.lead(11),'CORTESIA','Parceiro da clínica')->>'etapaAtual','CORTESIA',
  'a Diretoria concede cortesia pela RPC e a etapa segue o status');
select is((select via from public.funil_teste_chamadas where acao='cortesia'),'30','a cortesia usa os 30 dias do dono');
select throws_ok(format('select public.eva_funil_acao_etapa(%L,%L,%L)',pg_temp.lead(12),'CANCELADO','Pedido'),
  '22023','Confirme o cancelamento antes de continuar.','cancelar exige confirmação');
select throws_ok(format('select public.eva_funil_acao_etapa(%L,%L,%L,true)',pg_temp.lead(12),'CANCELADO','Pedido'),
  '22023','Este cliente não tem plano nem cortesia para cancelar.',
  'cancelar pela Diretoria um contato sem plano recusa sem efeito (20261027070000)');
select is(pg_temp.etapa(12),'NOVO_LEAD','a recusa não mexe na etapa');

select pg_temp.as_user('f9100000-0000-4000-8000-000000000003');
select throws_ok(format('select public.eva_funil_acao_etapa(%L,%L,%L)',pg_temp.lead(12),'DEGUSTACAO','x'),
  '42501','Contato não encontrado ou fora da sua empresa.','quem não é da empresa não age no lead');
select throws_ok($$select public.eva_funil_reconciliar('f9200000-0000-4000-8000-000000000001')$$,
  '42501','Você não tem acesso a esta empresa.','quem não é da empresa não reconcilia');

select * from finish();
rollback;
