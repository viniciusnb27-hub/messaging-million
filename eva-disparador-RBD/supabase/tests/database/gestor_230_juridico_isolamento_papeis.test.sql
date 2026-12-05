-- GestorFlow (schema gestor) — vertical Jurídico (migration 20261106151030).
begin;
select plan(45);

-- Isolamento entre escritórios, cargo negado, módulo desligado e documentos
-- só para sócio e advogado. Dados fictícios.

-- ---------------------------------------------------------------------------
-- Dados de teste (como postgres, sem RLS).
-- Escritório A e escritório B: jurídico. Empresa C: veículos (sem jurídico).
-- ---------------------------------------------------------------------------

insert into gestor.organizations (id, legal_name, trade_name, slug, timezone) values
  ('23000000-0000-4000-8000-0000000000a1', 'Advocacia Teste A Ltda', 'Advocacia A', 'pgtap-jur-a', 'America/Sao_Paulo'),
  ('23000000-0000-4000-8000-0000000000a2', 'Advocacia Teste B Ltda', 'Advocacia B', 'pgtap-jur-b', 'America/Sao_Paulo'),
  ('23000000-0000-4000-8000-0000000000a3', 'Veículos Teste J Ltda', 'Veículos J', 'pgtap-jur-c', 'America/Sao_Paulo');

insert into gestor.platform_tenants (id, organization_id, slug, status) values
  ('23000000-0000-4000-8000-0000000000f1', '23000000-0000-4000-8000-0000000000a1', 'pgtap-jur-a', 'ACTIVE'),
  ('23000000-0000-4000-8000-0000000000f2', '23000000-0000-4000-8000-0000000000a2', 'pgtap-jur-b', 'ACTIVE'),
  ('23000000-0000-4000-8000-0000000000f3', '23000000-0000-4000-8000-0000000000a3', 'pgtap-jur-c', 'ACTIVE');

select gestor_private.apply_juridico_template('23000000-0000-4000-8000-0000000000a1');
select gestor_private.apply_juridico_template('23000000-0000-4000-8000-0000000000a2');
select gestor_private.apply_default_tenant_roles('23000000-0000-4000-8000-0000000000a3');

insert into auth.users (id, email) values
  ('23000000-0000-4000-8000-0000000000c1', 'socio.a.jur@example.test'),
  ('23000000-0000-4000-8000-0000000000c2', 'advogado.a.jur@example.test'),
  ('23000000-0000-4000-8000-0000000000c3', 'financeiro.a.jur@example.test'),
  ('23000000-0000-4000-8000-0000000000c4', 'vendedor.a.jur@example.test'),
  ('23000000-0000-4000-8000-0000000000c5', 'socio.b.jur@example.test'),
  ('23000000-0000-4000-8000-0000000000c6', 'dono.c.jur@example.test');
insert into gestor.profiles (id, full_name) values
  ('23000000-0000-4000-8000-0000000000c1', 'Sócio A'),
  ('23000000-0000-4000-8000-0000000000c2', 'Advogado A'),
  ('23000000-0000-4000-8000-0000000000c3', 'Financeiro A'),
  ('23000000-0000-4000-8000-0000000000c4', 'Vendedor A'),
  ('23000000-0000-4000-8000-0000000000c5', 'Sócio B'),
  ('23000000-0000-4000-8000-0000000000c6', 'Dono C')
on conflict (id) do update set full_name = excluded.full_name;
insert into gestor.organization_memberships (id, organization_id, profile_id) values
  ('23000000-0000-4000-8000-0000000000e1', '23000000-0000-4000-8000-0000000000a1', '23000000-0000-4000-8000-0000000000c1'),
  ('23000000-0000-4000-8000-0000000000e2', '23000000-0000-4000-8000-0000000000a1', '23000000-0000-4000-8000-0000000000c2'),
  ('23000000-0000-4000-8000-0000000000e3', '23000000-0000-4000-8000-0000000000a1', '23000000-0000-4000-8000-0000000000c3'),
  ('23000000-0000-4000-8000-0000000000e4', '23000000-0000-4000-8000-0000000000a1', '23000000-0000-4000-8000-0000000000c4'),
  ('23000000-0000-4000-8000-0000000000e5', '23000000-0000-4000-8000-0000000000a2', '23000000-0000-4000-8000-0000000000c5'),
  ('23000000-0000-4000-8000-0000000000e6', '23000000-0000-4000-8000-0000000000a3', '23000000-0000-4000-8000-0000000000c6')
on conflict (organization_id, profile_id) do nothing;
insert into gestor.membership_roles (membership_id, role_id)
select m.id, r.id
from (values
  ('23000000-0000-4000-8000-0000000000e1'::uuid, '23000000-0000-4000-8000-0000000000a1'::uuid, 'LEGAL_PARTNER'),
  ('23000000-0000-4000-8000-0000000000e2'::uuid, '23000000-0000-4000-8000-0000000000a1'::uuid, 'LAWYER'),
  ('23000000-0000-4000-8000-0000000000e3'::uuid, '23000000-0000-4000-8000-0000000000a1'::uuid, 'FINANCE'),
  ('23000000-0000-4000-8000-0000000000e4'::uuid, '23000000-0000-4000-8000-0000000000a1'::uuid, 'SELLER'),
  ('23000000-0000-4000-8000-0000000000e5'::uuid, '23000000-0000-4000-8000-0000000000a2'::uuid, 'LEGAL_PARTNER'),
  ('23000000-0000-4000-8000-0000000000e6'::uuid, '23000000-0000-4000-8000-0000000000a3'::uuid, 'OWNER')
) as m(id, org, code)
join gestor.roles r on r.organization_id = m.org and r.code = m.code;

-- Clientes (counterparty com identidade cifrada; aqui só hash e final fictícios).
insert into gestor.counterparties (
  id, organization_id, party_type, display_name, identifier_type, identifier_hash, identifier_last4
) values
  ('23000000-0000-4000-8000-0000000000b1', '23000000-0000-4000-8000-0000000000a1', 'LEGAL_ENTITY',
   'Cliente Empresa A', 'CNPJ', 'pgtap-jur-hash-a1', '0001'),
  ('23000000-0000-4000-8000-0000000000b2', '23000000-0000-4000-8000-0000000000a2', 'LEGAL_ENTITY',
   'Cliente Empresa B', 'CNPJ', 'pgtap-jur-hash-b1', '0002'),
  ('23000000-0000-4000-8000-0000000000b3', '23000000-0000-4000-8000-0000000000a3', 'LEGAL_ENTITY',
   'Cliente Veículos C', 'CNPJ', 'pgtap-jur-hash-c1', '0003');

create function pg_temp.as_user(p_profile text) returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims', case when p_profile = '' then ''
    else jsonb_build_object('sub', p_profile, 'role', 'authenticated')::text end, true);
end $$;

create function pg_temp.remember(p_key text, p_value text) returns text language sql as $$
  select set_config('pgtap_jur.' || p_key, p_value, true);
$$;

create function pg_temp.recall(p_key text) returns uuid language sql as $$
  select nullif(current_setting('pgtap_jur.' || p_key, true), '')::uuid;
$$;

-- ---------------------------------------------------------------------------
-- Nasce desligado
-- ---------------------------------------------------------------------------

select ok(not ((gestor.platform_vertical_templates() #> '{juridico,modules}') ?| array['juridico.clientes', 'juridico.honorarios']),
  'template juridico do provisionamento não liga os módulos juridico.*');
select is((select count(*)::integer from gestor.platform_modules where code in ('juridico.clientes', 'juridico.honorarios')), 2,
  'módulos juridico.clientes e juridico.honorarios existem');
select is((select count(*)::integer from gestor.tenant_module_entitlements
           where module_code in ('juridico.clientes', 'juridico.honorarios')), 0,
  'nenhuma empresa tem o jurídico ligado pela migration');

set local role authenticated;
select pg_temp.as_user('23000000-0000-4000-8000-0000000000c1');
select throws_ok(
  $$select gestor.command_legal_upsert_client(jsonb_build_object(
    'organizationId', '23000000-0000-4000-8000-0000000000a1',
    'counterpartyId', '23000000-0000-4000-8000-0000000000b1'))$$,
  '42501', null, 'sócio não cadastra cliente com o módulo desligado'
);
reset role;

insert into gestor.tenant_module_entitlements (tenant_id, organization_id, module_code, source) values
  ('23000000-0000-4000-8000-0000000000f1', '23000000-0000-4000-8000-0000000000a1', 'juridico.clientes', 'OVERRIDE'),
  ('23000000-0000-4000-8000-0000000000f1', '23000000-0000-4000-8000-0000000000a1', 'juridico.honorarios', 'OVERRIDE'),
  ('23000000-0000-4000-8000-0000000000f2', '23000000-0000-4000-8000-0000000000a2', 'juridico.clientes', 'OVERRIDE'),
  ('23000000-0000-4000-8000-0000000000f2', '23000000-0000-4000-8000-0000000000a2', 'juridico.honorarios', 'OVERRIDE');

-- ---------------------------------------------------------------------------
-- Sócio A cadastra cliente, caso e honorários
-- ---------------------------------------------------------------------------

set local role authenticated;
select pg_temp.as_user('23000000-0000-4000-8000-0000000000c1');

select lives_ok(
  $$select pg_temp.remember('client_a', gestor.command_legal_upsert_client(jsonb_build_object(
    'organizationId', '23000000-0000-4000-8000-0000000000a1',
    'counterpartyId', '23000000-0000-4000-8000-0000000000b1',
    'responsibleProfileId', '23000000-0000-4000-8000-0000000000c2'))->>'clientId')$$,
  'sócio cadastra cliente'
);
select is((select client_type || ':' || display_name || ':' || identifier_last4 from gestor.legal_clients
           where id = pg_temp.recall('client_a')), 'PJ:Cliente Empresa A:0001',
  'cliente PJ copia nome e final do documento da counterparty');
select lives_ok(
  $$select pg_temp.remember('matter_a', gestor.command_legal_upsert_matter(jsonb_build_object(
    'organizationId', '23000000-0000-4000-8000-0000000000a1',
    'clientId', pg_temp.recall('client_a'),
    'title', 'Ação de cobrança fictícia',
    'practiceArea', 'CIVEL'))->>'matterId')$$,
  'sócio abre caso'
);
select matches((select number from gestor.legal_matters where id = pg_temp.recall('matter_a')), '^CASO-[0-9]{6}$',
  'caso numerado CASO-');
select lives_ok(
  $$select pg_temp.remember('fee_a', gestor.command_legal_create_fee_agreement(jsonb_build_object(
    'organizationId', '23000000-0000-4000-8000-0000000000a1',
    'matterId', pg_temp.recall('matter_a'),
    'feeType', 'FIXED',
    'totalAmountCents', '500000',
    'firstDueDate', '2026-12-10'))->>'feeAgreementId')$$,
  'sócio cria contrato de honorários'
);
select throws_ok(
  $$select gestor.command_legal_upsert_client(jsonb_build_object(
    'organizationId', '23000000-0000-4000-8000-0000000000a1',
    'counterpartyId', '23000000-0000-4000-8000-0000000000b2'))$$,
  'P0001', 'counterparty not found', 'sócio A não usa cliente do escritório B'
);
select throws_ok(
  $$insert into gestor.legal_clients (organization_id, counterparty_id, client_type, display_name)
    values ('23000000-0000-4000-8000-0000000000a1', '23000000-0000-4000-8000-0000000000b1', 'PJ', 'Direto')$$,
  '42501', null, 'nem o sócio grava direto na tabela'
);

-- ---------------------------------------------------------------------------
-- Escritório B não vê nem mexe no A
-- ---------------------------------------------------------------------------

select pg_temp.as_user('23000000-0000-4000-8000-0000000000c5');
select lives_ok(
  $$select pg_temp.remember('client_b', gestor.command_legal_upsert_client(jsonb_build_object(
    'organizationId', '23000000-0000-4000-8000-0000000000a2',
    'counterpartyId', '23000000-0000-4000-8000-0000000000b2'))->>'clientId')$$,
  'sócio B cadastra o próprio cliente'
);
select is((select count(*)::integer from gestor.legal_clients), 1, 'sócio B vê só o cliente do escritório B');
select is((select count(*)::integer from gestor.legal_matters), 0, 'sócio B não vê casos do A');
select is((select count(*)::integer from gestor.legal_fee_agreements), 0, 'sócio B não vê honorários do A');
select throws_ok(
  $$select gestor.command_legal_upsert_client(jsonb_build_object(
    'organizationId', '23000000-0000-4000-8000-0000000000a1',
    'counterpartyId', '23000000-0000-4000-8000-0000000000b1'))$$,
  '42501', null, 'sócio B não grava no escritório A'
);
select throws_ok(
  $$select gestor.command_legal_upsert_matter(jsonb_build_object(
    'organizationId', '23000000-0000-4000-8000-0000000000a2',
    'clientId', pg_temp.recall('client_a'),
    'title', 'Caso cruzado'))$$,
  'P0001', 'legal client not found', 'sócio B não abre caso em cliente do A'
);
select throws_ok(
  $$select gestor.command_legal_generate_installments(jsonb_build_object(
    'organizationId', '23000000-0000-4000-8000-0000000000a2',
    'feeAgreementId', pg_temp.recall('fee_a')))$$,
  'P0001', 'fee agreement not found', 'sócio B não gera parcelas do A'
);

-- ---------------------------------------------------------------------------
-- Cargos no escritório A
-- ---------------------------------------------------------------------------

-- Advogado: clientes, casos e documentos; sem honorários.
select pg_temp.as_user('23000000-0000-4000-8000-0000000000c2');
select is((select count(*)::integer from gestor.legal_clients), 1, 'advogado vê clientes do escritório');
select is((select count(*)::integer from gestor.legal_fee_agreements), 0, 'advogado não vê honorários');
select throws_ok(
  $$select gestor.command_legal_create_fee_agreement(jsonb_build_object(
    'organizationId', '23000000-0000-4000-8000-0000000000a1',
    'matterId', pg_temp.recall('matter_a'),
    'feeType', 'FIXED', 'totalAmountCents', '1000', 'firstDueDate', '2026-12-10'))$$,
  '42501', null, 'advogado não cria honorários'
);
select ok(gestor_private.can_access_legal_document_object(
  '23000000-0000-4000-8000-0000000000a1/' || pg_temp.recall('matter_a') || '/procuracao.pdf'),
  'advogado envia/abre documento do caso');
select lives_ok(
  $$select gestor.command_legal_register_document(jsonb_build_object(
    'organizationId', '23000000-0000-4000-8000-0000000000a1',
    'matterId', pg_temp.recall('matter_a'),
    'objectPath', '23000000-0000-4000-8000-0000000000a1/' || pg_temp.recall('matter_a') || '/procuracao.pdf',
    'fileName', 'procuracao.pdf', 'mimeType', 'application/pdf', 'byteSize', '2048',
    'category', 'PROCURACAO'))$$,
  'advogado registra documento do caso'
);
select is((select count(*)::integer from gestor.legal_documents), 1, 'advogado vê o documento');
select throws_ok(
  $$select gestor.command_legal_register_document(jsonb_build_object(
    'organizationId', '23000000-0000-4000-8000-0000000000a1',
    'matterId', pg_temp.recall('matter_a'),
    'objectPath', '23000000-0000-4000-8000-0000000000a1/' || pg_temp.recall('matter_a') || '/../x.pdf',
    'fileName', 'x.pdf', 'mimeType', 'application/pdf', 'byteSize', '10'))$$,
  'P0001', 'invalid document path', 'caminho com .. é recusado'
);

-- Financeiro: vê cliente, caso e honorários; não cadastra cliente nem vê documento.
select pg_temp.as_user('23000000-0000-4000-8000-0000000000c3');
select is((select count(*)::integer from gestor.legal_matters), 1, 'financeiro vê o caso');
select is((select count(*)::integer from gestor.legal_fee_agreements), 1, 'financeiro vê honorários');
select is((select count(*)::integer from gestor.legal_documents), 0, 'financeiro não vê documentos do caso');
select throws_ok($$select description from gestor.legal_matters$$, '42501', null, 'financeiro não lê a descrição do caso');
select throws_ok($$select notes from gestor.legal_clients$$, '42501', null, 'financeiro não lê as observações do cliente');
select throws_ok(
  $$select gestor.legal_matter_private_fields(jsonb_build_object(
    'organizationId', '23000000-0000-4000-8000-0000000000a1', 'matterId', pg_temp.recall('matter_a')))$$,
  '42501', null, 'financeiro não lê os campos sigilosos pela função'
);
select ok(not gestor_private.can_access_legal_document_object(
  '23000000-0000-4000-8000-0000000000a1/' || pg_temp.recall('matter_a') || '/procuracao.pdf'),
  'financeiro não abre o arquivo no Storage');
select throws_ok(
  $$select gestor.command_legal_upsert_client(jsonb_build_object(
    'organizationId', '23000000-0000-4000-8000-0000000000a1',
    'counterpartyId', '23000000-0000-4000-8000-0000000000b1'))$$,
  '42501', null, 'financeiro não cadastra cliente'
);

-- Vendedor (cargo sem permissão jurídica): nada.
select pg_temp.as_user('23000000-0000-4000-8000-0000000000c4');
select is((select count(*)::integer from gestor.legal_clients), 0, 'vendedor não vê clientes do escritório');
select is((select count(*)::integer from gestor.legal_matters), 0, 'vendedor não vê casos');
select throws_ok(
  $$select gestor.command_legal_upsert_matter(jsonb_build_object(
    'organizationId', '23000000-0000-4000-8000-0000000000a1',
    'clientId', pg_temp.recall('client_a'), 'title', 'Tentativa'))$$,
  '42501', null, 'vendedor não abre caso'
);

-- Sócio B não vê documento do A nem abre o arquivo.
select pg_temp.as_user('23000000-0000-4000-8000-0000000000c5');
select is((select count(*)::integer from gestor.legal_documents), 0, 'sócio B não vê documentos do A');
select ok(not gestor_private.can_access_legal_document_object(
  '23000000-0000-4000-8000-0000000000a1/' || pg_temp.recall('matter_a') || '/procuracao.pdf'),
  'sócio B não abre arquivo do A no Storage');

-- Dono da empresa sem jurídico: comandos negados.
select pg_temp.as_user('23000000-0000-4000-8000-0000000000c6');
select throws_ok(
  $$select gestor.command_legal_upsert_client(jsonb_build_object(
    'organizationId', '23000000-0000-4000-8000-0000000000a3',
    'counterpartyId', '23000000-0000-4000-8000-0000000000b3'))$$,
  '42501', null, 'empresa sem o módulo jurídico não cadastra cliente, nem o dono'
);

reset role;
select pg_temp.as_user('');

-- ---------------------------------------------------------------------------
-- Auditoria e anon
-- ---------------------------------------------------------------------------

select ok(exists (
  select 1 from gestor.audit_logs
  where table_name = 'legal_clients' and operation = 'INSERT' and record_id = pg_temp.recall('client_a')::text
    and actor_profile_id = '23000000-0000-4000-8000-0000000000c1'
), 'cadastro do cliente fica na auditoria com quem fez');
select ok(exists (
  select 1 from gestor.audit_logs where table_name = 'legal_documents' and operation = 'INSERT'
), 'documento registrado fica na auditoria');
select ok(not exists (
  select 1 from gestor.audit_logs
  where table_name like 'legal\_%'
    and (coalesce(new_data, '{}') ?| array['display_name', 'title', 'description', 'notes', 'file_name', 'object_path']
      or coalesce(old_data, '{}') ?| array['display_name', 'title', 'description', 'notes', 'file_name', 'object_path'])
), 'auditoria jurídica sem nome, título, descrição, observação ou arquivo');
select ok(not has_table_privilege('anon', 'gestor.legal_clients', 'select'), 'anon não lê clientes do escritório');
select ok(not has_function_privilege('anon', 'gestor.command_legal_upsert_client(jsonb)', 'execute'),
  'anon não executa comandos jurídicos');

-- Instância desligada: os comandos caem porque has_any_permission confere o registro.
-- Instância aberta no registro central: sem ela o cliente não é faturado.
insert into public.crm_empresas (id, name, slug, active) values
  ('23000000-0000-4000-8000-0000000000e9', 'Operadora 230', 'pgtap-230-operadora', true);
insert into private.eva_product_tenants (
  id, product_id, operator_empresa_id, client_empresa_id, slug, display_name, status, enabled,
  external_kind, external_ref
)
select '23000000-0000-4000-8000-0000000000c9', (private.eva_product_canonical('GESTORFLOW')).id,
  '23000000-0000-4000-8000-0000000000e9', '23000000-0000-4000-8000-0000000000e9',
  'pgtap-230', 'Escritorio A', 'pilot', true, 'gestor_organization', '23000000-0000-4000-8000-0000000000a1';
update gestor.organizations set registry_tenant_id = '23000000-0000-4000-8000-0000000000c9'
where id = '23000000-0000-4000-8000-0000000000a1';
insert into private.eva_product_switches (product_id, enabled, reason)
select (private.eva_product_canonical('GESTORFLOW')).id, true, 'pgTAP 230'
on conflict (product_id) do update set enabled = true;
update private.eva_product_tenants set enabled = false where id = '23000000-0000-4000-8000-0000000000c9';
set local role authenticated;
select pg_temp.as_user('23000000-0000-4000-8000-0000000000c1');
select throws_ok(
  $$select gestor.command_legal_upsert_client(jsonb_build_object(
    'organizationId', '23000000-0000-4000-8000-0000000000a1',
    'counterpartyId', '23000000-0000-4000-8000-0000000000b1'))$$,
  '42501', null, 'instância desligada: sócio não grava'
);
reset role;

select * from finish();
rollback;
