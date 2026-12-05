-- Trem 47 / F12: ferramentas do vendedor (respostas rápidas, agenda, ranking por meta, histórico)
-- com DUAS franquias sintéticas: nada vaza de uma para a outra. Tudo é revertido no fim (rollback).
begin;

create extension if not exists pgtap with schema extensions;
select plan(33);

-- 01 Diretoria · 02 dona/supervisora A · 03 dona/supervisora B · 04 vendedor A · 05 vendedor B · 06 vendedor A2
insert into auth.users (
  id, instance_id, aud, role, email, encrypted_password, email_confirmed_at,
  raw_app_meta_data, raw_user_meta_data, created_at, updated_at
)
select ('f4712000-0000-0000-0000-00000000000' || n)::uuid, '00000000-0000-0000-0000-000000000000',
  'authenticated', 'authenticated', 'f47-12-user-' || n || '@example.test', 'not-used', now(),
  '{"provider":"email"}', '{}'::jsonb, now(), now()
from generate_series(1, 6) n
on conflict (id) do nothing;

insert into public.profiles (id, name, email, active)
select ('f4712000-0000-0000-0000-00000000000' || n)::uuid,
  (array['Diretoria','Sup A','Sup B','Vend A','Vend B','Vend A2'])[n],
  'f47-12-user-' || n || '@example.test', true
from generate_series(1, 6) n
on conflict (id) do update set name = excluded.name, email = excluded.email, active = true;

insert into public.crm_empresas (id, name, slug, active)
values ('f4712000-0000-0000-0000-000000000010', 'F47-12 Ferramentas', 'f47-12-ferramentas', true)
on conflict (id) do update set active = true;

insert into public.crm_empresa_members (empresa_id, user_id, role, permissions, active)
select 'f4712000-0000-0000-0000-000000000010', ('f4712000-0000-0000-0000-00000000000' || n)::uuid,
  case when n = 1 then 'admin' else 'operator' end, '{}'::jsonb, true
from generate_series(1, 6) n
on conflict (empresa_id, user_id) do update set active = true;

insert into public.user_roles (user_id, role) values
  ('f4712000-0000-0000-0000-000000000001', 'c_level'),
  ('f4712000-0000-0000-0000-000000000002', 'franchise_manager'),
  ('f4712000-0000-0000-0000-000000000003', 'franchise_manager'),
  ('f4712000-0000-0000-0000-000000000004', 'seller'),
  ('f4712000-0000-0000-0000-000000000005', 'seller'),
  ('f4712000-0000-0000-0000-000000000006', 'seller')
on conflict do nothing;

insert into private.eva_c_level_owner(singleton, user_id, active, appointed_by, appointment_reason)
values (true, 'f4712000-0000-0000-0000-000000000001', true, 'f4712000-0000-0000-0000-000000000001', 'f47-12 pgTAP owner')
on conflict (singleton) do update set user_id = excluded.user_id, active = true,
  appointed_by = excluded.appointed_by, appointment_reason = excluded.appointment_reason,
  revoked_at = null, revoked_by = null, revocation_reason = null;

insert into public.pipelines(id, name, owner_id, position, empresa_id)
values ('f4712000-0000-0000-0000-000000000301', 'F47-12 pipeline', 'f4712000-0000-0000-0000-000000000001', 0,
  'f4712000-0000-0000-0000-000000000010');
insert into public.pipeline_stages(id, pipeline_id, name, position, color, empresa_id)
values ('f4712000-0000-0000-0000-000000000302', 'f4712000-0000-0000-0000-000000000301', 'Novo', 0, 'slate',
  'f4712000-0000-0000-0000-000000000010');
insert into public.pipeline_sellers(pipeline_id, seller_id, position, empresa_id)
select 'f4712000-0000-0000-0000-000000000301', ('f4712000-0000-0000-0000-00000000000' || n)::uuid, n,
  'f4712000-0000-0000-0000-000000000010'
from unnest(array[4, 5, 6]) n;

-- Duas franquias criadas pela Diretoria, cada uma com seus vendedores.
select set_config('request.jwt.claims', '{"sub":"f4712000-0000-0000-0000-000000000001","role":"authenticated"}', true);
set local role authenticated;
select set_config('f4712.a', (public.eva_revenda_create('f4712000-0000-0000-0000-000000000010', 'Franquia A', 'F4712-A',
  'f4712000-0000-0000-0000-000000000002', 'f47-12 franquia A', 'f4712-create-a-01')->>'businessUnitId'), true);
select set_config('f4712.b', (public.eva_revenda_create('f4712000-0000-0000-0000-000000000010', 'Franquia B', 'F4712-B',
  'f4712000-0000-0000-0000-000000000003', 'f47-12 franquia B', 'f4712-create-b-01')->>'businessUnitId'), true);
select public.eva_revenda_team_member_set('f4712000-0000-0000-0000-000000000010', current_setting('f4712.a')::uuid,
  'f4712000-0000-0000-0000-000000000004', true, 'CLT', 'vendedor A entra', 'f4712-team-a-04');
select public.eva_revenda_team_member_set('f4712000-0000-0000-0000-000000000010', current_setting('f4712.a')::uuid,
  'f4712000-0000-0000-0000-000000000006', true, 'MEI', 'vendedor A2 entra', 'f4712-team-a-06');
select public.eva_revenda_team_member_set('f4712000-0000-0000-0000-000000000010', current_setting('f4712.b')::uuid,
  'f4712000-0000-0000-0000-000000000005', true, 'MEI', 'vendedor B entra', 'f4712-team-b-05');
reset role;

select set_config('f4712.ta', (select source_commercial_team_id::text from private.eva_business_units
  where id = current_setting('f4712.a')::uuid), true);
select set_config('f4712.tb', (select source_commercial_team_id::text from private.eva_business_units
  where id = current_setting('f4712.b')::uuid), true);

-- Um lead em cada franquia (na fila da equipe), já com o vendedor dela, e uma ação de cada tipo no histórico.
select set_config('f4712.qa', (select q.id::text from public.crm_lead_intake_queues q
  where q.commercial_team_id = current_setting('f4712.ta')::uuid and q.active limit 1), true);
select set_config('f4712.qb', (select q.id::text from public.crm_lead_intake_queues q
  where q.commercial_team_id = current_setting('f4712.tb')::uuid and q.active limit 1), true);
select set_config('request.jwt.claims', '{}', true);
insert into public.crm_leads(id, empresa_id, pipeline_id, stage_id, contact_name, lifecycle_status, assigned_seller_id,
  claimed_from_queue_id, claimed_at)
values
  ('f4712000-0000-0000-0000-000000000401', 'f4712000-0000-0000-0000-000000000010', 'f4712000-0000-0000-0000-000000000301',
   'f4712000-0000-0000-0000-000000000302', 'Lead A', 'active', 'f4712000-0000-0000-0000-000000000004',
   current_setting('f4712.qa')::uuid, now()),
  ('f4712000-0000-0000-0000-000000000402', 'f4712000-0000-0000-0000-000000000010', 'f4712000-0000-0000-0000-000000000301',
   'f4712000-0000-0000-0000-000000000302', 'Lead B', 'active', 'f4712000-0000-0000-0000-000000000005',
   current_setting('f4712.qb')::uuid, now());
insert into public.crm_lead_audit_events(empresa_id, lead_id, actor_user_id, source, action) values
  ('f4712000-0000-0000-0000-000000000010', 'f4712000-0000-0000-0000-000000000401',
   'f4712000-0000-0000-0000-000000000004', 'crm', 'stage_changed'),
  ('f4712000-0000-0000-0000-000000000010', 'f4712000-0000-0000-0000-000000000402', null, 'eva', 'stage_changed');

-- ── 1. Flags nascem desligadas, funções fechadas para anon ─────────────────────────────────
select is(
  (select array_agg(flag_key::text || ':' || enabled::text order by flag_key) from private.eva_feature_flag_defaults
    where flag_key in ('eva.vendedor_respostas_rapidas', 'eva.vendedor_agenda', 'eva.equipe_ranking_meta',
      'eva.diretoria_historico_acoes')),
  array['eva.diretoria_historico_acoes:false', 'eva.equipe_ranking_meta:false',
    'eva.vendedor_agenda:false', 'eva.vendedor_respostas_rapidas:false'],
  'as quatro flags novas nascem desligadas');
select ok(not has_function_privilege('anon', 'public.eva_team_ranking(uuid,uuid,date)', 'execute'),
  'anon não lê o ranking');
select ok(not has_function_privilege('anon', 'public.eva_lead_action_history(uuid,uuid,integer,timestamptz)', 'execute'),
  'anon não lê o histórico');
select ok(not has_table_privilege('authenticated', 'private.eva_seller_agenda', 'select'),
  'a agenda não é lida direto');
select ok(not has_table_privilege('authenticated', 'private.eva_seller_quick_replies', 'select'),
  'as respostas rápidas não são lidas direto');

-- Com tudo desligado, as leituras não mostram nada.
select set_config('request.jwt.claims', '{"sub":"f4712000-0000-0000-0000-000000000004","role":"authenticated"}', true);
set local role authenticated;
select is(public.eva_team_ranking('f4712000-0000-0000-0000-000000000010')->>'enabled', 'false', 'ranking desligado');
select is(public.eva_seller_agenda_list('f4712000-0000-0000-0000-000000000010')->>'enabled', 'false', 'agenda desligada');
select is(public.eva_seller_quick_reply_list('f4712000-0000-0000-0000-000000000010')->>'enabled', 'false',
  'respostas rápidas desligadas');
select throws_ok($$select public.eva_seller_agenda_add('f4712000-0000-0000-0000-000000000010',
    'f4712000-0000-0000-0000-000000000401', now() + interval '1 day')$$, '42501', 'agenda_desligada',
  'escrever na agenda com a flag desligada recusa');
reset role;

insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled)
select 'f4712000-0000-0000-0000-000000000010', k, true
from unnest(array['eva.vendedor_respostas_rapidas', 'eva.vendedor_agenda', 'eva.equipe_ranking_meta',
  'eva.diretoria_historico_acoes']) k;

-- ── 2. Respostas rápidas: o supervisor edita só a própria equipe ───────────────────────────
select set_config('request.jwt.claims', '{"sub":"f4712000-0000-0000-0000-000000000002","role":"authenticated"}', true);
set local role authenticated;
select lives_ok(format($$select public.eva_seller_quick_reply_save('f4712000-0000-0000-0000-000000000010', null, %L,
    'Boas-vindas A', 'Olá! Sou da equipe A.', true)$$, current_setting('f4712.ta')),
  'a supervisora A cria um modelo da equipe A');
select throws_ok(format($$select public.eva_seller_quick_reply_save('f4712000-0000-0000-0000-000000000010', null, %L,
    'Invasão', 'Texto na equipe B', true)$$, current_setting('f4712.tb')),
  '42501', 'resposta_rapida_sem_permissao', 'a supervisora A não escreve na equipe B');
select throws_ok($$select public.eva_seller_quick_reply_save('f4712000-0000-0000-0000-000000000010', null, null,
    'Para todos', 'Texto da empresa toda', true)$$,
  '42501', 'resposta_rapida_sem_permissao', 'só a Diretoria escreve o modelo da empresa toda');
reset role;

select set_config('request.jwt.claims', '{"sub":"f4712000-0000-0000-0000-000000000003","role":"authenticated"}', true);
set local role authenticated;
select lives_ok(format($$select public.eva_seller_quick_reply_save('f4712000-0000-0000-0000-000000000010', null, %L,
    'Boas-vindas B', 'Olá! Sou da equipe B.', true)$$, current_setting('f4712.tb')),
  'a supervisora B cria um modelo da equipe B');
reset role;

select set_config('request.jwt.claims', '{"sub":"f4712000-0000-0000-0000-000000000001","role":"authenticated"}', true);
set local role authenticated;
select lives_ok($$select public.eva_seller_quick_reply_save('f4712000-0000-0000-0000-000000000010', null, null,
    'Para todos', 'Texto da empresa toda', true)$$, 'a Diretoria cria o modelo da empresa toda');
select is(jsonb_array_length(public.eva_seller_quick_reply_list('f4712000-0000-0000-0000-000000000010')->'items'), 3,
  'a Diretoria vê os três modelos');
reset role;
select set_config('f4712.qr_all', (select id::text from private.eva_seller_quick_replies where team_id is null limit 1), true);

select set_config('request.jwt.claims', '{"sub":"f4712000-0000-0000-0000-000000000002","role":"authenticated"}', true);
set local role authenticated;
select throws_ok(format($$select public.eva_seller_quick_reply_save('f4712000-0000-0000-0000-000000000010', %L, %L,
    'Para todos', 'Texto alterado', false)$$, current_setting('f4712.qr_all'), current_setting('f4712.ta')),
  '42501', 'resposta_rapida_sem_permissao', 'a supervisora não edita nem move o modelo da Diretoria');
reset role;

select set_config('request.jwt.claims', '{"sub":"f4712000-0000-0000-0000-000000000004","role":"authenticated"}', true);
set local role authenticated;
select is((select array_agg(i->>'title' order by i->>'title') from jsonb_array_elements(
    public.eva_seller_quick_reply_list('f4712000-0000-0000-0000-000000000010')->'items') i),
  array['Boas-vindas A', 'Para todos'], 'o vendedor A vê o da equipe A e o da empresa, nunca o da B');
select is(public.eva_seller_quick_reply_list('f4712000-0000-0000-0000-000000000010')->>'canEdit', 'false',
  'o vendedor não edita');
select throws_ok(format($$select public.eva_seller_quick_reply_save('f4712000-0000-0000-0000-000000000010', null, %L,
    'Do vendedor', 'Texto', true)$$, current_setting('f4712.ta')),
  '42501', 'resposta_rapida_sem_permissao', 'o vendedor não cria modelo');
reset role;

-- ── 3. Agenda: só a carteira de cada um ────────────────────────────────────────────────────
select set_config('request.jwt.claims', '{"sub":"f4712000-0000-0000-0000-000000000004","role":"authenticated"}', true);
set local role authenticated;
select set_config('f4712.ag', public.eva_seller_agenda_add('f4712000-0000-0000-0000-000000000010',
  'f4712000-0000-0000-0000-000000000401', now() + interval '10 minutes', 15, 'ligar')->>'id', true);
select ok(current_setting('f4712.ag') is not null, 'o vendedor A marca um retorno do próprio lead');
select throws_ok($$select public.eva_seller_agenda_add('f4712000-0000-0000-0000-000000000010',
    'f4712000-0000-0000-0000-000000000402', now() + interval '1 day')$$,
  '42501', 'agenda_lead_fora_da_carteira', 'não marca retorno de lead de outra franquia');
select throws_ok($$select public.eva_seller_agenda_add('f4712000-0000-0000-0000-000000000010',
    'f4712000-0000-0000-0000-000000000401', now() - interval '2 days')$$,
  '22023', 'agenda_dados_invalidos', 'não marca retorno no passado');
select is(public.eva_seller_agenda_list('f4712000-0000-0000-0000-000000000010')->>'reminderDueCount', '1',
  'o lembrete já está na hora (aviso 15 min antes de um retorno em 10 min)');
reset role;

select set_config('request.jwt.claims', '{"sub":"f4712000-0000-0000-0000-000000000005","role":"authenticated"}', true);
set local role authenticated;
select is(jsonb_array_length(public.eva_seller_agenda_list('f4712000-0000-0000-0000-000000000010')->'items'), 0,
  'o vendedor B não vê a agenda do A');
select throws_ok(format($$select public.eva_seller_agenda_close('f4712000-0000-0000-0000-000000000010', %L, 'done')$$,
    current_setting('f4712.ag')), '22023', 'agenda_item_nao_encontrado', 'o vendedor B não fecha item do A');
reset role;

select set_config('request.jwt.claims', '{"sub":"f4712000-0000-0000-0000-000000000004","role":"authenticated"}', true);
set local role authenticated;
select lives_ok(format($$select public.eva_seller_agenda_close('f4712000-0000-0000-0000-000000000010', %L, 'done')$$,
    current_setting('f4712.ag')), 'o vendedor A conclui o próprio retorno');
select is(jsonb_array_length(public.eva_seller_agenda_list('f4712000-0000-0000-0000-000000000010')->'items'), 0,
  'o retorno concluído sai da lista aberta');

-- ── 4. Ranking: só a própria franquia, meta padrão R$ 5.000 ────────────────────────────────
select is(public.eva_team_ranking('f4712000-0000-0000-0000-000000000010')->>'defaultGoalCents', '500000',
  'a meta padrão é R$ 5.000');
select is((select array_agg(i->>'name' order by i->>'name') from jsonb_array_elements(
    public.eva_team_ranking('f4712000-0000-0000-0000-000000000010')->'items') i),
  array['Vend A', 'Vend A2'], 'o vendedor A vê só o ranking da franquia A');
select throws_ok(format($$select public.eva_team_ranking('f4712000-0000-0000-0000-000000000010', %L)$$,
    current_setting('f4712.tb')), '42501', 'ranking_sem_acesso', 'o vendedor A não pede o ranking da franquia B');
reset role;

-- Lead C: era da franquia A, o vendedor A2 saiu da equipe (vínculo inativo).
select set_config('request.jwt.claims', '{}', true);
insert into public.crm_leads(id, empresa_id, pipeline_id, stage_id, contact_name, lifecycle_status, assigned_seller_id,
  claimed_from_queue_id, claimed_at)
values ('f4712000-0000-0000-0000-000000000403', 'f4712000-0000-0000-0000-000000000010', 'f4712000-0000-0000-0000-000000000301',
  'f4712000-0000-0000-0000-000000000302', 'Lead C', 'active', 'f4712000-0000-0000-0000-000000000006',
  current_setting('f4712.qa')::uuid, now());
insert into public.crm_lead_audit_events(empresa_id, lead_id, actor_user_id, source, action)
values ('f4712000-0000-0000-0000-000000000010', 'f4712000-0000-0000-0000-000000000403',
  'f4712000-0000-0000-0000-000000000006', 'crm', 'stage_changed');
update public.commercial_team_members set active = false
 where team_id = current_setting('f4712.ta')::uuid and seller_user_id = 'f4712000-0000-0000-0000-000000000006';

-- ── 5. Histórico: supervisor só da equipe dela; vendedor não vê ────────────────────────────
select set_config('request.jwt.claims', '{"sub":"f4712000-0000-0000-0000-000000000002","role":"authenticated"}', true);
set local role authenticated;
select is((select array_agg(distinct i->>'contactName') from jsonb_array_elements(
    public.eva_lead_action_history('f4712000-0000-0000-0000-000000000010')->'items') i),
  array['Lead A'], 'a supervisora A vê só as ações da equipe A e de quem tem vínculo ativo (Lead C some)');
reset role;

select set_config('request.jwt.claims', '{"sub":"f4712000-0000-0000-0000-000000000001","role":"authenticated"}', true);
set local role authenticated;
select is((select count(*)::integer from jsonb_array_elements(public.eva_lead_action_history('f4712000-0000-0000-0000-000000000010')->'items') i where i->>'action' = 'stage_changed'), 3,
  'a Diretoria vê as ações das duas franquias, inclusive as da Eva');

reset role;

select set_config('request.jwt.claims', '{"sub":"f4712000-0000-0000-0000-000000000004","role":"authenticated"}', true);
set local role authenticated;
select throws_ok($$select public.eva_lead_action_history('f4712000-0000-0000-0000-000000000010')$$,
  '42501', 'historico_sem_acesso', 'o vendedor não lê o histórico da equipe');
reset role;

select * from finish();
rollback;
