-- 20261118000000/000100 (trem de Públicos, frente A): públicos em árvore e o escolhedor de agente.
-- Fixtures sintéticas, desfeitas no rollback; nenhum provedor, mensagem, cobrança ou fila real.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

-- ── Superfície ───────────────────────────────────────────────────────────────────────────
select extensions.is(
  (select enabled from private.eva_feature_flag_defaults where flag_key = 'eva.agentes_publicos'),
  false, 'a flag eva.agentes_publicos nasce desligada');
select extensions.ok(
  (select c.relrowsecurity from pg_class c where c.oid = 'public.eva_publicos'::regclass),
  'eva_publicos tem RLS ligada');
select extensions.ok(
  has_table_privilege('authenticated', 'public.eva_publicos', 'select')
  and not has_table_privilege('authenticated', 'public.eva_publicos', 'insert')
  and not has_table_privilege('authenticated', 'public.eva_publicos', 'update')
  and not has_table_privilege('authenticated', 'public.eva_publicos', 'delete')
  and not has_table_privilege('anon', 'public.eva_publicos', 'select'),
  'o navegador só lê os públicos; escrita só pela RPC');
select extensions.ok(
  not has_function_privilege('authenticated', 'private.eva_agent_resolve(uuid,text,text,text)', 'execute')
  and has_function_privilege('service_role', 'private.eva_agent_resolve(uuid,text,text,text)', 'execute'),
  'o escolhedor interno é só do service_role');
select extensions.ok(
  has_function_privilege('authenticated', 'public.eva_agent_resolve_preview(uuid,text,text,text)', 'execute')
  and has_function_privilege('authenticated', 'public.eva_publicos_overview(uuid)', 'execute')
  and has_function_privilege('authenticated', 'public.eva_publicos_configure(uuid,text,jsonb,text,text)', 'execute')
  and has_function_privilege('authenticated', 'public.eva_agent_set_group(uuid,uuid,text)', 'execute')
  and not has_function_privilege('anon', 'public.eva_publicos_configure(uuid,text,jsonb,text,text)', 'execute')
  and not has_function_privilege('anon', 'public.eva_publicos_overview(uuid)', 'execute')
  and not has_function_privilege('anon', 'public.eva_agent_resolve_preview(uuid,text,text,text)', 'execute')
  and not has_function_privilege('anon', 'public.eva_agent_set_group(uuid,uuid,text)', 'execute'),
  'RPCs da tela só para quem está logado');
select extensions.has_column('public', 'agents', 'role_group', 'agents ganha role_group');
select extensions.has_column('public', 'blast_campaigns', 'lote_publico_id', 'blast_campaigns ganha lote_publico_id');
select extensions.ok(
  pg_get_functiondef('public.eva_agentes_unificados_overview(uuid)'::regprocedure) like '%metrics_7d%'
  and pg_get_functiondef('public.eva_agentes_unificados_overview(uuid)'::regprocedure) like '%publicos_flag%'
  and pg_get_functiondef('public.eva_agentes_unificados_overview(uuid)'::regprocedure) like '%eva_patient_principal_assert%',
  'a visão dos agentes ganha grupo, públicos e métricas e mantém a checagem da Diretoria');

-- ── Fixtures ─────────────────────────────────────────────────────────────────────────────
insert into auth.users(id, email) values
  ('d7000000-0000-4000-8000-0000000000c1', 'publicos-dono@example.invalid'),
  ('d7000000-0000-4000-8000-0000000000a2', 'publicos-vendedor-a@example.invalid'),
  ('d7000000-0000-4000-8000-0000000000b2', 'publicos-vendedor-b@example.invalid');
insert into public.profiles(id, name, active) values
  ('d7000000-0000-4000-8000-0000000000c1', 'Dono', true),
  ('d7000000-0000-4000-8000-0000000000a2', 'Vendedor A', true),
  ('d7000000-0000-4000-8000-0000000000b2', 'Vendedor B', true)
on conflict (id) do update set active = true;
insert into public.user_roles(user_id, role) values
  ('d7000000-0000-4000-8000-0000000000c1', 'c_level'::public.app_role),
  ('d7000000-0000-4000-8000-0000000000a2', 'seller'::public.app_role),
  ('d7000000-0000-4000-8000-0000000000b2', 'seller'::public.app_role);
delete from private.eva_c_level_owner;
insert into private.eva_c_level_owner(singleton, user_id, appointment_reason)
values (true, 'd7000000-0000-4000-8000-0000000000c1', 'Synthetic publicos owner');
insert into public.crm_empresas(id, name, slug, active) values
  ('d7100000-0000-4000-8000-00000000000a', 'Publicos A', 'publicos-a', true),
  ('d7100000-0000-4000-8000-00000000000b', 'Publicos B', 'publicos-b', true);
insert into public.crm_empresa_members(empresa_id, user_id, role, active) values
  ('d7100000-0000-4000-8000-00000000000a', 'd7000000-0000-4000-8000-0000000000a2', 'seller', true),
  ('d7100000-0000-4000-8000-00000000000b', 'd7000000-0000-4000-8000-0000000000b2', 'seller', true);
insert into public.crm_empresa_members (empresa_id, user_id, role) values
  ('d7100000-0000-4000-8000-00000000000a', 'd7000000-0000-4000-8000-0000000000c1', 'operator')
on conflict (empresa_id, user_id) do update set active = true;

insert into public.agents(id, user_id, empresa_id, name, type, status) values
  ('d7200000-0000-4000-8000-0000000000a1', 'd7000000-0000-4000-8000-0000000000c1',
   'd7100000-0000-4000-8000-00000000000a', 'Vendas MEI', 'prospecting', 'active'),
  ('d7200000-0000-4000-8000-0000000000a2', 'd7000000-0000-4000-8000-0000000000c1',
   'd7100000-0000-4000-8000-00000000000a', 'Vendas Motoboy', 'prospecting', 'active'),
  ('d7200000-0000-4000-8000-0000000000a3', 'd7000000-0000-4000-8000-0000000000c1',
   'd7100000-0000-4000-8000-00000000000a', 'Vendas Restaurantes', 'prospecting', 'active'),
  ('d7200000-0000-4000-8000-0000000000a4', 'd7000000-0000-4000-8000-0000000000c1',
   'd7100000-0000-4000-8000-00000000000a', 'Vendas B2B', 'prospecting', 'active'),
  ('d7200000-0000-4000-8000-0000000000a5', 'd7000000-0000-4000-8000-0000000000c1',
   'd7100000-0000-4000-8000-00000000000a', 'Vendas Beleza', 'prospecting', 'paused'),
  ('d7200000-0000-4000-8000-0000000000a6', 'd7000000-0000-4000-8000-0000000000c1',
   'd7100000-0000-4000-8000-00000000000a', 'Suporte', 'receptive', 'active'),
  ('d7200000-0000-4000-8000-0000000000b1', 'd7000000-0000-4000-8000-0000000000b2',
   'd7100000-0000-4000-8000-00000000000b', 'Vendas B', 'prospecting', 'active');

-- Árvore da empresa A: MEI (genérico) > Motoboy 5320-2/02 e Beleza 9602 (agente pausado);
-- Empresa (B2B); Restaurante 5611/5620 em qualquer porte.
insert into public.eva_publicos(id, empresa_id, nome, porte, cnae_prefixes, parent_id, agent_id, ordem) values
  ('d7300000-0000-4000-8000-000000000001', 'd7100000-0000-4000-8000-00000000000a', 'MEI', 'mei', '{}',
   null, 'd7200000-0000-4000-8000-0000000000a1', 1),
  ('d7300000-0000-4000-8000-000000000004', 'd7100000-0000-4000-8000-00000000000a', 'Empresa', 'empresa', '{}',
   null, 'd7200000-0000-4000-8000-0000000000a4', 2),
  ('d7300000-0000-4000-8000-000000000005', 'd7100000-0000-4000-8000-00000000000a', 'Restaurante', 'qualquer',
   '{5611,5620}', null, 'd7200000-0000-4000-8000-0000000000a3', 3);
insert into public.eva_publicos(id, empresa_id, nome, porte, cnae_prefixes, parent_id, agent_id, ordem) values
  ('d7300000-0000-4000-8000-000000000002', 'd7100000-0000-4000-8000-00000000000a', 'Motoboy', 'mei', '{5320202}',
   'd7300000-0000-4000-8000-000000000001', 'd7200000-0000-4000-8000-0000000000a2', 1),
  ('d7300000-0000-4000-8000-000000000003', 'd7100000-0000-4000-8000-00000000000a', 'Beleza', 'mei', '{9602}',
   'd7300000-0000-4000-8000-000000000001', 'd7200000-0000-4000-8000-0000000000a5', 2);

-- ── Escolhedor ───────────────────────────────────────────────────────────────────────────
select extensions.is(
  private.eva_agent_resolve('d7100000-0000-4000-8000-00000000000a', 'venda', 'mei', '')->>'source',
  'desligado', 'flag desligada: o escolhedor devolve desligado');
select extensions.ok(
  private.eva_agent_resolve('d7100000-0000-4000-8000-00000000000a', 'venda', 'mei', '')->'agent_id' = 'null'::jsonb,
  'flag desligada: sem agente (quem chama mantém o comportamento de hoje)');

insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled)
values ('d7100000-0000-4000-8000-00000000000a', 'eva.agentes_publicos', true);

select extensions.is(
  private.eva_agent_resolve('d7100000-0000-4000-8000-00000000000a', 'venda', 'mei', null)
    - 'agent_name' - 'herdado_de_nome',
  jsonb_build_object('agent_id', 'd7200000-0000-4000-8000-0000000000a1',
    'publico_id', 'd7300000-0000-4000-8000-000000000001', 'publico_nome', 'MEI',
    'source', 'publico', 'herdado_de', null),
  'MEI sem CNAE vai para o agente genérico de MEI');
select extensions.is(
  private.eva_agent_resolve('d7100000-0000-4000-8000-00000000000a', 'venda', 'mei', '5320-2/02')->>'agent_id',
  'd7200000-0000-4000-8000-0000000000a2', 'CNAE 5320202 vai para o especialista Motoboy');
select extensions.is(
  private.eva_agent_resolve('d7100000-0000-4000-8000-00000000000a', 'venda', 'mei', '5320202')->>'source',
  'publico', 'o especialista com agente próprio responde como público');

select extensions.is(
  private.eva_agent_resolve('d7100000-0000-4000-8000-00000000000a', 'venda', 'mei', '9602501')
    - 'agent_name' - 'herdado_de_nome',
  jsonb_build_object('agent_id', 'd7200000-0000-4000-8000-0000000000a1',
    'publico_id', 'd7300000-0000-4000-8000-000000000003', 'publico_nome', 'Beleza',
    'source', 'herdado', 'herdado_de', 'd7300000-0000-4000-8000-000000000001'),
  'especialista com agente pausado herda o agente do pai');

select extensions.is(
  private.eva_agent_resolve('d7100000-0000-4000-8000-00000000000a', 'venda', 'mei', '5611201')->>'agent_id',
  'd7200000-0000-4000-8000-0000000000a3', 'restaurante MEI vai para o agente de Restaurante');
select extensions.is(
  private.eva_agent_resolve('d7100000-0000-4000-8000-00000000000a', 'venda', 'empresa', '5611-2/01')->>'agent_id',
  'd7200000-0000-4000-8000-0000000000a3', 'restaurante empresa vai para o agente de Restaurante');
select extensions.is(
  private.eva_agent_resolve('d7100000-0000-4000-8000-00000000000a', 'venda', 'b2b', '4751201')->>'agent_id',
  'd7200000-0000-4000-8000-0000000000a4', 'empresa de outro CNAE fica no genérico de Empresa');

select extensions.is(
  private.eva_agent_resolve('d7100000-0000-4000-8000-00000000000a', 'suporte', 'mei', '')->>'source',
  'nenhum', 'sem público do papel e sem agente padrão: nenhum');
insert into private.eva_chip_router_settings(empresa_id, default_agent_id)
values ('d7100000-0000-4000-8000-00000000000a', 'd7200000-0000-4000-8000-0000000000a6')
on conflict (empresa_id) do update set default_agent_id = excluded.default_agent_id;
select extensions.is(
  private.eva_agent_resolve('d7100000-0000-4000-8000-00000000000a', 'suporte', 'mei', '')->>'agent_id',
  'd7200000-0000-4000-8000-0000000000a6', 'sem público do papel cai no agente padrão do roteador');
select extensions.is(
  private.eva_agent_resolve('d7100000-0000-4000-8000-00000000000a', 'suporte', 'mei', '')->>'source',
  'padrao', 'e diz que veio do padrão');
select extensions.is(
  private.eva_agent_resolve('d7100000-0000-4000-8000-00000000000a', 'cobranca', 'mei', '')->>'source',
  'nenhum', 'papel desconhecido não cai no agente padrão');

-- Público desligado não é escolhido.
update public.eva_publicos set ativo = false where id = 'd7300000-0000-4000-8000-000000000002';
select extensions.is(
  private.eva_agent_resolve('d7100000-0000-4000-8000-00000000000a', 'venda', 'mei', '5320202')->>'agent_id',
  'd7200000-0000-4000-8000-0000000000a1', 'especialista desligado: volta para o genérico');
update public.eva_publicos set ativo = true where id = 'd7300000-0000-4000-8000-000000000002';

-- ── Integridade da árvore ────────────────────────────────────────────────────────────────
select extensions.throws_ok(
  $$update public.eva_publicos set parent_id = 'd7300000-0000-4000-8000-000000000002'
     where id = 'd7300000-0000-4000-8000-000000000001'$$,
  '22023', 'publico_cycle', 'a árvore não aceita ciclo');
select extensions.throws_ok(
  $$insert into public.eva_publicos(empresa_id, nome, parent_id)
    values ('d7100000-0000-4000-8000-00000000000b', 'Filho estranho', 'd7300000-0000-4000-8000-000000000001')$$,
  '22023', 'publico_parent_empresa', 'o pai precisa ser da mesma empresa');
select extensions.throws_ok(
  $$insert into public.eva_publicos(empresa_id, nome, agent_id)
    values ('d7100000-0000-4000-8000-00000000000a', 'Agente estranho', 'd7200000-0000-4000-8000-0000000000b1')$$,
  '22023', 'publico_agent_empresa', 'o agente precisa ser da mesma empresa');
select extensions.throws_ok(
  $$insert into public.eva_publicos(empresa_id, nome, cnae_prefixes)
    values ('d7100000-0000-4000-8000-00000000000a', 'CNAE com ponto', '{5320.2}')$$,
  '23514', null, 'prefixo de CNAE só com dígitos');

-- ── Navegador: membro da empresa A ───────────────────────────────────────────────────────
select set_config('request.jwt.claim.sub', 'd7000000-0000-4000-8000-0000000000a2', true);
select set_config('request.jwt.claims', '{"sub":"d7000000-0000-4000-8000-0000000000a2","role":"authenticated"}', true);
set local role authenticated;
select extensions.is(
  jsonb_array_length(public.eva_publicos_overview('d7100000-0000-4000-8000-00000000000a')->'publicos'),
  5, 'quem é da empresa vê os públicos');
select extensions.is(
  (select p->>'resolved_agent_id' from jsonb_array_elements(
     public.eva_publicos_overview('d7100000-0000-4000-8000-00000000000a')->'publicos') p
    where p->>'id' = 'd7300000-0000-4000-8000-000000000003'),
  'd7200000-0000-4000-8000-0000000000a1', 'a visão mostra de quem o especialista herda');
select extensions.is(
  public.eva_publicos_overview('d7100000-0000-4000-8000-00000000000a')->'flag_enabled',
  'true'::jsonb, 'a visão traz a flag da empresa');
select extensions.is(
  public.eva_agent_resolve_preview('d7100000-0000-4000-8000-00000000000a', 'venda', 'mei', '5320202')->>'agent_id',
  'd7200000-0000-4000-8000-0000000000a2', 'a prévia usa o mesmo escolhedor');
select extensions.throws_ok(
  $$select public.eva_publicos_configure('d7100000-0000-4000-8000-00000000000a', 'upsert',
    '{"nome":"Novo"}'::jsonb, 'k-vendedor', 'teste')$$,
  '42501', null, 'vendedor não configura públicos');
select extensions.throws_ok(
  $$select public.eva_agent_set_group('d7100000-0000-4000-8000-00000000000a',
    'd7200000-0000-4000-8000-0000000000a1', 'suporte')$$,
  '42501', null, 'vendedor não muda o grupo do agente');
select extensions.throws_ok(
  $$insert into public.eva_publicos(empresa_id, nome) values ('d7100000-0000-4000-8000-00000000000a', 'Direto')$$,
  '42501', null, 'o navegador não grava direto na tabela');
reset role;

-- ── Outra empresa não lê nem configura ───────────────────────────────────────────────────
select set_config('request.jwt.claim.sub', 'd7000000-0000-4000-8000-0000000000b2', true);
select set_config('request.jwt.claims', '{"sub":"d7000000-0000-4000-8000-0000000000b2","role":"authenticated"}', true);
set local role authenticated;
select extensions.is(
  (select count(*)::integer from public.eva_publicos where empresa_id = 'd7100000-0000-4000-8000-00000000000a'),
  0, 'outra empresa não lê os públicos pela tabela');
select extensions.throws_ok(
  $$select public.eva_publicos_overview('d7100000-0000-4000-8000-00000000000a')$$,
  '42501', null, 'outra empresa não lê a visão');
select extensions.throws_ok(
  $$select public.eva_agent_resolve_preview('d7100000-0000-4000-8000-00000000000a', 'venda', 'mei', '')$$,
  '42501', null, 'outra empresa não usa a prévia');
select extensions.throws_ok(
  $$select public.eva_publicos_configure('d7100000-0000-4000-8000-00000000000a', 'disable',
    '{"id":"d7300000-0000-4000-8000-000000000001"}'::jsonb, 'k-outra', 'teste')$$,
  '42501', null, 'outra empresa não configura');
reset role;

-- ── Dono C-Level configura ───────────────────────────────────────────────────────────────
select set_config('request.jwt.claim.sub', 'd7000000-0000-4000-8000-0000000000c1', true);
select set_config('request.jwt.claims', '{"sub":"d7000000-0000-4000-8000-0000000000c1","role":"authenticated"}', true);
set local role authenticated;
select extensions.is(
  (select p->>'parent_id' from jsonb_array_elements(
     public.eva_publicos_configure('d7100000-0000-4000-8000-00000000000a', 'upsert',
       '{"nome":"Beleza 2","porte":"mei","cnae_prefixes":["9602-5/02"],"parent_id":"d7300000-0000-4000-8000-000000000001"}'::jsonb,
       'k-beleza-2', 'Especialista novo')->'publicos') p
    where p->>'nome' = 'Beleza 2'),
  'd7300000-0000-4000-8000-000000000001', 'o dono cria um especialista pela RPC');
select extensions.is(
  public.eva_publicos_configure('d7100000-0000-4000-8000-00000000000a', 'upsert',
    '{"nome":"Beleza 2","porte":"mei","cnae_prefixes":["9602-5/02"],"parent_id":"d7300000-0000-4000-8000-000000000001"}'::jsonb,
    'k-beleza-2', 'Especialista novo')->'publicos',
  public.eva_publicos_overview('d7100000-0000-4000-8000-00000000000a')->'publicos',
  'repetir a mesma chave não cria de novo');
select extensions.throws_ok(
  $$select public.eva_publicos_configure('d7100000-0000-4000-8000-00000000000a', 'upsert',
    '{"nome":"Outro"}'::jsonb, 'k-beleza-2', 'Especialista novo')$$,
  '22023', 'publico_idempotency_conflict', 'mesma chave com outro pedido é recusada');
select extensions.throws_ok(
  $$select public.eva_publicos_configure('d7100000-0000-4000-8000-00000000000a', 'upsert',
    '{"nome":"Sem motivo"}'::jsonb, 'k-sem-motivo', ' ')$$,
  '22023', 'publico_reason_required', 'configurar exige motivo');
select extensions.lives_ok(
  $$select public.eva_publicos_configure('d7100000-0000-4000-8000-00000000000a', 'delete',
    '{"id":"d7300000-0000-4000-8000-000000000001"}'::jsonb, 'k-apaga-mei', 'Teste de remoção')$$,
  'o dono remove um público');
select extensions.is(
  (select count(*)::integer from public.eva_publicos
    where empresa_id = 'd7100000-0000-4000-8000-00000000000a' and parent_id is null
      and nome in ('Motoboy', 'Beleza', 'Beleza 2')),
  3, 'os filhos do público removido sobem para o avô');
select extensions.is(
  public.eva_agent_set_group('d7100000-0000-4000-8000-00000000000a',
    'd7200000-0000-4000-8000-0000000000a6', 'pos_venda')->>'role_group',
  'pos_venda', 'o dono muda o grupo do agente');
select extensions.throws_ok(
  $$select public.eva_agent_set_group('d7100000-0000-4000-8000-00000000000a',
    'd7200000-0000-4000-8000-0000000000a6', 'cobranca')$$,
  '22023', 'agent_group_invalid', 'grupo fora da lista é recusado');
select extensions.throws_ok(
  $$select public.eva_agent_set_group('d7100000-0000-4000-8000-00000000000a',
    'd7200000-0000-4000-8000-0000000000b1', 'venda')$$,
  '22023', 'agent_not_found', 'agente de outra empresa não muda por aqui');
reset role;

select extensions.is(
  (select role_group from public.agents where id = 'd7200000-0000-4000-8000-0000000000a6'),
  'pos_venda', 'o grupo ficou gravado no agente');
select extensions.ok(
  exists (select 1 from pg_policy where polrelid = 'public.eva_publicos'::regclass
            and polname = 'eva_patient_auth_lock' and not polpermissive),
  'os públicos têm a trava independente da sessão do paciente');

select * from extensions.finish();
rollback;
