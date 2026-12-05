-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/tests/012_vehicle_inventory.test.sql
begin;
select plan(87);

-- ---------------------------------------------------------------------------
-- Estrutura, RLS e privilégios
-- ---------------------------------------------------------------------------

select has_table('gestor', 'vehicle_inventory', 'tabela de estoque existe');
select has_table('gestor', 'vehicle_photos', 'tabela de fotos existe');
select has_view('gestor', 'app_vehicle_inventory', 'view do estoque existe');
select has_view('gestor', 'app_vehicle_photos', 'view de fotos existe');
select ok((select c.relrowsecurity from pg_class c where c.oid = 'gestor.vehicle_inventory'::regclass), 'RLS ativa no estoque');
select ok((select c.relrowsecurity from pg_class c where c.oid = 'gestor.vehicle_photos'::regclass), 'RLS ativa nas fotos');

select policies_are(
  'gestor', 'vehicle_inventory', array['vehicle_inventory_assets_read'],
  'estoque só tem política de leitura'
);
select policies_are(
  'gestor', 'vehicle_photos', array['vehicle_photos_assets_read'],
  'fotos só têm política de leitura'
);
select is(
  (select count(*)::integer from pg_policies
   where schemaname = 'gestor' and tablename in ('vehicle_inventory', 'vehicle_photos')
     and ('anon' = any(roles) or 'public' = any(roles))),
  0,
  'nenhuma política para anon/public'
);
select table_privs_are(
  'gestor', 'vehicle_inventory', 'authenticated', array['SELECT'],
  'authenticated só lê o estoque; escrita só pelos comandos'
);
select table_privs_are(
  'gestor', 'vehicle_photos', 'authenticated', array['SELECT'],
  'authenticated só lê as fotos; escrita só pelos comandos'
);
select table_privs_are('gestor', 'vehicle_inventory', 'anon', array[]::text[], 'anon sem acesso ao estoque');
select table_privs_are('gestor', 'vehicle_photos', 'anon', array[]::text[], 'anon sem acesso às fotos');
select ok(
  not has_table_privilege('anon', 'gestor.app_vehicle_inventory', 'select'),
  'anon não lê a view do estoque'
);
select ok(
  (select coalesce(array_to_string(reloptions, ','), '') like '%security_invoker=true%'
   from pg_class where oid = 'gestor.app_vehicle_inventory'::regclass),
  'view do estoque respeita a RLS de quem consulta'
);
select ok(
  (select coalesce(array_to_string(reloptions, ','), '') like '%security_invoker=true%'
   from pg_class where oid = 'gestor.app_vehicle_photos'::regclass),
  'view de fotos respeita a RLS de quem consulta'
);

select has_column('gestor', 'app_vehicle_inventory', 'inventory_status', 'view expõe status de estoque');
select has_column('gestor', 'app_vehicle_inventory', 'days_in_stock', 'view expõe dias em estoque');
select has_column('gestor', 'app_vehicle_inventory', 'estimated_margin_cents', 'view expõe margem estimada');
select has_column('gestor', 'app_vehicle_inventory', 'preparation_cost_cents', 'view expõe custo de preparação');

select has_function('gestor', 'command_update_vehicle_inventory_price', array['jsonb'], 'comando de preço existe');
select has_function('gestor', 'command_reserve_vehicle', array['jsonb'], 'comando de reserva existe');
select has_function('gestor', 'command_release_vehicle_reservation', array['jsonb'], 'comando de liberação existe');
select has_function('gestor', 'command_register_vehicle_photo', array['jsonb'], 'comando de foto existe');
select is_definer('gestor', 'command_reserve_vehicle', array['jsonb'], 'reserva roda como SECURITY DEFINER');
select ok(
  not has_function_privilege('anon', 'gestor.command_reserve_vehicle(jsonb)', 'execute')
  and not has_function_privilege('anon', 'gestor.command_release_vehicle_reservation(jsonb)', 'execute')
  and not has_function_privilege('anon', 'gestor.command_update_vehicle_inventory_price(jsonb)', 'execute')
  and not has_function_privilege('anon', 'gestor.command_register_vehicle_photo(jsonb)', 'execute'),
  'anon não executa comandos do estoque'
);
select ok(
  not has_function_privilege('authenticated', 'gestor_private.expire_vehicle_reservations(date)', 'execute')
  and not has_function_privilege('authenticated', 'gestor_private.lock_vehicle_inventory(uuid,uuid)', 'execute'),
  'funções internas não ficam expostas a authenticated'
);

select is(
  (select public from storage.buckets where id = 'gestor-vehicle-photos'),
  false,
  'bucket vehicle-photos é privado'
);
select is(
  (select allowed_mime_types from storage.buckets where id = 'gestor-vehicle-photos'),
  array['image/jpeg', 'image/png', 'image/webp'],
  'bucket aceita só JPG, PNG e WebP'
);
select is(
  (select count(*)::integer from pg_policies
   where schemaname = 'storage' and tablename = 'objects'
     and policyname in ('vehicle_photos_object_read', 'vehicle_photos_object_insert')),
  2,
  'políticas de leitura e envio do bucket existem'
);
select is(
  (select count(*)::integer from pg_policies
   where schemaname = 'storage' and tablename = 'objects'
     and policyname like 'vehicle_photos_%' and cmd in ('UPDATE', 'DELETE', 'ALL')),
  0,
  'bucket não permite sobrescrever nem apagar pela tela'
);

-- ---------------------------------------------------------------------------
-- Regras puras (paridade com apps/web/src/components/vehicles/inventory-rules.ts)
-- ---------------------------------------------------------------------------

select is(
  array[
    gestor_private.vehicle_inventory_status('AVAILABLE'), gestor_private.vehicle_inventory_status('RESERVED'),
    gestor_private.vehicle_inventory_status('SOLD'), gestor_private.vehicle_inventory_status('RENTED'),
    gestor_private.vehicle_inventory_status('LEASED'), gestor_private.vehicle_inventory_status('MAINTENANCE'),
    gestor_private.vehicle_inventory_status('INACTIVE')
  ],
  array['DISPONIVEL', 'RESERVADO', 'VENDIDO', 'ALUGADO', 'ALUGADO', 'MANUTENCAO', 'INATIVO'],
  'status do ativo vira status de estoque'
);
select is(
  (select count(*)::integer
   from unnest(array['DISPONIVEL','RESERVADO','VENDIDO','ALUGADO','MANUTENCAO','INATIVO']) s
   where gestor_private.vehicle_inventory_status(gestor_private.vehicle_asset_status(s)) is distinct from s),
  0,
  'ida e volta de status é coerente'
);
select is(
  (select string_agg(f || '>' || t, ',' order by f, t)
   from unnest(array['DISPONIVEL','RESERVADO','VENDIDO','ALUGADO','MANUTENCAO','INATIVO']) f
   cross join unnest(array['DISPONIVEL','RESERVADO','VENDIDO','ALUGADO','MANUTENCAO','INATIVO']) t
   where gestor_private.vehicle_inventory_transition_allowed(f, t)),
  'ALUGADO>DISPONIVEL,ALUGADO>MANUTENCAO,DISPONIVEL>ALUGADO,DISPONIVEL>INATIVO,DISPONIVEL>MANUTENCAO,DISPONIVEL>RESERVADO,DISPONIVEL>VENDIDO,INATIVO>DISPONIVEL,MANUTENCAO>DISPONIVEL,MANUTENCAO>INATIVO,RESERVADO>DISPONIVEL,RESERVADO>VENDIDO',
  'matriz de transições igual à da tela'
);
select is(gestor_private.vehicle_margin_basis_points(1155000, 7490000), 1542, 'margem em pontos-base arredonda');
select is(gestor_private.vehicle_margin_basis_points(-100000, 7350000), -136, 'margem negativa arredonda para longe do zero');
select is(gestor_private.vehicle_margin_basis_points(100, null), null::integer, 'sem preço anunciado não há margem');
select ok(
  gestor_private.vehicle_expense_is_preparation('REPAIR', 'OPEN', '2026-09-10', '2026-09-01')
  and not gestor_private.vehicle_expense_is_preparation('FINE', 'PAID', '2026-09-10', '2026-09-01')
  and not gestor_private.vehicle_expense_is_preparation('REPAIR', 'CANCELLED', '2026-09-10', '2026-09-01')
  and not gestor_private.vehicle_expense_is_preparation('REPAIR', 'PAID', '2026-08-31', '2026-09-01')
  and gestor_private.vehicle_expense_is_preparation('LICENSING', 'PAID', null, '2026-09-01'),
  'critério de custo de preparação'
);
select is(
  (select organization_id from gestor_private.vehicle_photo_path_owner(
    '00000000-0000-4000-8000-0000000000a1/00000000-0000-4000-8000-0000000000b1/foto.jpg')),
  '00000000-0000-4000-8000-0000000000a1'::uuid,
  'caminho válido identifica a organização'
);
select is(
  (select count(*)::integer from gestor_private.vehicle_photo_path_owner('x/../y/foto.jpg')),
  0,
  'caminho fora do padrão não identifica dono'
);
select is(
  (select count(*)::integer from gestor_private.vehicle_photo_path_owner(
    '00000000-0000-4000-8000-0000000000a1/00000000-0000-4000-8000-0000000000b1/foto.gif')),
  0,
  'extensão fora da lista não identifica dono'
);

-- ---------------------------------------------------------------------------
-- Dados de teste (como postgres, sem RLS)
-- ---------------------------------------------------------------------------

insert into gestor.organizations (id, legal_name, trade_name, slug) values
  ('00000000-0000-4000-8000-0000000000a1', 'Revenda A Ltda', 'Revenda A', 'pgtap-revenda-a'),
  ('00000000-0000-4000-8000-0000000000a2', 'Revenda B Ltda', 'Revenda B', 'pgtap-revenda-b');

insert into auth.users (id, email) values
  ('00000000-0000-4000-8000-0000000000c1', 'leitor@example.test'),
  ('00000000-0000-4000-8000-0000000000c2', 'vendedor@example.test'),
  ('00000000-0000-4000-8000-0000000000c3', 'outra@example.test');
insert into gestor.profiles (id, full_name) values
  ('00000000-0000-4000-8000-0000000000c1', 'Leitor A'),
  ('00000000-0000-4000-8000-0000000000c2', 'Vendedor A'),
  ('00000000-0000-4000-8000-0000000000c3', 'Leitora B')
on conflict (id) do update set full_name = excluded.full_name;

insert into gestor.roles (id, organization_id, code, name) values
  ('00000000-0000-4000-8000-0000000000d1', '00000000-0000-4000-8000-0000000000a1', 'pgtap_reader', 'Leitura'),
  ('00000000-0000-4000-8000-0000000000d2', '00000000-0000-4000-8000-0000000000a1', 'pgtap_writer', 'Escrita'),
  ('00000000-0000-4000-8000-0000000000d3', '00000000-0000-4000-8000-0000000000a2', 'pgtap_reader', 'Leitura');
insert into gestor.role_permissions (role_id, permission_id)
select r.role_id, p.id
from (values
  ('00000000-0000-4000-8000-0000000000d1'::uuid, 'assets.read'),
  ('00000000-0000-4000-8000-0000000000d2'::uuid, 'assets.read'),
  ('00000000-0000-4000-8000-0000000000d2'::uuid, 'assets.write'),
  ('00000000-0000-4000-8000-0000000000d2'::uuid, 'customers.read'),
  ('00000000-0000-4000-8000-0000000000d3'::uuid, 'assets.read')
) as r(role_id, code)
join gestor.permissions p on p.code = r.code;

insert into gestor.organization_memberships (id, organization_id, profile_id) values
  ('00000000-0000-4000-8000-0000000000e1', '00000000-0000-4000-8000-0000000000a1', '00000000-0000-4000-8000-0000000000c1'),
  ('00000000-0000-4000-8000-0000000000e2', '00000000-0000-4000-8000-0000000000a1', '00000000-0000-4000-8000-0000000000c2'),
  ('00000000-0000-4000-8000-0000000000e3', '00000000-0000-4000-8000-0000000000a2', '00000000-0000-4000-8000-0000000000c3');
insert into gestor.membership_roles (membership_id, role_id) values
  ('00000000-0000-4000-8000-0000000000e1', '00000000-0000-4000-8000-0000000000d1'),
  ('00000000-0000-4000-8000-0000000000e2', '00000000-0000-4000-8000-0000000000d2'),
  ('00000000-0000-4000-8000-0000000000e3', '00000000-0000-4000-8000-0000000000d3');

insert into gestor.platform_tenants (id, organization_id, slug, status) values
  ('00000000-0000-4000-8000-0000000000f1', '00000000-0000-4000-8000-0000000000a1', 'pgtap-revenda-a', 'ACTIVE'),
  ('00000000-0000-4000-8000-0000000000f2', '00000000-0000-4000-8000-0000000000a2', 'pgtap-revenda-b', 'ACTIVE');
insert into gestor.tenant_module_entitlements (tenant_id, organization_id, module_code, source) values
  ('00000000-0000-4000-8000-0000000000f1', '00000000-0000-4000-8000-0000000000a1', 'vehicle_sales', 'OVERRIDE'),
  ('00000000-0000-4000-8000-0000000000f1', '00000000-0000-4000-8000-0000000000a1', 'asset_expenses', 'OVERRIDE'),
  ('00000000-0000-4000-8000-0000000000f2', '00000000-0000-4000-8000-0000000000a2', 'vehicle_sales', 'OVERRIDE');

insert into gestor.business_assets (
  id, organization_id, code, asset_type, name, status, acquisition_date,
  acquisition_cost_cents, current_value_cents
) values
  ('00000000-0000-4000-8000-0000000001a1', '00000000-0000-4000-8000-0000000000a1', 'PGT-A1', 'VEHICLE',
   'Chevrolet Onix LT', 'AVAILABLE', (timezone('America/Sao_Paulo', now()))::date - 10, 6150000, 7490000),
  ('00000000-0000-4000-8000-0000000001a2', '00000000-0000-4000-8000-0000000000a1', 'PGT-A2', 'VEHICLE',
   'Renault Kwid Zen', 'RENTED', current_date - 100, 4300000, 5290000),
  ('00000000-0000-4000-8000-0000000001b1', '00000000-0000-4000-8000-0000000000a2', 'PGT-B1', 'VEHICLE',
   'Fiat Argo Drive', 'AVAILABLE', current_date - 5, 6400000, 7690000);
insert into gestor.vehicles (asset_id, organization_id, make, model, manufacture_year, model_year, plate_masked) values
  ('00000000-0000-4000-8000-0000000001a1', '00000000-0000-4000-8000-0000000000a1', 'Chevrolet', 'Onix', 2022, 2022, '***2C41'),
  ('00000000-0000-4000-8000-0000000001a2', '00000000-0000-4000-8000-0000000000a1', 'Renault', 'Kwid', 2023, 2023, '***8B71'),
  ('00000000-0000-4000-8000-0000000001b1', '00000000-0000-4000-8000-0000000000a2', 'Fiat', 'Argo', 2023, 2023, '***4A18');

insert into gestor.asset_expenses (organization_id, asset_id, category, description, amount_cents, due_date, status) values
  ('00000000-0000-4000-8000-0000000000a1', '00000000-0000-4000-8000-0000000001a1', 'MAINTENANCE', 'Revisão', 45000, current_date - 5, 'PAID'),
  ('00000000-0000-4000-8000-0000000000a1', '00000000-0000-4000-8000-0000000001a1', 'REPAIR', 'Funilaria', 140000, current_date - 4, 'OPEN'),
  ('00000000-0000-4000-8000-0000000000a1', '00000000-0000-4000-8000-0000000001a1', 'FINE', 'Multa', 29347, current_date - 3, 'PAID'),
  ('00000000-0000-4000-8000-0000000000a1', '00000000-0000-4000-8000-0000000001a1', 'REPAIR', 'Cancelado', 99000, current_date - 3, 'CANCELLED'),
  ('00000000-0000-4000-8000-0000000000a1', '00000000-0000-4000-8000-0000000001a1', 'MAINTENANCE', 'Antes da entrada', 10000, current_date - 20, 'PAID');

insert into gestor.counterparties (
  id, organization_id, party_type, display_name, identifier_type, identifier_hash, identifier_last4
) values (
  '00000000-0000-4000-8000-0000000002a1', '00000000-0000-4000-8000-0000000000a1', 'LEGAL_ENTITY',
  'Cliente Teste Ltda', 'CNPJ', 'pgtap-hash-1', '0001'
);

select is(
  (select count(*)::integer from gestor.vehicle_inventory
   where asset_id in ('00000000-0000-4000-8000-0000000001a1', '00000000-0000-4000-8000-0000000001b1')),
  2,
  'veículo novo ganha linha de estoque automaticamente'
);
select is(
  (select purchase_price_cents from gestor.vehicle_inventory where asset_id = '00000000-0000-4000-8000-0000000001a1'),
  6150000::bigint,
  'linha de estoque parte do custo de aquisição'
);

-- ---------------------------------------------------------------------------
-- Leitura com RLS: leitor da revenda A
-- ---------------------------------------------------------------------------

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"00000000-0000-4000-8000-0000000000c1","role":"authenticated"}', true);

select is(
  (select count(*)::integer from gestor.app_vehicle_inventory),
  2,
  'leitor vê só os veículos da própria organização'
);
select is(
  (select count(*)::integer from gestor.app_vehicle_inventory where organization_id = '00000000-0000-4000-8000-0000000000a2'),
  0,
  'leitor não vê veículos de outra organização'
);
select is(
  (select row(inventory_status, purchase_price_cents, listed_price_cents, preparation_cost_cents,
              estimated_margin_cents, estimated_margin_basis_points, days_in_stock)::text
   from gestor.app_vehicle_inventory where asset_id = '00000000-0000-4000-8000-0000000001a1'),
  '(DISPONIVEL,6150000,7490000,185000,1155000,1542,10)',
  'view calcula preparação, margem e dias em estoque'
);
select is(
  (select inventory_status from gestor.app_vehicle_inventory where asset_id = '00000000-0000-4000-8000-0000000001a2'),
  'ALUGADO',
  'veículo locado aparece como ALUGADO'
);
select throws_ok(
  $$insert into gestor.vehicle_inventory (asset_id, organization_id) values ('00000000-0000-4000-8000-0000000001a2', '00000000-0000-4000-8000-0000000000a1')$$,
  '42501', null,
  'leitor não grava direto no estoque'
);
select throws_ok(
  $$update gestor.vehicle_inventory set listed_price_cents = 1 where asset_id = '00000000-0000-4000-8000-0000000001a1'$$,
  '42501', null,
  'nem altera preço direto na tabela'
);
select throws_like(
  $$select gestor.command_reserve_vehicle(jsonb_build_object(
      'organizationId', '00000000-0000-4000-8000-0000000000a1',
      'assetId', '00000000-0000-4000-8000-0000000001a1',
      'counterpartyId', '00000000-0000-4000-8000-0000000002a1',
      'reservedUntil', current_date + 3,
      'idempotencyKey', 'pgtap-reader-reserve'))$$,
  '%Asset write permission required%',
  'leitor não reserva'
);
select ok(
  gestor_private.can_access_vehicle_photo_object(
    '00000000-0000-4000-8000-0000000000a1/00000000-0000-4000-8000-0000000001a1/foto.jpg', 'read'),
  'leitor pode ver fotos do próprio veículo'
);
select ok(
  not gestor_private.can_access_vehicle_photo_object(
    '00000000-0000-4000-8000-0000000000a1/00000000-0000-4000-8000-0000000001a1/foto.jpg', 'write'),
  'leitor não envia fotos'
);
select throws_ok(
  $$insert into storage.objects (bucket_id, name, metadata) values ('gestor-vehicle-photos',
    '00000000-0000-4000-8000-0000000000a1/00000000-0000-4000-8000-0000000001a1/leitor.jpg',
    '{"size":1000,"mimetype":"image/jpeg"}')$$,
  '42501', null,
  'Storage recusa upload do leitor'
);

-- Sem o módulo de veículos o estoque some, mesmo com permissão.
reset role;
update gestor.tenant_module_entitlements set enabled = false
where tenant_id = '00000000-0000-4000-8000-0000000000f1' and module_code = 'vehicle_sales';
set local role authenticated;
select is(
  (select count(*)::integer from gestor.vehicle_inventory),
  0,
  'sem módulo de veículos o estoque não aparece'
);
reset role;
update gestor.tenant_module_entitlements set enabled = true
where tenant_id = '00000000-0000-4000-8000-0000000000f1' and module_code = 'vehicle_sales';

-- ---------------------------------------------------------------------------
-- Usuária da revenda B
-- ---------------------------------------------------------------------------

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"00000000-0000-4000-8000-0000000000c3","role":"authenticated"}', true);
select is(
  (select array_agg(code::text) from gestor.app_vehicle_inventory),
  array['PGT-B1'],
  'usuária da revenda B vê só o próprio estoque'
);
select ok(
  not gestor_private.can_access_vehicle_photo_object(
    '00000000-0000-4000-8000-0000000000a1/00000000-0000-4000-8000-0000000001a1/foto.jpg', 'read'),
  'revenda B não lê fotos da revenda A'
);

-- ---------------------------------------------------------------------------
-- Vendedor da revenda A (assets.write)
-- ---------------------------------------------------------------------------

select set_config('request.jwt.claims', '{"sub":"00000000-0000-4000-8000-0000000000c2","role":"authenticated"}', true);

select throws_like(
  $$select gestor.command_reserve_vehicle(jsonb_build_object(
      'organizationId', '00000000-0000-4000-8000-0000000000a1',
      'assetId', '00000000-0000-4000-8000-0000000001a1',
      'counterpartyId', '00000000-0000-4000-8000-0000000002a1',
      'reservedUntil', current_date + 31,
      'idempotencyKey', 'pgtap-reserve-too-long'))$$,
  '%validade da reserva inválida%',
  'reserva com mais de 30 dias é recusada'
);
select throws_like(
  $$select gestor.command_reserve_vehicle(jsonb_build_object(
      'organizationId', '00000000-0000-4000-8000-0000000000a1',
      'assetId', '00000000-0000-4000-8000-0000000001a2',
      'counterpartyId', '00000000-0000-4000-8000-0000000002a1',
      'reservedUntil', current_date + 3,
      'idempotencyKey', 'pgtap-reserve-rented'))$$,
  '%não está disponível%',
  'veículo alugado não pode ser reservado'
);
select throws_like(
  $$select gestor.command_reserve_vehicle(jsonb_build_object(
      'organizationId', '00000000-0000-4000-8000-0000000000a1',
      'assetId', '00000000-0000-4000-8000-0000000001b1',
      'counterpartyId', '00000000-0000-4000-8000-0000000002a1',
      'reservedUntil', current_date + 3,
      'idempotencyKey', 'pgtap-reserve-other-org'))$$,
  '%não encontrado%',
  'vendedor não reserva veículo de outra organização'
);
select lives_ok(
  $$select gestor.command_reserve_vehicle(jsonb_build_object(
      'organizationId', '00000000-0000-4000-8000-0000000000a1',
      'assetId', '00000000-0000-4000-8000-0000000001a1',
      'counterpartyId', '00000000-0000-4000-8000-0000000002a1',
      'reservedUntil', current_date + 3,
      'notes', 'Sinal na sexta',
      'idempotencyKey', 'pgtap-reserve-ok'))$$,
  'vendedor reserva veículo disponível'
);
select is(
  (select row(inventory_status, reservation_source, reserved_customer, reserved_until = current_date + 3)::text
   from gestor.app_vehicle_inventory where asset_id = '00000000-0000-4000-8000-0000000001a1'),
  '(RESERVADO,MANUAL,"Cliente Teste Ltda",t)',
  'reserva aparece na view com cliente e validade'
);
select lives_ok(
  $$select gestor.command_reserve_vehicle(jsonb_build_object(
      'organizationId', '00000000-0000-4000-8000-0000000000a1',
      'assetId', '00000000-0000-4000-8000-0000000001a1',
      'counterpartyId', '00000000-0000-4000-8000-0000000002a1',
      'reservedUntil', current_date + 3,
      'notes', 'Sinal na sexta',
      'idempotencyKey', 'pgtap-reserve-ok'))$$,
  'repetir a mesma reserva com a mesma chave é idempotente'
);
select throws_like(
  $$select gestor.command_reserve_vehicle(jsonb_build_object(
      'organizationId', '00000000-0000-4000-8000-0000000000a1',
      'assetId', '00000000-0000-4000-8000-0000000001a1',
      'counterpartyId', '00000000-0000-4000-8000-0000000002a1',
      'reservedUntil', current_date + 5,
      'idempotencyKey', 'pgtap-reserve-again'))$$,
  '%não está disponível%',
  'veículo reservado não aceita nova reserva'
);
select lives_ok(
  $$select gestor.command_release_vehicle_reservation(jsonb_build_object(
      'organizationId', '00000000-0000-4000-8000-0000000000a1',
      'assetId', '00000000-0000-4000-8000-0000000001a1'))$$,
  'vendedor libera a reserva manual'
);
select is(
  (select row(inventory_status, reserved_counterparty_id is null, reserved_until is null)::text
   from gestor.app_vehicle_inventory where asset_id = '00000000-0000-4000-8000-0000000001a1'),
  '(DISPONIVEL,t,t)',
  'liberação devolve o veículo ao estoque e apaga a reserva'
);
select throws_like(
  $$select gestor.command_release_vehicle_reservation(jsonb_build_object(
      'organizationId', '00000000-0000-4000-8000-0000000000a1',
      'assetId', '00000000-0000-4000-8000-0000000001a1'))$$,
  '%não tem reserva manual%',
  'não libera o que não está reservado'
);

select throws_like(
  $$select gestor.command_update_vehicle_inventory_price(jsonb_build_object(
      'organizationId', '00000000-0000-4000-8000-0000000000a1',
      'assetId', '00000000-0000-4000-8000-0000000001a1',
      'listedPriceCents', 7000000,
      'minimumPriceCents', 7100000))$$,
  '%preço mínimo inválido%',
  'preço mínimo acima do anunciado é recusado'
);
select lives_ok(
  $$select gestor.command_update_vehicle_inventory_price(jsonb_build_object(
      'organizationId', '00000000-0000-4000-8000-0000000000a1',
      'assetId', '00000000-0000-4000-8000-0000000001a1',
      'listedPriceCents', 7600000,
      'minimumPriceCents', 7200000))$$,
  'vendedor atualiza o preço'
);
select is(
  (select row(listed_price_cents, minimum_price_cents, purchase_price_cents, estimated_margin_cents)::text
   from gestor.app_vehicle_inventory where asset_id = '00000000-0000-4000-8000-0000000001a1'),
  '(7600000,7200000,6150000,1265000)',
  'novo preço recalcula a margem e mantém o preço de compra'
);
select is(
  (select current_value_cents from gestor.business_assets where id = '00000000-0000-4000-8000-0000000001a1'),
  7600000::bigint,
  'valor atual do ativo acompanha o preço anunciado'
);

select ok(
  gestor_private.can_access_vehicle_photo_object(
    '00000000-0000-4000-8000-0000000000a1/00000000-0000-4000-8000-0000000001a1/frente.jpg', 'write'),
  'vendedor pode enviar foto do próprio veículo'
);
select lives_ok(
  $$insert into storage.objects (bucket_id, name, metadata) values ('gestor-vehicle-photos',
    '00000000-0000-4000-8000-0000000000a1/00000000-0000-4000-8000-0000000001a1/frente.jpg',
    '{"size":2048,"mimetype":"image/jpeg"}')$$,
  'Storage aceita upload do vendedor na pasta do veículo'
);
select throws_ok(
  $$insert into storage.objects (bucket_id, name, metadata) values ('gestor-vehicle-photos',
    '00000000-0000-4000-8000-0000000000a2/00000000-0000-4000-8000-0000000001b1/intruso.jpg',
    '{"size":2048,"mimetype":"image/jpeg"}')$$,
  '42501', null,
  'Storage recusa upload na pasta de outra organização'
);
select throws_ok(
  $$insert into storage.objects (bucket_id, name, metadata) values ('gestor-vehicle-photos',
    '00000000-0000-4000-8000-0000000000a1/00000000-0000-4000-8000-0000000001a1/script.svg',
    '{"size":2048,"mimetype":"image/svg+xml"}')$$,
  '42501', null,
  'Storage recusa extensão fora da lista'
);
select throws_like(
  $$select gestor.command_register_vehicle_photo(jsonb_build_object(
      'organizationId', '00000000-0000-4000-8000-0000000000a1',
      'assetId', '00000000-0000-4000-8000-0000000001a1',
      'objectPath', '00000000-0000-4000-8000-0000000000a1/00000000-0000-4000-8000-0000000001a1/nao-enviada.jpg',
      'mimeType', 'image/jpeg'))$$,
  '%foto não encontrada%',
  'registro exige o arquivo enviado'
);
select throws_like(
  $$select gestor.command_register_vehicle_photo(jsonb_build_object(
      'organizationId', '00000000-0000-4000-8000-0000000000a1',
      'assetId', '00000000-0000-4000-8000-0000000001a1',
      'objectPath', '00000000-0000-4000-8000-0000000000a1/00000000-0000-4000-8000-0000000001a2/frente.jpg',
      'mimeType', 'image/jpeg'))$$,
  '%caminho da foto inválido%',
  'registro recusa caminho de outro veículo'
);
select is(
  (gestor.command_register_vehicle_photo(jsonb_build_object(
      'organizationId', '00000000-0000-4000-8000-0000000000a1',
      'assetId', '00000000-0000-4000-8000-0000000001a1',
      'objectPath', '00000000-0000-4000-8000-0000000000a1/00000000-0000-4000-8000-0000000001a1/frente.jpg',
      'fileName', 'frente.jpg',
      'mimeType', 'image/jpeg')) ->> 'isCover'),
  'true',
  'primeira foto vira capa'
);
select is(
  (select row(photo_count, cover_photo_path)::text
   from gestor.app_vehicle_inventory where asset_id = '00000000-0000-4000-8000-0000000001a1'),
  '(1,00000000-0000-4000-8000-0000000000a1/00000000-0000-4000-8000-0000000001a1/frente.jpg)',
  'view mostra quantidade de fotos e capa'
);
select is(
  (select byte_size from gestor.vehicle_photos
   where object_path = '00000000-0000-4000-8000-0000000000a1/00000000-0000-4000-8000-0000000001a1/frente.jpg'),
  2048::bigint,
  'tamanho vem do objeto no Storage'
);

-- ---------------------------------------------------------------------------
-- Coerência com outros fluxos (venda, vencimento de reserva)
-- ---------------------------------------------------------------------------

reset role;
-- Rotinas internas e outros fluxos: service_role.
select set_config('request.jwt.claims', '{"role":"service_role"}', true);

update gestor.business_assets set status = 'SOLD' where id = '00000000-0000-4000-8000-0000000001a1';
select is(
  (select row(inventory_status, stock_exit_date is not null)::text
   from gestor.app_vehicle_inventory where asset_id = '00000000-0000-4000-8000-0000000001a1'),
  '(VENDIDO,t)',
  'venda fecha a data de saída do estoque'
);
select throws_like(
  $$select gestor.command_update_vehicle_inventory_price(jsonb_build_object(
      'organizationId', '00000000-0000-4000-8000-0000000000a1',
      'assetId', '00000000-0000-4000-8000-0000000001a1',
      'listedPriceCents', 7000000))$$,
  '%vendido não aceita%',
  'veículo vendido não muda de preço'
);
update gestor.business_assets set status = 'AVAILABLE' where id = '00000000-0000-4000-8000-0000000001a1';
select is(
  (select stock_exit_date from gestor.vehicle_inventory where asset_id = '00000000-0000-4000-8000-0000000001a1'),
  null::date,
  'volta para disponível reabre o estoque'
);

update gestor.vehicle_inventory
set reserved_counterparty_id = '00000000-0000-4000-8000-0000000002a1',
    reserved_until = (timezone('America/Sao_Paulo', now()))::date - 1,
    reserved_at = now()
where asset_id = '00000000-0000-4000-8000-0000000001a1';
update gestor.business_assets set status = 'RESERVED' where id = '00000000-0000-4000-8000-0000000001a1';
select is(
  (select reservation_expired from gestor.app_vehicle_inventory where asset_id = '00000000-0000-4000-8000-0000000001a1'),
  true,
  'view marca reserva vencida'
);
select is(gestor_private.expire_vehicle_reservations(), 1, 'rotina libera reserva vencida');
select is(
  (select status from gestor.business_assets where id = '00000000-0000-4000-8000-0000000001a1'),
  'AVAILABLE',
  'ativo volta a AVAILABLE após o vencimento'
);
select is(
  (select count(*)::integer from gestor.asset_events
   where asset_id = '00000000-0000-4000-8000-0000000001a1'
     and metadata->>'kind' in ('INVENTORY_RESERVED', 'INVENTORY_RESERVATION_RELEASED',
                               'INVENTORY_PRICE_UPDATE', 'INVENTORY_RESERVATION_EXPIRED')),
  4,
  'reserva, liberação, preço e vencimento ficam no histórico do ativo'
);

update gestor.business_assets set status = 'MAINTENANCE' where id = '00000000-0000-4000-8000-0000000001a1';
select is(
  (select inventory_status from gestor.app_vehicle_inventory where asset_id = '00000000-0000-4000-8000-0000000001a1'),
  'MANUTENCAO',
  'status de estoque segue o status do ativo'
);

select * from finish();
rollback;
