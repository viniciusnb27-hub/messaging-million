-- eva_product_commission_20261021: comissão e repasse de franquia por produto.
--
-- Unificação, fase 4 (desenho: docs/eva-unification/cobranca-bi-unificados-desenho.md §4.4).
-- Hoje as regras da franquia/revenda estão só no código, para a MobiMedical
-- (_shared/mobimedical-reseller-policy.ts e eva_revenda_*). Aqui as regras viram dado,
-- uma linha por produto e versão; versão publicada não é editada, só substituída.
--
-- * private.eva_product_commission_policies + semente da MobiMedical com os números de
--   hoje (versão 20261004). Nada que já calcula comissão passa a ler esta tabela neste PR:
--   o cálculo atual da MobiMedical continua igual.
-- * public.eva_product_commission_sources: vendas pagas no mês por produto (base para a
--   prévia de comissão de qualquer produto), filtradas pelo produto do contrato.
-- * Comissão e repasse continuam só calculados e mostrados; nada é pago pela EVA.
--
-- Por que SECURITY DEFINER: authenticated não tem USAGE em private. Leitura da política
-- para quem está logado; fontes para quem tem acesso financeiro da empresa; publicar
-- versão só o dono. Não chama provedor.

begin;

create table if not exists private.eva_product_commission_policies (
  id uuid primary key default gen_random_uuid(),
  product_id uuid not null references public.eva_products(id) on delete restrict,
  version text not null check (version ~ '^[A-Za-z0-9][A-Za-z0-9_.-]{1,40}$'),
  effective_from date not null,
  status text not null default 'active' check (status in ('active', 'retired')),
  -- Participação da franquia/revenda sobre a base da venda.
  reseller_share_bps integer not null check (reseller_share_bps between 0 and 10000),
  -- Comissão do vendedor: percentual sobre o que passar da meta do mês, em parcelas.
  seller_threshold_cents bigint not null check (seller_threshold_cents >= 0),
  seller_rate_bps integer not null check (seller_rate_bps between 0 and 10000),
  seller_installments integer not null check (seller_installments between 1 and 24),
  reference_term_months integer not null default 12 check (reference_term_months between 1 and 60),
  -- Quem paga a comissão do vendedor (ex.: só da participação da revenda).
  funding text not null check (funding in ('reseller_share_only', 'operator')),
  reason text not null check (char_length(btrim(reason)) between 3 and 500),
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  unique (product_id, version)
);
create unique index if not exists eva_product_commission_policies_active_uidx
  on private.eva_product_commission_policies(product_id, effective_from)
  where status = 'active';

alter table private.eva_product_commission_policies enable row level security;
revoke all on table private.eva_product_commission_policies from public, anon, authenticated;

-- Versão publicada não muda; só pode ser aposentada.
create or replace function private.eva_product_commission_policies_guard()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if tg_op = 'DELETE' then
    raise exception 'eva_product_commission_policy_immutable' using errcode = '55000';
  end if;
  if (to_jsonb(new) - 'status') is distinct from (to_jsonb(old) - 'status')
     or (old.status = 'retired' and new.status <> 'retired') then
    raise exception 'eva_product_commission_policy_immutable' using errcode = '55000';
  end if;
  return new;
end;
$$;

drop trigger if exists eva_product_commission_policies_guard on private.eva_product_commission_policies;
create trigger eva_product_commission_policies_guard
  before update or delete on private.eva_product_commission_policies
  for each row execute function private.eva_product_commission_policies_guard();

-- Números de hoje da MobiMedical (mobimedical-reseller-policy.ts, revenda 20261004).
insert into private.eva_product_commission_policies(product_id, version, effective_from, reseller_share_bps,
  seller_threshold_cents, seller_rate_bps, seller_installments, reference_term_months, funding, reason)
select product.id, '20261004', date '2026-10-04', 3000, 500000, 5000, 3, 12, 'reseller_share_only',
  'Regras aprovadas da revenda MobiMedical (mobimedical_revenda_20261004).'
from public.eva_products product
where product.code = 'MOBIMEDICAL'
on conflict (product_id, version) do nothing;

create or replace function private.eva_product_commission_policy_json(p_policy private.eva_product_commission_policies)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'id', p_policy.id, 'productId', p_policy.product_id, 'version', p_policy.version,
    'effectiveFrom', p_policy.effective_from, 'status', p_policy.status,
    'resellerShareBps', p_policy.reseller_share_bps,
    'sellerThresholdCents', p_policy.seller_threshold_cents, 'sellerRateBps', p_policy.seller_rate_bps,
    'sellerInstallments', p_policy.seller_installments, 'referenceTermMonths', p_policy.reference_term_months,
    'funding', p_policy.funding);
$$;

-- Política em vigor de um produto numa data (padrão: hoje em São Paulo).
create or replace function public.eva_product_commission_policy(p_product_code text, p_on date default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_product public.eva_products;
  v_policy private.eva_product_commission_policies;
begin
  if auth.uid() is null and auth.role() is distinct from 'service_role' then
    raise exception 'eva_product_commission_access_denied' using errcode = '42501';
  end if;
  v_product := private.eva_product_canonical(p_product_code);
  select * into v_policy from private.eva_product_commission_policies
  where product_id = v_product.id and status = 'active'
    and effective_from <= coalesce(p_on, (now() at time zone 'America/Sao_Paulo')::date)
  order by effective_from desc
  limit 1;
  if v_policy.id is null then
    return jsonb_build_object('productCode', v_product.code, 'policy', null);
  end if;
  return jsonb_build_object('productCode', v_product.code, 'policy', private.eva_product_commission_policy_json(v_policy));
end;
$$;

-- Dono publica nova versão (a anterior com a mesma data é aposentada).
create or replace function public.eva_product_commission_policy_publish(
  p_product_code text,
  p_payload jsonb,
  p_reason text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user uuid := private.eva_billing_account_assert_owner();
  v_product public.eva_products := private.eva_product_canonical(p_product_code);
  v_policy private.eva_product_commission_policies;
  v_from date := (p_payload->>'effectiveFrom')::date;
begin
  if p_payload is null or jsonb_typeof(p_payload) <> 'object' or v_from is null then
    raise exception 'eva_product_commission_invalid_payload' using errcode = '22023';
  end if;
  update private.eva_product_commission_policies set status = 'retired'
  where product_id = v_product.id and effective_from = v_from and status = 'active';
  insert into private.eva_product_commission_policies(product_id, version, effective_from, reseller_share_bps,
    seller_threshold_cents, seller_rate_bps, seller_installments, reference_term_months, funding, reason, created_by)
  values (v_product.id, p_payload->>'version', v_from, (p_payload->>'resellerShareBps')::integer,
    (p_payload->>'sellerThresholdCents')::bigint, (p_payload->>'sellerRateBps')::integer,
    (p_payload->>'sellerInstallments')::integer, coalesce((p_payload->>'referenceTermMonths')::integer, 12),
    p_payload->>'funding', p_reason, v_user)
  returning * into v_policy;
  return private.eva_product_commission_policy_json(v_policy);
end;
$$;

-- Vendas pagas no mês, por produto: contratos ativos com o 1º recebimento confirmado no
-- mês (mesma regra de eva_revenda_commission_sources, sem amarrar à revenda).
create or replace function public.eva_product_commission_sources(
  p_empresa_id uuid,
  p_product_code text,
  p_period_month date default null
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_user uuid := auth.uid();
  v_product public.eva_products := private.eva_product_canonical(p_product_code);
  v_month date := coalesce(p_period_month, date_trunc('month', now() at time zone 'America/Sao_Paulo')::date);
  v_contracts jsonb;
begin
  if v_user is null or not (private.eva_is_active_single_owner(v_user)
     or private.eva_finance_can_access(p_empresa_id, false)) then
    raise exception 'eva_product_commission_access_denied' using errcode = '42501';
  end if;
  if date_trunc('month', v_month)::date <> v_month then
    raise exception 'eva_product_commission_period_invalid' using errcode = '22023';
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('id', c.id, 'sellerUserId', c.seller_user_id,
    'businessUnitId', c.business_unit_id,
    'firstPaymentAt', coalesce(first_receipt.paid_at, first_receipt.available_at),
    'contractAmountCents', c.gross_amount_cents,
    'billingMode', case when c.billing_interval = 'annual' and c.payment_terms = 'upfront'
      then 'annual_upfront' else 'monthly' end)
    order by coalesce(first_receipt.paid_at, first_receipt.available_at), c.id), '[]'::jsonb)
  into v_contracts
  from public.eva_finance_contracts c
  cross join lateral (
    select p.paid_at, r.available_at, r.reversed_at, r.status, p.status as payment_status, p.amount_cents
    from public.eva_finance_receivables r join public.eva_finance_payments p on p.id = r.payment_id
    where r.empresa_id = p_empresa_id and r.source_contract_id = c.id
    order by coalesce(p.paid_at, r.available_at, r.created_at), r.id limit 1
  ) first_receipt
  where c.empresa_id = p_empresa_id and c.cancelled_at is null
    and coalesce(c.product_id, private.eva_finance_contract_product_id(c.id)) = v_product.id
    and first_receipt.status = 'available' and first_receipt.reversed_at is null
    and first_receipt.payment_status = 'confirmed' and first_receipt.amount_cents >= c.gross_amount_cents
    and date_trunc('month', coalesce(first_receipt.paid_at, first_receipt.available_at)
      at time zone 'America/Sao_Paulo')::date = v_month;
  return jsonb_build_object('productCode', v_product.code, 'periodMonth', v_month,
    'policy', public.eva_product_commission_policy(v_product.code, (v_month + interval '1 month' - interval '1 day')::date)->'policy',
    'contracts', v_contracts);
end;
$$;

revoke all on function private.eva_product_commission_policies_guard() from public, anon, authenticated;
revoke all on function private.eva_product_commission_policy_json(private.eva_product_commission_policies) from public, anon, authenticated;
revoke all on function public.eva_product_commission_policy(text, date) from public, anon;
revoke all on function public.eva_product_commission_policy_publish(text, jsonb, text) from public, anon;
revoke all on function public.eva_product_commission_sources(uuid, text, date) from public, anon;
grant execute on function public.eva_product_commission_policy(text, date) to authenticated, service_role;
grant execute on function public.eva_product_commission_policy_publish(text, jsonb, text) to authenticated;
grant execute on function public.eva_product_commission_sources(uuid, text, date) to authenticated;

commit;
