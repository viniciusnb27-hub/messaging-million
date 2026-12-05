-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/tests/020_counterparty_address.test.sql
-- Frente 26: endereço e CNH no cadastro de cliente e registro de acesso aos
-- dados completos do contrato (migration 202610170020).
begin;
select plan(21);

-- ---------------------------------------------------------------------------
-- Fixtures: organização A (operador com assets.read e customers.write) e
-- organização B (operador sem permissão nenhuma em A).
-- ---------------------------------------------------------------------------
insert into auth.users (id, email) values
  ('c0c0c0c0-0000-4000-8000-0000000000a1', 'operador-a@example.test'),
  ('c0c0c0c0-0000-4000-8000-0000000000b1', 'operador-b@example.test')
on conflict (id) do nothing;
insert into gestor.profiles (id, full_name) values
  ('c0c0c0c0-0000-4000-8000-0000000000a1', 'Operador A'),
  ('c0c0c0c0-0000-4000-8000-0000000000b1', 'Operador B')
on conflict (id) do nothing;
insert into gestor.organizations (id, legal_name, trade_name, slug) values
  ('c0c0c0c0-0000-4000-8000-00000000000a', 'Revenda A Ltda', 'Revenda A', 'revenda-a-endereco'),
  ('c0c0c0c0-0000-4000-8000-00000000000b', 'Revenda B Ltda', 'Revenda B', 'revenda-b-endereco');
insert into gestor.permissions (code, description) values
  ('assets.read', 'Ler ativos'), ('customers.write', 'Gravar clientes')
on conflict (code) do nothing;
insert into gestor.roles (id, organization_id, code, name) values
  ('c0c0c0c0-0000-4000-8000-0000000000c1', 'c0c0c0c0-0000-4000-8000-00000000000a', 'TESTE_ENDERECO', 'Teste'),
  ('c0c0c0c0-0000-4000-8000-0000000000c2', 'c0c0c0c0-0000-4000-8000-00000000000b', 'TESTE_VAZIO', 'Vazio');
insert into gestor.role_permissions (role_id, permission_id)
select 'c0c0c0c0-0000-4000-8000-0000000000c1', id
from gestor.permissions where code in ('assets.read', 'customers.write');
insert into gestor.organization_memberships (id, organization_id, profile_id) values
  ('c0c0c0c0-0000-4000-8000-0000000000d1', 'c0c0c0c0-0000-4000-8000-00000000000a', 'c0c0c0c0-0000-4000-8000-0000000000a1'),
  ('c0c0c0c0-0000-4000-8000-0000000000d2', 'c0c0c0c0-0000-4000-8000-00000000000b', 'c0c0c0c0-0000-4000-8000-0000000000b1');
insert into gestor.membership_roles (membership_id, role_id) values
  ('c0c0c0c0-0000-4000-8000-0000000000d1', 'c0c0c0c0-0000-4000-8000-0000000000c1'),
  ('c0c0c0c0-0000-4000-8000-0000000000d2', 'c0c0c0c0-0000-4000-8000-0000000000c2');

create temp table base_input as
select jsonb_build_object(
  'organizationId', 'c0c0c0c0-0000-4000-8000-00000000000a',
  'partyType', 'PERSON', 'identifierType', 'CPF',
  'identifierHash', 'hash-cpf-endereco', 'identifierLast4', '8900',
  'displayName', 'Cliente Endereço', 'encryptedPrivateData', 'v1.iv.cpf'
) as input;
grant all on base_input to public;

-- ---------------------------------------------------------------------------
-- Colunas
-- ---------------------------------------------------------------------------
select has_column('gestor', 'counterparties', 'postal_code', 'counterparties.postal_code');
select has_column('gestor', 'counterparties', 'district', 'counterparties.district');
select has_column('gestor', 'counterparties', 'driver_license_ciphertext', 'counterparties.driver_license_ciphertext');

-- ---------------------------------------------------------------------------
-- command_upsert_counterparty com endereço e CNH (backend)
-- ---------------------------------------------------------------------------
select set_config('request.jwt.claims', '{"role":"service_role"}', true);

create temp table upserted as
select gestor.command_upsert_counterparty((select input from base_input) || jsonb_build_object(
  'idempotencyKey', 'endereco-teste-0001',
  'postalCode', '01310-100', 'street', ' Av. Paulista ', 'number', '1000',
  'complement', 'ap 1', 'district', 'Bela Vista', 'city', 'São Paulo', 'state', 'sp',
  'driverLicenseHash', 'hash-cnh', 'driverLicenseLast4', '1234',
  'driverLicenseCiphertext', 'v1.iv.cnh'
)) as result;
grant all on upserted to public;

select is(
  (select postal_code || '|' || street || '|' || state from gestor.counterparties
   where id = (select (result->>'counterpartyId')::uuid from upserted)),
  '01310100|Av. Paulista|SP',
  'CEP só com dígitos, rua sem espaços e UF em maiúsculas'
);
select is(
  (select driver_license_last4 || '|' || driver_license_ciphertext from gestor.counterparties
   where id = (select (result->>'counterpartyId')::uuid from upserted)),
  '1234|v1.iv.cnh',
  'CNH gravada cifrada, com final de 4 dígitos'
);

select lives_ok(
  $$select gestor.command_upsert_counterparty((select input from base_input)
    || '{"idempotencyKey":"endereco-teste-0002"}'::jsonb)$$,
  'upsert sem endereço nem CNH'
);
select is(
  (select street || '|' || driver_license_hash from gestor.counterparties
   where id = (select (result->>'counterpartyId')::uuid from upserted)),
  'Av. Paulista|hash-cnh',
  'sem endereço nem CNH no input, mantém os gravados'
);

select lives_ok(
  $$select gestor.command_upsert_counterparty((select input from base_input)
    || '{"idempotencyKey":"endereco-teste-0003","street":"Rua Nova","city":"Santos","state":"SP"}'::jsonb)$$,
  'upsert com endereço novo'
);
select is(
  (select street || '|' || city || '|' || coalesce(postal_code, 'null') || '|' || coalesce(complement, 'null')
   from gestor.counterparties
   where id = (select (result->>'counterpartyId')::uuid from upserted)),
  'Rua Nova|Santos|null|null',
  'endereço novo substitui o anterior inteiro'
);

select throws_ok(
  $$select gestor.command_upsert_counterparty((select input from base_input)
    || '{"idempotencyKey":"endereco-teste-0004","street":"Rua","city":"X","state":"S1"}'::jsonb)$$,
  '22023', null, 'UF inválida é rejeitada'
);
select throws_ok(
  $$select gestor.command_upsert_counterparty((select input from base_input)
    || '{"idempotencyKey":"endereco-teste-0005","postalCode":"01310100"}'::jsonb)$$,
  '22023', null, 'endereço sem rua, cidade e UF é rejeitado'
);
select throws_ok(
  $$select gestor.command_upsert_counterparty((select input from base_input)
    || '{"idempotencyKey":"endereco-teste-0006","driverLicenseHash":"h"}'::jsonb)$$,
  '22023', null, 'CNH sem final e sem cifra é rejeitada'
);
select throws_ok(
  $$update gestor.counterparties set state = 'sp' where identifier_hash = 'hash-cpf-endereco'$$,
  '23514', null, 'constraint impede UF fora do formato'
);

-- Operador com customers.write grava pelo próprio JWT.
select set_config('request.jwt.claims',
  '{"sub":"c0c0c0c0-0000-4000-8000-0000000000a1","role":"authenticated"}', true);
select lives_ok(
  $$select gestor.command_upsert_counterparty((select input from base_input) || jsonb_build_object(
    'idempotencyKey', 'endereco-teste-0007', 'identifierHash', 'hash-cpf-endereco-2',
    'identifierLast4', '1111', 'street', 'Rua U', 'city', 'Campinas', 'state', 'SP'))$$,
  'operador com customers.write grava endereço'
);

-- ---------------------------------------------------------------------------
-- command_record_contract_data_access
-- ---------------------------------------------------------------------------
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
insert into gestor.business_assets (id, organization_id, code, asset_type, name)
values ('c0c0c0c0-0000-4000-8000-0000000000e1', 'c0c0c0c0-0000-4000-8000-00000000000a', 'VEI-ENDERECO-1', 'VEHICLE', 'Carro');
insert into gestor.asset_agreements (id, organization_id, number, agreement_type, asset_id, counterparty_id)
values (
  'c0c0c0c0-0000-4000-8000-0000000000f1', 'c0c0c0c0-0000-4000-8000-00000000000a', 'VS-ENDERECO-1',
  'VEHICLE_SALE', 'c0c0c0c0-0000-4000-8000-0000000000e1',
  (select (result->>'counterpartyId')::uuid from upserted)
);

select set_config('request.jwt.claims',
  '{"sub":"c0c0c0c0-0000-4000-8000-0000000000a1","role":"authenticated"}', true);
select is(
  gestor.command_record_contract_data_access(
    '{"agreementId":"c0c0c0c0-0000-4000-8000-0000000000f1","requestId":"req-endereco"}'::jsonb
  )->>'organizationId',
  'c0c0c0c0-0000-4000-8000-00000000000a',
  'operador com assets.read recebe a organização do acordo'
);
select is(
  (select count(*)::integer from gestor.audit_logs
   where source = 'CONTRACT_DATA' and operation = 'EXPORT'
     and record_id = 'c0c0c0c0-0000-4000-8000-0000000000f1'
     and request_id = 'req-endereco'
     and actor_profile_id = 'c0c0c0c0-0000-4000-8000-0000000000a1'),
  1,
  'acesso aos dados completos fica na auditoria'
);

select set_config('request.jwt.claims',
  '{"sub":"c0c0c0c0-0000-4000-8000-0000000000b1","role":"authenticated"}', true);
select throws_ok(
  $$select gestor.command_record_contract_data_access('{"agreementId":"c0c0c0c0-0000-4000-8000-0000000000f1"}'::jsonb)$$,
  '42501', null, 'operador de outra organização é barrado'
);
select throws_ok(
  $$select gestor.command_record_contract_data_access(jsonb_build_object('agreementId', gen_random_uuid()))$$,
  '42501', null, 'acordo inexistente dá o mesmo erro de permissão'
);
select throws_ok(
  $$select gestor.command_record_contract_data_access('{"agreementId":"x"}'::jsonb)$$,
  '22023', null, 'agreementId precisa ser uuid'
);
select set_config('request.jwt.claims', '', true);
select throws_ok(
  $$select gestor.command_record_contract_data_access('{"agreementId":"c0c0c0c0-0000-4000-8000-0000000000f1"}'::jsonb)$$,
  '42501', null, 'sem JWT é barrado'
);
select is(
  (select count(*)::integer from gestor.audit_logs
   where source = 'CONTRACT_DATA' and record_id = 'c0c0c0c0-0000-4000-8000-0000000000f1'),
  1,
  'tentativas barradas não viram acesso auditado'
);

select * from finish();
rollback;
