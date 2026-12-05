-- MobiPedidos x Google Business: flag desligada, isolamento por loja/tenant, token no Vault,
-- OAuth state de uso único, sincronização (horário e feriado), avaliações e respostas.
-- Dados sintéticos, desfeitos no fim. Nunca rodar em projeto remoto.
begin;
create extension if not exists pgtap with schema extensions;
set local search_path = extensions, public;
select plan(45);

create or replace function pg_temp.as_user(p_user uuid) returns void
language sql as $$
  -- role service_role no claim: as funções de serviço passam; o sub define o usuário da loja.
  -- A recusa do papel authenticated é testada com set local role no fim.
  select set_config('request.jwt.claims',
    case when p_user is null then '' else jsonb_build_object('sub', p_user, 'role', 'service_role')::text end,
    true);
$$;

insert into pedidos.tenants (id, name, slug) values
  ('d0000000-0000-4000-8000-000000000001', 'Google A', 'google-a'),
  ('d0000000-0000-4000-8000-000000000002', 'Google B', 'google-b');
insert into pedidos.restaurants (id, tenant_id, name, slug) values
  ('d1000000-0000-4000-8000-000000000001', 'd0000000-0000-4000-8000-000000000001', 'Loja A', 'loja-google-a'),
  ('d1000000-0000-4000-8000-000000000002', 'd0000000-0000-4000-8000-000000000002', 'Loja B', 'loja-google-b');
insert into pedidos.memberships (tenant_id, restaurant_id, user_id, role) values
  ('d0000000-0000-4000-8000-000000000001', 'd1000000-0000-4000-8000-000000000001', 'd2000000-0000-4000-8000-000000000001', 'merchant_owner'),
  ('d0000000-0000-4000-8000-000000000002', 'd1000000-0000-4000-8000-000000000002', 'd2000000-0000-4000-8000-000000000002', 'merchant_owner'),
  ('d0000000-0000-4000-8000-000000000001', 'd1000000-0000-4000-8000-000000000001', 'd2000000-0000-4000-8000-000000000003', 'viewer');
insert into pedidos.business_hours (restaurant_id, day_of_week, opens_at, closes_at, is_closed) values
  ('d1000000-0000-4000-8000-000000000001', 1, '11:00', '23:00', false),
  ('d1000000-0000-4000-8000-000000000001', 0, null, null, true);

-- Flag nasce desligada e barra as ações (1-5).
select is((select enabled from pedidos_private.runtime_flags where key = 'mobipedidos.google_business'), false,
  'flag mobipedidos.google_business nasce desligada');
select pg_temp.as_user('d2000000-0000-4000-8000-000000000001');
select is(pedidos.mobipedidos_google_overview('d1000000-0000-4000-8000-000000000001') ->> 'flag_enabled', 'false',
  'overview informa flag desligada');
select throws_ok(
  $$select pedidos.mobipedidos_google_connect_begin('d1000000-0000-4000-8000-000000000001', repeat('a', 64))$$,
  'P0001', 'MP-GOOGLE-503-DISABLED', 'conectar recusa com a flag desligada');
select throws_ok(
  $$select pedidos.mobipedidos_google_update_settings('d1000000-0000-4000-8000-000000000001', '{"enabled": true}')$$,
  'P0001', 'MP-GOOGLE-503-DISABLED', 'ligar a loja recusa com a flag desligada');
select throws_ok(
  $$select pedidos.mobipedidos_google_sync_targets()$$,
  'P0001', 'MP-GOOGLE-503-DISABLED', 'sincronização recusa com a flag desligada');

update pedidos_private.runtime_flags set enabled = true where key = 'mobipedidos.google_business';

-- Isolamento por papel, loja e tenant (6-8).
select pg_temp.as_user('d2000000-0000-4000-8000-000000000003');
select throws_ok(
  $$select pedidos.mobipedidos_google_overview('d1000000-0000-4000-8000-000000000001')$$,
  'P0001', 'MP-GOOGLE-403-FORBIDDEN', 'papel viewer não acessa');
select pg_temp.as_user('d2000000-0000-4000-8000-000000000002');
select throws_ok(
  $$select pedidos.mobipedidos_google_overview('d1000000-0000-4000-8000-000000000001')$$,
  'P0001', 'MP-GOOGLE-403-FORBIDDEN', 'lojista de outro tenant não acessa');
select throws_ok(
  $$select pedidos.mobipedidos_google_list_reviews('d1000000-0000-4000-8000-000000000001')$$,
  'P0001', 'MP-GOOGLE-403-FORBIDDEN', 'lojista de outro tenant não lê avaliações');

-- Configuração (9-11).
select pg_temp.as_user('d2000000-0000-4000-8000-000000000001');
select is(
  pedidos.mobipedidos_google_update_settings('d1000000-0000-4000-8000-000000000001',
    '{"phone": "+5511999998888", "google_account_name": "accounts/111", "google_location_name": "locations/222"}')
    -> 'connection' ->> 'phone', '+5511999998888', 'telefone e local do Google gravados');
select throws_ok(
  $$select pedidos.mobipedidos_google_update_settings('d1000000-0000-4000-8000-000000000001', '{"phone": "abc"}')$$,
  'P0001', 'MP-GOOGLE-400-PAYLOAD', 'telefone inválido é recusado');
select throws_ok(
  $$select pedidos.mobipedidos_google_update_settings('d1000000-0000-4000-8000-000000000001', '{"token": "x"}')$$,
  'P0001', 'MP-GOOGLE-400-PAYLOAD', 'chave desconhecida é recusada');

-- OAuth: state de uso único (12-17).
select lives_ok(
  $$select pedidos.mobipedidos_google_connect_begin('d1000000-0000-4000-8000-000000000001', repeat('a', 64))$$,
  'conectar grava o state');
select is((select count(*)::integer from pedidos_private.google_business_oauth_states where state_hash = repeat('a', 64)), 1,
  'só o hash do state fica guardado');
select throws_ok(
  $$select pedidos.mobipedidos_google_connect_begin('d1000000-0000-4000-8000-000000000001', 'curto')$$,
  'P0001', 'MP-GOOGLE-400-PAYLOAD', 'state fora do formato é recusado');
select throws_ok($$select pedidos.mobipedidos_google_oauth_consume(repeat('a', 64), 'd2000000-0000-4000-8000-000000000002')$$,
  'P0001', 'MP-GOOGLE-400-STATE', 'state iniciado por A não vale para o usuário B (link repassado)');
select is(pedidos.mobipedidos_google_oauth_consume(repeat('a', 64), 'd2000000-0000-4000-8000-000000000001') ->> 'restaurant_id',
  'd1000000-0000-4000-8000-000000000001', 'callback resolve a loja pelo state, só para quem iniciou');
select throws_ok($$select pedidos.mobipedidos_google_oauth_consume(repeat('a', 64), 'd2000000-0000-4000-8000-000000000001')$$,
  'P0001', 'MP-GOOGLE-400-STATE', 'state não vale duas vezes');
select throws_ok($$select pedidos.mobipedidos_google_oauth_consume(repeat('b', 64), 'd2000000-0000-4000-8000-000000000001')$$,
  'P0001', 'MP-GOOGLE-400-STATE', 'state desconhecido é recusado');

-- Token no Vault, nunca em tabela (18-21).
select pedidos.mobipedidos_google_store_connection('d1000000-0000-4000-8000-000000000001',
  'refresh-token-secreto-123', 'accounts/111', 'locations/222');
select is((select status from pedidos.google_business_connections where restaurant_id = 'd1000000-0000-4000-8000-000000000001'),
  'connected', 'conexão fica conectada');
select is(pedidos.mobipedidos_google_get_refresh_token('d1000000-0000-4000-8000-000000000001'),
  'refresh-token-secreto-123', 'serviço lê o token do Vault');
select is((select count(*)::integer from pedidos.google_business_connections c
  where to_jsonb(c)::text like '%refresh-token-secreto-123%'), 0, 'token não aparece na tabela da conexão');
select is((select count(*)::integer from vault.secrets where name like 'mp:d1000000-0000-4000-8000-000000000001:google_business:%'),
  1, 'token guardado no Vault');

-- Sincronização: horário e feriado (22-25).
select pedidos.mobipedidos_google_update_settings('d1000000-0000-4000-8000-000000000001', '{"enabled": true}');
select pedidos.mobipedidos_google_set_special_day('d1000000-0000-4000-8000-000000000001',
  current_date + 5, true, null, null, 'Feriado');
select is(jsonb_array_length(pedidos.mobipedidos_google_sync_targets() -> 0 -> 'hours'), 2, 'horário semanal vai no alvo');
select is(pedidos.mobipedidos_google_sync_targets() -> 0 -> 'special_days' -> 0 ->> 'closed', 'true',
  'feriado fechado vai no alvo');
select throws_ok(
  $$select pedidos.mobipedidos_google_set_special_day('d1000000-0000-4000-8000-000000000001', current_date + 6, false, '20:00', '10:00', null)$$,
  'P0001', 'MP-GOOGLE-400-PAYLOAD', 'horário invertido é recusado');
select is(jsonb_array_length(pedidos.mobipedidos_google_delete_special_day(
  'd1000000-0000-4000-8000-000000000001', current_date + 5) -> 'special_days'), 0, 'dia especial removido');

-- Avaliações e respostas (26-34).
select is(pedidos.mobipedidos_google_upsert_reviews('d1000000-0000-4000-8000-000000000001',
  '[{"external_review_id":"r1","rating":5,"reviewer_name":"Ana","comment":"Ótimo","reviewed_at":"2026-11-01T12:00:00Z"},
    {"external_review_id":"r2","rating":2,"reviewer_name":"Bia","comment":"Demorou","reviewed_at":"2026-11-02T12:00:00Z","reply_text":"Obrigado","replied_at":"2026-11-03T12:00:00Z"}]'),
  2, 'avaliações gravadas');
select pedidos.mobipedidos_google_upsert_reviews('d1000000-0000-4000-8000-000000000001',
  '[{"external_review_id":"r1","rating":5,"comment":"Ótimo","reviewed_at":"2026-11-01T12:00:00Z"}]');
select is((select count(*)::integer from pedidos.store_reviews where restaurant_id = 'd1000000-0000-4000-8000-000000000001'), 2,
  'repetir a leitura não duplica');
select is(jsonb_array_length(pedidos.mobipedidos_google_list_reviews('d1000000-0000-4000-8000-000000000001', 'unanswered')), 1,
  'só r1 está sem resposta');
select throws_ok(
  $$select pedidos.mobipedidos_google_queue_reply((select id from pedidos.store_reviews where external_review_id = 'r1'), '  ')$$,
  'P0001', 'MP-GOOGLE-400-PAYLOAD', 'resposta vazia é recusada');
select is(pedidos.mobipedidos_google_queue_reply((select id from pedidos.store_reviews where external_review_id = 'r1'), 'Obrigado!') ->> 'reply_status',
  'pending', 'resposta fica pendente');
select pg_temp.as_user('d2000000-0000-4000-8000-000000000002');
select throws_ok(
  $$select pedidos.mobipedidos_google_queue_reply((select id from pedidos.store_reviews where external_review_id = 'r1'), 'invasão')$$,
  'P0001', 'MP-GOOGLE-403-FORBIDDEN', 'lojista de outro tenant não responde');
select pg_temp.as_user('d2000000-0000-4000-8000-000000000001');
select is(pedidos.mobipedidos_google_claim_replies(10) -> 0 ->> 'external_review_id', 'r1', 'envio pega a resposta pendente');
select pedidos.mobipedidos_google_finish_reply((select id from pedidos.store_reviews where external_review_id = 'r1'), true, null);
select is((select reply_status from pedidos.store_reviews where external_review_id = 'r1'), 'sent', 'resposta enviada');
select throws_ok(
  $$select pedidos.mobipedidos_google_queue_reply((select id from pedidos.store_reviews where external_review_id = 'r1'), 'de novo')$$,
  'P0001', 'MP-GOOGLE-409-ALREADY_REPLIED', 'não responde duas vezes');

-- Erro de sincronização e desconexão (35-36).
select pedidos.mobipedidos_google_record_sync('d1000000-0000-4000-8000-000000000001', false, 'invalid_grant', false);
select is((select status from pedidos.google_business_connections where restaurant_id = 'd1000000-0000-4000-8000-000000000001'),
  'error', 'token revogado marca erro');
select pedidos.mobipedidos_google_disconnect('d1000000-0000-4000-8000-000000000001');
select is((select count(*)::integer from vault.secrets where name like 'mp:d1000000-0000-4000-8000-000000000001:google_business:%'),
  0, 'desconectar apaga o token do Vault');

-- Papéis e RLS (37-40).
select is((select count(*)::integer from pg_class c join pg_namespace n on n.oid = c.relnamespace
  where c.relforcerowsecurity and (n.nspname, c.relname) in
  (('pedidos', 'google_business_connections'), ('pedidos', 'google_business_special_days'),
   ('pedidos', 'store_reviews'), ('pedidos_private', 'google_business_oauth_states'))), 4,
  'RLS ligada e forçada nas quatro tabelas');
set local role authenticated;
select throws_ok($$select pedidos.mobipedidos_google_sync_targets()$$, '42501', null,
  'authenticated não executa função de serviço');
select throws_ok($$select * from pedidos.store_reviews$$, '42501', null, 'authenticated não lê a tabela direto');
reset role;

-- Portal C-Level: só admin/c_level; a Diretoria opera qualquer loja (40-43).
insert into auth.users (id, aud, role, email, created_at, updated_at) values
  ('d3000000-0000-4000-8000-000000000001', 'authenticated', 'authenticated', 'gb-admin@example.test', now(), now());
insert into public.profiles (id, name, active) values ('d3000000-0000-4000-8000-000000000001', 'Admin GB', true)
on conflict (id) do update set active = excluded.active;
insert into public.user_roles (user_id, role) values ('d3000000-0000-4000-8000-000000000001', 'admin') on conflict do nothing;
select pg_temp.as_user('d2000000-0000-4000-8000-000000000001');
select throws_ok($$select public.eva_mobipedidos_google_stores()$$, '42501', 'MP-BACKOFFICE-403',
  'lojista não usa o portal C-Level');
select pg_temp.as_user('d3000000-0000-4000-8000-000000000001');
select is(public.eva_mobipedidos_google_stores() ->> 'flag_enabled', 'true', 'C-Level lista as lojas e vê a flag');
select is(jsonb_array_length(public.eva_mobipedidos_google_stores() -> 'stores') >= 2, true, 'C-Level vê lojas de todos os tenants');
select is(public.eva_mobipedidos_google_overview('d1000000-0000-4000-8000-000000000002') ->> 'store_slug', 'loja-google-b',
  'C-Level abre qualquer loja');
select throws_ok(
  $$select public.eva_mobipedidos_google_update_settings('d1000000-0000-4000-8000-000000000001', '{"phone": "+5511999990000"}')$$,
  'P0001', 'MP-GOOGLE-403-FORBIDDEN', 'Diretoria só lê: escrever exige ser dono ou admin da loja');

select * from finish();
rollback;
