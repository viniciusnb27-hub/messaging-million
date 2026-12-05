-- Faturado (pós-pago) só com autorização da Diretoria (C-Level). Dono, 2026-10-22;
-- reaprovado em 2026-10-29. Reconstrução do PR #617 sobre o main de 2026-10-29:
-- a versão era 20261022100000 e passou a 20261031230000 (produção recusa versão
-- menor que a maior aplicada). A única função já existente que esta migration
-- redefine, private.eva_finance_postpaid_issue_invoice, só foi definida em
-- 20261019140100 e nenhuma migration posterior a alterou (conferido no main de
-- 2026-10-29): o corpo abaixo é o corpo atual do main mais o dia útil autorizado.
--
-- Regra do dono: o plano é pré-pago por regra e não tem taxa de adesão. O
-- faturado (pós-pago) existe só para alguns clientes, sob contrato e com
-- autorização comercial da Diretoria. Até aqui qualquer vendedor podia enviar
-- uma proposta POSTPAID para qualquer CNPJ, e o aceite no portal ativava o
-- contrato e emitia faturas sem nenhuma aprovação.
--
-- * Um vendedor (sales.proposal.manage) ou um C-Level pede o faturado para um
--   CNPJ: contrato de referência, motivo e limites (nº máximo de vidas, dia útil
--   de vencimento, prazo). Dono: "se tiver acesso C-Level não precisa
--   confirmar, mas sempre registrar o log". Pedido de C-Level sai aprovado na
--   hora, com o registro do pedido e da aprovação; pedido de vendedor espera um
--   C-Level aprovar (pode ajustar os limites) ou recusar, com motivo. Sempre
--   fica registrado quem, quando, motivo e limites (eva_finance_audit_events).
--   C-Level = governança financeira da empresa (private.eva_finance_is_c_level)
--   ou o dono C-Level (private.eva_is_c_level_owner).
--   Trem 47 (dono, 29/10): o SUPERVISOR de uma equipe comercial ativa da empresa
--   (private.eva_has_supervised_team) também aprova, com o mesmo registro, mas só pedido de
--   outra pessoa: não aprova o próprio pedido nem tem a aprovação na hora do C-Level.
-- * Sem autorização APROVADA e no prazo, o banco recusa: proposta POSTPAID
--   enviada, contrato POSTPAID novo (ou trocado de cliente) e aceite de
--   faturamento (inclusive de contrato POSTPAID antigo). Vidas do contrato acima
--   do limite também são recusadas, e nenhuma vida nova entra no roster sem a
--   autorização aprovada e no prazo.
-- * Nada muda no pré-pago (PREPAID, o fluxo atual da MobiMedical): toda guarda
--   abaixo sai na primeira linha quando billing_mode não é POSTPAID, e o aceite
--   de faturamento e o roster de vidas só existem para POSTPAID.
-- * Faturas de meses já usados continuam sendo emitidas depois de revogar ou
--   vencer: o serviço foi prestado. Cancelar o contrato é outro fluxo.
-- * A fatura passa a vencer no dia útil autorizado (padrão 5º, como antes).
-- * Sem chamada a provedor, sem cobrança, sem flag, sem backfill. Produção em
--   2026-10-29 (leitura): 0 contratos POSTPAID e 0 vidas no roster pós-pago,
--   então nenhum cliente existente é bloqueado.
begin;

create table if not exists private.eva_postpaid_billing_authorizations (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  company_cnpj_digits text not null check (company_cnpj_digits ~ '^[0-9]{14}$'),
  company_legal_name text not null check (length(btrim(company_legal_name)) between 2 and 200),
  lead_id uuid references public.crm_leads(id) on delete set null,
  status text not null default 'REQUESTED' check (status in ('REQUESTED','APPROVED','REJECTED','REVOKED')),
  contract_reference text not null check (length(btrim(contract_reference)) between 3 and 200),
  max_lives integer not null check (max_lives between 1 and 100000),
  due_business_day smallint not null default 5 check (due_business_day between 1 and 20),
  valid_from date not null,
  valid_until date not null,
  requested_by uuid not null references auth.users(id) on delete restrict,
  requested_at timestamptz not null default now(),
  request_reason text not null check (length(btrim(request_reason)) between 3 and 1000),
  decided_by uuid references auth.users(id) on delete restrict,
  decided_at timestamptz,
  decision_reason text check (decision_reason is null or length(btrim(decision_reason)) between 3 and 1000),
  revoked_by uuid references auth.users(id) on delete restrict,
  revoked_at timestamptz,
  revoke_reason text check (revoke_reason is null or length(btrim(revoke_reason)) between 3 and 1000),
  updated_at timestamptz not null default now(),
  check (valid_until >= valid_from and valid_until <= valid_from + 1096),
  check (status <> 'REQUESTED' or (decided_by is null and decided_at is null and decision_reason is null)),
  check (status not in ('APPROVED','REJECTED') or (decided_by is not null and decided_at is not null and decision_reason is not null)),
  check ((status = 'REVOKED') =(revoked_by is not null and revoked_at is not null and revoke_reason is not null))
);
-- Um pedido aberto ou uma autorização aprovada por CNPJ e empresa.
create unique index if not exists eva_postpaid_billing_authorizations_open_uq
  on private.eva_postpaid_billing_authorizations(empresa_id, company_cnpj_digits)
  where status in ('REQUESTED','APPROVED');
create index if not exists eva_postpaid_billing_authorizations_queue_idx
  on private.eva_postpaid_billing_authorizations(empresa_id, status, requested_at desc);
alter table private.eva_postpaid_billing_authorizations enable row level security;
revoke all on private.eva_postpaid_billing_authorizations from public, anon, authenticated, service_role;
drop policy if exists eva_postpaid_billing_authorizations_no_direct_access on private.eva_postpaid_billing_authorizations;
create policy eva_postpaid_billing_authorizations_no_direct_access on private.eva_postpaid_billing_authorizations
  for all using (false) with check (false);

-- Só as RPCs abaixo escrevem (flag local da transação); nada é apagado; uma
-- decisão não volta atrás, só REQUESTED->APPROVED|REJECTED|REVOKED e APPROVED->REVOKED.
create function private.eva_postpaid_billing_authorizations_guard()
returns trigger language plpgsql set search_path='' as $$
begin
  if tg_op = 'DELETE' or coalesce(current_setting('eva.postpaid_authorization_writer', true), '') <> 'on' then
    raise exception 'postpaid_authorization_server_managed' using errcode = '42501';
  end if;
  if tg_op = 'UPDATE' then
    if (new.id, new.empresa_id, new.company_cnpj_digits, new.requested_by, new.requested_at, new.request_reason)
        is distinct from (old.id, old.empresa_id, old.company_cnpj_digits, old.requested_by, old.requested_at, old.request_reason)
      or not ((old.status = 'REQUESTED' and new.status in ('APPROVED','REJECTED','REVOKED'))
        or (old.status = 'APPROVED' and new.status = 'REVOKED'))
      or (old.status = 'APPROVED' and (new.max_lives, new.due_business_day, new.valid_from, new.valid_until,
          new.decided_by, new.decided_at, new.decision_reason, new.contract_reference, new.company_legal_name)
        is distinct from (old.max_lives, old.due_business_day, old.valid_from, old.valid_until,
          old.decided_by, old.decided_at, old.decision_reason, old.contract_reference, old.company_legal_name)) then
      raise exception 'postpaid_authorization_transition_invalid' using errcode = '42501';
    end if;
    new.updated_at := now();
  elsif new.status <> 'REQUESTED' then
    raise exception 'postpaid_authorization_transition_invalid' using errcode = '42501';
  end if;
  return new;
end; $$;
revoke all on function private.eva_postpaid_billing_authorizations_guard() from public, anon, authenticated, service_role;
create trigger eva_postpaid_billing_authorizations_guard
  before insert or update or delete on private.eva_postpaid_billing_authorizations
  for each row execute function private.eva_postpaid_billing_authorizations_guard();
create trigger eva_postpaid_billing_authorizations_no_truncate
  before truncate on private.eva_postpaid_billing_authorizations
  for each statement execute function private.eva_finance_contract_records_append_only();

-- Data de hoje em São Paulo (mesma regra das demais rotinas financeiras).
create function private.eva_postpaid_authorization_today()
returns date language sql stable set search_path='' as $$
  select (now() at time zone 'America/Sao_Paulo')::date;
$$;
revoke all on function private.eva_postpaid_authorization_today() from public, anon, authenticated, service_role;

-- A autorização aprovada e no prazo para este CNPJ, ou nada.
-- SECURITY DEFINER (justificativa): lê a tabela privada sem grants; chamada só pelas guardas e RPCs abaixo, sem EXECUTE para nenhum papel da API.
create function private.eva_postpaid_authorization_active(p_empresa_id uuid, p_cnpj_digits text)
returns private.eva_postpaid_billing_authorizations language sql stable security definer set search_path='' as $$
  select a.* from private.eva_postpaid_billing_authorizations a
  where a.empresa_id = p_empresa_id and a.company_cnpj_digits = p_cnpj_digits and a.status = 'APPROVED'
    and private.eva_postpaid_authorization_today() between a.valid_from and a.valid_until
  limit 1;
$$;
revoke all on function private.eva_postpaid_authorization_active(uuid, text) from public, anon, authenticated, service_role;

create function private.eva_postpaid_authorization_status(a private.eva_postpaid_billing_authorizations)
returns text language sql stable set search_path='' as $$
  select case when a.id is null then 'NONE'
    when a.status = 'APPROVED' and private.eva_postpaid_authorization_today() > a.valid_until then 'EXPIRED'
    when a.status = 'APPROVED' and private.eva_postpaid_authorization_today() < a.valid_from then 'SCHEDULED'
    else a.status end;
$$;
revoke all on function private.eva_postpaid_authorization_status(private.eva_postpaid_billing_authorizations)
  from public, anon, authenticated, service_role;

-- C-Level: governança financeira da empresa ou o dono C-Level.
-- SECURITY DEFINER (justificativa): lê a governança financeira e o papel de dono em tabelas privadas; só confirma o próprio chamador (p_user_id = auth.uid()); sem EXECUTE para papéis da API.
create function private.eva_postpaid_authorization_is_c_level(p_empresa_id uuid, p_user_id uuid)
returns boolean language sql stable security definer set search_path='' as $$
  select p_user_id is not null and p_user_id = auth.uid() and (
    coalesce(private.eva_finance_is_c_level(p_empresa_id), false)
    or coalesce(private.eva_is_c_level_owner(p_user_id), false));
$$;
revoke all on function private.eva_postpaid_authorization_is_c_level(uuid, uuid) from public, anon, authenticated, service_role;

-- Supervisor (Trem 47, dono 29/10: "supervisor ou C-level autoriza o faturamento"): supervisor (papel
-- supervisor) de uma equipe comercial ativa da empresa. Decide pedido de OUTRA pessoa; não aprova o
-- próprio pedido nem tem a aprovação na hora do C-Level.
-- SECURITY DEFINER (justificativa): lê papéis e equipes comerciais; só confirma o próprio chamador (p_user_id = auth.uid()); sem EXECUTE para papéis da API.
create function private.eva_postpaid_authorization_is_supervisor(p_empresa_id uuid, p_user_id uuid)
returns boolean language sql stable security definer set search_path='' as $$
  select p_user_id is not null and p_user_id = auth.uid()
    and coalesce(private.eva_has_supervised_team(p_empresa_id, p_user_id), false);
$$;
revoke all on function private.eva_postpaid_authorization_is_supervisor(uuid, uuid) from public, anon, authenticated, service_role;

-- SECURITY DEFINER (justificativa): lê membros e capacidades da empresa para o próprio ator; sem EXECUTE para papéis da API.
create function private.eva_postpaid_authorization_is_seller(p_empresa_id uuid, p_user_id uuid)
returns boolean language sql stable security definer set search_path='' as $$
  select p_user_id is not null and exists (
      select 1 from public.crm_empresa_members m
      join public.crm_empresas e on e.id = m.empresa_id and e.active
      where m.empresa_id = p_empresa_id and m.user_id = p_user_id and m.active)
    and 'sales.proposal.manage' = any(private.eva_effective_capabilities(p_empresa_id, p_user_id));
$$;
revoke all on function private.eva_postpaid_authorization_is_seller(uuid, uuid) from public, anon, authenticated, service_role;

create function private.eva_postpaid_authorization_json(a private.eva_postpaid_billing_authorizations)
returns jsonb language sql stable set search_path='' as $$
  select jsonb_build_object('id', a.id, 'empresaId', a.empresa_id, 'companyCnpj', a.company_cnpj_digits,
    'companyLegalName', a.company_legal_name, 'leadId', a.lead_id, 'status', a.status,
    'effectiveStatus', private.eva_postpaid_authorization_status(a), 'contractReference', a.contract_reference,
    'maxLives', a.max_lives, 'dueBusinessDay', a.due_business_day, 'validFrom', a.valid_from, 'validUntil', a.valid_until,
    'requestedBy', a.requested_by, 'requestedAt', a.requested_at, 'requestReason', a.request_reason,
    'decidedBy', a.decided_by, 'decidedAt', a.decided_at, 'decisionReason', a.decision_reason,
    'revokedBy', a.revoked_by, 'revokedAt', a.revoked_at, 'revokeReason', a.revoke_reason);
$$;
revoke all on function private.eva_postpaid_authorization_json(private.eva_postpaid_billing_authorizations)
  from public, anon, authenticated, service_role;

-- Limites validados no servidor; o navegador nunca escolhe status nem datas de decisão.
create function private.eva_postpaid_authorization_limits(p_input jsonb, p_base private.eva_postpaid_billing_authorizations)
returns private.eva_postpaid_billing_authorizations language plpgsql stable set search_path='' as $$
declare a private.eva_postpaid_billing_authorizations := p_base;
begin
  begin
    if p_input ? 'maxLives' then a.max_lives := (p_input->>'maxLives')::integer; end if;
    if p_input ? 'dueBusinessDay' then a.due_business_day := (p_input->>'dueBusinessDay')::smallint; end if;
    if p_input ? 'validFrom' then a.valid_from := (p_input->>'validFrom')::date; end if;
    if p_input ? 'validUntil' then a.valid_until := (p_input->>'validUntil')::date; end if;
    if p_input ? 'contractReference' then a.contract_reference := btrim(p_input->>'contractReference'); end if;
  exception when others then
    raise exception 'postpaid_authorization_limits_invalid' using errcode = '22023';
  end;
  a.valid_from := coalesce(a.valid_from, private.eva_postpaid_authorization_today());
  a.due_business_day := coalesce(a.due_business_day, 5);
  if a.max_lives is null or a.max_lives not between 1 and 100000
    or a.due_business_day is null or a.due_business_day not between 1 and 20
    or a.valid_until is null or a.valid_until < a.valid_from or a.valid_until > a.valid_from + 1096
    or a.valid_until < private.eva_postpaid_authorization_today()
    or a.contract_reference is null or length(a.contract_reference) not between 3 and 200 then
    raise exception 'postpaid_authorization_limits_invalid' using errcode = '22023';
  end if;
  return a;
end; $$;
revoke all on function private.eva_postpaid_authorization_limits(jsonb, private.eva_postpaid_billing_authorizations)
  from public, anon, authenticated, service_role;

-- 1. Pedido (vendedor ou C-Level).
-- SECURITY DEFINER (justificativa): grava a tabela privada (sem grants, RLS fechada); confere no corpo que o chamador é C-Level ou vendedor da empresa (42501), valida CNPJ, motivo e limites e registra a trilha financeira. EXECUTE só para authenticated.
create function public.eva_postpaid_authorization_request(p_empresa_id uuid, p_input jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  v_user uuid := auth.uid();
  v_cnpj text := regexp_replace(coalesce(p_input->>'companyCnpj', ''), '[^0-9]', '', 'g');
  v_name text := nullif(btrim(coalesce(p_input->>'companyLegalName', '')), '');
  v_reason text := nullif(btrim(coalesce(p_input->>'reason', '')), '');
  v_lead uuid;
  a private.eva_postpaid_billing_authorizations;
  v_before private.eva_postpaid_billing_authorizations;
begin
  if v_user is null or not (private.eva_postpaid_authorization_is_c_level(p_empresa_id, v_user)
      or private.eva_postpaid_authorization_is_seller(p_empresa_id, v_user)) then
    raise exception 'postpaid_authorization_not_allowed' using errcode = '42501';
  end if;
  if jsonb_typeof(p_input) is distinct from 'object'
    or p_input - array['companyCnpj','companyLegalName','leadId','contractReference','reason',
      'maxLives','dueBusinessDay','validFrom','validUntil'] <> '{}'::jsonb then
    raise exception 'postpaid_authorization_unknown_fields' using errcode = '22023';
  end if;
  if not private.eva_cnpj_checksum_valid(v_cnpj) then
    raise exception 'postpaid_authorization_cnpj_invalid' using errcode = '22023';
  end if;
  if v_name is null or length(v_name) not between 2 and 200 then
    raise exception 'postpaid_authorization_company_name_required' using errcode = '22023';
  end if;
  if v_reason is null or length(v_reason) not between 3 and 1000 then
    raise exception 'postpaid_authorization_reason_required' using errcode = '22023';
  end if;
  if nullif(p_input->>'leadId', '') is not null then
    begin
      v_lead := (p_input->>'leadId')::uuid;
    exception when others then
      raise exception 'postpaid_authorization_lead_invalid' using errcode = '22023';
    end;
    if not exists (select 1 from public.crm_leads l where l.id = v_lead and l.empresa_id = p_empresa_id) then
      raise exception 'postpaid_authorization_lead_invalid' using errcode = '22023';
    end if;
  end if;
  a := private.eva_postpaid_authorization_limits(p_input, null::private.eva_postpaid_billing_authorizations);
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('postpaid-authorization:'||p_empresa_id::text||':'||v_cnpj, 0));
  if exists (select 1 from private.eva_postpaid_billing_authorizations x
    where x.empresa_id = p_empresa_id and x.company_cnpj_digits = v_cnpj and x.status in ('REQUESTED','APPROVED')) then
    raise exception 'postpaid_authorization_already_open' using errcode = '55000';
  end if;
  perform pg_catalog.set_config('eva.postpaid_authorization_writer', 'on', true);
  insert into private.eva_postpaid_billing_authorizations(empresa_id, company_cnpj_digits, company_legal_name, lead_id,
    contract_reference, max_lives, due_business_day, valid_from, valid_until, requested_by, request_reason)
  values (p_empresa_id, v_cnpj, v_name, v_lead, a.contract_reference, a.max_lives, a.due_business_day,
    a.valid_from, a.valid_until, v_user, v_reason)
  returning * into a;
  perform private.eva_finance_audit(p_empresa_id, 'postpaid_authorization.requested', 'postpaid_authorization', a.id,
    v_reason, null, private.eva_postpaid_authorization_json(a));
  -- Quem pede já é C-Level: aprovado na hora, com o mesmo registro (dono, 2026-10-22).
  if private.eva_postpaid_authorization_is_c_level(p_empresa_id, v_user) then
    v_before := a;
    update private.eva_postpaid_billing_authorizations set status = 'APPROVED',
      decided_by = v_user, decided_at = now(), decision_reason = v_reason
    where id = a.id
    returning * into a;
    perform private.eva_finance_audit(p_empresa_id, 'postpaid_authorization.approved', 'postpaid_authorization', a.id,
      v_reason, private.eva_postpaid_authorization_json(v_before), private.eva_postpaid_authorization_json(a));
  end if;
  perform pg_catalog.set_config('eva.postpaid_authorization_writer', 'off', true);
  return private.eva_postpaid_authorization_json(a);
end; $$;
revoke all on function public.eva_postpaid_authorization_request(uuid, jsonb) from public, anon, service_role;
grant execute on function public.eva_postpaid_authorization_request(uuid, jsonb) to authenticated;

-- 2. Decisão: um C-Level (pode ser quem pediu) aprova (limites ajustáveis) ou recusa, com motivo.
-- SECURITY DEFINER (justificativa): grava a tabela privada; só um C-Level da empresa da autorização decide (42501), com motivo, e a decisão vai para a trilha financeira. EXECUTE só para authenticated.
create function public.eva_postpaid_authorization_decide(
  p_authorization_id uuid, p_decision text, p_reason text, p_limits jsonb default '{}'::jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  v_user uuid := auth.uid();
  v_reason text := nullif(btrim(coalesce(p_reason, '')), '');
  v_before private.eva_postpaid_billing_authorizations;
  a private.eva_postpaid_billing_authorizations;
begin
  select * into v_before from private.eva_postpaid_billing_authorizations where id = p_authorization_id for update;
  -- C-Level decide qualquer pedido; supervisor decide só pedido de outra pessoa (segundo olho).
  if v_before.id is null or not (private.eva_postpaid_authorization_is_c_level(v_before.empresa_id, v_user)
      or (private.eva_postpaid_authorization_is_supervisor(v_before.empresa_id, v_user)
          and v_before.requested_by is distinct from v_user)) then
    raise exception 'postpaid_authorization_c_level_required' using errcode = '42501';
  end if;
  if v_before.status <> 'REQUESTED' then
    raise exception 'postpaid_authorization_not_pending' using errcode = '55000';
  end if;
  if p_decision not in ('APPROVED','REJECTED') or v_reason is null or length(v_reason) not between 3 and 1000 then
    raise exception 'postpaid_authorization_decision_invalid' using errcode = '22023';
  end if;
  if jsonb_typeof(coalesce(p_limits, '{}'::jsonb)) is distinct from 'object'
    or coalesce(p_limits, '{}'::jsonb) - array['maxLives','dueBusinessDay','validFrom','validUntil','contractReference'] <> '{}'::jsonb
    or (p_decision = 'REJECTED' and coalesce(p_limits, '{}'::jsonb) <> '{}'::jsonb) then
    raise exception 'postpaid_authorization_unknown_fields' using errcode = '22023';
  end if;
  a := v_before;
  if p_decision = 'APPROVED' then
    a := private.eva_postpaid_authorization_limits(coalesce(p_limits, '{}'::jsonb), v_before);
  end if;
  perform pg_catalog.set_config('eva.postpaid_authorization_writer', 'on', true);
  update private.eva_postpaid_billing_authorizations set status = p_decision,
    max_lives = a.max_lives, due_business_day = a.due_business_day, valid_from = a.valid_from,
    valid_until = a.valid_until, contract_reference = a.contract_reference,
    decided_by = v_user, decided_at = now(), decision_reason = v_reason
  where id = v_before.id
  returning * into a;
  perform pg_catalog.set_config('eva.postpaid_authorization_writer', 'off', true);
  perform private.eva_finance_audit(a.empresa_id,
    case when p_decision = 'APPROVED' then 'postpaid_authorization.approved' else 'postpaid_authorization.rejected' end,
    'postpaid_authorization', a.id, v_reason, private.eva_postpaid_authorization_json(v_before),
    private.eva_postpaid_authorization_json(a));
  return private.eva_postpaid_authorization_json(a);
end; $$;
revoke all on function public.eva_postpaid_authorization_decide(uuid, text, text, jsonb) from public, anon, service_role;
grant execute on function public.eva_postpaid_authorization_decide(uuid, text, text, jsonb) to authenticated;

-- 3. Revogar: C-Level revoga pedido ou autorização; quem pediu pode retirar o próprio pedido.
-- SECURITY DEFINER (justificativa): grava a tabela privada; só um C-Level da empresa ou quem pediu (pedido ainda aberto) revoga (42501), com motivo e trilha. EXECUTE só para authenticated.
create function public.eva_postpaid_authorization_revoke(p_authorization_id uuid, p_reason text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  v_user uuid := auth.uid();
  v_reason text := nullif(btrim(coalesce(p_reason, '')), '');
  v_before private.eva_postpaid_billing_authorizations;
  a private.eva_postpaid_billing_authorizations;
begin
  select * into v_before from private.eva_postpaid_billing_authorizations where id = p_authorization_id for update;
  if v_before.id is null or v_user is null
    or not (private.eva_postpaid_authorization_is_c_level(v_before.empresa_id, v_user)
      or (v_before.status = 'REQUESTED' and v_before.requested_by = v_user)) then
    raise exception 'postpaid_authorization_not_allowed' using errcode = '42501';
  end if;
  if v_before.status not in ('REQUESTED','APPROVED') then
    raise exception 'postpaid_authorization_not_open' using errcode = '55000';
  end if;
  if v_reason is null or length(v_reason) not between 3 and 1000 then
    raise exception 'postpaid_authorization_reason_required' using errcode = '22023';
  end if;
  perform pg_catalog.set_config('eva.postpaid_authorization_writer', 'on', true);
  update private.eva_postpaid_billing_authorizations set status = 'REVOKED',
    revoked_by = v_user, revoked_at = now(), revoke_reason = v_reason
  where id = v_before.id
  returning * into a;
  perform pg_catalog.set_config('eva.postpaid_authorization_writer', 'off', true);
  perform private.eva_finance_audit(a.empresa_id, 'postpaid_authorization.revoked', 'postpaid_authorization', a.id,
    v_reason, private.eva_postpaid_authorization_json(v_before), private.eva_postpaid_authorization_json(a));
  return private.eva_postpaid_authorization_json(a);
end; $$;
revoke all on function public.eva_postpaid_authorization_revoke(uuid, text) from public, anon, service_role;
grant execute on function public.eva_postpaid_authorization_revoke(uuid, text) to authenticated;

-- 4. Lista: C-Level vê todas da empresa; vendedor vê só os próprios pedidos.
-- SECURITY DEFINER (justificativa): lê a tabela privada; C-Level vê as da empresa, vendedor só os próprios pedidos, qualquer outro recebe 42501. EXECUTE só para authenticated.
create function public.eva_postpaid_authorizations(p_empresa_id uuid, p_cnpj text default null)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare
  v_user uuid := auth.uid();
  v_c_level boolean := private.eva_postpaid_authorization_is_c_level(p_empresa_id, v_user)
    or private.eva_postpaid_authorization_is_supervisor(p_empresa_id, v_user);
  v_cnpj text := nullif(regexp_replace(coalesce(p_cnpj, ''), '[^0-9]', '', 'g'), '');
begin
  if v_user is null or not (v_c_level or private.eva_postpaid_authorization_is_seller(p_empresa_id, v_user)) then
    raise exception 'postpaid_authorization_not_allowed' using errcode = '42501';
  end if;
  return jsonb_build_object('canDecide', v_c_level, 'authorizations', coalesce((
    select jsonb_agg(private.eva_postpaid_authorization_json(a) order by a.requested_at desc, a.id)
    from private.eva_postpaid_billing_authorizations a
    where a.empresa_id = p_empresa_id and (v_c_level or a.requested_by = v_user)
      and (v_cnpj is null or a.company_cnpj_digits = v_cnpj)), '[]'::jsonb));
end; $$;
revoke all on function public.eva_postpaid_authorizations(uuid, text) from public, anon, service_role;
grant execute on function public.eva_postpaid_authorizations(uuid, text) to authenticated;

-- 5. Portal do paciente (/cliente/empresa): status por CNPJ das solicitações do
-- próprio responsável. Sem nomes, motivos ou quem decidiu.
-- SECURITY DEFINER (justificativa): o portal do paciente não lê tabelas privadas; a RPC confere a sessão nativa do paciente e o escopo da empresa (42501) e devolve só o status das solicitações do próprio responsável, sem nomes nem motivos. EXECUTE só para authenticated.
create function public.eva_patient_company_billing_authorizations()
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare v_user uuid := auth.uid(); v_empresa uuid;
begin
  select a.empresa_id into v_empresa from private.eva_patient_auth_accounts a where a.user_id = v_user;
  if v_user is null or v_empresa is null
    or not coalesce(private.eva_patient_plan_actor(v_user), false)
    or not coalesce(private.eva_patient_auth_scoped(v_user, v_empresa), false)
    or not coalesce(private.eva_patient_auth_session_allowed(), false) then
    raise exception 'patient_company_request_denied' using errcode = '42501';
  end if;
  return jsonb_build_object('authorizations', coalesce((
    select jsonb_agg(jsonb_build_object('cnpj', r.cnpj_digits,
      'status', private.eva_postpaid_authorization_status(x.auth),
      'maxLives', case when (x.auth).status = 'APPROVED' then (x.auth).max_lives end,
      'dueBusinessDay', case when (x.auth).status = 'APPROVED' then (x.auth).due_business_day end,
      'validFrom', case when (x.auth).status = 'APPROVED' then (x.auth).valid_from end,
      'validUntil', case when (x.auth).status = 'APPROVED' then (x.auth).valid_until end,
      'updatedAt', (x.auth).updated_at) order by r.created_at desc, r.id)
    from private.eva_patient_company_requests r
    left join lateral (
      select a as auth from private.eva_postpaid_billing_authorizations a
      where a.empresa_id = v_empresa and a.company_cnpj_digits = r.cnpj_digits
      order by (a.status in ('REQUESTED','APPROVED')) desc, a.requested_at desc limit 1) x on true
    where r.user_id = v_user), '[]'::jsonb), 'externalEffects', false);
end; $$;
revoke all on function public.eva_patient_company_billing_authorizations() from public, anon, service_role;
grant execute on function public.eva_patient_company_billing_authorizations() to authenticated;

-- Guarda 1: proposta POSTPAID só é enviada com autorização ativa e vidas no limite.
-- SECURITY DEFINER (justificativa): função de gatilho que lê a autorização privada qualquer que seja o papel que grava a proposta; sem EXECUTE para papéis da API.
create function private.eva_sales_proposal_postpaid_authorization_guard()
returns trigger language plpgsql security definer set search_path='' as $$
declare a private.eva_postpaid_billing_authorizations;
begin
  if new.billing_mode <> 'POSTPAID' or new.status <> 'SENT' then
    return new;
  end if;
  a := private.eva_postpaid_authorization_active(new.empresa_id, new.company_cnpj_digits);
  if a.id is null then
    raise exception 'postpaid_authorization_required' using errcode = '42501';
  end if;
  if new.lives > a.max_lives then
    raise exception 'postpaid_authorization_lives_exceeded' using errcode = '42501';
  end if;
  return new;
end; $$;
revoke all on function private.eva_sales_proposal_postpaid_authorization_guard() from public, anon, authenticated, service_role;
create trigger eva_sales_proposal_postpaid_authorization_guard
  before insert or update of status, billing_mode, lives, company_cnpj_digits on private.eva_sales_proposals
  for each row execute function private.eva_sales_proposal_postpaid_authorization_guard();

-- Guarda 2: todo contrato POSTPAID fica preso à autorização do CNPJ do cliente.
alter table public.eva_finance_contracts
  add column if not exists postpaid_authorization_id uuid references private.eva_postpaid_billing_authorizations(id) on delete restrict;
create index if not exists eva_finance_contracts_postpaid_authorization_idx
  on public.eva_finance_contracts(postpaid_authorization_id) where postpaid_authorization_id is not null;

-- SECURITY DEFINER (justificativa): função de gatilho de eva_finance_contracts que lê a autorização privada e o CNPJ do cliente qualquer que seja o papel que grava o contrato; sem EXECUTE para papéis da API.
create function private.eva_finance_contract_postpaid_authorization_guard()
returns trigger language plpgsql security definer set search_path='' as $$
declare a private.eva_postpaid_billing_authorizations; v_cnpj text;
begin
  if new.billing_mode is distinct from 'POSTPAID' then
    if new.postpaid_authorization_id is not null
      and (tg_op = 'INSERT' or new.postpaid_authorization_id is distinct from old.postpaid_authorization_id) then
      raise exception 'postpaid_authorization_server_managed' using errcode = '42501';
    end if;
    return new;
  end if;
  -- O vínculo é só do servidor: ninguém troca nem apaga à mão.
  if tg_op = 'UPDATE' and new.postpaid_authorization_id is distinct from old.postpaid_authorization_id then
    raise exception 'postpaid_authorization_server_managed' using errcode = '42501';
  end if;
  -- Contrato já preso, mesmo cliente: só confere as vidas contra o limite aprovado.
  if tg_op = 'UPDATE' and old.billing_mode = 'POSTPAID' and old.postpaid_authorization_id is not null
    and (new.empresa_id, new.customer_id) is not distinct from (old.empresa_id, old.customer_id) then
    select * into a from private.eva_postpaid_billing_authorizations where id = new.postpaid_authorization_id;
    if coalesce(new.lives_count, 1) > a.max_lives then
      raise exception 'postpaid_authorization_lives_exceeded' using errcode = '42501';
    end if;
    return new;
  end if;
  -- Contrato POSTPAID antigo, sem autorização e sem mudança de cliente: fica como
  -- está; o aceite de faturamento (guarda 3) é que barra a ativação.
  if tg_op = 'UPDATE' and old.billing_mode = 'POSTPAID' and old.postpaid_authorization_id is null
    and new.postpaid_authorization_id is null
    and (new.empresa_id, new.customer_id) is not distinct from (old.empresa_id, old.customer_id) then
    return new;
  end if;
  select c.document into v_cnpj from public.eva_finance_customers c
    where c.id = new.customer_id and c.empresa_id = new.empresa_id;
  a := private.eva_postpaid_authorization_active(new.empresa_id, regexp_replace(coalesce(v_cnpj, ''), '[^0-9]', '', 'g'));
  if a.id is null then
    raise exception 'postpaid_authorization_required' using errcode = '42501';
  end if;
  if coalesce(new.lives_count, 1) > a.max_lives then
    raise exception 'postpaid_authorization_lives_exceeded' using errcode = '42501';
  end if;
  new.postpaid_authorization_id := a.id;
  return new;
end; $$;
revoke all on function private.eva_finance_contract_postpaid_authorization_guard() from public, anon, authenticated, service_role;
-- Nome com "zz": roda depois de trg_eva_terms_fidelity_contract, que completa lives_count.
create trigger trg_eva_zz_postpaid_authorization_contract
  before insert or update of billing_mode, lives_count, customer_id, empresa_id, postpaid_authorization_id
  on public.eva_finance_contracts
  for each row execute function private.eva_finance_contract_postpaid_authorization_guard();

-- Guarda 3: o aceite de faturamento (ativação) exige a autorização do contrato
-- aprovada e no prazo no momento do aceite.
-- SECURITY DEFINER (justificativa): função de gatilho do aceite de faturamento que lê contrato e autorização privada; sem EXECUTE para papéis da API.
create function private.eva_finance_postpaid_acceptance_authorization_guard()
returns trigger language plpgsql security definer set search_path='' as $$
declare c public.eva_finance_contracts; a private.eva_postpaid_billing_authorizations;
begin
  select * into c from public.eva_finance_contracts where id = new.contract_id;
  select * into a from private.eva_postpaid_billing_authorizations where id = c.postpaid_authorization_id;
  if a.id is null or private.eva_postpaid_authorization_status(a) <> 'APPROVED' then
    raise exception 'postpaid_authorization_required' using errcode = '42501';
  end if;
  if coalesce(c.lives_count, 1) > a.max_lives then
    raise exception 'postpaid_authorization_lives_exceeded' using errcode = '42501';
  end if;
  -- O próprio aceite (append-only) registra quem, quando e qual fatura; o
  -- contrato aponta para a autorização.
  return new;
end; $$;
revoke all on function private.eva_finance_postpaid_acceptance_authorization_guard() from public, anon, authenticated, service_role;
create trigger eva_finance_postpaid_acceptance_authorization_guard
  before insert on private.eva_finance_postpaid_billing_acceptances
  for each row execute function private.eva_finance_postpaid_acceptance_authorization_guard();

-- Guarda 4: nenhuma vida nova no roster depois de revogada ou vencida a autorização.
-- SECURITY DEFINER (justificativa): função de gatilho do roster pós-pago que lê contrato e autorização privada; sem EXECUTE para papéis da API.
create function private.eva_finance_postpaid_life_authorization_guard()
returns trigger language plpgsql security definer set search_path='' as $$
declare a private.eva_postpaid_billing_authorizations;
begin
  select x.* into a from public.eva_finance_contracts c
    join private.eva_postpaid_billing_authorizations x on x.id = c.postpaid_authorization_id
    where c.id = new.contract_id;
  if a.id is null or private.eva_postpaid_authorization_status(a) <> 'APPROVED' then
    raise exception 'postpaid_authorization_required' using errcode = '42501';
  end if;
  return new;
end; $$;
revoke all on function private.eva_finance_postpaid_life_authorization_guard() from public, anon, authenticated, service_role;
create trigger eva_finance_postpaid_life_authorization_guard
  before insert on private.eva_finance_postpaid_lives
  for each row execute function private.eva_finance_postpaid_life_authorization_guard();

-- A fatura vence no dia útil autorizado (padrão 5º, como em 20261019140100).
-- SECURITY DEFINER (justificativa): mantida como em 20261019140100 (grava parcelas pelos fluxos financeiros do servidor); passa a ler o dia útil da autorização privada. Sem EXECUTE para papéis da API.
create or replace function private.eva_finance_postpaid_issue_invoice(p_contract_id uuid, p_usage_month date)
returns uuid language plpgsql security definer set search_path='' as $$
declare c public.eva_finance_contracts; n public.eva_finance_installments; m date:=date_trunc('month',p_usage_month)::date;
  start_day date; days_in integer; days_used integer; amount bigint; key text; v_due_day integer;
begin
  select * into strict c from public.eva_finance_contracts where id=p_contract_id;
  key:=c.id::text||':'||to_char(m,'YYYY-MM');
  select * into n from public.eva_finance_installments
    where empresa_id=c.empresa_id and legacy_source='eva_postpaid_invoice' and legacy_id=key;
  if n.id is not null then return n.id; end if;
  select a.due_business_day into v_due_day from private.eva_postpaid_billing_authorizations a
    where a.id=c.postpaid_authorization_id;
  start_day:=greatest(m,c.fidelity_starts_on);
  days_in:=((m+interval '1 month')::date-m);
  days_used:=((m+interval '1 month')::date-start_day);
  amount:=(c.monthly_amount_cents*days_used*2+days_in)/(2*days_in);
  insert into public.eva_finance_installments(empresa_id,contract_id,installment_number,due_date,amount_cents,status,legacy_source,legacy_id)
  values(c.empresa_id,c.id,coalesce((select max(installment_number) from public.eva_finance_installments where contract_id=c.id),0)+1,
    private.eva_br_business_day((m+interval '1 month')::date,coalesce(v_due_day,5)),amount,'pending','eva_postpaid_invoice',key)
  returning * into n;
  return n.id;
end; $$;
revoke all on function private.eva_finance_postpaid_issue_invoice(uuid,date) from public,anon,authenticated,service_role;

notify pgrst, 'reload schema';
commit;
