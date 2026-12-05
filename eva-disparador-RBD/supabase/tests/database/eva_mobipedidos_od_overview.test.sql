-- Trem OD overview: public.eva_mobipedidos_od_overview carrega (antes dava 42803, agregado aninhado)
-- com 2 parceiros, 1 conexão ativa e 1 sinal. Dados sintéticos, desfeitos no fim. Nunca rodar em projeto remoto.
begin;
create extension if not exists pgtap with schema extensions;
select plan(7);

insert into auth.users (id, email) values
  ('c8000000-0000-4000-8000-000000000001', 'od-overview-admin@example.invalid'),
  ('c8000000-0000-4000-8000-000000000002', 'od-overview-comum@example.invalid')
on conflict (id) do nothing;
insert into public.profiles (id, name, active) values
  ('c8000000-0000-4000-8000-000000000001', 'OD Overview Admin', true),
  ('c8000000-0000-4000-8000-000000000002', 'OD Overview Comum', true)
on conflict (id) do update set active = true;
insert into public.user_roles (user_id, role) values ('c8000000-0000-4000-8000-000000000001', 'admin')
on conflict do nothing;

insert into pedidos.tenants (id, name, slug)
values ('c8100000-0000-4000-8000-000000000001', 'OD Overview', 'od-overview-teste');
insert into pedidos.restaurants (id, tenant_id, name, slug)
values ('c8200000-0000-4000-8000-000000000001', 'c8100000-0000-4000-8000-000000000001', 'Loja OD', 'loja-od-overview');

-- Usa 2 parceiros que a migration 20261110810000 já semeia: accon (com conexão ativa e sinal) e goomer (sem nada).
insert into pedidos.channel_connections (id, tenant_id, restaurant_id, channel_code, status, external_merchant_id)
values ('c8300000-0000-4000-8000-000000000001', 'c8100000-0000-4000-8000-000000000001',
        'c8200000-0000-4000-8000-000000000001', 'accon', 'active', 'merchant-od-a');
insert into pedidos_private.channel_od_signals
  (restaurant_id, channel_code, tenant_id, connection_id, last_order_at, consecutive_failures)
values ('c8200000-0000-4000-8000-000000000001', 'accon', 'c8100000-0000-4000-8000-000000000001',
        'c8300000-0000-4000-8000-000000000001', now(), 0);

-- Admin lê.
select set_config('request.jwt.claims', '{"sub":"c8000000-0000-4000-8000-000000000001","role":"authenticated"}', true);
set local role authenticated;
create temp table _ov on commit drop as select public.eva_mobipedidos_od_overview() as j;
grant select on _ov to authenticated;
select lives_ok($$select public.eva_mobipedidos_od_overview()$$, 'overview carrega sem erro de agregado');
select is(
  (select count(*)::int from _ov, jsonb_array_elements(j -> 'partners') p
    where p ->> 'channel_code' in ('accon', 'goomer')),
  2, 'devolve os 2 parceiros de teste');
select is(
  (select (p -> 'connections' ->> 'active')::int from _ov, jsonb_array_elements(j -> 'partners') p
    where p ->> 'channel_code' = 'accon'),
  1, 'conta a conexão ativa do parceiro A');
select is(
  (select (p -> 'connections' ->> 'total')::int from _ov, jsonb_array_elements(j -> 'partners') p
    where p ->> 'channel_code' = 'goomer'),
  0, 'parceiro B sem conexão fica com total 0');
select is(
  (select count(*)::int from _ov, jsonb_array_elements(j -> 'stores') s where s ->> 'channel_code' = 'accon'),
  1, 'lista a loja com sinal');
select ok(
  (select not (p -> 'credentials' ? 'client_secret_value') from _ov, jsonb_array_elements(j -> 'partners') p
    where p ->> 'channel_code' = 'accon'),
  'credencial só como gravada ou não, sem valor');
reset role;

-- Usuário sem papel é recusado.
select set_config('request.jwt.claims', '{"sub":"c8000000-0000-4000-8000-000000000002","role":"authenticated"}', true);
set local role authenticated;
select throws_ok($$select public.eva_mobipedidos_od_overview()$$, '42501', 'MP-BACKOFFICE-403',
  'sem papel admin ou c_level não lê');
reset role;

select * from finish();

rollback;
