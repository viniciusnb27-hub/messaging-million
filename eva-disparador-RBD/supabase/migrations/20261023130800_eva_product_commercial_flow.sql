-- eva_product_commercial_20261021: proposta -> contrato genéricos por produto.
--
-- Unificação, fase 4 (desenho: docs/eva-unification/cobranca-bi-unificados-desenho.md §4.3).
--
-- * eva_finance_contracts.product_id: o produto do contrato numa coluna (hoje só existe
--   no snapshot ou na oferta). Contratos novos recebem o valor na criação, pela mesma
--   regra de private.eva_finance_contract_product_id(); os antigos ficam nulos (o BI usa
--   a função para eles).
-- * private.eva_product_proposals: proposta de qualquer produto que não seja a MobiMedical
--   (que continua na private.eva_sales_proposals, sem mudança). O plano vem do catálogo
--   genérico public.eva_product_plans (kit de produto da sessão MobiPedidos), congelado
--   no aceite. Se o catálogo ainda não existir no banco, a venda fica bloqueada.
-- * Aceite gera contrato em rascunho com product_id e a conta de cobrança ativa da empresa
--   que vende (carteiras isoladas: eva_billing_accounts_20261021) e a parcela 1. Cobrança
--   no Asaas e assinatura para produtos novos ficam para depois, com a conta do cliente.
-- * Venda bloqueada no banco até: produto ativo + venda e cobrança ligadas + plano
--   aprovado + gateway da empresa ligado + conta de cobrança ativa no ambiente dele.
--
-- Por que SECURITY DEFINER: authenticated não tem USAGE em private. Cada RPC confere o
-- dono ou a capacidade product.<code>.manage|sell na empresa que vende.
-- Não chama provedor, não muda a proposta nem o fluxo da MobiMedical.

begin;

-- ---------------------------------------------------------------------------
-- Produto no contrato.
-- ---------------------------------------------------------------------------
alter table public.eva_finance_contracts
  add column if not exists product_id uuid references public.eva_products(id) on delete restrict;
create index if not exists eva_finance_contracts_product_idx
  on public.eva_finance_contracts(product_id, empresa_id)
  where product_id is not null;

create or replace function private.eva_finance_contracts_fill_product()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_snapshot_product text := new.commercial_snapshot#>>'{offer,sale_product_id}';
begin
  if new.product_id is null then
    if v_snapshot_product ~ '^[0-9a-fA-F-]{36}$' then
      new.product_id := v_snapshot_product::uuid;
    elsif new.offer_id is not null then
      select offer.sale_product_id into new.product_id
      from public.eva_finance_offers offer where offer.id = new.offer_id;
    end if;
  end if;
  return new;
end;
$$;

drop trigger if exists eva_finance_contracts_fill_product on public.eva_finance_contracts;
create trigger eva_finance_contracts_fill_product
  before insert on public.eva_finance_contracts
  for each row execute function private.eva_finance_contracts_fill_product();

-- ---------------------------------------------------------------------------
-- Catálogo genérico (public.eva_product_plans, da sessão MobiPedidos). Lido por SQL
-- dinâmico para esta migration não depender da ordem dos PRs.
-- ---------------------------------------------------------------------------
create or replace function private.eva_product_plan_snapshot(p_plan_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_plan jsonb;
begin
  if p_plan_id is null or to_regclass('public.eva_product_plans') is null then
    return null;
  end if;
  execute $sql$
    select jsonb_build_object(
      'planId', plan.id, 'productId', plan.product_id, 'code', plan.code, 'name', plan.name,
      'status', plan.status, 'billingInterval', plan.billing_interval, 'priceCents', plan.price_cents,
      'setupFeeCents', plan.setup_fee_cents, 'fidelityMonths', plan.fidelity_months,
      'earlyTerminationFeeCents', plan.early_termination_fee_cents)
    from public.eva_product_plans plan where plan.id = $1
  $sql$ into v_plan using p_plan_id;
  return v_plan;
end;
$$;

-- Bloqueios de venda. Lista vazia = pode vender.
create or replace function private.eva_product_sale_blockers(
  p_empresa_id uuid,
  p_product public.eva_products,
  p_plan jsonb
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_blockers text[] := array[]::text[];
  v_mode text;
  v_environment text;
begin
  if p_product.code = 'MOBIMEDICAL' then
    v_blockers := array_append(v_blockers, 'use_mobimedical_flow');
  end if;
  if p_product.status <> 'active' then v_blockers := array_append(v_blockers, 'product_not_active'); end if;
  if not p_product.sales_enabled then v_blockers := array_append(v_blockers, 'sales_disabled'); end if;
  if not p_product.billing_enabled then v_blockers := array_append(v_blockers, 'billing_disabled'); end if;

  if to_regclass('public.eva_product_plans') is null then
    v_blockers := array_append(v_blockers, 'catalog_unavailable');
  elsif p_plan is null then
    v_blockers := array_append(v_blockers, 'plan_not_found');
  elsif (p_plan->>'productId')::uuid is distinct from p_product.id then
    v_blockers := array_append(v_blockers, 'plan_product_mismatch');
  elsif p_plan->>'status' is distinct from 'approved' then
    v_blockers := array_append(v_blockers, 'plan_not_approved');
  end if;

  select settings.gateway_mode into v_mode
  from public.eva_finance_settings settings where settings.empresa_id = p_empresa_id;
  v_environment := case v_mode when 'live' then 'production' when 'sandbox' then 'sandbox' end;
  if v_environment is null then
    v_blockers := array_append(v_blockers, 'gateway_disabled');
  elsif not exists (
    select 1 from private.eva_billing_accounts account
    where account.empresa_id = p_empresa_id and account.environment = v_environment
      and account.status = 'active'
  ) then
    v_blockers := array_append(v_blockers, 'billing_account_missing');
  end if;
  return to_jsonb(v_blockers);
end;
$$;

create or replace function private.eva_product_seller_can(p_empresa_id uuid, p_product public.eva_products, p_user_id uuid)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_caps text[];
begin
  if p_user_id is null or p_product.id is null then
    return false;
  end if;
  if private.eva_is_active_single_owner(p_user_id) then
    return true;
  end if;
  if not private.eva_is_member(p_empresa_id, p_user_id) then
    return false;
  end if;
  v_caps := private.eva_effective_capabilities(p_empresa_id, p_user_id);
  return '*' = any(v_caps)
    or ('product.' || lower(p_product.code) || '.manage') = any(v_caps)
    or ('product.' || lower(p_product.code) || '.sell') = any(v_caps);
end;
$$;

-- ---------------------------------------------------------------------------
-- Proposta genérica.
-- ---------------------------------------------------------------------------
create table if not exists private.eva_product_proposals (
  id uuid primary key default gen_random_uuid(),
  -- Empresa que vende e cobra (a conta de cobrança é a dela).
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  product_id uuid not null references public.eva_products(id) on delete restrict,
  product_plan_id uuid not null,
  product_tenant_id uuid references private.eva_product_tenants(id) on delete restrict,
  customer_id uuid not null references public.eva_finance_customers(id) on delete restrict,
  source_lead_id uuid references public.crm_leads(id) on delete set null,
  seller_user_id uuid references auth.users(id) on delete set null,
  quantity integer not null default 1 check (quantity between 1 and 100000),
  plan_snapshot jsonb,
  monthly_amount_cents bigint check (monthly_amount_cents is null or monthly_amount_cents > 0),
  setup_fee_cents bigint check (setup_fee_cents is null or setup_fee_cents >= 0),
  status text not null default 'DRAFT' check (status in ('DRAFT', 'SENT', 'ACCEPTED', 'CANCELLED')),
  valid_until date,
  accepted_at timestamptz,
  acceptance_evidence jsonb check (acceptance_evidence is null or jsonb_typeof(acceptance_evidence) = 'object'),
  contract_id uuid unique references public.eva_finance_contracts(id) on delete restrict,
  version integer not null default 1,
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check ((status = 'ACCEPTED') = (contract_id is not null and accepted_at is not null and plan_snapshot is not null))
);
create index if not exists eva_product_proposals_empresa_idx
  on private.eva_product_proposals(empresa_id, product_id, status, created_at desc);

alter table private.eva_product_proposals enable row level security;
revoke all on table private.eva_product_proposals from public, anon, authenticated;

create or replace function private.eva_product_proposals_guard()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not exists (select 1 from public.eva_finance_customers customer
                 where customer.id = new.customer_id and customer.empresa_id = new.empresa_id) then
    raise exception 'eva_product_proposal_customer_scope' using errcode = '42501';
  end if;
  if new.product_tenant_id is not null and not exists (
    select 1 from private.eva_product_tenants tenant
    where tenant.id = new.product_tenant_id and tenant.operator_empresa_id = new.empresa_id
      and tenant.product_id = new.product_id
  ) then
    raise exception 'eva_product_proposal_tenant_scope' using errcode = '42501';
  end if;
  if tg_op = 'UPDATE' then
    if old.status in ('ACCEPTED', 'CANCELLED') then
      raise exception 'eva_product_proposal_closed' using errcode = '55000';
    end if;
    if new.empresa_id <> old.empresa_id or new.product_id <> old.product_id then
      raise exception 'eva_product_proposal_identity_immutable' using errcode = '55000';
    end if;
    new.version := old.version + 1;
    new.updated_at := now();
  end if;
  return new;
end;
$$;

drop trigger if exists eva_product_proposals_guard on private.eva_product_proposals;
create trigger eva_product_proposals_guard
  before insert or update on private.eva_product_proposals
  for each row execute function private.eva_product_proposals_guard();

create or replace function private.eva_product_proposal_json(p_proposal private.eva_product_proposals)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'id', p_proposal.id, 'empresaId', p_proposal.empresa_id, 'productId', p_proposal.product_id,
    'productCode', (select code from public.eva_products where id = p_proposal.product_id),
    'planId', p_proposal.product_plan_id, 'productTenantId', p_proposal.product_tenant_id,
    'customerId', p_proposal.customer_id, 'sellerUserId', p_proposal.seller_user_id,
    'quantity', p_proposal.quantity, 'plan', p_proposal.plan_snapshot,
    'monthlyAmountCents', p_proposal.monthly_amount_cents, 'setupFeeCents', p_proposal.setup_fee_cents,
    'status', p_proposal.status, 'validUntil', p_proposal.valid_until,
    'acceptedAt', p_proposal.accepted_at, 'contractId', p_proposal.contract_id,
    'version', p_proposal.version, 'updatedAt', p_proposal.updated_at);
$$;

-- Bloqueios para a tela do vendedor (sem gravar nada).
create or replace function public.eva_product_sale_check(
  p_empresa_id uuid,
  p_product_code text,
  p_plan_id uuid
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_product public.eva_products := private.eva_product_canonical(p_product_code);
  v_plan jsonb := private.eva_product_plan_snapshot(p_plan_id);
begin
  if not private.eva_product_seller_can(p_empresa_id, v_product, auth.uid()) then
    raise exception 'eva_product_sale_access_denied' using errcode = '42501';
  end if;
  return jsonb_build_object('productCode', v_product.code, 'plan', v_plan,
    'saleBlockers', private.eva_product_sale_blockers(p_empresa_id, v_product, v_plan));
end;
$$;

create or replace function public.eva_product_proposal_save(
  p_empresa_id uuid,
  p_proposal_id uuid,
  p_payload jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user uuid := auth.uid();
  v_product public.eva_products;
  v_existing private.eva_product_proposals;
  v_result private.eva_product_proposals;
begin
  if p_payload is null or jsonb_typeof(p_payload) <> 'object' then
    raise exception 'eva_product_proposal_invalid_payload' using errcode = '22023';
  end if;
  if p_proposal_id is not null then
    select * into v_existing from private.eva_product_proposals
    where id = p_proposal_id and empresa_id = p_empresa_id for update;
    if v_existing.id is null then
      raise exception 'eva_product_proposal_not_found' using errcode = 'P0002';
    end if;
    select * into v_product from public.eva_products where id = v_existing.product_id;
  else
    v_product := private.eva_product_canonical(p_payload->>'productCode');
  end if;
  if not private.eva_product_seller_can(p_empresa_id, v_product, v_user) then
    raise exception 'eva_product_sale_access_denied' using errcode = '42501';
  end if;
  if v_product.code = 'MOBIMEDICAL' then
    raise exception 'eva_product_proposal_use_mobimedical_flow' using errcode = '22023';
  end if;

  if v_existing.id is null then
    insert into private.eva_product_proposals(empresa_id, product_id, product_plan_id, product_tenant_id,
      customer_id, source_lead_id, seller_user_id, quantity, created_by)
    values (p_empresa_id, v_product.id, (p_payload->>'planId')::uuid,
      nullif(p_payload->>'productTenantId', '')::uuid, (p_payload->>'customerId')::uuid,
      nullif(p_payload->>'leadId', '')::uuid, v_user, coalesce((p_payload->>'quantity')::integer, 1), v_user)
    returning * into v_result;
  else
    update private.eva_product_proposals set
      product_plan_id = coalesce(nullif(p_payload->>'planId', '')::uuid, product_plan_id),
      product_tenant_id = coalesce(nullif(p_payload->>'productTenantId', '')::uuid, product_tenant_id),
      customer_id = coalesce(nullif(p_payload->>'customerId', '')::uuid, customer_id),
      quantity = coalesce((p_payload->>'quantity')::integer, quantity)
    where id = v_existing.id
    returning * into v_result;
  end if;
  return private.eva_product_proposal_json(v_result);
end;
$$;

create or replace function public.eva_product_proposal_send(p_proposal_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_proposal private.eva_product_proposals;
  v_product public.eva_products;
  v_plan jsonb;
  v_blockers jsonb;
begin
  select * into v_proposal from private.eva_product_proposals where id = p_proposal_id for update;
  if v_proposal.id is null then
    raise exception 'eva_product_proposal_not_found' using errcode = 'P0002';
  end if;
  select * into v_product from public.eva_products where id = v_proposal.product_id;
  if not private.eva_product_seller_can(v_proposal.empresa_id, v_product, auth.uid()) then
    raise exception 'eva_product_sale_access_denied' using errcode = '42501';
  end if;
  v_plan := private.eva_product_plan_snapshot(v_proposal.product_plan_id);
  v_blockers := private.eva_product_sale_blockers(v_proposal.empresa_id, v_product, v_plan);
  if jsonb_array_length(v_blockers) > 0 then
    raise exception 'eva_product_sale_blocked: %', v_blockers::text using errcode = '55000';
  end if;
  update private.eva_product_proposals set
    status = 'SENT',
    plan_snapshot = v_plan,
    monthly_amount_cents = (v_plan->>'priceCents')::bigint * quantity,
    setup_fee_cents = coalesce((v_plan->>'setupFeeCents')::bigint, 0),
    valid_until = (now() at time zone 'America/Sao_Paulo')::date + 7
  where id = v_proposal.id
  returning * into v_proposal;
  return private.eva_product_proposal_json(v_proposal);
end;
$$;

-- O vendedor registra o aceite do cliente (canal, nome, data). Gera contrato em rascunho
-- na conta de cobrança da empresa que vende e a parcela 1 (adesão + 1ª mensalidade).
create or replace function public.eva_product_proposal_accept(p_proposal_id uuid, p_evidence jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_proposal private.eva_product_proposals;
  v_product public.eva_products;
  v_plan jsonb;
  v_blockers jsonb;
  v_account_id uuid;
  v_contract_id uuid := gen_random_uuid();
  v_today date := (now() at time zone 'America/Sao_Paulo')::date;
begin
  if p_evidence is null or jsonb_typeof(p_evidence) <> 'object'
     or char_length(btrim(coalesce(p_evidence->>'channel', ''))) < 2
     or char_length(btrim(coalesce(p_evidence->>'acceptedByName', ''))) < 2 then
    raise exception 'eva_product_proposal_evidence_required' using errcode = '22023';
  end if;
  select * into v_proposal from private.eva_product_proposals where id = p_proposal_id for update;
  if v_proposal.id is null then
    raise exception 'eva_product_proposal_not_found' using errcode = 'P0002';
  end if;
  select * into v_product from public.eva_products where id = v_proposal.product_id;
  if not private.eva_product_seller_can(v_proposal.empresa_id, v_product, auth.uid()) then
    raise exception 'eva_product_sale_access_denied' using errcode = '42501';
  end if;
  if v_proposal.status <> 'SENT' then
    raise exception 'eva_product_proposal_not_sent' using errcode = '55000';
  end if;
  if v_proposal.valid_until < v_today then
    raise exception 'eva_product_proposal_expired' using errcode = '55000';
  end if;
  -- O plano aceito é o enviado; se mudou no catálogo depois do envio, reenviar.
  v_plan := private.eva_product_plan_snapshot(v_proposal.product_plan_id);
  v_blockers := private.eva_product_sale_blockers(v_proposal.empresa_id, v_product, v_plan);
  if jsonb_array_length(v_blockers) > 0 then
    raise exception 'eva_product_sale_blocked: %', v_blockers::text using errcode = '55000';
  end if;
  if v_plan is distinct from v_proposal.plan_snapshot then
    raise exception 'eva_product_proposal_plan_changed' using errcode = '55000';
  end if;

  select account.id into v_account_id
  from private.eva_billing_accounts account
  join public.eva_finance_settings settings on settings.empresa_id = account.empresa_id
  where account.empresa_id = v_proposal.empresa_id and account.status = 'active'
    and account.environment = case settings.gateway_mode when 'live' then 'production' else 'sandbox' end;

  insert into public.eva_finance_contracts(id, empresa_id, customer_id, source_lead_id, seller_user_id,
    contract_number, status, gross_amount_cents, billing_interval, monthly_amount_cents, lives_count,
    product_id, billing_account_id, legacy_source, legacy_id, commercial_snapshot)
  values (v_contract_id, v_proposal.empresa_id, v_proposal.customer_id, v_proposal.source_lead_id,
    v_proposal.seller_user_id, 'PRD-' || v_product.code || '-' || upper(substr(replace(v_contract_id::text, '-', ''), 1, 10)),
    'draft', v_proposal.monthly_amount_cents, v_plan->>'billingInterval', v_proposal.monthly_amount_cents,
    v_proposal.quantity, v_product.id, v_account_id, 'eva_product_proposal', v_proposal.id::text,
    jsonb_build_object('productProposal', jsonb_build_object('id', v_proposal.id, 'productCode', v_product.code,
      'plan', v_plan, 'quantity', v_proposal.quantity, 'monthlyAmountCents', v_proposal.monthly_amount_cents,
      'setupFeeCents', v_proposal.setup_fee_cents, 'evidence', p_evidence,
      'productTenantId', v_proposal.product_tenant_id)));

  insert into public.eva_finance_installments(empresa_id, contract_id, installment_number, due_date, amount_cents,
    legacy_source, legacy_id)
  values (v_proposal.empresa_id, v_contract_id, 1, v_today,
    v_proposal.monthly_amount_cents + coalesce(v_proposal.setup_fee_cents, 0),
    'eva_product_proposal', v_proposal.id::text || ':1');

  update private.eva_product_proposals set
    status = 'ACCEPTED', accepted_at = now(), acceptance_evidence = p_evidence, contract_id = v_contract_id
  where id = v_proposal.id
  returning * into v_proposal;
  return private.eva_product_proposal_json(v_proposal);
end;
$$;

create or replace function public.eva_product_proposal_cancel(p_proposal_id uuid, p_reason text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_proposal private.eva_product_proposals;
  v_product public.eva_products;
begin
  if char_length(btrim(coalesce(p_reason, ''))) < 3 then
    raise exception 'eva_product_proposal_reason_required' using errcode = '22023';
  end if;
  select * into v_proposal from private.eva_product_proposals where id = p_proposal_id for update;
  if v_proposal.id is null then
    raise exception 'eva_product_proposal_not_found' using errcode = 'P0002';
  end if;
  select * into v_product from public.eva_products where id = v_proposal.product_id;
  if not private.eva_product_seller_can(v_proposal.empresa_id, v_product, auth.uid()) then
    raise exception 'eva_product_sale_access_denied' using errcode = '42501';
  end if;
  update private.eva_product_proposals set status = 'CANCELLED' where id = v_proposal.id
  returning * into v_proposal;
  return private.eva_product_proposal_json(v_proposal);
end;
$$;

create or replace function public.eva_product_proposals_list(p_empresa_id uuid, p_product_code text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_user uuid := auth.uid();
  v_product_id uuid;
begin
  if p_product_code is not null then
    v_product_id := (private.eva_product_canonical(p_product_code)).id;
  end if;
  return coalesce((
    select jsonb_agg(private.eva_product_proposal_json(p) order by p.created_at desc)
    from private.eva_product_proposals p
    join public.eva_products product on product.id = p.product_id
    where p.empresa_id = p_empresa_id
      and (v_product_id is null or p.product_id = v_product_id)
      and private.eva_product_seller_can(p_empresa_id, product, v_user)
  ), '[]'::jsonb);
end;
$$;

-- ---------------------------------------------------------------------------
-- Permissões.
-- ---------------------------------------------------------------------------
revoke all on function private.eva_finance_contracts_fill_product() from public, anon, authenticated;
revoke all on function private.eva_product_plan_snapshot(uuid) from public, anon, authenticated;
revoke all on function private.eva_product_sale_blockers(uuid, public.eva_products, jsonb) from public, anon, authenticated;
revoke all on function private.eva_product_seller_can(uuid, public.eva_products, uuid) from public, anon, authenticated;
revoke all on function private.eva_product_proposals_guard() from public, anon, authenticated;
revoke all on function private.eva_product_proposal_json(private.eva_product_proposals) from public, anon, authenticated;

revoke all on function public.eva_product_sale_check(uuid, text, uuid) from public, anon;
revoke all on function public.eva_product_proposal_save(uuid, uuid, jsonb) from public, anon;
revoke all on function public.eva_product_proposal_send(uuid) from public, anon;
revoke all on function public.eva_product_proposal_accept(uuid, jsonb) from public, anon;
revoke all on function public.eva_product_proposal_cancel(uuid, text) from public, anon;
revoke all on function public.eva_product_proposals_list(uuid, text) from public, anon;

grant execute on function public.eva_product_sale_check(uuid, text, uuid) to authenticated;
grant execute on function public.eva_product_proposal_save(uuid, uuid, jsonb) to authenticated;
grant execute on function public.eva_product_proposal_send(uuid) to authenticated;
grant execute on function public.eva_product_proposal_accept(uuid, jsonb) to authenticated;
grant execute on function public.eva_product_proposal_cancel(uuid, text) to authenticated;
grant execute on function public.eva_product_proposals_list(uuid, text) to authenticated;

commit;
