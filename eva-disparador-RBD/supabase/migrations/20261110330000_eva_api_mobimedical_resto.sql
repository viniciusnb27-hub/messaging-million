-- API MobiMedical, resto (trem 2, frente B): empresas, suspender e reativar, lotes, uso e faturas.
-- Depende de 20261110312000 (vidas da API). Só aditiva; sem chamada a provedor, cobrança ou backfill.
--
-- Decisões de desenho:
-- * Empresas: leitura do vínculo parceiro-contrato (eva_api_mm_companies). Nada é criado aqui.
-- * Suspender = tirar a vida do roster pós-pago (sg_lives_apply_one INACTIVATE), que corta o acesso
--   como o cancelamento, mas guarda suspended_at para a vida seguir listada como "suspended" e
--   poder voltar. Reativar precisa do CPF no corpo: a API nunca guarda o CPF, só o hash, e
--   sg_lives_apply_one ACTIVATE exige os dígitos. O CPF informado é conferido contra o hash.
-- * Lote: processado dentro da própria chamada, no máximo 100 itens, só "create". Nada fica
--   pendente, então o CPF nunca é gravado. Cada item tem resultado próprio.
-- * Uso e faturas: só leitura do financeiro existente. A fatura segue monthly_amount_cents do
--   contrato (cancelar vida não a reduz). careSessions fica nulo: a API não trafega dado clínico.
-- * Link de acesso: NÃO implementado aqui. O fluxo existente de primeiro acesso nasce de uma
--   conversa de WhatsApp (challenge ligado a conversa, mensagem, agente e aparelho) e não pode ser
--   emitido pela API sem criar envio ou fluxo novo. Depende de decisão do dono.
--

begin;

alter table private.eva_api_mm_lives
  add column suspended_at timestamptz,
  add column suspend_reason text check (
    suspend_reason in ('terminated', 'contract_ended', 'partner_request', 'other'));

create table private.eva_api_mm_batches (
  id uuid primary key default gen_random_uuid(),
  company_id uuid not null references private.eva_api_mm_companies(id),
  api_client_id uuid not null references private.eva_api_clients(id),
  operation text not null check (operation = 'create'),
  status text not null check (status in ('queued', 'processing', 'completed')),
  total integer not null check (total between 1 and 100),
  succeeded integer not null default 0,
  failed integer not null default 0,
  errors jsonb not null default '[]'::jsonb,
  created_at timestamptz not null default now()
);
create index eva_api_mm_batches_company_idx on private.eva_api_mm_batches (company_id, created_at);
alter table private.eva_api_mm_batches enable row level security;
revoke all on private.eva_api_mm_batches from public, anon, authenticated, service_role;
create policy eva_api_mm_batches_no_direct_access on private.eva_api_mm_batches
  for all using (false) with check (false);

-- Status público: vida suspensa pelo parceiro aparece "suspended" mesmo com o roster esvaziado.
create or replace function private.eva_api_mm_life_status(p_life_id uuid)
returns text language sql stable security definer set search_path = '' as $$
  select case
    when l.sg_life_id is not null and l.cancelled_at is null and l.suspended_at is not null
      then 'suspended'
    when s.status <> 'ACTIVE' or s.postpaid_life_id is null then 'cancelled'
    else private.eva_api_mm_postpaid_status(s.postpaid_life_id) end
  from private.sg_lives s
  left join private.eva_api_mm_lives l on l.sg_life_id = s.id
  where s.id = p_life_id;
$$;
revoke all on function private.eva_api_mm_life_status(uuid)
  from public, anon, authenticated, service_role;

create or replace function private.eva_api_mm_contract_lives(p_company_id uuid)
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
    and not exists (
      select 1 from private.sg_lives s
      join private.eva_api_mm_lives l on l.sg_life_id = s.id
      where s.postpaid_life_id = pl.id
        or (pl.removed_at is not null and s.contract_id = link.contract_id
            and s.cpf_sha256 = pl.cpf_sha256));
$$;
revoke all on function private.eva_api_mm_contract_lives(uuid)
  from public, anon, authenticated, service_role;

-- Empresa no formato que a Edge espera. O CNPJ sai mascarado.
create function private.eva_api_mm_company_json(p_company_id uuid)
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'id', co.id,
    'externalId', co.external_id,
    'legalName', cu.legal_name,
    'cnpjMasked', case when regexp_replace(coalesce(cu.document, ''), '\D', '', 'g') ~ '^\d{14}$' then
      substr(regexp_replace(cu.document, '\D', '', 'g'), 1, 2) || '.***.***/'
        || substr(regexp_replace(cu.document, '\D', '', 'g'), 9, 4) || '-'
        || substr(regexp_replace(cu.document, '\D', '', 'g'), 13, 2) end,
    'contractedLives', c.lives_count,
    'activeLives', (select count(*) from private.eva_finance_postpaid_lives pl
      where pl.contract_id = c.id and pl.removed_at is null),
    'pricePerLifeCents', case when c.lives_count > 0
      then round(c.monthly_amount_cents::numeric / c.lives_count)::bigint else 0 end,
    'status', case
      when c.status in ('cancelled', 'completed') or c.cancelled_at is not null then 'cancelled'
      when c.status = 'suspended' then 'suspended'
      else 'active' end,
    'createdAt', co.created_at)
  from private.eva_api_mm_companies co
  join private.sg_lives_links link on link.id = co.sg_link_id
  join public.eva_finance_contracts c on c.id = link.contract_id
  join public.eva_finance_customers cu on cu.id = c.customer_id
  where co.id = p_company_id;
$$;
revoke all on function private.eva_api_mm_company_json(uuid)
  from public, anon, authenticated, service_role;

-- SECURITY DEFINER (justificativa): tabelas em private sem GRANT. Só a Edge chama, com
-- service_role; o recorte vem do token validado e do vínculo do parceiro.
create function public.eva_api_mm_companies_list(
  p_api_client_id uuid,
  p_empresa_id uuid,
  p_limit integer,
  p_cursor uuid
)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_limit integer := least(greatest(coalesce(p_limit, 50), 1), 200);
  rows jsonb;
  total integer;
begin
  with mine as (
    select co.id, co.created_at
    from private.eva_api_clients cl
    join private.eva_api_mm_companies co on co.partner_id = cl.partner_id
    where cl.id = p_api_client_id and cl.empresa_id = p_empresa_id
      and (private.eva_api_mm_link(p_api_client_id, p_empresa_id, co.id)).id is not null
  ), page as (
    select m.id, m.created_at from mine m
    where p_cursor is null or (m.created_at, m.id) > (
      select c.created_at, c.id from mine c where c.id = p_cursor)
    order by m.created_at, m.id
    limit v_limit + 1
  )
  select coalesce(jsonb_agg(private.eva_api_mm_company_json(id) order by created_at, id), '[]'::jsonb),
    count(*) into rows, total from page;
  if total > v_limit then rows := rows - v_limit; end if;
  return jsonb_build_object('data', rows, 'page', jsonb_build_object(
    'hasMore', total > v_limit,
    'nextCursor', case when total > v_limit then rows -> (v_limit - 1) ->> 'id' end));
end;
$$;

-- SECURITY DEFINER (justificativa): igual a eva_api_mm_companies_list.
create function public.eva_api_mm_company_get(
  p_api_client_id uuid, p_empresa_id uuid, p_company_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  if (private.eva_api_mm_link(p_api_client_id, p_empresa_id, p_company_id)).id is null then
    return jsonb_build_object('error', 'company_not_found');
  end if;
  return jsonb_build_object('company', private.eva_api_mm_company_json(p_company_id));
end;
$$;

-- Inclusão de uma vida sem idempotência de requisição nem trava de contrato: quem chama já travou.
-- Mesma regra de eva_api_mm_life_add. Devolve {life} ou {error}.
create function private.eva_api_mm_life_add_core(
  p_link private.sg_lives_links,
  p_company_id uuid,
  p_external_id text,
  p_full_name text,
  p_cpf text,
  p_phone text
)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  contact jsonb;
  v_ext text := gen_random_uuid()::text;
  s private.sg_lives;
  v_error text;
begin
  contact := private.eva_dependente_contato_check(p_cpf, p_phone);
  if not (contact ->> 'ok')::boolean then
    return jsonb_build_object('error', case contact ->> 'codigo'
      when 'patient_dependent_cpf_invalid' then 'cpf_invalid' else 'phone_invalid' end);
  end if;
  if not private.eva_finance_postpaid_lives_open(p_link.contract_id) then
    return jsonb_build_object('error', 'lives_closed');
  end if;
  if exists (select 1 from private.eva_api_mm_lives l
      where l.company_id = p_company_id and l.external_id = p_external_id and l.cancelled_at is null) then
    return jsonb_build_object('error', 'life_already_active');
  end if;
  begin
    perform private.sg_lives_apply_one(p_link, jsonb_build_object(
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
      v_error := 'lives_closed';
  end;
  if v_error is not null then return jsonb_build_object('error', v_error); end if;

  select * into strict s from private.sg_lives
    where link_id = p_link.id and external_life_id = v_ext;
  update private.eva_finance_postpaid_lives set phone_e164 = contact ->> 'telefone'
    where id = s.postpaid_life_id;
  insert into private.sg_lives_events (link_id, sg_life_id, external_life_id, action, result)
  values (p_link.id, s.id, v_ext, 'ACTIVATE', 'ACTIVATED');
  insert into private.eva_api_mm_lives (sg_life_id, company_id, external_id, full_name)
  values (s.id, p_company_id, p_external_id, p_full_name);
  return jsonb_build_object('life', private.eva_api_mm_life_json(s.id));
end;
$$;
revoke all on function private.eva_api_mm_life_add_core(private.sg_lives_links, uuid, text, text, text, text)
  from public, anon, authenticated, service_role;

-- SECURITY DEFINER (justificativa): grava no roster privado, como eva_api_mm_life_add.
-- Suspende: corta o acesso (sai do roster) e guarda suspended_at. Reativar volta com o CPF.
create function public.eva_api_mm_life_suspend(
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
  if l.cancelled_at is not null then return jsonb_build_object('error', 'life_already_cancelled'); end if;
  if l.suspended_at is not null then return jsonb_build_object('error', 'life_already_suspended'); end if;

  select * into strict s from private.sg_lives where id = p_life_id;
  perform private.sg_lives_apply_one(link, jsonb_build_object(
    'external_life_id', s.external_life_id, 'action', 'INACTIVATE'));
  insert into private.sg_lives_events (link_id, sg_life_id, external_life_id, action, result)
  values (link.id, s.id, s.external_life_id, 'INACTIVATE', 'INACTIVATED');
  update private.eva_api_mm_lives set suspended_at = now(), suspend_reason = p_reason_code
    where sg_life_id = p_life_id;

  v_life := private.eva_api_mm_life_json(p_life_id);
  insert into private.eva_api_idempotency (api_client_id, idempotency_key, request_hash, response)
  values (p_api_client_id, p_idempotency_key, p_request_hash, v_life);
  return jsonb_build_object('life', v_life);
end;
$$;

-- SECURITY DEFINER (justificativa): igual a eva_api_mm_life_suspend. O CPF só serve para
-- conferir o hash guardado e refazer a entrada no roster; não é gravado.
create function public.eva_api_mm_life_reactivate(
  p_api_client_id uuid,
  p_empresa_id uuid,
  p_life_id uuid,
  p_idempotency_key text,
  p_request_hash text,
  p_cpf text
)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  l private.eva_api_mm_lives;
  link private.sg_lives_links;
  s private.sg_lives;
  prior jsonb;
  v_digits text := regexp_replace(coalesce(p_cpf, ''), '\D', '', 'g');
  v_phone text;
  v_error text;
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
  if l.cancelled_at is not null then return jsonb_build_object('error', 'life_already_cancelled'); end if;
  if l.suspended_at is null then return jsonb_build_object('error', 'life_not_suspended'); end if;
  select * into strict s from private.sg_lives where id = p_life_id;
  -- CPF de outra pessoa responde igual a CPF inválido.
  if v_digits !~ '^\d{11}$'
     or encode(extensions.digest(v_digits, 'sha256'), 'hex') is distinct from s.cpf_sha256 then
    return jsonb_build_object('error', 'cpf_invalid');
  end if;
  if not private.eva_finance_postpaid_lives_open(link.contract_id) then
    return jsonb_build_object('error', 'lives_closed');
  end if;

  select pl.phone_e164 into v_phone from private.eva_finance_postpaid_lives pl
    where pl.contract_id = link.contract_id and pl.cpf_sha256 = s.cpf_sha256
    order by pl.added_at desc limit 1;
  begin
    perform private.sg_lives_apply_one(link, jsonb_build_object(
      'external_life_id', s.external_life_id, 'action', 'ACTIVATE', 'role', 'HOLDER', 'cpf', v_digits));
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
      v_error := 'lives_closed';
  end;
  if v_error is not null then return jsonb_build_object('error', v_error); end if;

  select * into strict s from private.sg_lives where id = p_life_id;
  update private.eva_finance_postpaid_lives set phone_e164 = v_phone where id = s.postpaid_life_id;
  insert into private.sg_lives_events (link_id, sg_life_id, external_life_id, action, result)
  values (link.id, s.id, s.external_life_id, 'ACTIVATE', 'ACTIVATED');
  update private.eva_api_mm_lives set suspended_at = null, suspend_reason = null
    where sg_life_id = p_life_id;

  v_life := private.eva_api_mm_life_json(p_life_id);
  insert into private.eva_api_idempotency (api_client_id, idempotency_key, request_hash, response)
  values (p_api_client_id, p_idempotency_key, p_request_hash, v_life);
  return jsonb_build_object('life', v_life);
end;
$$;

-- SECURITY DEFINER (justificativa): igual a eva_api_mm_life_add. Até 100 itens, processados na
-- chamada; cada item roda em subtransação, então a falha de um não desfaz os outros. O CPF não é
-- gravado em lugar nenhum além do roster, e os erros citam só o externalId.
create function public.eva_api_mm_life_batch_create(
  p_api_client_id uuid,
  p_empresa_id uuid,
  p_company_id uuid,
  p_idempotency_key text,
  p_request_hash text,
  p_items jsonb
)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  link private.sg_lives_links := private.eva_api_mm_link(p_api_client_id, p_empresa_id, p_company_id);
  prior jsonb;
  item jsonb;
  r jsonb;
  v_ok integer := 0;
  v_errors jsonb := '[]'::jsonb;
  v_total integer;
  v_id uuid;
  v_batch jsonb;
begin
  if link.id is null then return jsonb_build_object('error', 'company_not_found'); end if;
  if jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items) not between 1 and 100 then
    return jsonb_build_object('error', 'batch_too_large');
  end if;
  prior := private.eva_api_idempotency_begin(p_api_client_id, p_idempotency_key, p_request_hash);
  if prior is not null then return prior; end if;

  v_total := jsonb_array_length(p_items);
  perform 1 from private.sg_lives_links where id = link.id for update;
  perform 1 from public.eva_finance_contracts where id = link.contract_id for update;
  for item in select * from jsonb_array_elements(p_items) loop
    begin
      r := private.eva_api_mm_life_add_core(link, p_company_id, item ->> 'externalId',
        item ->> 'fullName', item ->> 'cpf', item ->> 'phone');
    exception when others then
      r := jsonb_build_object('error', 'item_failed');
    end;
    if r ? 'error' then
      v_errors := v_errors || jsonb_build_array(jsonb_build_object(
        'externalId', item ->> 'externalId', 'code', r ->> 'error'));
    else
      v_ok := v_ok + 1;
    end if;
  end loop;

  insert into private.eva_api_mm_batches (company_id, api_client_id, operation, status, total,
    succeeded, failed, errors)
  values (p_company_id, p_api_client_id, 'create', 'completed', v_total, v_ok, v_total - v_ok, v_errors)
  returning id into v_id;
  v_batch := jsonb_build_object('id', v_id, 'status', 'completed', 'total', v_total,
    'succeeded', v_ok, 'failed', v_total - v_ok, 'errors', v_errors);
  insert into private.eva_api_idempotency (api_client_id, idempotency_key, request_hash, response)
  values (p_api_client_id, p_idempotency_key, p_request_hash, v_batch);
  return jsonb_build_object('life', v_batch);
end;
$$;

-- SECURITY DEFINER (justificativa): igual a eva_api_mm_companies_list.
create function public.eva_api_mm_life_batch_get(
  p_api_client_id uuid, p_empresa_id uuid, p_batch_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  b private.eva_api_mm_batches;
begin
  select * into b from private.eva_api_mm_batches where id = p_batch_id;
  if b.id is null or b.api_client_id <> p_api_client_id
     or (private.eva_api_mm_link(p_api_client_id, p_empresa_id, b.company_id)).id is null then
    return jsonb_build_object('error', 'batch_not_found');
  end if;
  return jsonb_build_object('batch', jsonb_build_object('id', b.id, 'status', b.status,
    'total', b.total, 'succeeded', b.succeeded, 'failed', b.failed, 'errors', b.errors));
end;
$$;

-- SECURITY DEFINER (justificativa): igual a eva_api_mm_companies_list. Só números agregados;
-- abaixo de 5 vidas o detalhe sai suprimido.
create function public.eva_api_mm_company_usage(
  p_api_client_id uuid, p_empresa_id uuid, p_company_id uuid, p_period text)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  link private.sg_lives_links := private.eva_api_mm_link(p_api_client_id, p_empresa_id, p_company_id);
  v_end timestamptz;
  v_active integer;
  v_access integer;
  v_supp boolean;
begin
  if link.id is null then return jsonb_build_object('error', 'company_not_found'); end if;
  if p_period is null or p_period !~ '^\d{4}-(0[1-9]|1[0-2])$' then
    return jsonb_build_object('error', 'period_invalid');
  end if;
  v_end := ((p_period || '-01')::date + interval '1 month') at time zone 'America/Sao_Paulo';
  select count(*), count(*) filter (where pl.claimed_at is not null and pl.claimed_at < v_end)
    into v_active, v_access
  from private.eva_finance_postpaid_lives pl
  where pl.contract_id = link.contract_id and pl.added_at < v_end
    and (pl.removed_at is null or pl.removed_at >= v_end);
  v_supp := v_active < 5;
  return jsonb_build_object('usage', jsonb_build_object(
    'period', p_period,
    'activeLives', v_active,
    'livesWithAccess', case when v_supp then null else v_access end,
    'careSessions', null,
    'suppressed', v_supp));
end;
$$;

-- SECURITY DEFINER (justificativa): igual a eva_api_mm_companies_list. Faturas do contrato,
-- vindas do financeiro existente; a API não emite nem altera nada.
create function public.eva_api_mm_company_invoices(
  p_api_client_id uuid, p_empresa_id uuid, p_company_id uuid, p_limit integer, p_cursor uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  link private.sg_lives_links := private.eva_api_mm_link(p_api_client_id, p_empresa_id, p_company_id);
  v_limit integer := least(greatest(coalesce(p_limit, 50), 1), 200);
  rows jsonb;
  total integer;
begin
  if link.id is null then return jsonb_build_object('error', 'company_not_found'); end if;
  with inv as (
    select n.id, n.due_date, jsonb_build_object(
      'id', n.id,
      'period', right(n.legacy_id, 7),
      'amountCents', n.amount_cents,
      'billedLives', c.lives_count,
      'status', case
        when n.status = 'paid' then 'paid'
        when n.status in ('cancelled', 'refunded') then 'cancelled'
        when n.status = 'overdue' or n.due_date < (now() at time zone 'America/Sao_Paulo')::date then 'overdue'
        else 'open' end,
      'dueDate', n.due_date,
      'paymentUrl', (select g.payment_url from private.eva_finance_contract_provider_charges g
        where g.installment_id = n.id and g.status = 'CREATED')) as invoice
    from public.eva_finance_installments n
    join public.eva_finance_contracts c on c.id = n.contract_id
    where n.contract_id = link.contract_id and n.legacy_source = 'eva_postpaid_invoice'
  ), page as (
    select i.id, i.due_date, i.invoice from inv i
    where p_cursor is null or (i.due_date, i.id) < (
      select c.due_date, c.id from inv c where c.id = p_cursor)
    order by i.due_date desc, i.id desc
    limit v_limit + 1
  )
  select coalesce(jsonb_agg(invoice order by due_date desc, id desc), '[]'::jsonb), count(*)
    into rows, total from page;
  if total > v_limit then rows := rows - v_limit; end if;
  return jsonb_build_object('data', rows, 'page', jsonb_build_object(
    'hasMore', total > v_limit,
    'nextCursor', case when total > v_limit then rows -> (v_limit - 1) ->> 'id' end));
end;
$$;

revoke all on function public.eva_api_mm_companies_list(uuid, uuid, integer, uuid)
  from public, anon, authenticated;
revoke all on function public.eva_api_mm_company_get(uuid, uuid, uuid) from public, anon, authenticated;
revoke all on function public.eva_api_mm_life_suspend(uuid, uuid, uuid, text, text, text)
  from public, anon, authenticated;
revoke all on function public.eva_api_mm_life_reactivate(uuid, uuid, uuid, text, text, text)
  from public, anon, authenticated;
revoke all on function public.eva_api_mm_life_batch_create(uuid, uuid, uuid, text, text, jsonb)
  from public, anon, authenticated;
revoke all on function public.eva_api_mm_life_batch_get(uuid, uuid, uuid) from public, anon, authenticated;
revoke all on function public.eva_api_mm_company_usage(uuid, uuid, uuid, text)
  from public, anon, authenticated;
revoke all on function public.eva_api_mm_company_invoices(uuid, uuid, uuid, integer, uuid)
  from public, anon, authenticated;

grant execute on function public.eva_api_mm_companies_list(uuid, uuid, integer, uuid) to service_role;
grant execute on function public.eva_api_mm_company_get(uuid, uuid, uuid) to service_role;
grant execute on function public.eva_api_mm_life_suspend(uuid, uuid, uuid, text, text, text) to service_role;
grant execute on function public.eva_api_mm_life_reactivate(uuid, uuid, uuid, text, text, text)
  to service_role;
grant execute on function public.eva_api_mm_life_batch_create(uuid, uuid, uuid, text, text, jsonb)
  to service_role;
grant execute on function public.eva_api_mm_life_batch_get(uuid, uuid, uuid) to service_role;
grant execute on function public.eva_api_mm_company_usage(uuid, uuid, uuid, text) to service_role;
grant execute on function public.eva_api_mm_company_invoices(uuid, uuid, uuid, integer, uuid)
  to service_role;

notify pgrst, 'reload schema';
commit;
