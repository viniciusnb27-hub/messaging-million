-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/tests/103_luto_sellers.test.sql
begin;
select plan(92);

-- Cadastro real de vendedores (migration 202610180020_luto_sellers).
-- Dados fictícios: nenhuma pessoa, e-mail ou documento real.

-- ---------------------------------------------------------------------------
-- Estrutura, RLS e privilégios
-- ---------------------------------------------------------------------------
select has_function('gestor', 'sales_team_context', array['jsonb'], 'contexto da equipe existe');
select has_function('gestor', 'command_create_seller', array['jsonb'], 'comando de criar vendedor existe');
select has_function('gestor', 'command_update_seller', array['jsonb'], 'comando de editar vendedor existe');
select has_function('gestor', 'command_set_seller_status', array['jsonb'], 'comando de suspender/reativar existe');
select has_function('gestor', 'command_assign_seller_supervisor', array['jsonb'], 'comando de trocar supervisor existe');
select has_function('gestor', 'command_transfer_seller_portfolio', array['jsonb'], 'comando de transferir carteira existe');
select has_function('gestor', 'command_link_seller_access', array['jsonb'], 'comando de ligar conta de acesso existe');
select is_definer('gestor', 'command_create_seller', array['jsonb'], 'criar vendedor roda como SECURITY DEFINER');
select ok(
  (select bool_and(coalesce(array_to_string(p.proconfig, ','), '') = 'search_path=""')
   from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where (n.nspname = 'gestor' and p.proname in (
            'sales_team_context', 'command_create_seller', 'command_update_seller',
            'command_set_seller_status', 'command_assign_seller_supervisor',
            'command_transfer_seller_portfolio', 'command_link_seller_access'))
      or (n.nspname = 'gestor_private' and (p.proname like 'sales_team_%' or p.proname in (
            'apply_sales_team_roles', 'can_manage_sales_team', 'assert_can_manage_sales_team',
            'current_seller_id', 'sync_seller_team_membership', 'guard_customer_account_owner_change')))),
  'funções novas fixam search_path vazio'
);
select ok(
  not has_function_privilege('anon', 'gestor.command_create_seller(jsonb)', 'execute')
  and not has_function_privilege('anon', 'gestor.command_update_seller(jsonb)', 'execute')
  and not has_function_privilege('anon', 'gestor.command_set_seller_status(jsonb)', 'execute')
  and not has_function_privilege('anon', 'gestor.command_assign_seller_supervisor(jsonb)', 'execute')
  and not has_function_privilege('anon', 'gestor.command_transfer_seller_portfolio(jsonb)', 'execute')
  and not has_function_privilege('anon', 'gestor.command_link_seller_access(jsonb)', 'execute')
  and not has_function_privilege('anon', 'gestor.sales_team_context(jsonb)', 'execute'),
  'anon não executa comandos da equipe'
);
select ok(
  has_function_privilege('authenticated', 'gestor.command_create_seller(jsonb)', 'execute')
  and has_function_privilege('authenticated', 'gestor.sales_team_context(jsonb)', 'execute'),
  'authenticated chama os comandos (a permissão é conferida dentro)'
);
select ok(
  not has_function_privilege('authenticated', 'gestor_private.sales_team_lock_seller(uuid, uuid)', 'execute')
  and not has_function_privilege('authenticated', 'gestor_private.sales_team_link_access(uuid, uuid, text, boolean)', 'execute')
  and not has_function_privilege('authenticated', 'gestor_private.apply_sales_team_roles(uuid)', 'execute')
  and not has_function_privilege('authenticated', 'gestor_private.sync_seller_team_membership(uuid)', 'execute'),
  'funções internas não ficam expostas a authenticated'
);
select table_privs_are('gestor', 'sellers', 'authenticated', array['SELECT'], 'authenticated só lê sellers');
select table_privs_are('gestor', 'seller_teams', 'authenticated', array['SELECT'], 'authenticated só lê seller_teams');
select table_privs_are('gestor', 'seller_team_members', 'authenticated', array['SELECT'], 'authenticated só lê seller_team_members');
select table_privs_are('gestor', 'employees', 'authenticated', array['SELECT'], 'authenticated só lê employees');
select table_privs_are('gestor', 'sellers', 'anon', array[]::text[], 'anon sem acesso a sellers');
select policies_are('gestor', 'sellers', array['sellers_member_read'], 'sellers só tem política de leitura');
select policies_are('gestor', 'employees', array['employees_member_read'], 'employees só tem política de leitura');
select policies_are(
  'gestor', 'seller_team_members', array['seller_team_members_member_read'],
  'seller_team_members perdeu a escrita por sales.write'
);
select has_column('gestor', 'v_team_summary', 'supervisor_seller_id', 'resumo da equipe expõe o supervisor');
select has_column('gestor', 'v_team_summary', 'portfolio_count', 'resumo da equipe expõe o tamanho da carteira');
select has_column('gestor', 'v_team_summary', 'access_linked', 'resumo da equipe expõe a ligação com a conta de acesso');
select ok(
  (select coalesce(array_to_string(reloptions, ','), '') like '%security_invoker=true%'
   from pg_class where oid = 'gestor.v_team_summary'::regclass),
  'resumo da equipe continua respeitando a RLS de quem consulta'
);
select has_trigger('gestor', 'customer_accounts', 'customer_accounts_owner_seller_guard', 'troca de vendedor do cliente tem guarda');

-- ---------------------------------------------------------------------------
-- Fixtures: empresa A (com módulo sellers) e empresa B (sem)
-- ---------------------------------------------------------------------------
insert into auth.users (id, email, email_confirmed_at, raw_user_meta_data) values
  ('a6000000-0000-4000-8000-000000000001', 'admin-a@pgtap.test', now(), '{"full_name":"Admin A"}'),
  ('a6000000-0000-4000-8000-000000000002', 'gestor-a@pgtap.test', now(), '{"full_name":"Gestor A"}'),
  ('a6000000-0000-4000-8000-000000000003', 'vendedor-a@pgtap.test', now(), '{"full_name":"Vendedor A"}'),
  ('a6000000-0000-4000-8000-000000000004', 'acesso-a@pgtap.test', now(), '{"full_name":"Acesso A"}'),
  ('a6000000-0000-4000-8000-000000000005', 'admin-b@pgtap.test', now(), '{"full_name":"Admin B"}'),
  ('a6000000-0000-4000-8000-000000000006', 'fora@pgtap.test', now(), '{"full_name":"Fora"}');

insert into gestor.profiles (id, full_name)
select id, raw_user_meta_data->>'full_name' from auth.users
where id::text like 'a6000000-%'
on conflict (id) do nothing;

insert into gestor.organizations (id, legal_name, trade_name, slug) values
  ('a6100000-0000-4000-8000-00000000000a', 'Funerária Teste A Ltda', 'Funerária A', 'pgtap-sellers-a'),
  ('a6100000-0000-4000-8000-00000000000b', 'Empresa Teste B Ltda', 'Empresa B', 'pgtap-sellers-b');

select gestor_private.apply_default_tenant_roles('a6100000-0000-4000-8000-00000000000a');
select gestor_private.apply_default_tenant_roles('a6100000-0000-4000-8000-00000000000b');

insert into gestor.platform_modules (code, name, category)
values ('sellers', 'Sellers', 'CORE')
on conflict (code) do nothing;
insert into gestor.platform_tenants (id, organization_id, slug, status) values
  ('a6200000-0000-4000-8000-00000000000a', 'a6100000-0000-4000-8000-00000000000a', 'pgtap-sellers-a', 'ACTIVE'),
  ('a6200000-0000-4000-8000-00000000000b', 'a6100000-0000-4000-8000-00000000000b', 'pgtap-sellers-b', 'ACTIVE');
insert into gestor.tenant_module_entitlements (tenant_id, organization_id, module_code, enabled, source) values
  ('a6200000-0000-4000-8000-00000000000a', 'a6100000-0000-4000-8000-00000000000a', 'sellers', true, 'OVERRIDE');

select ok(
  exists (
    select 1 from gestor.roles r
    join gestor.role_permissions rp on rp.role_id = r.id
    join gestor.permissions p on p.id = rp.permission_id
    where r.organization_id = 'a6100000-0000-4000-8000-00000000000a'
      and r.code = 'SALES_MANAGER' and p.code = 'team.write'
  ),
  'empresa com módulo sellers ganha o papel Gestor comercial com team.write'
);
select ok(
  not exists (
    select 1 from gestor.roles r
    where r.organization_id = 'a6100000-0000-4000-8000-00000000000b' and r.code = 'SALES_MANAGER'
  ),
  'empresa sem módulo sellers não ganha papel novo'
);
select ok(
  not exists (
    select 1 from gestor.roles r
    join gestor.role_permissions rp on rp.role_id = r.id
    join gestor.permissions p on p.id = rp.permission_id
    where r.organization_id = 'a6100000-0000-4000-8000-00000000000a'
      and r.code = 'SELLER' and p.code in ('team.write', 'admin.full')
  ),
  'papel Vendedor não gerencia a equipe'
);

insert into gestor.organization_memberships (id, organization_id, profile_id, status) values
  ('a6300000-0000-4000-8000-000000000001', 'a6100000-0000-4000-8000-00000000000a', 'a6000000-0000-4000-8000-000000000001', 'ACTIVE'),
  ('a6300000-0000-4000-8000-000000000002', 'a6100000-0000-4000-8000-00000000000a', 'a6000000-0000-4000-8000-000000000002', 'ACTIVE'),
  ('a6300000-0000-4000-8000-000000000003', 'a6100000-0000-4000-8000-00000000000a', 'a6000000-0000-4000-8000-000000000003', 'ACTIVE'),
  ('a6300000-0000-4000-8000-000000000004', 'a6100000-0000-4000-8000-00000000000a', 'a6000000-0000-4000-8000-000000000004', 'ACTIVE'),
  ('a6300000-0000-4000-8000-000000000005', 'a6100000-0000-4000-8000-00000000000b', 'a6000000-0000-4000-8000-000000000005', 'ACTIVE');

insert into gestor.membership_roles (membership_id, role_id)
select v.membership_id, r.id
from (values
  ('a6300000-0000-4000-8000-000000000001'::uuid, 'a6100000-0000-4000-8000-00000000000a'::uuid, 'OWNER'),
  ('a6300000-0000-4000-8000-000000000002'::uuid, 'a6100000-0000-4000-8000-00000000000a'::uuid, 'SALES_MANAGER'),
  ('a6300000-0000-4000-8000-000000000003'::uuid, 'a6100000-0000-4000-8000-00000000000a'::uuid, 'SELLER'),
  ('a6300000-0000-4000-8000-000000000004'::uuid, 'a6100000-0000-4000-8000-00000000000a'::uuid, 'SELLER'),
  ('a6300000-0000-4000-8000-000000000005'::uuid, 'a6100000-0000-4000-8000-00000000000b'::uuid, 'OWNER')
) as v(membership_id, organization_id, role_code)
join gestor.roles r on r.organization_id = v.organization_id and r.code = v.role_code;

-- Carteira: três famílias fictícias da empresa A.
insert into gestor.households (id, organization_id, display_name) values
  ('a6400000-0000-4000-8000-000000000001', 'a6100000-0000-4000-8000-00000000000a', 'Família Teste Um'),
  ('a6400000-0000-4000-8000-000000000002', 'a6100000-0000-4000-8000-00000000000a', 'Família Teste Dois'),
  ('a6400000-0000-4000-8000-000000000003', 'a6100000-0000-4000-8000-00000000000a', 'Família Teste Três');

create temporary table l6_ctx (key text primary key, value uuid);
grant all on l6_ctx to public;

-- ---------------------------------------------------------------------------
-- Gestor comercial da empresa A cria e gere a equipe
-- ---------------------------------------------------------------------------
set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"a6000000-0000-4000-8000-000000000002","role":"authenticated"}', true);

select is(
  (gestor.sales_team_context('{"tenantSlug":"pgtap-sellers-a"}')->>'canManage')::boolean,
  true,
  'gestor comercial pode gerenciar a equipe'
);

insert into l6_ctx
select 'sup', (gestor.command_create_seller(
  '{"tenantSlug":"pgtap-sellers-a","fullName":"Supervisora Teste","teamRole":"SUPERVISOR","teamName":"Equipe Centro"}'
)->>'sellerId')::uuid;
insert into l6_ctx
select 'v1', (gestor.command_create_seller(jsonb_build_object(
  'organizationId', 'a6100000-0000-4000-8000-00000000000a',
  'fullName', '  Vendedor   Teste Um ',
  'teamName', 'equipe centro',
  'supervisorSellerId', (select value from l6_ctx where key = 'sup')
))->>'sellerId')::uuid;
insert into l6_ctx
select 'v2', (gestor.command_create_seller(
  '{"organizationId":"a6100000-0000-4000-8000-00000000000a","fullName":"Vendedora Teste Dois","referralCode":"joao-01","employeeNumber":"M-002","idempotencyKey":"pgtap-create-v2"}'
)->>'sellerId')::uuid;

select is(
  (select count(*)::integer from gestor.sellers where organization_id = 'a6100000-0000-4000-8000-00000000000a'),
  3,
  'três vendedores criados fora da demonstração'
);
select is(
  (select array_agg(referral_code::text order by referral_code) from gestor.sellers
   where organization_id = 'a6100000-0000-4000-8000-00000000000a'),
  array['JOAO-01', 'VEND001', 'VEND002'],
  'código de indicação vazio é gerado; o informado fica em maiúsculas'
);
select is(
  (select full_name from gestor.v_team_summary where id = (select value from l6_ctx where key = 'v1')),
  'Vendedor Teste Um',
  'nome é gravado sem espaços sobrando'
);
select is(
  (select count(*)::integer from gestor.seller_teams where organization_id = 'a6100000-0000-4000-8000-00000000000a'),
  1,
  'nome de equipe repetido (sem diferenciar maiúsculas) reaproveita a equipe'
);
select is(
  (select supervisor_name from gestor.v_team_summary where id = (select value from l6_ctx where key = 'v1')),
  'Supervisora Teste',
  'resumo mostra o supervisor do vendedor'
);
select is(
  (select status from gestor.v_team_summary where id = (select value from l6_ctx where key = 'v2')),
  'ACTIVE',
  'vendedor novo já nasce ativo para o cadastro de clientes'
);
select is(
  (select count(*)::integer from gestor.seller_team_members m
   join gestor.seller_teams t on t.id = m.team_id
   where t.name = 'Equipe Centro' and m.status = 'ACTIVE'),
  2,
  'seller_team_members acompanha a equipe dos vendedores'
);
select is(
  gestor.command_create_seller(
    '{"organizationId":"a6100000-0000-4000-8000-00000000000a","fullName":"Vendedora Teste Dois","referralCode":"joao-01","employeeNumber":"M-002","idempotencyKey":"pgtap-create-v2"}'
  )->>'sellerId',
  (select value::text from l6_ctx where key = 'v2'),
  'repetir o mesmo pedido com a mesma chave não duplica o vendedor'
);
select throws_ok(
  $$select gestor.command_create_seller('{"tenantSlug":"pgtap-sellers-a","fullName":"Outra Pessoa","referralCode":"JOAO-01"}')$$,
  '23505', null,
  'código de indicação repetido é recusado'
);
select throws_ok(
  $$select gestor.command_create_seller('{"tenantSlug":"pgtap-sellers-a","fullName":"Outra Pessoa","referralCode":"com espaço"}')$$,
  '22023', null,
  'código de indicação inválido é recusado'
);
select throws_ok(
  $$select gestor.command_create_seller('{"tenantSlug":"pgtap-sellers-a","fullName":"Al"}')$$,
  '22023', null,
  'nome curto demais é recusado'
);
select throws_ok(
  $$select gestor.command_create_seller(jsonb_build_object(
    'tenantSlug', 'pgtap-sellers-a', 'fullName', 'Outra Pessoa',
    'supervisorSellerId', (select value from l6_ctx where key = 'v2')))$$,
  '22023', null,
  'só quem tem função de supervisor pode ser supervisor'
);

-- Editar
select is(
  gestor.command_update_seller(jsonb_build_object(
    'sellerId', (select value from l6_ctx where key = 'v2'),
    'fullName', 'Vendedora Teste Dois Silva',
    'referralCode', 'vend-dois',
    'teamName', 'Equipe Norte'
  ))->'changedFields',
  '["fullName", "referralCode", "team"]'::jsonb,
  'edição devolve os campos alterados'
);
select is(
  (select array[full_name, referral_code::text, team_name] from gestor.v_team_summary
   where id = (select value from l6_ctx where key = 'v2')),
  array['Vendedora Teste Dois Silva', 'VEND-DOIS', 'Equipe Norte'],
  'nome, código e equipe editados aparecem no resumo'
);
select is(
  gestor.command_update_seller(jsonb_build_object(
    'sellerId', (select value from l6_ctx where key = 'v2'), 'fullName', 'Vendedora Teste Dois Silva'
  ))->>'changed',
  'false',
  'edição sem mudança não grava nada'
);
select throws_ok(
  $$select gestor.command_update_seller(jsonb_build_object(
    'sellerId', (select value from l6_ctx where key = 'sup'), 'teamRole', 'SELLER'))$$,
  '55000', null,
  'supervisor com vendedores não vira vendedor'
);

-- Trocar supervisor
select is(
  gestor.command_assign_seller_supervisor(jsonb_build_object(
    'sellerId', (select value from l6_ctx where key = 'v2'),
    'supervisorSellerId', (select value from l6_ctx where key = 'sup')
  ))->>'supervisorSellerId',
  (select value::text from l6_ctx where key = 'sup'),
  'gestor troca o supervisor do vendedor'
);
select throws_ok(
  $$select gestor.command_assign_seller_supervisor(jsonb_build_object(
    'sellerId', (select value from l6_ctx where key = 'v2'),
    'supervisorSellerId', (select value from l6_ctx where key = 'v1')))$$,
  '22023', null,
  'vendedor comum não vira supervisor de outro'
);
select is(
  gestor.command_assign_seller_supervisor(jsonb_build_object(
    'sellerId', (select value from l6_ctx where key = 'v2'), 'supervisorSellerId', null
  ))->>'supervisorSellerId',
  null,
  'supervisor pode ser retirado'
);

-- Suspender e reativar
select is(
  gestor.command_set_seller_status(jsonb_build_object(
    'sellerId', (select value from l6_ctx where key = 'v1'), 'status', 'SUSPENDED', 'reason', 'Férias'
  ))->>'status',
  'SUSPENDED',
  'gestor suspende o vendedor'
);
select is(
  (select m.status from gestor.seller_team_members m where m.seller_id = (select value from l6_ctx where key = 'v1')),
  'INACTIVE',
  'suspensão inativa o vínculo com a equipe'
);
select throws_ok(
  $$select gestor.command_transfer_seller_portfolio(jsonb_build_object(
    'fromSellerId', (select value from l6_ctx where key = 'v2'),
    'toSellerId', (select value from l6_ctx where key = 'v1')))$$,
  '22023', null,
  'carteira não vai para vendedor suspenso'
);
select is(
  gestor.command_set_seller_status(jsonb_build_object(
    'sellerId', (select value from l6_ctx where key = 'v1'), 'status', 'ACTIVE'
  ))->>'status',
  'ACTIVE',
  'gestor reativa o vendedor'
);

-- Conta de acesso (opcional)
select is(
  gestor.command_link_seller_access(jsonb_build_object(
    'sellerId', (select value from l6_ctx where key = 'v1'), 'email', 'ACESSO-A@pgtap.test'
  ))->>'accessStatus',
  'LINKED',
  'vendedor é ligado à conta de acesso de um membro da empresa'
);
select throws_ok(
  $$select gestor.command_link_seller_access(jsonb_build_object(
    'sellerId', (select value from l6_ctx where key = 'v2'), 'profileId', 'a6000000-0000-4000-8000-000000000004'))$$,
  '23505', null,
  'a mesma conta não fica ligada a dois vendedores'
);
select throws_ok(
  $$select gestor.command_link_seller_access(jsonb_build_object(
    'sellerId', (select value from l6_ctx where key = 'v2'), 'email', 'fora@pgtap.test'))$$,
  'P0002', null,
  'e-mail de quem não é membro da empresa não liga conta'
);
select is(
  gestor.command_create_seller(
    '{"tenantSlug":"pgtap-sellers-a","fullName":"Vendedor Sem Conta","accessEmail":"fora@pgtap.test"}'
  )->>'accessStatus',
  'NOT_FOUND',
  'criar vendedor com e-mail sem conta na empresa não falha e avisa'
);

-- ---------------------------------------------------------------------------
-- Vendedor ligado vê o próprio cadastro; sem permissão, é barrado
-- ---------------------------------------------------------------------------
select set_config('request.jwt.claims', '{"sub":"a6000000-0000-4000-8000-000000000004","role":"authenticated"}', true);
select is(
  gestor_private.current_seller_id('a6100000-0000-4000-8000-00000000000a'),
  (select value from l6_ctx where key = 'v1'),
  'conta ligada encontra o próprio vendedor'
);

select set_config('request.jwt.claims', '{"sub":"a6000000-0000-4000-8000-000000000003","role":"authenticated"}', true);
select is(
  (gestor.sales_team_context('{"tenantSlug":"pgtap-sellers-a"}')->>'canManage')::boolean,
  false,
  'vendedor vê a tela, mas não pode gerenciar'
);
select ok(
  (select count(*) from gestor.v_team_summary where organization_id = 'a6100000-0000-4000-8000-00000000000a') = 4,
  'vendedor consulta a equipe da própria empresa'
);
select throws_ok(
  $$select gestor.command_create_seller('{"tenantSlug":"pgtap-sellers-a","fullName":"Vendedor Intruso"}')$$,
  '42501', null,
  'vendedor não cria vendedor'
);
select throws_ok(
  $$select gestor.command_set_seller_status(jsonb_build_object(
    'sellerId', (select value from l6_ctx where key = 'v2'), 'status', 'SUSPENDED'))$$,
  '42501', null,
  'vendedor não suspende vendedor'
);
select throws_ok(
  $$select gestor.command_update_seller(jsonb_build_object(
    'sellerId', (select value from l6_ctx where key = 'v1'), 'referralCode', 'MEU-CODIGO'))$$,
  '42501', null,
  'vendedor não edita vendedor'
);
select throws_ok(
  $$select gestor.command_transfer_seller_portfolio(jsonb_build_object(
    'fromSellerId', (select value from l6_ctx where key = 'v2'),
    'toSellerId', (select value from l6_ctx where key = 'v1')))$$,
  '42501', null,
  'vendedor não transfere carteira'
);
select throws_ok(
  $$insert into gestor.sellers (organization_id, employee_id, referral_code)
    select organization_id, employee_id, 'DIRETO' from gestor.sellers
    where id = (select value from l6_ctx where key = 'v1')$$,
  '42501', null,
  'vendedor não grava direto na tabela de vendedores'
);
select throws_ok(
  $$update gestor.sellers set status = 'ACTIVE' where id = (select value from l6_ctx where key = 'v2')$$,
  '42501', null,
  'vendedor não altera direto a situação de outro vendedor'
);
select throws_ok(
  $$update gestor.employees set membership_id = 'a6300000-0000-4000-8000-000000000003'
    where id = (select employee_id from gestor.sellers where id = (select value from l6_ctx where key = 'v2'))$$,
  '42501', null,
  'vendedor não se liga direto ao cadastro de outro vendedor'
);

-- Carteira fictícia ligada aos vendedores (como backend, sem JWT).
reset role;
select set_config('request.jwt.claims', '', true);
insert into gestor.customer_accounts (id, organization_id, account_kind, household_id, display_name, owner_seller_id)
select v.id, 'a6100000-0000-4000-8000-00000000000a', 'HOUSEHOLD', v.household_id, v.display_name,
       (select value from l6_ctx where key = v.owner_key)
from (values
  ('a6500000-0000-4000-8000-000000000001'::uuid, 'a6400000-0000-4000-8000-000000000001'::uuid, 'Família Teste Um', 'v2'),
  ('a6500000-0000-4000-8000-000000000002'::uuid, 'a6400000-0000-4000-8000-000000000002'::uuid, 'Família Teste Dois', 'v2'),
  ('a6500000-0000-4000-8000-000000000003'::uuid, 'a6400000-0000-4000-8000-000000000003'::uuid, 'Família Teste Três', 'v2')
) as v(id, household_id, display_name, owner_key);

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"a6000000-0000-4000-8000-000000000003","role":"authenticated"}', true);
select throws_ok(
  $$update gestor.customer_accounts set owner_seller_id = (select value from l6_ctx where key = 'v1')
    where id = 'a6500000-0000-4000-8000-000000000001'$$,
  '42501', null,
  'vendedor não troca direto o vendedor responsável do cliente'
);

-- ---------------------------------------------------------------------------
-- Outra empresa não enxerga nem mexe
-- ---------------------------------------------------------------------------
select set_config('request.jwt.claims', '{"sub":"a6000000-0000-4000-8000-000000000005","role":"authenticated"}', true);
select is(
  (select count(*)::integer from gestor.v_team_summary where organization_id = 'a6100000-0000-4000-8000-00000000000a'),
  0,
  'outra empresa não vê a equipe'
);
select is(
  (select count(*)::integer from gestor.sellers where organization_id = 'a6100000-0000-4000-8000-00000000000a'),
  0,
  'outra empresa não lê a tabela de vendedores'
);
select throws_ok(
  $$select gestor.sales_team_context('{"tenantSlug":"pgtap-sellers-a"}')$$,
  'P0002', null,
  'outra empresa não recebe o contexto da equipe'
);
select throws_ok(
  $$select gestor.command_create_seller('{"organizationId":"a6100000-0000-4000-8000-00000000000a","fullName":"Vendedor Intruso"}')$$,
  'P0002', null,
  'administrador de outra empresa não cria vendedor nela'
);
select throws_ok(
  $$select gestor.command_update_seller(jsonb_build_object(
    'sellerId', (select value from l6_ctx where key = 'v1'), 'fullName', 'Nome Trocado'))$$,
  'P0002', null,
  'administrador de outra empresa não edita vendedor dela'
);
select throws_ok(
  $$select gestor.command_transfer_seller_portfolio(jsonb_build_object(
    'fromSellerId', (select value from l6_ctx where key = 'v2'),
    'toSellerId', (select value from l6_ctx where key = 'v1')))$$,
  'P0002', null,
  'administrador de outra empresa não transfere carteira dela'
);
select throws_ok(
  $$select gestor.command_link_seller_access(jsonb_build_object(
    'sellerId', (select value from l6_ctx where key = 'v1'), 'unlink', true))$$,
  'P0002', null,
  'administrador de outra empresa não mexe na conta de acesso do vendedor dela'
);

-- ---------------------------------------------------------------------------
-- Transferência de carteira e desligamento (gestor comercial da empresa A)
-- ---------------------------------------------------------------------------
select set_config('request.jwt.claims', '{"sub":"a6000000-0000-4000-8000-000000000002","role":"authenticated"}', true);

select throws_ok(
  $$select gestor.command_set_seller_status(jsonb_build_object(
    'sellerId', (select value from l6_ctx where key = 'v2'), 'status', 'INACTIVE'))$$,
  '55000', null,
  'vendedor com carteira não é desligado'
);
select throws_ok(
  $$select gestor.command_transfer_seller_portfolio(jsonb_build_object(
    'fromSellerId', (select value from l6_ctx where key = 'v2'),
    'toSellerId', (select value from l6_ctx where key = 'v2')))$$,
  '22023', null,
  'transferir para o mesmo vendedor é recusado'
);
select throws_ok(
  $$select gestor.command_transfer_seller_portfolio(jsonb_build_object(
    'fromSellerId', (select value from l6_ctx where key = 'v1'),
    'toSellerId', (select value from l6_ctx where key = 'v2'),
    'customerAccountIds', jsonb_build_array('a6500000-0000-4000-8000-000000000001')))$$,
  '22023', null,
  'cliente fora da carteira de origem não é transferido'
);
select throws_ok(
  $$select gestor.command_transfer_seller_portfolio(jsonb_build_object(
    'fromSellerId', (select value from l6_ctx where key = 'v2'),
    'toSellerId', (select value from l6_ctx where key = 'v1'),
    'customerAccountIds', jsonb_build_array('não-é-uuid')))$$,
  '22023', null,
  'lista de clientes com identificador inválido é recusada'
);
select is(
  (gestor.command_transfer_seller_portfolio(jsonb_build_object(
    'fromSellerId', (select value from l6_ctx where key = 'v2'),
    'toSellerId', (select value from l6_ctx where key = 'v1'),
    'customerAccountIds', jsonb_build_array('a6500000-0000-4000-8000-000000000001'),
    'reason', 'Redistribuição da região'
  ))->>'transferredCount')::integer,
  1,
  'transferência parcial move só o cliente escolhido'
);
select is(
  (gestor.command_transfer_seller_portfolio(jsonb_build_object(
    'fromSellerId', (select value from l6_ctx where key = 'v2'),
    'toSellerId', (select value from l6_ctx where key = 'v1')
  ))->>'transferredCount')::integer,
  2,
  'transferência total move o resto da carteira'
);
select is(
  (select array[
     (select portfolio_count from gestor.v_team_summary where id = (select value from l6_ctx where key = 'v1')),
     (select portfolio_count from gestor.v_team_summary where id = (select value from l6_ctx where key = 'v2'))
   ]),
  array[3::bigint, 0::bigint],
  'resumo mostra a carteira depois da transferência'
);
select is(
  gestor.command_set_seller_status(jsonb_build_object(
    'sellerId', (select value from l6_ctx where key = 'v2'), 'status', 'INACTIVE', 'reason', 'Saiu da empresa'
  ))->>'status',
  'INACTIVE',
  'sem carteira, o vendedor pode ser desligado (nada é apagado)'
);
select throws_ok(
  $$select gestor.command_set_seller_status(jsonb_build_object(
    'sellerId', (select value from l6_ctx where key = 'sup'), 'status', 'INACTIVE'))$$,
  '55000', null,
  'supervisor com vendedores não é desligado'
);
select is(
  gestor.command_link_seller_access(jsonb_build_object(
    'sellerId', (select value from l6_ctx where key = 'v1'), 'unlink', true
  ))->>'accessLinked',
  'false',
  'conta de acesso pode ser desligada do vendedor'
);

-- Administrador (OWNER) também gerencia.
select set_config('request.jwt.claims', '{"sub":"a6000000-0000-4000-8000-000000000001","role":"authenticated"}', true);
select lives_ok(
  $$select gestor.command_create_seller('{"tenantSlug":"pgtap-sellers-a","fullName":"Vendedor Do Admin"}')$$,
  'administrador cria vendedor'
);

-- Backend (service_role, por exemplo a carga inicial da lista do cliente).
reset role;
set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select is(
  gestor.command_create_seller(
    '{"tenantSlug":"pgtap-sellers-a","fullName":"Vendedor Da Carga","referralCode":"CARGA-01"}'
  )->>'referralCode',
  'CARGA-01',
  'service_role cria vendedor para a carga inicial'
);

-- ---------------------------------------------------------------------------
-- Auditoria e histórico preservado
-- ---------------------------------------------------------------------------
reset role;
select set_config('request.jwt.claims', '', true);

select ok(
  (select array_agg(distinct metadata->>'action' order by metadata->>'action')
   from gestor.audit_logs
   where organization_id = 'a6100000-0000-4000-8000-00000000000a' and source = 'SALES_TEAM')
  @> array['ASSIGN_SUPERVISOR', 'CREATE_SELLER', 'DEACTIVATE_SELLER', 'LINK_ACCESS',
           'REACTIVATE_SELLER', 'SUSPEND_SELLER', 'TRANSFER_PORTFOLIO', 'UNLINK_ACCESS', 'UPDATE_SELLER'],
  'cada ação dos comandos fica na auditoria'
);
select is(
  (select actor_profile_id from gestor.audit_logs
   where source = 'SALES_TEAM' and metadata->>'action' = 'TRANSFER_PORTFOLIO'
   order by id limit 1),
  'a6000000-0000-4000-8000-000000000002'::uuid,
  'auditoria guarda quem fez a transferência'
);
select is(
  (select metadata->>'reason' from gestor.audit_logs
   where source = 'SALES_TEAM' and metadata->>'action' = 'SUSPEND_SELLER'
   order by id limit 1),
  'Férias',
  'motivo da suspensão fica só na auditoria'
);
select ok(
  not exists (
    select 1 from gestor.audit_logs
    where source = 'SALES_TEAM' and (metadata::text ilike '%@pgtap.test%' or new_data::text ilike '%@pgtap.test%')
  ),
  'auditoria não guarda o e-mail usado para ligar a conta'
);
select is(
  (select count(*)::integer from gestor.sellers where organization_id = 'a6100000-0000-4000-8000-00000000000a'),
  6,
  'nenhum vendedor foi apagado'
);
select ok(
  not gestor_private.can_manage_sales_team('a6100000-0000-4000-8000-00000000000a'),
  'sem login (sem JWT) ninguém ganha permissão de gestor'
);

select * from finish();
rollback;
