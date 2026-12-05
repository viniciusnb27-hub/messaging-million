-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/migrations/202610180040_luto_signed_contract.sql
-- Portabilidade: docs/eva-unification/gestorflow-portabilidade.md
set search_path = gestor, gestor_private, extensions;

begin;

-- Frente L13 (Cruzeiro do Sul): contrato assinado em papel e documentos
-- protegidos.
--
-- Fase 1 aprovada pelo dono: o termo é assinado em papel, digitalizado em PDF e
-- registrado no sistema com o código de integridade SHA-256 calculado no
-- servidor (Edge Function signature-register). O registro leva o contrato a
-- SIGNED pelo mesmo caminho da assinatura eletrônica
-- (gestor.command_mark_contract_signed, 202609200024), para que o pagamento
-- depois ative o plano (command_confirm_payment só ativa SIGNED ou
-- AWAITING_FIRST_PAYMENT).
--
-- O que esta migration cria:
--   * bucket privado contract-documents, pasta <organization_id>/<contract_id>/;
--   * tabela gestor.contract_signature_evidences (evidência do termo), só leitura
--     pela tela e imutável (sem UPDATE, DELETE nem TRUNCATE, nem pelo servidor);
--   * gestor.command_register_paper_signature(jsonb), só para service_role:
--     a Edge Function informa quem está registrando (actorProfileId) e o banco
--     confere a permissão contracts.write dessa pessoa na empresa.
--
-- Isolamento por cliente (regra do dono): tudo aqui vale só para empresas com o
-- módulo funeral_assistance ou telemedicine (planos e benefícios, como a Luto
-- Cruzeiro do Sul). Empresas de veículos (Celomar) não ganham bucket, política
-- nem comando utilizáveis: os contratos de ativos seguem o fluxo próprio.
-- Nenhuma tabela, função ou política existente é alterada.

-- ---------------------------------------------------------------------------
-- Regras de acesso
-- ---------------------------------------------------------------------------

create or replace function gestor_private.tenant_has_plan_contracts(target_organization_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select gestor_private.tenant_has_module(target_organization_id, 'funeral_assistance')
    or gestor_private.tenant_has_module(target_organization_id, 'telemedicine');
$$;

create or replace function gestor_private.can_read_contract_documents(target_organization_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select (
      gestor_private.has_permission(target_organization_id, 'contracts.read')
      or gestor_private.has_permission(target_organization_id, 'contracts.write')
    )
    and gestor_private.tenant_has_plan_contracts(target_organization_id);
$$;

create or replace function gestor_private.can_write_contract_documents(target_organization_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select gestor_private.has_permission(target_organization_id, 'contracts.write')
    and gestor_private.tenant_has_plan_contracts(target_organization_id);
$$;

-- Mesma regra de gestor_private.has_permission, para uma pessoa informada pelo servidor
-- (a chamada chega como service_role, sem auth.uid()).
create or replace function gestor_private.org_profile_has_permission(
  target_organization_id uuid,
  target_profile_id uuid,
  permission_code text
)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from gestor.organization_memberships m
    join gestor.profiles pr on pr.id = m.profile_id
    join gestor.membership_roles mr on mr.membership_id = m.id
    join gestor.role_permissions rp on rp.role_id = mr.role_id
    join gestor.permissions p on p.id = rp.permission_id
    where m.organization_id = target_organization_id
      and m.profile_id = target_profile_id
      and m.status = 'ACTIVE'
      and pr.status = 'ACTIVE'
      and lower(p.code::text) = lower(permission_code)
  );
$$;

-- Extrai organização e contrato do caminho <organization_id>/<contract_id>/<arquivo>.pdf.
-- Caminho fora do padrão não devolve linha (e as políticas negam).
create or replace function gestor_private.contract_document_path_owner(object_name text)
returns table (organization_id uuid, contract_id uuid)
language sql
immutable
set search_path = pg_catalog
as $$
  select
    case when s.ok then split_part(object_name, '/', 1)::uuid end,
    case when s.ok then split_part(object_name, '/', 2)::uuid end
  from (
    select coalesce(
      object_name ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[A-Za-z0-9][A-Za-z0-9._-]{0,120}\.pdf$'
        and object_name !~ '\.\.',
      false
    ) as ok
  ) s
  where s.ok;
$$;

create or replace function gestor_private.can_access_contract_document_object(
  object_name text,
  access_mode text
)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_org uuid;
  v_contract uuid;
begin
  select o.organization_id, o.contract_id into v_org, v_contract
  from gestor_private.contract_document_path_owner(object_name) o;
  if v_org is null or v_contract is null then return false; end if;

  if access_mode = 'write' then
    if not gestor_private.can_write_contract_documents(v_org) then return false; end if;
  elsif access_mode = 'read' then
    if not gestor_private.can_read_contract_documents(v_org) then return false; end if;
  else
    return false;
  end if;

  return exists (
    select 1
    from gestor.contracts c
    where c.id = v_contract
      and c.organization_id = v_org
      and c.order_id is not null
  );
end;
$$;

revoke all on function gestor_private.tenant_has_plan_contracts(uuid) from public, anon;
revoke all on function gestor_private.can_read_contract_documents(uuid) from public, anon;
revoke all on function gestor_private.can_write_contract_documents(uuid) from public, anon;
revoke all on function gestor_private.org_profile_has_permission(uuid, uuid, text) from public, anon, authenticated;
revoke all on function gestor_private.contract_document_path_owner(text) from public, anon;
revoke all on function gestor_private.can_access_contract_document_object(text, text) from public, anon;
grant execute on function gestor_private.tenant_has_plan_contracts(uuid) to authenticated, service_role;
grant execute on function gestor_private.can_read_contract_documents(uuid) to authenticated, service_role;
grant execute on function gestor_private.can_write_contract_documents(uuid) to authenticated, service_role;
grant execute on function gestor_private.org_profile_has_permission(uuid, uuid, text) to service_role;
grant execute on function gestor_private.contract_document_path_owner(text) to authenticated, service_role;
grant execute on function gestor_private.can_access_contract_document_object(text, text) to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- Evidência de assinatura
-- ---------------------------------------------------------------------------

create table if not exists gestor.contract_signature_evidences (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  contract_id uuid not null references gestor.contracts(id),
  envelope_id uuid not null references gestor.signature_envelopes(id),
  uploaded_file_id uuid not null references gestor.uploaded_files(id),
  signature_method text not null default 'PAPEL_DIGITALIZADO'
    check (signature_method in ('PAPEL_DIGITALIZADO')),
  bucket text not null default 'gestor-contract-documents' check (bucket = 'gestor-contract-documents'),
  object_path text not null,
  file_name text not null check (length(file_name) between 1 and 200),
  mime_type text not null default 'application/pdf' check (mime_type = 'application/pdf'),
  byte_size bigint not null check (byte_size > 0 and byte_size <= 10485760),
  sha256 text not null check (sha256 ~ '^[0-9a-f]{64}$'),
  signed_at timestamptz not null,
  registered_by uuid not null references gestor.profiles(id),
  registered_at timestamptz not null default timezone('utc', now()),
  request_id text check (request_id is null or length(request_id) <= 120),
  notes text check (notes is null or length(notes) <= 500),
  -- Um termo assinado por contrato: o contrato só é assinado uma vez.
  unique (contract_id),
  unique (bucket, object_path),
  check (object_path like organization_id::text || '/' || contract_id::text || '/%'),
  check (object_path !~ '\.\.' and object_path !~ '//')
);

create index if not exists contract_signature_evidences_org_idx
  on gestor.contract_signature_evidences(organization_id, registered_at desc);

drop trigger if exists contract_signature_evidences_immutable on gestor.contract_signature_evidences;
create trigger contract_signature_evidences_immutable
before update or delete on gestor.contract_signature_evidences
for each row execute function gestor_private.prevent_mutation();

drop trigger if exists contract_signature_evidences_no_truncate on gestor.contract_signature_evidences;
create trigger contract_signature_evidences_no_truncate
before truncate on gestor.contract_signature_evidences
for each statement execute function gestor_private.prevent_mutation();

alter table gestor.contract_signature_evidences enable row level security;

drop policy if exists contract_signature_evidences_read on gestor.contract_signature_evidences;
create policy contract_signature_evidences_read
on gestor.contract_signature_evidences for select to authenticated
using (gestor_private.can_read_contract_documents(organization_id));

revoke all on gestor.contract_signature_evidences from public, anon, authenticated, service_role;
grant select on gestor.contract_signature_evidences to authenticated;
-- Servidor só lê e acrescenta; nem ele altera ou apaga evidência.
grant select, insert on gestor.contract_signature_evidences to service_role;

-- ---------------------------------------------------------------------------
-- Storage: bucket privado contract-documents, pasta <organization_id>/<contract_id>/.
-- ---------------------------------------------------------------------------

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values (
  'gestor-contract-documents',
  'gestor-contract-documents',
  false,
  10485760,
  array['application/pdf']
)
on conflict (id) do update
set public = false,
    file_size_limit = excluded.file_size_limit,
    allowed_mime_types = excluded.allowed_mime_types;

drop policy if exists contract_documents_object_read on storage.objects;
create policy contract_documents_object_read
on storage.objects for select to authenticated
using (
  bucket_id = 'gestor-contract-documents'
  and gestor_private.can_access_contract_document_object(name, 'read')
);

drop policy if exists contract_documents_object_insert on storage.objects;
create policy contract_documents_object_insert
on storage.objects for insert to authenticated
with check (
  bucket_id = 'gestor-contract-documents'
  and gestor_private.can_access_contract_document_object(name, 'write')
);

-- Sem políticas de UPDATE/DELETE: documento enviado não é sobrescrito nem
-- apagado pela tela.

-- ---------------------------------------------------------------------------
-- Comando: registrar termo assinado em papel
-- ---------------------------------------------------------------------------

-- {organizationId, contractId, actorProfileId, objectPath, sha256, byteSize,
--  fileName?, signedAt?, notes?, requestId?}
-- O PDF precisa estar no bucket antes do registro. O SHA-256 vem do servidor
-- (a função só é executável por service_role).
create or replace function gestor.command_register_paper_signature(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_org uuid;
  v_contract_id uuid;
  v_actor uuid;
  v_path text := nullif(btrim(coalesce(input->>'objectPath', '')), '');
  v_sha text := lower(btrim(coalesce(input->>'sha256', '')));
  v_byte_size bigint;
  v_file_name text;
  v_notes text := nullif(btrim(coalesce(input->>'notes', '')), '');
  v_request_id text := nullif(left(btrim(coalesce(input->>'requestId', '')), 120), '');
  v_signed_at timestamptz;
  v_owner_org uuid;
  v_owner_contract uuid;
  v_object_size bigint;
  v_object_mime text;
  v_contract gestor.contracts%rowtype;
  v_existing gestor.contract_signature_evidences%rowtype;
  v_evidence_id uuid := gen_random_uuid();
  v_envelope_id uuid;
  v_file_id uuid;
  v_external_id text;
  v_signed jsonb;
begin
  if input is null or jsonb_typeof(input) <> 'object' then
    raise exception 'entrada inválida.' using errcode = '22023';
  end if;

  begin
    v_org := nullif(input->>'organizationId', '')::uuid;
    v_contract_id := nullif(input->>'contractId', '')::uuid;
    v_actor := nullif(input->>'actorProfileId', '')::uuid;
    v_byte_size := nullif(input->>'byteSize', '')::bigint;
    v_signed_at := coalesce(nullif(input->>'signedAt', '')::timestamptz, timezone('utc', now()));
  exception
    when invalid_text_representation or invalid_datetime_format
      or datetime_field_overflow or numeric_value_out_of_range then
      raise exception 'campos inválidos no registro da assinatura.' using errcode = '22023';
  end;

  if v_org is null or v_contract_id is null or v_actor is null then
    raise exception 'organizationId, contractId e actorProfileId são obrigatórios.' using errcode = '22023';
  end if;

  if not gestor_private.tenant_has_plan_contracts(v_org) then
    raise exception 'permissão negada: módulo de planos não habilitado.' using errcode = '42501';
  end if;
  if not gestor_private.org_profile_has_permission(v_org, v_actor, 'contracts.write') then
    raise exception 'permissão negada para registrar contrato assinado.' using errcode = '42501';
  end if;

  if v_sha !~ '^[0-9a-f]{64}$' then
    raise exception 'código SHA-256 inválido.' using errcode = '22023';
  end if;
  if v_byte_size is null or v_byte_size <= 0 or v_byte_size > 10485760 then
    raise exception 'tamanho do arquivo inválido (máximo 10 MB).' using errcode = '22023';
  end if;
  if v_signed_at > timezone('utc', now()) + interval '5 minutes' then
    raise exception 'data da assinatura no futuro é inválida.' using errcode = '22023';
  end if;
  if v_notes is not null and length(v_notes) > 500 then
    raise exception 'observação muito longa (máximo 500 caracteres).' using errcode = '22023';
  end if;

  select o.organization_id, o.contract_id into v_owner_org, v_owner_contract
  from gestor_private.contract_document_path_owner(v_path) o;
  if v_owner_org is distinct from v_org or v_owner_contract is distinct from v_contract_id then
    raise exception 'caminho do arquivo inválido para este contrato.' using errcode = '22023';
  end if;

  select * into v_contract
  from gestor.contracts c
  where c.id = v_contract_id
    and c.organization_id = v_org
  for update;
  if v_contract.id is null then
    raise exception 'contrato não encontrado.' using errcode = 'P0002';
  end if;
  if v_contract.order_id is null then
    raise exception 'contrato de ativos não usa este registro.' using errcode = '22023';
  end if;

  select * into v_existing
  from gestor.contract_signature_evidences e
  where e.contract_id = v_contract_id;
  if v_existing.id is not null then
    if v_existing.sha256 = v_sha then
      return jsonb_build_object(
        'evidenceId', v_existing.id,
        'contractId', v_contract_id,
        'contractStatus', v_contract.status,
        'sha256', v_existing.sha256,
        'duplicate', true
      );
    end if;
    raise exception 'contrato já tem termo assinado registrado.' using errcode = '23505';
  end if;

  if v_contract.status <> 'AWAITING_SIGNATURE' then
    raise exception 'contrato não está aguardando assinatura (status %).', v_contract.status
      using errcode = '22023';
  end if;

  select
    nullif(o.metadata->>'size', '')::bigint,
    lower(nullif(o.metadata->>'mimetype', ''))
  into v_object_size, v_object_mime
  from storage.objects o
  where o.bucket_id = 'gestor-contract-documents' and o.name = v_path;
  if not found then
    raise exception 'arquivo não encontrado no armazenamento; envie o PDF antes de registrar.'
      using errcode = 'P0002';
  end if;
  if v_object_mime is not null and v_object_mime <> 'application/pdf' then
    raise exception 'o arquivo precisa ser PDF.' using errcode = '22023';
  end if;
  if v_object_size is not null and v_object_size <> v_byte_size then
    raise exception 'tamanho informado diferente do arquivo guardado.' using errcode = '22023';
  end if;

  v_file_name := left(coalesce(
    nullif(btrim(coalesce(input->>'fileName', '')), ''),
    split_part(v_path, '/', 3)
  ), 200);

  insert into gestor.uploaded_files (
    organization_id, bucket, object_path, file_name, mime_type, byte_size,
    sha256, classification, created_by
  ) values (
    v_org, 'gestor-contract-documents', v_path, v_file_name, 'application/pdf', v_byte_size,
    v_sha, 'LEGAL_EVIDENCE', v_actor
  ) returning id into v_file_id;

  -- Envelope do tipo papel, para usar o mesmo comando da assinatura eletrônica.
  v_external_id := 'paper:' || v_evidence_id::text;
  insert into gestor.signature_envelopes (
    organization_id, contract_id, provider, external_id, idempotency_key,
    status, provider_payload, sent_at
  ) values (
    v_org, v_contract_id, 'PAPER', v_external_id,
    'paper-signature:' || v_contract_id::text,
    'SENT',
    jsonb_build_object('method', 'PAPEL_DIGITALIZADO', 'sha256', v_sha, 'uploadedFileId', v_file_id),
    timezone('utc', now())
  ) returning id into v_envelope_id;

  insert into gestor.contract_signature_evidences (
    id, organization_id, contract_id, envelope_id, uploaded_file_id,
    signature_method, bucket, object_path, file_name, mime_type, byte_size,
    sha256, signed_at, registered_by, request_id, notes
  ) values (
    v_evidence_id, v_org, v_contract_id, v_envelope_id, v_file_id,
    'PAPEL_DIGITALIZADO', 'gestor-contract-documents', v_path, v_file_name, 'application/pdf', v_byte_size,
    v_sha, v_signed_at, v_actor, v_request_id, v_notes
  );

  v_signed := gestor.command_mark_contract_signed(jsonb_build_object(
    'organizationId', v_org,
    'externalEnvelopeId', v_external_id,
    'signedAt', v_signed_at,
    'providerEventId', 'paper-signature:' || v_evidence_id::text,
    'payload', jsonb_build_object(
      'method', 'PAPEL_DIGITALIZADO',
      'evidenceId', v_evidence_id,
      'sha256', v_sha,
      'uploadedFileId', v_file_id,
      'registeredBy', v_actor
    )
  ));

  -- Mesmo aviso que o integration-worker manda à EVA após a assinatura eletrônica.
  if coalesce(v_signed->>'vertical', '') = 'PLANS_BENEFITS'
    and coalesce((v_signed->>'duplicate')::boolean, false) = false then
    perform gestor.enqueue_outbox(
      v_org,
      'EVA',
      'contract.signed.v1',
      'contract',
      v_contract_id,
      (v_signed->>'correlationId')::uuid,
      jsonb_build_object(
        'eventType', 'contract.signed.v1',
        'contractId', v_contract_id,
        'orderId', v_signed->>'orderId',
        'signatureMethod', 'PAPEL_DIGITALIZADO'
      )
    );
  end if;

  insert into gestor.audit_logs (
    organization_id, actor_profile_id, request_id, source, table_name,
    record_id, operation, old_data, new_data, metadata
  ) values (
    v_org, v_actor, v_request_id, 'SIGNATURE_REGISTER', 'contracts',
    v_contract_id::text, 'STATE_TRANSITION',
    jsonb_build_object('status', v_contract.status),
    jsonb_build_object('status', 'SIGNED', 'signedAt', v_signed_at),
    jsonb_build_object(
      'evidenceId', v_evidence_id,
      'envelopeId', v_envelope_id,
      'uploadedFileId', v_file_id,
      'signatureMethod', 'PAPEL_DIGITALIZADO',
      'sha256', v_sha,
      'byteSize', v_byte_size,
      'objectPath', v_path
    )
  );

  return jsonb_build_object(
    'evidenceId', v_evidence_id,
    'contractId', v_contract_id,
    'contractStatus', 'SIGNED',
    'envelopeId', v_envelope_id,
    'uploadedFileId', v_file_id,
    'orderId', v_signed->>'orderId',
    'sha256', v_sha,
    'signedAt', v_signed_at,
    'duplicate', false
  );
end;
$$;

revoke all on function gestor.command_register_paper_signature(jsonb) from public, anon, authenticated;
grant execute on function gestor.command_register_paper_signature(jsonb) to service_role;

commit;

reset search_path;
