-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/tests/database/025_public_vehicle_showcase.test.sql
-- Vitrine pública de veículos (202610180001): só DISPONIVEL com preço
-- anunciado, sem campos sensíveis, isolada por tenant e por módulo.
-- Roda como postgres (sem JWT), como os demais testes de comandos.
begin;
set local timezone to 'UTC';
select plan(28);

-- ---------------------------------------------------------------------------
-- Estrutura e privilégios
-- ---------------------------------------------------------------------------
select has_function('gestor', 'public_vehicle_showcase', array['text', 'integer'], 'função da vitrine existe');
select ok(
  not (select p.prosecdef from pg_proc p join pg_namespace n on n.oid = p.pronamespace
       where n.nspname = 'gestor' and p.proname = 'public_vehicle_showcase'),
  'vitrine é security invoker (só o service_role executa)'
);
select ok(
  not has_function_privilege('anon', 'gestor.public_vehicle_showcase(text,integer)', 'execute'),
  'anon não executa a vitrine direto (só pela Edge Function)'
);
select ok(
  not has_function_privilege('authenticated', 'gestor.public_vehicle_showcase(text,integer)', 'execute'),
  'authenticated não executa a vitrine direto'
);
select ok(
  has_function_privilege('service_role', 'gestor.public_vehicle_showcase(text,integer)', 'execute'),
  'service_role executa a vitrine'
);
select is(
  (select array_agg(n::text order by o)
   from pg_proc p
   join pg_namespace ns on ns.oid = p.pronamespace,
   unnest(p.proargnames, p.proargmodes) with ordinality as u(n, m, o)
   where ns.nspname = 'gestor' and p.proname = 'public_vehicle_showcase' and u.m = 't'),
  array[
    'public_id', 'make', 'model', 'version', 'manufacture_year', 'model_year',
    'color', 'fuel', 'mileage', 'listed_price_cents', 'cover_photo_path'
  ],
  'vitrine expõe só os campos de anúncio, nesta ordem'
);
select ok(
  not exists (
    select 1
    from pg_proc p
    join pg_namespace ns on ns.oid = p.pronamespace,
    unnest(p.proargnames) as n
    where ns.nspname = 'gestor' and p.proname = 'public_vehicle_showcase'
      and (n ~* '(plate|placa|renavam|chassi|encrypted|purchase|cost|custo|margin|margem|minimum|minimo|reserv|counterparty|customer|cliente|notes)')
  ),
  'nenhum campo de placa, Renavam, chassi, custo, margem, preço mínimo, reserva ou cliente'
);

-- ---------------------------------------------------------------------------
-- Fixtures
--   A: revenda ativa com vehicle_sales (estoque variado)
--   B: outra revenda ativa com vehicle_sales
--   C: tenant só com vehicle_rentals (sem vitrine)
--   D: tenant suspenso com vehicle_sales (sem vitrine)
-- ---------------------------------------------------------------------------
insert into gestor.organizations (id, legal_name, trade_name, slug, timezone) values
  ('25000000-0000-4000-8000-00000000000a', 'Revenda A 025 Ltda', 'Revenda A', 'vitrine-pgtap-025-a', 'UTC'),
  ('25000000-0000-4000-8000-00000000000b', 'Revenda B 025 Ltda', 'Revenda B', 'vitrine-pgtap-025-b', 'UTC'),
  ('25000000-0000-4000-8000-00000000000c', 'Locadora C 025 Ltda', 'Locadora C', 'vitrine-pgtap-025-c', 'UTC'),
  ('25000000-0000-4000-8000-00000000000d', 'Revenda D 025 Ltda', 'Revenda D', 'vitrine-pgtap-025-d', 'UTC');
insert into gestor.platform_tenants (id, organization_id, slug, status) values
  ('25000000-0000-4000-8000-0000000000e1', '25000000-0000-4000-8000-00000000000a', 'vitrine-pgtap-025-a', 'ACTIVE'),
  ('25000000-0000-4000-8000-0000000000e2', '25000000-0000-4000-8000-00000000000b', 'vitrine-pgtap-025-b', 'ACTIVE'),
  ('25000000-0000-4000-8000-0000000000e3', '25000000-0000-4000-8000-00000000000c', 'vitrine-pgtap-025-c', 'ACTIVE'),
  ('25000000-0000-4000-8000-0000000000e4', '25000000-0000-4000-8000-00000000000d', 'vitrine-pgtap-025-d', 'SUSPENDED');
insert into gestor.tenant_module_entitlements (tenant_id, organization_id, module_code, enabled, source) values
  ('25000000-0000-4000-8000-0000000000e1', '25000000-0000-4000-8000-00000000000a', 'vehicle_sales', true, 'OVERRIDE'),
  ('25000000-0000-4000-8000-0000000000e2', '25000000-0000-4000-8000-00000000000b', 'vehicle_sales', true, 'OVERRIDE'),
  ('25000000-0000-4000-8000-0000000000e3', '25000000-0000-4000-8000-00000000000c', 'vehicle_rentals', true, 'OVERRIDE'),
  ('25000000-0000-4000-8000-0000000000e4', '25000000-0000-4000-8000-00000000000d', 'vehicle_sales', true, 'OVERRIDE');

insert into gestor.counterparties (
  id, organization_id, party_type, display_name, identifier_type, identifier_hash, identifier_last4
) values (
  '25000000-0000-4000-8000-0000000000c1', '25000000-0000-4000-8000-00000000000a',
  'LEGAL_ENTITY', 'Cliente Reserva 025', 'CNPJ', 'hash-pgtap-025', '0025'
);

-- current_value_cents vira o preço anunciado inicial (gatilho do estoque).
insert into gestor.business_assets (id, organization_id, code, asset_type, name, status, acquisition_cost_cents, current_value_cents) values
  ('25000000-0000-4000-8000-0000000000a1', '25000000-0000-4000-8000-00000000000a', 'ONIX-25', 'VEHICLE', 'Onix 2023', 'AVAILABLE', 4321987, 7290000),
  ('25000000-0000-4000-8000-0000000000a2', '25000000-0000-4000-8000-00000000000a', 'KWID-25', 'VEHICLE', 'Kwid 2022', 'AVAILABLE', 3000000, null),
  ('25000000-0000-4000-8000-0000000000a3', '25000000-0000-4000-8000-00000000000a', 'ARGO-25', 'VEHICLE', 'Argo 2022', 'RESERVED', 4000000, 6190000),
  ('25000000-0000-4000-8000-0000000000a4', '25000000-0000-4000-8000-00000000000a', 'MOBI-25', 'VEHICLE', 'Mobi 2021', 'SOLD', 2500000, 4590000),
  ('25000000-0000-4000-8000-0000000000a5', '25000000-0000-4000-8000-00000000000a', 'HB20-25', 'VEHICLE', 'HB20 2021', 'MAINTENANCE', 3500000, 5590000),
  ('25000000-0000-4000-8000-0000000000a6', '25000000-0000-4000-8000-00000000000a', 'POLO-25', 'VEHICLE', 'Polo 2024', 'AVAILABLE', 7000000, 9490000),
  ('25000000-0000-4000-8000-0000000000a7', '25000000-0000-4000-8000-00000000000a', 'GOL-25', 'VEHICLE', 'Gol 2020', 'RENTED', 2000000, 3990000),
  ('25000000-0000-4000-8000-0000000000b1', '25000000-0000-4000-8000-00000000000b', 'T-CROSS-25', 'VEHICLE', 'T-Cross 2023', 'AVAILABLE', 9000000, 11990000),
  ('25000000-0000-4000-8000-0000000000c1', '25000000-0000-4000-8000-00000000000c', 'SANDERO-25', 'VEHICLE', 'Sandero 2022', 'AVAILABLE', 3000000, 5290000),
  ('25000000-0000-4000-8000-0000000000d1', '25000000-0000-4000-8000-00000000000d', 'CRONOS-25', 'VEHICLE', 'Cronos 2023', 'AVAILABLE', 5000000, 7490000);
insert into gestor.vehicles (
  asset_id, organization_id, make, model, trim, manufacture_year, model_year, color, fuel,
  mileage, plate_hash, plate_masked, renavam_hash, chassis_last6, encrypted_vehicle_data
) values
  ('25000000-0000-4000-8000-0000000000a1', '25000000-0000-4000-8000-00000000000a', 'Chevrolet', 'Onix', 'LT 1.0 Turbo', 2022, 2023, 'Prata', 'Flex', 31000, 'plate-hash-025-a1', '***9Z25', 'renavam-hash-025', 'CHS025', 'cifrado-025'),
  ('25000000-0000-4000-8000-0000000000a2', '25000000-0000-4000-8000-00000000000a', 'Renault', 'Kwid', null, 2022, 2022, null, 'Flex', 40000, null, null, null, null, null),
  ('25000000-0000-4000-8000-0000000000a3', '25000000-0000-4000-8000-00000000000a', 'Fiat', 'Argo', null, 2022, 2022, null, null, 30000, null, null, null, null, null),
  ('25000000-0000-4000-8000-0000000000a4', '25000000-0000-4000-8000-00000000000a', 'Fiat', 'Mobi', null, 2021, 2021, null, null, 50000, null, null, null, null, null),
  ('25000000-0000-4000-8000-0000000000a5', '25000000-0000-4000-8000-00000000000a', 'Hyundai', 'HB20', null, 2021, 2021, null, null, 45000, null, null, null, null, null),
  ('25000000-0000-4000-8000-0000000000a6', '25000000-0000-4000-8000-00000000000a', 'Volkswagen', 'Polo', '  ', 2024, 2024, 'Branco', 'Flex', 8000, null, null, null, null, null),
  ('25000000-0000-4000-8000-0000000000a7', '25000000-0000-4000-8000-00000000000a', 'Volkswagen', 'Gol', null, 2020, 2020, null, null, 90000, null, null, null, null, null),
  ('25000000-0000-4000-8000-0000000000b1', '25000000-0000-4000-8000-00000000000b', 'Volkswagen', 'T-Cross', null, 2023, 2023, null, null, 20000, null, null, null, null, null),
  ('25000000-0000-4000-8000-0000000000c1', '25000000-0000-4000-8000-00000000000c', 'Renault', 'Sandero', null, 2022, 2022, null, null, 35000, null, null, null, null, null),
  ('25000000-0000-4000-8000-0000000000d1', '25000000-0000-4000-8000-00000000000d', 'Fiat', 'Cronos', null, 2023, 2023, null, null, 25000, null, null, null, null, null);

-- Preço mínimo e reserva (campos que nunca podem sair na vitrine).
update gestor.vehicle_inventory
set minimum_price_cents = 6990000
where asset_id = '25000000-0000-4000-8000-0000000000a1';
update gestor.vehicle_inventory
set reserved_counterparty_id = '25000000-0000-4000-8000-0000000000c1',
    reserved_until = current_date + 3,
    reserved_at = now(),
    reservation_notes = 'reserva sigilosa 025'
where asset_id = '25000000-0000-4000-8000-0000000000a3';

insert into gestor.vehicle_photos (organization_id, asset_id, object_path, file_name, mime_type, sort_order, is_cover, status) values
  ('25000000-0000-4000-8000-00000000000a', '25000000-0000-4000-8000-0000000000a1',
   '25000000-0000-4000-8000-00000000000a/25000000-0000-4000-8000-0000000000a1/removida.jpg', 'removida.jpg', 'image/jpeg', 0, true, 'REMOVED'),
  ('25000000-0000-4000-8000-00000000000a', '25000000-0000-4000-8000-0000000000a1',
   '25000000-0000-4000-8000-00000000000a/25000000-0000-4000-8000-0000000000a1/lateral.jpg', 'lateral.jpg', 'image/jpeg', 0, false, 'ACTIVE'),
  ('25000000-0000-4000-8000-00000000000a', '25000000-0000-4000-8000-0000000000a1',
   '25000000-0000-4000-8000-00000000000a/25000000-0000-4000-8000-0000000000a1/capa.webp', 'capa.webp', 'image/webp', 5, true, 'ACTIVE');

-- ---------------------------------------------------------------------------
-- Só DISPONIVEL com preço anunciado
-- ---------------------------------------------------------------------------
select results_eq(
  $$select public_id::text from gestor.public_vehicle_showcase('vitrine-pgtap-025-a') order by 1$$,
  $$values ('25000000-0000-4000-8000-0000000000a1'), ('25000000-0000-4000-8000-0000000000a6')$$,
  'tenant A lista só os disponíveis com preço (Onix e Polo)'
);
select ok(
  not exists (
    select 1 from gestor.public_vehicle_showcase('vitrine-pgtap-025-a') s
    where s.public_id in (
      '25000000-0000-4000-8000-0000000000a3', '25000000-0000-4000-8000-0000000000a4',
      '25000000-0000-4000-8000-0000000000a5', '25000000-0000-4000-8000-0000000000a7'
    )
  ),
  'reservado, vendido, em manutenção e alugado não aparecem'
);
select ok(
  not exists (
    select 1 from gestor.public_vehicle_showcase('vitrine-pgtap-025-a') s
    where s.public_id = '25000000-0000-4000-8000-0000000000a2'
  ),
  'disponível sem preço anunciado não aparece'
);
select is(
  (select row(make, model, version, manufacture_year, model_year, color, fuel, mileage, listed_price_cents)::text
   from gestor.public_vehicle_showcase('vitrine-pgtap-025-a')
   where public_id = '25000000-0000-4000-8000-0000000000a1'),
  row('Chevrolet', 'Onix', 'LT 1.0 Turbo', 2022, 2023, 'Prata', 'Flex', 31000, 7290000::bigint)::text,
  'dados de anúncio do Onix'
);
select is(
  (select cover_photo_path from gestor.public_vehicle_showcase('vitrine-pgtap-025-a')
   where public_id = '25000000-0000-4000-8000-0000000000a1'),
  '25000000-0000-4000-8000-00000000000a/25000000-0000-4000-8000-0000000000a1/capa.webp',
  'foto de capa ativa é a escolhida (removida e não-capa ficam de fora)'
);
select is(
  (select row(version, cover_photo_path)::text from gestor.public_vehicle_showcase('vitrine-pgtap-025-a')
   where public_id = '25000000-0000-4000-8000-0000000000a6'),
  row(null::text, null::text)::text,
  'versão em branco vira nula e veículo sem foto não tem capa'
);
select ok(
  not exists (
    select 1 from gestor.public_vehicle_showcase('vitrine-pgtap-025-a') s
    where to_jsonb(s)::text ~ '(9Z25|plate-hash|renavam-hash|CHS025|cifrado-025|6990000|4321987|reserva sigilosa|Cliente Reserva)'
  ),
  'nenhum valor de placa, Renavam, chassi, cifrado, preço mínimo, custo ou reserva sai na vitrine'
);
select is(
  (select count(*)::integer from gestor.public_vehicle_showcase('vitrine-pgtap-025-a', 1)),
  1,
  'limite de itens respeitado'
);

-- Mudanças de estoque refletem na hora.
update gestor.vehicle_inventory set listed_price_cents = null
where asset_id = '25000000-0000-4000-8000-0000000000a6';
update gestor.business_assets set status = 'AVAILABLE'
where id = '25000000-0000-4000-8000-0000000000a3';
select results_eq(
  $$select public_id::text from gestor.public_vehicle_showcase('vitrine-pgtap-025-a') order by 1$$,
  $$values ('25000000-0000-4000-8000-0000000000a1'), ('25000000-0000-4000-8000-0000000000a3')$$,
  'sem preço sai da vitrine; reserva liberada volta a aparecer'
);
update gestor.business_assets set status = 'SOLD'
where id = '25000000-0000-4000-8000-0000000000a1';
select ok(
  not exists (
    select 1 from gestor.public_vehicle_showcase('vitrine-pgtap-025-a') s
    where s.public_id = '25000000-0000-4000-8000-0000000000a1'
  ),
  'veículo vendido sai da vitrine'
);

-- ---------------------------------------------------------------------------
-- Isolamento entre tenants e módulos
-- ---------------------------------------------------------------------------
select results_eq(
  $$select public_id::text from gestor.public_vehicle_showcase('vitrine-pgtap-025-b')$$,
  $$values ('25000000-0000-4000-8000-0000000000b1')$$,
  'tenant B vê só o próprio estoque'
);
select ok(
  not exists (
    select 1 from gestor.public_vehicle_showcase('vitrine-pgtap-025-b') s
    join gestor.business_assets a on a.id = s.public_id
    where a.organization_id <> '25000000-0000-4000-8000-00000000000b'
  ),
  'nenhum veículo de outro tenant na vitrine de B'
);
select is(
  (select count(*)::integer from gestor.public_vehicle_showcase('vitrine-pgtap-025-c')),
  0,
  'tenant sem vehicle_sales não tem vitrine'
);
select is(
  (select count(*)::integer from gestor.public_vehicle_showcase('vitrine-pgtap-025-d')),
  0,
  'tenant suspenso não tem vitrine'
);
update gestor.tenant_module_entitlements set enabled = false
where tenant_id = '25000000-0000-4000-8000-0000000000e2' and module_code = 'vehicle_sales';
select is(
  (select count(*)::integer from gestor.public_vehicle_showcase('vitrine-pgtap-025-b')),
  0,
  'módulo vehicle_sales desligado esconde a vitrine'
);
select is(
  (select count(*)::integer from gestor.public_vehicle_showcase('slug-que-nao-existe-025')),
  0,
  'slug desconhecido devolve vazio'
);
select is(
  (select count(*)::integer from gestor.public_vehicle_showcase(null))
    + (select count(*)::integer from gestor.public_vehicle_showcase('   ')),
  0,
  'slug nulo ou em branco devolve vazio'
);
select is(
  (select count(*)::integer from gestor.public_vehicle_showcase('VITRINE-PGTAP-025-A')),
  1,
  'slug sem diferença de maiúsculas (citext)'
);

-- Papéis reais da API: service_role lê; anon e authenticated são barrados.
set local role service_role;
select is(
  (select count(*)::integer from gestor.public_vehicle_showcase('vitrine-pgtap-025-a')),
  1,
  'service_role lê a vitrine com os próprios privilégios (security invoker)'
);
reset role;
set local role anon;
select throws_ok(
  $$select * from gestor.public_vehicle_showcase('vitrine-pgtap-025-a')$$,
  '42501',
  null::text,
  'anon recebe permissão negada'
);
reset role;
set local role authenticated;
select throws_ok(
  $$select * from gestor.public_vehicle_showcase('vitrine-pgtap-025-a')$$,
  '42501',
  null::text,
  'authenticated recebe permissão negada'
);
reset role;

select * from finish();
rollback;
