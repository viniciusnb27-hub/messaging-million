-- Synthetic database contract only: no patient, provider, or production data.
-- Telas: Fluxos, W4 (20261029420000 e 20261029420100): os 4 fluxos SISTEMA gerados da configuração real,
-- contadores ao vivo (estoque por etapa, entradas por origem, Com vendedor por responsável, conversão por
-- coorte, tempo parado e calor), resultados, clientes por nó e a galeria de 12 modelos em RASCUNHO.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

-- ── Contrato de segurança ─────────────────────────────────────────────────────────────────────
select ok((select bool_and(p.prosecdef and p.proconfig = array['search_path=""']) from pg_proc p
  where p.oid in ('public.eva_flow_live_counts(uuid,integer)'::regprocedure,
    'public.eva_flow_live_counts(uuid)'::regprocedure,
    'public.eva_flow_system_sync(uuid)'::regprocedure,
    'public.eva_flow_results(uuid,integer)'::regprocedure,
    'public.eva_flow_node_leads(uuid,text,integer,integer,integer)'::regprocedure,
    'public.eva_flow_templates(uuid)'::regprocedure,
    'public.eva_flow_template_use(uuid,text)'::regprocedure,
    'private.eva_flow_metrics(uuid,integer)'::regprocedure,
    'private.eva_flow_system_graph(uuid,text)'::regprocedure,
    'private.eva_flow_system_sync(uuid)'::regprocedure,
    'private.eva_flow_is_diretoria(uuid,uuid)'::regprocedure)),
  'as funções dos fluxos são DEFINER com search_path vazio');
select ok(has_function_privilege('authenticated', 'public.eva_flow_live_counts(uuid,integer)', 'execute')
  and has_function_privilege('service_role', 'public.eva_flow_live_counts(uuid,integer)', 'execute')
  and not has_function_privilege('anon', 'public.eva_flow_live_counts(uuid,integer)', 'execute')
  and has_function_privilege('authenticated', 'public.eva_flow_results(uuid,integer)', 'execute')
  and not has_function_privilege('anon', 'public.eva_flow_results(uuid,integer)', 'execute')
  and has_function_privilege('authenticated', 'public.eva_flow_node_leads(uuid,text,integer,integer,integer)', 'execute')
  and not has_function_privilege('anon', 'public.eva_flow_node_leads(uuid,text,integer,integer,integer)', 'execute')
  and has_function_privilege('authenticated', 'public.eva_flow_templates(uuid)', 'execute')
  and not has_function_privilege('anon', 'public.eva_flow_templates(uuid)', 'execute')
  and has_function_privilege('authenticated', 'public.eva_flow_template_use(uuid,text)', 'execute')
  and not has_function_privilege('anon', 'public.eva_flow_template_use(uuid,text)', 'execute')
  and not has_function_privilege('anon', 'public.eva_flow_system_sync(uuid)', 'execute'),
  'só authenticated e service_role chamam as RPCs; anon nunca');
select ok(not exists(select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'private' and p.proname like 'eva_flow_%'
    and (has_function_privilege('anon', p.oid, 'execute') or has_function_privilege('authenticated', p.oid, 'execute')
      or has_function_privilege('service_role', p.oid, 'execute'))),
  'as funções private dos fluxos não têm EXECUTE para os papéis da API');
select ok((select relrowsecurity from pg_class where oid = 'public.eva_flows'::regclass)
  and (select relrowsecurity from pg_class where oid = 'public.eva_flow_versions'::regclass)
  and (select relrowsecurity from pg_class where oid = 'public.eva_flow_templates'::regclass)
  and not has_table_privilege('anon', 'public.eva_flows', 'select')
  and not has_table_privilege('anon', 'public.eva_flow_versions', 'select')
  and not has_table_privilege('anon', 'public.eva_flow_templates', 'select')
  and not has_table_privilege('authenticated', 'public.eva_flow_templates', 'select'),
  'fluxos, versões e modelos têm RLS e a API não lê direto');

-- ── Fixture ───────────────────────────────────────────────────────────────────────────────────
insert into auth.users (id, instance_id, aud, role, email, encrypted_password, email_confirmed_at,
  raw_app_meta_data, raw_user_meta_data, created_at, updated_at) values
  ('f4200000-0000-4000-8000-000000000001', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'fluxo-owner@example.test', 'not-used', now(), '{"provider":"email"}', '{}'::jsonb, now(), now()),
  ('f4200000-0000-4000-8000-000000000002', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'fluxo-vendedor@example.test', 'not-used', now(), '{"provider":"email"}', '{}'::jsonb, now(), now()),
  ('f4200000-0000-4000-8000-000000000003', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'fluxo-fora@example.test', 'not-used', now(), '{"provider":"email"}', '{}'::jsonb, now(), now())
on conflict (id) do nothing;
insert into public.profiles (id, name, email, active) values
  ('f4200000-0000-4000-8000-000000000001', 'Synthetic owner', 'fluxo-owner@example.test', true),
  ('f4200000-0000-4000-8000-000000000002', 'Synthetic vendedor', 'fluxo-vendedor@example.test', true),
  ('f4200000-0000-4000-8000-000000000003', 'Synthetic fora', 'fluxo-fora@example.test', true)
on conflict (id) do update set active = true;
insert into public.user_roles (user_id, role) values
  ('f4200000-0000-4000-8000-000000000001', 'c_level'),
  ('f4200000-0000-4000-8000-000000000003', 'admin')
on conflict do nothing;
insert into private.eva_c_level_owner(singleton, user_id, active, appointed_by, appointment_reason)
values (true, 'f4200000-0000-4000-8000-000000000001', true, 'f4200000-0000-4000-8000-000000000001', 'pgTAP fluxos owner fixture')
on conflict (singleton) do update
  set user_id = excluded.user_id, active = true, appointed_by = excluded.appointed_by,
      appointment_reason = excluded.appointment_reason;

insert into public.crm_empresas(id, name, slug, active) values
  ('f4300000-0000-4000-8000-000000000001', 'Fluxos sintético', 'fluxos-sintetico', true);
insert into public.crm_empresa_members (empresa_id, user_id, role, active) values
  ('f4300000-0000-4000-8000-000000000001', 'f4200000-0000-4000-8000-000000000001', 'c_level', true)
on conflict do nothing;
insert into public.pipelines(id, name, owner_id, empresa_id, product_key) values
  ('f4400000-0000-4000-8000-000000000001', 'Comercial sintético', 'f4200000-0000-4000-8000-000000000001',
   'f4300000-0000-4000-8000-000000000001', 'MOBIMEDICAL');
insert into public.pipeline_stages(id, pipeline_id, name, position, empresa_id) values
  ('f4500000-0000-4000-8000-000000000001', 'f4400000-0000-4000-8000-000000000001', 'Importado', 0, 'f4300000-0000-4000-8000-000000000001'),
  ('f4500000-0000-4000-8000-000000000002', 'f4400000-0000-4000-8000-000000000001', 'Qualificacao', 1, 'f4300000-0000-4000-8000-000000000001'),
  ('f4500000-0000-4000-8000-000000000003', 'f4400000-0000-4000-8000-000000000001', 'Proposta', 2, 'f4300000-0000-4000-8000-000000000001');
select private.eva_funil_instalar('f4400000-0000-4000-8000-000000000001');

create function pg_temp.stage(k text) returns uuid language sql as $$
  select id from public.pipeline_stages where pipeline_id = 'f4400000-0000-4000-8000-000000000001' and funnel_key = k $$;
create function pg_temp.as_user(p_user uuid) returns void language plpgsql as $$ begin
  perform set_config('request.jwt.claim.role', '', true);
  perform set_config('request.jwt.claim.sub', '', true);
  perform set_config('request.jwt.claims', jsonb_build_object('role', 'authenticated', 'sub', p_user)::text, true);
end; $$;
create function pg_temp.as_service() returns void language plpgsql as $$ begin
  perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  perform set_config('request.jwt.claim.role', 'service_role', true);
  perform set_config('request.jwt.claim.sub', '', true);
end; $$;
create function pg_temp.lead(n integer) returns uuid language sql immutable as $$
  select ('f4600000-0000-4000-8000-0000000000' || lpad(n::text, 2, '0'))::uuid $$;
-- nó e seta de uma resposta de eva_flow_live_counts
create function pg_temp.nd(doc jsonb, id text) returns jsonb language sql immutable as $$
  select n from jsonb_array_elements(doc->'nodes') n where n->>'nodeId' = id $$;
create function pg_temp.ed(doc jsonb, id text) returns jsonb language sql immutable as $$
  select e from jsonb_array_elements(doc->'edges') e where e->>'edgeId' = id $$;
create function pg_temp.grafo(p_flow text) returns jsonb language sql stable as $$
  select v.graph from public.eva_flows f join public.eva_flow_versions v on v.id = f.current_version_id
   where f.empresa_id = 'f4300000-0000-4000-8000-000000000001' and f.system_key = p_flow $$;

-- Leads: 1 Novo/Google, 2 Em contato/site, 3 Proposta com vendedor, 4 Cliente ativo/WhatsApp,
-- 5 Perdido/indicação, 6 Novo lead criado há 60 dias (fora da janela, parado), 7 Em contato/Instagram.
insert into public.crm_leads(id, empresa_id, pipeline_id, stage_id, contact_name, contact_number, created_at) values
  (pg_temp.lead(1), 'f4300000-0000-4000-8000-000000000001', 'f4400000-0000-4000-8000-000000000001', pg_temp.stage('NOVO_LEAD'), 'Synthetic 1', null, now()),
  (pg_temp.lead(2), 'f4300000-0000-4000-8000-000000000001', 'f4400000-0000-4000-8000-000000000001', pg_temp.stage('EM_CONTATO'), 'Synthetic 2', null, now()),
  (pg_temp.lead(4), 'f4300000-0000-4000-8000-000000000001', 'f4400000-0000-4000-8000-000000000001', pg_temp.stage('CLIENTE_ATIVO'), 'Synthetic 4', null, now()),
  (pg_temp.lead(5), 'f4300000-0000-4000-8000-000000000001', 'f4400000-0000-4000-8000-000000000001', pg_temp.stage('PERDIDO'), 'Synthetic 5', null, now()),
  (pg_temp.lead(6), 'f4300000-0000-4000-8000-000000000001', 'f4400000-0000-4000-8000-000000000001', pg_temp.stage('NOVO_LEAD'), 'Synthetic 6', null, now() - interval '60 days'),
  (pg_temp.lead(7), 'f4300000-0000-4000-8000-000000000001', 'f4400000-0000-4000-8000-000000000001', pg_temp.stage('EM_CONTATO'), 'Synthetic 7', null, now());
insert into public.pipeline_sellers(pipeline_id, seller_id, position, empresa_id) values
  ('f4400000-0000-4000-8000-000000000001', 'f4200000-0000-4000-8000-000000000002', 0, 'f4300000-0000-4000-8000-000000000001');
insert into public.crm_leads(id, empresa_id, pipeline_id, stage_id, contact_name, contact_number, created_at, assigned_seller_id, operational_owner) values
  (pg_temp.lead(3), 'f4300000-0000-4000-8000-000000000001', 'f4400000-0000-4000-8000-000000000001', pg_temp.stage('PROPOSTA'), 'Synthetic 3', null, now(),
   'f4200000-0000-4000-8000-000000000002', 'USER');
-- Sem histórico de etapa: o tempo parado conta desde a criação do lead.
delete from public.crm_lead_audit_events where empresa_id = 'f4300000-0000-4000-8000-000000000001';
insert into public.eva_lead_attribution(lead_id, empresa_id, channel, utm_source)
select pg_temp.lead(v.n), 'f4300000-0000-4000-8000-000000000001', v.c, v.u
  from (values (1, 'ANUNCIO_GOOGLE', 'google'), (2, 'SITE', null), (3, 'VENDEDOR', null), (4, 'WHATSAPP', null),
               (5, 'INDICACAO', null), (6, 'WHATSAPP', null), (7, 'REDES', 'instagram')) v(n, c, u)
on conflict (lead_id) do update set channel = excluded.channel, utm_source = excluded.utm_source;

-- Configuração real que o fluxo precisa refletir.
insert into private.eva_followup_settings(empresa_id, lead_steps_minutes, proposal_steps_minutes, payment_delay_minutes)
values ('f4300000-0000-4000-8000-000000000001', '{30,720,2880}', '{600,3000}', 45);
insert into private.eva_billing_dunning_settings(empresa_id, suspend_after_days, warn_days_before)
values ('f4300000-0000-4000-8000-000000000001', 7, 2);

-- ── Semente idempotente ───────────────────────────────────────────────────────────────────────
select is((select count(*)::integer from public.eva_flows where empresa_id = 'f4300000-0000-4000-8000-000000000001'), 0,
  'antes da sincronia a empresa não tem fluxos');
select lives_ok($$select private.eva_flow_system_sync('f4300000-0000-4000-8000-000000000001')$$, 'a sincronia roda');
select is((select array_agg(system_key order by system_key) from public.eva_flows
            where empresa_id = 'f4300000-0000-4000-8000-000000000001' and kind = 'SISTEMA'),
  array['COBRANCA', 'ENTRADA', 'POS_VENDA', 'VENDA'], 'nascem os 4 fluxos SISTEMA');
select is((select array_agg(name order by name) from public.eva_flows
            where empresa_id = 'f4300000-0000-4000-8000-000000000001' and kind = 'SISTEMA'),
  array['Cobrança', 'Entrada de leads', 'Pós-venda', 'Venda'], 'com os nomes em português');
select ok((select bool_and(status = 'PUBLICADO' and current_version_id is not null and product_key = 'MOBIMEDICAL')
            from public.eva_flows where empresa_id = 'f4300000-0000-4000-8000-000000000001'),
  'fluxos publicados, com versão atual e produto do pipeline');
select is((select count(*)::integer from public.eva_flow_versions where empresa_id = 'f4300000-0000-4000-8000-000000000001'), 4,
  'uma versão 1 por fluxo');
select is((select count(*)::integer from jsonb_each(private.eva_flow_system_sync('f4300000-0000-4000-8000-000000000001')) j
            where (j.value->>'nova')::boolean), 0, 'rodar de novo não cria versão');
select is((select count(*)::integer from public.eva_flow_versions where empresa_id = 'f4300000-0000-4000-8000-000000000001'), 4,
  'continua uma versão por fluxo');

-- Grafo válido: arestas ligam nós existentes, tipos do contrato, ids únicos, rótulos só onde cabe.
select ok((select bool_and(
    (select count(*) from jsonb_array_elements(g.graph->'nodes') n where n->>'id' = e->>'source') = 1
    and (select count(*) from jsonb_array_elements(g.graph->'nodes') n where n->>'id' = e->>'target') = 1)
  from public.eva_flow_versions g, jsonb_array_elements(g.graph->'edges') e
  where g.empresa_id = 'f4300000-0000-4000-8000-000000000001'), 'toda aresta liga dois nós existentes');
select ok((select bool_and(n->>'type' in ('gatilho','agente','mensagem','espera','condicao','etapa_crm','financeiro','humano','vendedor','fim')
                           and jsonb_typeof(n->'position') = 'object' and jsonb_typeof(n->'config') = 'object')
  from public.eva_flow_versions g, jsonb_array_elements(g.graph->'nodes') n
  where g.empresa_id = 'f4300000-0000-4000-8000-000000000001'), 'tipos de nó e formato do contrato');
select is((select count(*)::integer from (select g.flow_id, n->>'id' from public.eva_flow_versions g,
    jsonb_array_elements(g.graph->'nodes') n where g.empresa_id = 'f4300000-0000-4000-8000-000000000001'
    group by 1, 2 having count(*) > 1) d), 0, 'ids de nó únicos por fluxo');
select ok((select bool_and(e->>'id' ~ '^[A-Za-z0-9_-]{1,80}$' and e->>'source' ~ '^[A-Za-z0-9_-]{1,64}$')
  from public.eva_flow_versions g, jsonb_array_elements(g.graph->'edges') e
  where g.empresa_id = 'f4300000-0000-4000-8000-000000000001'), 'ids de ligação no formato da validação da W1');
select ok((select bool_and(e->>'condition' is null
      or (select n->>'type' from jsonb_array_elements(g.graph->'nodes') n where n->>'id' = e->>'source') in ('condicao', 'vendedor'))
  from public.eva_flow_versions g, jsonb_array_elements(g.graph->'edges') e
  where g.empresa_id = 'f4300000-0000-4000-8000-000000000001'), 'só condição e vendedor têm saída com rótulo');
select ok((select bool_and(n->'config'->>'lane' is not null) from public.eva_flow_versions g,
    jsonb_array_elements(g.graph->'nodes') n where g.empresa_id = 'f4300000-0000-4000-8000-000000000001'),
  'todo nó diz em que trilho está');

-- Entrada: todas as 12 portas; as sem integração aparecem como Em preparação.
select is((select count(*)::integer from jsonb_array_elements(pg_temp.grafo('ENTRADA')->'nodes') n
  where n->'config'->>'entrada' is not null and n->>'type' = 'gatilho' and n->'config'->>'event' like 'entrada\_%'), 12,
  'Entrada de leads tem as 12 portas, cada uma com o gatilho entrada_*');
select is((select array_agg(n->'config'->>'entrada' order by n->'config'->>'entrada')
  from jsonb_array_elements(pg_temp.grafo('ENTRADA')->'nodes') n where n->'config'->>'estado' = 'EM_PREPARACAO'),
  array['email', 'facebook', 'instagram'], 'Instagram, Facebook e e-mail aparecem como Em preparação');
select ok((select bool_and(n->'config'->'live'->>'key' is not null) from jsonb_array_elements(pg_temp.grafo('ENTRADA')->'nodes') n
  where n->'config'->>'entrada' is not null), 'toda porta tem contador ao vivo');
select ok(exists(select 1 from jsonb_array_elements(pg_temp.grafo('ENTRADA')->'nodes') n where n->>'type' = 'vendedor')
  and exists(select 1 from jsonb_array_elements(pg_temp.grafo('ENTRADA')->'nodes') n where n->>'type' = 'condicao' and n->'config'->>'campo' = 'vidas'),
  'a Entrada converge para o roteamento (cliente existente, 5+ vidas, vendedor)');

-- Venda: nó vendedor com SLA e saídas; trilhos; config real do follow-up e dos agentes.
select ok(exists(select 1 from jsonb_array_elements(pg_temp.grafo('VENDA')->'nodes') n
  where n->>'type' = 'vendedor' and n->'config'->>'sla_horas' is not null
    and exists(select 1 from jsonb_array_elements(n->'config'->'criterios') c where c->>'tipo' = 'b2b_vidas' and (c->>'valor')::integer = 5)),
  'Venda tem o nó vendedor (5+ vidas, SLA)');
select ok((select array_agg(e->>'condition' order by e->>'condition') @> array['devolver_eva', 'perdido', 'proposta_enviada', 'sla']
  from jsonb_array_elements(pg_temp.grafo('VENDA')->'edges') e where e->>'source' = 'v_vend'),
  'o vendedor tem as saídas proposta enviada, perdido, devolve para a Eva e prazo estourado');
select is((select jsonb_array_length(pg_temp.grafo('VENDA')->'lanes')), 5, 'trilhos: Entrada, Venda, Cliente, Cobrança e Encerrado');
select is((select (n->'config'->>'horas')::numeric from jsonb_array_elements(pg_temp.grafo('VENDA')->'nodes') n where n->>'id' = 'v_w1'), 0.5,
  'a espera 1 vem de eva_followup_settings (30 min = 0,5 h)');
select is((select (n->'config'->>'horas')::numeric from jsonb_array_elements(pg_temp.grafo('VENDA')->'nodes') n where n->>'id' = 'v_pw1'), 10.0,
  'o lembrete da proposta vem de proposal_steps_minutes (600 min = 10 h)');
select is((select (n->'config'->'real'->>'minutos')::integer from jsonb_array_elements(pg_temp.grafo('VENDA')->'nodes') n where n->>'id' = 'v_pe'), 45,
  'o link abandonado vem de payment_delay_minutes');
select ok(not exists(select 1 from jsonb_array_elements(pg_temp.grafo('VENDA')->'nodes') n
  where n->>'type' = 'mensagem' and n->'config'->>'template_key' is not null
    and n->'config'->>'template_key' !~ '^followup:[a-z_]{2,40}:[0-9]{1,2}$'), 'modelos de mensagem no formato aceito pela W1');
select is((select array_agg(n->>'id' order by n->>'id') from jsonb_array_elements(pg_temp.grafo('COBRANCA')->'nodes') n where n->>'type' = 'mensagem'),
  array['c_m0', 'c_m25', 'c_m7'], 'a Cobrança do Flow tem só os lembretes de antes do 1º pagamento (dias 1, 7 e 25)');
select is((select sum((n->'config'->>'dias')::integer)::integer from jsonb_array_elements(pg_temp.grafo('COBRANCA')->'nodes') n where n->>'type' = 'espera'), 29,
  'as esperas fecham 30 dias com o lembrete do dia 1 (6 + 18 + 5)');
select ok(not exists(select 1 from jsonb_array_elements(pg_temp.grafo('COBRANCA')->'nodes') n
    where n->>'type' = 'financeiro' or n::text ~* '(dunning|suspens|vencimento_proximo|em_atraso)'),
  'a Cobrança do Flow não repete a régua de mensalidade (aviso, atraso, suspensão), que é da régua única da F1');
select ok(exists(select 1 from jsonb_array_elements(pg_temp.grafo('COBRANCA')->'nodes') n
    where n->>'type' = 'etapa_crm' and n->'config'->>'funnel_key' = 'PERDIDO' and n->'config'->>'loss_reason_code' = 'NAO_CONTRATOU'),
  'aos 30 dias sem pagar o lead vai para Perdido com o motivo "não contratou"');
select is(private.eva_flow_graph_errors(pg_temp.grafo('COBRANCA'), true), '[]'::jsonb, 'o desenho da Cobrança passa na validação completa do motor');
select ok((select n->'config'->>'agent_id' is null from jsonb_array_elements(pg_temp.grafo('VENDA')->'nodes') n where n->>'id' = 'v_ag'),
  'sem agente configurado o nó fica sem agent_id (não inventa)');

-- Mudar a configuração real gera versão nova (e só ela).
update private.eva_followup_settings set lead_steps_minutes = '{90,720,2880}'
 where empresa_id = 'f4300000-0000-4000-8000-000000000001';
select is((select array_agg(k order by k) from jsonb_object_keys(
    (select jsonb_object_agg(j.key, j.value) from jsonb_each(private.eva_flow_system_sync('f4300000-0000-4000-8000-000000000001')) j
      where (j.value->>'nova')::boolean)) k), array['VENDA'], 'só o fluxo Venda ganha versão nova');
select is((select max(v.version) from public.eva_flow_versions v join public.eva_flows f on f.id = v.flow_id where f.system_key = 'VENDA'
            and f.empresa_id = 'f4300000-0000-4000-8000-000000000001'), 2, 'Venda está na versão 2');
select is((select (n->'config'->>'horas')::numeric from jsonb_array_elements(pg_temp.grafo('VENDA')->'nodes') n where n->>'id' = 'v_w1'), 1.5,
  'a versão atual reflete os 90 minutos');

-- ── Acesso ────────────────────────────────────────────────────────────────────────────────────
create temp table t_venda as select f.id from public.eva_flows f
 where f.empresa_id = 'f4300000-0000-4000-8000-000000000001' and f.system_key = 'VENDA';
create temp table t_entrada as select f.id from public.eva_flows f
 where f.empresa_id = 'f4300000-0000-4000-8000-000000000001' and f.system_key = 'ENTRADA';
create temp table t_cob as select f.id from public.eva_flows f
 where f.empresa_id = 'f4300000-0000-4000-8000-000000000001' and f.system_key = 'COBRANCA';

select pg_temp.as_user('f4200000-0000-4000-8000-000000000003');
select throws_ok($$select public.eva_flow_live_counts((select id from t_venda))$$, '42501', 'flow_access_denied',
  'quem não é Diretoria não vê os contadores');
select throws_ok($$select public.eva_flow_results((select id from t_venda))$$, '42501', 'flow_access_denied',
  'quem não é Diretoria não vê os resultados');
select throws_ok($$select public.eva_flow_node_leads((select id from t_venda), 'v_nov')$$, '42501', 'flow_access_denied',
  'quem não é Diretoria não vê os clientes do nó');
select throws_ok($$select public.eva_flow_templates('f4300000-0000-4000-8000-000000000001')$$, '42501', 'flow_access_denied',
  'quem não é Diretoria não vê a galeria');
select throws_ok($$select public.eva_flow_template_use('f4300000-0000-4000-8000-000000000001', 'recuperar_pagamento')$$, '42501', 'flow_access_denied',
  'quem não é Diretoria não cria fluxo do modelo');
select throws_ok($$select public.eva_flow_system_sync('f4300000-0000-4000-8000-000000000001')$$, '42501', 'flow_access_denied',
  'quem não é Diretoria não sincroniza');
select pg_temp.as_user('f4200000-0000-4000-8000-000000000002');
select throws_ok($$select public.eva_flow_live_counts((select id from t_venda))$$, '42501', 'flow_access_denied',
  'o vendedor não vê os contadores');
select pg_temp.as_user('f4200000-0000-4000-8000-000000000001');
select throws_ok($$select public.eva_flow_live_counts('f4300000-0000-4000-8000-0000000000ff')$$, 'P0002', 'flow_not_found',
  'fluxo inexistente');

-- ── Contadores ao vivo (Diretoria) ───────────────────────────────────────────────────────────
select set_config('t.venda', (select public.eva_flow_live_counts((select id from t_venda), 30))::text, false);
select set_config('t.entrada', (select public.eva_flow_live_counts((select id from t_entrada), 30))::text, false);
select set_config('t.cob', (select public.eva_flow_live_counts((select id from t_cob)))::text, false);

select is(current_setting('t.venda')::jsonb->>'externalEffects', 'false', 'contar não tem efeito externo');
select is(current_setting('t.venda')::jsonb->>'janelaDias', '30', 'janela de 30 dias');
select is(jsonb_typeof(current_setting('t.venda')::jsonb->'nodes'), 'array', 'nós em lista, como o contrato da W1');
select is(jsonb_array_length(current_setting('t.venda')::jsonb->'etapas'), (select count(*)::integer from private.eva_funil_etapas()),
  'os trilhos trazem todas as etapas do funil');
select is(pg_temp.nd(current_setting('t.venda')::jsonb, 'v_nov')->>'agora', '2', 'Novo lead tem 2 agora (o antigo conta no estoque)');
select is(pg_temp.nd(current_setting('t.venda')::jsonb, 'v_nov')->>'coorte', '6', 'a coorte de Novo lead são os 6 criados na janela');
select is(pg_temp.nd(current_setting('t.venda')::jsonb, 'v_con')->>'agora', '2', 'Em contato tem 2');
select is(pg_temp.nd(current_setting('t.venda')::jsonb, 'v_con')->>'coorte', '4', 'coorte de Em contato: quem chegou lá ou além (sem Novo e Perdido)');
select is(pg_temp.nd(current_setting('t.venda')::jsonb, 'v_prop')->>'agora', '1', 'Proposta enviada tem 1');
select is(pg_temp.nd(current_setting('t.venda')::jsonb, 'v_boas')->>'agora', '1', 'Cliente ativo (boas-vindas) tem 1');
select is(pg_temp.nd(current_setting('t.venda')::jsonb, 'v_perdido')->>'agora', '1', 'Perdido tem 1');
select is(pg_temp.nd(current_setting('t.venda')::jsonb, 'v_vend')->>'agora', '1', 'Com vendedor tem 1');
select is(pg_temp.nd(current_setting('t.venda')::jsonb, 'v_vend')#>>'{porResponsavel,0,responsavel}', 'Synthetic vendedor',
  'Com vendedor mostra o responsável');
select is(pg_temp.nd(current_setting('t.venda')::jsonb, 'v_vend')#>>'{porResponsavel,0,quantidade}', '1', 'e a quantidade dele');
select is(pg_temp.nd(current_setting('t.venda')::jsonb, 'v_ag')->>'agora', '4', 'a Eva cuida dos outros 4 leads em Venda');
select is(pg_temp.nd(current_setting('t.venda')::jsonb, 'v_gat')->>'passaram', '6', 'entraram 6 leads na janela');
select is(pg_temp.nd(current_setting('t.venda')::jsonb, 'v_m1')->>'passaram', '0', 'follow-up sem toques na janela: 0 enviados');
select is((pg_temp.ed(current_setting('t.venda')::jsonb, 'e_v_con_v_qual'))->>'conversao', '50.0', 'conversão Em contato para Qualificado: 2 de 4');
select is((pg_temp.ed(current_setting('t.venda')::jsonb, 'e_v_con_v_qual'))->>'base', 'coorte', 'a base da conversão é a coorte');
select ok((pg_temp.ed(current_setting('t.venda')::jsonb, 'e_v_gat_v_nov'))->>'conversao' is null, 'sem base nos dois lados a conversão é nula');
select ok((pg_temp.ed(current_setting('t.venda')::jsonb, 'e_v_qual_v_vend'))->>'conversao' is null, 'a seta para o vendedor não inventa conversão sem base');

-- Mapa de calor: o lead de 60 dias parado em Novo lead.
select is(pg_temp.nd(current_setting('t.venda')::jsonb, 'v_nov')->>'parados24h', '1', 'Novo lead tem 1 lead parado há mais de 24 horas');
select ok((pg_temp.nd(current_setting('t.venda')::jsonb, 'v_nov')->>'paradoHoras')::numeric > 24, 'e o tempo médio parado passa de 24 horas');
select is(pg_temp.nd(current_setting('t.venda')::jsonb, 'v_nov')->>'nivel', 'critico', 'a caixa onde mais gente trava fica crítica');
select is(pg_temp.nd(current_setting('t.venda')::jsonb, 'v_nov')->>'calor', '1.00', 'calor 1 na caixa mais travada');
select is(pg_temp.nd(current_setting('t.venda')::jsonb, 'v_con')->>'nivel', 'normal', 'as outras caixas ficam normais');

-- Entradas por origem real.
select is(pg_temp.nd(current_setting('t.entrada')::jsonb, 'in_google_ads')->>'passaram', '1', 'Google Ads: 1');
select is(pg_temp.nd(current_setting('t.entrada')::jsonb, 'in_site')->>'passaram', '1', 'site: 1');
select is(pg_temp.nd(current_setting('t.entrada')::jsonb, 'in_vendedor')->>'passaram', '1', 'vendedor: 1');
select is(pg_temp.nd(current_setting('t.entrada')::jsonb, 'in_whatsapp')->>'passaram', '1', 'WhatsApp: 1 (o de 60 dias fica fora da janela de 30)');
select is(pg_temp.nd(current_setting('t.entrada')::jsonb, 'in_indicacao')->>'passaram', '1', 'indicação: 1');
select is(pg_temp.nd(current_setting('t.entrada')::jsonb, 'in_instagram')->>'passaram', '1', 'Instagram: 1, ainda Em preparação');
select is(pg_temp.nd(current_setting('t.entrada')::jsonb, 'in_instagram')->>'estado', 'EM_PREPARACAO', 'Instagram sai marcado Em preparação');
select is(pg_temp.nd(current_setting('t.entrada')::jsonb, 'in_facebook')->>'estado', 'EM_PREPARACAO', 'Facebook idem');
select is(pg_temp.nd(current_setting('t.entrada')::jsonb, 'in_lead_ads')->>'passaram', '0', 'Lead Ads sem leads na janela: 0');
select is(pg_temp.nd(current_setting('t.entrada')::jsonb, 'in_lead_ads')->>'estado', 'ATIVA', 'Lead Ads está ativo');
select is(pg_temp.nd(current_setting('t.entrada')::jsonb, 'rot')->>'passaram', '6', 'o roteamento recebe o total das entradas');
select is(pg_temp.nd(current_setting('t.entrada')::jsonb, 'rot_vendedor')->>'passaram', '1', 'rota do vendedor: 1 lead novo com responsável humano');
select is(pg_temp.nd(current_setting('t.entrada')::jsonb, 'rot_atend')->>'passaram', '1', 'rota de atendimento: 1 lead que já virou cliente');
select ok(pg_temp.nd(current_setting('t.cob')::jsonb, 'c_m0') is not null, 'a Cobrança também responde (chamada sem janela)');

-- Janela: com 90 dias o lead antigo entra.
select is(pg_temp.nd(public.eva_flow_live_counts((select id from t_entrada), 90), 'in_whatsapp')->>'passaram', '2',
  'janela de 90 dias inclui o lead antigo');
select is((public.eva_flow_live_counts((select id from t_entrada), 9999))->>'janelaDias', '90', 'janela limitada a 90 dias');

-- ── Resultados do fluxo ──────────────────────────────────────────────────────────────────────
select set_config('t.res', (select public.eva_flow_results((select id from t_venda), 30))::text, false);
select is(current_setting('t.res')::jsonb->>'entradas', '6', 'resultados: 6 entradas na janela');
select is(current_setting('t.res')::jsonb->>'vendas', '0', 'resultados: nenhuma venda ainda');
select is(current_setting('t.res')::jsonb->>'receitaCentavos', '0', 'resultados: receita zero');
select is(current_setting('t.res')::jsonb->>'custoIaCentavos', '0', 'resultados: custo de IA zero');
select is(current_setting('t.res')::jsonb->>'custoIaEscopo', 'empresa', 'o custo de IA é o da empresa');
select is(current_setting('t.res')::jsonb->>'conversaoPct', '0.0', 'resultados: conversão 0%');
select ok(current_setting('t.res')::jsonb->>'tempoMedioHorasAteVenda' is null and current_setting('t.res')::jsonb->>'retorno' is null,
  'sem venda e sem custo, tempo e retorno ficam vazios (não inventa)');
select is((public.eva_flow_results((select id from t_cob), 30))->>'entradas', '0', 'resultados da Cobrança sem mensagens: 0');

-- ── Clientes em cada nó ──────────────────────────────────────────────────────────────────────
select set_config('t.lista', (select public.eva_flow_node_leads((select id from t_venda), 'v_nov'))::text, false);
select is(current_setting('t.lista')::jsonb->>'total', '2', 'lista de Novo lead: total 2');
select is(jsonb_array_length(current_setting('t.lista')::jsonb->'itens'), 2, 'com 2 itens');
select ok((select bool_and(i->>'leadId' is not null and i->>'nome' like 'Synthetic%' and i->>'responsavel' = 'Eva' and i->>'etapaChave' = 'NOVO_LEAD')
  from jsonb_array_elements(current_setting('t.lista')::jsonb->'itens') i), 'cada item traz a ficha (id), o primeiro nome, a etapa e o responsável');
select ok((select bool_or((i->>'horasParado')::numeric > 24) from jsonb_array_elements(current_setting('t.lista')::jsonb->'itens') i),
  'a lista mostra quem está parado há mais tempo');
select is((public.eva_flow_node_leads((select id from t_venda), 'v_nov', 30, 1, 0))->>'total', '2', 'o total não muda com o limite');
select is(jsonb_array_length((public.eva_flow_node_leads((select id from t_venda), 'v_nov', 30, 1, 0))->'itens'), 1, 'o limite vale');
select is(jsonb_array_length((public.eva_flow_node_leads((select id from t_venda), 'v_nov', 30, 1, 1))->'itens'), 1, 'a segunda página também tem 1');
select is((public.eva_flow_node_leads((select id from t_venda), 'v_vend'))#>>'{itens,0,responsavel}', 'Synthetic vendedor', 'Com vendedor lista o responsável');
select is((public.eva_flow_node_leads((select id from t_venda), 'v_vend'))#>>'{itens,0,etapaChave}', 'PROPOSTA', 'e a etapa do funil');
select is((public.eva_flow_node_leads((select id from t_entrada), 'in_google_ads'))#>>'{itens,0,canal}', 'ANUNCIO_GOOGLE', 'a lista da porta mostra o canal');
select is((public.eva_flow_node_leads((select id from t_entrada), 'in_whatsapp', 90))->>'total', '2', 'a lista da porta respeita a janela');
select is((public.eva_flow_node_leads((select id from t_venda), 'v_m1'))->>'total', '0', 'nó sem ninguém: lista vazia');
select throws_ok($$select public.eva_flow_node_leads((select id from t_venda), 'nao_existe')$$, 'P0002', 'flow_node_not_found', 'nó inexistente');

-- ── Galeria de modelos ───────────────────────────────────────────────────────────────────────
select is((select count(*)::integer from public.eva_flow_templates), 28, 'a galeria tem 28 modelos (13 + Pré-cadastro do site + 14 da F5b, 20261031234000)');
select is(jsonb_array_length(public.eva_flow_templates('f4300000-0000-4000-8000-000000000001')), 28, 'a RPC devolve os 28');
select ok((select bool_and(t->>'paraQueServe' <> '' and t->>'quandoUsar' <> '' and t->>'resultadoEsperado' <> ''
    and jsonb_typeof(t->'simulacao') = 'object' and t->'simulacao'->>'resultado' is not null
    and jsonb_array_length(t->'simulacao'->'passos_esperados') > 2)
  from jsonb_array_elements(public.eva_flow_templates('f4300000-0000-4000-8000-000000000001')) t),
  'todo modelo tem o cartão (para que serve, quando usar, resultado esperado) e a simulação pronta');
select ok((select bool_and(t->'diferenciais' ? 'saida_automatica' and t->'diferenciais' ? 'espera_inteligente' and t->'diferenciais' ? 'ia'
    and t->'diferenciais' ? 'regras_travadas' and t->'diferenciais' ? 'metricas' and t->'diferenciais' ? 'canal' and t->'diferenciais' ? 'tudo_ligado')
  from jsonb_array_elements(public.eva_flow_templates('f4300000-0000-4000-8000-000000000001')) t),
  'todo modelo traz os diferenciais (saída automática, espera inteligente, IA, regras travadas, métricas, canal, tudo ligado)');
select ok(not exists(select 1 from jsonb_array_elements(public.eva_flow_templates('f4300000-0000-4000-8000-000000000001')) t,
    jsonb_array_elements(t->'graph'->'nodes') n where n->'config' ? 'texto' and length(n->'config'->>'texto') > 1000),
  'textos dos modelos curtos (até 1000 letras)');
select ok((select bool_and((select count(*) from jsonb_array_elements(t->'graph'->'nodes') n where n->>'id' = e->>'source') = 1
    and (select count(*) from jsonb_array_elements(t->'graph'->'nodes') n where n->>'id' = e->>'target') = 1
    and e->>'id' ~ '^[A-Za-z0-9_-]{1,80}$')
  from jsonb_array_elements(public.eva_flow_templates('f4300000-0000-4000-8000-000000000001')) t, jsonb_array_elements(t->'graph'->'edges') e),
  'as ligações dos modelos apontam para nós existentes, com id válido');
select ok(not exists(select 1 from jsonb_array_elements(public.eva_flow_templates('f4300000-0000-4000-8000-000000000001')) t,
    jsonb_array_elements(t->'graph'->'nodes') n where n->>'type' = 'agente' and n->'config' ? 'agent_id'),
  'sem agente configurado, os nós de agente dos modelos ficam sem agent_id');
select is((select count(*)::integer from jsonb_array_elements(public.eva_flow_templates('f4300000-0000-4000-8000-000000000001')) t
    where t->>'key' in ('venda_mei_sozinha', 'recuperar_pagamento', 'retomar_cadastro', 'boas_vindas_ativacao', 'degustacao_assinante',
      'pos_consulta_indicacao', 'upsell_especialista', 'incluir_dependentes', 'regua_amiga', 'retencao_cancelar',
      'reativar_cancelados', 'lead_anuncio_5min')), 12, 'os 12 modelos pedidos pelo dono');

-- ── Modelos da F5b (20261031234000): inativos, só WhatsApp validado, com SAIR e sem preço inventado ──
select is((select count(*)::integer from public.eva_flow_templates where key in ('pos_degustacao', 'degustacao_nao_usada', 'carrinho_pix_nao_gerado',
    'carrinho_pix_pendente', 'carrinho_erro_pagamento', 'lembretes_1o_pagamento', 'nao_contratou_30_dias', 'confirmacao_pagamento',
    'pix_novo_automatico', 'reativacao_perdidos', 'upsell_familiar', 'risco_cancelamento', 'fora_do_horario', 'aviso_cancelamento_cliente')),
  14, 'os 14 modelos da F5b estão na galeria');
select is((select count(*)::integer from public.eva_flow_templates t
    where t.key in ('pos_degustacao', 'degustacao_nao_usada', 'carrinho_pix_nao_gerado', 'carrinho_pix_pendente', 'carrinho_erro_pagamento',
      'lembretes_1o_pagamento', 'nao_contratou_30_dias', 'confirmacao_pagamento', 'pix_novo_automatico',
      'reativacao_perdidos', 'upsell_familiar', 'risco_cancelamento', 'fora_do_horario', 'aviso_cancelamento_cliente')
      and private.eva_flow_graph_errors(private.eva_flow_template_graph('f4300000-0000-4000-8000-000000000001', t.key), true) <> '[]'::jsonb), 0,
  'todos os modelos da F5b passam na validação completa do motor');
select ok((select bool_and(n->'config'->>'texto' ilike '%SAIR%')
    from public.eva_flow_templates t, jsonb_array_elements(t.graph->'nodes') n
    where t.graph->'meta'->>'inativo' = 'true' and n->>'type' = 'mensagem'),
  'F5b: toda mensagem ativa tem a opção SAIR');
select ok(not exists(select 1 from public.eva_flow_templates t, jsonb_array_elements(t.graph->'nodes') n
    where t.graph->'meta'->>'inativo' = 'true' and n->>'type' = 'mensagem'
      and (n->'config'->>'texto' ~* '(R\$|reais|[0-9]+,[0-9]{2})' or coalesce((n->'config'->>'exige_whatsapp_validado')::boolean, false) is not true)),
  'F5b: nenhum preço escrito nos textos e toda mensagem exige WhatsApp validado');
select ok(not exists(select 1 from public.eva_flow_templates t, jsonb_array_elements(t.graph->'nodes') n
    where t.graph->'meta'->>'inativo' = 'true' and n->>'type' = 'mensagem'
      and not coalesce(n->'config'->>'motivo' = any(array['carrinho', 'pos_degustacao', 'aviso_pagamento', 'troca_numero', 'boas_vindas', 'pix_novo', 'flow_crm']), false)),
  'F5b: toda mensagem usa um motivo da faixa transacional (F7)');
select ok(exists(select 1 from public.eva_flow_templates t where t.key = 'confirmacao_pagamento' and t.graph::text ilike '%pronto atendimento (PA)%' and t.graph::text ilike '%Recebemos seu pagamento%'),
  'F5b: confirmação de pagamento e boas-vindas numa mensagem só, explicando o pronto atendimento (PA)');
select ok(exists(select 1 from public.eva_flow_templates t, jsonb_array_elements(t.graph->'nodes') n
    where t.key = 'fora_do_horario' and n->>'type' = 'vendedor' and n->'config'->>'distribuicao' = 'eva_franquia_distribuir_lead'),
  'F5b: o nó vendedor aponta para a distribuição da EVA (eva_franquia_distribuir_lead)');
select is((select count(*)::integer from private.eva_flow_trigger_catalog() where event in ('lead.perfil.changed', 'crm.stage.deadline_exceeded',
    'billing.nonpayment.cancelled', 'billing.nonpayment.suspended', 'troca_numero', 'fora_horario', 'pix_vencido') and disponivel), 7,
  'F5b: o catálogo de gatilhos ganhou os 7 eventos novos, todos disponíveis');
select ok(pg_get_functiondef('private.eva_flow_enroll_company(uuid)'::regprocedure) ilike '%fora_horario%'
    and pg_get_functiondef('private.eva_flow_enroll_company(uuid)'::regprocedure) ilike '%pix_vencido%'
    and pg_get_functiondef('private.eva_flow_enroll_company(uuid)'::regprocedure) ilike '%eva_flow_trigger_filtro%'
    and pg_get_functiondef('private.eva_flow_enroll_company(uuid)'::regprocedure) ilike '%billing.nonpayment.cancelled%',
  'F5b: a matrícula lê os eventos novos e aplica os filtros do gatilho');
select ok(not exists(select 1 from public.eva_flow_templates t, jsonb_array_elements(t.graph->'nodes') n
    where t.graph->'meta'->>'inativo' = 'true' and n->>'type' = 'gatilho' and n->'config'->>'event' = 'manual' and t.key <> 'carrinho_erro_pagamento'),
  'F5b: só o modelo de erro de pagamento ainda usa o início manual (não há evento de erro de pagamento)');
select ok(exists(select 1 from public.eva_flow_templates t, jsonb_array_elements(t.graph->'nodes') n
    where t.key = 'aviso_cancelamento_cliente' and n->>'type' = 'gatilho' and n->'config'->>'event' = 'billing.nonpayment.cancelled'),
  'F5b: o aviso de cancelamento nasce do evento billing.nonpayment.cancelled da cobrança');
select is((select count(*)::integer from public.eva_flow_templates where key in ('troca_numero', 'boas_vindas_pos_compra')), 0,
  'F5b: sem modelo de troca de número (a F3 já avisa os dois números) e sem boas-vindas duplicada');
select ok(not exists(select 1 from public.eva_flow_templates t, jsonb_array_elements(t.graph->'nodes') n
    where t.key = 'fora_do_horario' and n->>'type' in ('mensagem', 'agente', 'intencao')),
  'F5b: fora do horário não responde na conversa (a resposta na hora é da venda fora do horário); só marca o lead para o vendedor');
select ok(pg_get_functiondef('private.eva_flow_enroll_company(uuid)'::regprocedure) ilike '%pixvenc:%'
    and pg_get_functiondef('private.eva_flow_enroll_company(uuid)'::regprocedure) ilike '%not in (''CANCELADO'',''CORTESIA'',''DEGUSTACAO'',''DEPENDENTE'')%'
    and pg_get_functiondef('private.eva_flow_enroll_company(uuid)'::regprocedure) ilike '%p2.status=''confirmed''%',
  'F5b: PIX vencido só no 1º pagamento (contrato sem parcela paga) e fora de cancelado, cortesia, degustação e dependente');
select ok(pg_get_functiondef('private.eva_flow_enroll_company(uuid)'::regprocedure) ilike '%''np:''||ev||'':''||coalesce(x.payload->>''contract_id''%',
  'F5b: um aviso por contrato e tipo de evento da cobrança (reentrega não duplica)');
select ok(private.eva_flow_reason_label('destination_whatsapp_not_validated') ilike '%não validado%',
  'F5b: o motivo do número sem WhatsApp validado aparece legível');
select ok(not exists(select 1 from public.eva_flow_templates where key in ('pos_degustacao', 'lembretes_1o_pagamento', 'nao_contratou_30_dias')
    and graph::text ilike '%mensalidade%'), 'F5b: cobrança de mensalidade fica fora (é da régua da F1)');

select ok(exists(select 1 from public.eva_flow_templates where key = 'venda_b2b_nr1'
    and para_que_serve ilike '%NR-1%' and graph::text ilike '%colaboradores%'
    and (graph->'nodes')::text not ilike '%familiar%'
    and exists(select 1 from jsonb_array_elements(graph->'nodes') n where n->>'type' = 'vendedor' and (n->'config'->>'sla_horas')::int = 2)),
  '13º modelo: Venda B2B NR-1, vendedor com prazo de 2 horas úteis e sem plano familiar');
select ok((select para_que_serve ilike '%empreendedor%' and para_que_serve ilike '%família%' from public.eva_flow_templates where key = 'venda_mei_sozinha'),
  'Venda MEI sozinha deixa claro o foco no empreendedor e na família');
select ok(exists(select 1 from public.eva_flow_templates where key = 'pre_cadastro_site'
    and (select array_agg(n->'config'->>'event' order by n->>'id') from jsonb_array_elements(graph->'nodes') n where n->>'type' = 'gatilho')
        = array['cadastro_portal_concluido', 'consulta_gratis_liberada']
    and exists(select 1 from jsonb_array_elements(graph->'nodes') n where n->>'type' = 'etapa_crm' and n->'config'->>'funnel_key' = 'QUALIFICADO')),
  'Pré-cadastro do site: gatilhos do cadastro e da consulta grátis, e move o lead para Qualificado');
select ok((select bool_and(n->'config'->>'texto' ilike '%SAIR%' and n->'config'->>'texto' !~* '(R\$|reais|preço)')
    from public.eva_flow_templates t, jsonb_array_elements(t.graph->'nodes') n
    where t.key = 'pre_cadastro_site' and n->>'type' = 'mensagem'),
  'Pré-cadastro do site: toda mensagem ativa tem a opção SAIR e nenhum preço');
select is(private.eva_flow_graph_errors(private.eva_flow_template_graph('f4300000-0000-4000-8000-000000000001', 'pre_cadastro_site'), true), '[]'::jsonb,
  'Pré-cadastro do site passa na validação completa do motor');
select set_config('t.uso', (select public.eva_flow_template_use('f4300000-0000-4000-8000-000000000001', 'recuperar_pagamento'))::text, false);
select is(current_setting('t.uso')::jsonb->>'status', 'RASCUNHO', 'usar o modelo cria RASCUNHO');
select is((select kind || '/' || status from public.eva_flows where id = (current_setting('t.uso')::jsonb->>'flowId')::uuid), 'CUSTOM/RASCUNHO',
  'o fluxo criado é CUSTOM e nunca nasce publicado');
select ok((select current_version_id is null and system_key is null from public.eva_flows where id = (current_setting('t.uso')::jsonb->>'flowId')::uuid),
  'sem versão publicada: o motor não executa');
select is((select version from public.eva_flow_versions where id = (current_setting('t.uso')::jsonb->>'versionId')::uuid), 1, 'com a versão 1');
select is((select jsonb_array_length(graph->'nodes') from public.eva_flow_versions where id = (current_setting('t.uso')::jsonb->>'versionId')::uuid), 12,
  'o rascunho traz o grafo do modelo');
select is((public.eva_flow_template_use('f4300000-0000-4000-8000-000000000001', 'recuperar_pagamento'))->>'name', 'Recuperar pagamento (2)',
  'usar de novo cria uma cópia numerada');
select throws_ok($$select public.eva_flow_template_use('f4300000-0000-4000-8000-000000000001', 'nao_existe')$$, 'P0002', 'flow_template_not_found', 'modelo inexistente');

-- Service role lê; tempo útil.
select pg_temp.as_service();
select lives_ok($$select public.eva_flow_live_counts((select id from t_venda))$$, 'service_role lê os contadores');
select pg_temp.as_user('f4200000-0000-4000-8000-000000000001');
create temp table t_tempo(ini timestamptz);
insert into t_tempo values (clock_timestamp());
select public.eva_flow_live_counts((select id from t_venda), 30);
select ok(clock_timestamp() - (select ini from t_tempo) < interval '1 second', 'os contadores respondem em menos de 1 segundo');

select * from finish();
rollback;
