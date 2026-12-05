-- MobiPedidos, Trem 2 (F6): cobrança dos módulos de IA no WhatsApp.
--
-- Decisão do dono (adendo de 07/11 do contrato do Trem 2): cada módulo é um add-on independente.
--   MOBIPEDIDOS_IA     dá a capability mobipedidos.ai_orders.
--   MOBIPEDIDOS_AUDIO  dá a capability mobipedidos.ai_audio e exige o módulo IA ligado (teste ou pago).
--   Sem combo. Cancelar a IA cancela também o Áudio. Teste de 14 dias, um por módulo e por loja.
--   Preço sempre do catálogo (public.eva_product_plans); nada fixo no código.
--
-- O que entra (aditivo; reaproveita a cobrança que já existe, sem segundo caminho):
-- * Catálogo: os dois módulos em eva_product_plans do MOBIPEDIDOS com metadata.kind = 'module'.
--   Nascem em RASCUNHO com preço provisório (IA 6900, Áudio 2000 centavos): o dono define o valor e
--   aprova. Sem aprovação, /subscribe recusa (product_checkout_plan_not_approved); o teste é grátis.
-- * Plano IA (R$ 199) volta para rascunho, só se nenhuma loja, venda ou assinatura usa esse plano.
-- * A assinatura de um módulo é uma linha em private.eva_product_subscriptions (mesmo lease, mesmo
--   recibo do Asaas, mesmo inbox, mesmo cancelamento, mesmo razão e comissão da assinatura do plano).
--   Coluna gerada billing_line separa 'plan' de cada módulo: uma assinatura aberta por linha e loja.
--   Módulo não troca de plano (check) e nunca vem de venda por link.
-- * private.eva_product_subscription_sync: mesmo corpo de 20261110180200; a linha de módulo não chama
--   mobipedidos_apply_plan, grava o aplicado e sincroniza as capabilities. "FREE" na linha de módulo
--   quer dizer módulo desligado.
-- * private.eva_mobipedidos_ai_module_trials: o teste de cada módulo por loja (uma vez, PK).
-- * private.eva_mobipedidos_ai_capabilities_sync: única escrita de mobipedidos.ai_orders/ai_audio no
--   entitlement_cache da loja, com linha em audit_log. Chamada no teste, no pagamento (inbox, que já é
--   idempotente pelo id do evento Asaas em eva_product_subscription_inbox_receipts), no vencimento
--   (desired_plan com carência), no cancelamento e na varredura do fim do teste.
-- * RPCs para a edge pedidos-ai-billing (logado): status (dono/admin/gerente), teste (dono/admin/gerente),
--   prepare e cancel (só dono, como o checkout do plano).
-- * Mesmo corpo, filtrando os módulos fora da lista de planos: eva_product_checkout_prepare,
--   eva_product_checkout_status, mobipedidos_plan_entitlement, eva_product_sale_plan, eva_product_sale_offer.
--
-- dono: Diretoria (Ederson) liga e desliga 'eva_mobipedidos_ai_billing' (pedidos_private.runtime_flags),
-- aprova preço dos módulos e agenda a varredura do teste; nenhum workflow mexe.
-- Desligado: flag 'eva_mobipedidos_ai_billing' nasce false; a edge também exige
-- EVA_PEDIDOS_AI_BILLING_ENABLED=true. Pagamento continua exigindo 'eva_paid_checkout' e a permissão de
-- efeitos do checkout (EVA_ASAAS_CHECKOUT_ENABLED + autorização exata empresa/MOBIPEDIDOS).
-- SECURITY DEFINER (justificativa): tabelas privadas sem GRANT; as públicas checam o papel na loja com
-- mobipedidos_require_role; search_path vazio e nomes qualificados.
-- Rollback: forward-fix (flag false; revogar os GRANTs das RPCs novas; as tabelas guardam a trilha).
begin;

insert into pedidos_private.runtime_flags (key, enabled, value)
values ('eva_mobipedidos_ai_billing', false, '{}'::jsonb)
on conflict (key) do nothing;

-- ---------------------------------------------------------------------------
-- 1. Catálogo
-- ---------------------------------------------------------------------------
insert into public.eva_product_plans(
  product_id, code, name, description, status, billing_interval,
  price_cents, setup_fee_cents, fidelity_months, early_termination_fee_cents, sort_order, metadata)
select p.id, seed.code, seed.name, seed.description, 'draft', 'monthly', seed.price_cents, 0, 0, null,
  seed.sort_order, seed.metadata
from public.eva_products p,
  (values
    ('MOBIPEDIDOS_IA', 'IA no WhatsApp',
     'A IA responde no WhatsApp da loja, tira dúvidas do cardápio e monta o pedido.',
     6900::bigint, 200,
     jsonb_build_object('kind', 'module', 'capability', 'mobipedidos.ai_orders', 'requires', '[]'::jsonb,
       'trialDays', 14, 'pricePlaceholder', true)),
    ('MOBIPEDIDOS_AUDIO', 'Áudio no WhatsApp',
     'A IA também entende mensagens de áudio. Exige o módulo IA no WhatsApp.',
     2000::bigint, 210,
     jsonb_build_object('kind', 'module', 'capability', 'mobipedidos.ai_audio',
       'requires', jsonb_build_array('MOBIPEDIDOS_IA'), 'trialDays', 14, 'pricePlaceholder', true))
  ) as seed(code, name, description, price_cents, sort_order, metadata)
where p.code = 'MOBIPEDIDOS'
on conflict (product_id, code) do nothing;

-- Plano IA (R$ 199) vai para rascunho: a IA passa a ser vendida como módulo. Só se ninguém o usa.
update public.eva_product_plans plan
set status = 'draft',
    metadata = plan.metadata || jsonb_build_object('draftedOn', '2026-11-07', 'draftReason', 'ia_sold_as_module')
from public.eva_products product
where product.id = plan.product_id and product.code = 'MOBIPEDIDOS' and plan.code = 'IA' and plan.status = 'approved'
  and not exists (select 1 from private.eva_product_subscriptions s
    where (s.plan_code = 'IA' or s.pending_plan_code = 'IA') and s.status <> 'CANCELLED')
  and not exists (select 1 from pedidos.entitlement_cache e
    where e.product_code = 'MOBIPEDIDOS' and e.capabilities ->> 'plan_code' = 'IA')
  and not exists (select 1 from private.eva_product_sales x
    where x.plan_code = 'IA' and x.status in ('OPEN', 'ACCEPTED', 'PAID'));

-- SECURITY DEFINER (justificativa): lê o catálogo para as funções privadas abaixo; sem GRANT.
create function private.eva_mobipedidos_ai_module_plan(p_code text)
returns public.eva_product_plans language sql stable security definer set search_path = '' as $$
  select plan.* from public.eva_product_plans plan
  join public.eva_products product on product.id = plan.product_id
  where product.code = 'MOBIPEDIDOS' and plan.code = p_code
    and plan.metadata ->> 'kind' = 'module' and plan.status <> 'retired';
$$;
revoke all on function private.eva_mobipedidos_ai_module_plan(text) from public, anon, authenticated, service_role;

-- SECURITY DEFINER (justificativa): lê pedidos_private.runtime_flags, que nenhum papel de API alcança; sem GRANT.
create function private.eva_mobipedidos_ai_billing_enabled()
returns boolean language sql stable security definer set search_path = '' as $$
  select coalesce((select f.enabled from pedidos_private.runtime_flags f where f.key = 'eva_mobipedidos_ai_billing'), false);
$$;
revoke all on function private.eva_mobipedidos_ai_billing_enabled() from public, anon, authenticated, service_role;

-- ---------------------------------------------------------------------------
-- 2. Assinatura de módulo na mesma tabela da assinatura do plano
-- ---------------------------------------------------------------------------
do $$
declare c record;
begin
  for c in
    select conname from pg_catalog.pg_constraint
    where conrelid = 'private.eva_product_subscriptions'::regclass and contype = 'c'
      and pg_catalog.pg_get_constraintdef(oid) ~ '\m(plan_code|desired_plan_code|applied_plan_code)\M'
      and pg_catalog.pg_get_constraintdef(oid) !~ 'pending_plan'
  loop
    execute format('alter table private.eva_product_subscriptions drop constraint %I', c.conname);
  end loop;
end $$;

alter table private.eva_product_subscriptions
  add constraint eva_product_subscriptions_plan_code_check
    check (plan_code in ('COMPLETO', 'IA', 'MOBIPEDIDOS_IA', 'MOBIPEDIDOS_AUDIO')),
  add constraint eva_product_subscriptions_desired_plan_code_check
    check (desired_plan_code in ('FREE', 'COMPLETO', 'IA', 'MOBIPEDIDOS_IA', 'MOBIPEDIDOS_AUDIO')),
  add constraint eva_product_subscriptions_applied_plan_code_check
    check (applied_plan_code is null or applied_plan_code in ('FREE', 'COMPLETO', 'IA', 'MOBIPEDIDOS_IA', 'MOBIPEDIDOS_AUDIO')),
  add column billing_line text generated always as (
    case when plan_code in ('MOBIPEDIDOS_IA', 'MOBIPEDIDOS_AUDIO') then plan_code else 'plan' end) stored;

-- Módulo: aplicado/desejado só o próprio código ou FREE (desligado); nunca troca de plano; sempre de uma loja.
alter table private.eva_product_subscriptions
  add constraint eva_product_subscriptions_module_line check (
    billing_line = 'plan'
    or (plan_change_status = 'NONE' and restaurant_id is not null and sale_id is null
      and desired_plan_code in ('FREE', plan_code)
      and (applied_plan_code is null or applied_plan_code in ('FREE', plan_code)))),
  add constraint eva_product_subscriptions_plan_line check (
    billing_line <> 'plan'
    or (desired_plan_code in ('FREE', 'COMPLETO', 'IA')
      and (applied_plan_code is null or applied_plan_code in ('FREE', 'COMPLETO', 'IA'))));

-- Uma assinatura aberta por loja e por linha (plano, cada módulo).
drop index private.eva_product_subscriptions_open_restaurant_idx;
create unique index eva_product_subscriptions_open_restaurant_idx
  on private.eva_product_subscriptions (product_id, restaurant_id, billing_line)
  where status in ('DRAFT', 'DISPATCHING', 'UNKNOWN', 'CREATED')
    and cancel_status in ('NONE', 'REQUESTED', 'PROVIDER_UNKNOWN');

create table private.eva_mobipedidos_ai_module_trials (
  restaurant_id uuid not null references pedidos.restaurants(id) on delete restrict,
  module_code text not null check (module_code in ('MOBIPEDIDOS_IA', 'MOBIPEDIDOS_AUDIO')),
  actor_user_id uuid not null,
  started_at timestamptz not null default now(),
  ends_at timestamptz not null,
  ended_at timestamptz,
  end_reason text check (end_reason is null or end_reason in ('expired', 'cancelled')),
  created_at timestamptz not null default now(),
  primary key (restaurant_id, module_code),
  check (ends_at > started_at),
  check ((ended_at is null) = (end_reason is null))
);
create index eva_mobipedidos_ai_module_trials_due_idx
  on private.eva_mobipedidos_ai_module_trials (ends_at) where ended_at is null;
alter table private.eva_mobipedidos_ai_module_trials enable row level security;
revoke all on private.eva_mobipedidos_ai_module_trials from public, anon, authenticated, service_role;
create policy eva_mobipedidos_ai_module_trials_service_only on private.eva_mobipedidos_ai_module_trials
  for all to service_role using (true) with check (true);

-- ---------------------------------------------------------------------------
-- 3. Estado de cada módulo e capabilities da loja
-- ---------------------------------------------------------------------------
-- Estado do módulo para a loja: active (pago e aplicado, inclui carência), trial, past_due (vencido fora da
-- carência), cancelled (assinatura cancelada ou teste encerrado), none.
-- SECURITY DEFINER (justificativa): lê as tabelas privadas da assinatura e do teste; sem GRANT.
create function private.eva_mobipedidos_ai_module_state(p_restaurant_id uuid, p_module_code text)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare s private.eva_product_subscriptions; t private.eva_mobipedidos_ai_module_trials;
  v_open private.eva_product_subscription_periods; v_paid boolean := false; v_trial boolean := false;
  v_past_due boolean := false; v_live boolean := false; v_state text;
begin
  select * into s from private.eva_product_subscriptions sub
  where sub.restaurant_id = p_restaurant_id and sub.product_code = 'MOBIPEDIDOS' and sub.billing_line = p_module_code
  order by (sub.status in ('DRAFT', 'DISPATCHING', 'UNKNOWN', 'CREATED') and sub.cancel_status = 'NONE') desc,
    sub.created_at desc, sub.id
  limit 1;
  select * into t from private.eva_mobipedidos_ai_module_trials x
  where x.restaurant_id = p_restaurant_id and x.module_code = p_module_code;
  if s.id is not null then
    v_live := s.status <> 'CANCELLED' and s.cancel_status = 'NONE';
    v_paid := v_live and s.applied_plan_code is not distinct from p_module_code;
    select * into v_open from private.eva_product_subscription_open_period(s.id);
    v_past_due := v_live and not v_paid and s.status = 'CREATED' and v_open.status = 'OVERDUE';
  end if;
  v_trial := t.restaurant_id is not null and t.ended_at is null and t.ends_at > now();
  v_state := case
    when v_paid then 'active'
    when v_trial then 'trial'
    when v_past_due then 'past_due'
    when v_live then 'none'
    when s.id is not null or t.restaurant_id is not null then 'cancelled'
    else 'none' end;
  return jsonb_build_object(
    'code', p_module_code,
    'state', v_state,
    'enabled', v_state in ('active', 'trial'),
    'trial_ends_at', t.ends_at,
    'trial_used', t.restaurant_id is not null,
    'next_due_at', case when v_live and v_open.id is not null then v_open.due_date end,
    'payment_pending', v_live and not v_paid and s.status in ('DRAFT', 'DISPATCHING', 'UNKNOWN', 'CREATED'),
    'payment_url', case when v_live and s.status = 'CREATED' and not v_paid then v_open.payment_url end,
    'subscription_key', case when v_live then s.id end);
end; $$;
revoke all on function private.eva_mobipedidos_ai_module_state(uuid, text) from public, anon, authenticated, service_role;

-- Única escrita das capabilities de IA no entitlement_cache. Idempotente: sem mudança, nada é gravado.
-- Áudio só com a IA ligada.
-- SECURITY DEFINER (justificativa): grava pedidos.entitlement_cache e audit_log; sem GRANT.
create function private.eva_mobipedidos_ai_capabilities_sync(p_restaurant_id uuid, p_reason text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare e pedidos.entitlement_cache; v_ai boolean; v_audio boolean; v_after jsonb;
begin
  select * into e from pedidos.entitlement_cache
  where restaurant_id = p_restaurant_id and product_code = 'MOBIPEDIDOS' for update;
  if e.id is null then return null; end if;
  v_ai := coalesce((private.eva_mobipedidos_ai_module_state(p_restaurant_id, 'MOBIPEDIDOS_IA') ->> 'enabled')::boolean, false);
  v_audio := v_ai and coalesce((private.eva_mobipedidos_ai_module_state(p_restaurant_id, 'MOBIPEDIDOS_AUDIO') ->> 'enabled')::boolean, false);
  v_after := jsonb_build_object('mobipedidos.ai_orders', v_ai, 'mobipedidos.ai_audio', v_audio);
  if e.capabilities @> v_after then return v_after || jsonb_build_object('changed', false); end if;
  update pedidos.entitlement_cache
  set capabilities = capabilities || v_after, source_version = source_version + 1, updated_at = now()
  where id = e.id;
  insert into pedidos_private.audit_log (tenant_id, restaurant_id, action, entity_type, entity_id, before_data, after_data)
  values (e.tenant_id, p_restaurant_id, 'eva.ai_modules', 'restaurant', p_restaurant_id,
    jsonb_build_object('mobipedidos.ai_orders', e.capabilities -> 'mobipedidos.ai_orders',
      'mobipedidos.ai_audio', e.capabilities -> 'mobipedidos.ai_audio'),
    v_after || jsonb_build_object('reason', left(coalesce(p_reason, ''), 40)));
  return v_after || jsonb_build_object('changed', true);
end; $$;
revoke all on function private.eva_mobipedidos_ai_capabilities_sync(uuid, text) from public, anon, authenticated, service_role;

-- Módulos exigidos (metadata.requires) ligados na loja.
-- SECURITY DEFINER (justificativa): lê catálogo e tabelas privadas; sem GRANT.
create function private.eva_mobipedidos_ai_module_requires_met(p_restaurant_id uuid, p_plan public.eva_product_plans)
returns boolean language sql stable security definer set search_path = '' as $$
  select coalesce(bool_and(coalesce((private.eva_mobipedidos_ai_module_state(p_restaurant_id, r.code) ->> 'enabled')::boolean, false)), true)
  from jsonb_array_elements_text(case when jsonb_typeof(p_plan.metadata -> 'requires') = 'array'
    then p_plan.metadata -> 'requires' else '[]'::jsonb end) as r(code);
$$;
revoke all on function private.eva_mobipedidos_ai_module_requires_met(uuid, public.eva_product_plans) from public, anon, authenticated, service_role;

-- ---------------------------------------------------------------------------
-- 4. Sync da assinatura: mesmo corpo de 20261110180200 com a linha de módulo
-- ---------------------------------------------------------------------------
-- SECURITY DEFINER (justificativa): único caminho para pedidos.mobipedidos_apply_plan (service_role); sem GRANT.
create or replace function private.eva_product_subscription_sync(p_subscription_id uuid)
returns text language plpgsql security definer set search_path = '' as $$
declare s private.eva_product_subscriptions; v_desired text; v_enabled boolean;
begin
  select * into strict s from private.eva_product_subscriptions where id = p_subscription_id for update;
  v_desired := private.eva_product_subscription_desired_plan(s.id);
  if v_desired is distinct from s.desired_plan_code then
    update private.eva_product_subscriptions set desired_plan_code = v_desired, version = version + 1, updated_at = now()
    where id = s.id;
    perform private.eva_product_subscription_record(s.id, 'desired-plan',
      jsonb_build_object('from', s.desired_plan_code, 'to', v_desired, 'version', s.version), null);
  end if;
  select coalesce(f.enabled, false) into v_enabled from pedidos_private.runtime_flags f where f.key = 'eva_paid_checkout';
  -- Módulo de IA: não mexe no plano da loja; liga ou desliga as capabilities do módulo.
  if s.billing_line <> 'plan' then
    if v_desired is not distinct from coalesce(s.applied_plan_code, 'FREE') then
      perform private.eva_mobipedidos_ai_capabilities_sync(s.restaurant_id, 'subscription');
      return 'unchanged';
    end if;
    if v_desired <> 'FREE' and not coalesce(v_enabled, false) then return 'flag_off'; end if;
    update private.eva_product_subscriptions set applied_plan_code = v_desired, version = version + 1, updated_at = now()
    where id = s.id;
    perform private.eva_product_subscription_record(s.id, 'module-applied',
      jsonb_build_object('from', coalesce(s.applied_plan_code, 'FREE'), 'to', v_desired, 'version', s.version), null);
    perform private.eva_mobipedidos_ai_capabilities_sync(s.restaurant_id, 'subscription');
    return 'applied';
  end if;
  if s.restaurant_id is null then
    -- Pagou depois de a venda vencer: o dinheiro entrou e não haverá loja. Uma pessoa resolve.
    if exists (select 1 from private.eva_product_sales x where x.id = s.sale_id and x.status in ('EXPIRED', 'CANCELLED'))
      and exists (select 1 from private.eva_product_subscription_periods p where p.subscription_id = s.id and p.status = 'RECEIVED') then
      perform private.eva_cobranca_travada(s.empresa_id, s.product_id, 'product.sale', s.sale_id, 'venda_produto_paga_vencida',
        jsonb_build_object('subscriptionId', s.id));
    end if;
    if v_desired = 'FREE' or not coalesce(v_enabled, false) then return 'no_store'; end if;
    update private.eva_product_sales set status = 'PAID', paid_at = now(), updated_at = now()
    where id = s.sale_id and status = 'ACCEPTED';
    return 'sale_paid';
  end if;
  if v_desired is not distinct from coalesce(s.applied_plan_code, 'FREE') then return 'unchanged'; end if;
  if v_desired <> 'FREE' and not coalesce(v_enabled, false) then return 'flag_off'; end if;
  if v_desired = 'FREE' and exists (select 1 from private.eva_product_subscriptions o
    where o.product_id = s.product_id and o.restaurant_id = s.restaurant_id and o.id <> s.id
      and o.billing_line = 'plan'
      and private.eva_product_subscription_desired_plan(o.id) <> 'FREE') then
    update private.eva_product_subscriptions set applied_plan_code = 'FREE', version = version + 1, updated_at = now()
    where id = s.id;
    perform private.eva_product_subscription_record(s.id, 'plan-superseded',
      jsonb_build_object('from', coalesce(s.applied_plan_code, 'FREE'), 'version', s.version), null);
    return 'superseded';
  end if;
  perform pedidos.mobipedidos_apply_plan(s.restaurant_id, v_desired);
  update private.eva_product_subscriptions set applied_plan_code = v_desired, version = version + 1, updated_at = now()
  where id = s.id;
  perform private.eva_product_subscription_record(s.id, 'plan-applied',
    jsonb_build_object('from', coalesce(s.applied_plan_code, 'FREE'), 'to', v_desired, 'version', s.version), null);
  return 'applied';
end; $$;
revoke all on function private.eva_product_subscription_sync(uuid) from public, anon, authenticated, service_role;

-- ---------------------------------------------------------------------------
-- 5. Módulos fora da lista de planos (mesmos corpos, com o filtro)
-- ---------------------------------------------------------------------------
-- Mesmo corpo de 20261023152200: módulo nunca vira plano da loja.
-- padrao-eva: nome-livre função existente desde 20261023152200, chamada por mobipedidos_apply_plan; renomear quebraria quem a chama.
create or replace function pedidos_private.mobipedidos_plan_entitlement(p_plan_code text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_plan jsonb;
begin
  if to_regclass('public.eva_product_plans') is null then
    return null;
  end if;
  execute $sql$
    select jsonb_build_object(
      'plan_code', plan.code,
      'capabilities', jsonb_build_object('plan_code', plan.code)
        || case when jsonb_typeof(plan.metadata -> 'featureFlags') = 'object'
                then plan.metadata -> 'featureFlags' else '{}'::jsonb end,
      'limits', case when jsonb_typeof(plan.metadata -> 'limits') = 'object'
                     then jsonb_strip_nulls(plan.metadata -> 'limits') else '{}'::jsonb end)
    from public.eva_product_plans plan
    join public.eva_products product on product.id = plan.product_id
    where product.code = 'MOBIPEDIDOS'
      and plan.code = upper(btrim($1))
      and plan.status = 'approved'
      and coalesce(plan.metadata ->> 'kind', 'plan') <> 'module'
  $sql$ into v_plan using p_plan_code;
  return v_plan;
end;
$$;
revoke all on function pedidos_private.mobipedidos_plan_entitlement(text) from public, anon, authenticated, service_role;

-- Mesmo corpo de 20261110180200, sem módulos.
-- SECURITY DEFINER (justificativa): lê o catálogo para a edge pública; sem GRANT.
create or replace function private.eva_product_sale_plan(p_product_id uuid, p_code text)
returns public.eva_product_plans language sql stable security definer set search_path = '' as $$
  select plan.* from public.eva_product_plans plan
  where plan.product_id = p_product_id and plan.code = p_code and plan.status = 'approved'
    and plan.billing_interval = 'monthly' and plan.price_cents > 0 and coalesce(plan.setup_fee_cents, 0) = 0
    and coalesce(plan.metadata ->> 'kind', 'plan') <> 'module';
$$;
revoke all on function private.eva_product_sale_plan(uuid, text) from public, anon, authenticated, service_role;

-- Mesmo corpo de 20261110240000, sem módulos na oferta.
-- SECURITY DEFINER (justificativa): lê flag, catálogo e tabela privada; EXECUTE só service_role e checa auth.role().
create or replace function public.eva_product_sale_offer(p_token_hash text default null)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_gate jsonb; v_sale private.eva_product_sales; v_plans jsonb;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'product_sale_access_denied' using errcode = '42501'; end if;
  v_gate := private.eva_product_sale_gate();
  if v_gate is null then return jsonb_build_object('sellable', false, 'plans', '[]'::jsonb, 'terms', null, 'sale', null); end if;
  if p_token_hash is not null then
    select * into v_sale from private.eva_product_sales where token_hash = p_token_hash;
    if v_sale.id is null or not (v_sale.status = 'OPEN'
      or (v_sale.status = 'ACCEPTED' and private.eva_product_sale_retryable(v_sale.subscription_id))) then
      raise exception 'product_sale_link_invalid' using errcode = '42501'; end if;
    if v_sale.valid_until < (now() at time zone 'America/Sao_Paulo')::date then
      raise exception 'product_sale_link_expired' using errcode = '42501'; end if;
  elsif (v_gate ->> 'selfService')::boolean is not true then
    return jsonb_build_object('sellable', false, 'plans', '[]'::jsonb, 'terms', null, 'sale', null);
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('code', plan.code, 'name', plan.name, 'priceCents', plan.price_cents,
      'ordersPerMonth', case when plan.metadata #>> '{limits,orders_per_month}' ~ '^[0-9]{1,9}$'
        then (plan.metadata #>> '{limits,orders_per_month}')::bigint end)
      order by plan.sort_order, plan.code), '[]'::jsonb)
  into v_plans from public.eva_product_plans plan
  where plan.product_id = (v_gate ->> 'productId')::uuid and plan.status = 'approved' and plan.price_cents > 0
    and plan.billing_interval = 'monthly' and coalesce(plan.setup_fee_cents, 0) = 0
    and coalesce(plan.metadata ->> 'kind', 'plan') <> 'module'
    and (v_sale.id is null or plan.id = v_sale.plan_id);
  return jsonb_build_object('sellable', true, 'plans', v_plans,
    'terms', jsonb_build_object('version', v_gate ->> 'termsVersion', 'url', v_gate ->> 'termsUrl'),
    'sale', case when v_sale.id is not null then jsonb_build_object('planCode', v_sale.plan_code, 'validUntil', v_sale.valid_until) end);
end; $$;
revoke all on function public.eva_product_sale_offer(text) from public, anon, authenticated, service_role;
grant execute on function public.eva_product_sale_offer(text) to service_role;

-- Mesmo corpo de 20261106153000; a assinatura aberta procurada é só a do plano (billing_line = 'plan').
-- SECURITY DEFINER (justificativa): grava a assinatura em tabela privada; só authenticated e só o merchant_owner da loja (mobipedidos_require_role).
create or replace function public.eva_product_checkout_prepare(p_input jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_actor uuid := auth.uid(); v_gate jsonb; v_plan public.eva_product_plans; v_restaurant uuid; v_key uuid;
  v_customer jsonb; v_document text; v_phone text; v_name text; s private.eva_product_subscriptions; v_id uuid;
begin
  if v_actor is null or jsonb_typeof(p_input) is distinct from 'object' then
    raise exception 'product_checkout_access_denied' using errcode = '42501'; end if;
  if p_input ->> 'product_code' is distinct from 'MOBIPEDIDOS'
    or coalesce(p_input ->> 'restaurant_id', '') !~ '^[0-9a-f]{8}-([0-9a-f]{4}-){3}[0-9a-f]{12}$'
    or coalesce(p_input ->> 'idempotency_key', '') !~ '^[0-9a-f]{8}-([0-9a-f]{4}-){3}[0-9a-f]{12}$'
    or coalesce(p_input ->> 'plan_code', '') not in ('COMPLETO', 'IA')
    or jsonb_typeof(p_input -> 'customer') is distinct from 'object' then
    raise exception 'product_checkout_invalid_input' using errcode = '22023'; end if;
  v_restaurant := (p_input ->> 'restaurant_id')::uuid;
  v_key := (p_input ->> 'idempotency_key')::uuid;
  -- Só o dono da loja contrata (o mesmo papel que a EVA provisiona).
  perform pedidos_private.mobipedidos_require_role(v_restaurant, array['merchant_owner']::pedidos.membership_role[], 'BILLING');
  v_gate := private.eva_product_checkout_gate('MOBIPEDIDOS');
  if v_gate is null then raise exception 'product_checkout_not_sellable' using errcode = '42501'; end if;
  select * into v_plan from public.eva_product_plans
  where product_id = (v_gate ->> 'productId')::uuid and code = p_input ->> 'plan_code'
    and status = 'approved' and billing_interval = 'monthly' and price_cents > 0
    and coalesce(setup_fee_cents, 0) = 0;
  if v_plan.id is null then raise exception 'product_checkout_plan_not_approved' using errcode = '42501'; end if;
  if not exists (select 1 from pedidos.entitlement_cache e where e.restaurant_id = v_restaurant and e.product_code = 'MOBIPEDIDOS') then
    raise exception 'product_checkout_store_not_provisioned' using errcode = '42501'; end if;
  v_customer := p_input -> 'customer';
  v_name := btrim(coalesce(v_customer ->> 'legal_name', ''));
  v_document := coalesce(v_customer ->> 'document', '');
  v_phone := coalesce(v_customer ->> 'phone', '');
  if length(v_name) not between 3 and 180 or v_document !~ '^([0-9]{11}|[0-9]{14})$' or v_phone !~ '^[0-9]{10,13}$' then
    raise exception 'product_checkout_invalid_customer' using errcode = '22023'; end if;

  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('product-checkout:' || v_restaurant, 0));
  select * into s from private.eva_product_subscriptions where actor_user_id = v_actor and idempotency_key = v_key;
  if s.id is not null then
    if s.restaurant_id is distinct from v_restaurant or s.plan_code is distinct from p_input ->> 'plan_code' then
      raise exception 'product_checkout_idempotency_conflict' using errcode = '23505'; end if;
    return private.eva_product_subscription_context(s);
  end if;
  select * into s from private.eva_product_subscriptions
  where product_id = (v_gate ->> 'productId')::uuid and restaurant_id = v_restaurant and billing_line = 'plan'
    and status in ('DRAFT', 'DISPATCHING', 'UNKNOWN', 'CREATED')
    and cancel_status in ('NONE', 'REQUESTED', 'PROVIDER_UNKNOWN')
  for update;
  if s.id is not null then
    -- A anterior pode seguir cobrando: nova só depois de o Asaas confirmar o cancelamento.
    if s.cancel_status <> 'NONE' then
      raise exception 'product_checkout_cancellation_pending' using errcode = '42501'; end if;
    if s.status = 'DRAFT' then
      -- Nada saiu para o Asaas: o dono ainda pode trocar plano e dados.
      update private.eva_product_subscriptions set plan_id = v_plan.id, plan_code = v_plan.code,
        amount_cents = v_plan.price_cents, customer_legal_name = v_name, customer_document = v_document,
        customer_phone = v_phone, actor_user_id = v_actor, idempotency_key = v_key,
        first_due_date = (now() at time zone 'America/Sao_Paulo')::date, version = version + 1, updated_at = now()
      where id = s.id returning * into s;
      return private.eva_product_subscription_context(s);
    end if;
    if s.plan_code is distinct from v_plan.code then
      raise exception 'product_checkout_existing_subscription' using errcode = '42501'; end if;
    return private.eva_product_subscription_context(s);
  end if;
  v_id := gen_random_uuid();
  insert into private.eva_product_subscriptions(id, empresa_id, product_id, product_code, plan_id, plan_code, restaurant_id,
    actor_user_id, idempotency_key, external_reference, amount_cents, first_due_date,
    customer_legal_name, customer_document, customer_phone)
  values (v_id, (v_gate ->> 'empresaId')::uuid, (v_gate ->> 'productId')::uuid, 'MOBIPEDIDOS', v_plan.id, v_plan.code,
    v_restaurant, v_actor, v_key, 'EVA-MP-' || replace(v_id::text, '-', ''), v_plan.price_cents,
    (now() at time zone 'America/Sao_Paulo')::date, v_name, v_document, v_phone)
  returning * into s;
  perform private.eva_product_subscription_record(s.id, 'prepared',
    jsonb_build_object('planCode', s.plan_code, 'amountCents', s.amount_cents), v_actor);
  return private.eva_product_subscription_context(s);
end; $$;
revoke all on function public.eva_product_checkout_prepare(jsonb) from public, anon, authenticated, service_role;
grant execute on function public.eva_product_checkout_prepare(jsonb) to authenticated;

-- Mesmo corpo de 20261110180000; só a assinatura e os planos da linha 'plan'.
-- SECURITY DEFINER (justificativa): as tabelas são privadas, sem GRANT para o navegador. A função checa o
-- papel na loja antes de ler e só lê a loja pedida. GRANT só para authenticated.
create or replace function public.eva_product_checkout_status(p_restaurant_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  s private.eva_product_subscriptions;
  v_received private.eva_product_subscription_periods;
  v_open_period private.eva_product_subscription_periods;
  v_subscription jsonb;
  v_plans jsonb;
  v_pending jsonb;
  v_grace date;
begin
  perform pedidos_private.mobipedidos_require_role(p_restaurant_id,
    array['merchant_owner', 'merchant_admin', 'manager']::pedidos.membership_role[], 'BILLING');

  select coalesce(jsonb_agg(jsonb_build_object(
      'code', plan.code, 'name', plan.name, 'priceCents', plan.price_cents,
      'ordersPerMonth', case when plan.metadata #>> '{limits,orders_per_month}' ~ '^[0-9]{1,9}$'
        then (plan.metadata #>> '{limits,orders_per_month}')::bigint end)
      order by plan.sort_order, plan.code), '[]'::jsonb)
  into v_plans
  from public.eva_product_plans plan
  join public.eva_products product on product.id = plan.product_id
  where product.code = 'MOBIPEDIDOS' and plan.status = 'approved'
    and coalesce(plan.metadata ->> 'kind', 'plan') <> 'module';

  -- A aberta primeiro; sem aberta, a mais recente (cancelada ou com falha).
  select * into s from private.eva_product_subscriptions sub
  where sub.restaurant_id = p_restaurant_id and sub.product_code = 'MOBIPEDIDOS' and sub.billing_line = 'plan'
  order by (sub.status in ('DRAFT', 'DISPATCHING', 'UNKNOWN', 'CREATED') and sub.cancel_status = 'NONE') desc,
    sub.created_at desc, sub.id
  limit 1;

  if s.id is not null then
    select * into v_received from private.eva_product_subscription_periods p
    where p.subscription_id = s.id and p.status = 'RECEIVED' order by p.due_date desc limit 1;
    -- Cobrança em aberto: a mais antiga ainda não paga.
    select * into v_open_period from private.eva_product_subscription_open_period(s.id);
    v_grace := private.eva_product_subscription_grace_until(s.id);

    v_subscription := jsonb_build_object(
      'subscriptionKey', s.id, 'planCode', s.plan_code, 'amountCents', s.amount_cents,
      'status', s.status, 'cancelStatus', s.cancel_status,
      'desiredPlanCode', s.desired_plan_code, 'appliedPlanCode', s.applied_plan_code,
      'createdAt', s.created_at, 'updatedAt', s.updated_at,
      'lastPaidDueDate', v_received.due_date,
      'pendingPlanCode', s.pending_plan_code,
      'graceUntil', v_grace,
      'inGrace', coalesce(v_grace >= (now() at time zone 'America/Sao_Paulo')::date, false),
      'openPayment', case when v_open_period.id is not null and s.cancel_status = 'NONE' then jsonb_build_object(
        'dueDate', v_open_period.due_date, 'status', v_open_period.status,
        -- O link é o deste período: o Asaas não avisa o lojista da renovação.
        'paymentUrl', v_open_period.payment_url) end);
  end if;

  select coalesce(jsonb_agg(jsonb_build_object('subscriptionKey', sub.id, 'planCode', sub.plan_code,
      'cancelStatus', sub.cancel_status) order by sub.updated_at desc), '[]'::jsonb)
  into v_pending
  from (select * from private.eva_product_subscriptions x
        where x.restaurant_id = p_restaurant_id and x.product_code = 'MOBIPEDIDOS' and x.billing_line = 'plan'
          and x.cancel_status in ('REQUESTED', 'PROVIDER_UNKNOWN')
        order by x.updated_at desc limit 5) sub;

  return jsonb_build_object(
    'restaurantId', p_restaurant_id,
    'sellable', private.eva_product_checkout_gate('MOBIPEDIDOS') is not null,
    'canManage', pedidos_private.has_restaurant_role(p_restaurant_id, array['merchant_owner']::pedidos.membership_role[]),
    'graceDays', private.eva_product_commercial_grace_days(),
    'plans', v_plans,
    'subscription', v_subscription,
    'pendingProviderCancellations', v_pending);
end; $$;
revoke all on function public.eva_product_checkout_status(uuid) from public, anon, authenticated, service_role;
grant execute on function public.eva_product_checkout_status(uuid) to authenticated;

-- ---------------------------------------------------------------------------
-- 6. RPCs da edge pedidos-ai-billing
-- ---------------------------------------------------------------------------
-- Estado dos módulos da loja. Antes de ler, acerta as capabilities (fim de teste sem varredura).
-- SECURITY DEFINER (justificativa): lê tabelas privadas e acerta o entitlement da loja pedida; só
-- authenticated com papel dono/admin/gerente na loja.
create function public.eva_mobipedidos_ai_modules_status(p_restaurant_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_modules jsonb;
begin
  if auth.uid() is null then raise exception 'pedidos_ai_billing_access_denied' using errcode = '42501'; end if;
  perform pedidos_private.mobipedidos_require_role(p_restaurant_id,
    array['merchant_owner', 'merchant_admin', 'manager']::pedidos.membership_role[], 'BILLING');
  perform private.eva_mobipedidos_ai_capabilities_sync(p_restaurant_id, 'status');
  select coalesce(jsonb_agg(private.eva_mobipedidos_ai_module_state(p_restaurant_id, plan.code)
      || jsonb_build_object(
        'name', plan.name,
        'price_cents', plan.price_cents,
        'price_approved', plan.status = 'approved',
        'trial_days', case when plan.metadata ->> 'trialDays' ~ '^[0-9]{1,2}$' then (plan.metadata ->> 'trialDays')::integer else 14 end,
        'requires', case when jsonb_typeof(plan.metadata -> 'requires') = 'array' then plan.metadata -> 'requires' else '[]'::jsonb end)
      order by plan.sort_order, plan.code), '[]'::jsonb)
  into v_modules
  from public.eva_product_plans plan
  join public.eva_products product on product.id = plan.product_id
  where product.code = 'MOBIPEDIDOS' and plan.metadata ->> 'kind' = 'module' and plan.status <> 'retired';
  return jsonb_build_object(
    'restaurant_id', p_restaurant_id,
    'enabled', private.eva_mobipedidos_ai_billing_enabled(),
    'sellable', private.eva_product_checkout_gate('MOBIPEDIDOS') is not null,
    'can_manage', pedidos_private.has_restaurant_role(p_restaurant_id, array['merchant_owner']::pedidos.membership_role[]),
    'modules', v_modules);
end; $$;
revoke all on function public.eva_mobipedidos_ai_modules_status(uuid) from public, anon, authenticated, service_role;
grant execute on function public.eva_mobipedidos_ai_modules_status(uuid) to authenticated;

-- Teste grátis do módulo: uma vez por módulo e por loja. Áudio exige a IA ligada. Não fala com o Asaas.
-- SECURITY DEFINER (justificativa): grava o teste em tabela privada e as capabilities da loja; só
-- authenticated com papel dono/admin/gerente na loja e com a flag ligada.
create function public.eva_mobipedidos_ai_module_trial_start(p_restaurant_id uuid, p_module_code text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_actor uuid := auth.uid(); v_plan public.eva_product_plans; v_days integer; v_state jsonb;
begin
  if v_actor is null then raise exception 'pedidos_ai_billing_access_denied' using errcode = '42501'; end if;
  if coalesce(p_module_code, '') not in ('MOBIPEDIDOS_IA', 'MOBIPEDIDOS_AUDIO') then
    raise exception 'pedidos_ai_billing_invalid_input' using errcode = '22023'; end if;
  perform pedidos_private.mobipedidos_require_role(p_restaurant_id,
    array['merchant_owner', 'merchant_admin', 'manager']::pedidos.membership_role[], 'BILLING');
  if not private.eva_mobipedidos_ai_billing_enabled() then
    raise exception 'pedidos_ai_billing_disabled' using errcode = '42501'; end if;
  v_plan := private.eva_mobipedidos_ai_module_plan(p_module_code);
  if v_plan.id is null then raise exception 'pedidos_ai_billing_module_unavailable' using errcode = '42501'; end if;
  if not exists (select 1 from pedidos.entitlement_cache e where e.restaurant_id = p_restaurant_id and e.product_code = 'MOBIPEDIDOS') then
    raise exception 'product_checkout_store_not_provisioned' using errcode = '42501'; end if;
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('pedidos-ai-billing:' || p_restaurant_id, 0));
  if not private.eva_mobipedidos_ai_module_requires_met(p_restaurant_id, v_plan) then
    raise exception 'pedidos_ai_billing_requires_module' using errcode = '42501'; end if;
  v_state := private.eva_mobipedidos_ai_module_state(p_restaurant_id, p_module_code);
  if v_state ->> 'state' = 'active' then
    raise exception 'pedidos_ai_billing_already_active' using errcode = '42501'; end if;
  v_days := case when v_plan.metadata ->> 'trialDays' ~ '^[0-9]{1,2}$'
    then least(greatest((v_plan.metadata ->> 'trialDays')::integer, 1), 30) else 14 end;
  insert into private.eva_mobipedidos_ai_module_trials(restaurant_id, module_code, actor_user_id, started_at, ends_at)
  values (p_restaurant_id, p_module_code, v_actor, now(), now() + make_interval(days => v_days))
  on conflict (restaurant_id, module_code) do nothing;
  if not found then raise exception 'pedidos_ai_billing_trial_used' using errcode = '42501'; end if;
  perform private.eva_mobipedidos_ai_capabilities_sync(p_restaurant_id, 'trial_started');
  return private.eva_mobipedidos_ai_module_state(p_restaurant_id, p_module_code);
end; $$;
revoke all on function public.eva_mobipedidos_ai_module_trial_start(uuid, text) from public, anon, authenticated, service_role;
grant execute on function public.eva_mobipedidos_ai_module_trial_start(uuid, text) to authenticated;

-- Rascunho da assinatura do módulo, com o preço aprovado do catálogo. Mesmo formato de
-- eva_product_checkout_prepare: a edge segue com o mesmo runner (lease, Asaas, recibo).
-- Sem cliente no pedido, usa o da última assinatura da loja. Com teste ativo, a primeira cobrança
-- vence no fim do teste.
-- SECURITY DEFINER (justificativa): grava a assinatura em tabela privada; só authenticated e só o
-- merchant_owner da loja, com a flag ligada.
create function public.eva_mobipedidos_ai_module_prepare(p_input jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_actor uuid := auth.uid(); v_gate jsonb; v_plan public.eva_product_plans; v_restaurant uuid; v_key uuid;
  v_code text; v_customer jsonb; v_document text; v_phone text; v_name text; s private.eva_product_subscriptions;
  v_last private.eva_product_subscriptions; v_id uuid; v_due date; v_trial_end timestamptz;
begin
  if v_actor is null or jsonb_typeof(p_input) is distinct from 'object' then
    raise exception 'pedidos_ai_billing_access_denied' using errcode = '42501'; end if;
  v_code := p_input ->> 'module_code';
  if coalesce(p_input ->> 'restaurant_id', '') !~ '^[0-9a-f]{8}-([0-9a-f]{4}-){3}[0-9a-f]{12}$'
    or coalesce(p_input ->> 'idempotency_key', '') !~ '^[0-9a-f]{8}-([0-9a-f]{4}-){3}[0-9a-f]{12}$'
    or coalesce(v_code, '') not in ('MOBIPEDIDOS_IA', 'MOBIPEDIDOS_AUDIO')
    or (p_input ? 'customer' and jsonb_typeof(p_input -> 'customer') is distinct from 'object') then
    raise exception 'pedidos_ai_billing_invalid_input' using errcode = '22023'; end if;
  v_restaurant := (p_input ->> 'restaurant_id')::uuid;
  v_key := (p_input ->> 'idempotency_key')::uuid;
  perform pedidos_private.mobipedidos_require_role(v_restaurant, array['merchant_owner']::pedidos.membership_role[], 'BILLING');
  if not private.eva_mobipedidos_ai_billing_enabled() then
    raise exception 'pedidos_ai_billing_disabled' using errcode = '42501'; end if;
  v_gate := private.eva_product_checkout_gate('MOBIPEDIDOS');
  if v_gate is null then raise exception 'product_checkout_not_sellable' using errcode = '42501'; end if;
  v_plan := private.eva_mobipedidos_ai_module_plan(v_code);
  if v_plan.id is null or v_plan.status <> 'approved' or v_plan.billing_interval is distinct from 'monthly'
    or coalesce(v_plan.price_cents, 0) <= 0 or coalesce(v_plan.setup_fee_cents, 0) <> 0 then
    raise exception 'product_checkout_plan_not_approved' using errcode = '42501'; end if;
  if not exists (select 1 from pedidos.entitlement_cache e where e.restaurant_id = v_restaurant and e.product_code = 'MOBIPEDIDOS') then
    raise exception 'product_checkout_store_not_provisioned' using errcode = '42501'; end if;

  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('product-checkout:' || v_restaurant, 0));
  select * into s from private.eva_product_subscriptions where actor_user_id = v_actor and idempotency_key = v_key;
  if s.id is not null then
    if s.restaurant_id is distinct from v_restaurant or s.plan_code is distinct from v_code then
      raise exception 'product_checkout_idempotency_conflict' using errcode = '23505'; end if;
    return private.eva_product_subscription_context(s);
  end if;
  if not private.eva_mobipedidos_ai_module_requires_met(v_restaurant, v_plan) then
    raise exception 'pedidos_ai_billing_requires_module' using errcode = '42501'; end if;

  if jsonb_typeof(p_input -> 'customer') = 'object' then
    v_customer := p_input -> 'customer';
    v_name := btrim(coalesce(v_customer ->> 'legal_name', ''));
    v_document := coalesce(v_customer ->> 'document', '');
    v_phone := coalesce(v_customer ->> 'phone', '');
  else
    select * into v_last from private.eva_product_subscriptions x
    where x.restaurant_id = v_restaurant and x.product_code = 'MOBIPEDIDOS'
    order by x.created_at desc, x.id limit 1;
    if v_last.id is null then
      raise exception 'pedidos_ai_billing_customer_required' using errcode = '22023'; end if;
    v_name := v_last.customer_legal_name; v_document := v_last.customer_document; v_phone := v_last.customer_phone;
  end if;
  if length(v_name) not between 3 and 180 or v_document !~ '^([0-9]{11}|[0-9]{14})$' or v_phone !~ '^[0-9]{10,13}$' then
    raise exception 'product_checkout_invalid_customer' using errcode = '22023'; end if;

  select t.ends_at into v_trial_end from private.eva_mobipedidos_ai_module_trials t
  where t.restaurant_id = v_restaurant and t.module_code = v_code and t.ended_at is null and t.ends_at > now();
  v_due := greatest((now() at time zone 'America/Sao_Paulo')::date,
    coalesce((v_trial_end at time zone 'America/Sao_Paulo')::date, (now() at time zone 'America/Sao_Paulo')::date));

  select * into s from private.eva_product_subscriptions
  where product_id = (v_gate ->> 'productId')::uuid and restaurant_id = v_restaurant and billing_line = v_code
    and status in ('DRAFT', 'DISPATCHING', 'UNKNOWN', 'CREATED')
    and cancel_status in ('NONE', 'REQUESTED', 'PROVIDER_UNKNOWN')
  for update;
  if s.id is not null then
    if s.cancel_status <> 'NONE' then
      raise exception 'product_checkout_cancellation_pending' using errcode = '42501'; end if;
    if s.status = 'DRAFT' then
      update private.eva_product_subscriptions set plan_id = v_plan.id, amount_cents = v_plan.price_cents,
        customer_legal_name = v_name, customer_document = v_document, customer_phone = v_phone,
        actor_user_id = v_actor, idempotency_key = v_key, first_due_date = v_due, version = version + 1, updated_at = now()
      where id = s.id returning * into s;
    end if;
    return private.eva_product_subscription_context(s);
  end if;
  v_id := gen_random_uuid();
  insert into private.eva_product_subscriptions(id, empresa_id, product_id, product_code, plan_id, plan_code, restaurant_id,
    actor_user_id, idempotency_key, external_reference, amount_cents, first_due_date,
    customer_legal_name, customer_document, customer_phone)
  values (v_id, (v_gate ->> 'empresaId')::uuid, (v_gate ->> 'productId')::uuid, 'MOBIPEDIDOS', v_plan.id, v_plan.code,
    v_restaurant, v_actor, v_key, 'EVA-MP-' || replace(v_id::text, '-', ''), v_plan.price_cents,
    v_due, v_name, v_document, v_phone)
  returning * into s;
  perform private.eva_product_subscription_record(s.id, 'prepared',
    jsonb_build_object('planCode', s.plan_code, 'amountCents', s.amount_cents, 'module', true), v_actor);
  return private.eva_product_subscription_context(s);
end; $$;
revoke all on function public.eva_mobipedidos_ai_module_prepare(jsonb) from public, anon, authenticated, service_role;
grant execute on function public.eva_mobipedidos_ai_module_prepare(jsonb) to authenticated;

-- Cancela o módulo: encerra o teste e devolve as assinaturas abertas que a edge cancela pelo caminho de
-- sempre (eva_product_checkout_cancel + DELETE no Asaas). Cancelar a IA cancela também o Áudio.
-- Não depende da flag: desligar nunca fica preso.
-- SECURITY DEFINER (justificativa): grava em tabelas privadas e nas capabilities da loja; só authenticated e
-- só o merchant_owner da loja.
create function public.eva_mobipedidos_ai_module_cancel(p_restaurant_id uuid, p_module_code text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_actor uuid := auth.uid(); v_codes text[]; v_keys jsonb; v_trials integer;
begin
  if v_actor is null then raise exception 'pedidos_ai_billing_access_denied' using errcode = '42501'; end if;
  if coalesce(p_module_code, '') not in ('MOBIPEDIDOS_IA', 'MOBIPEDIDOS_AUDIO') then
    raise exception 'pedidos_ai_billing_invalid_input' using errcode = '22023'; end if;
  perform pedidos_private.mobipedidos_require_role(p_restaurant_id, array['merchant_owner']::pedidos.membership_role[], 'BILLING');
  v_codes := case p_module_code when 'MOBIPEDIDOS_IA' then array['MOBIPEDIDOS_IA', 'MOBIPEDIDOS_AUDIO']
    else array['MOBIPEDIDOS_AUDIO'] end;
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('pedidos-ai-billing:' || p_restaurant_id, 0));
  update private.eva_mobipedidos_ai_module_trials set ended_at = now(), end_reason = 'cancelled'
  where restaurant_id = p_restaurant_id and module_code = any (v_codes) and ended_at is null and ends_at > now();
  get diagnostics v_trials = row_count;
  select coalesce(jsonb_agg(s.id order by s.billing_line desc, s.created_at), '[]'::jsonb) into v_keys
  from private.eva_product_subscriptions s
  where s.restaurant_id = p_restaurant_id and s.product_code = 'MOBIPEDIDOS' and s.billing_line = any (v_codes)
    and s.status <> 'CANCELLED' and s.cancel_status = 'NONE';
  perform private.eva_mobipedidos_ai_capabilities_sync(p_restaurant_id, 'cancelled');
  return jsonb_build_object('modules', to_jsonb(v_codes), 'trials_ended', v_trials, 'subscription_keys', v_keys);
end; $$;
revoke all on function public.eva_mobipedidos_ai_module_cancel(uuid, text) from public, anon, authenticated, service_role;
grant execute on function public.eva_mobipedidos_ai_module_cancel(uuid, text) to authenticated;

-- ---------------------------------------------------------------------------
-- 7. Fim do teste
-- ---------------------------------------------------------------------------
-- Encerra os testes vencidos e desliga as capabilities. Roda pelo pg_cron (SQL direto, sem edge).
-- SECURITY DEFINER (justificativa): grava tabela privada e entitlement; sem GRANT (só o dono do banco/cron).
create function private.eva_mobipedidos_ai_trial_expire_due(p_limit integer default 200)
returns integer language plpgsql security definer set search_path = '' as $$
declare v_restaurants uuid[];
begin
  with due as (
    select t.restaurant_id, t.module_code from private.eva_mobipedidos_ai_module_trials t
    where t.ended_at is null and t.ends_at <= now()
    order by t.ends_at limit greatest(least(coalesce(p_limit, 200), 1000), 1)
    for update skip locked
  ), ended as (
    update private.eva_mobipedidos_ai_module_trials t set ended_at = t.ends_at, end_reason = 'expired'
    from due where t.restaurant_id = due.restaurant_id and t.module_code = due.module_code
    returning t.restaurant_id
  )
  select coalesce(array_agg(distinct restaurant_id), array[]::uuid[]) into v_restaurants from ended;
  perform private.eva_mobipedidos_ai_capabilities_sync(r, 'trial_expired') from unnest(v_restaurants) as r;
  return coalesce(array_length(v_restaurants, 1), 0);
end; $$;
revoke all on function private.eva_mobipedidos_ai_trial_expire_due(integer) from public, anon, authenticated, service_role;

-- O dono agenda quando ligar a venda. Desfazer: select pedidos_private.mobipedidos_unschedule_worker('ai-trial-expire').
create function private.eva_mobipedidos_ai_trial_expire_schedule(p_schedule text default null)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_job_name text := 'mobipedidos:ai-trial-expire';
  v_schedule text := coalesce(nullif(btrim(p_schedule), ''), '*/15 * * * *');
  v_job_id bigint;
begin
  if not exists (select 1 from pg_catalog.pg_extension where extname = 'pg_cron') then
    raise exception 'pg_cron não está ligado neste projeto (Database > Extensions)';
  end if;
  execute 'select cron.schedule($1, $2, $3)'
    into v_job_id
    using v_job_name, v_schedule, 'select private.eva_mobipedidos_ai_trial_expire_due();';
  return jsonb_build_object('jobName', v_job_name, 'jobId', v_job_id, 'schedule', v_schedule);
end;
$$;
revoke all on function private.eva_mobipedidos_ai_trial_expire_schedule(text) from public, anon, authenticated, service_role;

notify pgrst, 'reload schema';
commit;
