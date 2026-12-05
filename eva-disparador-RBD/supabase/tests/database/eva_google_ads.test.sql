-- Google Ads na Eva (26/10/2026), migration 20261026340000.
--   flags nascem OFF; leitura gravada pelo worker; pedido -> confirmação da Diretoria -> aplicação;
--   limites (variação %, teto diário, motivo); anon/authenticated sem escrita direta.
-- Fixtures sintéticas, desfeitas no rollback.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

insert into auth.users(id, email) values
  ('9a000000-0000-4000-8000-000000000001', 'gads-admin@example.invalid'),
  ('9a000000-0000-4000-8000-000000000002', 'gads-operator@example.invalid')
on conflict (id) do nothing;
-- crm_can_manage_empresa exige perfil ativo (20261026195000).
insert into public.profiles(id, name, active) values
  ('9a000000-0000-4000-8000-000000000001', 'Google Ads admin', true),
  ('9a000000-0000-4000-8000-000000000002', 'Google Ads operador', true)
on conflict (id) do update set active = true;
set local session_replication_role = replica;
insert into public.crm_empresas(id, name, slug, active) values
  ('9a100000-0000-4000-8000-000000000001', 'Google Ads fixture', 'gads-fixture', true);
insert into public.crm_empresa_members(empresa_id, user_id, role, active) values
  ('9a100000-0000-4000-8000-000000000001', '9a000000-0000-4000-8000-000000000001', 'admin', true),
  ('9a100000-0000-4000-8000-000000000001', '9a000000-0000-4000-8000-000000000002', 'operator', true);
set local session_replication_role = origin;

create function pg_temp.gads_as(p_user uuid) returns void language sql as $$
  select set_config('request.jwt.claim.sub', p_user::text, true),
         set_config('request.jwt.claim.role', 'authenticated', true),
         set_config('request.jwt.claims', json_build_object('sub', p_user, 'role', 'authenticated')::text, true);
$$;

-- ── flags OFF por padrão ────────────────────────────────────────────────────────────────
select extensions.is(
  (select enabled from private.eva_feature_flag_defaults where flag_key = 'eva.google_ads_sync'), false,
  'leitura do Google Ads nasce desligada');
select extensions.is(
  (select enabled from private.eva_feature_flag_defaults where flag_key = 'eva.google_ads_controls'), false,
  'controles do Google Ads nascem desligados');

set local role authenticated;
select pg_temp.gads_as('9a000000-0000-4000-8000-000000000002');
select extensions.is(
  (public.eva_google_ads_overview('9a100000-0000-4000-8000-000000000001') ->> 'sync_enabled'), 'false',
  'o gestor enxerga a visão geral com a leitura desligada');
select extensions.throws_ok(
  $$select public.eva_google_ads_request_change('9a100000-0000-4000-8000-000000000001', '111', 'pause', null, 'teste de motivo')$$,
  'P0002', 'google_ads_campaign_unknown', 'sem leitura, não há campanha para pedir mudança');
reset role;
-- O worker roda como service_role (o JWT do gestor ficou na sessão).
select set_config('request.jwt.claims', '{"role":"service_role"}', true),
       set_config('request.jwt.claim.role', 'service_role', true);

-- ── liga as flags na fixture e grava uma leitura (worker, service_role) ──────────────────
insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled, config, updated_by, updated_at) values
  ('9a100000-0000-4000-8000-000000000001', 'eva.google_ads_sync', true,
   jsonb_build_object('customer_id', '1234567890'), null, now()),
  ('9a100000-0000-4000-8000-000000000001', 'eva.google_ads_controls', true, '{}'::jsonb, null, now());

select extensions.is(
  (select jsonb_array_length(public.eva_google_ads_sync_targets())), 1,
  'a empresa com leitura ligada e customer_id aparece nos alvos');

select public.eva_google_ads_ingest(
  '9a100000-0000-4000-8000-000000000001', '1234567890',
  jsonb_build_array(jsonb_build_object(
    'campaign_id', '111', 'spend_date', current_date, 'campaign_name', 'Telemedicina', 'campaign_status', 'ENABLED',
    'budget_micros', 100000000, 'currency', 'BRL', 'cost_micros', 25000000, 'impressions', 900, 'clicks', 40,
    'conversions', 3, 'conversions_value', 0)),
  jsonb_build_array(jsonb_build_object('gclid', 'Cj0KCQiA-abcdefgh', 'campaign_id', '111', 'click_date', current_date)));
select extensions.is(
  (select cost_micros from public.eva_google_ads_campaign_daily where campaign_id = '111'), 25000000::bigint,
  'a leitura diária fica gravada');

set local role authenticated;
select pg_temp.gads_as('9a000000-0000-4000-8000-000000000002');
select extensions.is(
  (public.eva_google_ads_campaigns('9a100000-0000-4000-8000-000000000001', current_date - 1, current_date) #>> '{rows,0,spend_cents}'), '2500',
  'as métricas mostram o gasto em centavos (cost_micros / 10000)');

-- ── limites e pedido ────────────────────────────────────────────────────────────────────
select extensions.throws_ok(
  $$select public.eva_google_ads_request_change('9a100000-0000-4000-8000-000000000001', '111', 'set_budget', 20000, 'subir muito')$$,
  '22023', 'google_ads_budget_change_too_large', 'dobrar o orçamento passa do limite de 30%');
select extensions.throws_ok(
  $$select public.eva_google_ads_request_change('9a100000-0000-4000-8000-000000000001', '111', 'pause', null, 'x')$$,
  '22023', 'google_ads_reason_required', 'o motivo é obrigatório');
select extensions.lives_ok(
  $$select public.eva_google_ads_request_change('9a100000-0000-4000-8000-000000000001', '111', 'set_budget', 12000, 'subir 20% no teste')$$,
  'variação dentro do limite vira pedido pendente');
select extensions.throws_ok(
  $$update public.eva_google_ads_change_requests set status = 'confirmed'$$,
  '42501', null, 'o gestor não escreve direto na tabela de pedidos');
select extensions.throws_ok(
  $$select public.eva_google_ads_decide_change((select id from public.eva_google_ads_change_requests limit 1), true, null)$$,
  '42501', 'google_ads_forbidden', 'só a Diretoria confirma');

select pg_temp.gads_as('9a000000-0000-4000-8000-000000000001');
select extensions.is(
  (public.eva_google_ads_decide_change((select id from public.eva_google_ads_change_requests limit 1), true, 'ok') ->> 'status'),
  'confirmed', 'a Diretoria confirma o pedido');
select extensions.throws_ok(
  $$select public.eva_google_ads_decide_change((select id from public.eva_google_ads_change_requests limit 1), false, null)$$,
  '22023', 'google_ads_request_not_pending', 'pedido decidido não decide de novo');
reset role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true),
       set_config('request.jwt.claim.role', 'service_role', true);

-- ── aplicação pelo worker ───────────────────────────────────────────────────────────────
select extensions.is(
  (public.eva_google_ads_change_claim('9a100000-0000-4000-8000-000000000001') ->> 'to_budget_micros'), '120000000',
  'o worker pega o pedido confirmado com o orçamento novo');
select public.eva_google_ads_change_finish((select id from public.eva_google_ads_change_requests limit 1), true, null);
select extensions.is(
  (select status from public.eva_google_ads_change_requests limit 1), 'applied',
  'o pedido aplicado fica registrado');
select extensions.is(
  public.eva_google_ads_change_claim('9a100000-0000-4000-8000-000000000001'), null,
  'sem pedido confirmado o worker não faz nada');

-- ── permissões ──────────────────────────────────────────────────────────────────────────
select extensions.is(
  has_function_privilege('anon', 'public.eva_google_ads_ingest(uuid,text,jsonb,jsonb)', 'execute'), false,
  'anon não grava leitura');
select extensions.is(
  has_function_privilege('authenticated', 'public.eva_google_ads_change_claim(uuid)', 'execute'), false,
  'usuário não aplica pedido: só o worker');
select extensions.is(
  has_table_privilege('authenticated', 'public.eva_google_ads_change_requests', 'insert'), false,
  'usuário não insere pedido direto');

select * from extensions.finish();
rollback;
