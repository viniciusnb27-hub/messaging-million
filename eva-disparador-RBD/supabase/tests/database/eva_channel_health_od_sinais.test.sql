-- Trem 6: a checagem de canal caído lê os sinais do Open Delivery (channel_od_signals).
-- Dados sintéticos, desfeitos no fim. Nunca rodar em projeto remoto.
begin;
create extension if not exists pgtap with schema extensions;
select plan(5);

insert into pedidos.tenants (id, name, slug)
values ('c7000000-0000-4000-8000-000000000001', 'Sinal OD', 'sinal-od-saude');
insert into pedidos.restaurants (id, tenant_id, name, slug) values
  ('c7100000-0000-4000-8000-000000000001', 'c7000000-0000-4000-8000-000000000001', 'Loja S1', 'loja-sinal-s1'),
  ('c7100000-0000-4000-8000-000000000002', 'c7000000-0000-4000-8000-000000000001', 'Loja S2', 'loja-sinal-s2');
insert into pedidos.channel_connections (id, tenant_id, restaurant_id, channel_code, status, external_merchant_id) values
  ('c7200000-0000-4000-8000-000000000001', 'c7000000-0000-4000-8000-000000000001', 'c7100000-0000-4000-8000-000000000001', '99food', 'active', 'merchant-s1'),
  ('c7200000-0000-4000-8000-000000000002', 'c7000000-0000-4000-8000-000000000001', 'c7100000-0000-4000-8000-000000000002', '99food', 'active', 'merchant-s2');

update private.eva_feature_flag_defaults set enabled = true where flag_key = 'eva.observability_channel_health';

-- Sem sinal de falha: canal ok.
insert into pedidos_private.channel_od_signals
  (restaurant_id, channel_code, tenant_id, connection_id, last_ok_at, last_event_at, consecutive_failures) values
  ('c7100000-0000-4000-8000-000000000001', '99food', 'c7000000-0000-4000-8000-000000000001', 'c7200000-0000-4000-8000-000000000001', now(), now(), 0),
  ('c7100000-0000-4000-8000-000000000002', '99food', 'c7000000-0000-4000-8000-000000000001', 'c7200000-0000-4000-8000-000000000002', now(), now(), 0);

select set_config('request.jwt.claims', '{"role":"service_role"}', true);
set local role service_role;
select public.eva_channel_health_tick(50);
reset role;
select is(
  (select status from private.eva_channel_health where channel_kind = 'pedidos' and channel_ref = '99food'),
  'ok', 'sinais sem falha deixam o canal ok'
);

-- Uma loja com 3 falhas seguidas: atenção.
update pedidos_private.channel_od_signals
   set consecutive_failures = 3, last_error_code = 'MP-OD-502-UPSTREAM', last_error_at = now()
 where restaurant_id = 'c7100000-0000-4000-8000-000000000001';
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
set local role service_role;
select public.eva_channel_health_tick(50);
reset role;
select is(
  (select status || '/' || reason from private.eva_channel_health where channel_kind = 'pedidos' and channel_ref = '99food'),
  'atencao/falhas_seguidas', 'uma loja com 3 falhas seguidas vira atenção'
);

-- Todas as lojas falhando: caído.
update pedidos_private.channel_od_signals
   set consecutive_failures = 5, last_error_code = 'MP-OD-502-UPSTREAM', last_error_at = now();
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
set local role service_role;
select public.eva_channel_health_tick(50);
reset role;
select is(
  (select status || '/' || reason from private.eva_channel_health where channel_kind = 'pedidos' and channel_ref = '99food'),
  'caido/falhas_seguidas', 'todas as lojas falhando vira caído'
);
select is(
  (select (detail ->> 'lojas_falhando')::int from private.eva_channel_health where channel_kind = 'pedidos' and channel_ref = '99food'),
  2, 'detalhe guarda só a contagem de lojas falhando'
);

-- Voltou a funcionar: ok de novo.
update pedidos_private.channel_od_signals set consecutive_failures = 0, last_ok_at = now();
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
set local role service_role;
select public.eva_channel_health_tick(50);
reset role;
select is(
  (select status from private.eva_channel_health where channel_kind = 'pedidos' and channel_ref = '99food'),
  'ok', 'canal volta a ok quando as falhas zeram'
);

select * from finish();

rollback;
