-- API MobiMedical: vidas de empresas parceiras pela API Yatta (trem eva_trem_gestor_api_20261107).
-- Depende de: 20261023144501 (ponte de vidas), 20261028520000 (celular), 20261031230000
-- (autorização do pós-pago), 20261110310000 e 20261110311000 (Gestor de API e tokens).
--
-- Por que o banco precisa mudar:
-- * eva_patient_postpaid_life_add e _remove exigem auth.uid() do comprador. A API não tem esse
--   usuário, então não dá para chamá-las com service_role.
-- * eva_api_clients.empresa_id é o tenant (a empresa da Diretoria, MobiMedical), e não a empresa
--   cliente. Empresa pós-paga é um CONTRATO dentro do tenant. Recortar só por empresa_id deixaria
--   um parceiro ver as vidas de outro parceiro. O recorte real é o vínculo parceiro -> contrato
--   (eva_api_mm_companies), criado só pelo dono C-Level, como em admin_set_sg_lives_link.
--
-- Decisões do dono (07/11/2026):
-- * Elegível é só quem está active.
-- * Nascimento e e-mail não são pedidos nem guardados: o paciente completa o cadastro no portal.
-- * Cancelar vida não reduz a fatura: ela segue monthly_amount_cents do contrato.
-- * O vínculo é do parceiro, e sobrevive à troca de credencial.
-- * Todas as vidas do contrato aparecem, mascaradas. As do portal são só leitura pela API.
--
-- O que é reaproveitado, sem duplicar regra:
-- * Roster, limite de vidas, adoção de CPF do portal, remoção e fim do benefício:
--   private.sg_lives_apply_one, com um link de private.sg_lives_links (tenant_slug 'yatta-api').
-- * Autorização do pós-pago: gatilho do roster (20261031230000).
-- * CPF e celular: private.eva_dependente_contato_check.
-- * Status financeiro: private.eva_patient_plan_financial_state.
-- * Provisionamento clínico: nada novo. A pessoa entra no portal, o claim existente vincula, e o
--   consentimento do P.A. provisiona na LSX. A reconciliação existente inativa.
-- * Preço: nenhum. A fatura segue monthly_amount_cents do contrato.
--
-- Só aditiva. Sem chamada a provedor, sem cobrança, sem backfill.

begin;

-- Empresa da API = vínculo auditado de um parceiro a um contrato pós-pago.
create table private.eva_api_mm_companies (
  id uuid primary key default gen_random_uuid(),
  partner_id uuid not null references private.eva_api_partners(id),
  sg_link_id uuid not null unique references private.sg_lives_links(id),
  external_id text not null check (char_length(btrim(external_id)) between 1 and 120),
  created_by uuid not null references auth.users(id),
  created_at timestamptz not null default now(),
  unique (partner_id, external_id)
);

-- O que o contrato pede e o roster não guarda. id = private.sg_lives.id = lifeId público.
-- Nascimento e e-mail não são guardados (minimização, decisão do dono).
create table private.eva_api_mm_lives (
  sg_life_id uuid primary key references private.sg_lives(id),
  company_id uuid not null references private.eva_api_mm_companies(id),
  external_id text not null check (char_length(btrim(external_id)) between 1 and 120),
  full_name text not null check (char_length(btrim(full_name)) between 3 and 200),
  created_at timestamptz not null default now(),
  cancelled_at timestamptz,
  cancel_reason text check (
    cancel_reason in ('terminated', 'contract_ended', 'partner_request', 'other'))
);
create unique index eva_api_mm_lives_external_uq
  on private.eva_api_mm_lives (company_id, external_id) where cancelled_at is null;
create index eva_api_mm_lives_page_idx on private.eva_api_mm_lives (company_id, created_at, sg_life_id);
create index if not exists sg_lives_cpf_sha256_idx
  on private.sg_lives (cpf_sha256) where cpf_sha256 is not null;

-- Serve às outras APIs da Yatta. Guarda só escrita bem-sucedida: recusa não consome a chave.
create table private.eva_api_idempotency (
  api_client_id uuid not null references private.eva_api_clients(id),
  idempotency_key text not null,
  request_hash text not null check (request_hash ~ '^[0-9a-f]{64}$'),
  response jsonb not null,
  created_at timestamptz not null default now(),
  expires_at timestamptz not null default (now() + interval '24 hours'),
  primary key (api_client_id, idempotency_key)
);
create index eva_api_idempotency_expiry_idx on private.eva_api_idempotency (expires_at);

alter table private.eva_api_mm_companies enable row level security;
alter table private.eva_api_mm_lives enable row level security;
alter table private.eva_api_idempotency enable row level security;
revoke all on private.eva_api_mm_companies, private.eva_api_mm_lives, private.eva_api_idempotency
  from public, anon, authenticated, service_role;
create policy eva_api_mm_companies_no_direct_access on private.eva_api_mm_companies
  for all using (false) with check (false);
create policy eva_api_mm_lives_no_direct_access on private.eva_api_mm_lives
  for all using (false) with check (false);
create policy eva_api_idempotency_no_direct_access on private.eva_api_idempotency
  for all using (false) with check (false);

-- O vínculo só vale para credencial de produção do parceiro dono, no tenant dela, com link e empresa
-- ativos. Credencial sandbox nunca toca contrato real.
create function private.eva_api_mm_link(p_api_client_id uuid, p_empresa_id uuid, p_company_id uuid)
returns private.sg_lives_links language sql stable security definer set search_path = '' as $$
  select link.*
  from private.eva_api_mm_companies co
  join private.eva_api_clients cl on cl.partner_id = co.partner_id
    and cl.id = p_api_client_id and cl.empresa_id = p_empresa_id and cl.environment = 'production'
  join private.sg_lives_links link on link.id = co.sg_link_id
    and link.enabled and link.empresa_id = p_empresa_id
  join public.crm_empresas e on e.id = link.empresa_id and e.active
  where co.id = p_company_id;
$$;
revoke all on function private.eva_api_mm_link(uuid, uuid, uuid)
  from public, anon, authenticated, service_role;

-- Status público, sempre derivado do estado financeiro da EVA. Plano próprio da pessoa não é
-- revelado ao parceiro: sem postpaidLifeId desta vida, ela segue "provisioning".
create function private.eva_api_mm_postpaid_status(p_postpaid_id uuid)
returns text language plpgsql stable security definer set search_path = '' as $$
declare
  pl private.eva_finance_postpaid_lives;
  st jsonb;
begin
  select * into pl from private.eva_finance_postpaid_lives where id = p_postpaid_id;
  if pl.id is null or pl.removed_at is not null then return 'cancelled'; end if;
  if pl.claimed_user_id is null then return 'provisioning'; end if;
  st := private.eva_patient_plan_financial_state(pl.empresa_id, pl.product_id, pl.beneficiary_client_id);
  if st ->> 'postpaidLifeId' is distinct from pl.id::text then return 'provisioning'; end if;
  return case
    when st ->> 'financialStatus' = 'PAGANTE' then 'active'
    when st ->> 'financialStatus' = 'ATRASADO' then 'suspended'
    when st ->> 'postpaidReason' = 'IDENTITY_MISMATCH' then 'failed'
    else 'cancelled'
  end;
end;
$$;
revoke all on function private.eva_api_mm_postpaid_status(uuid)
  from public, anon, authenticated, service_role;

create function private.eva_api_mm_life_status(p_life_id uuid)
returns text language sql stable security definer set search_path = '' as $$
  select case when s.status <> 'ACTIVE' or s.postpaid_life_id is null then 'cancelled'
    else private.eva_api_mm_postpaid_status(s.postpaid_life_id) end
  from private.sg_lives s where s.id = p_life_id;
$$;
revoke all on function private.eva_api_mm_life_status(uuid)
  from public, anon, authenticated, service_role;

-- Formato que a Edge espera. cpfHint são 2 dígitos; a Edge monta a máscara.
create function private.eva_api_mm_life_json(p_life_id uuid)
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'id', l.sg_life_id,
    'companyId', l.company_id,
    'externalId', l.external_id,
    'fullName', l.full_name,
    'cpfHint', s.cpf_hint,
    'status', private.eva_api_mm_life_status(s.id),
    'source', 'api',
    'activatedAt', pl.claimed_at,
    'createdAt', l.created_at)
  from private.eva_api_mm_lives l
  join private.sg_lives s on s.id = l.sg_life_id
  left join private.eva_finance_postpaid_lives pl on pl.id = s.postpaid_life_id
  where l.sg_life_id = p_life_id;
$$;
revoke all on function private.eva_api_mm_life_json(uuid)
  from public, anon, authenticated, service_role;

-- Todas as vidas do contrato: as criadas pela API e as cadastradas no portal. Vida do portal não
-- tem nome nem identificador do parceiro, e o CPF sai só com a dica de 2 dígitos.
create function private.eva_api_mm_contract_lives(p_company_id uuid)
returns table (id uuid, created_at timestamptz, external_id text, status text, cpf_sha256 text, life jsonb)
language sql stable security definer set search_path = '' as $$
  select l.sg_life_id, l.created_at, l.external_id, private.eva_api_mm_life_status(l.sg_life_id),
    s.cpf_sha256, private.eva_api_mm_life_json(l.sg_life_id)
  from private.eva_api_mm_lives l
  join private.sg_lives s on s.id = l.sg_life_id
  where l.company_id = p_company_id
  union all
  select pl.id, pl.added_at, null, private.eva_api_mm_postpaid_status(pl.id), pl.cpf_sha256,
    jsonb_build_object(
      'id', pl.id,
      'companyId', p_company_id,
      'externalId', null,
      'fullName', null,
      'cpfHint', pl.cpf_hint,
      'status', private.eva_api_mm_postpaid_status(pl.id),
      'source', 'portal',
      'activatedAt', pl.claimed_at,
      'createdAt', pl.added_at)
  from private.eva_api_mm_companies co
  join private.sg_lives_links link on link.id = co.sg_link_id
  join private.eva_finance_postpaid_lives pl on pl.contract_id = link.contract_id
  where co.id = p_company_id
    -- Some a linha do portal que é a mesma pessoa de uma vida da API. Depois do cancelamento o
    -- roster zera postpaid_life_id, então a linha removida é casada por CPF e contrato.
    and not exists (
      select 1 from private.sg_lives s
      join private.eva_api_mm_lives l on l.sg_life_id = s.id
      where s.postpaid_life_id = pl.id
        or (pl.removed_at is not null and s.contract_id = link.contract_id
            and s.cpf_sha256 = pl.cpf_sha256));
$$;
revoke all on function private.eva_api_mm_contract_lives(uuid)
  from public, anon, authenticated, service_role;

-- Devolve {replayed:true,life}, {error:'idempotency_conflict'} ou null quando a chave é nova.
-- A trava vale até o fim da transação: duas chamadas iguais ao mesmo tempo viram replay.
create function private.eva_api_idempotency_begin(p_api_client_id uuid, p_key text, p_hash text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  prior private.eva_api_idempotency;
begin
  perform pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended('api-idempotency:' || p_api_client_id::text || ':' || p_key, 0));
  delete from private.eva_api_idempotency
    where api_client_id = p_api_client_id and expires_at <= now();
  select * into prior from private.eva_api_idempotency
    where api_client_id = p_api_client_id and idempotency_key = p_key;
  if prior.api_client_id is null then return null; end if;
  if prior.request_hash <> p_hash then
    return jsonb_build_object('error', 'idempotency_conflict');
  end if;
  return jsonb_build_object('life', prior.response, 'replayed', true);
end;
$$;
revoke all on function private.eva_api_idempotency_begin(uuid, text, text)
  from public, anon, authenticated, service_role;

-- SECURITY DEFINER (justificativa): tabelas em private sem GRANT. Só a Edge chama, com
-- service_role, e o recorte vem do token validado por eva_api_token_introspect.
create function public.eva_api_mm_lives_list(
  p_api_client_id uuid,
  p_empresa_id uuid,
  p_company_id uuid,
  p_limit integer,
  p_cursor uuid,
  p_status text,
  p_external_id text
)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  link private.sg_lives_links := private.eva_api_mm_link(p_api_client_id, p_empresa_id, p_company_id);
  v_limit integer := least(greatest(coalesce(p_limit, 50), 1), 200);
  rows jsonb;
  total integer;
begin
  if link.id is null then return jsonb_build_object('error', 'company_not_found'); end if;
  with lives as (
    select * from private.eva_api_mm_contract_lives(p_company_id)
  ), page as (
    select l.life, l.created_at, l.id
    from lives l
    where (p_external_id is null or l.external_id = p_external_id)
      and (p_status is null or l.status = p_status)
      and (p_cursor is null or (l.created_at, l.id) > (
        select c.created_at, c.id from lives c where c.id = p_cursor))
    order by l.created_at, l.id
    limit v_limit + 1
  )
  select coalesce(jsonb_agg(life order by created_at, id), '[]'::jsonb), count(*)
    into rows, total from page;
  if total > v_limit then rows := rows - v_limit; end if;
  return jsonb_build_object('data', rows, 'page', jsonb_build_object(
    'hasMore', total > v_limit,
    'nextCursor', case when total > v_limit then rows -> (v_limit - 1) ->> 'id' end));
end;
$$;

-- SECURITY DEFINER (justificativa): igual a eva_api_mm_lives_list.
create function public.eva_api_mm_life_get(p_api_client_id uuid, p_empresa_id uuid, p_life_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_life jsonb;
begin
  select h.life into v_life
  from private.eva_api_clients cl
  join private.eva_api_mm_companies co on co.partner_id = cl.partner_id
  cross join lateral private.eva_api_mm_contract_lives(co.id) h
  where cl.id = p_api_client_id and h.id = p_life_id
    and (private.eva_api_mm_link(p_api_client_id, p_empresa_id, co.id)).id is not null
  limit 1;
  if v_life is null then return jsonb_build_object('error', 'life_not_found'); end if;
  return jsonb_build_object('life', v_life);
end;
$$;

-- SECURITY DEFINER (justificativa): grava no roster privado. Fora do portal não existe
-- auth.uid(): o responsável pela linha é quem aprovou o vínculo (link.approved_by).
create function public.eva_api_mm_life_add(
  p_api_client_id uuid,
  p_empresa_id uuid,
  p_company_id uuid,
  p_idempotency_key text,
  p_request_hash text,
  p_external_id text,
  p_full_name text,
  p_cpf text,
  p_phone text
)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  link private.sg_lives_links := private.eva_api_mm_link(p_api_client_id, p_empresa_id, p_company_id);
  prior jsonb;
  contact jsonb;
  v_ext text := gen_random_uuid()::text;
  s private.sg_lives;
  v_life jsonb;
  v_error text;
begin
  if link.id is null then return jsonb_build_object('error', 'company_not_found'); end if;
  prior := private.eva_api_idempotency_begin(p_api_client_id, p_idempotency_key, p_request_hash);
  if prior is not null then return prior; end if;

  contact := private.eva_dependente_contato_check(p_cpf, p_phone);
  if not (contact ->> 'ok')::boolean then
    return jsonb_build_object('error', case contact ->> 'codigo'
      when 'patient_dependent_cpf_invalid' then 'cpf_invalid' else 'phone_invalid' end);
  end if;

  -- Mesma ordem de travas de sg_apply_telemedicine_lives.
  perform 1 from private.sg_lives_links where id = link.id for update;
  perform 1 from public.eva_finance_contracts where id = link.contract_id for update;
  if not private.eva_finance_postpaid_lives_open(link.contract_id) then
    return jsonb_build_object('error', 'lives_closed');
  end if;
  if exists (select 1 from private.eva_api_mm_lives l
      where l.company_id = p_company_id and l.external_id = p_external_id and l.cancelled_at is null) then
    return jsonb_build_object('error', 'life_already_active');
  end if;

  begin
    perform private.sg_lives_apply_one(link, jsonb_build_object(
      'external_life_id', v_ext, 'action', 'ACTIVATE', 'role', 'HOLDER', 'cpf', contact ->> 'cpf'));
  exception
    when sqlstate 'P0001' then
      v_error := case sqlerrm
        when 'lives_full' then 'lives_full'
        when 'cpf_in_use' then 'life_already_active'
        when 'cpf_invalid' then 'cpf_invalid'
      end;
      if v_error is null then raise; end if;
    when unique_violation then
      v_error := 'life_already_active';
    when sqlstate '42501' then
      -- postpaid_authorization_required: autorização revogada ou vencida.
      v_error := 'lives_closed';
  end;
  if v_error is not null then return jsonb_build_object('error', v_error); end if;

  select * into strict s from private.sg_lives
    where link_id = link.id and external_life_id = v_ext;
  update private.eva_finance_postpaid_lives set phone_e164 = contact ->> 'telefone'
    where id = s.postpaid_life_id;
  insert into private.sg_lives_events (link_id, sg_life_id, external_life_id, action, result)
  values (link.id, s.id, v_ext, 'ACTIVATE', 'ACTIVATED');
  insert into private.eva_api_mm_lives (sg_life_id, company_id, external_id, full_name)
  values (s.id, p_company_id, p_external_id, p_full_name);

  v_life := private.eva_api_mm_life_json(s.id);
  insert into private.eva_api_idempotency (api_client_id, idempotency_key, request_hash, response)
  values (p_api_client_id, p_idempotency_key, p_request_hash, v_life);
  return jsonb_build_object('life', v_life);
end;
$$;

-- SECURITY DEFINER (justificativa): igual a eva_api_mm_life_add. Corta o acesso na hora, como a
-- remoção do portal, e funciona mesmo com o contrato fechado para novas vidas.
create function public.eva_api_mm_life_cancel(
  p_api_client_id uuid,
  p_empresa_id uuid,
  p_life_id uuid,
  p_idempotency_key text,
  p_request_hash text,
  p_reason_code text
)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  l private.eva_api_mm_lives;
  link private.sg_lives_links;
  s private.sg_lives;
  prior jsonb;
  v_life jsonb;
begin
  select * into l from private.eva_api_mm_lives where sg_life_id = p_life_id;
  if l.sg_life_id is not null then
    link := private.eva_api_mm_link(p_api_client_id, p_empresa_id, l.company_id);
  end if;
  if link.id is null then return jsonb_build_object('error', 'life_not_found'); end if;
  prior := private.eva_api_idempotency_begin(p_api_client_id, p_idempotency_key, p_request_hash);
  if prior is not null then return prior; end if;

  perform 1 from private.sg_lives_links where id = link.id for update;
  perform 1 from public.eva_finance_contracts where id = link.contract_id for update;
  select * into l from private.eva_api_mm_lives where sg_life_id = p_life_id for update;
  if l.cancelled_at is not null then
    return jsonb_build_object('error', 'life_already_cancelled');
  end if;

  select * into strict s from private.sg_lives where id = p_life_id;
  perform private.sg_lives_apply_one(link, jsonb_build_object(
    'external_life_id', s.external_life_id, 'action', 'INACTIVATE'));
  insert into private.sg_lives_events (link_id, sg_life_id, external_life_id, action, result)
  values (link.id, s.id, s.external_life_id, 'INACTIVATE', 'INACTIVATED');
  update private.eva_api_mm_lives set cancelled_at = now(), cancel_reason = p_reason_code
    where sg_life_id = p_life_id;

  v_life := private.eva_api_mm_life_json(p_life_id);
  insert into private.eva_api_idempotency (api_client_id, idempotency_key, request_hash, response)
  values (p_api_client_id, p_idempotency_key, p_request_hash, v_life);
  return jsonb_build_object('life', v_life);
end;
$$;

-- SECURITY DEFINER (justificativa): igual a eva_api_mm_lives_list. Só olha vidas das empresas
-- deste parceiro: CPF de outra conta responde igual a CPF desconhecido.
create function public.eva_api_mm_eligibility_check(
  p_api_client_id uuid,
  p_empresa_id uuid,
  p_cpf text
)
returns jsonb language sql stable security definer set search_path = '' as $$
  with found as (
    select h.id as life_id, h.status, h.created_at
    from private.eva_api_clients cl
    join private.eva_api_mm_companies co on co.partner_id = cl.partner_id
    cross join lateral private.eva_api_mm_contract_lives(co.id) h
    where cl.id = p_api_client_id
      and (private.eva_api_mm_link(p_api_client_id, p_empresa_id, co.id)).id is not null
      and h.cpf_sha256 = encode(extensions.digest(p_cpf, 'sha256'), 'hex')
  ), best as (
    select * from found
    order by array_position(array['active','suspended','provisioning','failed','cancelled'], status),
      created_at desc
    limit 1
  )
  select coalesce(
    (select jsonb_build_object('eligible', status = 'active', 'lifeId', life_id, 'status', status)
       from best),
    jsonb_build_object('eligible', false, 'lifeId', null, 'status', null));
$$;

-- SECURITY DEFINER (justificativa): grava em private. admin_set_sg_lives_link exige o dono
-- C-Level e registra o motivo; aqui só se confere que parceiro e contrato são do mesmo tenant
-- e que um contrato não fica com dois parceiros.
create function public.eva_api_mm_company_link(
  p_api_client_id uuid,
  p_contract_id uuid,
  p_external_id text,
  p_enabled boolean,
  p_reason text
)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_client private.eva_api_clients;
  v_tenant uuid;
  v_company private.eva_api_mm_companies;
  v_org uuid;
  v_link uuid;
begin
  -- Gate antes de qualquer leitura: quem não é dono C-Level não descobre se parceiro ou contrato existem.
  if auth.uid() is null or not private.eva_is_c_level_owner(auth.uid()) then
    raise exception 'sg_lives_admin_required' using errcode = '42501';
  end if;
  select * into v_client from private.eva_api_clients where id = p_api_client_id;
  select empresa_id into v_tenant from public.eva_finance_contracts where id = p_contract_id;
  if v_client.id is null or v_tenant is null or v_client.empresa_id <> v_tenant then
    raise exception 'api_mm_company_tenant_mismatch' using errcode = '23503';
  end if;
  -- Trava o contrato: duas chamadas simultâneas não deixam o mesmo contrato com dois parceiros.
  perform 1 from public.eva_finance_contracts where id = p_contract_id for update;
  if exists (select 1 from private.eva_api_mm_companies co
      join private.sg_lives_links link on link.id = co.sg_link_id
      where link.contract_id = p_contract_id and co.partner_id <> v_client.partner_id) then
    raise exception 'api_mm_company_contract_taken' using errcode = '23505';
  end if;
  select * into v_company from private.eva_api_mm_companies
    where partner_id = v_client.partner_id and external_id = btrim(p_external_id);
  if v_company.id is not null then
    select organization_id into v_org from private.sg_lives_links where id = v_company.sg_link_id;
  else
    v_org := gen_random_uuid();
  end if;
  v_link := public.admin_set_sg_lives_link('yatta-api', v_org, p_contract_id, p_enabled, p_reason);
  if v_company.id is not null then return v_company.id; end if;
  insert into private.eva_api_mm_companies (partner_id, sg_link_id, external_id, created_by)
  values (v_client.partner_id, v_link, btrim(p_external_id), auth.uid())
  returning * into v_company;
  return v_company.id;
end;
$$;

revoke all on function public.eva_api_mm_lives_list(uuid, uuid, uuid, integer, uuid, text, text)
  from public, anon, authenticated;
revoke all on function public.eva_api_mm_life_get(uuid, uuid, uuid) from public, anon, authenticated;
revoke all on function public.eva_api_mm_life_add(uuid, uuid, uuid, text, text, text, text, text, text)
  from public, anon, authenticated;
revoke all on function public.eva_api_mm_life_cancel(uuid, uuid, uuid, text, text, text)
  from public, anon, authenticated;
revoke all on function public.eva_api_mm_eligibility_check(uuid, uuid, text)
  from public, anon, authenticated;
revoke all on function public.eva_api_mm_company_link(uuid, uuid, text, boolean, text)
  from public, anon;

grant execute on function public.eva_api_mm_lives_list(uuid, uuid, uuid, integer, uuid, text, text)
  to service_role;
grant execute on function public.eva_api_mm_life_get(uuid, uuid, uuid) to service_role;
grant execute on function public.eva_api_mm_life_add(uuid, uuid, uuid, text, text, text, text, text, text)
  to service_role;
grant execute on function public.eva_api_mm_life_cancel(uuid, uuid, uuid, text, text, text)
  to service_role;
grant execute on function public.eva_api_mm_eligibility_check(uuid, uuid, text) to service_role;
grant execute on function public.eva_api_mm_company_link(uuid, uuid, text, boolean, text)
  to authenticated;

notify pgrst, 'reload schema';
commit;
