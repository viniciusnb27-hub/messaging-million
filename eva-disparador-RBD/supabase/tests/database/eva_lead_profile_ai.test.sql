-- F4b (20261031233500): IA do perfil vivo do lead. Fixtures sintéticas, desfeitas no rollback;
-- nenhum provedor, mensagem real ou chamada de IA (o modelo é do worker, testado no vitest).
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.plan(23);

insert into auth.users(id,aud,role,email,created_at,updated_at) values
 ('f4b10000-0000-4000-8000-000000000001','authenticated','authenticated','perfil.ia@example.invalid',now(),now());
insert into public.profiles(id,name,active) values
 ('f4b10000-0000-4000-8000-000000000001','Synthetic perfil',true) on conflict(id) do update set active=true;
insert into public.crm_empresas(id,name,slug,active) values
 ('f4b20000-0000-4000-8000-000000000001','Perfil IA sintético','perfil-ia-sintetico',true);
insert into public.pipelines(id,name,owner_id,empresa_id) values
 ('f4b30000-0000-4000-8000-000000000001','Comercial sintético','f4b10000-0000-4000-8000-000000000001','f4b20000-0000-4000-8000-000000000001');
-- Etapa com funnel_key: o guarda só deixa a instalação do funil criar (eva.funil_sync).
select set_config('eva.funil_sync','on',true);
insert into public.pipeline_stages(id,pipeline_id,name,position,empresa_id,funnel_key) values
 ('f4b40000-0000-4000-8000-000000000001','f4b30000-0000-4000-8000-000000000001','Proposta enviada',0,'f4b20000-0000-4000-8000-000000000001','PROPOSTA');
select set_config('eva.funil_sync','off',true);
-- Conversa mínima: gatilhos de roteamento não são o assunto deste teste.
set local session_replication_role = replica;
insert into public.conversations(id,empresa_id,agent_id,device_id,contact_number,status) values
 ('f4b50000-0000-4000-8000-000000000001','f4b20000-0000-4000-8000-000000000001',
  'f4b60000-0000-4000-8000-000000000001','f4b70000-0000-4000-8000-000000000001','5541900000001','active');
insert into public.messages(conversation_id,role,content,created_at) values
 ('f4b50000-0000-4000-8000-000000000001','assistant','O plano custa R$ 49,90. Mando o link?',now()-interval '2 minutes'),
 ('f4b50000-0000-4000-8000-000000000001','user','Quero sim, pode ser pix?',now()-interval '1 minute');
set local session_replication_role = origin;
insert into public.crm_leads(id,empresa_id,pipeline_id,stage_id,contact_name,contact_number,conversation_id) values
 ('f4b80000-0000-4000-8000-000000000001','f4b20000-0000-4000-8000-000000000001',
  'f4b30000-0000-4000-8000-000000000001','f4b40000-0000-4000-8000-000000000001','Synthetic IA',null,
  'f4b50000-0000-4000-8000-000000000001');

-- Fila (a F4 enche pelo gatilho de mensagem; aqui direto, para controlar a ordem).
insert into private.eva_lead_profile_queue(id,empresa_id,lead_id,message_id,created_at) overriding system value values
 (9001,'f4b20000-0000-4000-8000-000000000001','f4b80000-0000-4000-8000-000000000001',gen_random_uuid(),now()-interval '5 minutes'),
 (9002,'f4b20000-0000-4000-8000-000000000001','f4b80000-0000-4000-8000-000000000001',gen_random_uuid(),now()-interval '4 minutes');

select extensions.ok(
  not has_function_privilege('anon','public.eva_lead_profile_ai_claim(integer)','EXECUTE')
  and not has_function_privilege('authenticated','public.eva_lead_profile_ai_claim(integer)','EXECUTE')
  and not has_function_privilege('authenticated','public.eva_lead_profile_ai_context(bigint)','EXECUTE')
  and not has_function_privilege('authenticated','public.eva_lead_profile_ai_apply(bigint,uuid,jsonb,text,text)','EXECUTE')
  and has_function_privilege('service_role','public.eva_lead_profile_ai_apply(bigint,uuid,jsonb,text,text)','EXECUTE'),
  'only the service role reaches the lead profile AI RPCs');
select extensions.is(
  (select count(*)::integer from private.eva_feature_flag_defaults
    where flag_key='eva.lead_live_profile_ai' and not enabled),1,
  'the AI flag is created disabled');
select extensions.throws_ok($q$select * from public.eva_lead_profile_ai_claim(10)$q$,'42501',null,
  'claim refuses a caller without the service role');
select extensions.throws_ok($q$select public.eva_lead_profile_ai_context(9002)$q$,'42501',null,
  'context refuses a caller without the service role');
select extensions.throws_ok(
  $q$select public.eva_lead_profile_ai_apply(9002,'f4b80000-0000-4000-8000-000000000001','{"temperature":"quente"}'::jsonb)$q$,
  '42501',null,'apply refuses a caller without the service role');

select set_config('request.jwt.claim.role','service_role',true);
select set_config('request.jwt.claims','{"role":"service_role"}',true);

-- Flag da IA desligada (mesmo com a das regras ligada): fila vazia e nada de IA.
insert into private.eva_feature_flag_overrides(empresa_id,flag_key,enabled) values
 ('f4b20000-0000-4000-8000-000000000001','eva.lead_live_profile',true);
select extensions.is((select count(*)::integer from public.eva_lead_profile_ai_claim(10)),0,
  'flag off: claim returns nothing');
select extensions.is(public.eva_lead_profile_ai_context(9002)->>'enabled','false',
  'flag off: context is disabled');
select extensions.is((select count(*)::integer from private.eva_lead_profile_queue
  where done_at is null and attempts=0),2,'flag off: the queue is untouched (no attempt burned)');

-- Flag da IA ligada: 1 chamada por lead (a mensagem mais nova); a anterior sai sem custo.
insert into private.eva_feature_flag_overrides(empresa_id,flag_key,enabled) values
 ('f4b20000-0000-4000-8000-000000000001','eva.lead_live_profile_ai',true);
select extensions.is((select array_agg(queue_id) from public.eva_lead_profile_ai_claim(10)),array[9002::bigint],
  'flag on: only the newest message of the lead is claimed');
select extensions.is((select last_error from private.eva_lead_profile_queue where id=9001),'superseded',
  'the older message is superseded without an AI call');
-- Cliente ainda falando (mensagem de agora): espera os 3 minutos de silêncio.
insert into private.eva_lead_profile_queue(id,empresa_id,lead_id,message_id,created_at) overriding system value values
 (9004,'f4b20000-0000-4000-8000-000000000001','f4b80000-0000-4000-8000-000000000001',gen_random_uuid(),now());
select extensions.is((select count(*)::integer from public.eva_lead_profile_ai_claim(10)),0,
  'a message from the last 3 minutes waits for the customer to stop typing');
delete from private.eva_lead_profile_queue where id=9004;

select extensions.is(public.eva_lead_profile_ai_context(9002)#>>'{stage,funnel_key}','PROPOSTA',
  'context carries the stage');
select extensions.is(jsonb_array_length(public.eva_lead_profile_ai_context(9002)->'messages'),2,
  'context carries the recent conversation');

-- Resultado inválido não grava nada.
select extensions.throws_ok(
  $q$select public.eva_lead_profile_ai_apply(9002,'f4b80000-0000-4000-8000-000000000001','{"temperature":"fervendo"}'::jsonb)$q$,
  '22023',null,'a temperature outside the list is refused');
select extensions.throws_ok(
  $q$select public.eva_lead_profile_ai_apply(9002,'f4b80000-0000-4000-8000-000000000001','{"origin":"x"}'::jsonb)$q$,
  '22023',null,'the AI cannot write rule fields');

-- Resultado válido: perfil, evento e cópia para a conversa.
-- A conversa de fixture nasceu nesta transação sem agente/aparelho reais: o update refaria a
-- checagem das chaves estrangeiras. Em produção a conversa existe de verdade.
set local session_replication_role = replica;
select public.eva_lead_profile_ai_apply(9002,'f4b80000-0000-4000-8000-000000000001',
  '{"temperature":"quente","intent":"comprar","objection":null,"suggested_plan":"MobiMedical Individual",
    "next_action":"Mandar o link de pagamento","best_time":"tarde","priority":95}'::jsonb);
select extensions.is((select temperature||'/'||intent||'/'||best_time from public.eva_lead_profiles
  where lead_id='f4b80000-0000-4000-8000-000000000001'),'quente/comprar/tarde','profile written');
select extensions.is((select payload->>'source' from public.eva_event_ledger
  where aggregate_id='f4b80000-0000-4000-8000-000000000001' and event_type='lead.profile.changed'
  limit 1),'ai','every change becomes a ledger event with source ai');
select extensions.is(
  (select lead_data#>>'{perfil_vivo,temperatura}' from public.conversations
    where id='f4b50000-0000-4000-8000-000000000001'),'quente','profile mirrored to lead_data.perfil_vivo (F13 format)');
select extensions.is(
  (select lead_data#>>'{perfil_vivo,proxima_acao}' from public.conversations
    where id='f4b50000-0000-4000-8000-000000000001'),'Mandar o link de pagamento','next action mirrored');
select extensions.ok((select done_at is not null from private.eva_lead_profile_queue where id=9002),
  'queue item done');
select extensions.is(public.eva_lead_profile_ai_apply(9002,'f4b80000-0000-4000-8000-000000000001',
  '{"temperature":"fria"}'::jsonb)->>'replayed','true','a done item is not applied twice');

-- Erro devolve à fila; skip encerra sem gravar.
insert into private.eva_lead_profile_queue(id,empresa_id,lead_id,message_id,created_at,claimed_at,attempts) overriding system value values
 (9003,'f4b20000-0000-4000-8000-000000000001','f4b80000-0000-4000-8000-000000000001',gen_random_uuid(),now(),now(),1);
select public.eva_lead_profile_ai_apply(9003,'f4b80000-0000-4000-8000-000000000001',null,null,'invalid_response');
select extensions.ok((select claimed_at is null and done_at is null and last_error='invalid_response'
  from private.eva_lead_profile_queue where id=9003),'error releases the item for another try');
select public.eva_lead_profile_ai_apply(9003,'f4b80000-0000-4000-8000-000000000001',null,'trivial');
select extensions.ok((select done_at is not null and last_error='skip:trivial'
  from private.eva_lead_profile_queue where id=9003),'skip closes the item');

select * from extensions.finish();
rollback;
