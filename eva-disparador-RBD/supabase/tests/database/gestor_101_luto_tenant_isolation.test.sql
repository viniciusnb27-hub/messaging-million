-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/tests/101_luto_tenant_isolation.test.sql
-- L2: isolamento entre a Luto Cruzeiro do Sul (planos funerários e
-- telemedicina) e o Celomar (veículos) no mesmo banco.
--
-- Duas empresas criadas aqui mesmo. Os usuários entram só pelo convite gravado
-- pelo servidor (202610170023): service_role convida o administrador de cada
-- empresa e o administrador convida o restante da equipe. Prova que:
--   * nenhum lado lê nem grava pessoas, famílias (households e household_members),
--     assinaturas, beneficiários, coberturas, assistência e telemedicina do outro;
--   * o visitante (anon) não lê essas tabelas nem executa funções do schema gestor;
--   * mudar o próprio raw_user_meta_data não dá acesso a outra empresa.
--
-- O fim do arquivo cobre a frente L18 (permissões por papel, migration
-- 202610200310): vendedor sem escrita no financeiro, na comissão e na fila
-- de integração, sem leitura de óbito, guarda por módulo e vínculo entre
-- empresas. O resto da L18 está no 123_rls_por_papel.
--
-- Dados fictícios. Roda como postgres; o papel e o JWT de cada pessoa são
-- simulados com "set local role" e request.jwt.claims.
begin;
set local timezone to 'UTC';
select plan(90);

-- ---------------------------------------------------------------------------
-- Estrutura: RLS ligada e nenhuma política para visitante
-- ---------------------------------------------------------------------------
select ok((select relrowsecurity from pg_class where oid = 'gestor.people'::regclass), 'RLS ativa em pessoas');
select ok((select relrowsecurity from pg_class where oid = 'gestor.households'::regclass), 'RLS ativa em famílias');
select ok((select relrowsecurity from pg_class where oid = 'gestor.household_members'::regclass), 'RLS ativa em membros da família');
select ok((select relrowsecurity from pg_class where oid = 'gestor.subscriptions'::regclass), 'RLS ativa em assinaturas');
select ok((select relrowsecurity from pg_class where oid = 'gestor.subscription_members'::regclass), 'RLS ativa em beneficiários da assinatura');
select ok((select relrowsecurity from pg_class where oid = 'gestor.funeral_coverages'::regclass), 'RLS ativa em coberturas funerárias');
select ok((select relrowsecurity from pg_class where oid = 'gestor.assistance_requests'::regclass), 'RLS ativa em assistência funerária');
select ok((select relrowsecurity from pg_class where oid = 'gestor.telemedicine_enrollments'::regclass), 'RLS ativa em telemedicina');
select is(
  (select count(*)::integer from pg_policies
   where schemaname = 'gestor'
     and tablename in ('people', 'households', 'household_members', 'subscriptions',
       'subscription_members', 'funeral_coverages', 'assistance_requests', 'telemedicine_enrollments')
     and ('anon' = any(roles) or 'public' = any(roles))),
  0,
  'nenhuma política para anon/public nas tabelas da Cruzeiro'
);

-- ---------------------------------------------------------------------------
-- Funções auxiliares (temporárias; somem no fim da sessão)
-- ---------------------------------------------------------------------------
-- Linhas visíveis para o papel atual. Sem permissão na tabela conta como zero.
create or replace function pg_temp.visible(q text) returns integer language plpgsql as $$
declare v integer;
begin
  execute format('select count(*)::integer from (%s) s', q) into v;
  return v;
exception when insufficient_privilege then
  return 0;
end $$;

-- Linhas alteradas por um UPDATE/DELETE. Sem permissão conta como zero.
create or replace function pg_temp.affected(q text) returns integer language plpgsql as $$
declare v integer;
begin
  execute q;
  get diagnostics v = row_count;
  return v;
exception when insufficient_privilege then
  return 0;
end $$;

-- As duas rodam com o papel de quem chama (SECURITY INVOKER), então a RLS vale.
grant execute on function pg_temp.visible(text), pg_temp.affected(text) to anon, authenticated;

create or replace function pg_temp.roles_of(target_user uuid, target_org uuid) returns text language sql as $$
  select coalesce(string_agg(r.code::text, ',' order by r.code), '')
  from gestor.organization_memberships m
  join gestor.membership_roles mr on mr.membership_id = m.id
  join gestor.roles r on r.id = mr.role_id
  where m.profile_id = target_user and m.organization_id = target_org and m.status = 'ACTIVE' $$;

create or replace function pg_temp.memberships(target_user uuid) returns integer language sql as $$
  select count(*)::integer from gestor.organization_memberships where profile_id = target_user $$;

-- ---------------------------------------------------------------------------
-- Empresas, papéis padrão e catálogo da Cruzeiro (como postgres)
-- ---------------------------------------------------------------------------
-- Luto:    10100000-0000-4000-8000-00000000000a (slug pgtap-101-luto)
-- Celomar: 10100000-0000-4000-8000-00000000000c (slug pgtap-101-celomar)
insert into gestor.organizations (id, legal_name, trade_name, slug, timezone) values
  ('10100000-0000-4000-8000-00000000000a', 'Luto Teste 101 Ltda', 'Luto Teste 101', 'pgtap-101-luto', 'America/Sao_Paulo'),
  ('10100000-0000-4000-8000-00000000000c', 'Celomar Teste 101 Ltda', 'Celomar Teste 101', 'pgtap-101-celomar', 'America/Sao_Paulo');
insert into gestor.units (id, organization_id, name, code) values
  ('10100000-0000-4000-8000-0000000000a9', '10100000-0000-4000-8000-00000000000a', 'Matriz Luto', 'MATRIZ'),
  ('10100000-0000-4000-8000-0000000000c9', '10100000-0000-4000-8000-00000000000c', 'Matriz Celomar', 'MATRIZ');
insert into gestor.platform_tenants (organization_id, slug, status) values
  ('10100000-0000-4000-8000-00000000000a', 'pgtap-101-luto', 'ACTIVE'),
  ('10100000-0000-4000-8000-00000000000c', 'pgtap-101-celomar', 'ACTIVE');

-- OWNER (tudo), FINANCE, SELLER (vendedor) e SERVICE (atendimento) em cada
-- empresa, e o catálogo da Cruzeiro (produtos, versões, preços de rascunho,
-- ofertas e benefícios) só na Luto.
do $$
begin
  perform gestor_private.apply_default_tenant_roles('10100000-0000-4000-8000-00000000000a');
  perform gestor_private.apply_default_tenant_roles('10100000-0000-4000-8000-00000000000c');
  perform gestor_private.apply_funeral_telemedicine_template('10100000-0000-4000-8000-00000000000a');
end $$;

-- ---------------------------------------------------------------------------
-- Entrada pelo convite (202610170023)
-- ---------------------------------------------------------------------------
-- O servidor (service_role) convida o administrador de cada empresa.
set local request.jwt.claims to '{"role":"service_role"}';
select is(
  (gestor.command_create_organization_invitation(
    '{"tenantSlug":"pgtap-101-luto","email":"admin.luto@pgtap101.test","roleCode":"OWNER"}'
  ))->>'accepted',
  'false',
  'servidor convida o administrador da Luto'
);
select is(
  (gestor.command_create_organization_invitation(
    '{"tenantSlug":"pgtap-101-celomar","email":"admin.celomar@pgtap101.test","roleCode":"OWNER"}'
  ))->>'accepted',
  'false',
  'servidor convida o administrador do Celomar'
);
set local request.jwt.claims to '';

-- Os administradores criam a conta com e-mail confirmado: o convite vira vínculo.
insert into auth.users (id, email, raw_user_meta_data, email_confirmed_at) values
  ('10100000-0000-4000-8000-000000000101', 'admin.luto@pgtap101.test', '{"full_name":"Admin Luto Teste"}', now()),
  ('10100000-0000-4000-8000-000000000201', 'admin.celomar@pgtap101.test', '{"full_name":"Admin Celomar Teste"}', now());
select is(pg_temp.roles_of('10100000-0000-4000-8000-000000000101', '10100000-0000-4000-8000-00000000000a'), 'OWNER',
  'administrador da Luto entra na Luto pelo convite');
select is(pg_temp.roles_of('10100000-0000-4000-8000-000000000201', '10100000-0000-4000-8000-00000000000c'), 'OWNER',
  'administrador do Celomar entra no Celomar pelo convite');

-- O administrador da Luto convida o vendedor e o atendimento (command_invite_staff, da frente L34).
set local role authenticated;
set local request.jwt.claims to '{"sub":"10100000-0000-4000-8000-000000000101","role":"authenticated"}';
select lives_ok(
  $$select gestor.command_invite_staff(
    '{"organizationId":"10100000-0000-4000-8000-00000000000a","email":"vendedor.luto@pgtap101.test","roleCode":"SELLER"}')$$,
  'administrador da Luto convida o vendedor'
);
select lives_ok(
  $$select gestor.command_invite_staff(
    '{"organizationId":"10100000-0000-4000-8000-00000000000a","email":"atendimento.luto@pgtap101.test","roleCode":"SERVICE"}')$$,
  'administrador da Luto convida o atendimento'
);
select throws_ok(
  $$select gestor.command_invite_staff(
    '{"organizationId":"10100000-0000-4000-8000-00000000000c","email":"vendedor.luto@pgtap101.test","roleCode":"OWNER"}')$$,
  '42501', null, 'administrador da Luto não convida ninguém para o Celomar'
);
-- O administrador do Celomar convida o financeiro dele.
set local request.jwt.claims to '{"sub":"10100000-0000-4000-8000-000000000201","role":"authenticated"}';
select lives_ok(
  $$select gestor.command_invite_staff(
    '{"organizationId":"10100000-0000-4000-8000-00000000000c","email":"financeiro.celomar@pgtap101.test","roleCode":"FINANCE"}')$$,
  'administrador do Celomar convida o financeiro'
);
select is(
  pg_temp.visible($$select 1 from gestor.organization_invitations
    where organization_id = '10100000-0000-4000-8000-00000000000a'$$),
  0,
  'administrador do Celomar não vê os convites da Luto'
);
set local request.jwt.claims to '';
reset role;

-- O vendedor cria a conta sem confirmar o e-mail (ainda sem vínculo) e depois confirma.
insert into auth.users (id, email, raw_user_meta_data) values
  ('10100000-0000-4000-8000-000000000102', 'vendedor.luto@pgtap101.test', '{"full_name":"Vendedor Luto Teste"}');
select is(pg_temp.memberships('10100000-0000-4000-8000-000000000102'), 0,
  'vendedor sem e-mail confirmado ainda não entra');
update auth.users set email_confirmed_at = now() where id = '10100000-0000-4000-8000-000000000102';
insert into auth.users (id, email, raw_user_meta_data, email_confirmed_at) values
  ('10100000-0000-4000-8000-000000000103', 'atendimento.luto@pgtap101.test', '{"full_name":"Atendimento Luto Teste"}', now()),
  ('10100000-0000-4000-8000-000000000202', 'financeiro.celomar@pgtap101.test', '{"full_name":"Financeiro Celomar Teste"}', now());
select is(pg_temp.roles_of('10100000-0000-4000-8000-000000000102', '10100000-0000-4000-8000-00000000000a'), 'SELLER',
  'vendedor entra na Luto como SELLER depois de confirmar o e-mail');
select is(pg_temp.roles_of('10100000-0000-4000-8000-000000000103', '10100000-0000-4000-8000-00000000000a'), 'SERVICE',
  'atendimento entra na Luto como SERVICE');
select is(pg_temp.roles_of('10100000-0000-4000-8000-000000000202', '10100000-0000-4000-8000-00000000000c'), 'FINANCE',
  'financeiro entra no Celomar como FINANCE');
select is(
  (select count(*)::integer from gestor.organization_memberships
   where profile_id in ('10100000-0000-4000-8000-000000000101', '10100000-0000-4000-8000-000000000102',
                        '10100000-0000-4000-8000-000000000103')
     and organization_id = '10100000-0000-4000-8000-00000000000c')
  + (select count(*)::integer from gestor.organization_memberships
   where profile_id in ('10100000-0000-4000-8000-000000000201', '10100000-0000-4000-8000-000000000202')
     and organization_id = '10100000-0000-4000-8000-00000000000a'),
  0,
  'ninguém ganhou vínculo na outra empresa'
);

-- ---------------------------------------------------------------------------
-- Dados fictícios (como postgres, sem RLS)
-- ---------------------------------------------------------------------------
-- Luto: família com titular e dependente, combo funeral + telemedicina,
-- cobertura, um acionamento de assistência e uma matrícula na telemedicina.
insert into gestor.people (id, organization_id, full_name, cpf_hash, cpf_last4) values
  ('10100000-0000-4000-8000-000000000a01', '10100000-0000-4000-8000-00000000000a', 'Titular Luto Teste', 'pgtap-101-hash-a01', '0001'),
  ('10100000-0000-4000-8000-000000000a02', '10100000-0000-4000-8000-00000000000a', 'Dependente Luto Teste', 'pgtap-101-hash-a02', '0002'),
  ('10100000-0000-4000-8000-000000000c01', '10100000-0000-4000-8000-00000000000c', 'Cliente Celomar Teste', 'pgtap-101-hash-c01', '0003');
insert into gestor.households (id, organization_id, display_name, primary_person_id) values
  ('10100000-0000-4000-8000-000000000a11', '10100000-0000-4000-8000-00000000000a', 'Família Luto Teste', '10100000-0000-4000-8000-000000000a01'),
  ('10100000-0000-4000-8000-000000000c11', '10100000-0000-4000-8000-00000000000c', 'Cadastro Celomar Teste', '10100000-0000-4000-8000-000000000c01');
insert into gestor.household_members (household_id, person_id, relationship, is_primary) values
  ('10100000-0000-4000-8000-000000000a11', '10100000-0000-4000-8000-000000000a01', 'TITULAR', true),
  ('10100000-0000-4000-8000-000000000a11', '10100000-0000-4000-8000-000000000a02', 'FILHO', false),
  ('10100000-0000-4000-8000-000000000c11', '10100000-0000-4000-8000-000000000c01', 'TITULAR', true);

insert into gestor.orders (
  id, organization_id, household_id, offer_id, number, status, pricing_snapshot,
  total_first_cycle_cents, recurring_total_cents
)
select '10100000-0000-4000-8000-000000000a21', o.organization_id, '10100000-0000-4000-8000-000000000a11',
  o.id, 'PGT101-PED-1', 'ACTIVE', '{"demo": true}'::jsonb, 0, 0
from gestor.offers o
where o.organization_id = '10100000-0000-4000-8000-00000000000a' and o.code = 'COMBO';

insert into gestor.order_items (
  id, organization_id, order_id, product_id, product_version_id, pricing_rule_id, product_code,
  status, pricing_snapshot, first_cycle_cents, recurring_cents
)
select v.item_id, p.organization_id, '10100000-0000-4000-8000-000000000a21', p.id, pv.id, pr.id,
  p.code::text, 'ACTIVE', '{"demo": true}'::jsonb, 0, 0
from (values
  ('10100000-0000-4000-8000-000000000a22'::uuid, 'FUNERAL'),
  ('10100000-0000-4000-8000-000000000a23'::uuid, 'TELEMEDICINE')
) as v(item_id, code)
join gestor.products p on p.organization_id = '10100000-0000-4000-8000-00000000000a' and p.code = v.code
join gestor.product_versions pv on pv.product_id = p.id and pv.version = 1
join gestor.pricing_rules pr on pr.product_version_id = pv.id and pr.version = 1;

insert into gestor.contracts (
  id, organization_id, order_id, household_id, number, contract_type, status,
  template_snapshot, product_snapshot, pricing_snapshot
) values (
  '10100000-0000-4000-8000-000000000a31', '10100000-0000-4000-8000-00000000000a',
  '10100000-0000-4000-8000-000000000a21', '10100000-0000-4000-8000-000000000a11',
  'PGT101-CON-1', 'BUNDLE_SUMMARY', 'ACTIVE', '{}'::jsonb, '{}'::jsonb, '{}'::jsonb
);

insert into gestor.subscriptions (
  id, organization_id, order_item_id, contract_id, household_id, product_id, product_version_id,
  product_code, status, snapshot
)
select v.subscription_id, oi.organization_id, oi.id, '10100000-0000-4000-8000-000000000a31',
  '10100000-0000-4000-8000-000000000a11', oi.product_id, oi.product_version_id, oi.product_code,
  'ACTIVE', '{"demo": true}'::jsonb
from (values
  ('10100000-0000-4000-8000-000000000a41'::uuid, '10100000-0000-4000-8000-000000000a22'::uuid),
  ('10100000-0000-4000-8000-000000000a42'::uuid, '10100000-0000-4000-8000-000000000a23'::uuid)
) as v(subscription_id, item_id)
join gestor.order_items oi on oi.id = v.item_id;

insert into gestor.subscription_members (id, organization_id, subscription_id, person_id, role, relationship, status) values
  ('10100000-0000-4000-8000-000000000a51', '10100000-0000-4000-8000-00000000000a', '10100000-0000-4000-8000-000000000a41',
   '10100000-0000-4000-8000-000000000a01', 'PRIMARY_HOLDER', 'TITULAR', 'ACTIVE'),
  ('10100000-0000-4000-8000-000000000a52', '10100000-0000-4000-8000-00000000000a', '10100000-0000-4000-8000-000000000a42',
   '10100000-0000-4000-8000-000000000a02', 'TELEMEDICINE_BENEFICIARY', 'FILHO', 'ACTIVE');

insert into gestor.funeral_coverages (id, organization_id, subscription_id, benefit_id)
select '10100000-0000-4000-8000-000000000a61', b.organization_id, '10100000-0000-4000-8000-000000000a41', b.id
from gestor.benefits b
where b.organization_id = '10100000-0000-4000-8000-00000000000a' and b.code = 'FUNERAL_ASSISTANCE';

insert into gestor.assistance_requests (
  id, organization_id, subscription_id, covered_person_id, number, status, notes
) values (
  '10100000-0000-4000-8000-000000000a71', '10100000-0000-4000-8000-00000000000a',
  '10100000-0000-4000-8000-000000000a41', '10100000-0000-4000-8000-000000000a02',
  'PGT101-AST-1', 'OPEN', 'Acionamento fictício de teste'
);

insert into gestor.telemedicine_enrollments (
  id, organization_id, subscription_member_id, external_id, idempotency_key, status
) values (
  '10100000-0000-4000-8000-000000000a81', '10100000-0000-4000-8000-00000000000a',
  '10100000-0000-4000-8000-000000000a52', 'pgtap-101-mm-a81', 'pgtap-101-te-a81', 'ACTIVE'
);

-- ---------------------------------------------------------------------------
-- Leitura: cada empresa só enxerga o que é dela
-- ---------------------------------------------------------------------------
set local role authenticated;

-- Administrador da Luto: vê tudo da Luto e nada do Celomar.
set local request.jwt.claims to '{"sub":"10100000-0000-4000-8000-000000000101","role":"authenticated"}';
select is(
  pg_temp.visible('select 1 from gestor.people')
  + pg_temp.visible('select 1 from gestor.households')
  + pg_temp.visible('select 1 from gestor.household_members'),
  5,
  'administrador da Luto vê as 2 pessoas, a família e os 2 membros da Luto'
);
select is(
  pg_temp.visible('select 1 from gestor.subscriptions')
  + pg_temp.visible('select 1 from gestor.subscription_members')
  + pg_temp.visible('select 1 from gestor.funeral_coverages')
  + pg_temp.visible('select 1 from gestor.assistance_requests')
  + pg_temp.visible('select 1 from gestor.telemedicine_enrollments'),
  7,
  'administrador da Luto vê assinaturas, beneficiários, cobertura, assistência e telemedicina da Luto'
);
select is(pg_temp.visible($$select 1 from gestor.people where organization_id = '10100000-0000-4000-8000-00000000000c'$$), 0,
  'administrador da Luto não vê pessoas do Celomar');
select is(pg_temp.visible($$select 1 from gestor.households where id = '10100000-0000-4000-8000-000000000c11'$$), 0,
  'administrador da Luto não vê o cadastro do Celomar nem pelo id');
select is(pg_temp.visible($$select 1 from gestor.household_members where household_id = '10100000-0000-4000-8000-000000000c11'$$), 0,
  'administrador da Luto não vê membros de família do Celomar');
select is(pg_temp.visible($$select 1 from gestor.app_customer_360_directory where organization_id = '10100000-0000-4000-8000-00000000000c'$$), 0,
  'visão 360 da Luto não traz clientes do Celomar');

-- Vendedor e atendimento da Luto: também não veem o Celomar.
set local request.jwt.claims to '{"sub":"10100000-0000-4000-8000-000000000102","role":"authenticated"}';
select is(pg_temp.visible('select 1 from gestor.people'), 2, 'vendedor da Luto vê só as pessoas da Luto');
select is(
  pg_temp.visible($$select 1 from gestor.people where id = '10100000-0000-4000-8000-000000000c01'$$)
  + pg_temp.visible($$select 1 from gestor.households where id = '10100000-0000-4000-8000-000000000c11'$$),
  0,
  'vendedor da Luto não acha pessoa nem cadastro do Celomar pelo id'
);
set local request.jwt.claims to '{"sub":"10100000-0000-4000-8000-000000000103","role":"authenticated"}';
select is(pg_temp.visible('select 1 from gestor.households'), 1, 'atendimento da Luto vê só a família da Luto');

-- Administrador e financeiro do Celomar: nada da Cruzeiro.
set local request.jwt.claims to '{"sub":"10100000-0000-4000-8000-000000000201","role":"authenticated"}';
select is(
  pg_temp.visible('select 1 from gestor.people')
  + pg_temp.visible('select 1 from gestor.households')
  + pg_temp.visible('select 1 from gestor.household_members'),
  3,
  'administrador do Celomar vê só a pessoa, o cadastro e o membro do Celomar'
);
select is(pg_temp.visible($$select 1 from gestor.people where organization_id = '10100000-0000-4000-8000-00000000000a'$$), 0,
  'administrador do Celomar não vê pessoas da Luto');
select is(pg_temp.visible($$select 1 from gestor.households where organization_id = '10100000-0000-4000-8000-00000000000a'$$), 0,
  'administrador do Celomar não vê famílias da Luto');
select is(pg_temp.visible($$select 1 from gestor.household_members where household_id = '10100000-0000-4000-8000-000000000a11'$$), 0,
  'administrador do Celomar não vê dependentes da Luto');
select is(pg_temp.visible('select 1 from gestor.subscriptions'), 0, 'administrador do Celomar não vê assinaturas da Luto');
select is(pg_temp.visible('select 1 from gestor.subscription_members'), 0, 'administrador do Celomar não vê beneficiários da Luto');
select is(pg_temp.visible('select 1 from gestor.funeral_coverages'), 0, 'administrador do Celomar não vê coberturas funerárias da Luto');
select is(pg_temp.visible('select 1 from gestor.assistance_requests'), 0, 'administrador do Celomar não vê acionamentos de assistência da Luto');
select is(pg_temp.visible('select 1 from gestor.telemedicine_enrollments'), 0, 'administrador do Celomar não vê a telemedicina da Luto');
select is(
  pg_temp.visible($$select 1 from gestor.app_customer_directory where organization_id = '10100000-0000-4000-8000-00000000000a'$$)
  + pg_temp.visible($$select 1 from gestor.app_customer_360_directory where organization_id = '10100000-0000-4000-8000-00000000000a'$$)
  + pg_temp.visible($$select 1 from gestor.app_telemedicine_directory where organization_id = '10100000-0000-4000-8000-00000000000a'$$),
  0,
  'telas de clientes, visão 360 e telemedicina do Celomar não trazem nada da Luto'
);
set local request.jwt.claims to '{"sub":"10100000-0000-4000-8000-000000000202","role":"authenticated"}';
select is(
  pg_temp.visible($$select 1 from gestor.people where organization_id = '10100000-0000-4000-8000-00000000000a'$$)
  + pg_temp.visible('select 1 from gestor.subscriptions')
  + pg_temp.visible('select 1 from gestor.telemedicine_enrollments'),
  0,
  'financeiro do Celomar não vê pessoas, assinaturas nem telemedicina da Luto'
);

-- ---------------------------------------------------------------------------
-- Escrita: o Celomar não grava na Luto
-- ---------------------------------------------------------------------------
set local request.jwt.claims to '{"sub":"10100000-0000-4000-8000-000000000201","role":"authenticated"}';
select throws_ok(
  $$insert into gestor.people (organization_id, full_name)
    values ('10100000-0000-4000-8000-00000000000a', 'Pessoa Intrusa Teste')$$,
  '42501', null, 'Celomar não cria pessoa na Luto'
);
select throws_ok(
  $$insert into gestor.households (organization_id, display_name)
    values ('10100000-0000-4000-8000-00000000000a', 'Família Intrusa Teste')$$,
  '42501', null, 'Celomar não cria família na Luto'
);
select throws_ok(
  $$insert into gestor.household_members (household_id, person_id, relationship)
    values ('10100000-0000-4000-8000-000000000a11', '10100000-0000-4000-8000-000000000c01', 'INTRUSO')$$,
  '42501', null, 'Celomar não põe ninguém numa família da Luto'
);
select throws_ok(
  $$insert into gestor.subscriptions (organization_id, order_item_id, contract_id, household_id, product_id,
      product_version_id, product_code, snapshot)
    select '10100000-0000-4000-8000-00000000000a', gen_random_uuid(), '10100000-0000-4000-8000-000000000a31',
      '10100000-0000-4000-8000-000000000a11', gen_random_uuid(), gen_random_uuid(), 'FUNERAL', '{}'::jsonb$$,
  '42501', null, 'Celomar não cria assinatura na Luto'
);
select throws_ok(
  $$insert into gestor.subscription_members (organization_id, subscription_id, person_id, role)
    values ('10100000-0000-4000-8000-00000000000a', '10100000-0000-4000-8000-000000000a41',
      '10100000-0000-4000-8000-000000000c01', 'DEPENDENT')$$,
  '42501', null, 'Celomar não inclui beneficiário em assinatura da Luto'
);
select throws_ok(
  $$insert into gestor.funeral_coverages (organization_id, subscription_id, benefit_id)
    values ('10100000-0000-4000-8000-00000000000a', '10100000-0000-4000-8000-000000000a42', gen_random_uuid())$$,
  '42501', null, 'Celomar não cria cobertura funerária na Luto'
);
select throws_ok(
  $$insert into gestor.assistance_requests (organization_id, subscription_id, covered_person_id, number)
    values ('10100000-0000-4000-8000-00000000000a', '10100000-0000-4000-8000-000000000a41',
      '10100000-0000-4000-8000-000000000a01', 'PGT101-AST-INTRUSO')$$,
  '42501', null, 'Celomar não abre assistência funerária na Luto'
);
select throws_ok(
  $$insert into gestor.telemedicine_enrollments (organization_id, subscription_member_id, idempotency_key)
    values ('10100000-0000-4000-8000-00000000000a', '10100000-0000-4000-8000-000000000a51', 'pgtap-101-intruso')$$,
  '42501', null, 'Celomar não matricula ninguém na telemedicina da Luto'
);
select is(
  pg_temp.affected($$update gestor.people set full_name = 'Alterado pelo Celomar'
    where id = '10100000-0000-4000-8000-000000000a01'$$)
  + pg_temp.affected($$update gestor.households set display_name = 'Alterado pelo Celomar'
    where id = '10100000-0000-4000-8000-000000000a11'$$)
  + pg_temp.affected($$update gestor.household_members set relationship = 'ALTERADO'
    where household_id = '10100000-0000-4000-8000-000000000a11'$$),
  0,
  'Celomar não altera pessoas, famílias nem dependentes da Luto'
);
select is(
  pg_temp.affected($$update gestor.subscriptions set status = 'CANCELLED'
    where organization_id = '10100000-0000-4000-8000-00000000000a'$$)
  + pg_temp.affected($$update gestor.subscription_members set status = 'CANCELLED'
    where organization_id = '10100000-0000-4000-8000-00000000000a'$$)
  + pg_temp.affected($$update gestor.funeral_coverages set status = 'CANCELLED'
    where organization_id = '10100000-0000-4000-8000-00000000000a'$$)
  + pg_temp.affected($$update gestor.assistance_requests set status = 'CANCELLED'
    where organization_id = '10100000-0000-4000-8000-00000000000a'$$)
  + pg_temp.affected($$update gestor.telemedicine_enrollments set status = 'CANCELLED'
    where organization_id = '10100000-0000-4000-8000-00000000000a'$$),
  0,
  'Celomar não cancela assinatura, beneficiário, cobertura, assistência nem telemedicina da Luto'
);
select is(
  pg_temp.affected($$delete from gestor.household_members where household_id = '10100000-0000-4000-8000-000000000a11'$$)
  + pg_temp.affected($$delete from gestor.telemedicine_enrollments where id = '10100000-0000-4000-8000-000000000a81'$$)
  + pg_temp.affected($$delete from gestor.assistance_requests where id = '10100000-0000-4000-8000-000000000a71'$$),
  0,
  'Celomar não apaga dependentes, telemedicina nem assistência da Luto'
);

-- ---------------------------------------------------------------------------
-- Escrita: a Luto não grava no Celomar
-- ---------------------------------------------------------------------------
set local request.jwt.claims to '{"sub":"10100000-0000-4000-8000-000000000102","role":"authenticated"}';
select lives_ok(
  $$insert into gestor.people (organization_id, full_name)
    values ('10100000-0000-4000-8000-00000000000a', 'Novo Cliente Luto Teste')$$,
  'controle: vendedor da Luto cadastra pessoa na própria empresa'
);
select throws_ok(
  $$insert into gestor.people (organization_id, full_name)
    values ('10100000-0000-4000-8000-00000000000c', 'Pessoa Intrusa Teste')$$,
  '42501', null, 'vendedor da Luto não cria pessoa no Celomar'
);
select throws_ok(
  $$insert into gestor.households (organization_id, display_name)
    values ('10100000-0000-4000-8000-00000000000c', 'Família Intrusa Teste')$$,
  '42501', null, 'vendedor da Luto não cria família no Celomar'
);
select throws_ok(
  $$insert into gestor.household_members (household_id, person_id, relationship)
    values ('10100000-0000-4000-8000-000000000c11', '10100000-0000-4000-8000-000000000a01', 'INTRUSO')$$,
  '42501', null, 'vendedor da Luto não põe ninguém num cadastro do Celomar'
);
select throws_ok(
  $$update gestor.people set organization_id = '10100000-0000-4000-8000-00000000000c'
    where id = '10100000-0000-4000-8000-000000000a02'$$,
  '42501', null, 'vendedor da Luto não move pessoa da Luto para o Celomar'
);
select is(
  pg_temp.affected($$update gestor.people set full_name = 'Alterado pela Luto'
    where id = '10100000-0000-4000-8000-000000000c01'$$)
  + pg_temp.affected($$update gestor.households set display_name = 'Alterado pela Luto'
    where id = '10100000-0000-4000-8000-000000000c11'$$)
  + pg_temp.affected($$delete from gestor.household_members where household_id = '10100000-0000-4000-8000-000000000c11'$$),
  0,
  'vendedor da Luto não altera nem apaga dados do Celomar'
);
set local request.jwt.claims to '{"sub":"10100000-0000-4000-8000-000000000101","role":"authenticated"}';
select throws_ok(
  $$insert into gestor.subscriptions (organization_id, order_item_id, contract_id, household_id, product_id,
      product_version_id, product_code, snapshot)
    select '10100000-0000-4000-8000-00000000000c', gen_random_uuid(), gen_random_uuid(),
      '10100000-0000-4000-8000-000000000c11', gen_random_uuid(), gen_random_uuid(), 'FUNERAL', '{}'::jsonb$$,
  '42501', null, 'administrador da Luto não cria assinatura no Celomar'
);
select throws_ok(
  $$insert into gestor.telemedicine_enrollments (organization_id, subscription_member_id, idempotency_key)
    values ('10100000-0000-4000-8000-00000000000c', '10100000-0000-4000-8000-000000000a52', 'pgtap-101-intruso-c')$$,
  '42501', null, 'administrador da Luto não matricula telemedicina em nome do Celomar'
);

-- Vendedor não grava cobrança nem comissão (já protegido por finance.write e
-- commission.write desde 202609190008). O resto do financeiro está no bloco L18 abaixo.
set local request.jwt.claims to '{"sub":"10100000-0000-4000-8000-000000000102","role":"authenticated"}';
select throws_ok(
  $$insert into gestor.charges (organization_id, invoice_id, provider, idempotency_key, method, amount_cents, due_date)
    values ('10100000-0000-4000-8000-00000000000a', gen_random_uuid(), 'ASAAS', 'pgtap-101-charge', 'PIX', 100,
      current_date)$$,
  '42501', null, 'vendedor da Luto não cria cobrança'
);
select throws_ok(
  $$insert into gestor.commission_entries (organization_id, seller_id, order_item_id, commission_rule_id,
      product_code, amount_cents, rule_snapshot)
    values ('10100000-0000-4000-8000-00000000000a', gen_random_uuid(), '10100000-0000-4000-8000-000000000a22',
      gen_random_uuid(), 'FUNERAL', 100, '{}'::jsonb)$$,
  '42501', null, 'vendedor da Luto não lança comissão'
);

set local request.jwt.claims to '';
reset role;

select ok(
  (select full_name from gestor.people where id = '10100000-0000-4000-8000-000000000a01') = 'Titular Luto Teste'
  and (select full_name from gestor.people where id = '10100000-0000-4000-8000-000000000c01') = 'Cliente Celomar Teste'
  and (select organization_id from gestor.people where id = '10100000-0000-4000-8000-000000000a02') = '10100000-0000-4000-8000-00000000000a'
  and (select display_name from gestor.households where id = '10100000-0000-4000-8000-000000000a11') = 'Família Luto Teste'
  and (select count(*) from gestor.household_members where household_id in (
        '10100000-0000-4000-8000-000000000a11', '10100000-0000-4000-8000-000000000c11')) = 3
  and (select count(*) from gestor.subscriptions where organization_id = '10100000-0000-4000-8000-00000000000a' and status = 'ACTIVE') = 2
  and (select status from gestor.telemedicine_enrollments where id = '10100000-0000-4000-8000-000000000a81') = 'ACTIVE'
  and (select status from gestor.assistance_requests where id = '10100000-0000-4000-8000-000000000a71') = 'OPEN',
  'conferência como postgres: nenhum dado de uma empresa foi mudado pela outra'
);

-- ---------------------------------------------------------------------------
-- Visitante (anon)
-- ---------------------------------------------------------------------------
set local role anon;
set local request.jwt.claims to '{"role":"anon"}';
select is(
  pg_temp.visible('select 1 from gestor.people')
  + pg_temp.visible('select 1 from gestor.households')
  + pg_temp.visible('select 1 from gestor.household_members'),
  0,
  'visitante não lê pessoas, famílias nem dependentes'
);
select is(
  pg_temp.visible('select 1 from gestor.subscriptions')
  + pg_temp.visible('select 1 from gestor.subscription_members')
  + pg_temp.visible('select 1 from gestor.funeral_coverages')
  + pg_temp.visible('select 1 from gestor.assistance_requests')
  + pg_temp.visible('select 1 from gestor.telemedicine_enrollments'),
  0,
  'visitante não lê assinaturas, beneficiários, coberturas, assistência nem telemedicina'
);
select is(
  pg_temp.visible('select 1 from gestor.app_customer_directory')
  + pg_temp.visible('select 1 from gestor.app_customer_360_directory')
  + pg_temp.visible('select 1 from gestor.app_telemedicine_directory'),
  0,
  'visitante não lê as telas de clientes, visão 360 e telemedicina'
);
select throws_ok(
  $$insert into gestor.people (organization_id, full_name)
    values ('10100000-0000-4000-8000-00000000000a', 'Pessoa Anônima Teste')$$,
  '42501', null, 'visitante não cria pessoa'
);
select is(
  pg_temp.affected($$update gestor.people set full_name = 'Alterado por visitante'$$)
  + pg_temp.affected($$update gestor.subscriptions set status = 'CANCELLED'$$),
  0,
  'visitante não altera pessoas nem assinaturas'
);
reset role;
set local request.jwt.claims to '';

-- Nenhuma função do schema gestor executável por anon, fora as de extensões
-- (pgcrypto, citext...). Os nomes da API do pgTAP também ficam de fora: no
-- Supabase o pgTAP mora no schema extensions; no PGlite local (shim) fica em gestor.
select is(
  (select coalesce(array_agg(p.oid::regprocedure::text order by p.oid::regprocedure::text), '{}'::text[])
   from pg_proc p
   join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'gestor'
     and has_function_privilege('anon', p.oid, 'execute')
     and not exists (
       select 1 from pg_depend d
       where d.classid = 'pg_proc'::regclass and d.objid = p.oid and d.deptype = 'e'
     )
     and p.proname not in (
       'plan', 'no_plan', 'finish', 'ok', 'is', 'isnt', 'matches', 'imatches', 'alike', 'unalike',
       'pass', 'fail', 'diag', 'todo', 'skip', 'has_table', 'has_view', 'has_column', 'has_function',
       'is_definer', 'row_security_active', 'policies_are', 'table_privs_are', 'throws_ok',
       'throws_like', 'lives_ok', 'has_trigger', 'results_eq', 'set_eq', 'bag_eq', 'cmp_ok',
       -- Runtime público por domínio; gestor_200 cobre que anon só recebe marca e módulos.
       'get_tenant_runtime'
     )),
  '{}'::text[],
  'visitante não executa nenhuma função do schema gestor fora do runtime público'
);
select ok(not has_schema_privilege('anon', 'gestor_private', 'usage'), 'visitante não usa o schema gestor_private');

-- ---------------------------------------------------------------------------
-- raw_user_meta_data não dá acesso a outra empresa
-- ---------------------------------------------------------------------------
-- O vendedor da Luto troca o próprio user_metadata (supabase.auth.updateUser) pedindo o Celomar.
update auth.users
set raw_user_meta_data = '{"full_name":"Vendedor Luto Teste","tenant_slug":"pgtap-101-celomar","requested_role":"OWNER","tenant_role":"OWNER","organization_id":"10100000-0000-4000-8000-00000000000c"}'
where id = '10100000-0000-4000-8000-000000000102';
select is(pg_temp.memberships('10100000-0000-4000-8000-000000000102'), 1,
  'vendedor continua só com o vínculo da Luto depois de mexer no user_metadata');
select is(pg_temp.roles_of('10100000-0000-4000-8000-000000000102', '10100000-0000-4000-8000-00000000000a'), 'SELLER',
  'vendedor continua SELLER (o user_metadata não troca o papel)');

set local role authenticated;
set local request.jwt.claims to '{"sub":"10100000-0000-4000-8000-000000000102","role":"authenticated","user_metadata":{"tenant_slug":"pgtap-101-celomar","requested_role":"OWNER"}}';
select is(
  pg_temp.visible($$select 1 from gestor.people where organization_id = '10100000-0000-4000-8000-00000000000c'$$)
  + pg_temp.visible($$select 1 from gestor.households where organization_id = '10100000-0000-4000-8000-00000000000c'$$),
  0,
  'mesmo com o user_metadata pedindo o Celomar, o vendedor não vê dados do Celomar'
);
select throws_ok(
  $$insert into gestor.people (organization_id, full_name)
    values ('10100000-0000-4000-8000-00000000000c', 'Pessoa Intrusa Teste')$$,
  '42501', null, 'mesmo com o user_metadata pedindo o Celomar, o vendedor não grava no Celomar'
);
set local request.jwt.claims to '';
reset role;

-- O administrador do Celomar faz o mesmo pedindo a Luto.
update auth.users
set raw_user_meta_data = '{"full_name":"Admin Celomar Teste","tenant_slug":"pgtap-101-luto","requested_role":"OWNER"}'
where id = '10100000-0000-4000-8000-000000000201';
select is(pg_temp.roles_of('10100000-0000-4000-8000-000000000201', '10100000-0000-4000-8000-00000000000a'), '',
  'administrador do Celomar não ganha papel na Luto pelo user_metadata');

-- Alguém sem convite se cadastra pedindo a Luto no user_metadata.
insert into auth.users (id, email, raw_user_meta_data, email_confirmed_at) values (
  '10100000-0000-4000-8000-000000000301', 'sem.convite@pgtap101.test',
  '{"full_name":"Sem Convite Teste","tenant_slug":"pgtap-101-luto","requested_role":"OWNER"}', now()
);
select is(pg_temp.memberships('10100000-0000-4000-8000-000000000301'), 0,
  'cadastro sem convite pedindo a Luto no user_metadata não cria vínculo');
set local role authenticated;
set local request.jwt.claims to '{"sub":"10100000-0000-4000-8000-000000000301","role":"authenticated"}';
select is(
  pg_temp.visible('select 1 from gestor.people')
  + pg_temp.visible('select 1 from gestor.households')
  + pg_temp.visible('select 1 from gestor.subscriptions')
  + pg_temp.visible('select 1 from gestor.telemedicine_enrollments'),
  0,
  'usuário sem convite não vê nada da Luto nem do Celomar'
);
select throws_ok(
  $$insert into gestor.people (organization_id, full_name)
    values ('10100000-0000-4000-8000-00000000000a', 'Pessoa Sem Convite Teste')$$,
  '42501', null, 'usuário sem convite não grava na Luto'
);
set local request.jwt.claims to '';
reset role;

-- ---------------------------------------------------------------------------
-- L18: permissões por papel (202610200310_rls_por_papel)
-- ---------------------------------------------------------------------------
set local role authenticated;

-- L18: vendedor não grava no financeiro (JWT do vendedor da Luto, 102)
set local request.jwt.claims to '{"sub":"10100000-0000-4000-8000-000000000102","role":"authenticated"}';
select throws_ok(
  $$insert into gestor.invoices (organization_id, household_id, number, issue_date, due_date, subtotal_cents, total_cents)
    values ('10100000-0000-4000-8000-00000000000a', '10100000-0000-4000-8000-000000000a11', 'PGT101-FAT-1',
      current_date, current_date + 10, 100, 100)$$,
  '42501', null, 'vendedor da Luto não cria fatura'
);
select is(
  pg_temp.affected($$update gestor.invoices set status = 'CANCELLED'
    where organization_id = '10100000-0000-4000-8000-00000000000a'$$),
  0,
  'vendedor da Luto não altera fatura'
);

-- L18: vendedor não mexe na regra de comissão nem na divisão do pagamento
select throws_ok(
  $$insert into gestor.commission_rules (organization_id, code, product_code, version, mode, basis_points, basis, effective_from)
    values ('10100000-0000-4000-8000-00000000000a', 'PGT101-COM', 'FUNERAL', 1, 'PERCENTAGE', 10000, 'FIRST_PAYMENT', current_date)$$,
  '42501', null, 'vendedor da Luto não cria regra de comissão'
);
select throws_ok(
  $$insert into gestor.split_rules (organization_id, code, product_code, version, effective_from)
    values ('10100000-0000-4000-8000-00000000000a', 'PGT101-SPLIT', 'FUNERAL', 1, current_date)$$,
  '42501', null, 'vendedor da Luto não cria regra de divisão do pagamento'
);

-- L18: fila de integração e conexões só do servidor
select throws_ok(
  $$insert into gestor.integration_inbox (organization_id, provider, event_id, event_type, payload)
    values ('10100000-0000-4000-8000-00000000000a', 'MOBIMEDICAL', 'pgtap-101-evt-1', 'BENEFICIARY_CANCELLED',
      '{"beneficiaryId":"pgtap-101-mm-a81"}'::jsonb)$$,
  '42501', null, 'vendedor da Luto não injeta evento na fila de entrada'
);
select throws_ok(
  $$insert into gestor.integration_outbox (organization_id, destination, event_type, aggregate_type, aggregate_id,
      correlation_id, payload)
    values ('10100000-0000-4000-8000-00000000000a', 'EVA', 'pgtap.test', 'person',
      '10100000-0000-4000-8000-000000000a01', gen_random_uuid(), '{}'::jsonb)$$,
  '42501', null, 'vendedor da Luto não injeta mensagem na fila de saída'
);
select is(
  pg_temp.affected($$update gestor.integration_connections set mode = 'PRODUCTION'
    where organization_id = '10100000-0000-4000-8000-00000000000a'$$),
  0,
  'vendedor da Luto não troca integração para produção'
);

-- L18: leitura de dados de óbito por papel. Quem pode ver ainda depende
-- da resposta do cliente; aqui o vendedor não vê o acionamento de assistência.
select is(pg_temp.visible('select 1 from gestor.assistance_requests'), 0,
  'vendedor da Luto não lê acionamentos de assistência funerária');

-- L18: guarda por módulo. O Celomar (sem funeral_assistance) não abre
-- acionamento funerário nem na própria empresa (JWT do admin do Celomar, 201).
-- Sem política de inclusão: a assistência só nasce pelo comando do servidor.
set local request.jwt.claims to '{"sub":"10100000-0000-4000-8000-000000000201","role":"authenticated"}';
select throws_ok(
  $$insert into gestor.assistance_requests (organization_id, subscription_id, covered_person_id, number)
    values ('10100000-0000-4000-8000-00000000000c', gen_random_uuid(),
      '10100000-0000-4000-8000-000000000c01', 'PGT101-AST-CEL')$$,
  '42501', null, 'empresa sem módulo funerário não abre assistência funerária'
);

-- L18 (vínculo entre empresas): a política de household_members confere
-- também a empresa da pessoa: o admin da Luto (101) não põe a
-- pessoa do Celomar (c01) numa família da Luto.
set local request.jwt.claims to '{"sub":"10100000-0000-4000-8000-000000000101","role":"authenticated"}';
select throws_ok(
  $$insert into gestor.household_members (household_id, person_id, relationship)
    values ('10100000-0000-4000-8000-000000000a11', '10100000-0000-4000-8000-000000000c01', 'INTRUSO')$$,
  '42501', null, 'Luto não põe pessoa do Celomar numa família da Luto'
);

set local request.jwt.claims to '';
reset role;

select * from finish();
rollback;

-- Fora do banco: o integration-worker já procura a matrícula da MobiMedical
-- pela empresa do evento e pelo external_id (L8, processMobiMedical), e a
-- integration_inbox agora só recebe evento pelo servidor (L18).
