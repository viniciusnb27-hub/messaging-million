begin;
create extension if not exists pgtap with schema extensions;
select plan(23);

-- ── Semente: 1 empresa, 2 equipes, vendedores A (equipe 1) e B (equipe 2), supervisores 3 e 4 ──
insert into auth.users (id, instance_id, aud, role, email, encrypted_password, email_confirmed_at,
  raw_app_meta_data, raw_user_meta_data, created_at, updated_at)
select u, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated',
  'campo-' || right(u::text, 2) || '@example.test', 'not-used-in-tests', now(),
  '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb, now(), now()
from unnest(array[
  'e2000000-0000-4000-8000-000000000001', 'e2000000-0000-4000-8000-000000000002',
  'e2000000-0000-4000-8000-000000000003', 'e2000000-0000-4000-8000-000000000004']::uuid[]) u
on conflict (id) do nothing;
insert into public.profiles (id, name, email)
select u, 'Campo ' || right(u::text, 2), 'campo-' || right(u::text, 2) || '@example.test'
from unnest(array[
  'e2000000-0000-4000-8000-000000000001', 'e2000000-0000-4000-8000-000000000002',
  'e2000000-0000-4000-8000-000000000003', 'e2000000-0000-4000-8000-000000000004']::uuid[]) u
on conflict (id) do nothing;

insert into public.crm_empresas (id, name, slug)
values ('e2000000-0000-4000-8000-000000000010', 'Campo Teste', 'campo-teste');
insert into public.crm_empresa_members (empresa_id, user_id, role)
values ('e2000000-0000-4000-8000-000000000010', 'e2000000-0000-4000-8000-000000000001', 'seller'),
       ('e2000000-0000-4000-8000-000000000010', 'e2000000-0000-4000-8000-000000000002', 'seller'),
       ('e2000000-0000-4000-8000-000000000010', 'e2000000-0000-4000-8000-000000000003', 'seller');
insert into public.commercial_teams (id, empresa_id, name, supervisor_user_id) values
  ('e2000000-0000-4000-8000-000000000021', 'e2000000-0000-4000-8000-000000000010', 'Equipe 1',
   'e2000000-0000-4000-8000-000000000003'),
  ('e2000000-0000-4000-8000-000000000022', 'e2000000-0000-4000-8000-000000000010', 'Equipe 2',
   'e2000000-0000-4000-8000-000000000004');
insert into public.commercial_team_members (team_id, seller_user_id) values
  ('e2000000-0000-4000-8000-000000000021', 'e2000000-0000-4000-8000-000000000001'),
  ('e2000000-0000-4000-8000-000000000022', 'e2000000-0000-4000-8000-000000000002');
insert into public.eva_field_missions (id, empresa_id, team_id, city, state, starts_on, ends_on, goal_sales, status)
select m, 'e2000000-0000-4000-8000-000000000010', t, 'Curitiba', 'PR',
  (now() at time zone 'America/Sao_Paulo')::date - 1, (now() at time zone 'America/Sao_Paulo')::date + 5, 3, 'in_field'
from (values ('e2000000-0000-4000-8000-000000000031'::uuid, 'e2000000-0000-4000-8000-000000000021'::uuid),
             ('e2000000-0000-4000-8000-000000000032'::uuid, 'e2000000-0000-4000-8000-000000000022'::uuid)) v(m, t);
insert into public.eva_field_visits (id, empresa_id, mission_id, seller_user_id, address) values
  ('e2000000-0000-4000-8000-000000000041', 'e2000000-0000-4000-8000-000000000010',
   'e2000000-0000-4000-8000-000000000031', 'e2000000-0000-4000-8000-000000000001', 'Rua A, 1'),
  ('e2000000-0000-4000-8000-000000000042', 'e2000000-0000-4000-8000-000000000010',
   'e2000000-0000-4000-8000-000000000032', 'e2000000-0000-4000-8000-000000000002', 'Rua B, 2');

-- check-ins: um recente e um de 100 dias (fora da retenção)
insert into public.eva_field_checkins (empresa_id, mission_id, seller_user_id, at, lat, lng) values
  ('e2000000-0000-4000-8000-000000000010', 'e2000000-0000-4000-8000-000000000031',
   'e2000000-0000-4000-8000-000000000001', now(), -25.4, -49.2),
  ('e2000000-0000-4000-8000-000000000010', 'e2000000-0000-4000-8000-000000000031',
   'e2000000-0000-4000-8000-000000000001', now() - interval '100 days', -25.4, -49.2);

-- ── Estrutura ──
select has_column('private', 'eva_sales_seller_profiles', 'work_mode', 'work_mode existe');
select ok(
  exists (select 1 from pg_constraint where conrelid = 'public.seller_groups'::regclass
           and conname = 'seller_groups_kind_check' and pg_get_constraintdef(oid) ilike '%external%'),
  'seller_groups.kind aceita external');
select has_column('public', 'crm_leads', 'postal_code', 'crm_leads ganha CEP');
select ok(
  (select not enabled from private.eva_feature_flag_defaults where flag_key = 'eva.vender_campo'),
  'a flag eva.vender_campo nasce OFF');
select ok(
  private.eva_field_phone_key('+55 (41) 99988-7766') = private.eva_field_phone_key('4199887766')
  and private.eva_field_phone_key('123') is null,
  'chave de telefone ignora 55 e o 9º dígito');
select ok(
  (select relrowsecurity from pg_class where oid = 'public.eva_field_missions'::regclass)
  and (select relrowsecurity from pg_class where oid = 'public.eva_field_visits'::regclass)
  and (select relrowsecurity from pg_class where oid = 'public.eva_field_checkins'::regclass),
  'RLS ligada nas três tabelas');
select ok(
  not (select p.prosecdef from pg_proc p where p.oid = 'public.eva_field_mission_today(uuid)'::regprocedure)
  and not (select p.prosecdef from pg_proc p where p.oid = 'public.eva_field_checkin(uuid,uuid,double precision,double precision)'::regprocedure)
  and (select p.prosecdef from pg_proc p where p.oid = 'private.eva_field_claim_lead(uuid)'::regprocedure),
  'RPCs do vendedor são INVOKER; só o claim do inbound (privado) é DEFINER');

select ok(
  position('phoneMatchTtlHours' in pg_get_functiondef('private.eva_field_claim_lead(uuid)'::regprocedure)) > 0
  and position('72' in pg_get_functiondef('private.eva_field_claim_lead(uuid)'::regprocedure)) > 0
  and position('created_at >= now() - make_interval' in pg_get_functiondef('private.eva_field_claim_lead(uuid)'::regprocedure)) > 0,
  'casamento por telefone só com lead de campo dentro do TTL (padrão 72 h)');
select ok(
  position('work_mode = ''field''' in pg_get_functiondef('private.eva_field_claim_lead(uuid)'::regprocedure)) > 0
  and position('seller_not_in_field' in pg_get_functiondef('private.eva_field_claim_lead(uuid)'::regprocedure)) > 0
  and position('''in_field'', ''planned''' in pg_get_functiondef('private.eva_field_claim_lead(uuid)'::regprocedure)) > 0,
  'código do vendedor só vale com work_mode = field e missão ativa');

-- ── anon sem acesso ──
select ok(
  not has_function_privilege('anon', 'public.eva_field_mission_today(uuid)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.eva_field_seller_code()', 'EXECUTE')
  and not has_table_privilege('anon', 'public.eva_field_missions', 'SELECT')
  and not has_table_privilege('anon', 'public.eva_field_visits', 'SELECT'),
  'anon não executa RPC nem lê tabela do Campo');
select ok(
  not has_function_privilege('authenticated', 'private.eva_field_claim_lead(uuid)', 'EXECUTE')
  and not has_function_privilege('anon', 'private.eva_field_claim_lead(uuid)', 'EXECUTE')
  and exists (select 1 from pg_trigger where tgname = 'eva_field_claim_lead' and not tgisinternal)
  and exists (select 1 from pg_trigger where tgname = 'eva_field_keep_owner' and not tgisinternal),
  'o claim do inbound só roda por gatilho (ninguém chama direto)');

-- ── Flag OFF: nada aparece ──
set local role authenticated;
select set_config('request.jwt.claims',
  '{"sub":"e2000000-0000-4000-8000-000000000001","role":"authenticated"}', true);
select is(public.eva_field_mission_today('e2000000-0000-4000-8000-000000000010')->>'enabled', 'false',
  'flag OFF: missão de hoje volta enabled=false');
select is((select count(*)::integer from public.eva_field_missions), 0, 'flag OFF: vendedor não lê missões');
select is(public.eva_field_sales_today('e2000000-0000-4000-8000-000000000010')->>'enabled', 'false',
  'flag OFF: vendas de hoje volta enabled=false');
reset role;

-- ── Flag ON na empresa ──
insert into private.eva_feature_flag_overrides (empresa_id, flag_key, enabled)
values ('e2000000-0000-4000-8000-000000000010', 'eva.vender_campo', true);

set local role authenticated;
select set_config('request.jwt.claims',
  '{"sub":"e2000000-0000-4000-8000-000000000001","role":"authenticated"}', true);
select is((select count(*)::integer from public.eva_field_missions), 1,
  'vendedor A vê só a missão da própria equipe');
select is((select count(*)::integer from public.eva_field_visits), 1,
  'vendedor A vê só a própria visita');
select is(public.eva_field_mission_today('e2000000-0000-4000-8000-000000000010')#>>'{mission,missionId}',
  'e2000000-0000-4000-8000-000000000031', 'a missão de hoje é a da equipe de A');
select is(public.eva_field_visit_set_status('e2000000-0000-4000-8000-000000000010',
  'e2000000-0000-4000-8000-000000000041', 'done')->>'status', 'done', 'A atualiza a própria visita');
select throws_ok(
  $$ select public.eva_field_visit_set_status('e2000000-0000-4000-8000-000000000010',
       'e2000000-0000-4000-8000-000000000042', 'sold') $$,
  'P0002', 'field_visit_not_found', 'A não mexe na visita de B');
select throws_ok(
  $$ select public.eva_field_checkin('e2000000-0000-4000-8000-000000000010',
       'e2000000-0000-4000-8000-000000000032') $$,
  'P0002', 'field_mission_not_found', 'A não faz check-in em missão de outra equipe');
select ok(public.eva_field_seller_code() ~ '^[A-Z0-9]{6}$'
  and public.eva_field_seller_code() = public.eva_field_seller_code(),
  'código do vendedor: 6 caracteres e estável entre chamadas');

select is((select count(*)::integer from public.eva_field_checkins), 1,
  'retenção: vendedor não lê check-in com coordenadas de mais de 90 dias');

-- supervisor da equipe 1: vê as visitas da própria unidade, não as da equipe 2
select set_config('request.jwt.claims',
  '{"sub":"e2000000-0000-4000-8000-000000000003","role":"authenticated"}', true);
select is((select count(*)::integer from public.eva_field_visits), 1,
  'supervisor da equipe 1 vê só as visitas da equipe 1');
reset role;

select * from finish();
rollback;
