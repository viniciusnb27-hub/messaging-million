-- Synthetic database contract only: no patient, provider, or production data.
-- Fluxos W6: passo a passo ponta a ponta, só pelas RPCs que a tela usa, como a Diretoria.
--  1. os fluxos do sistema aparecem com contadores;
--  2. editar o prompt de um agente e voltar a versão;
--  3. criar o fluxo CUSTOM "Reativar cancelados 60 dias" (gatilho cancelado, espera 60 dias, condição,
--     mensagem com voz, etapa do CRM), simular com lead fictício e publicar (com a flag desligada nada anda);
--  4. fluxo de 3 passos com 3 agentes diferentes: a simulação mostra qual agente responde em cada passo.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

-- ── Fixture ────────────────────────────────────────────────────────────────
insert into auth.users (id, instance_id, aud, role, email, encrypted_password, email_confirmed_at,
  raw_app_meta_data, raw_user_meta_data, created_at, updated_at) values
  ('e6100000-0000-4000-8000-000000000001', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated',
   'w6-owner@example.test', 'not-used', now(), '{"provider":"email"}', '{}'::jsonb, now(), now())
on conflict (id) do nothing;
insert into public.profiles (id, name, email, active) values
  ('e6100000-0000-4000-8000-000000000001', 'Synthetic owner', 'w6-owner@example.test', true)
on conflict (id) do update set active = true;
insert into public.user_roles (user_id, role) values ('e6100000-0000-4000-8000-000000000001', 'c_level') on conflict do nothing;
insert into private.eva_c_level_owner (singleton, user_id, active, appointed_by, appointment_reason)
values (true, 'e6100000-0000-4000-8000-000000000001', true, 'e6100000-0000-4000-8000-000000000001', 'pgTAP fluxos e2e fixture')
on conflict (singleton) do update
  set user_id = excluded.user_id, active = true, appointed_by = excluded.appointed_by,
      appointment_reason = excluded.appointment_reason;
insert into public.crm_empresas (id, name, slug, active) values
  ('e6200000-0000-4000-8000-000000000001', 'Fluxos e2e sintética', 'fluxos-e2e-sintetica', true);
insert into public.crm_empresa_members (empresa_id, user_id, role, active) values
  ('e6200000-0000-4000-8000-000000000001', 'e6100000-0000-4000-8000-000000000001', 'c_level', true)
on conflict do nothing;
insert into public.pipelines (id, name, owner_id, empresa_id, product_key) values
  ('e6300000-0000-4000-8000-000000000001', 'Comercial e2e', 'e6100000-0000-4000-8000-000000000001',
   'e6200000-0000-4000-8000-000000000001', 'MOBIMEDICAL');
select private.eva_funil_instalar('e6300000-0000-4000-8000-000000000001');

-- O dono do produto de saúde (private.eva_patient_principal_assert) tem teste próprio na W3 e exige a
-- configuração clínica real; aqui, só nesta transação, vale o mesmo usuário C-Level do fixture.
create or replace function private.eva_patient_principal_assert(p_empresa uuid)
returns uuid language plpgsql stable security definer set search_path = '' as $$
begin
  if auth.uid() is distinct from 'e6100000-0000-4000-8000-000000000001'::uuid then
    raise exception 'patient_principal_access_denied' using errcode = '42501';
  end if;
  return gen_random_uuid();
end $$;

create function pg_temp.as_owner() returns void language plpgsql as $$ begin
  perform set_config('request.jwt.claim.role', '', true);
  perform set_config('request.jwt.claim.sub', '', true);
  perform set_config('request.jwt.claims', jsonb_build_object('role', 'authenticated',
    'sub', 'e6100000-0000-4000-8000-000000000001')::text, true);
end; $$;
create function pg_temp.as_service() returns void language plpgsql as $$ begin
  perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  perform set_config('request.jwt.claim.role', 'service_role', true);
  perform set_config('request.jwt.claim.sub', '', true);
end; $$;

-- Os fluxos do sistema nascem do que já existe (a tela chama a sincronia como serviço).
select pg_temp.as_service();
select public.eva_flow_system_sync('e6200000-0000-4000-8000-000000000001');

-- ── 1. /fluxos: fluxos do sistema com contadores ─────────────────────────
select pg_temp.as_owner();
select is((select count(*)::integer from jsonb_array_elements(public.eva_flows_list('e6200000-0000-4000-8000-000000000001')) f
    where f->>'kind' = 'SISTEMA'), 4, 'a tela lista os fluxos do sistema (entrada, venda, pós-venda e cobrança)');
select ok((select bool_and(jsonb_array_length(public.eva_flow_live_counts((f->>'id')::uuid)->'nodes') > 3
    and public.eva_flow_live_counts((f->>'id')::uuid) ? 'edges')
  from jsonb_array_elements(public.eva_flows_list('e6200000-0000-4000-8000-000000000001')) f where f->>'kind' = 'SISTEMA'),
  'cada fluxo do sistema responde os contadores por nó e por seta');
select ok((select bool_and((f->>'status') = 'PUBLICADO') from jsonb_array_elements(public.eva_flows_list('e6200000-0000-4000-8000-000000000001')) f
    where f->>'kind' = 'SISTEMA'), 'os fluxos do sistema espelham o que já roda');
select ok(not exists (select 1 from jsonb_array_elements(public.eva_flows_list('e6200000-0000-4000-8000-000000000001')) f
    where f->>'kind' = 'SISTEMA' and (f->>'executa')::boolean), 'fluxo do sistema nunca é executado pelo motor');

-- ── 2. Agentes: criar, editar o prompt e voltar a versão ─────────────────
select set_config('t.ag1', (public.eva_flow_agent_create('e6200000-0000-4000-8000-000000000001', 'Qualificador e2e', 'Qualificar o lead',
  'Você é o Qualificador: descubra quem é o cliente e quantas vidas. Use frases curtas.', 'gpt-6-luna', false))::text, false);
select set_config('t.ag2', (public.eva_flow_agent_create('e6200000-0000-4000-8000-000000000001', 'Proposta e2e', 'Montar a proposta',
  'Você monta a proposta com o preço da tabela, sem inventar valores.', 'gpt-6-luna', true))::text, false);
select set_config('t.ag3', (public.eva_flow_agent_create('e6200000-0000-4000-8000-000000000001', 'Cobranca e2e', 'Cobrança e pagamento',
  'Você ajuda o cliente a pagar com educação, mandando só o link já aberto.', 'gpt-4o-mini', false))::text, false);
select is(current_setting('t.ag1')::jsonb->>'status', 'inactive', 'o agente criado para um passo nasce inativo');
select is((select ai_model from private.eva_robot_runtime where empresa_id = 'e6200000-0000-4000-8000-000000000001'
    and subject_key = 'agent:' || (current_setting('t.ag1')::jsonb->>'id')), 'gpt-6-luna', 'modelo padrão do agente do passo: gpt-6-luna');
select is((select voice_enabled from private.eva_robot_runtime where empresa_id = 'e6200000-0000-4000-8000-000000000001'
    and subject_key = 'agent:' || (current_setting('t.ag2')::jsonb->>'id')), true, 'voz ligada no agente que pediu voz');
select throws_ok($$select public.eva_flow_agent_create('e6200000-0000-4000-8000-000000000001', 'X', 'f', 'curto')$$,
  '22023', null, 'agente sem nome ou sem prompt decente é recusado');

select ok((public.eva_agent_prompt_snapshot('e6200000-0000-4000-8000-000000000001', (current_setting('t.ag1')::jsonb->>'id')::uuid,
  'Prompt novo: seja ainda mais breve.', (select prompt_compiled from public.agents where id = (current_setting('t.ag1')::jsonb->>'id')::uuid),
  'ajuste do e2e'))->>'ok' = 'true', 'salvar o prompt registra a versão');
update public.agents set prompt_compiled = 'Prompt novo: seja ainda mais breve.' where id = (current_setting('t.ag1')::jsonb->>'id')::uuid;
select ok((public.eva_agent_versions('e6200000-0000-4000-8000-000000000001', (current_setting('t.ag1')::jsonb->>'id')::uuid)->'versions') is not null
  and jsonb_array_length(public.eva_agent_versions('e6200000-0000-4000-8000-000000000001', (current_setting('t.ag1')::jsonb->>'id')::uuid)->'versions') >= 1,
  'o histórico de versões do agente existe');
select public.eva_agent_prompt_restore('e6200000-0000-4000-8000-000000000001', (current_setting('t.ag1')::jsonb->>'id')::uuid, 1);
select ok((select prompt_compiled from public.agents where id = (current_setting('t.ag1')::jsonb->>'id')::uuid) like 'Você é o Qualificador%',
  'voltar a versão devolve o prompt anterior');

-- ── 3. Fluxo CUSTOM "Reativar cancelados 60 dias" ────────────────────────
select set_config('t.f1', (public.eva_flow_create('e6200000-0000-4000-8000-000000000001', 'Reativar cancelados 60 dias', 'MOBIMEDICAL'))::text, false);
select is(current_setting('t.f1')::jsonb->>'kind', 'CUSTOM', 'o fluxo novo é personalizado');
select is(current_setting('t.f1')::jsonb->>'status', 'RASCUNHO', 'e nasce em rascunho');
select set_config('t.g1', jsonb_build_object('nodes', jsonb_build_array(
  jsonb_build_object('id', 'g', 'type', 'gatilho', 'label', 'Cliente cancelou', 'position', jsonb_build_object('x', 0, 'y', 0),
    'config', jsonb_build_object('event', 'cancelado', 'params', '{}'::jsonb)),
  jsonb_build_object('id', 'e', 'type', 'espera', 'label', 'Espera 60 dias', 'position', jsonb_build_object('x', 220, 'y', 0),
    'config', jsonb_build_object('dias', 60)),
  jsonb_build_object('id', 'c', 'type', 'condicao', 'label', 'Cancelou por preço?', 'position', jsonb_build_object('x', 440, 'y', 0),
    'config', jsonb_build_object('campo', 'motivo_cancelamento', 'operador', 'igual', 'valor', 'preco')),
  jsonb_build_object('id', 'm', 'type', 'mensagem', 'label', 'Volta com oferta (voz)', 'position', jsonb_build_object('x', 660, 'y', 0),
    'config', jsonb_build_object('texto', 'Oi {{nome}}! O plano {{plano}} voltou por {{valor}}. Quer retomar?', 'canal', 'whatsapp', 'voz', true)),
  jsonb_build_object('id', 'crm', 'type', 'etapa_crm', 'label', 'Em contato', 'position', jsonb_build_object('x', 880, 'y', 0),
    'config', jsonb_build_object('funnel_key', 'EM_CONTATO')),
  jsonb_build_object('id', 'f', 'type', 'fim', 'label', 'Reativado', 'position', jsonb_build_object('x', 1100, 'y', 0),
    'config', jsonb_build_object('resultado', 'ganho')),
  jsonb_build_object('id', 'fp', 'type', 'fim', 'label', 'Segue cancelado', 'position', jsonb_build_object('x', 660, 'y', 140),
    'config', jsonb_build_object('resultado', 'perdido'))),
  'edges', jsonb_build_array(
    jsonb_build_object('id', 'e1', 'source', 'g', 'target', 'e'), jsonb_build_object('id', 'e2', 'source', 'e', 'target', 'c'),
    jsonb_build_object('id', 'e3', 'source', 'c', 'target', 'm', 'condition', 'sim'),
    jsonb_build_object('id', 'e4', 'source', 'c', 'target', 'fp', 'condition', 'nao'),
    jsonb_build_object('id', 'e5', 'source', 'm', 'target', 'crm'), jsonb_build_object('id', 'e6', 'source', 'crm', 'target', 'f')),
  'settings', jsonb_build_object('sai_quando', jsonb_build_array('pagou', 'sair')))::text, false);
select set_config('t.s1', (public.eva_flow_save_draft((current_setting('t.f1')::jsonb->>'id')::uuid, current_setting('t.g1')::jsonb, 'e2e: reativar cancelados'))::text, false);
select is(current_setting('t.s1')::jsonb->>'ok', 'true', 'o rascunho com os 5 tipos de passo é aceito');
select is((public.eva_flow_get((current_setting('t.f1')::jsonb->>'id')::uuid)->'draft'->'graph'->'settings'->'sai_quando')::text,
  '["pagou", "sair"]', 'a saída automática por objetivo fica gravada no desenho');
select is(jsonb_array_length(public.eva_flow_get((current_setting('t.f1')::jsonb->>'id')::uuid)->'draft'->'errosParaPublicar'), 0,
  'sem erros para publicar');

-- Simulação com lead fictício (sem efeito).
select set_config('t.sim', (public.eva_flow_simulate((current_setting('t.f1')::jsonb->>'id')::uuid,
  (current_setting('t.s1')::jsonb->>'versionId')::uuid,
  '{"evento":"cancelado","hora":10,"nome":"Maria","status_cliente":"OPORTUNIDADE","motivo_cancelamento":"preco","plano":"Mensal","valor_texto":"R$ 59,90"}'::jsonb))::text, false);
select is(jsonb_array_length(current_setting('t.sim')::jsonb->'steps'), 6, 'a simulação mostra os 6 passos do caminho');
select is(current_setting('t.sim')::jsonb->>'externalEffects', 'false', 'simular não tem efeito externo');
select is((current_setting('t.sim')::jsonb->'steps'->3->>'type'), 'mensagem', 'o 4º passo é a mensagem');
select ok((current_setting('t.sim')::jsonb->'steps'->3->>'motivo') like '%áudio%'
    and (current_setting('t.sim')::jsonb->'steps'->3->>'motivo') like '%Maria%'
    and (current_setting('t.sim')::jsonb->'steps'->3->>'motivo') like '%R$ 59,90%'
    and (current_setting('t.sim')::jsonb->'steps'->3->>'motivo') like '%Mensal%',
  'a mensagem sai com voz e com nome, plano e valor preenchidos');
select is((current_setting('t.sim')::jsonb->'steps'->2->>'saida'), 'sim', 'a condição de motivo do cancelamento escolhe o caminho sim');
-- Cancelado não recebe: o mesmo caminho para um cliente CANCELADO fica bloqueado.
select is((public.eva_flow_simulate((current_setting('t.f1')::jsonb->>'id')::uuid, (current_setting('t.s1')::jsonb->>'versionId')::uuid,
  '{"evento":"cancelado","hora":10,"nome":"Maria","status_cliente":"CANCELADO","motivo_cancelamento":"preco"}'::jsonb))->'steps'->3->>'status',
  'BLOQUEADO', 'cliente CANCELADO não recebe a mensagem (a trava vale no fluxo novo)');

-- Publicar: com a flag desligada nada é enviado nem iniciado.
select is((public.eva_flow_publish((current_setting('t.f1')::jsonb->>'id')::uuid, (current_setting('t.s1')::jsonb->>'versionId')::uuid))->>'status',
  'PUBLICADO', 'o fluxo publica');
select is((select enabled from private.eva_feature_flag_defaults where flag_key = 'eva.fluxos_execucao'), false, 'eva.fluxos_execucao segue desligada');
select pg_temp.as_service();
select public.eva_flow_engine_tick(50);
select is((select count(*)::integer from public.eva_flow_runs where flow_id = (current_setting('t.f1')::jsonb->>'id')::uuid), 0,
  'com a flag desligada o motor não inicia nenhuma execução');
select is((select count(*)::integer from public.eva_flow_run_steps where flow_id = (current_setting('t.f1')::jsonb->>'id')::uuid), 0,
  'e não executa nenhum passo (nada é enviado)');
select pg_temp.as_owner();
select is((public.eva_flow_live_counts((current_setting('t.f1')::jsonb->>'id')::uuid)->'runs'->>'ativos'), '0', 'os contadores do fluxo novo começam em zero');

-- ── 4. Três passos, três agentes ──────────────────────────────────────────
select set_config('t.f2', (public.eva_flow_create('e6200000-0000-4000-8000-000000000001', 'Venda com 3 agentes', 'MOBIMEDICAL'))::text, false);
select set_config('t.g2', jsonb_build_object('nodes', jsonb_build_array(
  jsonb_build_object('id', 'g', 'type', 'gatilho', 'label', 'Lead novo', 'position', jsonb_build_object('x', 0, 'y', 0),
    'config', jsonb_build_object('event', 'lead_novo', 'params', '{}'::jsonb)),
  jsonb_build_object('id', 'a1', 'type', 'agente', 'label', 'Qualifica', 'position', jsonb_build_object('x', 220, 'y', 0),
    'config', jsonb_build_object('agent_id', current_setting('t.ag1')::jsonb->>'id', 'agent_name', 'Qualificador e2e', 'objetivo', 'Qualificar')),
  jsonb_build_object('id', 'a2', 'type', 'agente', 'label', 'Proposta', 'position', jsonb_build_object('x', 440, 'y', 0),
    'config', jsonb_build_object('agent_id', current_setting('t.ag2')::jsonb->>'id', 'agent_name', 'Proposta e2e', 'objetivo', 'Montar a proposta')),
  jsonb_build_object('id', 'a3', 'type', 'agente', 'label', 'Cobrança', 'position', jsonb_build_object('x', 660, 'y', 0),
    'config', jsonb_build_object('agent_id', current_setting('t.ag3')::jsonb->>'id', 'agent_name', 'Cobranca e2e', 'objetivo', 'Receber o pagamento')),
  jsonb_build_object('id', 'f', 'type', 'fim', 'label', 'Fim', 'position', jsonb_build_object('x', 880, 'y', 0),
    'config', jsonb_build_object('resultado', 'concluido'))),
  'edges', jsonb_build_array(
    jsonb_build_object('id', 'e1', 'source', 'g', 'target', 'a1'), jsonb_build_object('id', 'e2', 'source', 'a1', 'target', 'a2'),
    jsonb_build_object('id', 'e3', 'source', 'a2', 'target', 'a3'), jsonb_build_object('id', 'e4', 'source', 'a3', 'target', 'f')))::text, false);
select set_config('t.s2', (public.eva_flow_save_draft((current_setting('t.f2')::jsonb->>'id')::uuid, current_setting('t.g2')::jsonb, 'e2e: 3 agentes'))::text, false);
select is(current_setting('t.s2')::jsonb->>'ok', 'true', 'o fluxo de 3 agentes é aceito');
select set_config('t.sim2', (public.eva_flow_simulate((current_setting('t.f2')::jsonb->>'id')::uuid, (current_setting('t.s2')::jsonb->>'versionId')::uuid,
  '{"evento":"lead_novo","nome":"Carlos","status_cliente":"OPORTUNIDADE","hora":10}'::jsonb))::text, false);
select ok(current_setting('t.sim2')::jsonb->'steps'->1->>'motivo' like '%Qualificador e2e%', 'passo 1: responde o Qualificador');
select ok(current_setting('t.sim2')::jsonb->'steps'->2->>'motivo' like '%Proposta e2e%', 'passo 2: troca para o agente da Proposta');
select ok(current_setting('t.sim2')::jsonb->'steps'->3->>'motivo' like '%Cobranca e2e%', 'passo 3: troca para o agente da Cobrança');
select is((select count(distinct n->'config'->>'agent_id')::integer
  from jsonb_array_elements(current_setting('t.g2')::jsonb->'nodes') n where n->>'type' = 'agente'), 3, 'são 3 agentes diferentes');

select * from finish();
rollback;
