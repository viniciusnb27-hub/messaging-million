-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/tests/123_rls_por_papel.test.sql
-- Frente I18 / L18: permissões por cargo e fila de integração só do servidor
-- (migration 202610200310_rls_por_papel). Prova que:
--   * nenhuma tabela deixa "qualquer membro" gravar direto, e a fila de
--     integração, a idempotência e o consentimento só aceitam o servidor;
--   * o padrão do Supabase (pg_default_acl) não dá mais acesso automático a
--     anon e authenticated em tabela nova do schema gestor;
--   * na Luto o vendedor vê só a própria carteira (o supervisor, a equipe),
--     os planos e as faturas dos próprios clientes; não vê saúde, mensagens,
--     fila de integração nem a carteira dos outros; tudo configurável em
--     organization_access_rules (pendente do cliente);
--   * empresa de veículos (como o Celomar) segue com a carteira inteira;
--   * a equipe da plataforma só lê dados de negócio com sessão de suporte
--     aberta pelo comando, com auditoria;
--   * a chave de idempotência é única por empresa.
--
-- Dados fictícios. Roda como postgres; o papel e o JWT de cada pessoa são
-- simulados com "set local role" e request.jwt.claims.
begin;
set local timezone to 'UTC';
select plan(51);

-- ---------------------------------------------------------------------------
-- Funções auxiliares (temporárias)
-- ---------------------------------------------------------------------------
create or replace function pg_temp.visible(q text) returns integer language plpgsql as $$
declare v integer;
begin
  execute format('select count(*)::integer from (%s) s', q) into v;
  return v;
exception when insufficient_privilege then
  return 0;
end $$;

create or replace function pg_temp.affected(q text) returns integer language plpgsql as $$
declare v integer;
begin
  execute q;
  get diagnostics v = row_count;
  return v;
exception when insufficient_privilege then
  return 0;
end $$;

grant execute on function pg_temp.visible(text), pg_temp.affected(text) to anon, authenticated;

create or replace function pg_temp.as_user(p_user text) returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims',
    json_build_object('sub', '12300000-0000-4000-8000-0000000000' || p_user, 'role', 'authenticated')::text, true);
end $$;
grant execute on function pg_temp.as_user(text) to authenticated;

-- ---------------------------------------------------------------------------
-- Estrutura
-- ---------------------------------------------------------------------------
select ok(
  (select c.relrowsecurity from pg_class c join pg_namespace n on n.oid = c.relnamespace
   where n.nspname = 'gestor' and c.relname = 'organization_access_rules'),
  'RLS ativa nas regras de acesso por empresa'
);
select is(
  (select coalesce(array_agg(tablename || ':' || policyname order by tablename, policyname), '{}'::text[])
   from pg_policies
   where schemaname = 'gestor'
     and cmd <> 'SELECT'
     and (coalesce(qual, '') ~ '^\(?app\.is_active_member\([a-z_.]+\)\)?$'
       or coalesce(with_check, '') ~ '^\(?app\.is_active_member\([a-z_.]+\)\)?$')),
  '{}'::text[],
  'nenhuma tabela deixa qualquer membro da empresa gravar direto'
);
select is(
  (select count(*)::integer from pg_policies
   where schemaname = 'gestor'
     and tablename in ('integration_inbox', 'integration_outbox', 'dead_letter_events', 'idempotency_keys',
       'telemedicine_provisioning_events', 'privacy_consents', 'external_references', 'number_sequences')
     and policyname <> 'gestor_deny_client_access'
     and cmd <> 'SELECT'),
  0,
  'fila de integração, eventos, idempotência, numeração e consentimento: escrita só pelo servidor'
);
select is(
  (select count(*)::integer from pg_policies
   where schemaname = 'gestor' and tablename = 'platform_support_sessions' and cmd in ('INSERT', 'ALL')),
  0,
  'sessão de suporte não é gravada direto (só pelo comando)'
);
select ok(
  exists (select 1 from pg_indexes where schemaname = 'gestor' and tablename = 'idempotency_keys'
          and indexdef ~ 'UNIQUE.*\(organization_id, scope, idempotency_key\)')
  and not exists (select 1 from pg_constraint where conname = 'idempotency_keys_scope_idempotency_key_key'),
  'chave de idempotência única por empresa (e a antiga, sem empresa, saiu)'
);
select is(
  (select count(*)::integer
   from pg_default_acl d
   join pg_namespace n on n.oid = d.defaclnamespace
   cross join lateral aclexplode(d.defaclacl) a
   where n.nspname = 'gestor'
     -- Só o dono das migrations (postgres): os padrões do supabase_admin são do Supabase e não mudam por migration.
     and d.defaclrole = (select oid from pg_roles where rolname = 'postgres')
     and a.grantee in ((select oid from pg_roles where rolname = 'anon'), (select oid from pg_roles where rolname = 'authenticated'))),
  0,
  'pg_default_acl do postgres no schema gestor não dá nada a anon nem a authenticated'
);
create table gestor.tabela_teste (id integer primary key);
select ok(
  not has_table_privilege('anon', 'gestor.tabela_teste', 'select')
  and not has_table_privilege('authenticated', 'gestor.tabela_teste', 'select')
  and not has_table_privilege('authenticated', 'gestor.tabela_teste', 'insert')
  and has_table_privilege('service_role', 'gestor.tabela_teste', 'select'),
  'tabela nova em gestor: sem acesso automático para anon e authenticated; servidor continua'
);
select ok(
  (select p.prosecdef from pg_proc p where p.oid = 'gestor.create_manual_customer_family(jsonb)'::regprocedure),
  'cadastro manual de família roda como SECURITY DEFINER (confere customers.write por dentro)'
);

-- ---------------------------------------------------------------------------
-- Dados (como postgres). L = planos (Luto), V = veículos (como o Celomar)
-- ---------------------------------------------------------------------------
insert into gestor.organizations (id, legal_name, trade_name, slug, timezone) values
  ('12300000-0000-4000-8000-0000000000a1', 'Luto Teste 123 Ltda', 'Luto 123', 'pgtap-123-luto', 'America/Sao_Paulo'),
  ('12300000-0000-4000-8000-0000000000a3', 'Veículos Teste 123 Ltda', 'Veículos 123', 'pgtap-123-veiculos', 'America/Sao_Paulo');
insert into gestor.platform_tenants (id, organization_id, slug, status) values
  ('12300000-0000-4000-8000-0000000000f1', '12300000-0000-4000-8000-0000000000a1', 'pgtap-123-luto', 'ACTIVE'),
  ('12300000-0000-4000-8000-0000000000f3', '12300000-0000-4000-8000-0000000000a3', 'pgtap-123-veiculos', 'ACTIVE');
insert into gestor.tenant_module_entitlements (tenant_id, organization_id, module_code, source) values
  ('12300000-0000-4000-8000-0000000000f1', '12300000-0000-4000-8000-0000000000a1', 'funeral_assistance', 'OVERRIDE'),
  ('12300000-0000-4000-8000-0000000000f1', '12300000-0000-4000-8000-0000000000a1', 'telemedicine', 'OVERRIDE'),
  ('12300000-0000-4000-8000-0000000000f3', '12300000-0000-4000-8000-0000000000a3', 'vehicle_sales', 'OVERRIDE');
select gestor_private.apply_default_tenant_roles('12300000-0000-4000-8000-0000000000a1');
select gestor_private.apply_default_tenant_roles('12300000-0000-4000-8000-0000000000a3');
select gestor_private.apply_funeral_telemedicine_template('12300000-0000-4000-8000-0000000000a1');

-- c1 vendedor A, c6 vendedor B, c5 supervisora de A, c2 financeiro, c3 dono,
-- c7 atendimento (L); c4 dono e c8 vendedor (V); c9 suporte da plataforma.
insert into auth.users (id, email) values
  ('12300000-0000-4000-8000-0000000000c1', 'vendedor.a.123@example.test'),
  ('12300000-0000-4000-8000-0000000000c2', 'financeiro.123@example.test'),
  ('12300000-0000-4000-8000-0000000000c3', 'dono.123@example.test'),
  ('12300000-0000-4000-8000-0000000000c4', 'dono.veiculos.123@example.test'),
  ('12300000-0000-4000-8000-0000000000c5', 'supervisora.123@example.test'),
  ('12300000-0000-4000-8000-0000000000c6', 'vendedor.b.123@example.test'),
  ('12300000-0000-4000-8000-0000000000c7', 'atendimento.123@example.test'),
  ('12300000-0000-4000-8000-0000000000c8', 'vendedor.veiculos.123@example.test'),
  ('12300000-0000-4000-8000-0000000000c9', 'suporte.123@example.test');
insert into gestor.profiles (id, full_name)
select u.id, u.email from auth.users u where u.email like '%.123@example.test'
on conflict (id) do nothing;
insert into gestor.organization_memberships (id, organization_id, profile_id) values
  ('12300000-0000-4000-8000-0000000000e1', '12300000-0000-4000-8000-0000000000a1', '12300000-0000-4000-8000-0000000000c1'),
  ('12300000-0000-4000-8000-0000000000e2', '12300000-0000-4000-8000-0000000000a1', '12300000-0000-4000-8000-0000000000c2'),
  ('12300000-0000-4000-8000-0000000000e3', '12300000-0000-4000-8000-0000000000a1', '12300000-0000-4000-8000-0000000000c3'),
  ('12300000-0000-4000-8000-0000000000e4', '12300000-0000-4000-8000-0000000000a3', '12300000-0000-4000-8000-0000000000c4'),
  ('12300000-0000-4000-8000-0000000000e5', '12300000-0000-4000-8000-0000000000a1', '12300000-0000-4000-8000-0000000000c5'),
  ('12300000-0000-4000-8000-0000000000e6', '12300000-0000-4000-8000-0000000000a1', '12300000-0000-4000-8000-0000000000c6'),
  ('12300000-0000-4000-8000-0000000000e7', '12300000-0000-4000-8000-0000000000a1', '12300000-0000-4000-8000-0000000000c7'),
  ('12300000-0000-4000-8000-0000000000e8', '12300000-0000-4000-8000-0000000000a3', '12300000-0000-4000-8000-0000000000c8')
on conflict (organization_id, profile_id) do nothing;
insert into gestor.membership_roles (membership_id, role_id)
select m.id, r.id
from (values
  ('12300000-0000-4000-8000-0000000000e1'::uuid, '12300000-0000-4000-8000-0000000000a1'::uuid, 'SELLER'),
  ('12300000-0000-4000-8000-0000000000e2'::uuid, '12300000-0000-4000-8000-0000000000a1'::uuid, 'FINANCE'),
  ('12300000-0000-4000-8000-0000000000e3'::uuid, '12300000-0000-4000-8000-0000000000a1'::uuid, 'OWNER'),
  ('12300000-0000-4000-8000-0000000000e4'::uuid, '12300000-0000-4000-8000-0000000000a3'::uuid, 'OWNER'),
  ('12300000-0000-4000-8000-0000000000e5'::uuid, '12300000-0000-4000-8000-0000000000a1'::uuid, 'SELLER'),
  ('12300000-0000-4000-8000-0000000000e6'::uuid, '12300000-0000-4000-8000-0000000000a1'::uuid, 'SELLER'),
  ('12300000-0000-4000-8000-0000000000e7'::uuid, '12300000-0000-4000-8000-0000000000a1'::uuid, 'SERVICE'),
  ('12300000-0000-4000-8000-0000000000e8'::uuid, '12300000-0000-4000-8000-0000000000a3'::uuid, 'SELLER')
) as m(id, org, code)
join gestor.roles r on r.organization_id = m.org and r.code = m.code;
insert into gestor.platform_members (profile_id, role) values ('12300000-0000-4000-8000-0000000000c9', 'SUPPORT');

-- Pessoas: titulares A (carteira do vendedor A), B (vendedor B), V (veículos),
-- e as pessoas dos vendedores.
insert into gestor.people (id, organization_id, full_name, status) values
  ('12300000-0000-4000-8000-0000000000b1', '12300000-0000-4000-8000-0000000000a1', 'Titular A 123', 'ACTIVE'),
  ('12300000-0000-4000-8000-0000000000b2', '12300000-0000-4000-8000-0000000000a1', 'Titular B 123', 'ACTIVE'),
  ('12300000-0000-4000-8000-0000000000b3', '12300000-0000-4000-8000-0000000000a3', 'Cliente V 123', 'ACTIVE'),
  ('12300000-0000-4000-8000-0000000000b5', '12300000-0000-4000-8000-0000000000a1', 'Vendedor A 123', 'ACTIVE'),
  ('12300000-0000-4000-8000-0000000000b6', '12300000-0000-4000-8000-0000000000a1', 'Vendedor B 123', 'ACTIVE'),
  ('12300000-0000-4000-8000-0000000000b7', '12300000-0000-4000-8000-0000000000a1', 'Supervisora 123', 'ACTIVE'),
  ('12300000-0000-4000-8000-0000000000b8', '12300000-0000-4000-8000-0000000000a3', 'Vendedor V 123', 'ACTIVE');
insert into gestor.households (id, organization_id, display_name, primary_person_id) values
  ('12300000-0000-4000-8000-0000000001f1', '12300000-0000-4000-8000-0000000000a1', 'Família A 123', '12300000-0000-4000-8000-0000000000b1'),
  ('12300000-0000-4000-8000-0000000001f2', '12300000-0000-4000-8000-0000000000a1', 'Família B 123', '12300000-0000-4000-8000-0000000000b2'),
  ('12300000-0000-4000-8000-0000000001f3', '12300000-0000-4000-8000-0000000000a3', 'Família V 123', '12300000-0000-4000-8000-0000000000b3');
insert into gestor.household_members (household_id, person_id, relationship, is_primary) values
  ('12300000-0000-4000-8000-0000000001f1', '12300000-0000-4000-8000-0000000000b1', 'TITULAR', true),
  ('12300000-0000-4000-8000-0000000001f2', '12300000-0000-4000-8000-0000000000b2', 'TITULAR', true),
  ('12300000-0000-4000-8000-0000000001f3', '12300000-0000-4000-8000-0000000000b3', 'TITULAR', true);

insert into gestor.employees (id, organization_id, membership_id, person_id) values
  ('12300000-0000-4000-8000-0000000000d1', '12300000-0000-4000-8000-0000000000a1', '12300000-0000-4000-8000-0000000000e1', '12300000-0000-4000-8000-0000000000b5'),
  ('12300000-0000-4000-8000-0000000000d5', '12300000-0000-4000-8000-0000000000a1', '12300000-0000-4000-8000-0000000000e5', '12300000-0000-4000-8000-0000000000b7'),
  ('12300000-0000-4000-8000-0000000000d6', '12300000-0000-4000-8000-0000000000a1', '12300000-0000-4000-8000-0000000000e6', '12300000-0000-4000-8000-0000000000b6'),
  ('12300000-0000-4000-8000-0000000000d8', '12300000-0000-4000-8000-0000000000a3', '12300000-0000-4000-8000-0000000000e8', '12300000-0000-4000-8000-0000000000b8');
insert into gestor.sellers (id, organization_id, employee_id, referral_code, status, team_role) values
  ('12300000-0000-4000-8000-000000000055', '12300000-0000-4000-8000-0000000000a1', '12300000-0000-4000-8000-0000000000d5', 'PGTAP-123-SUP', 'ACTIVE', 'SUPERVISOR'),
  ('12300000-0000-4000-8000-000000000056', '12300000-0000-4000-8000-0000000000a1', '12300000-0000-4000-8000-0000000000d6', 'PGTAP-123-B', 'ACTIVE', 'SELLER'),
  ('12300000-0000-4000-8000-000000000058', '12300000-0000-4000-8000-0000000000a3', '12300000-0000-4000-8000-0000000000d8', 'PGTAP-123-V', 'ACTIVE', 'SELLER');
insert into gestor.sellers (id, organization_id, employee_id, referral_code, status, team_role, supervisor_seller_id) values
  ('12300000-0000-4000-8000-000000000051', '12300000-0000-4000-8000-0000000000a1', '12300000-0000-4000-8000-0000000000d1', 'PGTAP-123-A', 'ACTIVE', 'SELLER',
   '12300000-0000-4000-8000-000000000055');

insert into gestor.customer_accounts (id, organization_id, account_kind, household_id, display_name, owner_seller_id) values
  ('12300000-0000-4000-8000-0000000002a1', '12300000-0000-4000-8000-0000000000a1', 'HOUSEHOLD', '12300000-0000-4000-8000-0000000001f1', 'Família A 123', '12300000-0000-4000-8000-000000000051'),
  ('12300000-0000-4000-8000-0000000002a2', '12300000-0000-4000-8000-0000000000a1', 'HOUSEHOLD', '12300000-0000-4000-8000-0000000001f2', 'Família B 123', '12300000-0000-4000-8000-000000000056'),
  ('12300000-0000-4000-8000-0000000002a3', '12300000-0000-4000-8000-0000000000a3', 'HOUSEHOLD', '12300000-0000-4000-8000-0000000001f3', 'Família V 123', null);

-- Pedido do vendedor B e faturas das duas famílias.
insert into gestor.orders (id, organization_id, household_id, seller_id, offer_id, number, pricing_snapshot,
    total_first_cycle_cents, recurring_total_cents)
select '12300000-0000-4000-8000-0000000003b2', '12300000-0000-4000-8000-0000000000a1', '12300000-0000-4000-8000-0000000001f2',
  '12300000-0000-4000-8000-000000000056', o.id, 'PGT123-PED-B', '{}'::jsonb, 100, 100
from gestor.offers o where o.organization_id = '12300000-0000-4000-8000-0000000000a1' limit 1;
insert into gestor.invoices (id, organization_id, household_id, number, issue_date, due_date, subtotal_cents, total_cents) values
  ('12300000-0000-4000-8000-0000000004a1', '12300000-0000-4000-8000-0000000000a1', '12300000-0000-4000-8000-0000000001f1', 'PGT123-FAT-A', current_date, current_date + 10, 100, 100),
  ('12300000-0000-4000-8000-0000000004a2', '12300000-0000-4000-8000-0000000000a1', '12300000-0000-4000-8000-0000000001f2', 'PGT123-FAT-B', current_date, current_date + 10, 100, 100);
insert into gestor.integration_inbox (organization_id, provider, event_id, event_type, payload) values
  ('12300000-0000-4000-8000-0000000000a1', 'ASAAS', 'pgtap-123-evt-1', 'PAYMENT_CONFIRMED', '{}'::jsonb);

-- ---------------------------------------------------------------------------
-- Vendedor A (Luto, carteira própria por padrão)
-- ---------------------------------------------------------------------------
set local role authenticated;
select pg_temp.as_user('c1');
select is(gestor_private.portfolio_scope('12300000-0000-4000-8000-0000000000a1'), 'OWN',
  'na Luto o vendedor fica com a carteira própria por padrão');
select is(
  pg_temp.visible($$select 1 from gestor.people where id in ('12300000-0000-4000-8000-0000000000b1', '12300000-0000-4000-8000-0000000000b2')$$)
  || '/' || pg_temp.visible($$select 1 from gestor.people where id = '12300000-0000-4000-8000-0000000000b1'$$),
  '1/1',
  'vendedor vê o titular da própria carteira e não o do colega'
);
select is(
  pg_temp.visible($$select 1 from gestor.households where organization_id = '12300000-0000-4000-8000-0000000000a1'$$)
  + pg_temp.visible($$select 1 from gestor.household_members where household_id = '12300000-0000-4000-8000-0000000001f2'$$),
  1,
  'vendedor vê só a própria família (nem a família nem os membros do colega)'
);
select is(
  pg_temp.visible($$select 1 from gestor.customer_accounts where organization_id = '12300000-0000-4000-8000-0000000000a1'$$),
  1,
  'vendedor vê só a conta de cliente da própria carteira'
);
select is(pg_temp.visible($$select 1 from gestor.orders where id = '12300000-0000-4000-8000-0000000003b2'$$), 0,
  'vendedor não vê a venda do colega');
select is(
  pg_temp.visible($$select 1 from gestor.invoices where id = '12300000-0000-4000-8000-0000000004a1'$$)
  || '/' || pg_temp.visible($$select 1 from gestor.invoices where id = '12300000-0000-4000-8000-0000000004a2'$$),
  '1/0',
  'vendedor vê a fatura do próprio cliente e não a do cliente do colega'
);
select ok(
  pg_temp.visible($$select 1 from gestor.products where organization_id = '12300000-0000-4000-8000-0000000000a1'$$) > 0
  and pg_temp.visible($$select 1 from gestor.offers where organization_id = '12300000-0000-4000-8000-0000000000a1'$$) > 0,
  'vendedor vê os planos (produtos e ofertas)'
);
select ok(
  not gestor_private.can_read_telemedicine('12300000-0000-4000-8000-0000000000a1')
  and not gestor_private.can_read_assistance('12300000-0000-4000-8000-0000000000a1')
  and not gestor_private.can_read_finance('12300000-0000-4000-8000-0000000000a1'),
  'vendedor sem leitura de saúde, óbito e financeiro'
);
select is(
  pg_temp.visible('select 1 from gestor.integration_inbox')
  + pg_temp.visible('select 1 from gestor.notification_messages')
  + pg_temp.visible('select 1 from gestor.charges')
  + pg_temp.visible('select 1 from gestor.import_rows'),
  0,
  'vendedor não lê fila de integração, mensagens, cobranças nem planilhas de importação'
);
select throws_ok(
  $$insert into gestor.orders (organization_id, household_id, seller_id, offer_id, number, pricing_snapshot,
      total_first_cycle_cents, recurring_total_cents)
    select '12300000-0000-4000-8000-0000000000a1', '12300000-0000-4000-8000-0000000001f1',
      '12300000-0000-4000-8000-000000000051', o.id, 'PGT123-PED-FALSO', '{}'::jsonb, 1, 1
    from gestor.offers o where o.organization_id = '12300000-0000-4000-8000-0000000000a1' limit 1$$,
  '42501', null, 'vendedor não grava pedido direto (só pela venda do servidor)'
);
select throws_ok(
  $$insert into gestor.sales_attributions (organization_id, order_id, seller_id, attribution_type, source)
    values ('12300000-0000-4000-8000-0000000000a1', '12300000-0000-4000-8000-0000000003b2',
      '12300000-0000-4000-8000-000000000051', 'PARTNER', 'MANUAL')$$,
  '42501', null, 'vendedor não se põe na venda do colega (atribuição é base da comissão)'
);
select throws_ok(
  $$insert into gestor.privacy_consents (organization_id, person_id, consent_type, version, status, legal_basis)
    values ('12300000-0000-4000-8000-0000000000a1', '12300000-0000-4000-8000-0000000000b1', 'LGPD', 'v1', 'GRANTED', 'CONSENT')$$,
  '42501', null, 'vendedor não forja consentimento de privacidade'
);
select throws_ok(
  $$insert into gestor.integration_inbox (organization_id, provider, event_id, event_type, payload)
    values ('12300000-0000-4000-8000-0000000000a1', 'ASAAS', 'pgtap-123-falso', 'PAYMENT_CONFIRMED',
      '{"payment":{"id":"pay_falso"}}'::jsonb)$$,
  '42501', null, 'vendedor não injeta "pagamento confirmado" na fila de entrada'
);
select throws_ok(
  $$insert into gestor.subscriptions (organization_id, order_item_id, contract_id, household_id, product_id,
      product_version_id, product_code, snapshot)
    values ('12300000-0000-4000-8000-0000000000a1', gen_random_uuid(), gen_random_uuid(),
      '12300000-0000-4000-8000-0000000001f1', gen_random_uuid(), gen_random_uuid(), 'FUNERAL', '{}'::jsonb)$$,
  '42501', null, 'vendedor não cria assinatura direto'
);
select is(
  pg_temp.affected($$update gestor.people set full_name = 'Alterado 123' where id = '12300000-0000-4000-8000-0000000000b2'$$)
  || '/' || pg_temp.affected($$update gestor.people set preferred_name = 'Titular A' where id = '12300000-0000-4000-8000-0000000000b1'$$),
  '0/1',
  'vendedor altera o cadastro do próprio cliente e não o do cliente do colega'
);
select is(
  pg_temp.affected($$update gestor.products set name = 'Plano alterado' where organization_id = '12300000-0000-4000-8000-0000000000a1'$$),
  0,
  'vendedor não altera o catálogo de planos'
);
select lives_ok(
  $$insert into gestor.people (organization_id, full_name) values ('12300000-0000-4000-8000-0000000000a1', 'Cliente Novo 123')$$,
  'vendedor continua cadastrando pessoa (customers.write)'
);

-- Supervisora: vê a equipe (vendedor A), não o vendedor B.
select pg_temp.as_user('c5');
select is(
  gestor_private.portfolio_scope('12300000-0000-4000-8000-0000000000a1')
  || ':' || pg_temp.visible($$select 1 from gestor.households where organization_id = '12300000-0000-4000-8000-0000000000a1'$$),
  'TEAM:1',
  'supervisora vê a carteira da equipe e não a de fora da equipe'
);

-- Financeiro e atendimento: carteira inteira.
select pg_temp.as_user('c2');
select is(
  pg_temp.visible($$select 1 from gestor.invoices where organization_id = '12300000-0000-4000-8000-0000000000a1'$$)
  + pg_temp.visible($$select 1 from gestor.households where organization_id = '12300000-0000-4000-8000-0000000000a1'$$),
  4,
  'financeiro vê todas as faturas e famílias'
);
select pg_temp.as_user('c7');
select ok(
  gestor_private.can_read_telemedicine('12300000-0000-4000-8000-0000000000a1')
  and pg_temp.visible($$select 1 from gestor.households where organization_id = '12300000-0000-4000-8000-0000000000a1'$$) = 2,
  'atendimento lê telemedicina e todas as famílias'
);

-- ---------------------------------------------------------------------------
-- Configuração (pendente do cliente): só o dono muda
-- ---------------------------------------------------------------------------
select pg_temp.as_user('c1');
select throws_ok(
  $$insert into gestor.organization_access_rules (organization_id, seller_portfolio_scope)
    values ('12300000-0000-4000-8000-0000000000a1', 'ALL')$$,
  '42501', null, 'vendedor não muda a regra de acesso'
);
select pg_temp.as_user('c3');
select lives_ok(
  $$insert into gestor.organization_access_rules (organization_id, seller_sees_own_billing)
    values ('12300000-0000-4000-8000-0000000000a1', false)$$,
  'dono grava a regra de acesso da empresa'
);
select pg_temp.as_user('c1');
select is(pg_temp.visible($$select 1 from gestor.invoices where organization_id = '12300000-0000-4000-8000-0000000000a1'$$), 0,
  'com seller_sees_own_billing = false o vendedor não vê nem as faturas dos próprios clientes');
select pg_temp.as_user('c3');
select is(
  pg_temp.affected($$update gestor.organization_access_rules set seller_portfolio_scope = 'ALL'
    where organization_id = '12300000-0000-4000-8000-0000000000a1'$$),
  1,
  'dono troca a carteira do vendedor para a empresa inteira'
);
select pg_temp.as_user('c1');
select is(pg_temp.visible($$select 1 from gestor.households where organization_id = '12300000-0000-4000-8000-0000000000a1'$$), 2,
  'com seller_portfolio_scope = ALL o vendedor vê todas as famílias');

-- Empresa de veículos (sem módulo da Luto): carteira inteira, como antes.
select pg_temp.as_user('c8');
select is(
  gestor_private.portfolio_scope('12300000-0000-4000-8000-0000000000a3')
  || ':' || pg_temp.visible($$select 1 from gestor.households where organization_id = '12300000-0000-4000-8000-0000000000a3'$$)
  || ':' || pg_temp.visible($$select 1 from gestor.households where organization_id = '12300000-0000-4000-8000-0000000000a1'$$),
  'ALL:1:0',
  'vendedor da empresa de veículos vê a carteira dela inteira e nada da Luto'
);
select pg_temp.as_user('c4');
select is(
  pg_temp.visible($$select 1 from gestor.customer_accounts where organization_id = '12300000-0000-4000-8000-0000000000a3'$$),
  1,
  'dono da empresa de veículos continua vendo os clientes dele'
);

-- ---------------------------------------------------------------------------
-- Equipe da plataforma: só com sessão de suporte
-- ---------------------------------------------------------------------------
select pg_temp.as_user('c9');
select is(
  pg_temp.visible($$select 1 from gestor.customer_accounts where organization_id = '12300000-0000-4000-8000-0000000000a1'$$)
  + pg_temp.visible($$select 1 from gestor.invoices where organization_id = '12300000-0000-4000-8000-0000000000a1'$$)
  + pg_temp.visible($$select 1 from gestor.billing_agreements$$),
  0,
  'suporte da plataforma sem sessão não lê clientes nem cobrança da empresa'
);
select ok(
  pg_temp.visible($$select 1 from gestor.tenant_module_entitlements where organization_id = '12300000-0000-4000-8000-0000000000a1'$$) > 0,
  'suporte continua lendo o controle da plataforma (módulos da empresa)'
);
select throws_ok(
  $$insert into gestor.platform_support_sessions (platform_member_id, tenant_id, reason, scope, status, starts_at, expires_at)
    select pm.id, '12300000-0000-4000-8000-0000000000f1', 'Sessão gravada direto', array['READ'], 'ACTIVE', now(), now() + interval '1 hour'
    from gestor.platform_members pm where pm.profile_id = '12300000-0000-4000-8000-0000000000c9'$$,
  '42501', null, 'sessão de suporte não é gravada direto pela API'
);
select throws_ok(
  $$select gestor.command_open_support_session('{"tenantSlug":"pgtap-123-luto","reason":"curto"}')$$,
  '22023', null, 'sessão de suporte exige motivo'
);
select ok(
  (gestor.command_open_support_session(
    '{"tenantSlug":"pgtap-123-luto","reason":"Chamado de teste 123: conferir a cobrança da família A","durationMinutes":30}'
  ))->>'sessionId' is not null,
  'suporte abre sessão de suporte com motivo e prazo'
);
select is(
  pg_temp.visible($$select 1 from gestor.customer_accounts where organization_id = '12300000-0000-4000-8000-0000000000a1'$$)
  + pg_temp.visible($$select 1 from gestor.invoices where organization_id = '12300000-0000-4000-8000-0000000000a1'$$),
  4,
  'com a sessão aberta o suporte lê clientes e faturas da empresa'
);
select is(
  pg_temp.visible($$select 1 from gestor.customer_accounts where organization_id = '12300000-0000-4000-8000-0000000000a3'$$),
  0,
  'a sessão vale só para a empresa dela'
);
select is(
  pg_temp.affected($$update gestor.invoices set status = 'CANCELLED' where organization_id = '12300000-0000-4000-8000-0000000000a1'$$),
  0,
  'sessão de suporte é só leitura'
);
reset role;
select ok(
  exists (select 1 from gestor.audit_logs where table_name = 'platform_support_sessions'
          and organization_id = '12300000-0000-4000-8000-0000000000a1'
          and actor_profile_id = '12300000-0000-4000-8000-0000000000c9' and operation = 'INSERT')
  and exists (select 1 from gestor.platform_support_actions where organization_id = '12300000-0000-4000-8000-0000000000a1'
          and performed_by = '12300000-0000-4000-8000-0000000000c9' and action_type = 'IMPERSONATE_READONLY'),
  'abertura da sessão fica no audit_logs e nas ações de suporte'
);
set local role authenticated;
select pg_temp.as_user('c9');
select is(
  (gestor.command_close_support_session(jsonb_build_object('sessionId',
    (select s.id from gestor.platform_support_sessions s where s.tenant_id = '12300000-0000-4000-8000-0000000000f1'
     order by s.created_at desc limit 1))))->>'status',
  'REVOKED',
  'suporte encerra a sessão'
);
select is(
  pg_temp.visible($$select 1 from gestor.customer_accounts where organization_id = '12300000-0000-4000-8000-0000000000a1'$$),
  0,
  'sessão encerrada: o suporte volta a não ler os dados da empresa'
);
select pg_temp.as_user('c1');
select throws_ok(
  $$select gestor.command_open_support_session('{"tenantSlug":"pgtap-123-luto","reason":"Vendedor tentando abrir suporte"}')$$,
  '42501', null, 'quem não é da equipe da plataforma não abre sessão de suporte'
);

-- ---------------------------------------------------------------------------
-- Chave de idempotência por empresa (como o servidor)
-- ---------------------------------------------------------------------------
reset role;
set local request.jwt.claims to '{"role":"service_role"}';
select lives_ok(
  $$select gestor_private.save_idempotent_response('12300000-0000-4000-8000-0000000000a1', 'asset:pgtap_123', 'pgtap-123-chave',
      '{"organizationId":"12300000-0000-4000-8000-0000000000a1","x":1}', '{"empresa":"L"}');
    select gestor_private.save_idempotent_response('12300000-0000-4000-8000-0000000000a3', 'asset:pgtap_123', 'pgtap-123-chave',
      '{"organizationId":"12300000-0000-4000-8000-0000000000a3","x":1}', '{"empresa":"V"}')$$,
  'a mesma chave e o mesmo escopo valem em duas empresas'
);
select is(
  gestor_private.get_idempotent_response('asset:pgtap_123', 'pgtap-123-chave',
    '{"organizationId":"12300000-0000-4000-8000-0000000000a3","x":1}')->>'empresa',
  'V',
  'cada empresa recebe a própria resposta guardada'
);
select throws_ok(
  $$select gestor_private.save_idempotent_response('12300000-0000-4000-8000-0000000000a3', 'asset:pgtap_123', 'pgtap-123-chave',
      '{"organizationId":"12300000-0000-4000-8000-0000000000a3","x":2}', '{"empresa":"V2"}')$$,
  'P0001', null, 'chave repetida com outro pedido na mesma empresa é recusada'
);
-- Usuário do Celomar (c4) repetindo o pedido exato da Luto com a chave dela.
select pg_temp.as_user('c4');
select throws_ok(
  $$select gestor_private.get_idempotent_response('asset:pgtap_123', 'pgtap-123-chave',
      '{"organizationId":"12300000-0000-4000-8000-0000000000a1","x":1}')$$,
  '42501', null, 'resposta guardada de outra empresa não é devolvida a quem não é membro dela'
);
set local request.jwt.claims to '';

select * from finish();
rollback;
