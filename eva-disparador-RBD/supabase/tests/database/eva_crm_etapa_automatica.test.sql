-- Synthetic database contract only: no patient, provider, or production data.
-- Frente 44-A (20261031170000): selo do status real no card do CRM e avanço automático das etapas
-- livres de venda, só para frente, atrás da flag eva.crm_etapa_automatica (nasce desligada).
-- O status vem de um dublê de public.eva_client_status_resolve (tabela sintética), como no teste do
-- funil: aqui só a regra do sinal -> etapa.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

-- ── Contrato de segurança ──────────────────────────────────────────────────────────────────
select ok((select bool_and(p.prosecdef and p.proconfig=array['search_path=""']) from pg_proc p
  where p.oid in ('public.eva_crm_status_real(uuid[])'::regprocedure,
    'public.eva_crm_etapa_automatica_reconciliar(uuid,integer)'::regprocedure,
    'private.eva_crm_sinais(uuid,uuid)'::regprocedure,'private.eva_crm_etapa_avancar(uuid)'::regprocedure,
    'private.eva_crm_etapa_avancar_seguro(uuid)'::regprocedure)),
  'as funções da etapa automática são DEFINER com search_path vazio');
select ok(has_function_privilege('authenticated','public.eva_crm_status_real(uuid[])','execute')
  and not has_function_privilege('anon','public.eva_crm_status_real(uuid[])','execute')
  and not has_function_privilege('service_role','public.eva_crm_status_real(uuid[])','execute')
  and has_function_privilege('authenticated','public.eva_crm_etapa_automatica_reconciliar(uuid,integer)','execute')
  and has_function_privilege('service_role','public.eva_crm_etapa_automatica_reconciliar(uuid,integer)','execute')
  and not has_function_privilege('anon','public.eva_crm_etapa_automatica_reconciliar(uuid,integer)','execute'),
  'leitura só para authenticated; reconciliador para authenticated e service_role; anon nunca');
select ok(not exists(select 1 from pg_proc p join pg_namespace n on n.oid=p.pronamespace
  where n.nspname='private' and p.proname like 'eva_crm_%' and (p.proname like 'eva_crm_etapa%' or p.proname like 'eva_crm_sina%')
    and (has_function_privilege('anon',p.oid,'execute') or has_function_privilege('authenticated',p.oid,'execute')
      or has_function_privilege('service_role',p.oid,'execute'))),
  'as funções private da etapa automática não têm EXECUTE para os papéis da API');
select is((select enabled from private.eva_feature_flag_defaults where flag_key='eva.crm_etapa_automatica'),false,
  'a flag eva.crm_etapa_automatica nasce desligada');
select ok(exists(select 1 from pg_trigger where tgname='eva_funil_zz_etapa_auto_mensagem' and tgrelid='public.messages'::regclass)
  and exists(select 1 from pg_trigger where tgname='eva_funil_zz_etapa_auto_portal' and tgrelid='public.eva_client_auth_links'::regclass)
  and exists(select 1 from pg_trigger where tgname='eva_funil_zz_etapa_auto_contrato' and tgrelid='public.eva_finance_contracts'::regclass)
  and exists(select 1 from pg_trigger where tgname='eva_funil_zz_etapa_auto_evento' and tgrelid='public.eva_event_ledger'::regclass),
  'os gatilhos do avanço automático existem');

-- ── Fixture: empresa A e empresa B, cada uma com o funil MobiMedical ─────────────────────────
insert into auth.users(id,aud,role,email,created_at,updated_at) values
 ('f4410000-0000-4000-8000-000000000001','authenticated','authenticated','a.etapa@example.invalid',now(),now()),
 ('f4410000-0000-4000-8000-000000000002','authenticated','authenticated','b.etapa@example.invalid',now(),now()),
 ('f4410000-0000-4000-8000-000000000003','authenticated','authenticated','fora.etapa@example.invalid',now(),now()),
 ('f4410000-0000-4000-8000-000000000011','authenticated','authenticated','paciente1.etapa@example.invalid',now(),now()),
 ('f4410000-0000-4000-8000-000000000012','authenticated','authenticated','paciente2.etapa@example.invalid',now(),now()),
 ('f4410000-0000-4000-8000-000000000013','authenticated','authenticated','paciente3.etapa@example.invalid',now(),now()),
 ('f4410000-0000-4000-8000-000000000014','authenticated','authenticated','paciente4.etapa@example.invalid',now(),now()),
 ('f4410000-0000-4000-8000-000000000015','authenticated','authenticated','paciente5.etapa@example.invalid',now(),now());
insert into public.profiles(id,name,active) values
 ('f4410000-0000-4000-8000-000000000001','Synthetic A',true),
 ('f4410000-0000-4000-8000-000000000002','Synthetic B',true),
 ('f4410000-0000-4000-8000-000000000003','Synthetic fora',true) on conflict(id) do update set active=true;
insert into public.crm_empresas(id,name,slug,active) values
 ('f4420000-0000-4000-8000-00000000000a','Etapa A','etapa-a-sintetica',true),
 ('f4420000-0000-4000-8000-00000000000b','Etapa B','etapa-b-sintetica',true);
insert into public.crm_empresa_members(empresa_id,user_id,role,active) values
 ('f4420000-0000-4000-8000-00000000000a','f4410000-0000-4000-8000-000000000001','admin',true),
 ('f4420000-0000-4000-8000-00000000000b','f4410000-0000-4000-8000-000000000002','admin',true);
insert into public.pipelines(id,name,owner_id,empresa_id) values
 ('f4430000-0000-4000-8000-00000000000a','Comercial A','f4410000-0000-4000-8000-000000000001','f4420000-0000-4000-8000-00000000000a'),
 ('f4430000-0000-4000-8000-00000000000b','Comercial B','f4410000-0000-4000-8000-000000000002','f4420000-0000-4000-8000-00000000000b');
insert into public.pipeline_stages(id,pipeline_id,name,position,empresa_id) values
 ('f4440000-0000-4000-8000-00000000000a','f4430000-0000-4000-8000-00000000000a','Novo lead',0,'f4420000-0000-4000-8000-00000000000a'),
 ('f4440000-0000-4000-8000-00000000000b','f4430000-0000-4000-8000-00000000000b','Novo lead',0,'f4420000-0000-4000-8000-00000000000b');

create function pg_temp.sem_jwt() returns void language plpgsql as $$ begin
  perform set_config('request.jwt.claims','',true);
  perform set_config('request.jwt.claim.role','',true);
  perform set_config('request.jwt.claim.sub','',true);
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

select pg_temp.sem_jwt();
select ok(private.eva_funil_instalar('f4430000-0000-4000-8000-00000000000a')>0
  and private.eva_funil_instalar('f4430000-0000-4000-8000-00000000000b')>0, 'o funil está instalado nas duas empresas');

create function pg_temp.stage(p_pipe text, k text) returns uuid language sql as $$
  select id from public.pipeline_stages where pipeline_id=('f4430000-0000-4000-8000-00000000000'||p_pipe)::uuid and funnel_key=k $$;
create function pg_temp.lead(n integer) returns uuid language sql immutable as $$
  select ('f4450000-0000-4000-8000-0000000000'||lpad(n::text,2,'0'))::uuid $$;
create function pg_temp.conv(n integer) returns uuid language sql immutable as $$
  select ('f4460000-0000-4000-8000-0000000000'||lpad(n::text,2,'0'))::uuid $$;
create function pg_temp.etapa(n integer) returns text language sql as $$
  select s.funnel_key from public.crm_leads l join public.pipeline_stages s on s.id=l.stage_id where l.id=pg_temp.lead(n) $$;

-- Dublê do status único (só nesta transação).
create table public.etapa_auto_teste_status(client_id uuid primary key, status text not null);
create or replace function public.eva_client_status_resolve(p_empresa uuid, p_client_id uuid)
returns jsonb language sql stable security definer set search_path='' as $$
  select jsonb_build_object('status',coalesce((select s.status from public.etapa_auto_teste_status s where s.client_id=p_client_id),'OPORTUNIDADE'),
    'statusSince','2026-10-20T12:00:00Z')
$$;

insert into public.agents(id,user_id,empresa_id,name,type,status) values
 ('f4470000-0000-4000-8000-00000000000a','f4410000-0000-4000-8000-000000000001','f4420000-0000-4000-8000-00000000000a','Agente A','prospecting','active'),
 ('f4470000-0000-4000-8000-00000000000b','f4410000-0000-4000-8000-000000000002','f4420000-0000-4000-8000-00000000000b','Agente B','prospecting','active');
insert into public.conversations(id,agent_id,empresa_id,contact_number,status,last_message_at,created_at)
select pg_temp.conv(g),
  case when g<50 then 'f4470000-0000-4000-8000-00000000000a' else 'f4470000-0000-4000-8000-00000000000b' end::uuid,
  case when g<50 then 'f4420000-0000-4000-8000-00000000000a' else 'f4420000-0000-4000-8000-00000000000b' end::uuid,
  'synthetic:etapa:'||g,'active',now(),now()
from unnest(array[1,3,6,9,51]) g;

-- Leads de A:
--  1 Novo lead + conversa (vai responder)       2 Novo lead (vai se cadastrar no portal)
--  3 Qualificado + conversa (vai responder)     4 Perdido (vai se cadastrar no portal)
--  5 Com vendedor (vai se cadastrar no portal)  6 Novo lead, CORTESIA + conversa (vai responder)
--  7 Novo lead (vai escolher plano)             8 Novo lead, portal antes da flag (reconciliador)
--  9 Novo lead + conversa, só mensagem da Eva  10 PAGANTE   11 CANCELADO   12 DEGUSTACAO
-- Lead de B: 51 Novo lead + conversa (B com a flag desligada).
insert into public.crm_leads(id,empresa_id,pipeline_id,stage_id,contact_name,contact_number,conversation_id)
select pg_temp.lead(g),'f4420000-0000-4000-8000-00000000000a','f4430000-0000-4000-8000-00000000000a',
  pg_temp.stage('a',case g when 3 then 'QUALIFICADO' when 4 then 'PERDIDO' when 5 then 'COM_VENDEDOR' else 'NOVO_LEAD' end),
  'Synthetic '||g,null,case when g in (1,3,6,9) then pg_temp.conv(g) end
from generate_series(1,12) g;
insert into public.crm_leads(id,empresa_id,pipeline_id,stage_id,contact_name,contact_number,conversation_id) values
 (pg_temp.lead(51),'f4420000-0000-4000-8000-00000000000b','f4430000-0000-4000-8000-00000000000b',
  pg_temp.stage('b','NOVO_LEAD'),'Synthetic B 51',null,pg_temp.conv(51));
insert into public.etapa_auto_teste_status values
 (pg_temp.lead(6),'CORTESIA'),(pg_temp.lead(10),'PAGANTE'),(pg_temp.lead(11),'CANCELADO'),(pg_temp.lead(12),'DEGUSTACAO');

-- ── Flag desligada: nada muda ────────────────────────────────────────────────────────────────
select pg_temp.as_service();
insert into public.eva_client_auth_links(empresa_id,client_id,user_id,status) values
 ('f4420000-0000-4000-8000-00000000000a',pg_temp.lead(8),'f4410000-0000-4000-8000-000000000015','ACTIVE');
insert into public.messages(conversation_id,role,content) values (pg_temp.conv(1),'user','Oi, quero saber mais');
insert into public.messages(conversation_id,role,content) values (pg_temp.conv(9),'assistant','Olá! Sou a Eva.');
select is(pg_temp.etapa(1),'NOVO_LEAD','flag desligada: resposta no WhatsApp não muda a etapa');
select is(pg_temp.etapa(8),'NOVO_LEAD','flag desligada: cadastro no portal não muda a etapa');
select is(public.eva_crm_etapa_automatica_reconciliar('f4420000-0000-4000-8000-00000000000a')->>'movidos','0',
  'flag desligada: o reconciliador não move nada');
select is(public.eva_crm_etapa_automatica_reconciliar('f4420000-0000-4000-8000-00000000000a')->>'ligada','false',
  'flag desligada: o reconciliador avisa que está desligada');
select is((select count(*)::integer from public.crm_lead_audit_events where source='eva'
  and lead_id in (select id from public.crm_leads where empresa_id='f4420000-0000-4000-8000-00000000000a')),0,
  'flag desligada: nenhum movimento da Eva no histórico');

-- ── Status real (só leitura, sem flag) ───────────────────────────────────────────────────────
select pg_temp.as_user('f4410000-0000-4000-8000-000000000001');
create temp table selo as select * from public.eva_crm_status_real(array[pg_temp.lead(1),pg_temp.lead(2),pg_temp.lead(6),
  pg_temp.lead(8),pg_temp.lead(9),pg_temp.lead(10),pg_temp.lead(11),pg_temp.lead(12),pg_temp.lead(51)]);
select is((select rotulo from selo where lead_id=pg_temp.lead(1)),'Respondeu no WhatsApp','selo: respondeu no WhatsApp');
select is((select etapa_sinal from selo where lead_id=pg_temp.lead(1)),'EM_CONTATO','a resposta indica Em contato');
select ok((select em is not null from selo where lead_id=pg_temp.lead(1)),'o selo traz a data do último evento');
select is((select rotulo from selo where lead_id=pg_temp.lead(8)),'Cadastrado no portal','selo: cadastrado no portal');
select is((select etapa_sinal from selo where lead_id=pg_temp.lead(8)),'QUALIFICADO','o cadastro no portal indica Qualificado');
select is((select rotulo from selo where lead_id=pg_temp.lead(9)),'Mensagem enviada','selo: só mensagem da Eva');
select is((select etapa_sinal from selo where lead_id=pg_temp.lead(9)),null,'mensagem enviada sem resposta não indica etapa');
select is((select rotulo from selo where lead_id=pg_temp.lead(6)),'Cortesia','selo: o status único vem antes do sinal');
select is((select rotulo from selo where lead_id=pg_temp.lead(10)),'Pago','selo: PAGANTE aparece como Pago');
select is((select rotulo from selo where lead_id=pg_temp.lead(11)),'Cancelado','selo: Cancelado');
select is((select rotulo from selo where lead_id=pg_temp.lead(12)),'Consulta grátis liberada','selo: degustação viva');
select is((select em from selo where lead_id=pg_temp.lead(10)),'2026-10-20T12:00:00Z'::timestamptz,'selo de status traz a data do status');
select ok(not exists(select 1 from selo where lead_id=pg_temp.lead(2)),'sem sinal nenhum: sem selo');
select ok(not exists(select 1 from selo where lead_id=pg_temp.lead(51)),'isolamento: lead de outra empresa não aparece');
drop table selo;
select pg_temp.as_user('f4410000-0000-4000-8000-000000000003');
select is((select count(*)::integer from public.eva_crm_status_real(array[pg_temp.lead(1),pg_temp.lead(8)])),0,
  'quem não é da empresa não lê o status real');
select pg_temp.as_service();

-- ── Flag ligada só na empresa A ──────────────────────────────────────────────────────────────
insert into private.eva_feature_flag_overrides(empresa_id,flag_key,enabled) values
 ('f4420000-0000-4000-8000-00000000000a','eva.crm_etapa_automatica',true);

-- Resposta no WhatsApp: Novo lead -> Em contato, em nome da Eva.
insert into public.messages(conversation_id,role,content) values (pg_temp.conv(1),'user','Pode me mandar o link?');
select is(pg_temp.etapa(1),'EM_CONTATO','resposta no WhatsApp leva de Novo lead para Em contato');
select ok(exists(select 1 from public.crm_lead_audit_events e where e.lead_id=pg_temp.lead(1) and e.source='eva'
    and e.actor_user_id is null and e.metadata->>'eva_sinal'='WHATSAPP_RESPONDEU'
    and e.metadata->>'to_stage_id'=pg_temp.stage('a','EM_CONTATO')::text),
  'o histórico do lead registra a troca como Eva, com o sinal');
select is((select count(*)::integer from public.crm_lead_audit_events e where e.lead_id=pg_temp.lead(1)
    and e.metadata->>'to_stage_id'=pg_temp.stage('a','EM_CONTATO')::text),1,'uma troca, um registro no histórico');

-- Cadastro no portal: Novo lead -> Qualificado (pula etapa, mas só para frente).
insert into public.eva_client_auth_links(empresa_id,client_id,user_id,status) values
 ('f4420000-0000-4000-8000-00000000000a',pg_temp.lead(2),'f4410000-0000-4000-8000-000000000011','ACTIVE');
select is(pg_temp.etapa(2),'QUALIFICADO','cadastro no portal leva para Qualificado');

-- Só para frente: Qualificado que responde no WhatsApp continua Qualificado.
insert into public.messages(conversation_id,role,content) values (pg_temp.conv(3),'user','Ainda estou pensando');
select is(pg_temp.etapa(3),'QUALIFICADO','nunca rebaixa: Qualificado que responde fica em Qualificado');

-- Perdido e Com vendedor não são tocados.
insert into public.eva_client_auth_links(empresa_id,client_id,user_id,status) values
 ('f4420000-0000-4000-8000-00000000000a',pg_temp.lead(4),'f4410000-0000-4000-8000-000000000012','ACTIVE'),
 ('f4420000-0000-4000-8000-00000000000a',pg_temp.lead(5),'f4410000-0000-4000-8000-000000000013','ACTIVE');
select is(pg_temp.etapa(4),'PERDIDO','nunca mexe em etapa de perda');
select is(pg_temp.etapa(5),'COM_VENDEDOR','não tira o lead de Com vendedor');

-- Cliente (status diferente de OPORTUNIDADE) segue o status, não o sinal.
insert into public.messages(conversation_id,role,content) values (pg_temp.conv(6),'user','Oi');
select is(pg_temp.etapa(6),'NOVO_LEAD','lead em cortesia não anda pelo sinal de conversa');

-- Mensagem só da Eva não avança.
insert into public.messages(conversation_id,role,content) values (pg_temp.conv(9),'assistant','Posso ajudar?');
select is(pg_temp.etapa(9),'NOVO_LEAD','mensagem da Eva sem resposta não avança');

-- Plano escolhido (contrato em rascunho sem PIX): Novo lead -> Proposta enviada.
insert into public.eva_finance_customers(id,empresa_id,person_kind,legal_name,source_lead_id,legacy_source,legacy_id) values
 ('f4480000-0000-4000-8000-000000000007','f4420000-0000-4000-8000-00000000000a','person','Synthetic 7',pg_temp.lead(7),'pgtap','etapa-0007');
insert into public.eva_finance_contracts(empresa_id,customer_id,source_lead_id,contract_number,status,gross_amount_cents,legacy_source,legacy_id) values
 ('f4420000-0000-4000-8000-00000000000a','f4480000-0000-4000-8000-000000000007',pg_temp.lead(7),'ETAPA-0007','draft',3990,'pgtap','etapa-0007');
select is(pg_temp.etapa(7),'PROPOSTA','plano escolhido sem PIX leva para Proposta enviada');

-- Isolamento: a flag de A não liga B.
insert into public.messages(conversation_id,role,content) values (pg_temp.conv(51),'user','Oi');
select is((select s.funnel_key from public.crm_leads l join public.pipeline_stages s on s.id=l.stage_id where l.id=pg_temp.lead(51)),
  'NOVO_LEAD','isolamento: empresa B com a flag desligada não muda');

-- Reconciliador: o que já estava no banco antes da flag; idempotente; só membro.
select is((public.eva_crm_etapa_automatica_reconciliar('f4420000-0000-4000-8000-00000000000a')->'porEtapa'->>'QUALIFICADO'),'1',
  'o reconciliador leva o cadastro antigo no portal para Qualificado');
select is(pg_temp.etapa(8),'QUALIFICADO','lead 8 em Qualificado');
select is(public.eva_crm_etapa_automatica_reconciliar('f4420000-0000-4000-8000-00000000000a')->>'movidos','0',
  'o reconciliador é idempotente');
select is(pg_temp.etapa(3),'QUALIFICADO','o reconciliador também nunca rebaixa');
select is(public.eva_crm_etapa_automatica_reconciliar('f4420000-0000-4000-8000-00000000000b')->>'movidos','0',
  'o reconciliador da empresa B (flag desligada) não move nada');
select pg_temp.as_user('f4410000-0000-4000-8000-000000000003');
select throws_ok($$select public.eva_crm_etapa_automatica_reconciliar('f4420000-0000-4000-8000-00000000000a')$$,
  '42501','Você não tem acesso a esta empresa.','quem não é da empresa não reconcilia');

-- Sem efeito colateral de handoff: a sincronia não deixa a configuração ligada.
select is(coalesce(nullif(current_setting('eva.crm_lead_materialization_no_handoff',true),''),'restaurado'),'restaurado',
  'a trava de handoff volta ao valor anterior');

select * from finish();
rollback;
