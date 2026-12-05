-- GestorFlow (schema gestor) — vertical Jurídico, primeiro lote (trem eva_trem_gf_20261103).
set search_path = gestor, gestor_private, extensions;

begin;

-- Vertical jurídica do GestorFlow: escritório de advocacia. Primeiro cliente é
-- o escritório do próprio dono; depois a vertical é vendida a outros
-- escritórios. Processos, prazos e tarefas ficam para outro trem.
--
-- O que esta migration cria:
--   1. Módulos juridico.clientes (clientes, casos e documentos) e
--      juridico.honorarios (contratos de honorários, parcelas e cobrança).
--      Nenhuma empresa recebe os módulos aqui: tudo nasce desligado.
--   2. Permissões legal.* e os cargos LEGAL_PARTNER (sócio) e LAWYER
--      (advogado), mais as permissões jurídicas do FINANCE (financeiro), por
--      gestor_private.apply_juridico_template(organização).
--   3. Tabelas gestor.legal_clients, legal_matters (caso/assunto),
--      legal_fee_agreements (fixo, parcelado ou êxito), legal_fee_installments
--      e legal_documents (bucket privado gestor-legal-documents, pasta
--      <organization_id>/<matter_id>/). Leitura por RLS, por empresa e por
--      cargo; escrita só pelos comandos abaixo; auditoria em gestor.audit_logs.
--   4. Comandos command_legal_* (SECURITY DEFINER: gravam também em
--      billing_agreements, customer_accounts e receivable_obligations, que o
--      cargo não grava direto; cada um confere empresa, módulo e permissão).
--   5. Parcelas idempotentes. O êxito só vira parcela quando o valor-base é
--      informado (command_legal_set_success_base).
--   6. Cobrança: cada parcela vira uma obrigação do motor universal
--      (billing_agreements + receivable_obligations, source_kind MANUAL). A
--      emissão usa o pipeline existente da empresa (command_create_universal_charge,
--      Asaas da própria empresa pelo adaptador do Vault, ou manual), sem lógica
--      nova de gateway.
--   7. O modelo de vertical "juridico" (LEGAL_SERVICES_V1) mora em
--      gestor.platform_vertical_templates() (20261106151000) e não é redefinido aqui;
--      os módulos juridico.* ficam fora dele (desligados) até o OK do dono.
--
-- padrao-eva: nome-livre schema gestor segue a nomenclatura do GestorFlow (command_*, can_*, apply_*_template).
-- SECURITY DEFINER (justificativa): os comandos gravam em tabelas sem GRANT de escrita para
-- authenticated (legal_*, billing_agreements, customer_accounts, receivable_obligations) e as
-- funções can_* leem cargos e módulos; cada comando confere empresa, módulo e permissão antes,
-- e o EXECUTE fica só com authenticated/service_role (os internos, só service_role).
--
-- Sigilo (LGPD e sigilo profissional): CPF/CNPJ, contato e endereço ficam só
-- na gestor.counterparties (hash, final e texto cifrado pela Edge Function
-- gestor-asset-operations, ação upsert-counterparty). Documentos do caso só
-- para sócio e advogado; o financeiro vê cliente e caso (nome, área, situação)
-- e os honorários, nunca os documentos, a descrição do caso nem as observações
-- do cliente (grant por coluna; quem atua no caso lê por legal_matter_private_fields).
-- A auditoria grava só ids e situação, porque audit.read é mais amplo que o sigilo.

-- ---------------------------------------------------------------------------
-- 1. Módulos (desligados: nenhuma tenant_module_entitlements aqui)
-- ---------------------------------------------------------------------------

insert into gestor.platform_modules (code, name, category, description, dependencies)
values
  ('juridico.clientes', 'Jurídico — clientes e casos', 'VERTICAL',
   'Clientes PF/PJ do escritório, casos/assuntos e documentos por caso.',
   array['customers', 'contracts']),
  ('juridico.honorarios', 'Jurídico — honorários', 'VERTICAL',
   'Contratos de honorários (fixo, parcelado e êxito), parcelas e cobrança.',
   array['juridico.clientes', 'billing', 'universal_billing'])
on conflict (code) do update set
  name = excluded.name,
  category = excluded.category,
  description = excluded.description,
  dependencies = excluded.dependencies,
  status = 'ACTIVE';

-- ---------------------------------------------------------------------------
-- 2. Permissões e cargos
-- ---------------------------------------------------------------------------

insert into gestor.permissions (code, description) values
  ('legal.read', 'Consultar clientes e casos do escritório'),
  ('legal.write', 'Cadastrar clientes, casos e documentos do escritório'),
  ('legal.fees.read', 'Consultar contratos de honorários e parcelas'),
  ('legal.fees.write', 'Criar contratos de honorários, parcelas e cobranças')
on conflict (code) do update set description = excluded.description;

-- OWNER tem todas as permissões (apply_default_tenant_roles); as empresas já
-- existentes recebem as novas também.
insert into gestor.role_permissions (role_id, permission_id)
select r.id, p.id
from gestor.roles r
join gestor.permissions p on p.code in ('legal.read', 'legal.write', 'legal.fees.read', 'legal.fees.write')
where r.code = 'OWNER'
  and r.organization_id is not null
on conflict do nothing;

create or replace function gestor_private.apply_juridico_template(target_organization_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, extensions
as $$
declare
  v_partner uuid;
  v_lawyer uuid;
  v_finance uuid;
begin
  if target_organization_id is null
     or not exists (select 1 from gestor.organizations o where o.id = target_organization_id) then
    raise exception 'organization not found';
  end if;

  perform gestor_private.apply_default_tenant_roles(target_organization_id);

  insert into gestor.roles (organization_id, code, name, description, is_system)
  values (target_organization_id, 'LEGAL_PARTNER', 'Sócio', 'Clientes, casos, documentos e honorários do escritório', true)
  on conflict (organization_id, code) do update set name = excluded.name
  returning id into v_partner;

  insert into gestor.roles (organization_id, code, name, description, is_system)
  values (target_organization_id, 'LAWYER', 'Advogado', 'Clientes, casos e documentos; sem honorários', true)
  on conflict (organization_id, code) do update set name = excluded.name
  returning id into v_lawyer;

  select id into v_finance
  from gestor.roles
  where organization_id = target_organization_id and code = 'FINANCE';

  insert into gestor.role_permissions (role_id, permission_id)
  select v_partner, id from gestor.permissions
  where code in (
    'legal.read', 'legal.write', 'legal.fees.read', 'legal.fees.write',
    'customers.read', 'customers.write', 'contracts.read', 'finance.read', 'finance.write', 'audit.read'
  )
  on conflict do nothing;

  insert into gestor.role_permissions (role_id, permission_id)
  select v_lawyer, id from gestor.permissions
  where code in ('legal.read', 'legal.write', 'customers.read', 'customers.write')
  on conflict do nothing;

  insert into gestor.role_permissions (role_id, permission_id)
  select v_finance, id from gestor.permissions
  where code in ('legal.read', 'legal.fees.read', 'legal.fees.write')
  on conflict do nothing;

  return jsonb_build_object('organizationId', target_organization_id, 'roles',
    jsonb_build_array('OWNER', 'LEGAL_PARTNER', 'LAWYER', 'FINANCE'));
end;
$$;

revoke all on function gestor_private.apply_juridico_template(uuid) from public, anon, authenticated;
grant execute on function gestor_private.apply_juridico_template(uuid) to service_role;

-- Tenant com o template LEGAL_SERVICES_V1 (assistente da plataforma ou seed) já
-- nasce com Sócio e Advogado; a função é idempotente.
create or replace function gestor_private.platform_tenants_apply_juridico()
returns trigger
language plpgsql
security definer
set search_path = gestor, gestor_private, extensions
as $$
begin
  if new.vertical_template_code::text = 'LEGAL_SERVICES_V1' and new.organization_id is not null then
    perform gestor_private.apply_juridico_template(new.organization_id);
  end if;
  return new;
end;
$$;

revoke all on function gestor_private.platform_tenants_apply_juridico() from public, anon, authenticated;

drop trigger if exists platform_tenants_apply_juridico on gestor.platform_tenants;
create trigger platform_tenants_apply_juridico
  after insert or update of vertical_template_code on gestor.platform_tenants
  for each row execute function gestor_private.platform_tenants_apply_juridico();

-- ---------------------------------------------------------------------------
-- 3. Regras de acesso
-- ---------------------------------------------------------------------------

create or replace function gestor_private.can_read_legal(target_organization_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select gestor_private.tenant_has_module(target_organization_id, 'juridico.clientes')
    and gestor_private.has_any_permission(target_organization_id, array['legal.read', 'legal.write', 'admin.full']);
$$;

create or replace function gestor_private.can_write_legal(target_organization_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select gestor_private.tenant_has_module(target_organization_id, 'juridico.clientes')
    and gestor_private.has_any_permission(target_organization_id, array['legal.write', 'admin.full']);
$$;

-- Documentos do caso: só quem atua no caso (sócio e advogado), nunca o financeiro.
create or replace function gestor_private.can_access_legal_documents(target_organization_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select gestor_private.can_write_legal(target_organization_id);
$$;

create or replace function gestor_private.can_read_legal_fees(target_organization_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select gestor_private.tenant_has_module(target_organization_id, 'juridico.honorarios')
    and gestor_private.has_any_permission(target_organization_id,
      array['legal.fees.read', 'legal.fees.write', 'admin.full']);
$$;

create or replace function gestor_private.can_write_legal_fees(target_organization_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select gestor_private.tenant_has_module(target_organization_id, 'juridico.honorarios')
    and gestor_private.has_any_permission(target_organization_id, array['legal.fees.write', 'admin.full']);
$$;

revoke all on function gestor_private.can_read_legal(uuid) from public, anon;
revoke all on function gestor_private.can_write_legal(uuid) from public, anon;
revoke all on function gestor_private.can_access_legal_documents(uuid) from public, anon;
revoke all on function gestor_private.can_read_legal_fees(uuid) from public, anon;
revoke all on function gestor_private.can_write_legal_fees(uuid) from public, anon;
grant execute on function gestor_private.can_read_legal(uuid) to authenticated, service_role;
grant execute on function gestor_private.can_write_legal(uuid) to authenticated, service_role;
grant execute on function gestor_private.can_access_legal_documents(uuid) to authenticated, service_role;
grant execute on function gestor_private.can_read_legal_fees(uuid) to authenticated, service_role;
grant execute on function gestor_private.can_write_legal_fees(uuid) to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- 4. Tabelas
-- ---------------------------------------------------------------------------

create table if not exists gestor.legal_clients (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  -- Identidade (CPF/CNPJ cifrado, contato) mora na counterparty.
  counterparty_id uuid not null references gestor.counterparties(id),
  client_type text not null check (client_type in ('PF', 'PJ')),
  display_name text not null check (length(display_name) between 1 and 200),
  identifier_last4 text check (identifier_last4 is null or identifier_last4 ~ '^[0-9]{4}$'),
  responsible_profile_id uuid references gestor.profiles(id),
  status text not null default 'ACTIVE' check (status in ('ACTIVE', 'INACTIVE')),
  notes text check (notes is null or length(notes) <= 2000),
  created_by uuid references gestor.profiles(id),
  created_at timestamptz not null default timezone('utc', now()),
  updated_at timestamptz not null default timezone('utc', now()),
  unique (organization_id, counterparty_id),
  unique (id, organization_id)
);

create table if not exists gestor.legal_matters (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  client_id uuid not null,
  number text not null,
  title text not null check (length(title) between 1 and 200),
  practice_area text not null default 'OUTRO' check (practice_area in (
    'CIVEL', 'TRABALHISTA', 'TRIBUTARIO', 'FAMILIA', 'EMPRESARIAL',
    'CRIMINAL', 'PREVIDENCIARIO', 'CONSUMIDOR', 'OUTRO'
  )),
  description text check (description is null or length(description) <= 4000),
  responsible_profile_id uuid references gestor.profiles(id),
  status text not null default 'OPEN' check (status in ('OPEN', 'ON_HOLD', 'CLOSED')),
  opened_at date not null default current_date,
  closed_at date,
  created_by uuid references gestor.profiles(id),
  created_at timestamptz not null default timezone('utc', now()),
  updated_at timestamptz not null default timezone('utc', now()),
  unique (organization_id, number),
  unique (id, organization_id),
  foreign key (client_id, organization_id) references gestor.legal_clients(id, organization_id)
);

create table if not exists gestor.legal_fee_agreements (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  matter_id uuid not null,
  number text not null,
  fee_type text not null check (fee_type in ('FIXED', 'INSTALLMENTS', 'SUCCESS')),
  -- FIXED e INSTALLMENTS: valor total; SUCCESS: nulo (vem do valor-base).
  total_amount_cents bigint check (total_amount_cents is null or total_amount_cents > 0),
  installment_count integer not null default 1 check (installment_count between 1 and 120),
  first_due_date date,
  -- SUCCESS: percentual em pontos-base (2000 = 20%) sobre o valor-base informado depois.
  success_basis_points integer check (success_basis_points is null or success_basis_points between 1 and 10000),
  success_base_amount_cents bigint check (success_base_amount_cents is null or success_base_amount_cents > 0),
  success_base_informed_at timestamptz,
  success_base_informed_by uuid references gestor.profiles(id),
  -- Índice de reajuste opcional (só registrado; o reajuste não roda neste lote).
  adjustment_index text check (adjustment_index is null or adjustment_index in ('IPCA', 'IGPM', 'INPC', 'SELIC', 'OUTRO')),
  late_fee_basis_points integer not null default 0 check (late_fee_basis_points between 0 and 10000),
  daily_interest_basis_points integer not null default 0 check (daily_interest_basis_points between 0 and 1000),
  status text not null default 'DRAFT' check (status in ('DRAFT', 'ACTIVE', 'COMPLETED', 'CANCELLED')),
  billing_agreement_id uuid references gestor.billing_agreements(id),
  notes text check (notes is null or length(notes) <= 2000),
  created_by uuid references gestor.profiles(id),
  created_at timestamptz not null default timezone('utc', now()),
  updated_at timestamptz not null default timezone('utc', now()),
  unique (organization_id, number),
  unique (id, organization_id),
  unique (billing_agreement_id),
  foreign key (matter_id, organization_id) references gestor.legal_matters(id, organization_id),
  check (
    (fee_type = 'FIXED' and total_amount_cents is not null and installment_count = 1
      and first_due_date is not null and success_basis_points is null)
    or (fee_type = 'INSTALLMENTS' and total_amount_cents is not null and installment_count >= 2
      and first_due_date is not null and success_basis_points is null)
    or (fee_type = 'SUCCESS' and total_amount_cents is null and installment_count = 1
      and success_basis_points is not null)
  ),
  check (fee_type = 'SUCCESS' or success_base_amount_cents is null)
);

create table if not exists gestor.legal_fee_installments (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  fee_agreement_id uuid not null,
  sequence integer not null check (sequence between 1 and 120),
  installment_kind text not null check (installment_kind in ('INSTALLMENT', 'SUCCESS')),
  due_date date not null,
  amount_cents bigint not null check (amount_cents > 0),
  receivable_obligation_id uuid not null unique references gestor.receivable_obligations(id),
  created_at timestamptz not null default timezone('utc', now()),
  unique (fee_agreement_id, sequence),
  foreign key (fee_agreement_id, organization_id)
    references gestor.legal_fee_agreements(id, organization_id)
);

create table if not exists gestor.legal_documents (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  matter_id uuid not null,
  category text not null default 'OUTRO' check (category in (
    'CONTRATO_HONORARIOS', 'PROCURACAO', 'DOCUMENTO_PESSOAL', 'PETICAO', 'PROVA', 'OUTRO'
  )),
  bucket text not null default 'gestor-legal-documents' check (bucket = 'gestor-legal-documents'),
  object_path text not null,
  file_name text not null check (length(file_name) between 1 and 200),
  mime_type text not null check (mime_type in (
    'application/pdf', 'image/jpeg', 'image/png',
    'application/vnd.openxmlformats-officedocument.wordprocessingml.document'
  )),
  byte_size bigint not null check (byte_size > 0 and byte_size <= 20971520),
  uploaded_by uuid not null references gestor.profiles(id),
  created_at timestamptz not null default timezone('utc', now()),
  unique (bucket, object_path),
  foreign key (matter_id, organization_id) references gestor.legal_matters(id, organization_id),
  check (object_path like organization_id::text || '/' || matter_id::text || '/%'),
  check (object_path !~ '\.\.' and object_path !~ '//')
);

create index if not exists legal_clients_org_name_idx on gestor.legal_clients(organization_id, display_name);
create index if not exists legal_clients_counterparty_idx on gestor.legal_clients(counterparty_id);
create index if not exists legal_clients_responsible_idx on gestor.legal_clients(responsible_profile_id);
create index if not exists legal_clients_created_by_idx on gestor.legal_clients(created_by);
create index if not exists legal_matters_client_idx on gestor.legal_matters(client_id, organization_id);
create index if not exists legal_matters_org_status_idx on gestor.legal_matters(organization_id, status);
create index if not exists legal_matters_responsible_idx on gestor.legal_matters(responsible_profile_id);
create index if not exists legal_matters_created_by_idx on gestor.legal_matters(created_by);
create index if not exists legal_fee_agreements_matter_idx on gestor.legal_fee_agreements(matter_id, organization_id);
create index if not exists legal_fee_agreements_created_by_idx on gestor.legal_fee_agreements(created_by);
create index if not exists legal_fee_agreements_success_by_idx on gestor.legal_fee_agreements(success_base_informed_by);
create index if not exists legal_fee_installments_agreement_idx on gestor.legal_fee_installments(fee_agreement_id, organization_id);
create index if not exists legal_fee_installments_org_due_idx on gestor.legal_fee_installments(organization_id, due_date);
create index if not exists legal_documents_matter_idx on gestor.legal_documents(matter_id, organization_id);
create index if not exists legal_documents_uploaded_by_idx on gestor.legal_documents(uploaded_by);

drop trigger if exists legal_clients_touch_updated_at on gestor.legal_clients;
create trigger legal_clients_touch_updated_at before update on gestor.legal_clients
for each row execute function gestor_private.touch_updated_at();
drop trigger if exists legal_matters_touch_updated_at on gestor.legal_matters;
create trigger legal_matters_touch_updated_at before update on gestor.legal_matters
for each row execute function gestor_private.touch_updated_at();
drop trigger if exists legal_fee_agreements_touch_updated_at on gestor.legal_fee_agreements;
create trigger legal_fee_agreements_touch_updated_at before update on gestor.legal_fee_agreements
for each row execute function gestor_private.touch_updated_at();

-- Auditoria (gestor.audit_logs) em toda gravação. O gatilho genérico
-- (gestor_private.audit_row_change) copia a linha inteira, e quem tem audit.read lê:
-- este grava só ids e situação, nunca nome, título, descrição, observação ou arquivo.
create or replace function gestor_private.audit_legal_row_change()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row jsonb := to_jsonb(coalesce(new, old));
  v_old jsonb := case when tg_op in ('UPDATE', 'DELETE') then to_jsonb(old) end;
  v_request_id text;
begin
  begin
    v_request_id := nullif(current_setting('request.headers', true), '')::jsonb->>'x-request-id';
  exception when others then
    v_request_id := null;
  end;

  insert into gestor.audit_logs (
    organization_id, actor_profile_id, request_id, source, table_name,
    record_id, operation, old_data, new_data
  ) values (
    (v_row->>'organization_id')::uuid,
    auth.uid(),
    v_request_id,
    coalesce(current_setting('gestor_private.audit_source', true), 'DATABASE'),
    tg_table_name,
    v_row->>'id',
    tg_op,
    case when v_old is not null then jsonb_strip_nulls(jsonb_build_object(
      'status', v_old->>'status'
    )) end,
    case when tg_op <> 'DELETE' then jsonb_strip_nulls(jsonb_build_object(
      'status', v_row->>'status',
      'clientId', v_row->>'client_id',
      'matterId', v_row->>'matter_id',
      'feeAgreementId', v_row->>'fee_agreement_id'
    )) end
  );
  return coalesce(new, old);
end;
$$;
revoke all on function gestor_private.audit_legal_row_change() from public, anon, authenticated;

drop trigger if exists legal_clients_audit on gestor.legal_clients;
create trigger legal_clients_audit after insert or update or delete on gestor.legal_clients
for each row execute function gestor_private.audit_legal_row_change();
drop trigger if exists legal_matters_audit on gestor.legal_matters;
create trigger legal_matters_audit after insert or update or delete on gestor.legal_matters
for each row execute function gestor_private.audit_legal_row_change();
drop trigger if exists legal_fee_agreements_audit on gestor.legal_fee_agreements;
create trigger legal_fee_agreements_audit after insert or update or delete on gestor.legal_fee_agreements
for each row execute function gestor_private.audit_legal_row_change();
drop trigger if exists legal_fee_installments_audit on gestor.legal_fee_installments;
create trigger legal_fee_installments_audit after insert or update or delete on gestor.legal_fee_installments
for each row execute function gestor_private.audit_legal_row_change();
drop trigger if exists legal_documents_audit on gestor.legal_documents;
create trigger legal_documents_audit after insert or update or delete on gestor.legal_documents
for each row execute function gestor_private.audit_legal_row_change();

-- Parcela e documento registrados não mudam nem somem (nem pelo servidor).
drop trigger if exists legal_fee_installments_immutable on gestor.legal_fee_installments;
create trigger legal_fee_installments_immutable before update or delete on gestor.legal_fee_installments
for each row execute function gestor_private.prevent_mutation();
drop trigger if exists legal_documents_immutable on gestor.legal_documents;
create trigger legal_documents_immutable before update or delete on gestor.legal_documents
for each row execute function gestor_private.prevent_mutation();

-- ---------------------------------------------------------------------------
-- 5. RLS: leitura por empresa e cargo; escrita só pelos comandos.
-- ---------------------------------------------------------------------------

alter table gestor.legal_clients enable row level security;
alter table gestor.legal_matters enable row level security;
alter table gestor.legal_fee_agreements enable row level security;
alter table gestor.legal_fee_installments enable row level security;
alter table gestor.legal_documents enable row level security;

drop policy if exists legal_clients_read on gestor.legal_clients;
create policy legal_clients_read on gestor.legal_clients for select to authenticated
using (gestor_private.can_read_legal(organization_id));

drop policy if exists legal_matters_read on gestor.legal_matters;
create policy legal_matters_read on gestor.legal_matters for select to authenticated
using (gestor_private.can_read_legal(organization_id));

drop policy if exists legal_fee_agreements_read on gestor.legal_fee_agreements;
create policy legal_fee_agreements_read on gestor.legal_fee_agreements for select to authenticated
using (gestor_private.can_read_legal_fees(organization_id));

drop policy if exists legal_fee_installments_read on gestor.legal_fee_installments;
create policy legal_fee_installments_read on gestor.legal_fee_installments for select to authenticated
using (gestor_private.can_read_legal_fees(organization_id));

drop policy if exists legal_documents_read on gestor.legal_documents;
create policy legal_documents_read on gestor.legal_documents for select to authenticated
using (gestor_private.can_access_legal_documents(organization_id));

revoke all on gestor.legal_clients, gestor.legal_matters, gestor.legal_fee_agreements,
  gestor.legal_fee_installments, gestor.legal_documents from public, anon, authenticated;
grant select on gestor.legal_fee_agreements, gestor.legal_fee_installments, gestor.legal_documents to authenticated;
-- Grant por coluna: legal.read (financeiro) não recebe notes nem description.
grant select (id, organization_id, counterparty_id, client_type, display_name, identifier_last4,
  responsible_profile_id, status, created_by, created_at, updated_at) on gestor.legal_clients to authenticated;
grant select (id, organization_id, client_id, number, title, practice_area, responsible_profile_id,
  status, opened_at, closed_at, created_by, created_at, updated_at) on gestor.legal_matters to authenticated;
grant all on gestor.legal_clients, gestor.legal_matters, gestor.legal_fee_agreements to service_role;
grant select, insert on gestor.legal_fee_installments, gestor.legal_documents to service_role;

-- Parcelas com a situação de pagamento do motor universal. security_invoker:
-- vale a RLS de quem lê (legal_fee_installments e receivable_obligations).
create or replace view gestor.app_legal_fee_installments
with (security_invoker = true) as
select
  i.id,
  i.organization_id,
  i.fee_agreement_id,
  i.sequence,
  i.installment_kind,
  i.due_date,
  i.amount_cents,
  i.receivable_obligation_id,
  ro.status as payment_status,
  ro.paid_amount_cents,
  ro.invoice_id,
  i.created_at
from gestor.legal_fee_installments i
left join gestor.receivable_obligations ro
  on ro.id = i.receivable_obligation_id and ro.organization_id = i.organization_id;

revoke all on gestor.app_legal_fee_installments from public, anon, authenticated;
grant select on gestor.app_legal_fee_installments to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- 6. Storage: bucket privado gestor-legal-documents, <organization_id>/<matter_id>/<arquivo>.
-- ---------------------------------------------------------------------------

create or replace function gestor_private.legal_document_path_owner(object_name text)
returns table (organization_id uuid, matter_id uuid)
language sql
immutable
set search_path = pg_catalog
as $$
  select
    case when s.ok then split_part(object_name, '/', 1)::uuid end,
    case when s.ok then split_part(object_name, '/', 2)::uuid end
  from (
    select coalesce(
      object_name ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[A-Za-z0-9][A-Za-z0-9._-]{0,120}\.(pdf|jpe?g|png|docx)$'
        and object_name !~ '\.\.',
      false
    ) as ok
  ) s
  where s.ok;
$$;

create or replace function gestor_private.can_access_legal_document_object(object_name text)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_org uuid;
  v_matter uuid;
begin
  select o.organization_id, o.matter_id into v_org, v_matter
  from gestor_private.legal_document_path_owner(object_name) o;
  if v_org is null or v_matter is null then return false; end if;
  if not gestor_private.can_access_legal_documents(v_org) then return false; end if;
  return exists (
    select 1 from gestor.legal_matters m
    where m.id = v_matter and m.organization_id = v_org
  );
end;
$$;

revoke all on function gestor_private.legal_document_path_owner(text) from public, anon;
revoke all on function gestor_private.can_access_legal_document_object(text) from public, anon;
grant execute on function gestor_private.legal_document_path_owner(text) to authenticated, service_role;
grant execute on function gestor_private.can_access_legal_document_object(text) to authenticated, service_role;

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values (
  'gestor-legal-documents',
  'gestor-legal-documents',
  false,
  20971520,
  array[
    'application/pdf', 'image/jpeg', 'image/png',
    'application/vnd.openxmlformats-officedocument.wordprocessingml.document'
  ]
)
on conflict (id) do update
set public = false,
    file_size_limit = excluded.file_size_limit,
    allowed_mime_types = excluded.allowed_mime_types;

drop policy if exists legal_documents_object_read on storage.objects;
create policy legal_documents_object_read
on storage.objects for select to authenticated
using (
  bucket_id = 'gestor-legal-documents'
  and gestor_private.can_access_legal_document_object(name)
);

drop policy if exists legal_documents_object_insert on storage.objects;
create policy legal_documents_object_insert
on storage.objects for insert to authenticated
with check (
  bucket_id = 'gestor-legal-documents'
  and gestor_private.can_access_legal_document_object(name)
);

-- Sem UPDATE/DELETE: documento enviado não é sobrescrito nem apagado pela tela.

-- ---------------------------------------------------------------------------
-- 7. Comandos
-- ---------------------------------------------------------------------------

-- Campos sigilosos do caso, só para quem atua nele (sócio e advogado).
-- input: {organizationId, matterId}
create or replace function gestor.legal_matter_private_fields(input jsonb)
returns jsonb
language plpgsql
stable
security definer
set search_path = gestor, gestor_private, auth, extensions
as $$
#variable_conflict use_variable
declare
  target_org_id uuid := nullif(input->>'organizationId', '')::uuid;
  v_result jsonb;
begin
  if not gestor_private.can_write_legal(target_org_id) then
    raise exception 'Legal write permission required' using errcode = '42501';
  end if;
  select jsonb_build_object('matterId', m.id, 'description', m.description, 'clientNotes', c.notes)
  into v_result
  from gestor.legal_matters m
  join gestor.legal_clients c on c.id = m.client_id and c.organization_id = m.organization_id
  where m.id = nullif(input->>'matterId', '')::uuid and m.organization_id = target_org_id;
  if v_result is null then raise exception 'legal matter not found'; end if;
  return v_result;
end;
$$;

-- Cliente do escritório a partir de uma counterparty da empresa (criada pela
-- Edge Function gestor-asset-operations, ação upsert-counterparty).
create or replace function gestor.command_legal_upsert_client(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, auth, extensions
as $$
#variable_conflict use_variable
declare
  target_org_id uuid := nullif(input->>'organizationId', '')::uuid;
  v_client_id uuid := nullif(input->>'clientId', '')::uuid;
  v_counterparty gestor.counterparties%rowtype;
  v_responsible uuid := nullif(input->>'responsibleProfileId', '')::uuid;
  v_status text := coalesce(nullif(input->>'status', ''), 'ACTIVE');
  v_existing gestor.legal_clients%rowtype;
begin
  if not gestor_private.can_write_legal(target_org_id) then
    raise exception 'Legal write permission required' using errcode = '42501';
  end if;
  if v_status not in ('ACTIVE', 'INACTIVE') then raise exception 'invalid client status'; end if;

  if v_client_id is not null then
    select * into v_existing from gestor.legal_clients
    where id = v_client_id and organization_id = target_org_id
    for update;
    if v_existing.id is null then raise exception 'legal client not found'; end if;
  end if;

  select * into v_counterparty from gestor.counterparties
  where id = coalesce(nullif(input->>'counterpartyId', '')::uuid, v_existing.counterparty_id)
    and organization_id = target_org_id;
  if v_counterparty.id is null then raise exception 'counterparty not found'; end if;

  if v_responsible is not null and not exists (
    select 1 from gestor.organization_memberships m
    where m.organization_id = target_org_id and m.profile_id = v_responsible and m.status = 'ACTIVE'
  ) then
    raise exception 'responsible is not an active member';
  end if;

  if v_existing.id is null then
    insert into gestor.legal_clients (
      organization_id, counterparty_id, client_type, display_name, identifier_last4,
      responsible_profile_id, status, notes, created_by
    ) values (
      target_org_id, v_counterparty.id,
      case when v_counterparty.party_type = 'PERSON' then 'PF' else 'PJ' end,
      v_counterparty.display_name, v_counterparty.identifier_last4,
      v_responsible, v_status, nullif(input->>'notes', ''), auth.uid()
    )
    on conflict (organization_id, counterparty_id) do update set
      display_name = excluded.display_name,
      identifier_last4 = excluded.identifier_last4,
      responsible_profile_id = coalesce(excluded.responsible_profile_id, gestor.legal_clients.responsible_profile_id),
      notes = coalesce(excluded.notes, gestor.legal_clients.notes)
    returning id into v_client_id;
  else
    update gestor.legal_clients set
      counterparty_id = v_counterparty.id,
      client_type = case when v_counterparty.party_type = 'PERSON' then 'PF' else 'PJ' end,
      display_name = v_counterparty.display_name,
      identifier_last4 = v_counterparty.identifier_last4,
      responsible_profile_id = v_responsible,
      status = v_status,
      notes = nullif(input->>'notes', '')
    where id = v_client_id;
  end if;

  return jsonb_build_object('clientId', v_client_id);
end;
$$;

create or replace function gestor.command_legal_upsert_matter(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, auth, extensions
as $$
#variable_conflict use_variable
declare
  target_org_id uuid := nullif(input->>'organizationId', '')::uuid;
  v_matter_id uuid := nullif(input->>'matterId', '')::uuid;
  v_client_id uuid := nullif(input->>'clientId', '')::uuid;
  v_responsible uuid := nullif(input->>'responsibleProfileId', '')::uuid;
  v_status text := coalesce(nullif(input->>'status', ''), 'OPEN');
  v_number text;
begin
  if not gestor_private.can_write_legal(target_org_id) then
    raise exception 'Legal write permission required' using errcode = '42501';
  end if;
  if nullif(btrim(input->>'title'), '') is null then raise exception 'matter title is required'; end if;
  if v_status not in ('OPEN', 'ON_HOLD', 'CLOSED') then raise exception 'invalid matter status'; end if;
  if not exists (
    select 1 from gestor.legal_clients c where c.id = v_client_id and c.organization_id = target_org_id
  ) then
    raise exception 'legal client not found';
  end if;
  if v_responsible is not null and not exists (
    select 1 from gestor.organization_memberships m
    where m.organization_id = target_org_id and m.profile_id = v_responsible and m.status = 'ACTIVE'
  ) then
    raise exception 'responsible is not an active member';
  end if;

  if v_matter_id is null then
    insert into gestor.number_sequences (organization_id, sequence_code, prefix, current_value, padding)
    values (target_org_id, 'LEGAL_MATTER', 'CASO-', 0, 6)
    on conflict (organization_id, sequence_code) do nothing;
    v_number := gestor_private.next_number(target_org_id, 'LEGAL_MATTER');
    insert into gestor.legal_matters (
      organization_id, client_id, number, title, practice_area, description,
      responsible_profile_id, status, created_by
    ) values (
      target_org_id, v_client_id, v_number, btrim(input->>'title'),
      coalesce(nullif(input->>'practiceArea', ''), 'OUTRO'), nullif(input->>'description', ''),
      v_responsible, v_status, auth.uid()
    ) returning id into v_matter_id;
  else
    update gestor.legal_matters set
      client_id = v_client_id,
      title = btrim(input->>'title'),
      practice_area = coalesce(nullif(input->>'practiceArea', ''), practice_area),
      description = nullif(input->>'description', ''),
      responsible_profile_id = v_responsible,
      status = v_status,
      closed_at = case when v_status = 'CLOSED' then coalesce(closed_at, current_date) else null end
    where id = v_matter_id and organization_id = target_org_id
    returning number into v_number;
    if v_number is null then raise exception 'legal matter not found'; end if;
  end if;

  return jsonb_build_object('matterId', v_matter_id, 'number', v_number);
end;
$$;

-- Documento já enviado ao Storage (a política do bucket já conferiu o caminho).
create or replace function gestor.command_legal_register_document(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, auth, extensions
as $$
#variable_conflict use_variable
declare
  target_org_id uuid := nullif(input->>'organizationId', '')::uuid;
  v_matter_id uuid := nullif(input->>'matterId', '')::uuid;
  v_path text := input->>'objectPath';
  v_id uuid;
begin
  if not gestor_private.can_access_legal_documents(target_org_id) then
    raise exception 'Legal write permission required' using errcode = '42501';
  end if;
  if auth.uid() is null then raise exception 'authenticated user required' using errcode = '42501'; end if;
  if not exists (
    select 1 from gestor.legal_matters m where m.id = v_matter_id and m.organization_id = target_org_id
  ) then
    raise exception 'legal matter not found';
  end if;
  if not exists (
    select 1 from gestor_private.legal_document_path_owner(v_path) o
    where o.organization_id = target_org_id and o.matter_id = v_matter_id
  ) then
    raise exception 'invalid document path';
  end if;

  select id into v_id from gestor.legal_documents
  where bucket = 'gestor-legal-documents' and object_path = v_path;
  if v_id is not null then
    return jsonb_build_object('documentId', v_id, 'duplicate', true);
  end if;

  insert into gestor.legal_documents (
    organization_id, matter_id, category, object_path, file_name, mime_type, byte_size, uploaded_by
  ) values (
    target_org_id, v_matter_id, coalesce(nullif(input->>'category', ''), 'OUTRO'), v_path,
    input->>'fileName', input->>'mimeType', (input->>'byteSize')::bigint, auth.uid()
  ) returning id into v_id;

  return jsonb_build_object('documentId', v_id, 'duplicate', false);
end;
$$;

create or replace function gestor.command_legal_create_fee_agreement(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, auth, extensions
as $$
#variable_conflict use_variable
declare
  target_org_id uuid := nullif(input->>'organizationId', '')::uuid;
  v_matter_id uuid := nullif(input->>'matterId', '')::uuid;
  v_type text := upper(coalesce(input->>'feeType', ''));
  v_count integer;
  v_id uuid;
  v_number text;
begin
  if not gestor_private.can_write_legal_fees(target_org_id) then
    raise exception 'Legal fees permission required' using errcode = '42501';
  end if;
  if v_type not in ('FIXED', 'INSTALLMENTS', 'SUCCESS') then raise exception 'invalid fee type'; end if;
  if not exists (
    select 1 from gestor.legal_matters m where m.id = v_matter_id and m.organization_id = target_org_id
  ) then
    raise exception 'legal matter not found';
  end if;

  v_count := case v_type
    when 'INSTALLMENTS' then coalesce(nullif(input->>'installmentCount', '')::integer, 0)
    else 1 end;

  insert into gestor.number_sequences (organization_id, sequence_code, prefix, current_value, padding)
  values (target_org_id, 'LEGAL_FEE', 'HON-', 0, 6)
  on conflict (organization_id, sequence_code) do nothing;
  v_number := gestor_private.next_number(target_org_id, 'LEGAL_FEE');
  insert into gestor.legal_fee_agreements (
    organization_id, matter_id, number, fee_type, total_amount_cents, installment_count,
    first_due_date, success_basis_points, adjustment_index,
    late_fee_basis_points, daily_interest_basis_points, notes, created_by
  ) values (
    target_org_id, v_matter_id, v_number, v_type,
    case when v_type = 'SUCCESS' then null else nullif(input->>'totalAmountCents', '')::bigint end,
    v_count,
    nullif(input->>'firstDueDate', '')::date,
    case when v_type = 'SUCCESS' then nullif(input->>'successBasisPoints', '')::integer end,
    nullif(upper(input->>'adjustmentIndex'), ''),
    coalesce(nullif(input->>'lateFeeBasisPoints', '')::integer, 0),
    coalesce(nullif(input->>'dailyInterestBasisPoints', '')::integer, 0),
    nullif(input->>'notes', ''),
    auth.uid()
  ) returning id into v_id;

  return jsonb_build_object('feeAgreementId', v_id, 'number', v_number);
end;
$$;

-- Cria (uma vez) o acordo do motor universal do contrato de honorários.
create or replace function gestor_private.legal_ensure_billing_agreement(target_fee_agreement_id uuid)
returns uuid
language plpgsql
security definer
set search_path = gestor, gestor_private, extensions
as $$
declare
  v_fee gestor.legal_fee_agreements%rowtype;
  v_client gestor.legal_clients%rowtype;
  v_account_id uuid;
  v_billing_id uuid;
  v_first_due date;
begin
  select * into v_fee from gestor.legal_fee_agreements where id = target_fee_agreement_id;
  if v_fee.id is null then raise exception 'fee agreement not found'; end if;
  if v_fee.billing_agreement_id is not null then return v_fee.billing_agreement_id; end if;

  select c.* into v_client
  from gestor.legal_matters m
  join gestor.legal_clients c on c.id = m.client_id and c.organization_id = m.organization_id
  where m.id = v_fee.matter_id and m.organization_id = v_fee.organization_id;

  insert into gestor.customer_accounts (
    organization_id, account_kind, counterparty_id, display_name, identifier_last4, status
  )
  select cp.organization_id,
         case when cp.party_type = 'PERSON' then 'PERSON' else 'LEGAL_ENTITY' end,
         cp.id, cp.display_name, cp.identifier_last4, 'ACTIVE'
  from gestor.counterparties cp
  where cp.id = v_client.counterparty_id and cp.organization_id = v_fee.organization_id
  on conflict (organization_id, counterparty_id) do update
  set display_name = excluded.display_name
  returning id into v_account_id;
  if v_account_id is null then raise exception 'customer account not found'; end if;

  v_first_due := coalesce(v_fee.first_due_date, current_date);
  insert into gestor.billing_agreements (
    organization_id, number, agreement_kind, source_kind, counterparty_id, customer_account_id,
    status, starts_at, first_due_date, late_fee_basis_points, daily_interest_basis_points,
    terms_snapshot, metadata, created_by
  ) values (
    v_fee.organization_id, v_fee.number,
    case when v_fee.fee_type = 'INSTALLMENTS' then 'FIXED_INSTALLMENTS' else 'ONE_TIME' end,
    'MANUAL', v_client.counterparty_id, v_account_id,
    'ACTIVE', v_first_due, v_first_due, v_fee.late_fee_basis_points, v_fee.daily_interest_basis_points,
    jsonb_build_object('vertical', 'juridico', 'feeType', v_fee.fee_type,
      'adjustmentIndex', v_fee.adjustment_index),
    jsonb_build_object('legalFeeAgreementId', v_fee.id, 'legalMatterId', v_fee.matter_id),
    v_fee.created_by
  ) returning id into v_billing_id;

  update gestor.legal_fee_agreements
  set billing_agreement_id = v_billing_id
  where id = v_fee.id;

  return v_billing_id;
end;
$$;

revoke all on function gestor_private.legal_ensure_billing_agreement(uuid) from public, anon, authenticated;
grant execute on function gestor_private.legal_ensure_billing_agreement(uuid) to service_role;

-- Uma parcela = uma obrigação OPEN do motor universal.
create or replace function gestor_private.legal_insert_installment(
  target_fee_agreement_id uuid,
  p_sequence integer,
  p_kind text,
  p_due_date date,
  p_amount_cents bigint
)
returns uuid
language plpgsql
security definer
set search_path = gestor, gestor_private, extensions
as $$
declare
  v_fee gestor.legal_fee_agreements%rowtype;
  v_billing_id uuid;
  v_obligation_id uuid;
  v_id uuid;
begin
  select * into v_fee from gestor.legal_fee_agreements where id = target_fee_agreement_id;
  v_billing_id := gestor_private.legal_ensure_billing_agreement(v_fee.id);

  insert into gestor.receivable_obligations (
    organization_id, billing_agreement_id, sequence, due_date, description,
    original_amount_cents, status, source_snapshot
  ) values (
    v_fee.organization_id, v_billing_id, p_sequence, p_due_date,
    case when p_kind = 'SUCCESS' then 'Honorários de êxito'
      else 'Honorários ' || p_sequence || '/' || v_fee.installment_count end,
    p_amount_cents, 'OPEN',
    jsonb_build_object('vertical', 'juridico', 'legalFeeAgreementId', v_fee.id, 'kind', p_kind)
  ) returning id into v_obligation_id;

  insert into gestor.legal_fee_installments (
    organization_id, fee_agreement_id, sequence, installment_kind, due_date, amount_cents,
    receivable_obligation_id
  ) values (
    v_fee.organization_id, v_fee.id, p_sequence, p_kind, p_due_date, p_amount_cents, v_obligation_id
  ) returning id into v_id;

  return v_id;
end;
$$;

revoke all on function gestor_private.legal_insert_installment(uuid, integer, text, date, bigint) from public, anon, authenticated;
grant execute on function gestor_private.legal_insert_installment(uuid, integer, text, date, bigint) to service_role;

-- Gera as parcelas do fixo/parcelado. Idempotente: chamar de novo devolve as
-- parcelas já geradas (duplicate = true) e não cria nada.
create or replace function gestor.command_legal_generate_installments(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, auth, extensions
as $$
#variable_conflict use_variable
declare
  target_org_id uuid := nullif(input->>'organizationId', '')::uuid;
  v_fee gestor.legal_fee_agreements%rowtype;
  v_base bigint;
  v_remainder bigint;
  v_count integer;
  i integer;
begin
  if not gestor_private.can_write_legal_fees(target_org_id) then
    raise exception 'Legal fees permission required' using errcode = '42501';
  end if;

  select * into v_fee from gestor.legal_fee_agreements
  where id = nullif(input->>'feeAgreementId', '')::uuid and organization_id = target_org_id
  for update;
  if v_fee.id is null then raise exception 'fee agreement not found'; end if;
  if v_fee.fee_type = 'SUCCESS' then
    raise exception 'success fee needs the base amount (command_legal_set_success_base)';
  end if;
  if v_fee.status = 'CANCELLED' then raise exception 'fee agreement cancelled'; end if;

  select count(*) into v_count from gestor.legal_fee_installments where fee_agreement_id = v_fee.id;
  if v_count > 0 then
    return jsonb_build_object('feeAgreementId', v_fee.id, 'installments', v_count, 'duplicate', true);
  end if;

  v_base := v_fee.total_amount_cents / v_fee.installment_count;
  v_remainder := v_fee.total_amount_cents - v_base * v_fee.installment_count;
  if v_base <= 0 then raise exception 'installment amount must be positive'; end if;

  for i in 1..v_fee.installment_count loop
    perform gestor_private.legal_insert_installment(
      v_fee.id, i, 'INSTALLMENT',
      (v_fee.first_due_date + make_interval(months => i - 1))::date,
      v_base + case when i = 1 then v_remainder else 0 end
    );
  end loop;

  update gestor.legal_fee_agreements set status = 'ACTIVE' where id = v_fee.id;

  return jsonb_build_object('feeAgreementId', v_fee.id, 'installments', v_fee.installment_count, 'duplicate', false);
end;
$$;

-- Êxito: informa o valor-base (ex.: valor da condenação ou do acordo) e gera a
-- parcela única = base × percentual. Mesmo valor de novo = sem efeito; valor
-- diferente depois de informado é recusado.
create or replace function gestor.command_legal_set_success_base(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, auth, extensions
as $$
#variable_conflict use_variable
declare
  target_org_id uuid := nullif(input->>'organizationId', '')::uuid;
  v_fee gestor.legal_fee_agreements%rowtype;
  v_base bigint := nullif(input->>'baseAmountCents', '')::bigint;
  v_due date := coalesce(nullif(input->>'dueDate', '')::date, current_date);
  v_amount bigint;
  v_installment_id uuid;
begin
  if not gestor_private.can_write_legal_fees(target_org_id) then
    raise exception 'Legal fees permission required' using errcode = '42501';
  end if;
  if v_base is null or v_base <= 0 then raise exception 'base amount must be positive'; end if;

  select * into v_fee from gestor.legal_fee_agreements
  where id = nullif(input->>'feeAgreementId', '')::uuid and organization_id = target_org_id
  for update;
  if v_fee.id is null then raise exception 'fee agreement not found'; end if;
  if v_fee.fee_type <> 'SUCCESS' then raise exception 'fee agreement is not a success fee'; end if;
  if v_fee.status = 'CANCELLED' then raise exception 'fee agreement cancelled'; end if;

  if v_fee.success_base_amount_cents is not null then
    if v_fee.success_base_amount_cents <> v_base then
      raise exception 'success base already informed';
    end if;
    select id, amount_cents into v_installment_id, v_amount
    from gestor.legal_fee_installments where fee_agreement_id = v_fee.id and sequence = 1;
    return jsonb_build_object('feeAgreementId', v_fee.id, 'installmentId', v_installment_id,
      'amountCents', v_amount, 'duplicate', true);
  end if;

  v_amount := round(v_base::numeric * v_fee.success_basis_points / 10000)::bigint;
  if v_amount <= 0 then raise exception 'success fee amount must be positive'; end if;

  update gestor.legal_fee_agreements set
    success_base_amount_cents = v_base,
    success_base_informed_at = timezone('utc', now()),
    success_base_informed_by = auth.uid(),
    first_due_date = coalesce(first_due_date, v_due),
    status = 'ACTIVE'
  where id = v_fee.id;

  v_installment_id := gestor_private.legal_insert_installment(v_fee.id, 1, 'SUCCESS', v_due, v_amount);

  return jsonb_build_object('feeAgreementId', v_fee.id, 'installmentId', v_installment_id,
    'amountCents', v_amount, 'duplicate', false);
end;
$$;

revoke all on function gestor.legal_matter_private_fields(jsonb) from public, anon;
revoke all on function gestor.command_legal_upsert_client(jsonb) from public, anon;
revoke all on function gestor.command_legal_upsert_matter(jsonb) from public, anon;
revoke all on function gestor.command_legal_register_document(jsonb) from public, anon;
revoke all on function gestor.command_legal_create_fee_agreement(jsonb) from public, anon;
revoke all on function gestor.command_legal_generate_installments(jsonb) from public, anon;
revoke all on function gestor.command_legal_set_success_base(jsonb) from public, anon;
grant execute on function gestor.legal_matter_private_fields(jsonb) to authenticated, service_role;
grant execute on function gestor.command_legal_upsert_client(jsonb) to authenticated, service_role;
grant execute on function gestor.command_legal_upsert_matter(jsonb) to authenticated, service_role;
grant execute on function gestor.command_legal_register_document(jsonb) to authenticated, service_role;
grant execute on function gestor.command_legal_create_fee_agreement(jsonb) to authenticated, service_role;
grant execute on function gestor.command_legal_generate_installments(jsonb) to authenticated, service_role;
grant execute on function gestor.command_legal_set_success_base(jsonb) to authenticated, service_role;

commit;

reset search_path;
