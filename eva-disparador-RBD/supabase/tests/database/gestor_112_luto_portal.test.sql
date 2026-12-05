-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/tests/112_luto_portal.test.sql
-- L32: portal do cliente real (lado da família) da Luto Cruzeiro do Sul.
--
-- O titular entra pelo mesmo caminho da segunda via (CPF + código) e recebe
-- uma sessão curta em public_payment_sessions. A Edge Function calcula o hash
-- do token e chama as funções do portal como service_role. Prova que:
--   * só o servidor executa as funções (anon e authenticated não);
--   * sessão vencida, revogada, desconhecida ou malformada não abre nada;
--   * empresa só de veículos (Celomar) não usa o portal da família;
--   * a família vê o próprio plano, a carência de cada benefício, os
--     dependentes, as mensalidades, o contrato e a telemedicina;
--   * nada de outra família da mesma empresa nem de outra empresa vaza
--     (visão geral, PDF do contrato e link da telemedicina).
--
-- Dados fictícios. Roda como postgres; o papel do servidor é simulado com
-- "set local role service_role".
begin;
set local timezone to 'UTC';
select plan(69);

-- ---------------------------------------------------------------------------
-- Estrutura e privilégios
-- ---------------------------------------------------------------------------
select has_function('gestor', 'family_portal_overview', array['text', 'text', 'text'], 'visão geral do portal existe');
select has_function('gestor', 'family_portal_contract_document', array['text', 'uuid', 'text', 'text'], 'documento do contrato existe');
select has_function('gestor', 'family_portal_telemedicine_access', array['text', 'uuid', 'text', 'text'], 'acesso à telemedicina existe');
select is_definer('gestor', 'family_portal_overview', array['text', 'text', 'text'], 'visão geral roda como SECURITY DEFINER');
select is_definer('gestor', 'family_portal_contract_document', array['text', 'uuid', 'text', 'text'], 'documento roda como SECURITY DEFINER');
select is_definer('gestor', 'family_portal_telemedicine_access', array['text', 'uuid', 'text', 'text'], 'telemedicina roda como SECURITY DEFINER');
select is(
  (select count(*)::integer from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where p.proname in ('family_portal_overview', 'family_portal_contract_document',
       'family_portal_telemedicine_access', 'family_portal_session')
     and n.nspname in ('gestor', 'gestor_private')
     and coalesce(array_to_string(p.proconfig, ','), '') like '%search_path=""%'),
  4,
  'as quatro funções do portal fixam search_path vazio'
);
select ok(
  not has_function_privilege('anon', 'gestor.family_portal_overview(text,text,text)', 'execute')
  and not has_function_privilege('authenticated', 'gestor.family_portal_overview(text,text,text)', 'execute')
  and has_function_privilege('service_role', 'gestor.family_portal_overview(text,text,text)', 'execute'),
  'só o servidor abre a visão geral'
);
select ok(
  not has_function_privilege('anon', 'gestor.family_portal_contract_document(text,uuid,text,text)', 'execute')
  and not has_function_privilege('authenticated', 'gestor.family_portal_contract_document(text,uuid,text,text)', 'execute')
  and has_function_privilege('service_role', 'gestor.family_portal_contract_document(text,uuid,text,text)', 'execute'),
  'só o servidor pede o PDF do contrato'
);
select ok(
  not has_function_privilege('anon', 'gestor.family_portal_telemedicine_access(text,uuid,text,text)', 'execute')
  and not has_function_privilege('authenticated', 'gestor.family_portal_telemedicine_access(text,uuid,text,text)', 'execute')
  and has_function_privilege('service_role', 'gestor.family_portal_telemedicine_access(text,uuid,text,text)', 'execute'),
  'só o servidor pede o link da telemedicina'
);
select ok(
  not has_function_privilege('anon', 'gestor_private.family_portal_session(text)', 'execute')
  and not has_function_privilege('authenticated', 'gestor_private.family_portal_session(text)', 'execute'),
  'conferência da sessão não fica exposta à tela'
);
select is(
  (select count(*)::integer from pg_policies
   where schemaname = 'gestor'
     and tablename in ('public_payment_sessions', 'subscriptions', 'subscription_members',
       'funeral_coverages', 'invoices', 'telemedicine_enrollments', 'contract_signature_evidences')
     and ('anon' = any(roles) or 'public' = any(roles))),
  0,
  'nenhuma política de visitante nas tabelas que o portal lê'
);

-- ---------------------------------------------------------------------------
-- Dados fictícios (como postgres, sem RLS)
-- ---------------------------------------------------------------------------
-- A: plano funerário + telemedicina (como a Luto). B: outra empresa de planos.
-- C: só veículos (como o Celomar).
insert into gestor.organizations (id, legal_name, trade_name, slug) values
  ('00000000-0000-4000-8112-0000000000a1', 'Plano Portal A Ltda', 'Portal A', 'pgtap-portal-a'),
  ('00000000-0000-4000-8112-0000000000a2', 'Plano Portal B Ltda', 'Portal B', 'pgtap-portal-b'),
  ('00000000-0000-4000-8112-0000000000a3', 'Revenda Portal C Ltda', 'Portal C', 'pgtap-portal-c');

insert into gestor.platform_tenants (id, organization_id, slug, status) values
  ('00000000-0000-4000-8112-0000000000f1', '00000000-0000-4000-8112-0000000000a1', 'pgtap-portal-a', 'ACTIVE'),
  ('00000000-0000-4000-8112-0000000000f2', '00000000-0000-4000-8112-0000000000a2', 'pgtap-portal-b', 'ACTIVE'),
  ('00000000-0000-4000-8112-0000000000f3', '00000000-0000-4000-8112-0000000000a3', 'pgtap-portal-c', 'ACTIVE');
insert into gestor.tenant_module_entitlements (tenant_id, organization_id, module_code, source) values
  ('00000000-0000-4000-8112-0000000000f1', '00000000-0000-4000-8112-0000000000a1', 'funeral_assistance', 'OVERRIDE'),
  ('00000000-0000-4000-8112-0000000000f1', '00000000-0000-4000-8112-0000000000a1', 'telemedicine', 'OVERRIDE'),
  ('00000000-0000-4000-8112-0000000000f2', '00000000-0000-4000-8112-0000000000a2', 'funeral_assistance', 'OVERRIDE'),
  ('00000000-0000-4000-8112-0000000000f3', '00000000-0000-4000-8112-0000000000a3', 'vehicle_sales', 'OVERRIDE');

insert into auth.users (id, email) values
  ('00000000-0000-4000-8112-0000000000c1', 'atendente-portal@example.test');
insert into gestor.profiles (id, full_name) values
  ('00000000-0000-4000-8112-0000000000c1', 'Atendente Portal')
on conflict (id) do update set full_name = excluded.full_name;

insert into gestor.people (id, organization_id, full_name, cpf_last4) values
  ('00000000-0000-4000-8112-000000000111', '00000000-0000-4000-8112-0000000000a1', 'Titular Exemplo Alfa', '0001'),
  ('00000000-0000-4000-8112-000000000112', '00000000-0000-4000-8112-0000000000a1', 'Dependente Exemplo Alfa', '0002'),
  ('00000000-0000-4000-8112-000000000121', '00000000-0000-4000-8112-0000000000a1', 'Titular Exemplo Beta', '0003'),
  ('00000000-0000-4000-8112-000000000131', '00000000-0000-4000-8112-0000000000a2', 'Titular Exemplo Gama', '0004'),
  ('00000000-0000-4000-8112-000000000141', '00000000-0000-4000-8112-0000000000a3', 'Cliente Exemplo Delta', '0005');

insert into gestor.households (id, organization_id, display_name, primary_person_id) values
  ('00000000-0000-4000-8112-0000000001a1', '00000000-0000-4000-8112-0000000000a1', 'Família Alfa', '00000000-0000-4000-8112-000000000111'),
  ('00000000-0000-4000-8112-0000000001a2', '00000000-0000-4000-8112-0000000000a1', 'Família Beta', '00000000-0000-4000-8112-000000000121'),
  ('00000000-0000-4000-8112-0000000001a3', '00000000-0000-4000-8112-0000000000a2', 'Família Gama', '00000000-0000-4000-8112-000000000131'),
  ('00000000-0000-4000-8112-0000000001a4', '00000000-0000-4000-8112-0000000000a3', 'Família Delta', '00000000-0000-4000-8112-000000000141');
insert into gestor.household_members (household_id, person_id, relationship, is_primary) values
  ('00000000-0000-4000-8112-0000000001a1', '00000000-0000-4000-8112-000000000111', 'TITULAR', true),
  ('00000000-0000-4000-8112-0000000001a1', '00000000-0000-4000-8112-000000000112', 'FILHO', false),
  ('00000000-0000-4000-8112-0000000001a2', '00000000-0000-4000-8112-000000000121', 'TITULAR', true),
  ('00000000-0000-4000-8112-0000000001a3', '00000000-0000-4000-8112-000000000131', 'TITULAR', true),
  ('00000000-0000-4000-8112-0000000001a4', '00000000-0000-4000-8112-000000000141', 'TITULAR', true);

insert into gestor.customer_accounts (id, organization_id, account_kind, household_id, display_name) values
  ('00000000-0000-4000-8112-0000000004a1', '00000000-0000-4000-8112-0000000000a1', 'HOUSEHOLD', '00000000-0000-4000-8112-0000000001a1', 'Família Alfa'),
  ('00000000-0000-4000-8112-0000000004a2', '00000000-0000-4000-8112-0000000000a1', 'HOUSEHOLD', '00000000-0000-4000-8112-0000000001a2', 'Família Beta'),
  ('00000000-0000-4000-8112-0000000004a3', '00000000-0000-4000-8112-0000000000a2', 'HOUSEHOLD', '00000000-0000-4000-8112-0000000001a3', 'Família Gama'),
  ('00000000-0000-4000-8112-0000000004a4', '00000000-0000-4000-8112-0000000000a3', 'HOUSEHOLD', '00000000-0000-4000-8112-0000000001a4', 'Família Delta');

-- Catálogo
insert into gestor.products (id, organization_id, code, name, product_type, owner_code, provider_code) values
  ('00000000-0000-4000-8112-0000000005a1', '00000000-0000-4000-8112-0000000000a1', 'PGTAP_FUNERAL', 'Plano Exemplo Família', 'FUNERAL', 'OWNER', 'OWNER'),
  ('00000000-0000-4000-8112-0000000005a2', '00000000-0000-4000-8112-0000000000a1', 'PGTAP_TELE', 'Telemedicina Exemplo', 'TELEMEDICINE', 'OWNER', 'MOBIMEDICAL'),
  ('00000000-0000-4000-8112-0000000005a3', '00000000-0000-4000-8112-0000000000a2', 'PGTAP_FUNERAL', 'Plano Exemplo Gama', 'FUNERAL', 'OWNER', 'OWNER');
insert into gestor.product_versions (id, organization_id, product_id, version, name, effective_from, status) values
  ('00000000-0000-4000-8112-0000000006a1', '00000000-0000-4000-8112-0000000000a1', '00000000-0000-4000-8112-0000000005a1', 1, 'Versão 1', current_date - 400, 'ACTIVE'),
  ('00000000-0000-4000-8112-0000000006a2', '00000000-0000-4000-8112-0000000000a1', '00000000-0000-4000-8112-0000000005a2', 1, 'Versão 1', current_date - 400, 'ACTIVE'),
  ('00000000-0000-4000-8112-0000000006a3', '00000000-0000-4000-8112-0000000000a2', '00000000-0000-4000-8112-0000000005a3', 1, 'Versão 1', current_date - 400, 'ACTIVE');
insert into gestor.pricing_rules (id, organization_id, product_version_id, version, name, effective_from, status) values
  ('00000000-0000-4000-8112-0000000007a1', '00000000-0000-4000-8112-0000000000a1', '00000000-0000-4000-8112-0000000006a1', 1, 'Preço exemplo', current_date - 400, 'ACTIVE'),
  ('00000000-0000-4000-8112-0000000007a2', '00000000-0000-4000-8112-0000000000a1', '00000000-0000-4000-8112-0000000006a2', 1, 'Preço exemplo', current_date - 400, 'ACTIVE'),
  ('00000000-0000-4000-8112-0000000007a3', '00000000-0000-4000-8112-0000000000a2', '00000000-0000-4000-8112-0000000006a3', 1, 'Preço exemplo', current_date - 400, 'ACTIVE');
insert into gestor.benefits (id, organization_id, code, name, benefit_type) values
  ('00000000-0000-4000-8112-0000000008a1', '00000000-0000-4000-8112-0000000000a1', 'PGTAP_FUNERAL_SERVICE', 'Assistência funeral', 'FUNERAL'),
  ('00000000-0000-4000-8112-0000000008a2', '00000000-0000-4000-8112-0000000000a1', 'PGTAP_TRANSFER', 'Translado', 'FUNERAL'),
  ('00000000-0000-4000-8112-0000000008a3', '00000000-0000-4000-8112-0000000000a2', 'PGTAP_FUNERAL_SERVICE', 'Assistência Gama', 'FUNERAL');

insert into gestor.offers (id, organization_id, code, name, offer_type, effective_from, status) values
  ('00000000-0000-4000-8112-0000000009a1', '00000000-0000-4000-8112-0000000000a1', 'PGTAP-PORTAL-A', 'Oferta exemplo A', 'FUNERAL_ONLY', current_date - 400, 'ACTIVE'),
  ('00000000-0000-4000-8112-0000000009a2', '00000000-0000-4000-8112-0000000000a2', 'PGTAP-PORTAL-B', 'Oferta exemplo B', 'FUNERAL_ONLY', current_date - 400, 'ACTIVE');
insert into gestor.orders (
  id, organization_id, household_id, offer_id, number, status, pricing_snapshot,
  total_first_cycle_cents, recurring_total_cents
) values
  ('00000000-0000-4000-8112-000000000ba1', '00000000-0000-4000-8112-0000000000a1', '00000000-0000-4000-8112-0000000001a1',
   '00000000-0000-4000-8112-0000000009a1', 'PGT-PORTAL-ORD-A1', 'ACTIVE', '{"exemplo":true}', 0, 0),
  ('00000000-0000-4000-8112-000000000ba2', '00000000-0000-4000-8112-0000000000a1', '00000000-0000-4000-8112-0000000001a2',
   '00000000-0000-4000-8112-0000000009a1', 'PGT-PORTAL-ORD-A2', 'ACTIVE', '{"exemplo":true}', 0, 0),
  ('00000000-0000-4000-8112-000000000ba3', '00000000-0000-4000-8112-0000000000a2', '00000000-0000-4000-8112-0000000001a3',
   '00000000-0000-4000-8112-0000000009a2', 'PGT-PORTAL-ORD-B1', 'ACTIVE', '{"exemplo":true}', 0, 0);
insert into gestor.order_items (
  id, organization_id, order_id, product_id, product_version_id, pricing_rule_id, product_code,
  pricing_snapshot, first_cycle_cents, recurring_cents
) values
  ('00000000-0000-4000-8112-000000000ca1', '00000000-0000-4000-8112-0000000000a1', '00000000-0000-4000-8112-000000000ba1',
   '00000000-0000-4000-8112-0000000005a1', '00000000-0000-4000-8112-0000000006a1', '00000000-0000-4000-8112-0000000007a1', 'FUNERAL', '{}', 0, 0),
  ('00000000-0000-4000-8112-000000000ca2', '00000000-0000-4000-8112-0000000000a1', '00000000-0000-4000-8112-000000000ba1',
   '00000000-0000-4000-8112-0000000005a2', '00000000-0000-4000-8112-0000000006a2', '00000000-0000-4000-8112-0000000007a2', 'TELEMEDICINE', '{}', 0, 0),
  ('00000000-0000-4000-8112-000000000ca3', '00000000-0000-4000-8112-0000000000a1', '00000000-0000-4000-8112-000000000ba2',
   '00000000-0000-4000-8112-0000000005a1', '00000000-0000-4000-8112-0000000006a1', '00000000-0000-4000-8112-0000000007a1', 'FUNERAL', '{}', 0, 0),
  ('00000000-0000-4000-8112-000000000ca4', '00000000-0000-4000-8112-0000000000a2', '00000000-0000-4000-8112-000000000ba3',
   '00000000-0000-4000-8112-0000000005a3', '00000000-0000-4000-8112-0000000006a3', '00000000-0000-4000-8112-0000000007a3', 'FUNERAL', '{}', 0, 0);
insert into gestor.contracts (
  id, organization_id, order_id, order_item_id, household_id, number, contract_type, status,
  template_snapshot, product_snapshot, pricing_snapshot
) values
  ('00000000-0000-4000-8112-000000000da1', '00000000-0000-4000-8112-0000000000a1', '00000000-0000-4000-8112-000000000ba1',
   '00000000-0000-4000-8112-000000000ca1', '00000000-0000-4000-8112-0000000001a1', 'PGT-PORTAL-CTR-A1', 'FUNERAL', 'ACTIVE', '{}', '{}', '{}'),
  ('00000000-0000-4000-8112-000000000da2', '00000000-0000-4000-8112-0000000000a1', '00000000-0000-4000-8112-000000000ba1',
   '00000000-0000-4000-8112-000000000ca2', '00000000-0000-4000-8112-0000000001a1', 'PGT-PORTAL-CTR-A1T', 'TELEMEDICINE', 'ACTIVE', '{}', '{}', '{}'),
  ('00000000-0000-4000-8112-000000000da3', '00000000-0000-4000-8112-0000000000a1', '00000000-0000-4000-8112-000000000ba2',
   '00000000-0000-4000-8112-000000000ca3', '00000000-0000-4000-8112-0000000001a2', 'PGT-PORTAL-CTR-A2', 'FUNERAL', 'ACTIVE', '{}', '{}', '{}'),
  ('00000000-0000-4000-8112-000000000da4', '00000000-0000-4000-8112-0000000000a2', '00000000-0000-4000-8112-000000000ba3',
   '00000000-0000-4000-8112-000000000ca4', '00000000-0000-4000-8112-0000000001a3', 'PGT-PORTAL-CTR-B1', 'FUNERAL', 'ACTIVE', '{}', '{}', '{}');
insert into gestor.subscriptions (
  id, organization_id, order_item_id, contract_id, household_id, product_id, product_version_id,
  product_code, status, starts_at, waiting_period_ends_at, billing_day, recurring_amount_cents, snapshot
) values
  ('00000000-0000-4000-8112-000000000ea1', '00000000-0000-4000-8112-0000000000a1', '00000000-0000-4000-8112-000000000ca1',
   '00000000-0000-4000-8112-000000000da1', '00000000-0000-4000-8112-0000000001a1', '00000000-0000-4000-8112-0000000005a1',
   '00000000-0000-4000-8112-0000000006a1', 'FUNERAL', 'ACTIVE', current_date - 120, current_date + 30, 10, 0, '{}'),
  ('00000000-0000-4000-8112-000000000ea2', '00000000-0000-4000-8112-0000000000a1', '00000000-0000-4000-8112-000000000ca2',
   '00000000-0000-4000-8112-000000000da2', '00000000-0000-4000-8112-0000000001a1', '00000000-0000-4000-8112-0000000005a2',
   '00000000-0000-4000-8112-0000000006a2', 'TELEMEDICINE', 'ACTIVE', current_date - 120, current_date - 90, 10, 0, '{}'),
  ('00000000-0000-4000-8112-000000000ea3', '00000000-0000-4000-8112-0000000000a1', '00000000-0000-4000-8112-000000000ca3',
   '00000000-0000-4000-8112-000000000da3', '00000000-0000-4000-8112-0000000001a2', '00000000-0000-4000-8112-0000000005a1',
   '00000000-0000-4000-8112-0000000006a1', 'FUNERAL', 'ACTIVE', current_date - 60, current_date - 1, 5, 0, '{}'),
  ('00000000-0000-4000-8112-000000000ea4', '00000000-0000-4000-8112-0000000000a2', '00000000-0000-4000-8112-000000000ca4',
   '00000000-0000-4000-8112-000000000da4', '00000000-0000-4000-8112-0000000001a3', '00000000-0000-4000-8112-0000000005a3',
   '00000000-0000-4000-8112-0000000006a3', 'FUNERAL', 'ACTIVE', current_date - 60, current_date - 1, 5, 0, '{}');

-- Carência por benefício: assistência já liberada, translado ainda em carência.
insert into gestor.funeral_coverages (organization_id, subscription_id, benefit_id, included, waiting_period_ends_at) values
  ('00000000-0000-4000-8112-0000000000a1', '00000000-0000-4000-8112-000000000ea1', '00000000-0000-4000-8112-0000000008a1', true, current_date - 30),
  ('00000000-0000-4000-8112-0000000000a1', '00000000-0000-4000-8112-000000000ea1', '00000000-0000-4000-8112-0000000008a2', true, current_date + 30),
  ('00000000-0000-4000-8112-0000000000a1', '00000000-0000-4000-8112-000000000ea3', '00000000-0000-4000-8112-0000000008a1', true, current_date - 1),
  ('00000000-0000-4000-8112-0000000000a2', '00000000-0000-4000-8112-000000000ea4', '00000000-0000-4000-8112-0000000008a3', true, current_date - 1);

insert into gestor.subscription_members (id, organization_id, subscription_id, person_id, role, relationship, status, waiting_period_ends_at) values
  ('00000000-0000-4000-8112-000000000fa1', '00000000-0000-4000-8112-0000000000a1', '00000000-0000-4000-8112-000000000ea1',
   '00000000-0000-4000-8112-000000000111', 'PRIMARY_HOLDER', 'TITULAR', 'ACTIVE', current_date + 30),
  ('00000000-0000-4000-8112-000000000fa2', '00000000-0000-4000-8112-0000000000a1', '00000000-0000-4000-8112-000000000ea1',
   '00000000-0000-4000-8112-000000000112', 'DEPENDENT', 'FILHO', 'WAITING_CARENCY', current_date + 30),
  ('00000000-0000-4000-8112-000000000fa3', '00000000-0000-4000-8112-0000000000a1', '00000000-0000-4000-8112-000000000ea2',
   '00000000-0000-4000-8112-000000000111', 'PRIMARY_HOLDER', 'TITULAR', 'ACTIVE', current_date - 90),
  ('00000000-0000-4000-8112-000000000fa4', '00000000-0000-4000-8112-0000000000a1', '00000000-0000-4000-8112-000000000ea3',
   '00000000-0000-4000-8112-000000000121', 'PRIMARY_HOLDER', 'TITULAR', 'ACTIVE', current_date - 1),
  ('00000000-0000-4000-8112-000000000fa5', '00000000-0000-4000-8112-0000000000a2', '00000000-0000-4000-8112-000000000ea4',
   '00000000-0000-4000-8112-000000000131', 'PRIMARY_HOLDER', 'TITULAR', 'ACTIVE', current_date - 1);

-- Telemedicina: titular Alfa com link cifrado (fictício); Gama na empresa B
-- também tem cadastro, mas B não tem o módulo telemedicine.
insert into gestor.telemedicine_enrollments (organization_id, subscription_member_id, idempotency_key, status, first_access_url_ciphertext) values
  ('00000000-0000-4000-8112-0000000000a1', '00000000-0000-4000-8112-000000000fa3', 'pgtap-portal-tele-a1', 'ACTIVE', 'v1.cifrado-exemplo-alfa'),
  ('00000000-0000-4000-8112-0000000000a1', '00000000-0000-4000-8112-000000000fa4', 'pgtap-portal-tele-a2', 'PENDING', null),
  ('00000000-0000-4000-8112-0000000000a2', '00000000-0000-4000-8112-000000000fa5', 'pgtap-portal-tele-b1', 'ACTIVE', 'v1.cifrado-exemplo-gama');

-- Mensalidades: Alfa tem uma paga e uma vencida; Beta e Gama têm uma em aberto.
insert into gestor.invoices (id, organization_id, household_id, order_id, number, status, issue_date, due_date, subtotal_cents, total_cents, paid_cents) values
  ('00000000-0000-4000-8112-000000001a11', '00000000-0000-4000-8112-0000000000a1', '00000000-0000-4000-8112-0000000001a1',
   '00000000-0000-4000-8112-000000000ba1', 'PGT-PORTAL-FAT-A1-1', 'PAID', current_date - 70, current_date - 60, 5000, 5000, 5000),
  ('00000000-0000-4000-8112-000000001a12', '00000000-0000-4000-8112-0000000000a1', '00000000-0000-4000-8112-0000000001a1',
   '00000000-0000-4000-8112-000000000ba1', 'PGT-PORTAL-FAT-A1-2', 'OPEN', current_date - 40, current_date - 30, 5000, 5000, 0),
  ('00000000-0000-4000-8112-000000001a21', '00000000-0000-4000-8112-0000000000a1', '00000000-0000-4000-8112-0000000001a2',
   '00000000-0000-4000-8112-000000000ba2', 'PGT-PORTAL-FAT-A2-1', 'OPEN', current_date, current_date + 10, 7000, 7000, 0),
  ('00000000-0000-4000-8112-000000001a31', '00000000-0000-4000-8112-0000000000a2', '00000000-0000-4000-8112-0000000001a3',
   '00000000-0000-4000-8112-000000000ba3', 'PGT-PORTAL-FAT-B1-1', 'OPEN', current_date, current_date + 10, 9000, 9000, 0);

-- Termo assinado em papel (L13) do contrato funeral de Alfa e de Beta.
insert into gestor.signature_envelopes (id, organization_id, contract_id, provider, idempotency_key, status) values
  ('00000000-0000-4000-8112-000000002a11', '00000000-0000-4000-8112-0000000000a1', '00000000-0000-4000-8112-000000000da1', 'PAPEL', 'pgtap-portal-env-a1', 'SIGNED'),
  ('00000000-0000-4000-8112-000000002a21', '00000000-0000-4000-8112-0000000000a1', '00000000-0000-4000-8112-000000000da3', 'PAPEL', 'pgtap-portal-env-a2', 'SIGNED');
insert into gestor.uploaded_files (id, organization_id, bucket, object_path, file_name, mime_type, byte_size, sha256, classification) values
  ('00000000-0000-4000-8112-000000003a11', '00000000-0000-4000-8112-0000000000a1', 'gestor-contract-documents',
   '00000000-0000-4000-8112-0000000000a1/00000000-0000-4000-8112-000000000da1/termo.pdf', 'termo-alfa.pdf', 'application/pdf', 2048, repeat('ab', 32), 'LEGAL_EVIDENCE'),
  ('00000000-0000-4000-8112-000000003a21', '00000000-0000-4000-8112-0000000000a1', 'gestor-contract-documents',
   '00000000-0000-4000-8112-0000000000a1/00000000-0000-4000-8112-000000000da3/termo.pdf', 'termo-beta.pdf', 'application/pdf', 2048, repeat('cd', 32), 'LEGAL_EVIDENCE');
insert into gestor.contract_signature_evidences (
  organization_id, contract_id, envelope_id, uploaded_file_id, object_path, file_name, byte_size, sha256, signed_at, registered_by
) values
  ('00000000-0000-4000-8112-0000000000a1', '00000000-0000-4000-8112-000000000da1', '00000000-0000-4000-8112-000000002a11',
   '00000000-0000-4000-8112-000000003a11', '00000000-0000-4000-8112-0000000000a1/00000000-0000-4000-8112-000000000da1/termo.pdf',
   'termo-alfa.pdf', 2048, repeat('ab', 32), now() - interval '100 days', '00000000-0000-4000-8112-0000000000c1'),
  ('00000000-0000-4000-8112-0000000000a1', '00000000-0000-4000-8112-000000000da3', '00000000-0000-4000-8112-000000002a21',
   '00000000-0000-4000-8112-000000003a21', '00000000-0000-4000-8112-0000000000a1/00000000-0000-4000-8112-000000000da3/termo.pdf',
   'termo-beta.pdf', 2048, repeat('cd', 32), now() - interval '50 days', '00000000-0000-4000-8112-0000000000c1');

-- Sessões do portal (o hash do token é calculado pela Edge Function).
insert into gestor.public_payment_challenges (
  id, organization_id, customer_account_id, identifier_type, identifier_hash, delivery_channel,
  delivery_destination_masked, otp_hash, status, expires_at, verified_at
)
select v.id::uuid, v.org::uuid, v.account::uuid, 'CPF', md5(v.id), 'WHATSAPP', '(41) *****-0000', md5('otp'),
  'VERIFIED', now() + interval '10 minutes', now()
from (values
  ('00000000-0000-4000-8112-000000004a11', '00000000-0000-4000-8112-0000000000a1', '00000000-0000-4000-8112-0000000004a1'),
  ('00000000-0000-4000-8112-000000004a21', '00000000-0000-4000-8112-0000000000a1', '00000000-0000-4000-8112-0000000004a2'),
  ('00000000-0000-4000-8112-000000004a31', '00000000-0000-4000-8112-0000000000a2', '00000000-0000-4000-8112-0000000004a3'),
  ('00000000-0000-4000-8112-000000004a41', '00000000-0000-4000-8112-0000000000a3', '00000000-0000-4000-8112-0000000004a4')
) as v(id, org, account);

insert into gestor.public_payment_sessions (
  id, organization_id, customer_account_id, challenge_id, token_hash, status, expires_at
) values
  ('00000000-0000-4000-8112-000000005a11', '00000000-0000-4000-8112-0000000000a1', '00000000-0000-4000-8112-0000000004a1',
   '00000000-0000-4000-8112-000000004a11', repeat('a1', 32), 'ACTIVE', now() + interval '15 minutes'),
  ('00000000-0000-4000-8112-000000005a12', '00000000-0000-4000-8112-0000000000a1', '00000000-0000-4000-8112-0000000004a1',
   '00000000-0000-4000-8112-000000004a11', repeat('e1', 32), 'ACTIVE', now() - interval '1 minute'),
  ('00000000-0000-4000-8112-000000005a13', '00000000-0000-4000-8112-0000000000a1', '00000000-0000-4000-8112-0000000004a1',
   '00000000-0000-4000-8112-000000004a11', repeat('d1', 32), 'REVOKED', now() + interval '15 minutes'),
  ('00000000-0000-4000-8112-000000005a21', '00000000-0000-4000-8112-0000000000a1', '00000000-0000-4000-8112-0000000004a2',
   '00000000-0000-4000-8112-000000004a21', repeat('a2', 32), 'ACTIVE', now() + interval '15 minutes'),
  ('00000000-0000-4000-8112-000000005a31', '00000000-0000-4000-8112-0000000000a2', '00000000-0000-4000-8112-0000000004a3',
   '00000000-0000-4000-8112-000000004a31', repeat('b1', 32), 'ACTIVE', now() + interval '15 minutes'),
  ('00000000-0000-4000-8112-000000005a41', '00000000-0000-4000-8112-0000000000a3', '00000000-0000-4000-8112-0000000004a4',
   '00000000-0000-4000-8112-000000004a41', repeat('c1', 32), 'ACTIVE', now() + interval '15 minutes');

-- ---------------------------------------------------------------------------
-- Tela e visitante não chamam as funções
-- ---------------------------------------------------------------------------
set local role anon;
select throws_ok(
  $$select gestor.family_portal_overview(repeat('a1', 32))$$,
  '42501', null,
  'visitante não abre o portal direto pelo banco, nem com token válido'
);
reset role;
set local role authenticated;
select throws_ok(
  $$select gestor.family_portal_overview(repeat('a1', 32))$$,
  '42501', null,
  'usuário logado da equipe também não chama o portal direto'
);
reset role;

-- ---------------------------------------------------------------------------
-- Como servidor (service_role)
-- ---------------------------------------------------------------------------
set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);

-- Sessões que não valem
select throws_like($$select gestor.family_portal_overview(repeat('e1', 32))$$, '%Sessão expirada%', 'sessão vencida não abre o portal');
select throws_like($$select gestor.family_portal_overview(repeat('d1', 32))$$, '%Sessão expirada%', 'sessão revogada não abre o portal');
select throws_like($$select gestor.family_portal_overview(repeat('ff', 32))$$, '%Sessão expirada%', 'token desconhecido não abre o portal');
select throws_like($$select gestor.family_portal_overview('a1')$$, '%Sessão expirada%', 'token malformado não abre o portal');
select throws_like($$select gestor.family_portal_overview(null)$$, '%Sessão expirada%', 'sem token não abre o portal');

-- Regra do dono: empresa só de veículos não usa o portal da família
select throws_like(
  $$select gestor.family_portal_overview(repeat('c1', 32))$$,
  '%Portal da família indisponível%',
  'empresa de veículos (como o Celomar) não abre o portal da família'
);
select throws_like(
  $$select gestor.family_portal_contract_document(repeat('c1', 32), '00000000-0000-4000-8112-000000000da1')$$,
  '%Portal da família indisponível%',
  'empresa de veículos não pede PDF de contrato de plano'
);

-- Família Alfa (empresa A)
create temporary table portal_alfa on commit drop as
  select gestor.family_portal_overview(repeat('a1', 32), 'ip-hash-exemplo', 'ua-hash-exemplo') as body;

select is((select body->'family'->>'name' from portal_alfa), 'Família Alfa', 'Alfa vê o nome da própria família');
select is((select body->'family'->>'holderName' from portal_alfa), 'Titular Exemplo Alfa', 'Alfa vê o nome do titular');
select is((select jsonb_array_length(body->'plans') from portal_alfa), 2, 'Alfa vê os dois planos (funeral e telemedicina)');
select is(
  (select p->>'productName' from portal_alfa, jsonb_array_elements(body->'plans') p where p->>'productCode' = 'FUNERAL'),
  'Plano Exemplo Família',
  'plano funeral com o nome do produto'
);
select is(
  (select p->>'status' from portal_alfa, jsonb_array_elements(body->'plans') p where p->>'productCode' = 'FUNERAL'),
  'ACTIVE',
  'plano funeral com a situação'
);
select is(
  (select (p->>'inWaitingPeriod')::boolean from portal_alfa, jsonb_array_elements(body->'plans') p where p->>'productCode' = 'FUNERAL'),
  true,
  'plano funeral ainda em carência'
);
select is(
  (select jsonb_array_length(p->'benefits') from portal_alfa, jsonb_array_elements(body->'plans') p where p->>'productCode' = 'FUNERAL'),
  2,
  'plano funeral lista os dois benefícios'
);
select is(
  (select (b->>'inWaitingPeriod')::boolean
   from portal_alfa, jsonb_array_elements(body->'plans') p, jsonb_array_elements(p->'benefits') b
   where b->>'name' = 'Translado'),
  true,
  'translado aparece em carência'
);
select is(
  (select (b->>'inWaitingPeriod')::boolean
   from portal_alfa, jsonb_array_elements(body->'plans') p, jsonb_array_elements(p->'benefits') b
   where b->>'name' = 'Assistência funeral'),
  false,
  'assistência funeral aparece liberada'
);
select is(
  (select b->>'waitingPeriodEndsAt'
   from portal_alfa, jsonb_array_elements(body->'plans') p, jsonb_array_elements(p->'benefits') b
   where b->>'name' = 'Translado'),
  (current_date + 30)::text,
  'translado mostra a data do fim da carência'
);
select is(
  (select (p->'contract'->>'hasDocument')::boolean from portal_alfa, jsonb_array_elements(body->'plans') p where p->>'productCode' = 'FUNERAL'),
  true,
  'contrato funeral tem o PDF do termo'
);
select is(
  (select (p->'contract'->>'hasDocument')::boolean from portal_alfa, jsonb_array_elements(body->'plans') p where p->>'productCode' = 'TELEMEDICINE'),
  false,
  'contrato sem termo registrado não promete PDF'
);
select is((select jsonb_array_length(body->'people') from portal_alfa), 2, 'Alfa vê titular e um dependente');
select is((select body->'people'->0->>'name' from portal_alfa), 'Titular Exemplo Alfa', 'titular vem primeiro');
select is(
  (select (p->>'isHolder')::boolean from portal_alfa, jsonb_array_elements(body->'people') p where p->>'name' = 'Dependente Exemplo Alfa'),
  false,
  'dependente aparece como dependente'
);
select is(
  (select p->>'relationship' from portal_alfa, jsonb_array_elements(body->'people') p where p->>'name' = 'Dependente Exemplo Alfa'),
  'FILHO',
  'dependente com o parentesco'
);
select is(
  (select jsonb_array_length(p->'coverages') from portal_alfa, jsonb_array_elements(body->'people') p where p->>'name' = 'Titular Exemplo Alfa'),
  2,
  'titular coberto pelos dois planos'
);
select is((select jsonb_array_length(body->'installments') from portal_alfa), 2, 'Alfa vê as duas mensalidades');
select is(
  (select string_agg(i->>'status', ',' order by i->>'status') from portal_alfa, jsonb_array_elements(body->'installments') i),
  'OVERDUE,PAID',
  'uma paga e uma vencida (em aberto depois do vencimento)'
);
select is(
  (select (i->>'balanceCents')::bigint from portal_alfa, jsonb_array_elements(body->'installments') i where i->>'status' = 'OVERDUE'),
  5000::bigint,
  'mensalidade vencida mostra o saldo'
);
select is((select jsonb_array_length(body->'telemedicine') from portal_alfa), 1, 'Alfa vê um beneficiário da telemedicina');
select is(
  (select (body->'telemedicine'->0->>'accessAvailable')::boolean from portal_alfa),
  true,
  'telemedicina ativa com acesso disponível'
);
select ok(
  (select body::text !~ '(Beta|Gama|Delta|PGT-PORTAL-FAT-A2|PGT-PORTAL-FAT-B1|PGT-PORTAL-CTR-A2|PGT-PORTAL-CTR-B1)' from portal_alfa),
  'nada de outra família nem de outra empresa aparece para Alfa'
);
select ok(
  (select body::text !~ '(cifrado-exemplo|cpf|ip-hash)' from portal_alfa),
  'visão geral não traz link cifrado, CPF nem hash de acesso'
);

-- Família Beta: mesma empresa, outra família
create temporary table portal_beta on commit drop as
  select gestor.family_portal_overview(repeat('a2', 32)) as body;
select is((select jsonb_array_length(body->'plans') from portal_beta), 1, 'Beta vê só o próprio plano');
select is((select jsonb_array_length(body->'people') from portal_beta), 1, 'Beta vê só o próprio titular');
select is((select jsonb_array_length(body->'installments') from portal_beta), 1, 'Beta vê só a própria mensalidade');
select is(
  (select (body->'telemedicine'->0->>'accessAvailable')::boolean from portal_beta),
  false,
  'telemedicina pendente não oferece acesso'
);
select ok(
  (select body::text !~ '(Alfa|Gama|Delta|PGT-PORTAL-FAT-A1|PGT-PORTAL-FAT-B1|Translado)' from portal_beta),
  'nada da família Alfa nem da empresa B aparece para Beta'
);

-- Família Gama: outra empresa de planos, sem telemedicina contratada no tenant
create temporary table portal_gama on commit drop as
  select gestor.family_portal_overview(repeat('b1', 32)) as body;
select is((select jsonb_array_length(body->'plans') from portal_gama), 1, 'Gama vê o próprio plano');
select is((select jsonb_array_length(body->'telemedicine') from portal_gama), 0, 'empresa sem módulo de telemedicina não mostra telemedicina');
select ok(
  (select body::text !~ '(Alfa|Beta|Delta|PGT-PORTAL-FAT-A|Plano Exemplo Família)' from portal_gama),
  'nada da empresa A aparece para Gama'
);

-- PDF do contrato
select is(
  (select gestor.family_portal_contract_document(repeat('a1', 32), '00000000-0000-4000-8112-000000000da1')->>'objectPath'),
  '00000000-0000-4000-8112-0000000000a1/00000000-0000-4000-8112-000000000da1/termo.pdf',
  'Alfa recebe o caminho do próprio termo para o link assinado'
);
select throws_like(
  $$select gestor.family_portal_contract_document(repeat('a1', 32), '00000000-0000-4000-8112-000000000da3')$$,
  '%Documento não encontrado%',
  'Alfa não pega o termo da família Beta (mesma empresa)'
);
select throws_like(
  $$select gestor.family_portal_contract_document(repeat('a2', 32), '00000000-0000-4000-8112-000000000da1')$$,
  '%Documento não encontrado%',
  'Beta não pega o termo da família Alfa'
);
select throws_like(
  $$select gestor.family_portal_contract_document(repeat('b1', 32), '00000000-0000-4000-8112-000000000da1')$$,
  '%Documento não encontrado%',
  'empresa B não pega o termo da empresa A'
);
select throws_like(
  $$select gestor.family_portal_contract_document(repeat('a1', 32), '00000000-0000-4000-8112-000000000da2')$$,
  '%Documento não encontrado%',
  'contrato sem termo registrado não devolve caminho'
);
select throws_like(
  $$select gestor.family_portal_contract_document(repeat('e1', 32), '00000000-0000-4000-8112-000000000da1')$$,
  '%Sessão expirada%',
  'sessão vencida não pega o termo'
);

-- Telemedicina
select is(
  (select gestor.family_portal_telemedicine_access(repeat('a1', 32), '00000000-0000-4000-8112-000000000fa3')->>'accessCiphertext'),
  'v1.cifrado-exemplo-alfa',
  'Alfa recebe o link cifrado do próprio titular (a Edge Function decifra)'
);
select throws_like(
  $$select gestor.family_portal_telemedicine_access(repeat('a1', 32), '00000000-0000-4000-8112-000000000fa5')$$,
  '%Beneficiário não encontrado%',
  'Alfa não pega o link de beneficiário da empresa B'
);
select throws_like(
  $$select gestor.family_portal_telemedicine_access(repeat('a2', 32), '00000000-0000-4000-8112-000000000fa3')$$,
  '%Beneficiário não encontrado%',
  'Beta não pega o link do titular Alfa'
);
select throws_like(
  $$select gestor.family_portal_telemedicine_access(repeat('a2', 32), '00000000-0000-4000-8112-000000000fa4')$$,
  '%ainda não liberado%',
  'cadastro pendente não libera link'
);
select throws_like(
  $$select gestor.family_portal_telemedicine_access(repeat('b1', 32), '00000000-0000-4000-8112-000000000fa5')$$,
  '%Telemedicina indisponível%',
  'empresa sem módulo de telemedicina não libera link'
);

reset role;

-- ---------------------------------------------------------------------------
-- Registro de acesso
-- ---------------------------------------------------------------------------
select is(
  (select count(*)::integer from gestor.public_payment_access_logs
   where session_id = '00000000-0000-4000-8112-000000005a11' and action = 'PORTAL_VIEWED'),
  1,
  'abertura do portal fica registrada na sessão'
);
select is(
  (select request_ip_hash from gestor.public_payment_access_logs
   where session_id = '00000000-0000-4000-8112-000000005a11' and action = 'PORTAL_VIEWED'),
  'ip-hash-exemplo',
  'registro guarda só o hash do IP'
);
select is(
  (select count(*)::integer from gestor.public_payment_access_logs
   where session_id = '00000000-0000-4000-8112-000000005a11'
     and action in ('PORTAL_DOCUMENT_OPENED', 'PORTAL_TELEMEDICINE_OPENED')),
  2,
  'PDF e telemedicina abertos ficam registrados'
);
select ok(
  (select last_used_at is not null from gestor.public_payment_sessions where id = '00000000-0000-4000-8112-000000005a11'),
  'sessão guarda o último uso'
);
select is(
  (select count(*)::integer from gestor.public_payment_access_logs
   where organization_id = '00000000-0000-4000-8112-0000000000a3'),
  0,
  'nenhum acesso registrado para a empresa de veículos'
);

select * from finish();
rollback;
