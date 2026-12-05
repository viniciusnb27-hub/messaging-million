-- Synthetic database contract only: no patient, provider, or production data.
-- Fluxos e Agentes, frente W1 (20261029400000 e 20261029400100): permissões (só Diretoria),
-- versões imutáveis, publicar/desfazer, comparar versões, simular sem efeito (com tempo previsto),
-- e as travas do executor: flag desligada, só CUSTOM publicado, trava por lead, opt-out, cancelado,
-- sem cobrança indevida, janela só para o que a Eva inicia, saída automática e idempotência.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

-- ── Superfície ───────────────────────────────────────────────────────────────────────────────
select ok((select bool_and(c.relrowsecurity) from pg_class c where c.oid in
  ('public.eva_flows'::regclass,'public.eva_flow_versions'::regclass,'public.eva_flow_runs'::regclass,
   'public.eva_flow_run_steps'::regclass,'private.eva_flow_cursors'::regclass)), 'RLS ligada nas tabelas de fluxo');
select ok(not has_table_privilege('anon','public.eva_flows','select') and not has_table_privilege('anon','public.eva_flow_runs','select')
  and has_table_privilege('authenticated','public.eva_flows','select')
  and not has_table_privilege('authenticated','public.eva_flows','insert')
  and not has_table_privilege('authenticated','public.eva_flow_versions','update')
  and not has_table_privilege('authenticated','public.eva_flow_runs','insert'),
  'navegador só lê (pela RLS); escrita só pelas RPCs');
select ok((select bool_and(has_function_privilege('authenticated',p,'execute') and not has_function_privilege('anon',p,'execute')
    and not has_function_privilege('service_role',p,'execute')) from unnest(array[
  'public.eva_flows_list(uuid)'::regprocedure,'public.eva_flow_get(uuid)'::regprocedure,
  'public.eva_flow_create(uuid,text,text,text,text,jsonb)'::regprocedure,'public.eva_flow_save_draft(uuid,jsonb,text)'::regprocedure,
  'public.eva_flow_publish(uuid,uuid)'::regprocedure,'public.eva_flow_pause(uuid)'::regprocedure,
  'public.eva_flow_simulate(uuid,uuid,jsonb)'::regprocedure,'public.eva_flow_live_counts(uuid)'::regprocedure,
  'public.eva_flow_versions_diff(uuid,uuid,uuid)'::regprocedure,'public.eva_flow_catalog(uuid)'::regprocedure,
  'public.eva_flow_runs_list(uuid,text,integer)'::regprocedure,'public.eva_flow_run_get(uuid)'::regprocedure,
  'public.eva_flow_enroll_lead(uuid,uuid)'::regprocedure]) p), 'RPCs da Diretoria: só authenticated');
select ok((select bool_and(has_function_privilege('service_role',p,'execute') and not has_function_privilege('authenticated',p,'execute')
    and not has_function_privilege('anon',p,'execute')) from unnest(array[
  'public.eva_flow_engine_tick(integer)'::regprocedure,'public.eva_flow_engine_finish(uuid,text,text,jsonb,integer)'::regprocedure,
  'public.eva_agent_runtime_config(uuid,uuid)'::regprocedure]) p), 'RPCs do motor: só service_role');
select ok(not exists(select 1 from pg_proc p join pg_namespace n on n.oid=p.pronamespace
  where n.nspname='private' and p.proname like 'eva_flow%'
    and (has_function_privilege('anon',p.oid,'execute') or has_function_privilege('authenticated',p.oid,'execute')
      or has_function_privilege('service_role',p.oid,'execute'))), 'funções private do fluxo sem EXECUTE para a API');
select ok((select bool_and(p.prosecdef is false or p.proconfig=array['search_path=""']) from pg_proc p join pg_namespace n on n.oid=p.pronamespace
  where n.nspname in ('public','private') and (p.proname like 'eva_flow%' or p.proname='eva_agent_runtime_config')),
  'toda função DEFINER do fluxo tem search_path vazio');
select is((select enabled from private.eva_feature_flag_defaults where flag_key='eva.fluxos_execucao'), false, 'eva.fluxos_execucao nasce DESLIGADA');
select is((select enabled from private.eva_feature_flag_defaults where flag_key='eva.agentes_voz_resposta'), false, 'eva.agentes_voz_resposta nasce DESLIGADA');
select is((select count(*)::integer from private.eva_funil_etapas()), 13, 'o funil tem 13 etapas');
select is((select funnel_block||'/'||funnel_mode from private.eva_funil_etapas() where funnel_key='COM_VENDEDOR'), 'VENDA/LIVRE',
  '"Com vendedor" é etapa livre do bloco Venda');
select is(private.eva_funil_etapa_alvo('OPORTUNIDADE','COM_VENDEDOR',false,false,false), 'COM_VENDEDOR', 'lead com vendedor fica na etapa');

-- ── Regras puras ────────────────────────────────────────────────────────────────────────────
select is(private.eva_flow_window_next('2026-10-27 10:00-03'), null, '10h está dentro da janela');
select is(private.eva_flow_window_next('2026-10-27 02:00-03'), '2026-10-27 08:00-03'::timestamptz, 'de madrugada, fica para as 8h');
select is(private.eva_flow_window_next('2026-10-27 21:30-03'), '2026-10-28 08:00-03'::timestamptz, 'depois das 20h, fica para as 8h do dia seguinte');
select is(private.eva_flow_smart_wake('2026-10-27 10:00-03', 15), '2026-10-27 15:00-03'::timestamptz, 'espera inteligente cai no horário preferido do cliente');
select is(private.eva_flow_smart_wake('2026-10-27 23:00-03', null), '2026-10-28 08:00-03'::timestamptz, 'espera que cairia de noite vai para as 8h');
select is(private.eva_flow_add_business_hours('2026-10-27 19:00-03', 2), '2026-10-28 09:00-03'::timestamptz, 'SLA de 2 h úteis às 19h vence às 9h do dia seguinte');
select is(private.eva_flow_intent_rule('SAIR'), 'sair', 'SAIR é lido sem IA');
select is(private.eva_flow_intent_rule('quanto custa?'), 'preco', 'pergunta de preço é lida sem IA');
select is(private.eva_flow_intent_rule('hmm talvez'), null, 'o resto vai para o gpt-4o-mini');
select is(private.eva_flow_vendedor_criterio('{}'::jsonb, '{"vidas":6}'::jsonb), 'b2b_vidas', 'padrão: 5+ vidas vai ao vendedor na hora');
select is(private.eva_flow_vendedor_criterio('{}'::jsonb, '{"vidas":4}'::jsonb), null, 'padrão: família com 4 vidas fica com a Eva (critério opcional desligado)');
select is(private.eva_flow_vendedor_criterio('{}'::jsonb, '{"objecao_voltas":3}'::jsonb), 'objecao_voltas', 'padrão: objeção em 3 voltas vai ao vendedor');
select is(private.eva_flow_effect_block('financeiro','{"acao":"gerar_link_pagamento"}','{"status_cliente":"CORTESIA"}'), 'nao_cobrado', 'cortesia não é cobrada');
select is(private.eva_flow_effect_block('financeiro','{"acao":"segunda_via"}','{"status_cliente":"DEPENDENTE"}'), 'nao_cobrado', 'dependente não é cobrado');
select is(private.eva_flow_effect_block('mensagem','{}','{"status_cliente":"CANCELADO"}'), 'cliente_cancelado', 'cancelado não recebe');
select is(private.eva_flow_effect_block('mensagem','{}','{"optout":true}'), 'pediu_para_sair', 'SAIR não recebe');

-- ── Fixture ─────────────────────────────────────────────────────────────────────────────────
insert into auth.users(id,aud,role,email,created_at,updated_at) values
 ('e1100000-0000-4000-8000-000000000001','authenticated','authenticated','w1.diretoria@example.invalid',now(),now()),
 ('e1100000-0000-4000-8000-000000000002','authenticated','authenticated','w1.vendedor@example.invalid',now(),now()),
 ('e1100000-0000-4000-8000-000000000003','authenticated','authenticated','w1.outra@example.invalid',now(),now());
insert into public.profiles(id,name,active) values
 ('e1100000-0000-4000-8000-000000000001','Synthetic diretoria',true),
 ('e1100000-0000-4000-8000-000000000002','Synthetic vendedor',true),
 ('e1100000-0000-4000-8000-000000000003','Synthetic outra',true) on conflict(id) do update set active=true;
insert into public.crm_empresas(id,name,slug,active) values
 ('e1200000-0000-4000-8000-000000000001','Fluxos sintética','fluxos-sintetica',true),
 ('e1200000-0000-4000-8000-000000000002','Outra sintética','outra-sintetica-w1',true);
insert into public.crm_empresa_members(empresa_id,user_id,role,active) values
 ('e1200000-0000-4000-8000-000000000001','e1100000-0000-4000-8000-000000000001','c_level',true),
 ('e1200000-0000-4000-8000-000000000001','e1100000-0000-4000-8000-000000000002','operator',true),
 ('e1200000-0000-4000-8000-000000000002','e1100000-0000-4000-8000-000000000003','c_level',true);
insert into public.pipelines(id,name,owner_id,empresa_id) values
 ('e1300000-0000-4000-8000-000000000001','Comercial W1','e1100000-0000-4000-8000-000000000001','e1200000-0000-4000-8000-000000000001');
select private.eva_funil_instalar('e1300000-0000-4000-8000-000000000001');
insert into public.agents(id,user_id,name,status,empresa_id) values
 ('e1400000-0000-4000-8000-000000000001','e1100000-0000-4000-8000-000000000001','Synthetic agente','active','e1200000-0000-4000-8000-000000000001');
insert into public.devices(id,user_id,name,instance_name,status) values
 ('e1500000-0000-4000-8000-000000000001','e1100000-0000-4000-8000-000000000001','Synthetic chip','synthetic-w1-chip','connected');
-- 5 leads com conversa: 1 normal, 2 cortesia, 3 cancelado, 4 opt-out, 5 pagante.
insert into public.conversations(id,agent_id,device_id,contact_number,contact_name,empresa_id,last_message_at,created_at)
select ('e1600000-0000-4000-8000-00000000000'||g)::uuid,'e1400000-0000-4000-8000-000000000001','e1500000-0000-4000-8000-000000000001',
  '554199990000'||g,'Synthetic '||g,'e1200000-0000-4000-8000-000000000001',now()-interval '2 hours',now()-interval '3 days'
from generate_series(1,5) g;
insert into public.crm_leads(id,empresa_id,pipeline_id,stage_id,conversation_id,contact_name,contact_number)
select ('e1700000-0000-4000-8000-00000000000'||g)::uuid,'e1200000-0000-4000-8000-000000000001','e1300000-0000-4000-8000-000000000001',
  (select id from public.pipeline_stages where pipeline_id='e1300000-0000-4000-8000-000000000001' and funnel_key='NOVO_LEAD'),
  ('e1600000-0000-4000-8000-00000000000'||g)::uuid,'Synthetic '||g,'554199990000'||g
from generate_series(1,5) g;
insert into public.messages(conversation_id,role,content,created_at)
select ('e1600000-0000-4000-8000-00000000000'||g)::uuid,'assistant','Olá',now()-interval '2 hours' from generate_series(1,5) g;
insert into public.crm_contact_suppressions(empresa_id,lead_id,channel,reason,source,active)
values ('e1200000-0000-4000-8000-000000000001','e1700000-0000-4000-8000-000000000004','whatsapp','SAIR','pgtap',true);

-- Dublê do status único (só nesta transação): a regra do status tem os próprios testes.
create table public.w1_teste_status(client_id uuid primary key, status text not null);
insert into public.w1_teste_status values
 ('e1700000-0000-4000-8000-000000000002','CORTESIA'),('e1700000-0000-4000-8000-000000000003','CANCELADO'),
 ('e1700000-0000-4000-8000-000000000005','PAGANTE');
create or replace function public.eva_client_status_resolve(p_empresa uuid, p_client_id uuid)
returns jsonb language sql stable security definer set search_path='' as $$
  select jsonb_build_object('status',coalesce((select s.status from public.w1_teste_status s where s.client_id=p_client_id),'OPORTUNIDADE'))
$$;

create function pg_temp.as_user(p_user uuid) returns void language plpgsql as $$ begin
  perform set_config('request.jwt.claim.role','',true);
  perform set_config('request.jwt.claim.sub','',true);
  perform set_config('request.jwt.claims',jsonb_build_object('role','authenticated','sub',p_user)::text,true);
end; $$;
create function pg_temp.as_service() returns void language plpgsql as $$ begin
  perform set_config('request.jwt.claims','{"role":"service_role"}',true);
  perform set_config('request.jwt.claim.role','service_role',true);
  perform set_config('request.jwt.claim.sub','',true);
end; $$;
create table pg_temp.ids(k text primary key, v uuid);
create function pg_temp.id(p text) returns uuid language sql as $$ select v from pg_temp.ids where k=p $$;
create function pg_temp.graph_msg(p_event text, p_extra jsonb default '{}'::jsonb) returns jsonb language sql as $$
  select jsonb_build_object('settings', coalesce(p_extra->'settings','{}'::jsonb),
    'nodes', jsonb_build_array(
      jsonb_build_object('id','g','type','gatilho','label','Início','position',jsonb_build_object('x',0,'y',0),'config',jsonb_build_object('event',p_event)),
      jsonb_build_object('id','m','type',coalesce(p_extra->>'type','mensagem'),'label','Passo','position',jsonb_build_object('x',0,'y',100),
        'config',coalesce(p_extra->'config',jsonb_build_object('texto','Oi {{nome}}, tudo bem?','canal','whatsapp'))),
      jsonb_build_object('id','f','type','fim','label','Fim','position',jsonb_build_object('x',0,'y',200),'config',jsonb_build_object('resultado','concluido'))),
    'edges', jsonb_build_array(jsonb_build_object('id','e1','source','g','target','m'),jsonb_build_object('id','e2','source','m','target','f')))
$$;

-- ── Só a Diretoria ──────────────────────────────────────────────────────────────────────────
select pg_temp.as_user('e1100000-0000-4000-8000-000000000002');
select throws_ok($$select public.eva_flows_list('e1200000-0000-4000-8000-000000000001')$$,'42501',null,'vendedor não lista fluxos');
select throws_ok($$select public.eva_flow_create('e1200000-0000-4000-8000-000000000001','Teste','MOBIMEDICAL')$$,'42501',null,'vendedor não cria fluxo');
select pg_temp.as_user('e1100000-0000-4000-8000-000000000003');
select throws_ok($$select public.eva_flows_list('e1200000-0000-4000-8000-000000000001')$$,'42501',null,'Diretoria de outra empresa não vê estes fluxos');

select pg_temp.as_user('e1100000-0000-4000-8000-000000000001');
insert into pg_temp.ids select 'f1', (public.eva_flow_create('e1200000-0000-4000-8000-000000000001','Recuperar pagamento','MOBIMEDICAL')->>'id')::uuid;
select is(public.eva_flows_list('e1200000-0000-4000-8000-000000000001')->0->>'status','RASCUNHO','fluxo novo nasce em rascunho');
select is((public.eva_flow_get(pg_temp.id('f1'))->>'latestVersion')::integer, 1, 'nasce com a versão 1');
select throws_ok($$select public.eva_flow_save_draft(pg_temp.id('f1'), '{"nodes":[{"id":"a","type":"xpto"}],"edges":[]}'::jsonb, null)$$,
  '22023',null,'rascunho com tipo de nó desconhecido é recusado');
insert into pg_temp.ids select 'f1v2', (public.eva_flow_save_draft(pg_temp.id('f1'), pg_temp.graph_msg('manual'), 'mensagem')->>'versionId')::uuid;
select is((select version from public.eva_flow_versions where id=pg_temp.id('f1v2')), 2, 'salvar rascunho grava a versão 2');
select throws_ok($$update public.eva_flow_versions set note='x' where id=pg_temp.id('f1v2')$$,'42501',null,'versão não muda');
select throws_ok($$delete from public.eva_flow_versions where id=pg_temp.id('f1v2')$$,'42501',null,'versão não é apagada');
select throws_ok($$delete from public.eva_flows where id=pg_temp.id('f1')$$,'42501',null,'fluxo não é apagado');
select lives_ok($$select public.eva_flow_publish(pg_temp.id('f1'), (select id from public.eva_flow_versions where flow_id=pg_temp.id('f1') and version=1))$$,
  'a versão 1 (início manual direto ao fim) publica');
select ok((public.eva_flow_versions_diff(pg_temp.id('f1'),
    (select id from public.eva_flow_versions where flow_id=pg_temp.id('f1') and version=1), pg_temp.id('f1v2'))->'nosIncluidos') @> '[{"id":"m"}]'::jsonb,
  'comparar versões mostra o nó incluído');
select lives_ok(format($$select public.eva_flow_save_draft(%L, '{"nodes":[{"id":"m","type":"mensagem","config":{"texto":"oi"}}],"edges":[]}'::jsonb, null)$$, pg_temp.id('f1')),
  'rascunho incompleto é aceito (só a estrutura)');
select throws_ok(format($$select public.eva_flow_publish(%L, (select id from public.eva_flow_versions where flow_id=%L order by version desc limit 1))$$,
  pg_temp.id('f1'), pg_temp.id('f1')), '22023', null, 'publicar sem gatilho é recusado');
select lives_ok(format($$select public.eva_flow_publish(%L, %L)$$, pg_temp.id('f1'), pg_temp.id('f1v2')), 'publica a versão 2');
select is((select status||':'||(select version from public.eva_flow_versions v where v.id=f.current_version_id) from public.eva_flows f where f.id=pg_temp.id('f1')),
  'PUBLICADO:2','fluxo publicado na versão 2');

-- RLS: a Diretoria lê; o vendedor não vê nada.
set local role authenticated;
select pg_temp.as_user('e1100000-0000-4000-8000-000000000001');
select is((select count(*)::integer from public.eva_flows), 1, 'a Diretoria lê o fluxo da empresa');
select pg_temp.as_user('e1100000-0000-4000-8000-000000000002');
select is((select count(*)::integer from public.eva_flows), 0, 'o vendedor não lê fluxos (RLS)');
select is((select count(*)::integer from public.eva_flow_versions), 0, 'o vendedor não lê versões (RLS)');
reset role;

-- ── Simular: sem efeito e com tempo previsto ───────────────────────────────────────────────
select pg_temp.as_user('e1100000-0000-4000-8000-000000000001');
create table pg_temp.antes as select (select count(*) from public.eva_flow_runs) runs, (select count(*) from public.eva_flow_run_steps) steps,
  (select count(*) from public.eva_event_ledger) ledger, (select count(*) from public.message_delivery_outbox) outbox,
  (select count(*) from public.messages) msgs, (select count(*) from public.eva_flow_versions) versions;
create table pg_temp.sim as select public.eva_flow_simulate(pg_temp.id('f1'), null, '{"hora":22,"nome":"Ana"}'::jsonb) j;
select is((select j->'steps'->1->>'status' from pg_temp.sim), 'ADIADO', 'mensagem da Eva às 22h fica para depois');
select is((select ((j->'steps'->2->>'previstoEm')::timestamptz at time zone 'America/Sao_Paulo')::time from pg_temp.sim), time '08:00',
  'o passo traz o horário previsto (8h)');
select ok((select j->'steps'->2 ? 'tempoPrevisto' and j->>'externalEffects'='false' from pg_temp.sim), 'cada passo traz o tempo previsto; sem efeito externo');
select is((select count(*)::integer from jsonb_array_elements((public.eva_flow_simulate(pg_temp.id('f1'), null, '{"hora":22,"cliente_chamou":true}'::jsonb))->'steps') s
  where s.value->>'status'='ADIADO'), 0, 'se o cliente chamou às 22h, a Eva responde na hora');
select is(public.eva_flow_simulate(pg_temp.id('f1'), null, '{"optout":true}'::jsonb)->'steps'->1->>'status', 'BLOQUEADO', 'simular: quem pediu SAIR não recebe');
select ok((select runs=(select count(*) from public.eva_flow_runs) and steps=(select count(*) from public.eva_flow_run_steps)
  and ledger=(select count(*) from public.eva_event_ledger) and outbox=(select count(*) from public.message_delivery_outbox)
  and msgs=(select count(*) from public.messages) and versions=(select count(*) from public.eva_flow_versions) from pg_temp.antes),
  'simular não grava nada (execuções, passos, eventos, fila de envio, mensagens, versões)');
select is(pg_get_function_result('public.eva_flow_simulate(uuid,uuid,jsonb)'::regprocedure), 'jsonb', 'simulate devolve jsonb');
select is((select provolatile from pg_proc where oid='public.eva_flow_simulate(uuid,uuid,jsonb)'::regprocedure), 's', 'simulate é STABLE (não escreve)');

-- ── Motor: flag desligada não faz nada ────────────────────────────────────────────────────
select pg_temp.as_service();
select is(public.eva_flow_engine_tick(50)->>'skipped', 'flag_off', 'com a flag desligada o motor não faz nada');
select pg_temp.as_user('e1100000-0000-4000-8000-000000000001');
select is((public.eva_flow_enroll_lead(pg_temp.id('f1'),'e1700000-0000-4000-8000-000000000001')->>'ok')::boolean, true, 'Diretoria põe um lead no fluxo');
select is((public.eva_flow_enroll_lead(pg_temp.id('f1'),'e1700000-0000-4000-8000-000000000001')->>'ok')::boolean, false,
  'repetir o início manual não duplica');
select is((select count(*)::integer from public.eva_flow_runs where flow_id=pg_temp.id('f1') and status in ('ATIVO','ESPERANDO')), 1,
  'o mesmo lead nunca está duas vezes no mesmo fluxo');
-- Trava por lead: outro fluxo que manda mensagem não recebe o mesmo lead.
insert into pg_temp.ids select 'f2', (public.eva_flow_create('e1200000-0000-4000-8000-000000000001','Outro com mensagem','MOBIMEDICAL',
  'CUSTOM',null,pg_temp.graph_msg('manual'))->>'id')::uuid;
select lives_ok(format($$select public.eva_flow_publish(%L,(select id from public.eva_flow_versions where flow_id=%L))$$, pg_temp.id('f2'), pg_temp.id('f2')),'publica o segundo fluxo');
select is((public.eva_flow_enroll_lead(pg_temp.id('f2'),'e1700000-0000-4000-8000-000000000001')->>'ok')::boolean, false,
  'trava por lead: o lead não entra em dois fluxos que mandam mensagem');
select lives_ok($$select public.eva_flow_simulate(pg_temp.id('f2'))$$, 'simular o segundo fluxo funciona');
-- Fluxo SISTEMA não recebe leads do motor.
insert into pg_temp.ids select 'fs', (public.eva_flow_create('e1200000-0000-4000-8000-000000000001','Venda (sistema)','MOBIMEDICAL','SISTEMA','VENDA')->>'id')::uuid;
select is((public.eva_flow_create('e1200000-0000-4000-8000-000000000001','Venda (sistema)','MOBIMEDICAL','SISTEMA','VENDA')->>'replayed')::boolean, true,
  'criar o fluxo do sistema de novo devolve o mesmo');
select lives_ok(format($$select public.eva_flow_publish(%L,(select id from public.eva_flow_versions where flow_id=%L))$$, pg_temp.id('fs'), pg_temp.id('fs')),'publica o fluxo do sistema');
select throws_ok(format($$select public.eva_flow_enroll_lead(%L,'e1700000-0000-4000-8000-000000000002')$$, pg_temp.id('fs')),'22023',null,
  'fluxo do sistema não é executado pelo motor (os motores de hoje seguem)');

-- Leads 2 (cortesia, financeiro), 3 (cancelado, mensagem), 4 (SAIR, mensagem), 5 (pagante, sai quando pagou).
insert into pg_temp.ids select 'ffin', (public.eva_flow_create('e1200000-0000-4000-8000-000000000001','Cobrança','MOBIMEDICAL','CUSTOM',null,
  pg_temp.graph_msg('manual', '{"type":"financeiro","config":{"acao":"gerar_link_pagamento"}}'::jsonb))->>'id')::uuid;
insert into pg_temp.ids select 'fexit', (public.eva_flow_create('e1200000-0000-4000-8000-000000000001','Sai quando pagou','MOBIMEDICAL','CUSTOM',null,
  pg_temp.graph_msg('manual', '{"settings":{"sai_quando":["pagou"]}}'::jsonb))->>'id')::uuid;
select public.eva_flow_publish(pg_temp.id(k),(select id from public.eva_flow_versions where flow_id=pg_temp.id(k))) from (values ('ffin'),('fexit')) x(k);
select ok((public.eva_flow_enroll_lead(pg_temp.id('ffin'),'e1700000-0000-4000-8000-000000000002')->>'ok')::boolean
  and (public.eva_flow_enroll_lead(pg_temp.id('f2'),'e1700000-0000-4000-8000-000000000003')->>'ok')::boolean
  and (public.eva_flow_enroll_lead(pg_temp.id('f2'),'e1700000-0000-4000-8000-000000000004')->>'ok')::boolean
  and (public.eva_flow_enroll_lead(pg_temp.id('fexit'),'e1700000-0000-4000-8000-000000000005')->>'ok')::boolean,
  'leads de teste entram nos fluxos');
select is((select count(*)::integer from public.eva_flow_run_steps), 0, 'sem a flag, nenhum passo anda');

-- Liga a flag só nesta empresa.
insert into private.eva_feature_flag_overrides(empresa_id,flag_key,enabled) values ('e1200000-0000-4000-8000-000000000001','eva.fluxos_execucao',true);
select pg_temp.as_service();
create table pg_temp.tick as select public.eva_flow_engine_tick(50) j;
select ok((select (j->>'empresas')::integer = 1 from pg_temp.tick), 'com a flag ligada o motor roda para a empresa');
select is((select s.reason from public.eva_flow_run_steps s join public.eva_flow_runs r on r.id=s.run_id
  where r.lead_id='e1700000-0000-4000-8000-000000000002' and s.node_type='financeiro'), 'nao_cobrado', 'cortesia: nada de cobrança');
select is((select s.reason from public.eva_flow_run_steps s join public.eva_flow_runs r on r.id=s.run_id
  where r.lead_id='e1700000-0000-4000-8000-000000000003' and s.node_type='mensagem'), 'cliente_cancelado', 'cancelado: nada de mensagem');
select is((select s.reason from public.eva_flow_run_steps s join public.eva_flow_runs r on r.id=s.run_id
  where r.lead_id='e1700000-0000-4000-8000-000000000004' and s.node_type='mensagem'), 'pediu_para_sair', 'SAIR: nada de mensagem');
select is((select status||':'||resultado from public.eva_flow_runs where lead_id='e1700000-0000-4000-8000-000000000005'), 'CONCLUIDO:ganho',
  'saída automática: quem pagou sai do fluxo na hora');
-- Lead 1 (normal, mensagem proativa): ou sai a ação (dentro de 8h-20h) ou espera a janela.
select ok(case when private.eva_flow_window_next(now()) is null
    then exists(select 1 from pg_temp.tick t, jsonb_array_elements(t.j->'actions') a where a.value->>'leadId'='e1700000-0000-4000-8000-000000000001' and a.value->>'type'='mensagem')
    else exists(select 1 from public.eva_flow_runs where lead_id='e1700000-0000-4000-8000-000000000001' and flow_id=pg_temp.id('f1') and wait_kind='JANELA') end,
  'mensagem que a Eva inicia respeita a janela de 8h às 20h');
-- Ninguém foi enviado pelo banco: o envio é só da Edge.
select is((select count(*)::integer from public.message_delivery_outbox o where o.conversation_id in
  (select conversation_id from public.crm_leads where empresa_id='e1200000-0000-4000-8000-000000000001')), 0, 'o banco não envia nada');

-- Cliente chamou (última mensagem dele, agora): a Eva responde a qualquer hora.
update public.eva_flow_runs set wait_kind=null, wake_at=now()-interval '1 minute', status='ATIVO' where lead_id='e1700000-0000-4000-8000-000000000001' and flow_id=pg_temp.id('f1') and wait_kind='JANELA';
insert into public.messages(conversation_id,role,content,created_at) values ('e1600000-0000-4000-8000-000000000001','user','quero saber mais',now());
create table pg_temp.tick2 as select public.eva_flow_engine_tick(50) j;
create table pg_temp.acao as select a.value j from (select j from pg_temp.tick union all select j from pg_temp.tick2) t, jsonb_array_elements(t.j->'actions') a
  where a.value->>'leadId'='e1700000-0000-4000-8000-000000000001' and a.value->>'type'='mensagem' limit 1;
select is((select count(*)::integer from pg_temp.acao), 1, 'resposta ao cliente que chamou sai na hora, mesmo fora da janela');
select is((select j->>'texto' from pg_temp.acao), 'Oi Synthetic, tudo bem?', 'o texto sai pronto, com o primeiro nome');
select is((select j->>'idempotencyKey' from pg_temp.acao) like 'flow:%', true, 'a ação traz a chave de idempotência');
-- Idempotência: terminar duas vezes não anda duas vezes.
select is(public.eva_flow_engine_finish((select (j->>'stepId')::uuid from pg_temp.acao),'OK',null,'{"sent":true}'::jsonb)->>'ok','true','a Edge confirma o envio');
select is(public.eva_flow_engine_finish((select (j->>'stepId')::uuid from pg_temp.acao),'OK',null,'{"sent":true}'::jsonb)->>'replayed','true','confirmar de novo não repete');
select is((select count(*)::integer from public.eva_flow_run_steps where idempotency_key=(select j->>'idempotencyKey' from pg_temp.acao)), 1, 'um passo por chave');

-- Pausar: o motor não avança mais o fluxo.
select pg_temp.as_user('e1100000-0000-4000-8000-000000000001');
select public.eva_flow_pause(pg_temp.id('f1'));
select pg_temp.as_service();
update public.eva_flow_runs set status='ATIVO', wake_at=now()-interval '1 minute', wait_kind=null, locked_until=null where flow_id=pg_temp.id('f1') and status in ('ATIVO','ESPERANDO');
create table pg_temp.antes2 as select count(*) n from public.eva_flow_run_steps where flow_id=pg_temp.id('f1');
select public.eva_flow_engine_tick(50);
select is((select count(*) from public.eva_flow_run_steps where flow_id=pg_temp.id('f1')), (select n from pg_temp.antes2), 'fluxo pausado não anda');

-- Números ao vivo e execuções (Diretoria).
select pg_temp.as_user('e1100000-0000-4000-8000-000000000001');
select ok(jsonb_array_length(public.eva_flow_live_counts(pg_temp.id('f2'))->'nodes') = 3, 'números ao vivo por nó');
select ok(jsonb_array_length(public.eva_flow_live_counts(pg_temp.id('f2'))->'etapas') = 13, 'trilhos do funil com as 13 etapas');
select ok(jsonb_array_length(public.eva_flow_runs_list(pg_temp.id('f2'), null, 10)) >= 2, 'lista de execuções');
select ok(jsonb_array_length(public.eva_flow_catalog('e1200000-0000-4000-8000-000000000001')->'gatilhos') = 32, 'catálogo com os 32 gatilhos (25 anteriores + 7 da F5b em 20261031234200; 3 do cadastro e da consulta em 20261031150100)');

-- Configuração do agente: sem a tabela da tela de Agentes, padrão econômico.
select pg_temp.as_service();
select is(public.eva_agent_runtime_config('e1200000-0000-4000-8000-000000000001','e1400000-0000-4000-8000-000000000001')->>'ai_model','gpt-4o-mini','modelo padrão econômico');
select is((public.eva_agent_runtime_config('e1200000-0000-4000-8000-000000000001','e1400000-0000-4000-8000-000000000001')->>'voice_enabled')::boolean,false,'voz desligada sem a flag');
select pg_temp.as_user('e1100000-0000-4000-8000-000000000001');
select throws_ok($$select public.eva_flow_engine_tick(10)$$,'42501',null,'usuário não roda o motor');

-- Leitura da resposta (nó "intenção") e espera inteligente.
insert into public.conversations(id,agent_id,device_id,contact_number,contact_name,empresa_id,last_message_at,created_at) values
 ('e1600000-0000-4000-8000-000000000006','e1400000-0000-4000-8000-000000000001','e1500000-0000-4000-8000-000000000001',
  '5541999900006','Synthetic 6','e1200000-0000-4000-8000-000000000001',now(),now()-interval '1 day');
insert into public.crm_leads(id,empresa_id,pipeline_id,stage_id,conversation_id,contact_name,contact_number) values
 ('e1700000-0000-4000-8000-000000000006','e1200000-0000-4000-8000-000000000001','e1300000-0000-4000-8000-000000000001',
  (select id from public.pipeline_stages where pipeline_id='e1300000-0000-4000-8000-000000000001' and funnel_key='NOVO_LEAD'),
  'e1600000-0000-4000-8000-000000000006','Synthetic 6','5541999900006');
select pg_temp.as_user('e1100000-0000-4000-8000-000000000001');
insert into pg_temp.ids select 'fint', (public.eva_flow_create('e1200000-0000-4000-8000-000000000001','Lê a resposta','MOBIMEDICAL','CUSTOM',null,
  jsonb_build_object('nodes',jsonb_build_array(
    jsonb_build_object('id','g','type','gatilho','config',jsonb_build_object('event','manual')),
    jsonb_build_object('id','i','type','intencao','config',jsonb_build_object('aguardar_horas',24)),
    jsonb_build_object('id','p','type','fim','config',jsonb_build_object('resultado','ganho')),
    jsonb_build_object('id','o','type','fim','config',jsonb_build_object('resultado','concluido'))),
   'edges',jsonb_build_array(jsonb_build_object('id','a','source','g','target','i'),
     jsonb_build_object('id','b','source','i','target','p','condition','preco'),
     jsonb_build_object('id','c','source','i','target','o','condition','outro'))))->>'id')::uuid;
insert into pg_temp.ids select 'fesp', (public.eva_flow_create('e1200000-0000-4000-8000-000000000001','Espera','MOBIMEDICAL','CUSTOM',null,
  pg_temp.graph_msg('manual', '{"type":"espera","config":{"horas":2}}'::jsonb))->>'id')::uuid;
select public.eva_flow_publish(pg_temp.id(k),(select id from public.eva_flow_versions where flow_id=pg_temp.id(k))) from (values ('fint'),('fesp')) x(k);
select is(public.eva_flow_simulate(pg_temp.id('fint'), null, '{"resposta":"quanto custa?"}'::jsonb)->>'resultado', 'ganho', 'simular: "quanto custa?" segue pela saída preço');
select is(public.eva_flow_simulate(pg_temp.id('fint'), null, '{}'::jsonb)->'steps'->1->>'saida', 'outro', 'simular: sem resposta e sem saída própria, segue por "outro"');
select ok((public.eva_flow_enroll_lead(pg_temp.id('fint'),'e1700000-0000-4000-8000-000000000006')->>'ok')::boolean
  and (public.eva_flow_enroll_lead(pg_temp.id('fesp'),'e1700000-0000-4000-8000-000000000006')->>'ok')::boolean,
  'fluxos só de leitura e de espera não travam o lead');
select pg_temp.as_service();
select public.eva_flow_engine_tick(50);
select is((select wait_kind from public.eva_flow_runs where flow_id=pg_temp.id('fint')), 'RESPOSTA', 'o nó intenção espera a resposta do cliente');
select ok((select (context->>'espera_ate')::timestamptz >= now()+interval '2 hours'
    and ((context->>'espera_ate')::timestamptz at time zone 'America/Sao_Paulo')::time between time '08:00' and time '20:00'
  from public.eva_flow_runs where flow_id=pg_temp.id('fesp')), 'espera inteligente: no mínimo 2 h e dentro de 8h-20h');
insert into public.messages(conversation_id,role,content,created_at) values ('e1600000-0000-4000-8000-000000000006','user','quanto custa o plano?',now()+interval '1 second');
update public.eva_flow_runs set wake_at=now()-interval '1 second' where flow_id=pg_temp.id('fint');
select public.eva_flow_engine_tick(50);
select is((select status||':'||resultado from public.eva_flow_runs where flow_id=pg_temp.id('fint')), 'CONCLUIDO:ganho',
  'a resposta "quanto custa" é lida sem IA e segue pela saída preço');

select * from finish();
rollback;
