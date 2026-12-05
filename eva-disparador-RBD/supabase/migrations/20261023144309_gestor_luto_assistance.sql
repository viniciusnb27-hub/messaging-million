-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/migrations/202610190050_luto_assistance.sql
-- Portabilidade: docs/eva-unification/gestorflow-portabilidade.md
set search_path = gestor, gestor_private, extensions;

-- L27 (Cruzeiro do Sul): assistência funeral, o acionamento quando ocorre um óbito.
--
-- Antes desta migration a tabela gestor.assistance_requests existia (0004), mas
-- nenhum comando gravava nela, não havia regra de direito, e qualquer membro
-- ativo da empresa (inclusive o vendedor) lia e gravava direto pela API
-- (políticas *_member_* de 202609190008). O gatilho genérico de auditoria
-- copiava a linha inteira para audit_logs, que o financeiro lê.
--
-- A partir daqui:
--   * comandos no banco (SECURITY DEFINER, chamados pela tela via RPC com o
--     login de quem chama) para abrir o atendimento, conferir o direito,
--     autorizar exceção, registrar etapas e prestadores, anexar documentos e
--     encerrar;
--   * o falecido precisa ser beneficiário de uma assinatura de plano funeral da
--     própria empresa;
--   * conferência do direito por benefício pedido: assinatura ativa, beneficiário
--     no plano, benefício incluído, carência cumprida na data do óbito e
--     faturas em atraso. O motivo da negativa sai em português;
--   * exceção: só quem tem a permissão nova assistance.exception autoriza, com
--     justificativa. Fica gravado quem, quando, por quê e para quais motivos;
--   * dados de óbito (data, local, quem chamou, documentos) só para quem tem
--     assistance.read ou assistance.write. O vendedor (SELLER) não tem;
--   * escrita direta nas tabelas fechada para a tela; tudo passa pelos comandos;
--   * auditoria própria (source FUNERAL_ASSISTANCE) só com ids, situação e
--     códigos, sem local, telefone nem observações;
--   * a causa da morte nunca é gravada: não existe campo para ela, os comandos
--     recusam chaves e textos que a tragam, e as colunas de texto têm CHECK;
--   * documentos no bucket privado próprio assistance-documents, pasta
--     <organization_id>/<request_id>/.
--
-- Pendente do cliente (marcado no banco com pending_client = true):
--   * as etapas do atendimento: as de assistance_step_templates são provisórias
--     e configuráveis (command_configure_assistance_steps);
--   * tolerância de atraso de pagamento (assistance_settings.overdue_tolerance_days):
--     sem valor, vale 0 dia, ou seja, qualquer fatura vencida nega o direito e
--     o atendente com permissão decide a exceção (businessRules
--     delinquencyPolicy.deathWithOverduePayment = PENDENTE_CLIENTE);
--   * quem além do administrador pode autorizar exceção (hoje só OWNER);
--   * o que acontece com o plano e os outros beneficiários depois do óbito
--     (nada é alterado automaticamente aqui).
--
-- Isolamento por cliente: os comandos e o bucket só funcionam para empresas com
-- o módulo funeral_assistance. O Celomar (veículos) não ganha nada utilizável.
-- Nada é apagado: atendimento cancelado continua guardado; documento enviado
-- não é sobrescrito nem removido.
begin;

-- ---------------------------------------------------------------------------
-- 1. Permissão de exceção
-- ---------------------------------------------------------------------------
insert into gestor.permissions (code, description) values
  ('assistance.exception', 'Autorizar exceção no direito da assistência funeral')
on conflict (code) do update set description = excluded.description;

-- ---------------------------------------------------------------------------
-- 2. Regras de acesso
-- ---------------------------------------------------------------------------

create or replace function gestor_private.assistance_module_enabled(target_organization_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select gestor_private.tenant_has_module(target_organization_id, 'funeral_assistance');
$$;

-- Leitura dos dados de óbito: permissão de assistência (não depende do módulo,
-- para que nenhuma linha antiga fique aberta a quem não tem a permissão).
create or replace function gestor_private.can_read_assistance(target_organization_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select gestor_private.has_permission(target_organization_id, 'assistance.read')
    or gestor_private.has_permission(target_organization_id, 'assistance.write');
$$;

create or replace function gestor_private.can_write_assistance(target_organization_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select gestor_private.has_permission(target_organization_id, 'assistance.write')
    and gestor_private.assistance_module_enabled(target_organization_id);
$$;

create or replace function gestor_private.can_authorize_assistance_exception(target_organization_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select gestor_private.has_permission(target_organization_id, 'assistance.exception')
    and gestor_private.assistance_module_enabled(target_organization_id);
$$;

create or replace function gestor_private.can_configure_assistance(target_organization_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select gestor_private.has_permission(target_organization_id, 'admin.full')
    and gestor_private.assistance_module_enabled(target_organization_id);
$$;

-- ---------------------------------------------------------------------------
-- 3. Causa da morte: nunca gravar
-- ---------------------------------------------------------------------------

-- Texto que fala da causa da morte (causa da morte, causa mortis, causa do
-- óbito, CID). Usada nos comandos e nos CHECK das colunas de texto.
create or replace function gestor_private.assistance_mentions_cause_of_death(value text)
returns boolean
language sql
immutable
set search_path = pg_catalog
as $$
  select coalesce(
    value ~* 'causa[[:space:]]*(da[[:space:]]+morte|mortis|do[[:space:]]+[oó]bito|de[[:space:]]+[oó]bito|da[[:space:]]+[oó]bito|do[[:space:]]+falecimento)'
      or value ~* '(^|[^[:alnum:]])cid([[:space:]]*-?[[:space:]]*10)?([^[:alnum:]]|$)'
      or value ~* 'motivo[[:space:]]+(da[[:space:]]+morte|do[[:space:]]+[oó]bito)',
    false
  );
$$;

create or replace function gestor_private.assistance_clean_text(value text, field_label text, max_length integer)
returns text
language plpgsql
immutable
set search_path = ''
as $$
declare
  v text := nullif(btrim(coalesce(value, '')), '');
begin
  if v is null then
    return null;
  end if;
  if char_length(v) > max_length then
    raise exception using errcode = '22023',
      message = format('%s muito longo (máximo %s caracteres).', field_label, max_length);
  end if;
  if gestor_private.assistance_mentions_cause_of_death(v) then
    raise exception using errcode = '22023',
      message = format('Não registre a causa da morte. Retire essa informação de "%s".', field_label);
  end if;
  return v;
end;
$$;

-- Recusa chaves que tragam a causa da morte (causeOfDeath, causa, cid...).
create or replace function gestor_private.assistance_reject_cause_keys(input jsonb)
returns void
language plpgsql
immutable
set search_path = ''
as $$
begin
  if exists (
    select 1 from jsonb_object_keys(coalesce(input, '{}'::jsonb)) k
    where lower(k) ~ '(caus|mortis|^cid|cid10|cid_10|diagn)'
  ) then
    raise exception using errcode = '22023',
      message = 'A causa da morte não é registrada no sistema. Retire esse campo.';
  end if;
end;
$$;

-- ---------------------------------------------------------------------------
-- 4. Estrutura
-- ---------------------------------------------------------------------------

-- Configuração por empresa. Valores do cliente ainda pendentes.
create table if not exists gestor.assistance_settings (
  organization_id uuid primary key references gestor.organizations(id),
  overdue_tolerance_days integer check (overdue_tolerance_days is null or overdue_tolerance_days between 0 and 365),
  pending_client boolean not null default true,
  notes text check (notes is null or char_length(notes) <= 500),
  updated_by uuid references gestor.profiles(id),
  updated_at timestamptz not null default timezone('utc', now())
);

-- Etapas do atendimento (modelo da empresa). Provisórias: o procedimento real
-- virá do cliente.
create table if not exists gestor.assistance_step_templates (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  code text not null check (code ~ '^[A-Z][A-Z0-9_]{1,39}$'),
  name text not null check (char_length(name) between 2 and 120),
  description text check (description is null or char_length(description) <= 300),
  position integer not null check (position between 1 and 100),
  required boolean not null default true,
  status text not null default 'ACTIVE' check (status in ('ACTIVE', 'INACTIVE')),
  pending_client boolean not null default true,
  created_at timestamptz not null default timezone('utc', now()),
  updated_at timestamptz not null default timezone('utc', now()),
  unique (organization_id, code)
);

create table if not exists gestor.assistance_providers (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  name text not null check (char_length(name) between 2 and 120),
  provider_type text not null default 'OUTRO'
    check (provider_type in ('FUNERARIA', 'TRANSLADO', 'CREMATORIO', 'CEMITERIO', 'CARTORIO', 'OUTRO')),
  phone text check (phone is null or phone ~ '^[0-9]{10,13}$'),
  city text check (city is null or char_length(city) <= 100),
  status text not null default 'ACTIVE' check (status in ('ACTIVE', 'INACTIVE')),
  created_by uuid references gestor.profiles(id),
  created_at timestamptz not null default timezone('utc', now()),
  updated_at timestamptz not null default timezone('utc', now())
);

create unique index if not exists assistance_providers_name_idx
  on gestor.assistance_providers(organization_id, lower(name));

alter table gestor.assistance_requests
  add column if not exists caller_name text,
  add column if not exists caller_phone text,
  add column if not exists caller_relationship text,
  add column if not exists event_city text,
  add column if not exists location_type text,
  add column if not exists eligibility_status text not null default 'PENDING',
  add column if not exists eligibility_checked_at timestamptz,
  add column if not exists exception_authorized_by uuid references gestor.profiles(id),
  add column if not exists exception_authorized_at timestamptz,
  add column if not exists exception_justification text,
  add column if not exists closed_by uuid references gestor.profiles(id),
  add column if not exists closure_reason text,
  add column if not exists idempotency_key text,
  add column if not exists updated_at timestamptz not null default timezone('utc', now());

alter table gestor.assistance_requests
  drop constraint if exists assistance_requests_eligibility_status_check,
  add constraint assistance_requests_eligibility_status_check
    check (eligibility_status in ('PENDING', 'ELIGIBLE', 'DENIED', 'EXCEPTION_AUTHORIZED')),
  drop constraint if exists assistance_requests_location_type_check,
  add constraint assistance_requests_location_type_check
    check (location_type is null or location_type in ('HOSPITAL', 'RESIDENCIA', 'VIA_PUBLICA', 'IML', 'OUTRO')),
  drop constraint if exists assistance_requests_caller_phone_check,
  add constraint assistance_requests_caller_phone_check
    check (caller_phone is null or caller_phone ~ '^[0-9]{10,13}$'),
  drop constraint if exists assistance_requests_no_cause_of_death,
  add constraint assistance_requests_no_cause_of_death
    check (
      not gestor_private.assistance_mentions_cause_of_death(notes)
      and not gestor_private.assistance_mentions_cause_of_death(event_location)
      and not gestor_private.assistance_mentions_cause_of_death(denial_reason)
      and not gestor_private.assistance_mentions_cause_of_death(exception_justification)
      and not gestor_private.assistance_mentions_cause_of_death(closure_reason)
      and not gestor_private.assistance_mentions_cause_of_death(caller_relationship)
    ) not valid;

create unique index if not exists assistance_requests_idempotency_idx
  on gestor.assistance_requests(organization_id, idempotency_key)
  where idempotency_key is not null;

-- Um atendimento por falecido (cancelado não conta).
create unique index if not exists assistance_requests_one_per_person_idx
  on gestor.assistance_requests(organization_id, covered_person_id)
  where status <> 'CANCELLED';

create index if not exists assistance_requests_opened_idx
  on gestor.assistance_requests(organization_id, opened_at desc);

-- Benefícios pedidos e a conferência de cada um.
create table if not exists gestor.assistance_request_benefits (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  request_id uuid not null references gestor.assistance_requests(id),
  benefit_id uuid not null references gestor.benefits(id),
  benefit_code text not null,
  benefit_name text not null,
  coverage_id uuid references gestor.funeral_coverages(id),
  eligibility_status text not null default 'PENDING'
    check (eligibility_status in ('PENDING', 'ELIGIBLE', 'DENIED', 'EXCEPTION_AUTHORIZED')),
  denial_codes text[] not null default '{}',
  denial_reason text check (denial_reason is null or char_length(denial_reason) <= 1000),
  waiting_period_ends_at date,
  checked_at timestamptz,
  exception_codes text[] not null default '{}',
  exception_authorized_by uuid references gestor.profiles(id),
  exception_authorized_at timestamptz,
  exception_justification text
    check (exception_justification is null or char_length(exception_justification) between 10 and 500),
  created_at timestamptz not null default timezone('utc', now()),
  updated_at timestamptz not null default timezone('utc', now()),
  unique (request_id, benefit_id),
  check (not gestor_private.assistance_mentions_cause_of_death(exception_justification))
);

-- Etapas do atendimento (cópia do modelo na abertura).
create table if not exists gestor.assistance_request_steps (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  request_id uuid not null references gestor.assistance_requests(id),
  template_code text not null,
  name text not null,
  position integer not null,
  required boolean not null default true,
  status text not null default 'PENDING'
    check (status in ('PENDING', 'IN_PROGRESS', 'DONE', 'SKIPPED')),
  provider_id uuid references gestor.assistance_providers(id),
  scheduled_at timestamptz,
  notes text check (notes is null or char_length(notes) <= 500),
  started_at timestamptz,
  completed_at timestamptz,
  updated_by uuid references gestor.profiles(id),
  created_at timestamptz not null default timezone('utc', now()),
  updated_at timestamptz not null default timezone('utc', now()),
  unique (request_id, template_code),
  check (not gestor_private.assistance_mentions_cause_of_death(notes))
);

create table if not exists gestor.assistance_request_documents (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  request_id uuid not null references gestor.assistance_requests(id),
  document_type text not null
    check (document_type in (
      'CERTIDAO_OBITO', 'DOCUMENTO_FALECIDO', 'DOCUMENTO_RESPONSAVEL',
      'AUTORIZACAO', 'NOTA_PRESTADOR', 'OUTRO'
    )),
  bucket text not null default 'gestor-assistance-documents' check (bucket = 'gestor-assistance-documents'),
  object_path text not null,
  file_name text not null check (char_length(file_name) between 1 and 200),
  mime_type text not null check (mime_type in ('application/pdf', 'image/jpeg', 'image/png')),
  byte_size bigint not null check (byte_size > 0 and byte_size <= 10485760),
  notes text check (notes is null or char_length(notes) <= 300),
  uploaded_by uuid not null references gestor.profiles(id),
  uploaded_at timestamptz not null default timezone('utc', now()),
  unique (bucket, object_path),
  check (object_path like organization_id::text || '/' || request_id::text || '/%'),
  check (object_path !~ '\.\.' and object_path !~ '//'),
  check (not gestor_private.assistance_mentions_cause_of_death(notes))
);

create index if not exists assistance_request_benefits_request_idx
  on gestor.assistance_request_benefits(request_id);
create index if not exists assistance_request_steps_request_idx
  on gestor.assistance_request_steps(request_id, position);
create index if not exists assistance_request_documents_request_idx
  on gestor.assistance_request_documents(request_id, uploaded_at);

-- Documento enviado não muda nem some.
drop trigger if exists assistance_request_documents_immutable on gestor.assistance_request_documents;
create trigger assistance_request_documents_immutable
before update or delete on gestor.assistance_request_documents
for each row execute function gestor_private.prevent_mutation();

drop trigger if exists assistance_request_documents_no_truncate on gestor.assistance_request_documents;
create trigger assistance_request_documents_no_truncate
before truncate on gestor.assistance_request_documents
for each statement execute function gestor_private.prevent_mutation();

-- Atendimento e conferência também não são apagados.
drop trigger if exists assistance_requests_no_delete on gestor.assistance_requests;
create trigger assistance_requests_no_delete
before delete on gestor.assistance_requests
for each row execute function gestor_private.prevent_mutation();

drop trigger if exists assistance_request_benefits_no_delete on gestor.assistance_request_benefits;
create trigger assistance_request_benefits_no_delete
before delete on gestor.assistance_request_benefits
for each row execute function gestor_private.prevent_mutation();

drop trigger if exists assistance_request_steps_no_delete on gestor.assistance_request_steps;
create trigger assistance_request_steps_no_delete
before delete on gestor.assistance_request_steps
for each row execute function gestor_private.prevent_mutation();

drop trigger if exists assistance_requests_touch_updated_at on gestor.assistance_requests;
create trigger assistance_requests_touch_updated_at
before update on gestor.assistance_requests
for each row execute function gestor_private.touch_updated_at();

drop trigger if exists assistance_request_benefits_touch_updated_at on gestor.assistance_request_benefits;
create trigger assistance_request_benefits_touch_updated_at
before update on gestor.assistance_request_benefits
for each row execute function gestor_private.touch_updated_at();

drop trigger if exists assistance_request_steps_touch_updated_at on gestor.assistance_request_steps;
create trigger assistance_request_steps_touch_updated_at
before update on gestor.assistance_request_steps
for each row execute function gestor_private.touch_updated_at();

drop trigger if exists assistance_step_templates_touch_updated_at on gestor.assistance_step_templates;
create trigger assistance_step_templates_touch_updated_at
before update on gestor.assistance_step_templates
for each row execute function gestor_private.touch_updated_at();

drop trigger if exists assistance_providers_touch_updated_at on gestor.assistance_providers;
create trigger assistance_providers_touch_updated_at
before update on gestor.assistance_providers
for each row execute function gestor_private.touch_updated_at();

-- ---------------------------------------------------------------------------
-- 5. Auditoria sem dados de óbito
-- ---------------------------------------------------------------------------

-- O gatilho genérico (gestor_private.audit_row_change, 0007) copiava a linha inteira
-- (local, observações) para audit_logs, que quem tem audit.read (financeiro)
-- lê. Este grava só id, número e situação.
create or replace function gestor_private.audit_assistance_row_change()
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
    'FUNERAL_ASSISTANCE',
    tg_table_name,
    v_row->>'id',
    tg_op,
    case when v_old is not null then jsonb_strip_nulls(jsonb_build_object(
      'status', v_old->>'status',
      'eligibilityStatus', v_old->>'eligibility_status'
    )) end,
    case when tg_op <> 'DELETE' then jsonb_strip_nulls(jsonb_build_object(
      'number', v_row->>'number',
      'status', v_row->>'status',
      'eligibilityStatus', v_row->>'eligibility_status'
    )) end
  );
  return coalesce(new, old);
end;
$$;

drop trigger if exists assistance_requests_audit on gestor.assistance_requests;
create trigger assistance_requests_audit
after insert or update or delete on gestor.assistance_requests
for each row execute function gestor_private.audit_assistance_row_change();

-- Ação de negócio (abrir, conferir, exceção, etapa, documento, encerrar), em
-- operation STATE_TRANSITION com a ação em metadata.action.
create or replace function gestor_private.assistance_audit(
  target_organization_id uuid,
  target_table text,
  target_record_id uuid,
  target_action text,
  details jsonb
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_request_id text;
begin
  begin
    v_request_id := nullif(current_setting('request.headers', true), '')::jsonb->>'x-request-id';
  exception when others then
    v_request_id := null;
  end;

  insert into gestor.audit_logs (
    organization_id, actor_profile_id, request_id, source, table_name,
    record_id, operation, new_data, metadata
  ) values (
    target_organization_id,
    auth.uid(),
    v_request_id,
    'FUNERAL_ASSISTANCE',
    target_table,
    target_record_id::text,
    'STATE_TRANSITION',
    null,
    jsonb_build_object('action', target_action) || coalesce(details, '{}'::jsonb)
  );
end;
$$;

-- ---------------------------------------------------------------------------
-- 6. RLS e privilégios
-- ---------------------------------------------------------------------------

drop policy if exists assistance_requests_member_read on gestor.assistance_requests;
drop policy if exists assistance_requests_member_insert on gestor.assistance_requests;
drop policy if exists assistance_requests_member_update on gestor.assistance_requests;
drop policy if exists assistance_requests_assistance_read on gestor.assistance_requests;
create policy assistance_requests_assistance_read
on gestor.assistance_requests for select to authenticated
using (gestor_private.can_read_assistance(organization_id));

alter table gestor.assistance_settings enable row level security;
alter table gestor.assistance_step_templates enable row level security;
alter table gestor.assistance_providers enable row level security;
alter table gestor.assistance_request_benefits enable row level security;
alter table gestor.assistance_request_steps enable row level security;
alter table gestor.assistance_request_documents enable row level security;

do $$
declare
  v_table text;
begin
  foreach v_table in array array[
    'assistance_settings',
    'assistance_step_templates',
    'assistance_providers',
    'assistance_request_benefits',
    'assistance_request_steps',
    'assistance_request_documents'
  ]
  loop
    execute format('drop policy if exists %I on gestor.%I', v_table || '_assistance_read', v_table);
    execute format(
      'create policy %I on gestor.%I for select to authenticated using (gestor_private.can_read_assistance(organization_id))',
      v_table || '_assistance_read', v_table
    );
  end loop;
end;
$$;

revoke all on gestor.assistance_requests from public, anon, authenticated;
grant select on gestor.assistance_requests to authenticated;

revoke all on gestor.assistance_settings from public, anon, authenticated, service_role;
revoke all on gestor.assistance_step_templates from public, anon, authenticated, service_role;
revoke all on gestor.assistance_providers from public, anon, authenticated, service_role;
revoke all on gestor.assistance_request_benefits from public, anon, authenticated, service_role;
revoke all on gestor.assistance_request_steps from public, anon, authenticated, service_role;
revoke all on gestor.assistance_request_documents from public, anon, authenticated, service_role;
grant select on gestor.assistance_settings, gestor.assistance_step_templates,
  gestor.assistance_providers, gestor.assistance_request_benefits,
  gestor.assistance_request_steps, gestor.assistance_request_documents to authenticated;
grant select, insert, update on gestor.assistance_settings, gestor.assistance_step_templates,
  gestor.assistance_providers, gestor.assistance_request_benefits,
  gestor.assistance_request_steps to service_role;
grant select, insert on gestor.assistance_request_documents to service_role;

-- ---------------------------------------------------------------------------
-- 7. Padrões da empresa: etapas provisórias, configuração e permissão
-- ---------------------------------------------------------------------------

create or replace function gestor_private.apply_assistance_defaults(target_organization_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if target_organization_id is null then
    return;
  end if;

  insert into gestor.assistance_settings (organization_id, overdue_tolerance_days, pending_client, notes)
  values (
    target_organization_id, null, true,
    'Tolerância de atraso pendente do cliente: sem valor, qualquer fatura vencida nega o direito e cabe exceção.'
  )
  on conflict (organization_id) do nothing;

  -- Etapas provisórias. O procedimento real virá do cliente.
  insert into gestor.assistance_step_templates (
    organization_id, code, name, description, position, required, pending_client
  )
  select target_organization_id, s.code, s.name, s.description, s.position, s.required, true
  from (values
    ('RECEBER_CHAMADO', 'Receber o chamado', 'Registrar quem chamou, local e data do óbito.', 1, true),
    ('CONFERIR_DOCUMENTOS', 'Conferir documentos', 'Certidão de óbito e documentos do falecido e do responsável.', 2, true),
    ('ACIONAR_PRESTADOR', 'Acionar prestador', 'Funerária, translado, crematório ou cemitério.', 3, true),
    ('REALIZAR_SERVICO', 'Realizar o serviço', 'Velório, sepultamento ou cremação, conforme o plano.', 4, true),
    ('CONFIRMAR_COM_FAMILIA', 'Confirmar com a família', 'Retorno à família depois do serviço.', 5, false)
  ) as s(code, name, description, position, required)
  on conflict (organization_id, code) do nothing;

  -- Exceção: por enquanto só o administrador (OWNER). Quem mais pode, o
  -- cliente decide.
  insert into gestor.role_permissions (role_id, permission_id)
  select r.id, p.id
  from gestor.roles r
  join gestor.permissions p on p.code = 'assistance.exception'
  where r.organization_id = target_organization_id
    and r.code = 'OWNER'
  on conflict do nothing;
end;
$$;

create or replace function gestor_private.assistance_on_module_entitlement()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.enabled and lower(new.module_code::text) = 'funeral_assistance' then
    perform gestor_private.apply_assistance_defaults(new.organization_id);
  end if;
  return new;
end;
$$;

drop trigger if exists tenant_module_entitlements_assistance_defaults on gestor.tenant_module_entitlements;
create trigger tenant_module_entitlements_assistance_defaults
after insert or update of enabled, module_code on gestor.tenant_module_entitlements
for each row execute function gestor_private.assistance_on_module_entitlement();

do $$
declare
  v_org record;
begin
  for v_org in
    select distinct e.organization_id
    from gestor.tenant_module_entitlements e
    where e.enabled and lower(e.module_code::text) = 'funeral_assistance'
  loop
    perform gestor_private.apply_assistance_defaults(v_org.organization_id);
  end loop;
end;
$$;

-- ---------------------------------------------------------------------------
-- 8. Auxiliares dos comandos
-- ---------------------------------------------------------------------------

create or replace function gestor_private.assistance_uuid(input jsonb, field text)
returns uuid
language plpgsql
immutable
set search_path = ''
as $$
begin
  return nullif(btrim(coalesce(input->>field, '')), '')::uuid;
exception when invalid_text_representation then
  raise exception using errcode = '22023', message = format('Identificador inválido em %s.', field);
end;
$$;

-- Empresa pelo organizationId ou tenantSlug; quem chama precisa ser membro ativo.
create or replace function gestor_private.assistance_organization(input jsonb)
returns uuid
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_org uuid := gestor_private.assistance_uuid(input, 'organizationId');
  v_slug text := nullif(btrim(coalesce(input->>'tenantSlug', '')), '');
begin
  if v_org is null and v_slug is not null then
    select o.id into v_org
    from gestor.organizations o
    where lower(o.slug::text) = lower(v_slug);
  end if;

  if v_org is null
     or auth.uid() is null
     or not gestor_private.is_active_member(v_org) then
    raise exception using errcode = 'P0002', message = 'Empresa não encontrada.';
  end if;
  return v_org;
end;
$$;

create or replace function gestor_private.assistance_assert_write(target_organization_id uuid)
returns void
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not gestor_private.assistance_module_enabled(target_organization_id) then
    raise exception using errcode = '42501',
      message = 'Assistência funeral não está habilitada para esta empresa.';
  end if;
  if not gestor_private.can_write_assistance(target_organization_id) then
    raise exception using errcode = '42501',
      message = 'Você não tem permissão para operar a assistência funeral.';
  end if;
end;
$$;

-- Atendimento pelo requestId, travado para alteração, conferindo empresa e permissão.
create or replace function gestor_private.assistance_lock_request(input jsonb)
returns gestor.assistance_requests
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid := gestor_private.assistance_uuid(input, 'requestId');
  v_row gestor.assistance_requests%rowtype;
begin
  if v_id is null then
    raise exception using errcode = '22023', message = 'Informe o atendimento.';
  end if;
  select * into v_row from gestor.assistance_requests r where r.id = v_id for update;
  if v_row.id is null or auth.uid() is null or not gestor_private.is_active_member(v_row.organization_id) then
    raise exception using errcode = 'P0002', message = 'Atendimento não encontrado.';
  end if;
  perform gestor_private.assistance_assert_write(v_row.organization_id);
  return v_row;
end;
$$;

create or replace function gestor_private.assistance_local_date(target_organization_id uuid, value timestamptz)
returns date
language sql
stable
security definer
set search_path = ''
as $$
  select (timezone(coalesce(o.timezone, 'America/Sao_Paulo'), coalesce(value, now())))::date
  from gestor.organizations o
  where o.id = target_organization_id;
$$;

create or replace function gestor_private.assistance_status_label(value text)
returns text
language sql
immutable
set search_path = ''
as $$
  select case value
    when 'PENDING_DATA' then 'falta cadastro'
    when 'PENDING_SIGNATURE' then 'falta assinatura do contrato'
    when 'PENDING_PAYMENT' then 'falta o primeiro pagamento'
    when 'PROVISIONING' then 'em ativação'
    when 'PROVISIONING_FAILED' then 'falha na ativação'
    when 'REQUIRES_MANUAL_REVIEW' then 'em revisão'
    else lower(coalesce(value, 'desconhecida'))
  end;
$$;

-- ---------------------------------------------------------------------------
-- 9. Conferência do direito
-- ---------------------------------------------------------------------------

-- Recalcula o direito de cada benefício pedido na data do óbito (fuso da
-- empresa). Atualiza benefícios e atendimento e devolve o resumo.
create or replace function gestor_private.assistance_evaluate(target_request_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_req gestor.assistance_requests%rowtype;
  v_sub gestor.subscriptions%rowtype;
  v_member gestor.subscription_members%rowtype;
  v_cov gestor.funeral_coverages%rowtype;
  v_ref date;
  v_tolerance integer;
  v_tolerance_pending boolean;
  v_overdue_count integer;
  v_oldest_due date;
  v_base_codes text[] := '{}';
  v_base_msgs text[] := '{}';
  v_codes text[];
  v_msgs text[];
  v_ends date;
  v_status text;
  v_benefit record;
  v_benefits jsonb := '[]'::jsonb;
  v_any_denied boolean := false;
  v_any_exception boolean := false;
  v_reasons text[] := '{}';
  v_req_eligibility text;
  v_req_status text;
  v_snapshot jsonb;
begin
  select * into v_req from gestor.assistance_requests r where r.id = target_request_id for update;
  select * into v_sub from gestor.subscriptions s where s.id = v_req.subscription_id;
  select * into v_member
  from gestor.subscription_members m
  where m.subscription_id = v_req.subscription_id
    and m.person_id = v_req.covered_person_id;

  v_ref := gestor_private.assistance_local_date(v_req.organization_id, v_req.event_date);

  select st.overdue_tolerance_days, coalesce(st.pending_client, true)
  into v_tolerance, v_tolerance_pending
  from gestor.assistance_settings st
  where st.organization_id = v_req.organization_id;
  v_tolerance_pending := coalesce(v_tolerance_pending, true) or v_tolerance is null;
  v_tolerance := coalesce(v_tolerance, 0);

  -- Assinatura
  if v_sub.id is null or v_sub.organization_id <> v_req.organization_id then
    v_base_codes := v_base_codes || 'SUBSCRIPTION_NOT_FOUND'::text;
    v_base_msgs := v_base_msgs || 'Plano não encontrado nesta empresa.'::text;
  elsif v_sub.status in ('ACTIVE', 'WAITING_CARENCY') then
    null;
  elsif v_sub.status = 'OVERDUE' then
    v_base_codes := v_base_codes || 'SUBSCRIPTION_OVERDUE'::text;
    v_base_msgs := v_base_msgs || 'O plano está marcado com pagamento em atraso.'::text;
  elsif v_sub.status = 'SUSPENDED' then
    v_base_codes := v_base_codes || 'SUBSCRIPTION_SUSPENDED'::text;
    v_base_msgs := v_base_msgs || 'O plano está suspenso.'::text;
  elsif v_sub.status = 'CANCELLED' then
    v_base_codes := v_base_codes || 'SUBSCRIPTION_CANCELLED'::text;
    v_base_msgs := v_base_msgs || 'O plano está cancelado.'::text;
  else
    v_base_codes := v_base_codes || 'SUBSCRIPTION_NOT_ACTIVE'::text;
    v_base_msgs := v_base_msgs
      || format('O plano ainda não está ativo (%s).', gestor_private.assistance_status_label(v_sub.status));
  end if;

  -- Beneficiário
  if v_member.id is null then
    v_base_codes := v_base_codes || 'NOT_BENEFICIARY'::text;
    v_base_msgs := v_base_msgs || 'A pessoa não está entre os beneficiários deste plano.'::text;
  elsif v_member.status = 'SUSPENDED' then
    v_base_codes := v_base_codes || 'BENEFICIARY_SUSPENDED'::text;
    v_base_msgs := v_base_msgs || 'O beneficiário está suspenso no plano.'::text;
  elsif v_member.status = 'CANCELLED' or (v_member.ends_at is not null and v_member.ends_at < v_ref) then
    v_base_codes := v_base_codes || 'BENEFICIARY_REMOVED'::text;
    v_base_msgs := v_base_msgs || 'O beneficiário saiu do plano antes do óbito.'::text;
  end if;

  -- Pagamento: faturas da família vencidas antes do óbito (com a tolerância).
  if v_sub.id is not null then
    select count(*)::integer, min(i.due_date)
    into v_overdue_count, v_oldest_due
    from gestor.invoices i
    where i.organization_id = v_req.organization_id
      and i.household_id = v_sub.household_id
      and i.status in ('OPEN', 'PARTIALLY_PAID', 'OVERDUE')
      and i.due_date + v_tolerance < v_ref;
    if v_overdue_count > 0 then
      v_base_codes := v_base_codes || 'INVOICE_OVERDUE'::text;
      v_base_msgs := v_base_msgs || format(
        'Há %s fatura(s) em atraso; a mais antiga venceu em %s.',
        v_overdue_count, to_char(v_oldest_due, 'DD/MM/YYYY')
      );
    end if;
  end if;

  for v_benefit in
    select rb.id, rb.benefit_id, rb.benefit_code, rb.benefit_name,
           rb.exception_codes, rb.exception_authorized_at
    from gestor.assistance_request_benefits rb
    where rb.request_id = v_req.id
    order by rb.benefit_code
  loop
    v_codes := v_base_codes;
    v_msgs := v_base_msgs;
    v_ends := null;
    v_cov := null;

    if v_sub.id is not null then
      select * into v_cov
      from gestor.funeral_coverages c
      where c.subscription_id = v_sub.id
        and c.benefit_id = v_benefit.benefit_id;
    end if;

    if v_cov.id is null then
      v_codes := v_codes || 'BENEFIT_NOT_IN_PLAN'::text;
      v_msgs := v_msgs || format('%s não faz parte do plano.', v_benefit.benefit_name);
    elsif not v_cov.included then
      v_codes := v_codes || 'BENEFIT_NOT_INCLUDED'::text;
      v_msgs := v_msgs || format('%s não está incluído no plano.', v_benefit.benefit_name);
    elsif v_cov.status <> 'ACTIVE' then
      v_codes := v_codes || 'BENEFIT_SUSPENDED'::text;
      v_msgs := v_msgs || format(
        '%s está %s no plano.', v_benefit.benefit_name,
        case when v_cov.status = 'SUSPENDED' then 'suspenso' else 'cancelado' end
      );
    else
      v_ends := greatest(v_cov.waiting_period_ends_at, v_member.waiting_period_ends_at);
      if v_ends is not null and v_ref < v_ends then
        v_codes := v_codes || 'WAITING_PERIOD'::text;
        v_msgs := v_msgs || format(
          'Carência de %s não cumprida na data do óbito: termina em %s.',
          v_benefit.benefit_name, to_char(v_ends, 'DD/MM/YYYY')
        );
      end if;
    end if;

    if cardinality(v_codes) = 0 then
      v_status := 'ELIGIBLE';
    elsif v_benefit.exception_authorized_at is not null and v_codes <@ v_benefit.exception_codes then
      v_status := 'EXCEPTION_AUTHORIZED';
      v_any_exception := true;
    else
      v_status := 'DENIED';
      v_any_denied := true;
      v_reasons := v_reasons || v_msgs;
    end if;

    update gestor.assistance_request_benefits rb
    set eligibility_status = v_status,
        denial_codes = v_codes,
        denial_reason = nullif(array_to_string(v_msgs, ' '), ''),
        waiting_period_ends_at = v_ends,
        coverage_id = v_cov.id,
        checked_at = timezone('utc', now())
    where rb.id = v_benefit.id;

    v_benefits := v_benefits || jsonb_build_array(jsonb_build_object(
      'benefitCode', v_benefit.benefit_code,
      'status', v_status,
      'denialCodes', to_jsonb(v_codes),
      'waitingPeriodEndsAt', v_ends
    ));
  end loop;

  v_req_eligibility := case
    when v_any_denied then 'DENIED'
    when v_any_exception then 'EXCEPTION_AUTHORIZED'
    else 'ELIGIBLE'
  end;
  v_req_status := case
    when v_req.status in ('OPEN', 'ELIGIBILITY_REVIEW', 'DENIED', 'AUTHORIZED')
      then case when v_any_denied then 'DENIED' else 'AUTHORIZED' end
    else v_req.status
  end;

  v_snapshot := jsonb_build_object(
    'referenceDate', v_ref,
    'referenceBasis', 'EVENT_DATE',
    'subscriptionStatus', v_sub.status,
    'beneficiaryStatus', v_member.status,
    'overdueInvoices', coalesce(v_overdue_count, 0),
    'overdueToleranceDays', v_tolerance,
    'overdueTolerancePendingClient', v_tolerance_pending,
    'checkedAt', timezone('utc', now()),
    'benefits', v_benefits
  );

  update gestor.assistance_requests r
  set eligibility_status = v_req_eligibility,
      status = v_req_status,
      denial_reason = case
        when v_any_denied then left((
          select string_agg(distinct m, ' ') from unnest(v_reasons) m
        ), 1000)
        else null
      end,
      eligibility_snapshot = v_snapshot,
      eligibility_checked_at = timezone('utc', now())
  where r.id = v_req.id;

  perform gestor_private.assistance_audit(
    v_req.organization_id, 'assistance_requests', v_req.id, 'ELIGIBILITY_CHECKED',
    jsonb_build_object(
      'eligibilityStatus', v_req_eligibility,
      'status', v_req_status,
      'benefits', v_benefits
    )
  );

  return v_snapshot || jsonb_build_object(
    'eligibilityStatus', v_req_eligibility,
    'status', v_req_status
  );
end;
$$;

-- ---------------------------------------------------------------------------
-- 10. Leitura para a tela
-- ---------------------------------------------------------------------------

-- input: {organizationId | tenantSlug}
create or replace function gestor.assistance_context(input jsonb)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_org uuid;
  v_can_read boolean;
begin
  if input is null or jsonb_typeof(input) <> 'object' then
    raise exception using errcode = '22023', message = 'Entrada inválida.';
  end if;
  v_org := gestor_private.assistance_organization(input);
  v_can_read := gestor_private.can_read_assistance(v_org);

  return jsonb_build_object(
    'organizationId', v_org,
    'moduleEnabled', gestor_private.assistance_module_enabled(v_org),
    'canRead', v_can_read,
    'canWrite', gestor_private.can_write_assistance(v_org),
    'canAuthorizeException', gestor_private.can_authorize_assistance_exception(v_org),
    'canConfigure', gestor_private.can_configure_assistance(v_org),
    'settings', case when v_can_read then (
      select jsonb_build_object(
        'overdueToleranceDays', st.overdue_tolerance_days,
        'pendingClient', st.pending_client
      )
      from gestor.assistance_settings st
      where st.organization_id = v_org
    ) end,
    'benefits', case when v_can_read then coalesce((
      select jsonb_agg(jsonb_build_object('code', b.code::text, 'name', b.name) order by b.name)
      from gestor.benefits b
      where b.organization_id = v_org
        and b.status = 'ACTIVE'
        and b.benefit_type = 'FUNERAL'
    ), '[]'::jsonb) else '[]'::jsonb end,
    'steps', case when v_can_read then coalesce((
      select jsonb_agg(jsonb_build_object(
        'code', t.code, 'name', t.name, 'description', t.description,
        'position', t.position, 'required', t.required, 'pendingClient', t.pending_client
      ) order by t.position)
      from gestor.assistance_step_templates t
      where t.organization_id = v_org
        and t.status = 'ACTIVE'
    ), '[]'::jsonb) else '[]'::jsonb end,
    'providers', case when v_can_read then coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', p.id, 'name', p.name, 'providerType', p.provider_type,
        'phone', p.phone, 'city', p.city
      ) order by lower(p.name))
      from gestor.assistance_providers p
      where p.organization_id = v_org
        and p.status = 'ACTIVE'
    ), '[]'::jsonb) else '[]'::jsonb end
  );
end;
$$;

-- input: {organizationId | tenantSlug, search}
-- Beneficiários de plano funeral da empresa (nome ou 4 últimos dígitos do CPF).
create or replace function gestor.query_assistance_beneficiaries(input jsonb)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_org uuid;
  v_search text := btrim(coalesce(input->>'search', ''));
  v_digits text;
begin
  if input is null or jsonb_typeof(input) <> 'object' then
    raise exception using errcode = '22023', message = 'Entrada inválida.';
  end if;
  v_org := gestor_private.assistance_organization(input);
  perform gestor_private.assistance_assert_write(v_org);

  if char_length(v_search) < 2 then
    raise exception using errcode = '22023', message = 'Digite ao menos 2 letras do nome.';
  end if;
  v_digits := regexp_replace(v_search, '[^0-9]', '', 'g');

  return coalesce((
    select jsonb_agg(row_data order by row_data->>'fullName')
    from (
      select jsonb_build_object(
        'personId', p.id,
        'fullName', p.full_name,
        'cpfLast4', p.cpf_last4,
        'subscriptionId', s.id,
        'subscriptionStatus', s.status,
        'contractNumber', c.number,
        'householdName', h.display_name,
        'role', m.role,
        'relationship', m.relationship,
        'hasOpenRequest', exists (
          select 1 from gestor.assistance_requests r
          where r.organization_id = v_org
            and r.covered_person_id = p.id
            and r.status <> 'CANCELLED'
        )
      ) as row_data
      from gestor.subscription_members m
      join gestor.subscriptions s on s.id = m.subscription_id and s.organization_id = v_org
      join gestor.people p on p.id = m.person_id and p.organization_id = v_org
      left join gestor.contracts c on c.id = s.contract_id
      left join gestor.households h on h.id = s.household_id
      where m.organization_id = v_org
        and s.product_code = 'FUNERAL'
        and (
          p.full_name ilike '%' || replace(replace(v_search, '%', ''), '_', '') || '%'
          or (char_length(v_digits) = 4 and p.cpf_last4 = v_digits)
        )
      order by p.full_name
      limit 20
    ) found
  ), '[]'::jsonb);
end;
$$;

-- input: {organizationId | tenantSlug, status?}
create or replace function gestor.query_assistance_requests(input jsonb)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_org uuid;
  v_status text := nullif(upper(btrim(coalesce(input->>'status', ''))), '');
begin
  if input is null or jsonb_typeof(input) <> 'object' then
    raise exception using errcode = '22023', message = 'Entrada inválida.';
  end if;
  v_org := gestor_private.assistance_organization(input);
  if not gestor_private.can_read_assistance(v_org) then
    raise exception using errcode = '42501',
      message = 'Você não tem permissão para ver os atendimentos de assistência.';
  end if;

  return coalesce((
    select jsonb_agg(item order by item->>'openedAt' desc)
    from (
      select jsonb_build_object(
        'id', r.id,
        'number', r.number,
        'status', r.status,
        'eligibilityStatus', r.eligibility_status,
        'personName', p.full_name,
        'eventDate', r.event_date,
        'eventCity', r.event_city,
        'openedAt', r.opened_at,
        'closedAt', r.closed_at,
        'benefits', coalesce((
          select jsonb_agg(rb.benefit_name order by rb.benefit_name)
          from gestor.assistance_request_benefits rb
          where rb.request_id = r.id
        ), '[]'::jsonb)
      ) as item
      from gestor.assistance_requests r
      left join gestor.people p on p.id = r.covered_person_id
      where r.organization_id = v_org
        and (v_status is null or r.status = v_status)
      order by r.opened_at desc
      limit 200
    ) rows_found
  ), '[]'::jsonb);
end;
$$;

-- input: {requestId}
create or replace function gestor.query_assistance_request(input jsonb)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_id uuid;
  v_req gestor.assistance_requests%rowtype;
begin
  if input is null or jsonb_typeof(input) <> 'object' then
    raise exception using errcode = '22023', message = 'Entrada inválida.';
  end if;
  v_id := gestor_private.assistance_uuid(input, 'requestId');
  select * into v_req from gestor.assistance_requests r where r.id = v_id;
  if v_req.id is null or auth.uid() is null or not gestor_private.is_active_member(v_req.organization_id) then
    raise exception using errcode = 'P0002', message = 'Atendimento não encontrado.';
  end if;
  if not gestor_private.can_read_assistance(v_req.organization_id) then
    raise exception using errcode = '42501',
      message = 'Você não tem permissão para ver os atendimentos de assistência.';
  end if;

  return jsonb_build_object(
    'id', v_req.id,
    'organizationId', v_req.organization_id,
    'number', v_req.number,
    'status', v_req.status,
    'eligibilityStatus', v_req.eligibility_status,
    'denialReason', v_req.denial_reason,
    'eligibility', v_req.eligibility_snapshot,
    'eligibilityCheckedAt', v_req.eligibility_checked_at,
    'person', (
      select jsonb_build_object('id', p.id, 'fullName', p.full_name, 'cpfLast4', p.cpf_last4)
      from gestor.people p where p.id = v_req.covered_person_id
    ),
    'subscription', (
      select jsonb_build_object(
        'id', s.id, 'status', s.status, 'contractNumber', c.number,
        'householdName', h.display_name
      )
      from gestor.subscriptions s
      left join gestor.contracts c on c.id = s.contract_id
      left join gestor.households h on h.id = s.household_id
      where s.id = v_req.subscription_id
    ),
    'caller', jsonb_build_object(
      'name', v_req.caller_name,
      'phone', v_req.caller_phone,
      'relationship', v_req.caller_relationship
    ),
    'eventDate', v_req.event_date,
    'eventLocation', v_req.event_location,
    'eventCity', v_req.event_city,
    'locationType', v_req.location_type,
    'notes', v_req.notes,
    'openedAt', v_req.opened_at,
    'openedByName', (select pr.full_name from gestor.profiles pr where pr.id = v_req.opened_by),
    'exception', case when v_req.exception_authorized_at is not null then jsonb_build_object(
      'authorizedAt', v_req.exception_authorized_at,
      'authorizedByName', (select pr.full_name from gestor.profiles pr where pr.id = v_req.exception_authorized_by),
      'justification', v_req.exception_justification
    ) end,
    'closedAt', v_req.closed_at,
    'closedByName', (select pr.full_name from gestor.profiles pr where pr.id = v_req.closed_by),
    'closureReason', v_req.closure_reason,
    'benefits', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', rb.id,
        'benefitCode', rb.benefit_code,
        'benefitName', rb.benefit_name,
        'status', rb.eligibility_status,
        'denialCodes', to_jsonb(rb.denial_codes),
        'denialReason', rb.denial_reason,
        'waitingPeriodEndsAt', rb.waiting_period_ends_at,
        'checkedAt', rb.checked_at,
        'exceptionAuthorizedAt', rb.exception_authorized_at,
        'exceptionAuthorizedByName', (select pr.full_name from gestor.profiles pr where pr.id = rb.exception_authorized_by),
        'exceptionJustification', rb.exception_justification
      ) order by rb.benefit_name)
      from gestor.assistance_request_benefits rb
      where rb.request_id = v_req.id
    ), '[]'::jsonb),
    'steps', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', st.id,
        'code', st.template_code,
        'name', st.name,
        'position', st.position,
        'required', st.required,
        'status', st.status,
        'providerId', st.provider_id,
        'providerName', pv.name,
        'scheduledAt', st.scheduled_at,
        'notes', st.notes,
        'completedAt', st.completed_at
      ) order by st.position)
      from gestor.assistance_request_steps st
      left join gestor.assistance_providers pv on pv.id = st.provider_id
      where st.request_id = v_req.id
    ), '[]'::jsonb),
    'documents', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', d.id,
        'documentType', d.document_type,
        'objectPath', d.object_path,
        'fileName', d.file_name,
        'mimeType', d.mime_type,
        'byteSize', d.byte_size,
        'notes', d.notes,
        'uploadedAt', d.uploaded_at,
        'uploadedByName', (select pr.full_name from gestor.profiles pr where pr.id = d.uploaded_by)
      ) order by d.uploaded_at)
      from gestor.assistance_request_documents d
      where d.request_id = v_req.id
    ), '[]'::jsonb)
  );
end;
$$;

-- ---------------------------------------------------------------------------
-- 11. Comandos
-- ---------------------------------------------------------------------------

-- input: {organizationId | tenantSlug, personId, subscriptionId?,
--         callerName, callerPhone?, callerRelationship?,
--         eventDate (data e hora do óbito), eventLocation, eventCity?, locationType?,
--         benefitCodes[], notes?, idempotencyKey?}
-- Abre o atendimento e já confere o direito.
create or replace function gestor.command_open_assistance_request(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_org uuid;
  v_person uuid;
  v_subscription uuid;
  v_key text := nullif(btrim(coalesce(input->>'idempotencyKey', '')), '');
  v_existing gestor.assistance_requests%rowtype;
  v_caller_name text;
  v_caller_phone text := nullif(regexp_replace(coalesce(input->>'callerPhone', ''), '[^0-9]', '', 'g'), '');
  v_caller_relationship text;
  v_event_date timestamptz;
  v_location text;
  v_city text;
  v_location_type text := nullif(upper(btrim(coalesce(input->>'locationType', ''))), '');
  v_notes text;
  v_codes text[];
  v_found integer;
  v_matches integer;
  v_found_subscription uuid;
  v_request_id uuid := gen_random_uuid();
  v_number text;
  v_eval jsonb;
begin
  if input is null or jsonb_typeof(input) <> 'object' then
    raise exception using errcode = '22023', message = 'Entrada inválida.';
  end if;
  perform gestor_private.assistance_reject_cause_keys(input);
  v_org := gestor_private.assistance_organization(input);
  perform gestor_private.assistance_assert_write(v_org);

  if v_key is not null then
    if char_length(v_key) not between 8 and 200 then
      raise exception using errcode = '22023', message = 'Chave de idempotência inválida.';
    end if;
    select * into v_existing
    from gestor.assistance_requests r
    where r.organization_id = v_org and r.idempotency_key = v_key;
    if v_existing.id is not null then
      if v_existing.covered_person_id is distinct from gestor_private.assistance_uuid(input, 'personId') then
        raise exception using errcode = '22023', message = 'Chave de idempotência já usada em outro atendimento.';
      end if;
      return jsonb_build_object(
        'id', v_existing.id, 'number', v_existing.number, 'status', v_existing.status,
        'eligibilityStatus', v_existing.eligibility_status, 'duplicate', true
      );
    end if;
  end if;

  v_person := gestor_private.assistance_uuid(input, 'personId');
  v_subscription := gestor_private.assistance_uuid(input, 'subscriptionId');
  if v_person is null then
    raise exception using errcode = '22023', message = 'Informe o falecido.';
  end if;

  -- Falecido: beneficiário de uma assinatura de plano funeral desta empresa.
  select count(*)::integer, min(s.id::text)::uuid
  into v_matches, v_found_subscription
  from gestor.subscription_members m
  join gestor.subscriptions s on s.id = m.subscription_id
  join gestor.people p on p.id = m.person_id
  where m.organization_id = v_org
    and s.organization_id = v_org
    and p.organization_id = v_org
    and m.person_id = v_person
    and s.product_code = 'FUNERAL'
    and (v_subscription is null or s.id = v_subscription);

  if v_matches = 0 then
    raise exception using errcode = '22023',
      message = 'A pessoa não é beneficiária de um plano funeral desta empresa.';
  end if;
  if v_matches > 1 then
    raise exception using errcode = '22023',
      message = 'A pessoa está em mais de um plano funeral. Escolha o plano do atendimento.';
  end if;
  v_subscription := v_found_subscription;

  if exists (
    select 1 from gestor.assistance_requests r
    where r.organization_id = v_org
      and r.covered_person_id = v_person
      and r.status <> 'CANCELLED'
  ) then
    raise exception using errcode = '23505',
      message = 'Já existe um atendimento para esta pessoa.';
  end if;

  v_caller_name := gestor_private.assistance_clean_text(input->>'callerName', 'Nome de quem chamou', 120);
  if v_caller_name is null or char_length(v_caller_name) < 3 then
    raise exception using errcode = '22023', message = 'Informe o nome de quem chamou.';
  end if;
  if v_caller_phone is not null and v_caller_phone !~ '^[0-9]{10,13}$' then
    raise exception using errcode = '22023', message = 'Telefone de quem chamou inválido (use DDD e número).';
  end if;
  v_caller_relationship := gestor_private.assistance_clean_text(input->>'callerRelationship', 'Parentesco de quem chamou', 60);

  begin
    v_event_date := nullif(btrim(coalesce(input->>'eventDate', '')), '')::timestamptz;
  exception when others then
    raise exception using errcode = '22023', message = 'Data e hora do óbito inválidas.';
  end;
  if v_event_date is null then
    raise exception using errcode = '22023', message = 'Informe a data e a hora do óbito.';
  end if;
  if v_event_date > timezone('utc', now()) + interval '5 minutes' then
    raise exception using errcode = '22023', message = 'A data do óbito não pode estar no futuro.';
  end if;

  v_location := gestor_private.assistance_clean_text(input->>'eventLocation', 'Local', 200);
  if v_location is null then
    raise exception using errcode = '22023', message = 'Informe o local onde a pessoa está.';
  end if;
  v_city := gestor_private.assistance_clean_text(input->>'eventCity', 'Cidade', 100);
  if v_location_type is not null
     and v_location_type not in ('HOSPITAL', 'RESIDENCIA', 'VIA_PUBLICA', 'IML', 'OUTRO') then
    raise exception using errcode = '22023', message = 'Tipo de local inválido.';
  end if;
  v_notes := gestor_private.assistance_clean_text(input->>'notes', 'Observações', 1000);

  if jsonb_typeof(input->'benefitCodes') is distinct from 'array'
     or jsonb_array_length(input->'benefitCodes') = 0 then
    raise exception using errcode = '22023', message = 'Escolha ao menos um benefício.';
  end if;
  select array_agg(distinct upper(btrim(x))) into v_codes
  from jsonb_array_elements_text(input->'benefitCodes') x
  where btrim(x) <> '';
  if v_codes is null or cardinality(v_codes) > 20 then
    raise exception using errcode = '22023', message = 'Lista de benefícios inválida.';
  end if;
  select count(*)::integer into v_found
  from gestor.benefits b
  where b.organization_id = v_org
    and b.status = 'ACTIVE'
    and b.benefit_type = 'FUNERAL'
    and upper(b.code::text) = any(v_codes);
  if v_found <> cardinality(v_codes) then
    raise exception using errcode = '22023', message = 'Benefício não encontrado nesta empresa.';
  end if;

  v_number := gestor_private.next_number(v_org, 'ATENDIMENTO');

  insert into gestor.assistance_requests (
    id, organization_id, subscription_id, covered_person_id, requested_benefit_id,
    number, status, eligibility_status, event_date, event_location, event_city,
    location_type, caller_name, caller_phone, caller_relationship, notes,
    opened_by, idempotency_key
  ) values (
    v_request_id, v_org, v_subscription, v_person,
    (select b.id from gestor.benefits b
     where b.organization_id = v_org and upper(b.code::text) = v_codes[1]),
    v_number, 'OPEN', 'PENDING', v_event_date, v_location, v_city,
    v_location_type, v_caller_name, v_caller_phone, v_caller_relationship, v_notes,
    auth.uid(), v_key
  );

  insert into gestor.assistance_request_benefits (
    organization_id, request_id, benefit_id, benefit_code, benefit_name
  )
  select v_org, v_request_id, b.id, upper(b.code::text), b.name
  from gestor.benefits b
  where b.organization_id = v_org
    and upper(b.code::text) = any(v_codes);

  insert into gestor.assistance_request_steps (
    organization_id, request_id, template_code, name, position, required
  )
  select v_org, v_request_id, t.code, t.name, t.position, t.required
  from gestor.assistance_step_templates t
  where t.organization_id = v_org
    and t.status = 'ACTIVE';

  perform gestor_private.assistance_audit(
    v_org, 'assistance_requests', v_request_id, 'OPENED',
    jsonb_build_object('number', v_number, 'benefitCodes', to_jsonb(v_codes))
  );

  v_eval := gestor_private.assistance_evaluate(v_request_id);

  return jsonb_build_object(
    'id', v_request_id,
    'number', v_number,
    'status', v_eval->>'status',
    'eligibilityStatus', v_eval->>'eligibilityStatus',
    'eligibility', v_eval,
    'duplicate', false
  );
end;
$$;

-- input: {requestId}
create or replace function gestor.command_check_assistance_eligibility(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_req gestor.assistance_requests%rowtype;
begin
  if input is null or jsonb_typeof(input) <> 'object' then
    raise exception using errcode = '22023', message = 'Entrada inválida.';
  end if;
  v_req := gestor_private.assistance_lock_request(input);
  if v_req.status not in ('OPEN', 'ELIGIBILITY_REVIEW', 'DENIED', 'AUTHORIZED') then
    raise exception using errcode = '22023',
      message = 'O atendimento já está em andamento ou encerrado; a conferência não muda mais.';
  end if;
  return gestor_private.assistance_evaluate(v_req.id) || jsonb_build_object('id', v_req.id);
end;
$$;

-- input: {requestId, justification, benefitCodes?}
-- Autoriza a exceção para os benefícios negados (todos, se não informar).
create or replace function gestor.command_authorize_assistance_exception(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_req gestor.assistance_requests%rowtype;
  v_justification text;
  v_codes text[];
  v_updated integer;
  v_eval jsonb;
begin
  if input is null or jsonb_typeof(input) <> 'object' then
    raise exception using errcode = '22023', message = 'Entrada inválida.';
  end if;
  perform gestor_private.assistance_reject_cause_keys(input);
  v_req := gestor_private.assistance_lock_request(input);

  if not gestor_private.can_authorize_assistance_exception(v_req.organization_id) then
    raise exception using errcode = '42501',
      message = 'Você não tem permissão para autorizar exceção na assistência funeral.';
  end if;
  if v_req.status <> 'DENIED' then
    raise exception using errcode = '22023',
      message = 'Só cabe exceção em atendimento com direito negado.';
  end if;

  v_justification := gestor_private.assistance_clean_text(input->>'justification', 'Justificativa', 500);
  if v_justification is null or char_length(v_justification) < 10 then
    raise exception using errcode = '22023',
      message = 'Escreva a justificativa da exceção (ao menos 10 caracteres).';
  end if;

  if jsonb_typeof(input->'benefitCodes') = 'array' and jsonb_array_length(input->'benefitCodes') > 0 then
    select array_agg(distinct upper(btrim(x))) into v_codes
    from jsonb_array_elements_text(input->'benefitCodes') x;
  end if;

  update gestor.assistance_request_benefits rb
  set exception_codes = rb.denial_codes,
      exception_authorized_by = auth.uid(),
      exception_authorized_at = timezone('utc', now()),
      exception_justification = v_justification
  where rb.request_id = v_req.id
    and rb.eligibility_status = 'DENIED'
    and (v_codes is null or rb.benefit_code = any(v_codes));
  get diagnostics v_updated = row_count;

  if v_updated = 0 then
    raise exception using errcode = '22023', message = 'Nenhum benefício negado para autorizar.';
  end if;

  update gestor.assistance_requests r
  set exception_authorized_by = auth.uid(),
      exception_authorized_at = timezone('utc', now()),
      exception_justification = v_justification
  where r.id = v_req.id;

  perform gestor_private.assistance_audit(
    v_req.organization_id, 'assistance_requests', v_req.id, 'EXCEPTION_AUTHORIZED',
    jsonb_build_object(
      'benefits', (
        select jsonb_agg(jsonb_build_object('benefitCode', rb.benefit_code, 'denialCodes', to_jsonb(rb.exception_codes)))
        from gestor.assistance_request_benefits rb
        where rb.request_id = v_req.id and rb.exception_authorized_at is not null
      )
    )
  );

  v_eval := gestor_private.assistance_evaluate(v_req.id);
  return v_eval || jsonb_build_object('id', v_req.id, 'exceptionBenefits', v_updated);
end;
$$;

-- input: {organizationId | tenantSlug, name, providerType?, phone?, city?}
create or replace function gestor.command_register_assistance_provider(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_org uuid;
  v_name text;
  v_type text := coalesce(nullif(upper(btrim(coalesce(input->>'providerType', ''))), ''), 'OUTRO');
  v_phone text := nullif(regexp_replace(coalesce(input->>'phone', ''), '[^0-9]', '', 'g'), '');
  v_city text;
  v_existing gestor.assistance_providers%rowtype;
  v_id uuid;
begin
  if input is null or jsonb_typeof(input) <> 'object' then
    raise exception using errcode = '22023', message = 'Entrada inválida.';
  end if;
  v_org := gestor_private.assistance_organization(input);
  perform gestor_private.assistance_assert_write(v_org);

  v_name := regexp_replace(coalesce(gestor_private.assistance_clean_text(input->>'name', 'Nome do prestador', 120), ''), '\s+', ' ', 'g');
  if char_length(v_name) < 2 then
    raise exception using errcode = '22023', message = 'Informe o nome do prestador.';
  end if;
  if v_type not in ('FUNERARIA', 'TRANSLADO', 'CREMATORIO', 'CEMITERIO', 'CARTORIO', 'OUTRO') then
    raise exception using errcode = '22023', message = 'Tipo de prestador inválido.';
  end if;
  if v_phone is not null and v_phone !~ '^[0-9]{10,13}$' then
    raise exception using errcode = '22023', message = 'Telefone do prestador inválido (use DDD e número).';
  end if;
  v_city := gestor_private.assistance_clean_text(input->>'city', 'Cidade', 100);

  select * into v_existing
  from gestor.assistance_providers p
  where p.organization_id = v_org and lower(p.name) = lower(v_name);
  if v_existing.id is not null then
    return jsonb_build_object(
      'id', v_existing.id, 'name', v_existing.name,
      'providerType', v_existing.provider_type, 'duplicate', true
    );
  end if;

  insert into gestor.assistance_providers (organization_id, name, provider_type, phone, city, created_by)
  values (v_org, v_name, v_type, v_phone, v_city, auth.uid())
  returning id into v_id;

  perform gestor_private.assistance_audit(
    v_org, 'assistance_providers', v_id, 'PROVIDER_REGISTERED',
    jsonb_build_object('providerType', v_type)
  );

  return jsonb_build_object('id', v_id, 'name', v_name, 'providerType', v_type, 'duplicate', false);
end;
$$;

-- input: {requestId, stepId, status, providerId?, scheduledAt?, notes?}
create or replace function gestor.command_update_assistance_step(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_req gestor.assistance_requests%rowtype;
  v_step gestor.assistance_request_steps%rowtype;
  v_step_id uuid;
  v_status text := nullif(upper(btrim(coalesce(input->>'status', ''))), '');
  v_provider uuid;
  v_scheduled timestamptz;
  v_notes text;
begin
  if input is null or jsonb_typeof(input) <> 'object' then
    raise exception using errcode = '22023', message = 'Entrada inválida.';
  end if;
  perform gestor_private.assistance_reject_cause_keys(input);
  v_req := gestor_private.assistance_lock_request(input);

  if v_req.status not in ('AUTHORIZED', 'IN_PROGRESS') then
    raise exception using errcode = '22023', message = case
      when v_req.status in ('COMPLETED', 'CANCELLED') then 'O atendimento já foi encerrado.'
      else 'As etapas só andam depois do direito confirmado ou da exceção autorizada.'
    end;
  end if;

  v_step_id := gestor_private.assistance_uuid(input, 'stepId');
  select * into v_step
  from gestor.assistance_request_steps st
  where st.id = v_step_id and st.request_id = v_req.id
  for update;
  if v_step.id is null then
    raise exception using errcode = 'P0002', message = 'Etapa não encontrada neste atendimento.';
  end if;

  v_status := coalesce(v_status, v_step.status);
  if v_status not in ('PENDING', 'IN_PROGRESS', 'DONE', 'SKIPPED') then
    raise exception using errcode = '22023', message = 'Situação da etapa inválida.';
  end if;

  v_provider := gestor_private.assistance_uuid(input, 'providerId');
  if v_provider is not null and not exists (
    select 1 from gestor.assistance_providers p
    where p.id = v_provider and p.organization_id = v_req.organization_id and p.status = 'ACTIVE'
  ) then
    raise exception using errcode = '22023', message = 'Prestador não encontrado nesta empresa.';
  end if;

  begin
    v_scheduled := nullif(btrim(coalesce(input->>'scheduledAt', '')), '')::timestamptz;
  exception when others then
    raise exception using errcode = '22023', message = 'Data agendada inválida.';
  end;

  v_notes := gestor_private.assistance_clean_text(input->>'notes', 'Observação da etapa', 500);
  if v_status = 'SKIPPED' and v_step.required and coalesce(v_notes, v_step.notes) is null then
    raise exception using errcode = '22023',
      message = 'Explique na observação por que a etapa obrigatória foi pulada.';
  end if;

  update gestor.assistance_request_steps st
  set status = v_status,
      provider_id = case when input ? 'providerId' then v_provider else st.provider_id end,
      scheduled_at = case when input ? 'scheduledAt' then v_scheduled else st.scheduled_at end,
      notes = case when input ? 'notes' then v_notes else st.notes end,
      started_at = case when v_status <> 'PENDING' then coalesce(st.started_at, timezone('utc', now())) else st.started_at end,
      completed_at = case when v_status in ('DONE', 'SKIPPED') then timezone('utc', now()) else null end,
      updated_by = auth.uid()
  where st.id = v_step.id;

  if v_req.status = 'AUTHORIZED' then
    update gestor.assistance_requests r set status = 'IN_PROGRESS' where r.id = v_req.id;
  end if;

  perform gestor_private.assistance_audit(
    v_req.organization_id, 'assistance_request_steps', v_step.id, 'STEP_UPDATED',
    jsonb_build_object(
      'requestId', v_req.id,
      'stepCode', v_step.template_code,
      'from', v_step.status,
      'to', v_status,
      'providerId', case when input ? 'providerId' then v_provider else v_step.provider_id end
    )
  );

  return jsonb_build_object(
    'id', v_step.id,
    'requestId', v_req.id,
    'status', v_status,
    'requestStatus', case when v_req.status = 'AUTHORIZED' then 'IN_PROGRESS' else v_req.status end
  );
end;
$$;

-- Caminho <organization_id>/<request_id>/<arquivo>.(pdf|jpg|jpeg|png).
create or replace function gestor_private.assistance_document_path_owner(object_name text)
returns table (organization_id uuid, request_id uuid)
language sql
immutable
set search_path = pg_catalog
as $$
  select
    split_part(object_name, '/', 1)::uuid,
    split_part(object_name, '/', 2)::uuid
  where coalesce(
    object_name ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[A-Za-z0-9][A-Za-z0-9._-]{0,120}\.(pdf|jpe?g|png)$'
      and object_name !~ '\.\.',
    false
  );
$$;

create or replace function gestor_private.can_access_assistance_document_object(object_name text, access_mode text)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_org uuid;
  v_request uuid;
begin
  select o.organization_id, o.request_id into v_org, v_request
  from gestor_private.assistance_document_path_owner(object_name) o;
  if v_org is null or v_request is null then return false; end if;
  if not gestor_private.assistance_module_enabled(v_org) then return false; end if;

  if access_mode = 'write' then
    if not gestor_private.can_write_assistance(v_org) then return false; end if;
    return exists (
      select 1 from gestor.assistance_requests r
      where r.id = v_request and r.organization_id = v_org
        and r.status not in ('COMPLETED', 'CANCELLED')
    );
  elsif access_mode = 'read' then
    if not gestor_private.can_read_assistance(v_org) then return false; end if;
    return exists (
      select 1 from gestor.assistance_requests r
      where r.id = v_request and r.organization_id = v_org
    );
  end if;
  return false;
end;
$$;

-- input: {requestId, objectPath, documentType, fileName?, notes?}
-- O arquivo precisa estar no bucket antes (a tela envia pela política de INSERT).
create or replace function gestor.command_attach_assistance_document(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_req gestor.assistance_requests%rowtype;
  v_path text := nullif(btrim(coalesce(input->>'objectPath', '')), '');
  v_type text := nullif(upper(btrim(coalesce(input->>'documentType', ''))), '');
  v_file_name text;
  v_notes text;
  v_owner_org uuid;
  v_owner_request uuid;
  v_size bigint;
  v_mime text;
  v_existing gestor.assistance_request_documents%rowtype;
  v_id uuid;
begin
  if input is null or jsonb_typeof(input) <> 'object' then
    raise exception using errcode = '22023', message = 'Entrada inválida.';
  end if;
  perform gestor_private.assistance_reject_cause_keys(input);
  v_req := gestor_private.assistance_lock_request(input);

  if v_req.status in ('COMPLETED', 'CANCELLED') then
    raise exception using errcode = '22023', message = 'O atendimento já foi encerrado.';
  end if;
  if v_type is null or v_type not in (
    'CERTIDAO_OBITO', 'DOCUMENTO_FALECIDO', 'DOCUMENTO_RESPONSAVEL',
    'AUTORIZACAO', 'NOTA_PRESTADOR', 'OUTRO'
  ) then
    raise exception using errcode = '22023', message = 'Tipo de documento inválido.';
  end if;

  select o.organization_id, o.request_id into v_owner_org, v_owner_request
  from gestor_private.assistance_document_path_owner(v_path) o;
  if v_owner_org is distinct from v_req.organization_id or v_owner_request is distinct from v_req.id then
    raise exception using errcode = '22023', message = 'Caminho do arquivo inválido para este atendimento.';
  end if;

  select * into v_existing
  from gestor.assistance_request_documents d
  where d.bucket = 'gestor-assistance-documents' and d.object_path = v_path;
  if v_existing.id is not null then
    return jsonb_build_object('id', v_existing.id, 'objectPath', v_path, 'duplicate', true);
  end if;

  select nullif(o.metadata->>'size', '')::bigint, lower(nullif(o.metadata->>'mimetype', ''))
  into v_size, v_mime
  from storage.objects o
  where o.bucket_id = 'gestor-assistance-documents' and o.name = v_path;
  if not found then
    raise exception using errcode = 'P0002',
      message = 'Arquivo não encontrado no armazenamento; envie o arquivo antes de registrar.';
  end if;
  if v_mime is null then
    v_mime := case
      when v_path ~* '\.pdf$' then 'application/pdf'
      when v_path ~* '\.png$' then 'image/png'
      else 'image/jpeg'
    end;
  end if;
  if v_mime not in ('application/pdf', 'image/jpeg', 'image/png') then
    raise exception using errcode = '22023', message = 'Envie PDF, JPG ou PNG.';
  end if;
  if v_size is null or v_size <= 0 or v_size > 10485760 then
    raise exception using errcode = '22023', message = 'Tamanho do arquivo inválido (máximo 10 MB).';
  end if;

  v_file_name := left(coalesce(
    gestor_private.assistance_clean_text(input->>'fileName', 'Nome do arquivo', 200),
    split_part(v_path, '/', 3)
  ), 200);
  v_notes := gestor_private.assistance_clean_text(input->>'notes', 'Observação do documento', 300);

  insert into gestor.assistance_request_documents (
    organization_id, request_id, document_type, object_path, file_name,
    mime_type, byte_size, notes, uploaded_by
  ) values (
    v_req.organization_id, v_req.id, v_type, v_path, v_file_name,
    v_mime, v_size, v_notes, auth.uid()
  ) returning id into v_id;

  perform gestor_private.assistance_audit(
    v_req.organization_id, 'assistance_request_documents', v_id, 'DOCUMENT_ATTACHED',
    jsonb_build_object('requestId', v_req.id, 'documentType', v_type, 'byteSize', v_size)
  );

  return jsonb_build_object('id', v_id, 'objectPath', v_path, 'documentType', v_type, 'duplicate', false);
end;
$$;

-- input: {requestId, outcome: COMPLETED | CANCELLED, reason?}
create or replace function gestor.command_close_assistance_request(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_req gestor.assistance_requests%rowtype;
  v_outcome text := nullif(upper(btrim(coalesce(input->>'outcome', ''))), '');
  v_reason text;
  v_pending integer;
begin
  if input is null or jsonb_typeof(input) <> 'object' then
    raise exception using errcode = '22023', message = 'Entrada inválida.';
  end if;
  perform gestor_private.assistance_reject_cause_keys(input);
  v_req := gestor_private.assistance_lock_request(input);

  if v_req.status in ('COMPLETED', 'CANCELLED') then
    raise exception using errcode = '22023', message = 'O atendimento já foi encerrado.';
  end if;
  if v_outcome is null or v_outcome not in ('COMPLETED', 'CANCELLED') then
    raise exception using errcode = '22023', message = 'Escolha como encerrar: concluído ou cancelado.';
  end if;
  v_reason := gestor_private.assistance_clean_text(input->>'reason', 'Motivo do encerramento', 500);

  if v_outcome = 'CANCELLED' then
    if v_reason is null or char_length(v_reason) < 5 then
      raise exception using errcode = '22023', message = 'Informe o motivo do cancelamento.';
    end if;
  else
    if v_req.status not in ('AUTHORIZED', 'IN_PROGRESS') then
      raise exception using errcode = '22023',
        message = 'Só conclui o atendimento com o direito confirmado ou a exceção autorizada.';
    end if;
    select count(*)::integer into v_pending
    from gestor.assistance_request_steps st
    where st.request_id = v_req.id
      and st.required
      and st.status not in ('DONE', 'SKIPPED');
    if v_pending > 0 then
      raise exception using errcode = '22023',
        message = format('Faltam %s etapa(s) obrigatória(s) para concluir o atendimento.', v_pending);
    end if;
  end if;

  update gestor.assistance_requests r
  set status = v_outcome,
      closed_at = timezone('utc', now()),
      closed_by = auth.uid(),
      closure_reason = v_reason
  where r.id = v_req.id;

  perform gestor_private.assistance_audit(
    v_req.organization_id, 'assistance_requests', v_req.id, 'CLOSED',
    jsonb_build_object('from', v_req.status, 'to', v_outcome)
  );

  return jsonb_build_object('id', v_req.id, 'status', v_outcome);
end;
$$;

-- input: {organizationId | tenantSlug, steps: [{code, name, description?, required?, active?}]}
-- Define a ordem e as etapas do modelo. Etapa que sai da lista fica inativa
-- (nada é apagado). Só administrador. Marca as etapas como vindas do cliente
-- quando clientConfirmed = true.
create or replace function gestor.command_configure_assistance_steps(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_org uuid;
  v_step jsonb;
  v_position integer := 0;
  v_code text;
  v_name text;
  v_codes text[] := '{}';
  v_pending boolean := not coalesce((input->>'clientConfirmed')::boolean, false);
begin
  if input is null or jsonb_typeof(input) <> 'object' then
    raise exception using errcode = '22023', message = 'Entrada inválida.';
  end if;
  v_org := gestor_private.assistance_organization(input);
  if not gestor_private.can_configure_assistance(v_org) then
    raise exception using errcode = '42501',
      message = 'Só o administrador configura as etapas da assistência funeral.';
  end if;
  if jsonb_typeof(input->'steps') is distinct from 'array'
     or jsonb_array_length(input->'steps') not between 1 and 30 then
    raise exception using errcode = '22023', message = 'Informe de 1 a 30 etapas.';
  end if;

  for v_step in select value from jsonb_array_elements(input->'steps')
  loop
    v_position := v_position + 1;
    v_code := upper(btrim(coalesce(v_step->>'code', '')));
    v_name := gestor_private.assistance_clean_text(v_step->>'name', 'Nome da etapa', 120);
    if v_code !~ '^[A-Z][A-Z0-9_]{1,39}$' then
      raise exception using errcode = '22023', message = format('Código de etapa inválido na posição %s.', v_position);
    end if;
    if v_name is null or char_length(v_name) < 2 then
      raise exception using errcode = '22023', message = format('Nome da etapa inválido na posição %s.', v_position);
    end if;
    if v_code = any(v_codes) then
      raise exception using errcode = '22023', message = format('Etapa repetida: %s.', v_code);
    end if;
    v_codes := v_codes || v_code;

    insert into gestor.assistance_step_templates (
      organization_id, code, name, description, position, required, status, pending_client
    ) values (
      v_org, v_code, v_name,
      gestor_private.assistance_clean_text(v_step->>'description', 'Descrição da etapa', 300),
      v_position,
      coalesce((v_step->>'required')::boolean, true),
      case when coalesce((v_step->>'active')::boolean, true) then 'ACTIVE' else 'INACTIVE' end,
      v_pending
    )
    on conflict (organization_id, code) do update
    set name = excluded.name,
        description = excluded.description,
        position = excluded.position,
        required = excluded.required,
        status = excluded.status,
        pending_client = excluded.pending_client;
  end loop;

  update gestor.assistance_step_templates t
  set status = 'INACTIVE'
  where t.organization_id = v_org
    and not (t.code = any(v_codes));

  perform gestor_private.assistance_audit(
    v_org, 'assistance_step_templates', v_org, 'STEPS_CONFIGURED',
    jsonb_build_object('codes', to_jsonb(v_codes), 'pendingClient', v_pending)
  );

  return jsonb_build_object('organizationId', v_org, 'steps', to_jsonb(v_codes), 'pendingClient', v_pending);
end;
$$;

-- input: {organizationId | tenantSlug, overdueToleranceDays (null = pendente), clientConfirmed?}
create or replace function gestor.command_update_assistance_settings(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_org uuid;
  v_days integer;
  v_pending boolean := not coalesce((input->>'clientConfirmed')::boolean, false);
begin
  if input is null or jsonb_typeof(input) <> 'object' then
    raise exception using errcode = '22023', message = 'Entrada inválida.';
  end if;
  v_org := gestor_private.assistance_organization(input);
  if not gestor_private.can_configure_assistance(v_org) then
    raise exception using errcode = '42501',
      message = 'Só o administrador altera a configuração da assistência funeral.';
  end if;
  begin
    v_days := nullif(btrim(coalesce(input->>'overdueToleranceDays', '')), '')::integer;
  exception when others then
    raise exception using errcode = '22023', message = 'Tolerância de atraso inválida.';
  end;
  if v_days is not null and v_days not between 0 and 365 then
    raise exception using errcode = '22023', message = 'Tolerância de atraso deve ser de 0 a 365 dias.';
  end if;

  insert into gestor.assistance_settings (organization_id, overdue_tolerance_days, pending_client, updated_by, updated_at)
  values (v_org, v_days, v_pending or v_days is null, auth.uid(), timezone('utc', now()))
  on conflict (organization_id) do update
  set overdue_tolerance_days = excluded.overdue_tolerance_days,
      pending_client = excluded.pending_client,
      updated_by = excluded.updated_by,
      updated_at = excluded.updated_at;

  perform gestor_private.assistance_audit(
    v_org, 'assistance_settings', v_org, 'SETTINGS_UPDATED',
    jsonb_build_object('overdueToleranceDays', v_days, 'pendingClient', v_pending or v_days is null)
  );

  return jsonb_build_object(
    'organizationId', v_org,
    'overdueToleranceDays', v_days,
    'pendingClient', v_pending or v_days is null
  );
end;
$$;

-- ---------------------------------------------------------------------------
-- 12. Storage: bucket privado assistance-documents
-- ---------------------------------------------------------------------------

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values (
  'gestor-assistance-documents',
  'gestor-assistance-documents',
  false,
  10485760,
  array['application/pdf', 'image/jpeg', 'image/png']
)
on conflict (id) do update
set public = false,
    file_size_limit = excluded.file_size_limit,
    allowed_mime_types = excluded.allowed_mime_types;

drop policy if exists assistance_documents_object_read on storage.objects;
create policy assistance_documents_object_read
on storage.objects for select to authenticated
using (
  bucket_id = 'gestor-assistance-documents'
  and gestor_private.can_access_assistance_document_object(name, 'read')
);

drop policy if exists assistance_documents_object_insert on storage.objects;
create policy assistance_documents_object_insert
on storage.objects for insert to authenticated
with check (
  bucket_id = 'gestor-assistance-documents'
  and gestor_private.can_access_assistance_document_object(name, 'write')
);

-- Sem UPDATE/DELETE: documento enviado não é sobrescrito nem apagado.

-- ---------------------------------------------------------------------------
-- 13. Privilégios das funções
-- ---------------------------------------------------------------------------

revoke all on function gestor_private.assistance_module_enabled(uuid) from public, anon;
revoke all on function gestor_private.can_read_assistance(uuid) from public, anon;
revoke all on function gestor_private.can_write_assistance(uuid) from public, anon;
revoke all on function gestor_private.can_authorize_assistance_exception(uuid) from public, anon;
revoke all on function gestor_private.can_configure_assistance(uuid) from public, anon;
revoke all on function gestor_private.can_access_assistance_document_object(text, text) from public, anon;
revoke all on function gestor_private.assistance_document_path_owner(text) from public, anon;
revoke all on function gestor_private.assistance_mentions_cause_of_death(text) from public, anon;
grant execute on function gestor_private.assistance_module_enabled(uuid) to authenticated, service_role;
grant execute on function gestor_private.can_read_assistance(uuid) to authenticated, service_role;
grant execute on function gestor_private.can_write_assistance(uuid) to authenticated, service_role;
grant execute on function gestor_private.can_authorize_assistance_exception(uuid) to authenticated, service_role;
grant execute on function gestor_private.can_configure_assistance(uuid) to authenticated, service_role;
grant execute on function gestor_private.can_access_assistance_document_object(text, text) to authenticated, service_role;
grant execute on function gestor_private.assistance_document_path_owner(text) to authenticated, service_role;
grant execute on function gestor_private.assistance_mentions_cause_of_death(text) to authenticated, service_role;

revoke all on function gestor_private.assistance_clean_text(text, text, integer) from public, anon, authenticated;
revoke all on function gestor_private.assistance_reject_cause_keys(jsonb) from public, anon, authenticated;
revoke all on function gestor_private.audit_assistance_row_change() from public, anon, authenticated;
revoke all on function gestor_private.assistance_audit(uuid, text, uuid, text, jsonb) from public, anon, authenticated;
revoke all on function gestor_private.apply_assistance_defaults(uuid) from public, anon, authenticated;
revoke all on function gestor_private.assistance_on_module_entitlement() from public, anon, authenticated;
revoke all on function gestor_private.assistance_uuid(jsonb, text) from public, anon, authenticated;
revoke all on function gestor_private.assistance_organization(jsonb) from public, anon, authenticated;
revoke all on function gestor_private.assistance_assert_write(uuid) from public, anon, authenticated;
revoke all on function gestor_private.assistance_lock_request(jsonb) from public, anon, authenticated;
revoke all on function gestor_private.assistance_local_date(uuid, timestamptz) from public, anon, authenticated;
revoke all on function gestor_private.assistance_status_label(text) from public, anon, authenticated;
revoke all on function gestor_private.assistance_evaluate(uuid) from public, anon, authenticated;
grant execute on function gestor_private.apply_assistance_defaults(uuid) to service_role;

-- A tela chama com o login de quem opera; o banco confere empresa e permissão.
revoke all on function gestor.assistance_context(jsonb) from public, anon;
revoke all on function gestor.query_assistance_beneficiaries(jsonb) from public, anon;
revoke all on function gestor.query_assistance_requests(jsonb) from public, anon;
revoke all on function gestor.query_assistance_request(jsonb) from public, anon;
revoke all on function gestor.command_open_assistance_request(jsonb) from public, anon;
revoke all on function gestor.command_check_assistance_eligibility(jsonb) from public, anon;
revoke all on function gestor.command_authorize_assistance_exception(jsonb) from public, anon;
revoke all on function gestor.command_register_assistance_provider(jsonb) from public, anon;
revoke all on function gestor.command_update_assistance_step(jsonb) from public, anon;
revoke all on function gestor.command_attach_assistance_document(jsonb) from public, anon;
revoke all on function gestor.command_close_assistance_request(jsonb) from public, anon;
revoke all on function gestor.command_configure_assistance_steps(jsonb) from public, anon;
revoke all on function gestor.command_update_assistance_settings(jsonb) from public, anon;
grant execute on function gestor.assistance_context(jsonb) to authenticated;
grant execute on function gestor.query_assistance_beneficiaries(jsonb) to authenticated;
grant execute on function gestor.query_assistance_requests(jsonb) to authenticated;
grant execute on function gestor.query_assistance_request(jsonb) to authenticated;
grant execute on function gestor.command_open_assistance_request(jsonb) to authenticated;
grant execute on function gestor.command_check_assistance_eligibility(jsonb) to authenticated;
grant execute on function gestor.command_authorize_assistance_exception(jsonb) to authenticated;
grant execute on function gestor.command_register_assistance_provider(jsonb) to authenticated;
grant execute on function gestor.command_update_assistance_step(jsonb) to authenticated;
grant execute on function gestor.command_attach_assistance_document(jsonb) to authenticated;
grant execute on function gestor.command_close_assistance_request(jsonb) to authenticated;
grant execute on function gestor.command_configure_assistance_steps(jsonb) to authenticated;
grant execute on function gestor.command_update_assistance_settings(jsonb) to authenticated;

commit;

reset search_path;
