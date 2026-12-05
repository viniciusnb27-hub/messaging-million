-- eva_identidade_cliente_unico_20261021: uma ficha por cliente dentro da empresa, achada pelo
-- telefone (55 + DDD + 9 dígitos), pelo CPF ou pelo CNPJ. PR 1 de 5 do pedido do dono
-- "qualquer chip faz tudo, a EVA controla e o histórico do cliente é único".
-- Vale para todos os produtos do banco único (MobiMedical, GestorFlow, MobiPedidos): a
-- identidade é por empresa (crm_empresas) e não depende de produto; o mesmo CNPJ que compra
-- dois produtos na mesma empresa é a mesma ficha. Entre empresas (franquias) não há vínculo.
--
-- O que já existia e foi reaproveitado:
--   * public.crm_lead_identities (empresa, tipo, valor) -> lead, único por empresa. O tipo
--     'phone' continua exatamente como está (só dígitos, um por lead): a distribuição exige
--     um único 'phone' por lead e a reconciliação de conversa compara com os dígitos do
--     contact_number. Por isso o telefone canônico entra como um tipo novo, 'phone_br', que
--     aceita vários telefones por lead.
--   * private.eva_clinic_valid_cpf e a regra do CNPJ alfanumérico da Receita
--     (20261001025712_cnpj_alphanumeric_lookup.sql).
--
-- O que é novo:
--   1. private.eva_phone_br_canonical(text): "41 9999-0000", "+55 (41) 99999-0000",
--      "041 99999 0000" e "5541999990000" viram o mesmo 5541999990000. Celular sem o 9 ganha
--      o 9; fixo fica 55 + DDD + 8 dígitos; número estrangeiro ou inválido devolve null.
--   2. private.eva_cnpj_canonical(text): CNPJ numérico ou alfanumérico, com dígitos
--      verificadores conferidos.
--   3. private.eva_customer_documents: CPF e CNPJ ligados ao lead, por empresa. Fica no schema
--      private (sem acesso do navegador) porque a RLS de crm_lead_identities deixa todo
--      membro da empresa ler, e CPF não pode ficar exposto assim. MEI = o mesmo lead com CPF
--      do dono e CNPJ.
--   4. public.crm_lead_duplicate_links: quando o mesmo telefone/CPF/CNPJ aparece em outro lead
--      da mesma empresa, grava um vínculo PROPOSED (lead repetido -> lead que já tinha o
--      dado). Nada é apagado nem mesclado; a ficha mostra o aviso de duplicidade.
--   5. private.eva_customer_identity_attach / private.eva_customer_identity_resolve: ligar e
--      achar o cliente (só service_role; usados pela EVA nos próximos PRs).
--   6. Gatilhos: lead novo ou telefone alterado liga o 'phone_br'; proposta salva liga CPF e
--      CNPJ. Os gatilhos nunca bloqueiam o lead nem a proposta (erro vira WARNING).
--   7. private.eva_customer_identity_backfill_20261021: prévia por padrão, idempotente, uma
--      empresa por vez, só service_role. NÃO roda nesta migration.
--   8. public.crm_find_lead_duplicates passa a mostrar também os vínculos acima (continua
--      SECURITY INVOKER sob a RLS e sem citar o schema private).
--
-- Para desfazer sem perder nada que já existia: apagar as linhas kind = 'phone_br' de
-- public.crm_lead_identities e as tabelas novas. Nenhuma linha antiga é alterada.
-- Não toca provedor, WhatsApp, fila, financeiro, segredo nem Edge Function.

begin;

-- ── 1. Normalização ──────────────────────────────────────────────────────────────────────
create or replace function private.eva_phone_br_canonical(p_phone text)
returns text
language plpgsql
immutable
set search_path = pg_catalog
as $$
declare
  v_digits text := regexp_replace(coalesce(p_phone, ''), '[^0-9]', '', 'g');
  v_national text;
begin
  if v_digits like '00%' then
    v_digits := substr(v_digits, 3);
  end if;
  if length(v_digits) in (11, 12) and left(v_digits, 1) = '0' then
    v_digits := substr(v_digits, 2);
  end if;

  if length(v_digits) in (12, 13) and left(v_digits, 2) = '55' then
    v_national := substr(v_digits, 3);
  elsif length(v_digits) in (10, 11) then
    v_national := v_digits;
  else
    return null;
  end if;

  if left(v_national, 2) !~ '^[1-9][1-9]$' then
    return null;
  end if;

  if length(v_national) = 11 then
    if substr(v_national, 3, 1) <> '9' then
      return null;
    end if;
  elsif substr(v_national, 3, 1) between '6' and '9' then
    v_national := left(v_national, 2) || '9' || substr(v_national, 3);
  elsif substr(v_national, 3, 1) not between '2' and '5' then
    return null;
  end if;

  return '55' || v_national;
end;
$$;

create or replace function private.eva_cnpj_canonical(p_cnpj text)
returns text
language plpgsql
immutable
set search_path = pg_catalog
as $$
declare
  v_cnpj text := upper(regexp_replace(coalesce(p_cnpj, ''), '[^0-9A-Za-z]', '', 'g'));
  v_weights_one integer[] := array[5,4,3,2,9,8,7,6,5,4,3,2];
  v_weights_two integer[] := array[6,5,4,3,2,9,8,7,6,5,4,3,2];
  v_sum integer := 0;
  v_expected integer;
  v_index integer;
begin
  if v_cnpj !~ '^[A-Z0-9]{12}[0-9]{2}$' or v_cnpj ~ '^(.)\1{13}$' then
    return null;
  end if;
  -- Receita Federal: each character is worth its ASCII code minus 48 (digits stay the same).
  for v_index in 1..12 loop
    v_sum := v_sum + (ascii(substr(v_cnpj, v_index, 1)) - 48) * v_weights_one[v_index];
  end loop;
  v_expected := case when v_sum % 11 < 2 then 0 else 11 - (v_sum % 11) end;
  if (ascii(substr(v_cnpj, 13, 1)) - 48) <> v_expected then
    return null;
  end if;
  v_sum := 0;
  for v_index in 1..13 loop
    v_sum := v_sum + (ascii(substr(v_cnpj, v_index, 1)) - 48) * v_weights_two[v_index];
  end loop;
  v_expected := case when v_sum % 11 < 2 then 0 else 11 - (v_sum % 11) end;
  if (ascii(substr(v_cnpj, 14, 1)) - 48) <> v_expected then
    return null;
  end if;
  return v_cnpj;
end;
$$;

revoke all on function private.eva_phone_br_canonical(text) from public, anon, authenticated;
revoke all on function private.eva_cnpj_canonical(text) from public, anon, authenticated;
grant execute on function private.eva_phone_br_canonical(text) to service_role;
grant execute on function private.eva_cnpj_canonical(text) to service_role;

-- ── 2. crm_lead_identities aceita o telefone canônico ────────────────────────────────────
-- The kind check may carry another name in an older database: drop every check on "kind".
do $$
declare
  v_constraint record;
begin
  for v_constraint in
    select constraint_row.conname
    from pg_constraint constraint_row
    where constraint_row.conrelid = 'public.crm_lead_identities'::regclass
      and constraint_row.contype = 'c'
      and pg_get_constraintdef(constraint_row.oid) ~ '\mkind\M'
  loop
    execute format('alter table public.crm_lead_identities drop constraint %I', v_constraint.conname);
  end loop;
end
$$;
alter table public.crm_lead_identities
  add constraint crm_lead_identities_kind_check
  check (kind in ('phone', 'email', 'external', 'phone_br'));

-- ── 3. CPF e CNPJ do cliente (schema private) ────────────────────────────────────────────
create table if not exists private.eva_customer_documents (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  lead_id uuid not null references public.crm_leads(id) on delete cascade,
  kind text not null check (kind in ('cpf', 'cnpj')),
  document text not null,
  source text not null check (char_length(btrim(source)) between 2 and 64),
  first_seen_at timestamptz not null default now(),
  last_seen_at timestamptz not null default now(),
  constraint eva_customer_documents_format check (
    (kind = 'cpf' and document ~ '^[0-9]{11}$')
    or (kind = 'cnpj' and document ~ '^[A-Z0-9]{12}[0-9]{2}$')
  ),
  unique (empresa_id, kind, document)
);
create index if not exists eva_customer_documents_lead_idx
  on private.eva_customer_documents (lead_id);

alter table private.eva_customer_documents enable row level security;
revoke all on table private.eva_customer_documents from public, anon, authenticated;
grant select, insert, update, delete on table private.eva_customer_documents to service_role;
drop policy if exists eva_customer_documents_service_role on private.eva_customer_documents;
create policy eva_customer_documents_service_role on private.eva_customer_documents
  for all to service_role using (true) with check (true);

-- ── 4. Leads repetidos: vínculo, nunca exclusão ──────────────────────────────────────────
create table if not exists public.crm_lead_duplicate_links (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  lead_id uuid not null references public.crm_leads(id) on delete cascade,
  canonical_lead_id uuid not null references public.crm_leads(id) on delete cascade,
  matched_on text not null check (matched_on in ('phone_br', 'cpf', 'cnpj')),
  status text not null default 'PROPOSED' check (status in ('PROPOSED', 'CONFIRMED', 'REJECTED')),
  source text not null check (char_length(btrim(source)) between 2 and 64),
  decided_by uuid references auth.users(id) on delete set null,
  decided_at timestamptz,
  created_at timestamptz not null default now(),
  constraint crm_lead_duplicate_links_distinct check (lead_id <> canonical_lead_id),
  unique (empresa_id, lead_id, canonical_lead_id, matched_on)
);
create index if not exists crm_lead_duplicate_links_lead_idx
  on public.crm_lead_duplicate_links (lead_id);
create index if not exists crm_lead_duplicate_links_canonical_idx
  on public.crm_lead_duplicate_links (canonical_lead_id);

alter table public.crm_lead_duplicate_links enable row level security;
revoke all on table public.crm_lead_duplicate_links from public, anon, authenticated;
grant select on table public.crm_lead_duplicate_links to authenticated;
grant all on table public.crm_lead_duplicate_links to service_role;
drop policy if exists crm_lead_duplicate_links_member_select on public.crm_lead_duplicate_links;
create policy crm_lead_duplicate_links_member_select on public.crm_lead_duplicate_links
  for select to authenticated
  using (empresa_id = any((select private.crm_accessible_empresa_ids())::uuid[]));
-- Same independent patient-session lock as every public RLS table (20261004045830).
drop policy if exists eva_patient_auth_lock on public.crm_lead_duplicate_links;
create policy eva_patient_auth_lock on public.crm_lead_duplicate_links
  as restrictive for all to authenticated
  using ((select public.eva_patient_auth_session_gate()))
  with check ((select public.eva_patient_auth_session_gate()));

-- Both tables only ever point at leads of their own company.
create or replace function private.eva_customer_identity_same_empresa_guard()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row jsonb := to_jsonb(new);
begin
  if not exists (
    select 1 from public.crm_leads lead
    where lead.id = (v_row->>'lead_id')::uuid and lead.empresa_id = new.empresa_id
  ) or (
    v_row ? 'canonical_lead_id' and not exists (
      select 1 from public.crm_leads lead
      where lead.id = (v_row->>'canonical_lead_id')::uuid and lead.empresa_id = new.empresa_id
    )
  ) then
    raise exception 'customer_identity_lead_outside_empresa' using errcode = '42501';
  end if;
  return new;
end;
$$;
revoke all on function private.eva_customer_identity_same_empresa_guard() from public, anon, authenticated;

drop trigger if exists eva_customer_documents_same_empresa on private.eva_customer_documents;
create trigger eva_customer_documents_same_empresa
  before insert or update of empresa_id, lead_id on private.eva_customer_documents
  for each row execute function private.eva_customer_identity_same_empresa_guard();
drop trigger if exists crm_lead_duplicate_links_same_empresa on public.crm_lead_duplicate_links;
create trigger crm_lead_duplicate_links_same_empresa
  before insert or update of empresa_id, lead_id, canonical_lead_id on public.crm_lead_duplicate_links
  for each row execute function private.eva_customer_identity_same_empresa_guard();

-- ── 5. Ligar e achar o cliente ───────────────────────────────────────────────────────────
-- Attaches one phone/CPF/CNPJ to a lead. If another lead of the same company already owns
-- the value, nothing moves: a PROPOSED duplicate link is recorded instead. The result never
-- carries the CPF or CNPJ.
create or replace function private.eva_customer_identity_attach(
  p_empresa_id uuid,
  p_lead_id uuid,
  p_kind text,
  p_value text,
  p_source text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_kind text := lower(btrim(coalesce(p_kind, '')));
  v_source text := left(coalesce(nullif(btrim(p_source), ''), 'unknown'), 64);
  v_digits text := regexp_replace(coalesce(p_value, ''), '[^0-9]', '', 'g');
  v_canonical text;
  v_inserted uuid;
  v_owner uuid;
begin
  if p_empresa_id is null or p_lead_id is null then
    raise exception 'customer_identity_empresa_and_lead_required' using errcode = '22023';
  end if;
  if v_kind not in ('phone_br', 'cpf', 'cnpj') then
    raise exception 'customer_identity_kind_invalid' using errcode = '22023';
  end if;
  if not exists (
    select 1 from public.crm_leads lead where lead.id = p_lead_id and lead.empresa_id = p_empresa_id
  ) then
    raise exception 'customer_identity_lead_outside_empresa' using errcode = '42501';
  end if;

  v_canonical := case v_kind
    when 'phone_br' then private.eva_phone_br_canonical(p_value)
    when 'cpf' then case when private.eva_clinic_valid_cpf(v_digits) then v_digits end
    else private.eva_cnpj_canonical(p_value)
  end;
  if v_canonical is null then
    return jsonb_build_object('status', 'invalid', 'kind', v_kind);
  end if;

  if v_kind = 'phone_br' then
    insert into public.crm_lead_identities (empresa_id, lead_id, kind, canonical_value, display_value)
    values (p_empresa_id, p_lead_id, 'phone_br', v_canonical, left(btrim(p_value), 320))
    on conflict (empresa_id, kind, canonical_value) do nothing
    returning id into v_inserted;
    if v_inserted is null then
      select identity_row.lead_id into v_owner
      from public.crm_lead_identities identity_row
      where identity_row.empresa_id = p_empresa_id and identity_row.kind = 'phone_br'
        and identity_row.canonical_value = v_canonical;
      if v_owner = p_lead_id then
        update public.crm_lead_identities
          set last_seen_at = now(), updated_at = now()
          where empresa_id = p_empresa_id and kind = 'phone_br' and canonical_value = v_canonical;
      end if;
    end if;
  else
    insert into private.eva_customer_documents (empresa_id, lead_id, kind, document, source)
    values (p_empresa_id, p_lead_id, v_kind, v_canonical, v_source)
    on conflict (empresa_id, kind, document) do nothing
    returning id into v_inserted;
    if v_inserted is null then
      select document_row.lead_id into v_owner
      from private.eva_customer_documents document_row
      where document_row.empresa_id = p_empresa_id and document_row.kind = v_kind
        and document_row.document = v_canonical;
      if v_owner = p_lead_id then
        update private.eva_customer_documents
          set last_seen_at = now()
          where empresa_id = p_empresa_id and kind = v_kind and document = v_canonical;
      end if;
    end if;
  end if;

  if v_inserted is not null then
    return jsonb_build_object('status', 'attached', 'kind', v_kind, 'leadId', p_lead_id);
  elsif v_owner is null then
    return jsonb_build_object('status', 'skipped', 'kind', v_kind);
  elsif v_owner = p_lead_id then
    return jsonb_build_object('status', 'already', 'kind', v_kind, 'leadId', p_lead_id);
  end if;

  insert into public.crm_lead_duplicate_links (empresa_id, lead_id, canonical_lead_id, matched_on, source)
  values (p_empresa_id, p_lead_id, v_owner, v_kind, v_source)
  on conflict (empresa_id, lead_id, canonical_lead_id, matched_on) do nothing;
  return jsonb_build_object('status', 'duplicate', 'kind', v_kind, 'leadId', p_lead_id, 'canonicalLeadId', v_owner);
end;
$$;
revoke all on function private.eva_customer_identity_attach(uuid, uuid, text, text, text)
  from public, anon, authenticated;
grant execute on function private.eva_customer_identity_attach(uuid, uuid, text, text, text)
  to service_role;

-- Finds the client of a company by CPF, CNPJ or phone (canonical, then the legacy digits-only
-- 'phone' identity). leadId follows that priority; conflict = the values point at different
-- leads, and the caller decides (nothing is merged here).
create or replace function private.eva_customer_identity_resolve(
  p_empresa_id uuid,
  p_phone text default null,
  p_cpf text default null,
  p_cnpj text default null
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_phone text := private.eva_phone_br_canonical(p_phone);
  v_phone_digits text := nullif(regexp_replace(coalesce(p_phone, ''), '[^0-9]', '', 'g'), '');
  v_cpf text := regexp_replace(coalesce(p_cpf, ''), '[^0-9]', '', 'g');
  v_cnpj text := private.eva_cnpj_canonical(p_cnpj);
  v_matches jsonb;
begin
  if p_empresa_id is null then
    raise exception 'customer_identity_empresa_required' using errcode = '22023';
  end if;
  if not private.eva_clinic_valid_cpf(v_cpf) then
    v_cpf := null;
  end if;

  select coalesce(jsonb_agg(jsonb_build_object('kind', match.kind, 'leadId', match.lead_id) order by match.priority), '[]'::jsonb)
  into v_matches
  from (
    select 1 as priority, 'cpf' as kind, document_row.lead_id
    from private.eva_customer_documents document_row
    where v_cpf is not null and document_row.empresa_id = p_empresa_id
      and document_row.kind = 'cpf' and document_row.document = v_cpf
    union all
    select 2, 'cnpj', document_row.lead_id
    from private.eva_customer_documents document_row
    where v_cnpj is not null and document_row.empresa_id = p_empresa_id
      and document_row.kind = 'cnpj' and document_row.document = v_cnpj
    union all
    select 3, 'phone_br', identity_row.lead_id
    from public.crm_lead_identities identity_row
    where v_phone is not null and identity_row.empresa_id = p_empresa_id
      and identity_row.kind = 'phone_br' and identity_row.canonical_value = v_phone
    union all
    (select 4, 'phone', identity_row.lead_id
     from public.crm_lead_identities identity_row
     where identity_row.empresa_id = p_empresa_id and identity_row.kind = 'phone'
       and identity_row.canonical_value in (v_phone, v_phone_digits)
       -- Legacy digits-only phone is a fallback: a canonical phone_br match wins.
       and not exists (
         select 1 from public.crm_lead_identities canonical_row
         where v_phone is not null and canonical_row.empresa_id = p_empresa_id
           and canonical_row.kind = 'phone_br' and canonical_row.canonical_value = v_phone)
     order by identity_row.canonical_value = v_phone desc, identity_row.created_at
     limit 1)
  ) match;

  return jsonb_build_object(
    'empresaId', p_empresa_id,
    'leadId', v_matches->0->>'leadId',
    'matches', v_matches,
    'conflict', (select count(distinct value->>'leadId') > 1 from jsonb_array_elements(v_matches)),
    'externalEffects', false
  );
end;
$$;
revoke all on function private.eva_customer_identity_resolve(uuid, text, text, text)
  from public, anon, authenticated;
grant execute on function private.eva_customer_identity_resolve(uuid, text, text, text)
  to service_role;

-- ── 6. Gatilhos: lead e proposta ─────────────────────────────────────────────────────────
-- Never blocks the lead or the proposal: any failure becomes a WARNING.
create or replace function private.eva_sync_crm_lead_phone_br()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if private.eva_phone_br_canonical(new.contact_number) is not null then
    begin
      perform private.eva_customer_identity_attach(new.empresa_id, new.id, 'phone_br', new.contact_number, 'crm_lead');
    exception when others then
      raise warning 'eva_customer_identity_phone_br_skipped: % (%)', sqlerrm, sqlstate;
    end;
  end if;
  return null;
end;
$$;
revoke all on function private.eva_sync_crm_lead_phone_br() from public, anon, authenticated;

drop trigger if exists eva_sync_crm_lead_phone_br on public.crm_leads;
create trigger eva_sync_crm_lead_phone_br
  after insert or update of contact_number on public.crm_leads
  for each row execute function private.eva_sync_crm_lead_phone_br();

create or replace function private.eva_sync_sales_proposal_documents()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  begin
    perform private.eva_customer_identity_attach(new.empresa_id, new.lead_id, 'cpf', new.holder_cpf_digits, 'sales_proposal');
    if new.company_cnpj_digits is not null then
      perform private.eva_customer_identity_attach(new.empresa_id, new.lead_id, 'cnpj', new.company_cnpj_digits, 'sales_proposal');
    end if;
  exception when others then
    raise warning 'eva_customer_identity_proposal_skipped: % (%)', sqlerrm, sqlstate;
  end;
  return null;
end;
$$;
revoke all on function private.eva_sync_sales_proposal_documents() from public, anon, authenticated;

drop trigger if exists eva_sync_sales_proposal_documents on private.eva_sales_proposals;
create trigger eva_sync_sales_proposal_documents
  after insert or update of lead_id, holder_cpf_digits, company_cnpj_digits on private.eva_sales_proposals
  for each row execute function private.eva_sync_sales_proposal_documents();

-- ── 7. Backfill (prévia por padrão; não roda aqui) ───────────────────────────────────────
-- One company per call. Sources, in order of trust: lead phones (the oldest active lead keeps
-- the number), portal account links (CPF/CNPJ of the signed-in patient), seller proposals,
-- finance customers. p_apply=false runs the same work and rolls it back, so the counts are
-- exact and nothing changes. Idempotent: a value already attached, or already linked as a
-- duplicate, is not picked again. Never deletes and never edits crm_leads.
create or replace function private.eva_customer_identity_backfill_20261021(
  p_empresa_id uuid,
  p_apply boolean default false,
  p_limit integer default 1000
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_limit integer := least(greatest(coalesce(p_limit, 1000), 1), 10000);
  v_row record;
  v_result jsonb;
  v_counts jsonb := '{}'::jsonb;
  v_processed integer := 0;
  v_key text;
begin
  if p_empresa_id is null then
    raise exception 'empresa_required' using errcode = '22023';
  end if;

  begin
    for v_row in
      with raw as (
        select 1 as priority, lead.id as lead_id, 'phone_br'::text as kind,
               lead.contact_number as raw_value, 'backfill_crm_lead'::text as source,
               lead.lifecycle_status = 'archived' as archived, lead.created_at
        from public.crm_leads lead
        where lead.empresa_id = p_empresa_id and lead.contact_number is not null
        union all
        select 2, link.client_id, document.kind, document.value, 'backfill_portal_link',
               lead.lifecycle_status = 'archived', lead.created_at
        from public.eva_client_auth_links link
        join public.crm_leads lead on lead.id = link.client_id and lead.empresa_id = p_empresa_id
        join public.eva_identity_profiles profile on profile.user_id = link.user_id
        cross join lateral (values ('cpf', profile.cpf_digits), ('cnpj', profile.cnpj_digits)) document(kind, value)
        where link.empresa_id = p_empresa_id and link.status = 'ACTIVE' and document.value is not null
        union all
        select 3, proposal.lead_id, document.kind, document.value, 'backfill_sales_proposal',
               lead.lifecycle_status = 'archived', lead.created_at
        from private.eva_sales_proposals proposal
        join public.crm_leads lead on lead.id = proposal.lead_id and lead.empresa_id = p_empresa_id
        cross join lateral (values ('cpf', proposal.holder_cpf_digits), ('cnpj', proposal.company_cnpj_digits)) document(kind, value)
        where proposal.empresa_id = p_empresa_id and document.value is not null
        union all
        select 4, customer.source_lead_id,
               case when length(regexp_replace(customer.document, '[^0-9A-Za-z]', '', 'g')) = 11 then 'cpf' else 'cnpj' end,
               customer.document, 'backfill_finance_customer',
               lead.lifecycle_status = 'archived', lead.created_at
        from public.eva_finance_customers customer
        join public.crm_leads lead on lead.id = customer.source_lead_id and lead.empresa_id = p_empresa_id
        where customer.empresa_id = p_empresa_id and customer.document is not null
      ),
      canonical as (
        select raw.*,
               case raw.kind
                 when 'phone_br' then private.eva_phone_br_canonical(raw.raw_value)
                 when 'cpf' then case when private.eva_clinic_valid_cpf(regexp_replace(raw.raw_value, '[^0-9]', '', 'g'))
                                      then regexp_replace(raw.raw_value, '[^0-9]', '', 'g') end
                 else private.eva_cnpj_canonical(raw.raw_value)
               end as value
        from raw
      ),
      pending as (
        select distinct on (candidate.lead_id, candidate.kind, candidate.value) candidate.*
        from canonical candidate
        where candidate.value is not null
          and not exists (
            select 1 from public.crm_lead_identities identity_row
            where candidate.kind = 'phone_br' and identity_row.empresa_id = p_empresa_id
              and identity_row.kind = 'phone_br' and identity_row.canonical_value = candidate.value
              and (identity_row.lead_id = candidate.lead_id or exists (
                select 1 from public.crm_lead_duplicate_links link
                where link.empresa_id = p_empresa_id and link.lead_id = candidate.lead_id
                  and link.canonical_lead_id = identity_row.lead_id and link.matched_on = 'phone_br'))
          )
          and not exists (
            select 1 from private.eva_customer_documents document_row
            where candidate.kind in ('cpf', 'cnpj') and document_row.empresa_id = p_empresa_id
              and document_row.kind = candidate.kind and document_row.document = candidate.value
              and (document_row.lead_id = candidate.lead_id or exists (
                select 1 from public.crm_lead_duplicate_links link
                where link.empresa_id = p_empresa_id and link.lead_id = candidate.lead_id
                  and link.canonical_lead_id = document_row.lead_id and link.matched_on = candidate.kind))
          )
        order by candidate.lead_id, candidate.kind, candidate.value, candidate.priority
      )
      select pending.lead_id, pending.kind, pending.raw_value, pending.source
      from pending
      order by pending.priority, pending.archived, pending.created_at, pending.lead_id
      limit v_limit
    loop
      v_result := private.eva_customer_identity_attach(p_empresa_id, v_row.lead_id, v_row.kind, v_row.raw_value, v_row.source);
      v_processed := v_processed + 1;
      v_key := v_row.kind || '.' || (v_result->>'status');
      v_counts := jsonb_set(v_counts, array[v_key], to_jsonb(coalesce((v_counts->>v_key)::integer, 0) + 1));
    end loop;

    if not coalesce(p_apply, false) then
      raise exception using errcode = 'EVPRV', message = 'eva_customer_identity_backfill_preview';
    end if;
  exception when sqlstate 'EVPRV' then
    null;
  end;

  return jsonb_build_object(
    'empresaId', p_empresa_id,
    'mode', case when coalesce(p_apply, false) then 'apply' else 'preview' end,
    'processed', v_processed,
    'counts', v_counts,
    'moreRemaining', v_processed = v_limit,
    'deleted', 0,
    'externalEffects', false
  );
end;
$$;
revoke all on function private.eva_customer_identity_backfill_20261021(uuid, boolean, integer)
  from public, anon, authenticated;
grant execute on function private.eva_customer_identity_backfill_20261021(uuid, boolean, integer)
  to service_role;

-- ── 8. A ficha mostra também os vínculos de duplicidade ──────────────────────────────────
-- Same signature, still SECURITY INVOKER and without schema private (authenticated has no
-- USAGE there): crm_leads and crm_lead_duplicate_links RLS keep filtering the rows.
create or replace function public.crm_find_lead_duplicates(p_lead_id uuid)
returns table (
  lead_id uuid,
  contact_name text,
  contact_number text,
  primary_email text,
  matched_on text[]
)
language sql
stable
security invoker
set search_path = pg_catalog, public
as $$
  with target as (
    select lead.*,
           regexp_replace(coalesce(lead.contact_number, ''), '[^0-9]', '', 'g') as normalized_phone,
           lower(btrim(coalesce(lead.primary_email, ''))) as normalized_email
    from public.crm_leads lead
    where lead.id = p_lead_id
      and (select auth.uid()) is not null
  )
  select candidate.id,
         candidate.contact_name,
         candidate.contact_number,
         candidate.primary_email,
         array_remove(array[
           case when target.normalized_phone <> ''
                     and regexp_replace(coalesce(candidate.contact_number, ''), '[^0-9]', '', 'g') = target.normalized_phone
                then 'phone' end,
           case when target.normalized_email <> ''
                     and lower(btrim(coalesce(candidate.primary_email, ''))) = target.normalized_email
                then 'email' end
         ], null)::text[] || coalesce(links.kinds, '{}'::text[])
  from target
  join public.crm_leads candidate
    on candidate.empresa_id = target.empresa_id
   and candidate.id <> target.id
  left join (
    select case when link.lead_id = target.id then link.canonical_lead_id else link.lead_id end as partner_id,
           array_agg(distinct link.matched_on order by link.matched_on) as kinds
    from target
    join public.crm_lead_duplicate_links link
      on link.empresa_id = target.empresa_id
     and link.status <> 'REJECTED'
     and (link.lead_id = target.id or link.canonical_lead_id = target.id)
    group by 1
  ) links on links.partner_id = candidate.id
  where (
      target.normalized_phone <> ''
      and regexp_replace(coalesce(candidate.contact_number, ''), '[^0-9]', '', 'g') = target.normalized_phone
    ) or (
      target.normalized_email <> ''
      and lower(btrim(coalesce(candidate.primary_email, ''))) = target.normalized_email
    ) or links.partner_id is not null
  order by candidate.updated_at desc, candidate.id
  limit 25
$$;
revoke all on function public.crm_find_lead_duplicates(uuid) from public, anon;
grant execute on function public.crm_find_lead_duplicates(uuid) to authenticated, service_role;

commit;
