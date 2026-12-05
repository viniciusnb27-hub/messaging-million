-- Checkout de produto da EVA para o MobiPedidos: assinatura mensal PIX no Asaas.
--
-- Reconstruído sobre o main de 28/10/2026 a partir do PR #706 (a versão
-- original era 20261023160000 e nunca foi aplicada). Conteúdo igual ao do
-- #706; só o número mudou para ficar acima do maior do main.
--
-- O que entra (só aditivo):
-- * private.eva_product_subscriptions / _periods / _inbox_receipts: o estado da
--   assinatura de um produto vendido pela EVA (hoje só MOBIPEDIDOS), separado
--   das tabelas do plano do paciente. RLS ligada, policy só service_role e
--   nenhum GRANT: só as funções abaixo leem e escrevem.
-- * public.eva_product_checkout_prepare (logado, dono da loja): rascunho da
--   assinatura do plano pago (COMPLETO ou IA) com o preço aprovado do catálogo.
-- * public.eva_product_checkout_cancel (logado, dono da loja): pede o
--   cancelamento; a loja volta ao FREE na hora. Não devolve ids do Asaas, conta
--   nem referência (mudança da reconstrução: no #706 devolvia).
--   A edge lê o que precisa para o DELETE pelo comando de serviço cancel_context.
-- * public.eva_product_subscription_command (só service_role): o lease, o
--   recibo da criação no Asaas e o resultado do cancelamento no Asaas, chamados
--   pela edge eva-product-checkout.
-- * public.eva_product_subscription_inbox_process (só service_role): lê do
--   inbox Asaas da EVA os eventos das assinaturas do produto. Pagamento recebido
--   aplica o plano pago (pedidos.mobipedidos_apply_plan); atraso, cancelamento,
--   estorno ou chargeback do período mais recente voltam ao FREE. Cada período
--   guarda o link da própria cobrança: a renovação é paga por ele.
--
-- Regras:
-- * O plano pago só é aplicado depois de PAYMENT_RECEIVED no inbox. Criar a
--   assinatura no Asaas não muda o plano.
-- * Cancelamento não confirmado no Asaas segura a loja: nada de segunda assinatura
--   enquanto a primeira pode estar cobrando. Sem o id (POST incerto), a edge e o
--   worker procuram pela referência, gravam o id e só então fazem o DELETE.
-- * Não posta no razão financeiro (eva_finance_payments). O evento fica HELD
--   com motivo próprio (mesma regra do mensal do paciente para estados sem
--   lançamento), com trilha em eva_commands/eva_event_ledger.
-- * Eventos que o worker canônico já segurou por falta de correlação MobiMedical
--   (modo legado) também são lidos aqui, só se forem de uma assinatura deste
--   produto. No modo escopado da MobiMedical eles nem são tocados por lá.
--
-- dono: o dono (Diretoria) liga e desliga 'eva_paid_checkout' e escolhe a
-- empresa vendedora; nenhum workflow mexe nesta flag.
-- Desligado por flag: pedidos_private.runtime_flags key 'eva_paid_checkout'
-- nasce false, sem empresa vendedora. Com ela desligada o prepare recusa e o
-- inbox registra os eventos sem aplicar plano pago; rebaixamento para FREE vale
-- sempre (quem parou de pagar não fica no plano pago). Também exige eva_products
-- MOBIPEDIDOS com sales_enabled e billing_enabled. Ligar só quando o dono pedir.
-- A flag também guarda inboxAccountRef, a conta que o worker do inbox atende:
-- sem ela nenhuma rota é gravada (20261106153020).
--
-- SECURITY DEFINER (justificativa): as tabelas são privadas (sem GRANT para
-- nenhum papel de API) e o plano da loja só muda por
-- pedidos.mobipedidos_apply_plan (service_role). Prepare/cancel checam o papel
-- merchant_owner da loja; os demais só executam como service_role. Todas com
-- search_path vazio e nomes qualificados.
-- Rollback: forward-fix (revogar os GRANTs; as tabelas guardam a trilha).
begin;

insert into pedidos_private.runtime_flags (key, enabled, value)
values ('eva_paid_checkout', false, jsonb_build_object('sellerEmpresaId', null, 'inboxAccountRef', null))
on conflict (key) do nothing;

insert into public.eva_command_catalog(command_type,domain,record_type,mutation_mode,required_capability,risk_class,requires_human_approval,external_effect)
values ('product.subscription.transition','FINANCE','CONTRACT','CUSTOM','product.subscription.self','HIGH',false,false)
on conflict (command_type) do nothing;

create table private.eva_product_subscriptions (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  product_id uuid not null references public.eva_products(id) on delete restrict,
  product_code text not null check (product_code = 'MOBIPEDIDOS'),
  plan_id uuid not null references public.eva_product_plans(id) on delete restrict,
  plan_code text not null check (plan_code in ('COMPLETO', 'IA')),
  restaurant_id uuid not null references pedidos.restaurants(id) on delete restrict,
  actor_user_id uuid not null,
  idempotency_key uuid not null,
  external_reference text not null unique check (external_reference ~ '^EVA-MP-[0-9a-f]{32}$'),
  amount_cents bigint not null check (amount_cents > 0),
  first_due_date date not null,
  customer_legal_name text not null check (length(btrim(customer_legal_name)) between 3 and 180),
  customer_document text not null check (customer_document ~ '^([0-9]{11}|[0-9]{14})$'),
  customer_phone text not null check (customer_phone ~ '^[0-9]{10,13}$'),
  account_ref text,
  provider_subscription_id text,
  provider_customer_id text,
  first_payment_id text,
  payment_url text check (payment_url is null or payment_url ~ '^https://(www\.|sandbox\.)?asaas\.com/[^[:space:][:cntrl:]#]*$'),
  status text not null default 'DRAFT'
    check (status in ('DRAFT', 'DISPATCHING', 'UNKNOWN', 'FAILED', 'CREATED', 'CANCELLED')),
  dispatched_at timestamptz,
  desired_plan_code text not null default 'FREE' check (desired_plan_code in ('FREE', 'COMPLETO', 'IA')),
  applied_plan_code text check (applied_plan_code is null or applied_plan_code in ('FREE', 'COMPLETO', 'IA')),
  cancel_status text not null default 'NONE'
    check (cancel_status in ('NONE', 'REQUESTED', 'PROVIDER_CANCELLED', 'PROVIDER_UNKNOWN', 'NOT_NEEDED')),
  cancel_attempts integer not null default 0 check (cancel_attempts >= 0),
  cancel_retry_after timestamptz,
  version bigint not null default 1,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (actor_user_id, idempotency_key),
  unique (account_ref, provider_subscription_id),
  check ((provider_subscription_id is null and provider_customer_id is null and account_ref is null)
    or (provider_subscription_id ~ '^[^[:space:][:cntrl:]]{1,255}$'
      and provider_customer_id ~ '^[^[:space:][:cntrl:]]{1,255}$'
      and account_ref ~ '^[^[:space:][:cntrl:]]{1,255}$')),
  check (first_payment_id is null or first_payment_id ~ '^[^[:space:][:cntrl:]]{1,255}$')
);
-- Uma assinatura aberta por loja; FAILED e canceladas liberam uma nova. Cancelamento ainda não
-- confirmado no Asaas conta como aberta: ela pode seguir cobrando.
create unique index eva_product_subscriptions_open_restaurant_idx
  on private.eva_product_subscriptions (product_id, restaurant_id)
  where status in ('DRAFT', 'DISPATCHING', 'UNKNOWN', 'CREATED')
    and cancel_status in ('NONE', 'REQUESTED', 'PROVIDER_UNKNOWN');

create table private.eva_product_subscription_periods (
  id uuid primary key default gen_random_uuid(),
  subscription_id uuid not null references private.eva_product_subscriptions(id) on delete restrict,
  account_ref text not null,
  provider_payment_id text not null check (provider_payment_id ~ '^[^[:space:][:cntrl:]]{1,255}$'),
  due_date date not null,
  amount_cents bigint not null check (amount_cents > 0),
  payment_url text check (payment_url is null or payment_url ~ '^https://(www\.|sandbox\.)?asaas\.com/[^[:space:][:cntrl:]#]*$'),
  status text not null default 'PENDING'
    check (status in ('PENDING', 'RECEIVED', 'OVERDUE', 'CANCELLED', 'REFUNDED', 'CHARGEBACK')),
  last_inbox_id uuid references private.eva_finance_asaas_event_inbox(id) on delete restrict,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (account_ref, provider_payment_id),
  unique (subscription_id, due_date)
);

create table private.eva_product_subscription_inbox_receipts (
  inbox_id uuid primary key references private.eva_finance_asaas_event_inbox(id) on delete restrict,
  subscription_id uuid not null references private.eva_product_subscriptions(id) on delete restrict,
  outcome text not null check (outcome ~ '^[a-z_]{3,80}$'),
  processed_at timestamptz not null default now()
);

alter table private.eva_product_subscriptions enable row level security;
alter table private.eva_product_subscription_periods enable row level security;
alter table private.eva_product_subscription_inbox_receipts enable row level security;
revoke all on private.eva_product_subscriptions, private.eva_product_subscription_periods,
  private.eva_product_subscription_inbox_receipts from public, anon, authenticated, service_role;
create policy eva_product_subscriptions_service_only on private.eva_product_subscriptions
  for all to service_role using (true) with check (true);
create policy eva_product_subscription_periods_service_only on private.eva_product_subscription_periods
  for all to service_role using (true) with check (true);
create policy eva_product_subscription_inbox_receipts_service_only on private.eva_product_subscription_inbox_receipts
  for all to service_role using (true) with check (true);

-- Empresa vendedora e produto vendável. Nulo = venda desligada.
-- SECURITY DEFINER (justificativa): lê pedidos_private.runtime_flags, que nenhum papel de API alcança; sem GRANT.
create function private.eva_product_checkout_gate(p_product_code text)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_flag pedidos_private.runtime_flags; v_product public.eva_products; v_seller uuid;
begin
  if p_product_code is distinct from 'MOBIPEDIDOS' then return null; end if;
  select * into v_flag from pedidos_private.runtime_flags where key = 'eva_paid_checkout';
  if v_flag.key is null or not v_flag.enabled
    or coalesce(v_flag.value ->> 'sellerEmpresaId', '') !~ '^[0-9a-f]{8}-([0-9a-f]{4}-){3}[0-9a-f]{12}$' then
    return null;
  end if;
  v_seller := (v_flag.value ->> 'sellerEmpresaId')::uuid;
  if not exists (select 1 from public.crm_empresas e where e.id = v_seller and e.active) then return null; end if;
  select * into v_product from public.eva_products where code = 'MOBIPEDIDOS';
  if v_product.id is null or v_product.sales_enabled is not true or v_product.billing_enabled is not true then
    return null;
  end if;
  return jsonb_build_object('empresaId', v_seller, 'productId', v_product.id);
end; $$;
revoke all on function private.eva_product_checkout_gate(text) from public, anon, authenticated, service_role;

-- SECURITY DEFINER (justificativa): grava a trilha em eva_commands/eva_event_ledger em nome do sistema; sem GRANT.
create function private.eva_product_subscription_record(p_id uuid, p_action text, p_evidence jsonb, p_actor uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare s private.eva_product_subscriptions; cmd uuid := gen_random_uuid(); key text; v_actor uuid;
begin
  select * into strict s from private.eva_product_subscriptions where id = p_id;
  key := 'product-subscription:' || s.id || ':' || p_action || ':'
    || encode(extensions.digest(p_evidence::text, 'sha256'), 'hex');
  if exists (select 1 from public.eva_commands where empresa_id = s.empresa_id
    and command_type = 'product.subscription.transition' and idempotency_key = key) then return; end if;
  -- System events (inbox) have no actor; a user id outside auth.users is never written.
  v_actor := case when exists (select 1 from auth.users u where u.id = p_actor) then p_actor end;
  insert into public.eva_commands(id, empresa_id, product_id, command_type, aggregate_type, aggregate_id, idempotency_key,
    payload, status, required_capability, risk_class, external_effect, reason_code, actor_user_id)
  values (cmd, s.empresa_id, s.product_id, 'product.subscription.transition', 'product.subscription', s.id, key,
    p_evidence || jsonb_build_object('subscriptionId', s.id, 'action', p_action, 'restaurantId', s.restaurant_id),
    'EXECUTED', 'product.subscription.self', 'HIGH', false, 'FINANCE_CONTROL', v_actor);
  insert into public.eva_event_ledger(empresa_id, product_id, aggregate_type, aggregate_id, event_type, reason_code,
    payload, causation_id, actor_user_id)
  values (s.empresa_id, s.product_id, 'product.subscription', s.id, 'product.subscription.' || p_action,
    'FINANCE_CONTROL', p_evidence || jsonb_build_object('subscriptionId', s.id), cmd, v_actor);
end; $$;
revoke all on function private.eva_product_subscription_record(uuid, text, jsonb, uuid) from public, anon, authenticated, service_role;

-- Plano que a loja deve ter agora. Só o período mais recente com evidência
-- decide: RECEIVED dá o plano pago; atraso, cancelamento, estorno ou chargeback
-- voltam ao FREE. Sem pagamento recebido, FREE (nada ativa antes de pagar).
-- SECURITY DEFINER (justificativa): lê as tabelas privadas da assinatura; sem GRANT.
create function private.eva_product_subscription_desired_plan(p_subscription_id uuid)
returns text language sql stable security definer set search_path = '' as $$
  select case
    when s.status = 'CANCELLED' or s.cancel_status <> 'NONE' then 'FREE'
    when (select p.status from private.eva_product_subscription_periods p
          where p.subscription_id = s.id and p.status <> 'PENDING'
          order by p.due_date desc limit 1) = 'RECEIVED' then s.plan_code
    else 'FREE' end
  from private.eva_product_subscriptions s where s.id = p_subscription_id;
$$;
revoke all on function private.eva_product_subscription_desired_plan(uuid) from public, anon, authenticated, service_role;

-- Recalcula e aplica na loja. Plano pago só com a flag ligada; FREE vale sempre. Nunca aplica FREE
-- numa loja que nunca recebeu o plano pago por esta assinatura (ela já está no FREE) nem numa que
-- tem outra assinatura paga (sync atrasado de uma assinatura antiga não derruba a nova).
-- SECURITY DEFINER (justificativa): único caminho para pedidos.mobipedidos_apply_plan (service_role); sem GRANT.
create function private.eva_product_subscription_sync(p_subscription_id uuid)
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
  if v_desired is not distinct from coalesce(s.applied_plan_code, 'FREE') then return 'unchanged'; end if;
  if v_desired <> 'FREE' and not coalesce(v_enabled, false) then return 'flag_off'; end if;
  if v_desired = 'FREE' and exists (select 1 from private.eva_product_subscriptions o
    where o.product_id = s.product_id and o.restaurant_id = s.restaurant_id and o.id <> s.id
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

-- A cobrança a pagar agora: a aberta mais antiga (atraso antes da renovação seguinte).
create function private.eva_product_subscription_open_period(p_subscription_id uuid)
returns private.eva_product_subscription_periods language sql stable set search_path = '' as $$
  select p.* from private.eva_product_subscription_periods p
  where p.subscription_id = p_subscription_id and p.status in ('PENDING', 'OVERDUE')
  order by p.due_date, p.id limit 1;
$$;
revoke all on function private.eva_product_subscription_open_period(uuid) from public, anon, authenticated, service_role;

create function private.eva_product_subscription_context(s private.eva_product_subscriptions)
returns jsonb language sql stable set search_path = '' as $$
  select jsonb_build_object(
    'subscriptionKey', s.id, 'status', s.status, 'productCode', s.product_code, 'planCode', s.plan_code,
    'empresaId', s.empresa_id, 'restaurantId', s.restaurant_id, 'amountCents', s.amount_cents,
    'dueDate', s.first_due_date,
    'paymentUrl', case when s.status = 'CREATED' and s.cancel_status = 'NONE'
      then (select p.payment_url from private.eva_product_subscription_open_period(s.id) p) end,
    'desiredPlanCode', s.desired_plan_code, 'appliedPlanCode', s.applied_plan_code,
    'cancelStatus', s.cancel_status, 'planActivated', s.applied_plan_code is not distinct from s.plan_code);
$$;
revoke all on function private.eva_product_subscription_context(private.eva_product_subscriptions) from public, anon, authenticated, service_role;

-- O que a edge e o worker precisam para fechar o cancelamento no Asaas. Só service_role; nunca vai
-- para o navegador. absentConclusive: passou tempo bastante para o POST incerto já ter aparecido.
create function private.eva_product_subscription_cancel_target(s private.eva_product_subscriptions)
returns jsonb language sql stable set search_path = '' as $$
  select private.eva_product_subscription_context(s) || jsonb_build_object(
    'subscriptionId', s.provider_subscription_id, 'customerId', s.provider_customer_id, 'accountRef', s.account_ref,
    'externalReference', s.external_reference,
    'customer', jsonb_build_object('legalName', s.customer_legal_name, 'document', s.customer_document, 'phone', s.customer_phone),
    'absentConclusive', s.provider_subscription_id is null and coalesce(s.dispatched_at, s.created_at) < now() - interval '15 minutes');
$$;
revoke all on function private.eva_product_subscription_cancel_target(private.eva_product_subscriptions) from public, anon, authenticated, service_role;

-- SECURITY DEFINER (justificativa): grava a assinatura em tabela privada; só authenticated e só o merchant_owner da loja (mobipedidos_require_role).
create function public.eva_product_checkout_prepare(p_input jsonb)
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
  where product_id = (v_gate ->> 'productId')::uuid and restaurant_id = v_restaurant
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

-- SECURITY DEFINER (justificativa): muda tabela privada e devolve a loja ao FREE; só authenticated e só o merchant_owner da loja.
create function public.eva_product_checkout_cancel(p_subscription_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare s private.eva_product_subscriptions; v_actor uuid := auth.uid();
begin
  if v_actor is null then raise exception 'product_checkout_access_denied' using errcode = '42501'; end if;
  select * into s from private.eva_product_subscriptions where id = p_subscription_id for update;
  if s.id is null then raise exception 'product_checkout_access_denied' using errcode = '42501'; end if;
  perform pedidos_private.mobipedidos_require_role(s.restaurant_id, array['merchant_owner']::pedidos.membership_role[], 'BILLING');
  if s.cancel_status = 'NONE' and s.status <> 'CANCELLED' then
    update private.eva_product_subscriptions
    set cancel_status = case when provider_subscription_id is null and status in ('DRAFT', 'FAILED') then 'NOT_NEEDED' else 'REQUESTED' end,
        status = case when status in ('DRAFT', 'FAILED') then 'CANCELLED' else status end,
        -- A edge tenta agora; o worker só repete se ela não fechar.
        cancel_retry_after = now() + interval '2 minutes',
        version = version + 1, updated_at = now()
    where id = s.id returning * into s;
    perform private.eva_product_subscription_record(s.id, 'cancel-requested', jsonb_build_object('cancelStatus', s.cancel_status), v_actor);
    perform private.eva_product_subscription_sync(s.id);
    select * into strict s from private.eva_product_subscriptions where id = s.id;
  end if;
  -- Vai para o navegador: nunca ids do Asaas, conta ou referência (a edge os lê
  -- pelo comando de serviço cancel_context).
  return private.eva_product_subscription_context(s)
    || jsonb_build_object('providerCancellationPending', s.cancel_status in ('REQUESTED', 'PROVIDER_UNKNOWN'));
end; $$;
revoke all on function public.eva_product_checkout_cancel(uuid) from public, anon, authenticated, service_role;
grant execute on function public.eva_product_checkout_cancel(uuid) to authenticated;

-- Resultado do cancelamento no Asaas, vindo da edge (pedido do dono) ou do worker (repetição).
-- BOUND grava o id achado pela referência; CANCELLED confirma; ABSENT fecha o POST que nunca chegou
-- ao Asaas; UNKNOWN fica para a próxima rodada e, repetindo, abre alerta. Nunca muda o plano.
-- SECURITY DEFINER (justificativa): grava em tabela privada e abre o alerta; sem GRANT.
create function private.eva_product_subscription_cancel_settle(p_id uuid, p_input jsonb, p_actor uuid)
returns private.eva_product_subscriptions language plpgsql security definer set search_path = '' as $$
declare s private.eva_product_subscriptions; v_outcome text := p_input ->> 'outcome';
begin
  select * into strict s from private.eva_product_subscriptions where id = p_id for update;
  if s.cancel_status not in ('REQUESTED', 'PROVIDER_UNKNOWN')
    or coalesce(v_outcome, '') not in ('CANCELLED', 'UNKNOWN', 'ABSENT', 'BOUND') then
    raise exception 'product_subscription_cancel_invalid' using errcode = '22023'; end if;
  if v_outcome = 'BOUND' then
    if s.provider_subscription_id is not null
      or coalesce(p_input ->> 'accountRef', '') !~ '^[^[:space:][:cntrl:]]{1,255}$'
      or coalesce(p_input ->> 'subscriptionId', '') !~ '^[^[:space:][:cntrl:]]{1,255}$'
      or coalesce(p_input ->> 'customerId', '') !~ '^[^[:space:][:cntrl:]]{1,255}$' then
      raise exception 'product_subscription_cancel_invalid' using errcode = '22023'; end if;
    update private.eva_product_subscriptions set provider_subscription_id = p_input ->> 'subscriptionId',
      provider_customer_id = p_input ->> 'customerId', account_ref = p_input ->> 'accountRef',
      version = version + 1, updated_at = now()
    where id = s.id returning * into s;
    perform private.eva_product_subscription_record(s.id, 'provider-cancel',
      jsonb_build_object('outcome', v_outcome, 'subscriptionId', s.provider_subscription_id), p_actor);
    return s;
  end if;
  if v_outcome = 'ABSENT' and (private.eva_product_subscription_cancel_target(s) ->> 'absentConclusive')::boolean is not true then
    raise exception 'product_subscription_cancel_invalid' using errcode = '22023'; end if;
  update private.eva_product_subscriptions
  set cancel_status = case v_outcome when 'CANCELLED' then 'PROVIDER_CANCELLED' when 'ABSENT' then 'NOT_NEEDED' else 'PROVIDER_UNKNOWN' end,
      status = case when v_outcome in ('CANCELLED', 'ABSENT') then 'CANCELLED' else status end,
      cancel_attempts = cancel_attempts + 1,
      version = version + 1, updated_at = now()
  where id = s.id returning * into s;
  perform private.eva_product_subscription_record(s.id, 'provider-cancel',
    jsonb_build_object('outcome', v_outcome, 'attempts', s.cancel_attempts), p_actor);
  if v_outcome = 'UNKNOWN' and s.cancel_attempts >= 5 then
    -- O Asaas pode seguir cobrando sem a EVA conseguir parar: uma pessoa confere.
    perform private.eva_cobranca_travada(s.empresa_id, s.product_id, 'product.subscription', s.id, 'cancelamento_produto_revisar',
      jsonb_build_object('attempts', s.cancel_attempts, 'hasProviderId', s.provider_subscription_id is not null));
  elsif v_outcome <> 'UNKNOWN' then
    update public.eva_data_quality_issues set status = 'RESOLVED', resolved_at = now()
    where empresa_id = s.empresa_id and entity_type = 'product.subscription' and entity_id = s.id
      and issue_code = 'cobranca_travada' and status = 'OPEN';
  end if;
  return s;
end; $$;
revoke all on function private.eva_product_subscription_cancel_settle(uuid, jsonb, uuid) from public, anon, authenticated, service_role;

-- SECURITY DEFINER (justificativa): lease e recibo do Asaas em tabela privada; EXECUTE só service_role (edge eva-product-checkout) e checa auth.role().
create function public.eva_product_subscription_command(p_actor_user_id uuid, p_action text, p_input jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare s private.eva_product_subscriptions; v_first jsonb; v_id text;
begin
  if auth.role() is distinct from 'service_role' or jsonb_typeof(p_input) is distinct from 'object'
    or p_action is null or p_action not in ('claim', 'context', 'finish', 'unknown', 'failed', 'cancel_context', 'cancelled')
    or coalesce(p_input ->> 'subscriptionKey', '') !~ '^[0-9a-f]{8}-([0-9a-f]{4}-){3}[0-9a-f]{12}$' then
    raise exception 'product_subscription_access_denied' using errcode = '42501'; end if;
  select * into s from private.eva_product_subscriptions where id = (p_input ->> 'subscriptionKey')::uuid for update;
  -- O cancelamento pode vir de outro dono da mesma loja.
  if s.id is null or (s.actor_user_id is distinct from p_actor_user_id and not (p_action in ('cancel_context', 'cancelled') and exists (
    select 1 from pedidos.memberships m where m.restaurant_id = s.restaurant_id and m.status = 'active'
      and m.role = 'merchant_owner' and m.user_id = coalesce(private.eva_resolve_profile_user_id(p_actor_user_id), p_actor_user_id)))) then
    raise exception 'product_subscription_access_denied' using errcode = '42501'; end if;

  if p_action = 'cancel_context' then
    -- O que a edge precisa para o DELETE no Asaas pedido pelo dono. Só service_role;
    -- nunca vai para o navegador.
    if s.cancel_status not in ('REQUESTED', 'PROVIDER_UNKNOWN') then
      raise exception 'product_subscription_cancel_invalid' using errcode = '22023'; end if;
    return private.eva_product_subscription_cancel_target(s);
  end if;

  if p_action = 'cancelled' then
    return private.eva_product_subscription_context(private.eva_product_subscription_cancel_settle(s.id, p_input, p_actor_user_id));
  end if;
  -- Cancelamento pedido no meio do despacho: nada de novo POST, mas o recibo do POST em voo ainda
  -- entra. Sem ele o id se perde e a assinatura fica cobrando no Asaas.
  if s.status = 'CANCELLED' or (s.cancel_status <> 'NONE' and p_action not in ('context', 'finish', 'unknown', 'failed')) then
    raise exception 'product_subscription_cancelled' using errcode = '42501'; end if;

  if p_action = 'claim' then
    if private.eva_product_checkout_gate(s.product_code) is null then
      raise exception 'product_checkout_not_sellable' using errcode = '42501'; end if;
    -- Um lease que ficou para trás nunca vira outro POST: só reconciliação.
    if s.status = 'DISPATCHING' and s.dispatched_at < now() - interval '2 minutes' then
      update private.eva_product_subscriptions set status = 'UNKNOWN', version = version + 1, updated_at = now()
      where id = s.id returning * into s;
      perform private.eva_product_subscription_record(s.id, 'lease-expired', '{}'::jsonb, p_actor_user_id);
    end if;
    if s.status in ('DRAFT', 'FAILED') and s.provider_subscription_id is null then
      update private.eva_product_subscriptions set status = 'DISPATCHING', dispatched_at = now(), version = version + 1, updated_at = now()
      where id = s.id returning * into s;
      perform private.eva_product_subscription_record(s.id, 'claimed', jsonb_build_object('version', s.version), p_actor_user_id);
      return private.eva_product_subscription_context(s) || jsonb_build_object('status', 'CLAIMED');
    end if;
    return private.eva_product_subscription_context(s)
      || jsonb_build_object('status', case when s.status = 'DISPATCHING' then 'IN_PROGRESS' else s.status end);
  end if;

  if s.status not in ('DISPATCHING', 'UNKNOWN', 'CREATED') then
    raise exception 'product_subscription_not_dispatching' using errcode = '42501'; end if;

  if p_action = 'context' then
    return private.eva_product_subscription_context(s) || jsonb_build_object(
      'externalReference', s.external_reference, 'subscriptionId', s.provider_subscription_id,
      'customerId', s.provider_customer_id, 'accountRef', s.account_ref, 'firstPaymentId', s.first_payment_id,
      'openPaymentId', (select p.provider_payment_id from private.eva_product_subscription_open_period(s.id) p),
      'customer', jsonb_build_object('legalName', s.customer_legal_name, 'document', s.customer_document, 'phone', s.customer_phone));
  end if;

  if p_action in ('unknown', 'failed') then
    if p_action = 'failed' and (s.provider_subscription_id is not null or s.status <> 'DISPATCHING') then
      raise exception 'product_subscription_retry_denied' using errcode = '42501'; end if;
    if s.status <> 'CREATED' then
      -- POST recusado com cancelamento pedido: nada chegou ao Asaas, nada a desfazer.
      update private.eva_product_subscriptions set
        status = case when p_action = 'unknown' then 'UNKNOWN' when s.cancel_status <> 'NONE' then 'CANCELLED' else 'FAILED' end,
        cancel_status = case when p_action = 'failed' and s.cancel_status <> 'NONE' then 'NOT_NEEDED' else cancel_status end,
        version = version + 1, updated_at = now() where id = s.id returning * into s;
      perform private.eva_product_subscription_record(s.id, p_action, '{}'::jsonb, p_actor_user_id);
    end if;
    return private.eva_product_subscription_context(s);
  end if;

  -- finish: o recibo da criação precisa bater com o que a EVA gravou.
  if coalesce(p_input ->> 'accountRef', '') !~ '^[^[:space:][:cntrl:]]{1,255}$'
    or coalesce(p_input ->> 'subscriptionId', '') !~ '^[^[:space:][:cntrl:]]{1,255}$'
    or coalesce(p_input ->> 'customerId', '') !~ '^[^[:space:][:cntrl:]]{1,255}$'
    or p_input ->> 'cycle' is distinct from 'MONTHLY' or p_input ->> 'billingType' is distinct from 'PIX'
    or p_input ->> 'externalReference' is distinct from s.external_reference
    or p_input ->> 'amountCents' is distinct from s.amount_cents::text
    or p_input ->> 'dueDate' is distinct from s.first_due_date::text then
    raise exception 'product_subscription_receipt_invalid' using errcode = '22023'; end if;
  if s.provider_subscription_id is not null and (s.provider_subscription_id is distinct from p_input ->> 'subscriptionId'
    or s.provider_customer_id is distinct from p_input ->> 'customerId' or s.account_ref is distinct from p_input ->> 'accountRef') then
    raise exception 'product_subscription_receipt_conflict' using errcode = '23505'; end if;
  update private.eva_product_subscriptions set provider_subscription_id = p_input ->> 'subscriptionId',
    provider_customer_id = p_input ->> 'customerId', account_ref = p_input ->> 'accountRef',
    status = case when status = 'CREATED' then status else 'UNKNOWN' end, version = version + 1, updated_at = now()
  where id = s.id returning * into s;
  v_first := p_input -> 'firstPayment';
  if v_first is null or v_first = 'null'::jsonb then
    perform private.eva_product_subscription_record(s.id, 'mapped', jsonb_build_object('subscriptionId', s.provider_subscription_id), p_actor_user_id);
    return private.eva_product_subscription_context(s);
  end if;
  v_id := v_first ->> 'paymentId';
  if jsonb_typeof(v_first) <> 'object' or coalesce(v_id, '') !~ '^[^[:space:][:cntrl:]]{1,255}$'
    or coalesce(v_first ->> 'invoiceUrl', '') !~ '^https://(www\.|sandbox\.)?asaas\.com/[^[:space:][:cntrl:]#]*$'
    or v_first ->> 'subscriptionId' is distinct from s.provider_subscription_id
    or v_first ->> 'customerId' is distinct from s.provider_customer_id
    or v_first ->> 'dueDate' is distinct from s.first_due_date::text
    or v_first ->> 'externalReference' is distinct from s.external_reference
    or v_first ->> 'amountCents' is distinct from s.amount_cents::text then
    raise exception 'product_subscription_first_payment_invalid' using errcode = '22023'; end if;
  if s.first_payment_id is not null and s.first_payment_id is distinct from v_id then
    raise exception 'product_subscription_receipt_conflict' using errcode = '23505'; end if;
  insert into private.eva_product_subscription_periods(subscription_id, account_ref, provider_payment_id, due_date, amount_cents, payment_url)
  values (s.id, s.account_ref, v_id, s.first_due_date, s.amount_cents, v_first ->> 'invoiceUrl')
  on conflict (account_ref, provider_payment_id) do update
    set payment_url = coalesce(private.eva_product_subscription_periods.payment_url, excluded.payment_url);
  if not exists (select 1 from private.eva_product_subscription_periods p where p.subscription_id = s.id
    and p.account_ref = s.account_ref and p.provider_payment_id = v_id and p.due_date = s.first_due_date) then
    raise exception 'product_subscription_receipt_conflict' using errcode = '23505'; end if;
  update private.eva_product_subscriptions set status = 'CREATED', first_payment_id = v_id,
    payment_url = v_first ->> 'invoiceUrl', version = version + 1, updated_at = now()
  where id = s.id returning * into s;
  perform private.eva_product_subscription_record(s.id, 'created',
    jsonb_build_object('subscriptionId', s.provider_subscription_id, 'paymentId', v_id), p_actor_user_id);
  -- Criar no Asaas não ativa nada: o plano pago espera o PAYMENT_RECEIVED.
  return private.eva_product_subscription_context(s) || jsonb_build_object('paymentUrl', s.payment_url);
end; $$;
revoke all on function public.eva_product_subscription_command(uuid, text, jsonb) from public, anon, authenticated, service_role;
grant execute on function public.eva_product_subscription_command(uuid, text, jsonb) to service_role;

-- Um evento do inbox aplicado a uma assinatura do produto.
-- SECURITY DEFINER (justificativa): lê a inbox privada do Asaas e grava o período; sem GRANT.
create function private.eva_product_subscription_apply_event(p_inbox_id uuid, p_subscription_id uuid)
returns text language plpgsql security definer set search_path = '' as $$
declare i private.eva_finance_asaas_event_inbox; s private.eva_product_subscriptions;
  p private.eva_product_subscription_periods; e jsonb; v_status text; v_due date; v_url text;
begin
  select * into strict i from private.eva_finance_asaas_event_inbox where id = p_inbox_id for update;
  select * into strict s from private.eva_product_subscriptions where id = p_subscription_id for update;
  e := i.normalized_event;
  if s.empresa_id is distinct from i.empresa_id or s.account_ref is distinct from i.account_ref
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

-- SECURITY DEFINER (justificativa): lê e marca a inbox privada do Asaas; EXECUTE só service_role (asaas-payment-inbox-worker) e checa auth.role().
create function public.eva_product_subscription_inbox_process(p_empresa_id uuid, p_product_id uuid, p_account_ref text, p_limit integer default 25)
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
      where s.product_id = p_product_id and s.empresa_id = inbox.empresa_id and s.account_ref = inbox.account_ref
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
    where s.product_id = p_product_id and s.empresa_id = p_empresa_id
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

notify pgrst, 'reload schema';
commit;
