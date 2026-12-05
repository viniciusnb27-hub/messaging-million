-- Roteamento de recebimento: a EVA decide, por cobrança, quem recebe e em qual conta (dono, 03/11).
--
-- Camada única: supabase/functions/_shared/payments/charge-routing.ts. O banco guarda a regra,
-- entrega o retrato para a decisão e registra a decisão na cobrança. Hoje vale para a assinatura
-- do MobiPedidos (20261106153000); a Asaas é o único provedor ativo. Trocar de conta ou de
-- provedor depois é uma regra nova nesta tabela, sem mexer no checkout.
--
-- O que entra (só aditivo):
-- * flag eva.payment_routing, desligada: sem ela a regra é ignorada e recebe a empresa vendedora,
--   na conta padrão (decisão de 29/10: só a MobiMedical, dona dela).
-- * private.eva_payment_route_rules: regra por produto, tipo de cobrança e ambiente. Nasce vazia.
-- * colunas route_* em private.eva_product_subscriptions: a decisão da cobrança, para auditoria.
--   Gatilho: sem rota não há despacho; depois do despacho a rota não muda; o recibo só aceita a
--   conta da rota. Cada decisão também vai para eva_commands/eva_event_ledger ('routed').
-- * public.eva_payment_route_inputs e public.eva_product_subscription_route (só service_role). A rota
--   só aceita a conta que o worker do inbox atende (inboxAccountRef na flag eva_paid_checkout): em
--   outra o evento de pagamento nunca seria lido e a loja pagaria sem receber o plano.
-- * public.eva_product_subscription_frozen_secret (só service_role): chave da conta de uma rota já
--   despachada, mesmo com a conta suspensa ou encerrada. Serve só para reconciliar e cancelar.
-- * public.eva_product_subscription_cancel_due e _cancel_record (só service_role): a repetição do
--   cancelamento não confirmado no Asaas, feita pelo worker atrás da permissão de checkout.
-- * public.eva_product_subscription_inbox_requeue (só service_role): devolve à fila um evento
--   recusado depois de uma pessoa conferir o alerta.
-- * eva_product_subscription_apply_event e eva_product_subscription_inbox_process: mesmo corpo de
--   20261106153000; a única mudança é casar o evento pela empresa recebedora da rota, porque o
--   evento chega na empresa dona da conta. Sem rota gravada segue valendo empresa_id.
--
-- Nenhuma regra criada, nenhum provedor ligado, nenhuma cobrança nova, nenhum dado alterado.
-- dono: Diretoria (Ederson) liga eva.payment_routing por empresa e aprova cada regra.
-- SECURITY DEFINER (justificativa): regra, contas e assinatura ficam em private, fora do alcance
-- da API. Todas com search_path vazio e nomes qualificados; as públicas exigem service_role.
-- Rollback: forward-fix (desligar a flag ou desativar a regra; a decisão gravada fica como trilha).
begin;

insert into private.eva_feature_flag_defaults(flag_key, enabled) values
  ('eva.payment_routing', false)
on conflict (flag_key) do nothing;

create table private.eva_payment_route_rules (
  id uuid primary key default gen_random_uuid(),
  product_code text not null check (product_code ~ '^[A-Z][A-Z0-9_]{1,30}$'),
  charge_kind text not null check (charge_kind ~ '^[A-Z][A-Z0-9_]{1,30}$'),
  environment text not null check (environment in ('sandbox', 'production')),
  receiver_empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  -- Nula: a conta ativa da empresa recebedora. Preenchida: só essa conta, ou a cobrança é recusada.
  billing_account_id uuid references private.eva_billing_accounts(id) on delete restrict,
  active boolean not null default false,
  reason text not null check (char_length(btrim(reason)) between 5 and 300),
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
-- Uma regra ativa por produto, cobrança e ambiente: a decisão nunca é ambígua.
create unique index eva_payment_route_rules_active_idx
  on private.eva_payment_route_rules (product_code, charge_kind, environment) where active;

alter table private.eva_payment_route_rules enable row level security;
revoke all on private.eva_payment_route_rules from public, anon, authenticated, service_role;
create policy eva_payment_route_rules_service_only on private.eva_payment_route_rules
  for all to service_role using (true) with check (true);

-- SECURITY DEFINER (justificativa): lê private.eva_billing_accounts para garantir que a conta da regra é da empresa recebedora e do mesmo ambiente; sem GRANT.
create function private.eva_payment_route_rule_guard()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.billing_account_id is not null and not exists (
    select 1 from private.eva_billing_accounts a
    where a.id = new.billing_account_id and a.empresa_id = new.receiver_empresa_id
      and a.environment = new.environment) then
    raise exception 'payment_route_rule_account_invalid' using errcode = '23514';
  end if;
  new.updated_at := now();
  return new;
end; $$;
revoke all on function private.eva_payment_route_rule_guard() from public, anon, authenticated, service_role;
create trigger eva_payment_route_rule_guard
  before insert or update on private.eva_payment_route_rules
  for each row execute function private.eva_payment_route_rule_guard();

alter table private.eva_product_subscriptions
  add column route_kind text check (route_kind in ('default_account', 'billing_account')),
  add column route_reason text check (route_reason in ('flag_off', 'no_active_account', 'active_account', 'rule')),
  add column route_receiver_empresa_id uuid references public.crm_empresas(id) on delete restrict,
  add column route_gateway text references private.eva_billing_providers(code) on delete restrict,
  add column route_environment text check (route_environment in ('sandbox', 'production')),
  add column route_billing_account_id uuid references private.eva_billing_accounts(id) on delete restrict,
  add column route_account_ref text check (route_account_ref ~ '^[^[:space:][:cntrl:]]{1,255}$'),
  add column route_rule_id uuid references private.eva_payment_route_rules(id) on delete restrict,
  add column routed_at timestamptz,
  add constraint eva_product_subscriptions_route_complete check (
    (route_kind is null and route_reason is null and route_receiver_empresa_id is null and route_gateway is null
      and route_environment is null and route_billing_account_id is null and route_account_ref is null
      and route_rule_id is null and routed_at is null)
    or (route_kind is not null and route_reason is not null and route_receiver_empresa_id is not null and route_gateway is not null
      and route_environment is not null and route_account_ref is not null and routed_at is not null
      and (route_kind = 'billing_account') = (route_billing_account_id is not null)));

create function private.eva_product_subscription_route_guard()
returns trigger language plpgsql set search_path = '' as $$
begin
  if (old.status not in ('DRAFT', 'FAILED') or old.provider_subscription_id is not null)
    and (new.route_kind, new.route_reason, new.route_receiver_empresa_id, new.route_gateway, new.route_environment,
         new.route_billing_account_id, new.route_account_ref, new.route_rule_id, new.routed_at)
      is distinct from (old.route_kind, old.route_reason, old.route_receiver_empresa_id, old.route_gateway, old.route_environment,
         old.route_billing_account_id, old.route_account_ref, old.route_rule_id, old.routed_at) then
    raise exception 'product_subscription_route_locked' using errcode = '55000';
  end if;
  if new.status = 'DISPATCHING' and old.status is distinct from 'DISPATCHING' and new.route_gateway is null then
    raise exception 'product_subscription_route_required' using errcode = '55000';
  end if;
  if new.route_account_ref is not null and new.account_ref is not null
    and new.account_ref is distinct from new.route_account_ref then
    raise exception 'product_subscription_route_mismatch' using errcode = '23514';
  end if;
  return new;
end; $$;
revoke all on function private.eva_product_subscription_route_guard() from public, anon, authenticated, service_role;
create trigger eva_product_subscription_route_guard
  before update on private.eva_product_subscriptions
  for each row execute function private.eva_product_subscription_route_guard();

create function private.eva_product_subscription_route_json(s private.eva_product_subscriptions)
returns jsonb language sql stable set search_path = '' as $$
  select jsonb_build_object(
    'frozen', s.status not in ('DRAFT', 'FAILED') or s.provider_subscription_id is not null,
    'route', case when s.route_gateway is not null then jsonb_build_object(
      'kind', s.route_kind, 'reason', s.route_reason, 'receiverEmpresaId', s.route_receiver_empresa_id,
      'gateway', s.route_gateway, 'environment', s.route_environment,
      'billingAccountId', s.route_billing_account_id, 'accountRef', s.route_account_ref, 'ruleId', s.route_rule_id) end);
$$;
revoke all on function private.eva_product_subscription_route_json(private.eva_product_subscriptions) from public, anon, authenticated, service_role;

-- O retrato para a decisão: regra, contas e provedores ligados. Nunca chave nem nome de segredo.
-- SECURITY DEFINER (justificativa): lê regra, contas e provedores em private; EXECUTE só service_role (edge eva-product-checkout) e checa auth.role().
create function public.eva_payment_route_inputs(p_product_code text, p_charge_kind text, p_seller_empresa_id uuid, p_environment text)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_enabled boolean; v_rule private.eva_payment_route_rules;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode = '42501'; end if;
  if p_seller_empresa_id is null or p_product_code is null or p_charge_kind is null
    or p_environment is null or p_environment not in ('sandbox', 'production') then
    raise exception 'payment_route_invalid_input' using errcode = '22023'; end if;
  v_enabled := coalesce(private.eva_patient_plan_flag(p_seller_empresa_id, 'eva.payment_routing'), false);
  if v_enabled then
    select * into v_rule from private.eva_payment_route_rules r
    where r.active and r.product_code = p_product_code and r.charge_kind = p_charge_kind
      and r.environment = p_environment;
  end if;
  return jsonb_build_object(
    'flagEnabled', v_enabled,
    'rule', case when v_rule.id is not null then jsonb_build_object('id', v_rule.id,
      'receiverEmpresaId', v_rule.receiver_empresa_id, 'billingAccountId', v_rule.billing_account_id) end,
    'accounts', coalesce((select jsonb_agg(jsonb_build_object('id', a.id, 'empresaId', a.empresa_id,
        'gateway', a.gateway, 'environment', a.environment, 'status', a.status, 'accountRef', a.account_ref)
        order by a.created_at, a.id)
      from private.eva_billing_accounts a
      where a.environment = p_environment
        and a.empresa_id in (p_seller_empresa_id, v_rule.receiver_empresa_id)), '[]'::jsonb),
    'enabledProviders', coalesce((select jsonb_agg(p.code order by p.code)
      from private.eva_billing_providers p where p.enabled), '[]'::jsonb),
    'defaultAccountOwnerEmpresaId', private.eva_billing_default_account_owner());
end; $$;
revoke all on function public.eva_payment_route_inputs(text, text, uuid, text) from public, anon, authenticated, service_role;
grant execute on function public.eva_payment_route_inputs(text, text, uuid, text) to service_role;

-- Lê (p_route nulo) ou grava a decisão na cobrança. Cobrança já despachada devolve a rota gravada
-- e ignora a nova. O banco confere a decisão de novo: a Edge não escolhe conta de outra empresa.
-- SECURITY DEFINER (justificativa): grava em tabela privada e confere contas em private; EXECUTE só service_role (edge eva-product-checkout) e checa auth.role().
create function public.eva_product_subscription_route(p_actor_user_id uuid, p_subscription_id uuid, p_route jsonb default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare s private.eva_product_subscriptions; v_receiver uuid; v_account uuid; v_rule uuid; v_served text;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'product_subscription_access_denied' using errcode = '42501'; end if;
  select * into s from private.eva_product_subscriptions where id = p_subscription_id for update;
  -- Mesma regra do comando de serviço: o ator da assinatura ou outro dono ativo da loja.
  if s.id is null or (s.actor_user_id is distinct from p_actor_user_id and not exists (
    select 1 from pedidos.memberships m where m.restaurant_id = s.restaurant_id and m.status = 'active'
      and m.role = 'merchant_owner' and m.user_id = coalesce(private.eva_resolve_profile_user_id(p_actor_user_id), p_actor_user_id))) then
    raise exception 'product_subscription_access_denied' using errcode = '42501'; end if;
  if p_route is null or p_route = 'null'::jsonb
    or s.status not in ('DRAFT', 'FAILED') or s.provider_subscription_id is not null then
    return private.eva_product_subscription_route_json(s);
  end if;
  if jsonb_typeof(p_route) is distinct from 'object'
    or coalesce(p_route ->> 'kind', '') not in ('default_account', 'billing_account')
    or coalesce(p_route ->> 'reason', '') not in ('flag_off', 'no_active_account', 'active_account', 'rule')
    or coalesce(p_route ->> 'environment', '') not in ('sandbox', 'production')
    or coalesce(p_route ->> 'receiverEmpresaId', '') !~ '^[0-9a-f]{8}-([0-9a-f]{4}-){3}[0-9a-f]{12}$'
    or coalesce(p_route ->> 'billingAccountId', '00000000-0000-0000-0000-000000000000') !~ '^[0-9a-f]{8}-([0-9a-f]{4}-){3}[0-9a-f]{12}$'
    or coalesce(p_route ->> 'ruleId', '00000000-0000-0000-0000-000000000000') !~ '^[0-9a-f]{8}-([0-9a-f]{4}-){3}[0-9a-f]{12}$'
    or coalesce(p_route ->> 'accountRef', '') !~ '^[^[:space:][:cntrl:]]{1,255}$' then
    raise exception 'product_subscription_route_invalid' using errcode = '22023'; end if;
  v_receiver := (p_route ->> 'receiverEmpresaId')::uuid;
  v_account := (p_route ->> 'billingAccountId')::uuid;
  v_rule := (p_route ->> 'ruleId')::uuid;
  -- Recebedor diferente da vendedora só com regra ativa que diga isso.
  if v_rule is null then
    if v_receiver is distinct from s.empresa_id then
      raise exception 'product_subscription_route_invalid' using errcode = '22023'; end if;
  elsif not exists (select 1 from private.eva_payment_route_rules r
    where r.id = v_rule and r.active and r.product_code = s.product_code and r.charge_kind = 'SUBSCRIPTION'
      and r.environment = p_route ->> 'environment' and r.receiver_empresa_id = v_receiver
      and (r.billing_account_id is null or r.billing_account_id is not distinct from v_account)) then
    raise exception 'product_subscription_route_invalid' using errcode = '22023';
  end if;
  if p_route ->> 'kind' = 'billing_account' then
    if not exists (select 1 from private.eva_billing_accounts a
      join private.eva_billing_providers p on p.code = a.gateway and p.enabled
      where a.id = v_account and a.empresa_id = v_receiver and a.status = 'active'
        and a.gateway = p_route ->> 'gateway' and a.environment = p_route ->> 'environment'
        and a.account_ref = p_route ->> 'accountRef') then
      raise exception 'product_subscription_route_invalid' using errcode = '22023'; end if;
  elsif v_account is not null or p_route ->> 'gateway' is distinct from 'asaas'
    or v_receiver is distinct from private.eva_billing_default_account_owner() then
    -- A conta padrão é da MobiMedical: nenhuma outra empresa recebe por ela.
    raise exception 'product_subscription_route_invalid' using errcode = '22023';
  end if;
  select f.value ->> 'inboxAccountRef' into v_served from pedidos_private.runtime_flags f where f.key = 'eva_paid_checkout';
  if p_route ->> 'accountRef' is distinct from v_served then
    raise exception 'product_subscription_route_unattended' using errcode = '22023'; end if;
  update private.eva_product_subscriptions set route_kind = p_route ->> 'kind', route_reason = p_route ->> 'reason',
    route_receiver_empresa_id = v_receiver, route_gateway = p_route ->> 'gateway',
    route_environment = p_route ->> 'environment', route_billing_account_id = v_account,
    route_account_ref = p_route ->> 'accountRef', route_rule_id = v_rule, routed_at = now(),
    version = version + 1, updated_at = now()
  where id = s.id returning * into s;
  perform private.eva_product_subscription_record(s.id, 'routed', jsonb_build_object('kind', s.route_kind,
    'reason', s.route_reason, 'receiverEmpresaId', s.route_receiver_empresa_id, 'gateway', s.route_gateway,
    'environment', s.route_environment, 'billingAccountId', s.route_billing_account_id, 'ruleId', s.route_rule_id),
    p_actor_user_id);
  return private.eva_product_subscription_route_json(s);
end; $$;
revoke all on function public.eva_product_subscription_route(uuid, uuid, jsonb) from public, anon, authenticated, service_role;
grant execute on function public.eva_product_subscription_route(uuid, uuid, jsonb) to service_role;

-- Chave da conta de uma rota já despachada. A assinatura segue cobrando no Asaas mesmo com a conta
-- suspensa ou encerrada na EVA, e só esta chave a reconcilia e cancela. Cobrar de novo não passa
-- por aqui: a edge só abre esta chave para rota presa, e o adaptador recusa o POST com ela.
-- SECURITY DEFINER (justificativa): lê a conta em private e o segredo no Vault; EXECUTE só service_role (edge e worker) e checa auth.role().
create function public.eva_product_subscription_frozen_secret(p_subscription_id uuid, p_environment text)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare s private.eva_product_subscriptions; a private.eva_billing_accounts; v_secret text;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode = '42501'; end if;
  select * into s from private.eva_product_subscriptions where id = p_subscription_id;
  if s.id is null or s.route_billing_account_id is null
    or (s.status in ('DRAFT', 'FAILED') and s.provider_subscription_id is null) then
    raise exception 'product_subscription_route_not_frozen' using errcode = '42501'; end if;
  select * into a from private.eva_billing_accounts where id = s.route_billing_account_id;
  if a.id is null or a.status not in ('active', 'suspended', 'closed') or a.environment is distinct from p_environment then
    raise exception 'product_subscription_route_not_frozen' using errcode = '42501'; end if;
  if to_regclass('vault.decrypted_secrets') is null then
    raise exception 'eva_billing_account_secret_missing' using errcode = '55000'; end if;
  execute 'select decrypted_secret from vault.decrypted_secrets where name = $1 limit 1'
    into v_secret using a.api_key_vault_name;
  if v_secret is null or v_secret = '' then
    raise exception 'eva_billing_account_secret_missing' using errcode = '55000'; end if;
  return jsonb_build_object('billingAccountId', a.id, 'empresaId', a.empresa_id, 'gateway', a.gateway,
    'accountRef', a.account_ref, 'environment', a.environment, 'apiKey', v_secret);
end; $$;
revoke all on function public.eva_product_subscription_frozen_secret(uuid, text) from public, anon, authenticated, service_role;
grant execute on function public.eva_product_subscription_frozen_secret(uuid, text) to service_role;

-- Cancelamentos não confirmados da conta que o worker atende. Cada um sai com a próxima tentativa
-- já marcada (1, 2, 4... minutos, teto em 512): duas rodadas não repetem o mesmo DELETE.
-- SECURITY DEFINER (justificativa): lê e marca tabela privada; EXECUTE só service_role (asaas-payment-inbox-worker) e checa auth.role().
create function public.eva_product_subscription_cancel_due(p_empresa_id uuid, p_product_id uuid, p_account_ref text, p_limit integer default 10)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare s private.eva_product_subscriptions; v_items jsonb := '[]'::jsonb;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode = '42501'; end if;
  if p_empresa_id is null or p_product_id is null or coalesce(p_account_ref, '') !~ '^[^[:space:][:cntrl:]]{1,255}$' then
    raise exception 'product_inbox_scope_denied' using errcode = '42501'; end if;
  if p_limit is null or p_limit not between 1 and 50 then
    raise exception 'Invalid cancel retry limit' using errcode = '22023'; end if;
  for s in
    select * from private.eva_product_subscriptions x
    where x.product_id = p_product_id and x.route_account_ref = p_account_ref
      and coalesce(x.route_receiver_empresa_id, x.empresa_id) = p_empresa_id
      and x.cancel_status in ('REQUESTED', 'PROVIDER_UNKNOWN')
      and coalesce(x.cancel_retry_after, x.updated_at) <= now()
    order by x.updated_at, x.id
    for update skip locked
    limit p_limit
  loop
    update private.eva_product_subscriptions
    set cancel_retry_after = now() + interval '1 minute' * power(2, least(cancel_attempts, 9))
    where id = s.id;
    v_items := v_items || jsonb_build_array(private.eva_product_subscription_cancel_target(s)
      || private.eva_product_subscription_route_json(s));
  end loop;
  return jsonb_build_object('items', v_items);
end; $$;
revoke all on function public.eva_product_subscription_cancel_due(uuid, uuid, text, integer) from public, anon, authenticated, service_role;
grant execute on function public.eva_product_subscription_cancel_due(uuid, uuid, text, integer) to service_role;

-- Resultado da repetição: o mesmo registro do comando 'cancelled', sem ator (é o sistema).
-- SECURITY DEFINER (justificativa): grava em tabela privada; EXECUTE só service_role (asaas-payment-inbox-worker) e checa auth.role().
create function public.eva_product_subscription_cancel_record(p_subscription_id uuid, p_input jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
begin
  if auth.role() is distinct from 'service_role' or jsonb_typeof(p_input) is distinct from 'object' then
    raise exception 'product_subscription_access_denied' using errcode = '42501'; end if;
  if not exists (select 1 from private.eva_product_subscriptions where id = p_subscription_id) then
    raise exception 'product_subscription_access_denied' using errcode = '42501'; end if;
  return private.eva_product_subscription_context(private.eva_product_subscription_cancel_settle(p_subscription_id, p_input, null));
end; $$;
revoke all on function public.eva_product_subscription_cancel_record(uuid, jsonb) from public, anon, authenticated, service_role;
grant execute on function public.eva_product_subscription_cancel_record(uuid, jsonb) to service_role;

-- Um evento do inbox aplicado a uma assinatura do produto: casa pela empresa recebedora da rota.
-- SECURITY DEFINER (justificativa): lê a inbox privada do Asaas e grava o período; sem GRANT.
create or replace function private.eva_product_subscription_apply_event(p_inbox_id uuid, p_subscription_id uuid)
returns text language plpgsql security definer set search_path = '' as $$
declare i private.eva_finance_asaas_event_inbox; s private.eva_product_subscriptions;
  p private.eva_product_subscription_periods; e jsonb; v_status text; v_due date; v_url text;
begin
  select * into strict i from private.eva_finance_asaas_event_inbox where id = p_inbox_id for update;
  select * into strict s from private.eva_product_subscriptions where id = p_subscription_id for update;
  e := i.normalized_event;
  if coalesce(s.route_receiver_empresa_id, s.empresa_id) is distinct from i.empresa_id or s.account_ref is distinct from i.account_ref
    or (e ? 'subscriptionId' and e ->> 'subscriptionId' is distinct from s.provider_subscription_id)
    or (not (e ? 'subscriptionId') and e ->> 'paymentId' is distinct from s.first_payment_id)
    or (e ? 'customerId' and e ->> 'customerId' is distinct from s.provider_customer_id)
    or (e ->> 'externalReference' is not null and e ->> 'externalReference' is distinct from s.external_reference)
    or e ->> 'grossAmountCents' is distinct from s.amount_cents::text
    or coalesce(e ->> 'paymentId', '') !~ '^[^[:space:][:cntrl:]]{1,255}$' then
    return 'product_subscription_mismatch';
  end if;
  v_due := case when coalesce(e ->> 'dueDate', '') ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then (e ->> 'dueDate')::date end;
  v_url := case when coalesce(e ->> 'paymentUrl', '') ~ '^https://(www\.|sandbox\.)?asaas\.com/[^[:space:][:cntrl:]#]*$' then e ->> 'paymentUrl' end;
  select * into p from private.eva_product_subscription_periods
  where account_ref = s.account_ref and provider_payment_id = e ->> 'paymentId' for update;
  if p.id is null then
    if v_due is null then return 'product_subscription_due_date_missing'; end if;
    if exists (select 1 from private.eva_product_subscription_periods where subscription_id = s.id and due_date = v_due) then
      return 'product_subscription_period_conflict'; end if;
    insert into private.eva_product_subscription_periods(subscription_id, account_ref, provider_payment_id, due_date, amount_cents, payment_url)
    values (s.id, s.account_ref, e ->> 'paymentId', v_due, s.amount_cents, v_url) returning * into p;
  elsif p.subscription_id is distinct from s.id or (v_due is not null and v_due is distinct from p.due_date) then
    return 'product_subscription_period_conflict';
  end if;
  -- O cliente nasce sem aviso do Asaas: a renovação só se paga pelo link deste período.
  if v_url is not null and p.payment_url is distinct from v_url then
    update private.eva_product_subscription_periods set payment_url = v_url, updated_at = now() where id = p.id;
  end if;
  v_status := case
    when e ->> 'eventType' like '%CHARGEBACK%' then 'CHARGEBACK'
    when e ->> 'eventType' in ('PAYMENT_REFUNDED', 'PAYMENT_RECEIVED_IN_CASH_UNDONE') then 'REFUNDED'
    when e ->> 'eventType' in ('PAYMENT_DELETED', 'PAYMENT_CANCELLED') then 'CANCELLED'
    when e ->> 'category' = 'RECEIVED' and e ->> 'eventType' = 'PAYMENT_RECEIVED' then 'RECEIVED'
    when e ->> 'paymentStatus' = 'OVERDUE' then 'OVERDUE'
    else null end;
  if v_status is null then return 'product_subscription_observed'; end if;
  -- Estados finais não voltam; atraso atrasado não desfaz pagamento recebido.
  if p.status in ('CANCELLED', 'REFUNDED', 'CHARGEBACK') then
    return case when v_status = p.status then 'product_subscription_duplicate' else 'product_subscription_period_terminal' end;
  end if;
  if v_status = 'OVERDUE' and p.status = 'RECEIVED' then return 'product_subscription_observed'; end if;
  if v_status = p.status then return 'product_subscription_duplicate'; end if;
  if v_status in ('CANCELLED') and p.status = 'RECEIVED' then return 'product_subscription_period_terminal'; end if;
  update private.eva_product_subscription_periods set status = v_status, last_inbox_id = i.id, updated_at = now() where id = p.id;
  perform private.eva_product_subscription_record(s.id, 'period-' || lower(v_status),
    jsonb_build_object('periodId', p.id, 'inboxId', i.id, 'dueDate', p.due_date), null);
  return 'product_subscription_recorded';
end; $$;
revoke all on function private.eva_product_subscription_apply_event(uuid, uuid) from public, anon, authenticated, service_role;

-- Mesmo corpo de 20261106153000, casando pela empresa recebedora da rota.
-- SECURITY DEFINER (justificativa): lê e marca a inbox privada do Asaas; EXECUTE só service_role (asaas-payment-inbox-worker) e checa auth.role().
create or replace function public.eva_product_subscription_inbox_process(p_empresa_id uuid, p_product_id uuid, p_account_ref text, p_limit integer default 25)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_gate jsonb; v_product public.eva_products; i record; v_outcome text; v_sync text; v_refused boolean;
  v_claimed integer := 0; v_recorded integer := 0; v_held integer := 0; v_applied integer := 0; v_touched uuid[] := array[]::uuid[];
  v_sub uuid;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode = '42501'; end if;
  select * into v_product from public.eva_products where id = p_product_id;
  if v_product.code is distinct from 'MOBIPEDIDOS' or p_empresa_id is null
    or coalesce(p_account_ref, '') !~ '^[^[:space:][:cntrl:]]{1,255}$' then
    raise exception 'product_inbox_scope_denied' using errcode = '42501'; end if;
  if p_limit is null or p_limit not between 1 and 100 then
    raise exception 'Invalid inbox worker limit' using errcode = '22023'; end if;
  if not pg_catalog.pg_try_advisory_xact_lock(pg_catalog.hashtextextended('product:subscription_inbox_process', 0)) then
    return jsonb_build_object('claimed', 0, 'recorded', 0, 'held', 0, 'applied', 0, 'externalEffects', false);
  end if;
  for i in
    select inbox.id, inbox.normalized_event, sub.id as subscription_id
    from private.eva_finance_asaas_event_inbox inbox
    join lateral (
      select s.id from private.eva_product_subscriptions s
      where s.product_id = p_product_id and coalesce(s.route_receiver_empresa_id, s.empresa_id) = inbox.empresa_id and s.account_ref = inbox.account_ref
        and (s.provider_subscription_id = inbox.normalized_event ->> 'subscriptionId'
          or (not (inbox.normalized_event ? 'subscriptionId') and s.first_payment_id = inbox.normalized_event ->> 'paymentId'))
      order by s.id limit 1) sub on true
    where inbox.empresa_id = p_empresa_id and inbox.account_ref = p_account_ref
      and (inbox.status = 'PENDING_PROCESSING'
        or (inbox.status = 'HELD' and inbox.hold_reason in
          ('canonical_subscription_missing', 'canonical_correlation_missing_or_mismatched', 'event_not_payment_received',
           'product_subscription_requeued')))
      and not exists (select 1 from private.eva_product_subscription_inbox_receipts r where r.inbox_id = inbox.id)
    order by inbox.received_at, inbox.id
    for update of inbox skip locked
    limit p_limit
  loop
    v_claimed := v_claimed + 1;
    v_outcome := private.eva_product_subscription_apply_event(i.id, i.subscription_id);
    v_refused := v_outcome not in ('product_subscription_recorded', 'product_subscription_observed', 'product_subscription_duplicate');
    insert into private.eva_product_subscription_inbox_receipts(inbox_id, subscription_id, outcome)
    values (i.id, i.subscription_id, v_outcome);
    -- Sem lançamento no razão financeiro: o evento fica retido com motivo próprio.
    update private.eva_finance_asaas_event_inbox
    set status = 'HELD',
        hold_reason = case when v_refused then v_outcome else 'product_subscription_recorded_no_financial_posting' end
    where id = i.id;
    -- Evento recusado pode ser dinheiro recebido: uma pessoa confere e devolve à fila
    -- (eva_product_subscription_inbox_requeue, 20261106153020).
    if v_refused then
      perform private.eva_cobranca_travada(p_empresa_id, p_product_id, 'finance.asaas_event_inbox', i.id, 'evento_produto_recusado',
        jsonb_build_object('outcome', v_outcome, 'subscriptionId', i.subscription_id,
          'eventType', i.normalized_event ->> 'eventType', 'paymentId', i.normalized_event ->> 'paymentId'));
    else
      update public.eva_data_quality_issues set status = 'RESOLVED', resolved_at = now()
      where empresa_id = p_empresa_id and entity_type = 'finance.asaas_event_inbox' and entity_id = i.id
        and issue_code = 'cobranca_travada' and status = 'OPEN';
    end if;
    if v_outcome = 'product_subscription_recorded' then v_recorded := v_recorded + 1; v_touched := array_append(v_touched, i.subscription_id);
    elsif v_refused then v_held := v_held + 1; end if;
  end loop;
  -- Recalcula as tocadas agora e as que ficaram para trás (flag ligada depois).
  for v_sub in
    select s.id from private.eva_product_subscriptions s
    where s.product_id = p_product_id and coalesce(s.route_receiver_empresa_id, s.empresa_id) = p_empresa_id
      and (s.id = any (v_touched) or s.desired_plan_code is distinct from coalesce(s.applied_plan_code, 'FREE')
        or private.eva_product_subscription_desired_plan(s.id) is distinct from s.desired_plan_code)
    order by s.id limit 100
  loop
    begin
      v_sync := private.eva_product_subscription_sync(v_sub);
      if v_sync = 'applied' then v_applied := v_applied + 1; end if;
    exception when others then
      -- Loja sem entitlement ou plano fora do catálogo: tenta de novo na próxima rodada.
      perform private.eva_product_subscription_record(v_sub, 'plan-apply-failed', jsonb_build_object('error', left(sqlerrm, 80)), null);
    end;
  end loop;
  return jsonb_build_object('claimed', v_claimed, 'recorded', v_recorded, 'held', v_held, 'applied', v_applied, 'externalEffects', false);
end; $$;
revoke all on function public.eva_product_subscription_inbox_process(uuid, uuid, text, integer) from public, anon, authenticated, service_role;
grant execute on function public.eva_product_subscription_inbox_process(uuid, uuid, text, integer) to service_role;

-- Devolve à fila um evento recusado, depois de corrigir a causa. Fica HELD com motivo próprio (em
-- PENDING_PROCESSING o worker canônico o pegaria primeiro) e o recibo sai para a próxima rodada
-- reler. O alerta fecha se o evento passar; a trilha guarda quem pediu e por quê.
-- SECURITY DEFINER (justificativa): altera a inbox privada e o recibo; EXECUTE só service_role e checa auth.role().
create function public.eva_product_subscription_inbox_requeue(p_actor_user_id uuid, p_inbox_id uuid, p_reason text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare i private.eva_finance_asaas_event_inbox; r private.eva_product_subscription_inbox_receipts;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode = '42501'; end if;
  if char_length(btrim(coalesce(p_reason, ''))) not between 5 and 300 then
    raise exception 'product_inbox_requeue_invalid' using errcode = '22023'; end if;
  select * into i from private.eva_finance_asaas_event_inbox where id = p_inbox_id for update;
  select * into r from private.eva_product_subscription_inbox_receipts where inbox_id = p_inbox_id for update;
  if i.id is null or r.inbox_id is null or i.status is distinct from 'HELD'
    or i.hold_reason is distinct from r.outcome
    or r.outcome in ('product_subscription_recorded', 'product_subscription_observed', 'product_subscription_duplicate') then
    raise exception 'product_inbox_requeue_invalid' using errcode = '22023'; end if;
  delete from private.eva_product_subscription_inbox_receipts where inbox_id = i.id;
  update private.eva_finance_asaas_event_inbox set hold_reason = 'product_subscription_requeued' where id = i.id;
  perform private.eva_product_subscription_record(r.subscription_id, 'inbox-requeued',
    jsonb_build_object('inboxId', i.id, 'from', r.outcome, 'reason', btrim(p_reason)), p_actor_user_id);
  return jsonb_build_object('inboxId', i.id, 'requeued', true, 'externalEffects', false);
end; $$;
revoke all on function public.eva_product_subscription_inbox_requeue(uuid, uuid, text) from public, anon, authenticated, service_role;
grant execute on function public.eva_product_subscription_inbox_requeue(uuid, uuid, text) to service_role;

notify pgrst, 'reload schema';
commit;
