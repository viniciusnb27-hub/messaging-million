-- MobiPedidos, frente E2: proposta do vendedor, link de venda e loja criada depois do pagamento.
--
-- Caminho igual ao da MobiMedical: o vendedor gera a proposta em link, o cliente aceita os termos e
-- paga por Pix recorrente, a EVA lança a venda e a loja nasce sozinha.
--
-- * private.eva_product_sales: a venda, do link até a loja. Guarda só o hash do token.
-- * public.eva_product_sale_link_create e _list (logado, quem vende o produto na empresa vendedora).
-- * public.eva_product_sale_offer, _accept e _status (só service_role): a edge pública eva-product-sale.
-- * Assinatura sem loja: restaurant_id passa a aceitar nulo quando há venda. A loja entra depois do
--   pagamento. O ator da assinatura é a própria venda: nenhum usuário existe antes da loja.
-- * private.eva_product_subscription_sync: mesmo corpo de 20261106153000. Sem loja, marca a venda como
--   paga em vez de aplicar plano.
-- * public.eva_product_sale_provision_due, _bind_user, _apply e _fail (só service_role): o worker cria o
--   usuário e chama pedidos.mobipedidos_apply_eva_provision, que é idempotente pelo request_id da venda.
--
-- Regras:
-- * Sem pagamento recebido não nasce loja. Nada ativa antes de PAYMENT_RECEIVED.
-- * Venda aceita e não paga expira em 7 dias; a cobrança aberta vai para o cancelamento que já existe.
-- * E-mail de usuário que já existe não vira dono de loja: a venda fica FAILED com alerta. Dar acesso à
--   conta de outra pessoa só porque alguém digitou o e-mail dela seria o pior erro aqui. A tela não diz
--   por quê, para não revelar quem tem conta.
-- * Cada venda é um cliente novo (customer_id = id da venda): digitar o CNPJ de outro não dá acesso a
--   tenant de ninguém. Várias unidades do mesmo cliente ficam para depois.
-- * Termos, versão, carência e autoatendimento vêm da flag. Sem termos, a venda fica fechada.
--
-- Desligado por flag: 'eva_mobipedidos_commercial' false e 'eva_paid_checkout' false fecham tudo.
-- dono: Diretoria (Ederson) liga a flag e define termsVersion, termsUrl e selfServiceEnabled.
-- SECURITY DEFINER (justificativa): as tabelas são privadas, sem GRANT para papel de API. As funções
-- públicas de serviço checam auth.role(); as logadas checam eva_product_seller_can. search_path vazio.
-- Rollback: forward-fix (flag desligada fecha a venda; as linhas ficam como trilha).
begin;

create table private.eva_product_sales (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  product_id uuid not null references public.eva_products(id) on delete restrict,
  plan_id uuid references public.eva_product_plans(id) on delete restrict,
  plan_code text check (plan_code is null or plan_code in ('COMPLETO', 'IA')),
  source text not null check (source in ('SELLER_LINK', 'SELF_SERVICE')),
  seller_user_id uuid references auth.users(id) on delete set null,
  lead_id uuid references public.crm_leads(id) on delete set null,
  token_hash text unique check (token_hash is null or token_hash ~ '^[0-9a-f]{64}$'),
  status_token_hash text unique check (status_token_hash is null or status_token_hash ~ '^[0-9a-f]{64}$'),
  status text not null default 'OPEN'
    check (status in ('OPEN', 'ACCEPTED', 'PAID', 'PROVISIONED', 'FAILED', 'EXPIRED', 'CANCELLED')),
  valid_until date not null,
  idempotency_key uuid unique,
  terms_version text check (terms_version is null or length(terms_version) between 1 and 60),
  acceptance jsonb check (acceptance is null or jsonb_typeof(acceptance) = 'object'),
  accepted_at timestamptz,
  paid_at timestamptz,
  store_name text check (store_name is null or length(btrim(store_name)) between 2 and 120),
  customer_email text check (customer_email is null or (length(customer_email) <= 320
    and customer_email ~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$')),
  subscription_id uuid unique references private.eva_product_subscriptions(id) on delete restrict,
  restaurant_id uuid references pedidos.restaurants(id) on delete restrict,
  admin_user_id uuid references auth.users(id) on delete restrict,
  customer_unit_id uuid not null default gen_random_uuid(),
  provision_request_id uuid not null default gen_random_uuid(),
  provision_attempts integer not null default 0 check (provision_attempts >= 0),
  provision_retry_after timestamptz,
  provision_error_code text check (provision_error_code is null or provision_error_code ~ '^[a-z0-9_]{1,60}$'),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check ((source = 'SELLER_LINK') = (token_hash is not null)),
  check (status = 'OPEN' or status in ('EXPIRED', 'CANCELLED') or
    (subscription_id is not null and accepted_at is not null and terms_version is not null and customer_email is not null))
);
create index eva_product_sales_empresa_idx on private.eva_product_sales (empresa_id, created_at desc);
create index eva_product_sales_product_idx on private.eva_product_sales (product_id);
create index eva_product_sales_plan_idx on private.eva_product_sales (plan_id) where plan_id is not null;
create index eva_product_sales_seller_idx on private.eva_product_sales (seller_user_id, created_at desc) where seller_user_id is not null;
create index eva_product_sales_lead_idx on private.eva_product_sales (lead_id) where lead_id is not null;
create index eva_product_sales_restaurant_idx on private.eva_product_sales (restaurant_id) where restaurant_id is not null;
create index eva_product_sales_admin_idx on private.eva_product_sales (admin_user_id) where admin_user_id is not null;
create index eva_product_sales_due_idx on private.eva_product_sales (status, provision_retry_after) where status in ('ACCEPTED', 'PAID');

alter table private.eva_product_sales enable row level security;
revoke all on private.eva_product_sales from public, anon, authenticated, service_role;
create policy eva_product_sales_service_only on private.eva_product_sales
  for all to service_role using (true) with check (true);

alter table private.eva_product_subscriptions
  add column sale_id uuid references private.eva_product_sales(id) on delete restrict,
  alter column restaurant_id drop not null,
  add constraint eva_product_subscriptions_store_or_sale check (restaurant_id is not null or sale_id is not null);
create index eva_product_subscriptions_sale_idx on private.eva_product_subscriptions (sale_id) where sale_id is not null;

-- A venda aberta: checkout vendável, flag ligada e termos publicados. Nulo = fechada.
-- SECURITY DEFINER (justificativa): lê pedidos_private.runtime_flags, que nenhum papel de API alcança; sem GRANT.
create function private.eva_product_sale_gate()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_flag pedidos_private.runtime_flags; v_gate jsonb := private.eva_product_checkout_gate('MOBIPEDIDOS');
begin
  select * into v_flag from pedidos_private.runtime_flags where key = 'eva_mobipedidos_commercial';
  if v_gate is null or v_flag.key is null or not v_flag.enabled
    or length(coalesce(v_flag.value ->> 'termsVersion', '')) not between 1 and 60
    or length(coalesce(v_flag.value ->> 'termsUrl', '')) > 500
    or coalesce(v_flag.value ->> 'termsUrl', '') !~ '^https://[^[:space:][:cntrl:]]+$' then
    return null;
  end if;
  return v_gate || jsonb_build_object('termsVersion', v_flag.value ->> 'termsVersion', 'termsUrl', v_flag.value ->> 'termsUrl',
    'selfService', (v_flag.value ->> 'selfServiceEnabled') is not distinct from 'true');
end; $$;
revoke all on function private.eva_product_sale_gate() from public, anon, authenticated, service_role;

-- SECURITY DEFINER (justificativa): lê o catálogo para a edge pública; sem GRANT.
create function private.eva_product_sale_plan(p_product_id uuid, p_code text)
returns public.eva_product_plans language sql stable security definer set search_path = '' as $$
  select plan.* from public.eva_product_plans plan
  where plan.product_id = p_product_id and plan.code = p_code and plan.status = 'approved'
    and plan.billing_interval = 'monthly' and plan.price_cents > 0 and coalesce(plan.setup_fee_cents, 0) = 0;
$$;
revoke all on function private.eva_product_sale_plan(uuid, text) from public, anon, authenticated, service_role;

-- O vendedor gera o link. O token aparece só aqui; o banco guarda o hash.
-- SECURITY DEFINER (justificativa): grava em tabela privada; só authenticated e só quem vende o produto na empresa vendedora.
create function public.eva_product_sale_link_create(p_input jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_actor uuid := auth.uid(); v_gate jsonb; v_product public.eva_products; v_plan public.eva_product_plans;
  v_empresa uuid; v_token text; v_lead uuid; v_sale private.eva_product_sales;
begin
  if v_actor is null or jsonb_typeof(p_input) is distinct from 'object'
    or coalesce(p_input ->> 'empresaId', '') !~ '^[0-9a-f]{8}-([0-9a-f]{4}-){3}[0-9a-f]{12}$'
    or coalesce(p_input ->> 'planCode', '') not in ('COMPLETO', 'IA')
    or coalesce(p_input ->> 'leadId', '00000000-0000-0000-0000-000000000000') !~ '^[0-9a-f]{8}-([0-9a-f]{4}-){3}[0-9a-f]{12}$' then
    raise exception 'product_sale_invalid_input' using errcode = '22023'; end if;
  v_empresa := (p_input ->> 'empresaId')::uuid;
  select * into v_product from public.eva_products where code = 'MOBIPEDIDOS';
  if not private.eva_product_seller_can(v_empresa, v_product, v_actor) then
    raise exception 'product_sale_access_denied' using errcode = '42501'; end if;
  v_gate := private.eva_product_sale_gate();
  if v_gate is null then raise exception 'product_sale_disabled' using errcode = '42501'; end if;
  -- Quem cobra é a empresa vendedora da flag: link de outra empresa não teria quem receba.
  if (v_gate ->> 'empresaId')::uuid is distinct from v_empresa then
    raise exception 'product_sale_access_denied' using errcode = '42501'; end if;
  v_plan := private.eva_product_sale_plan(v_product.id, p_input ->> 'planCode');
  if v_plan.id is null then raise exception 'product_sale_plan_not_approved' using errcode = '42501'; end if;
  v_lead := (p_input ->> 'leadId')::uuid;
  if v_lead is not null and not exists (select 1 from public.crm_leads l where l.id = v_lead and l.empresa_id = v_empresa) then
    raise exception 'product_sale_invalid_input' using errcode = '22023'; end if;
  v_token := encode(extensions.gen_random_bytes(24), 'hex');
  insert into private.eva_product_sales(empresa_id, product_id, plan_id, plan_code, source, seller_user_id, lead_id, token_hash, valid_until)
  values (v_empresa, v_product.id, v_plan.id, v_plan.code, 'SELLER_LINK', v_actor, v_lead,
    encode(extensions.digest(v_token, 'sha256'), 'hex'), (now() at time zone 'America/Sao_Paulo')::date + 7)
  returning * into v_sale;
  return jsonb_build_object('saleKey', v_sale.id, 'token', v_token, 'validUntil', v_sale.valid_until, 'planCode', v_sale.plan_code);
end; $$;
revoke all on function public.eva_product_sale_link_create(jsonb) from public, anon, authenticated, service_role;
grant execute on function public.eva_product_sale_link_create(jsonb) to authenticated;

-- Vendedor vê as suas; dono e quem administra o produto veem todas. Sem dado do cliente além do nome da loja.
-- SECURITY DEFINER (justificativa): lê tabela privada; só authenticated e só quem vende o produto na empresa pedida.
create function public.eva_product_sales_list(p_empresa_id uuid, p_limit integer default 50)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_actor uuid := auth.uid(); v_product public.eva_products; v_all boolean;
begin
  select * into v_product from public.eva_products where code = 'MOBIPEDIDOS';
  if not private.eva_product_seller_can(p_empresa_id, v_product, v_actor) then
    raise exception 'product_sale_access_denied' using errcode = '42501'; end if;
  v_all := private.eva_is_active_single_owner(v_actor)
    or 'product.mobipedidos.manage' = any(private.eva_effective_capabilities(p_empresa_id, v_actor))
    or '*' = any(private.eva_effective_capabilities(p_empresa_id, v_actor));
  return coalesce((select jsonb_agg(jsonb_build_object('saleKey', x.id, 'planCode', x.plan_code, 'status', x.status,
      'source', x.source, 'sellerUserId', x.seller_user_id, 'validUntil', x.valid_until, 'createdAt', x.created_at,
      'restaurantId', x.restaurant_id, 'storeName', x.store_name) order by x.created_at desc)
    from (select * from private.eva_product_sales s where s.empresa_id = p_empresa_id
            and (v_all or s.seller_user_id = v_actor)
          order by s.created_at desc limit greatest(1, least(coalesce(p_limit, 50), 200))) x), '[]'::jsonb);
end; $$;
revoke all on function public.eva_product_sales_list(uuid, integer) from public, anon, authenticated, service_role;
grant execute on function public.eva_product_sales_list(uuid, integer) to authenticated;

-- O que a página pública mostra. p_token_hash nulo é o autoatendimento.
-- SECURITY DEFINER (justificativa): lê flag, catálogo e tabela privada; EXECUTE só service_role e checa auth.role().
create function public.eva_product_sale_offer(p_token_hash text default null)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_gate jsonb; v_sale private.eva_product_sales; v_plans jsonb;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'product_sale_access_denied' using errcode = '42501'; end if;
  v_gate := private.eva_product_sale_gate();
  if v_gate is null then return jsonb_build_object('sellable', false, 'plans', '[]'::jsonb, 'terms', null, 'sale', null); end if;
  if p_token_hash is not null then
    select * into v_sale from private.eva_product_sales where token_hash = p_token_hash;
    if v_sale.id is null or v_sale.status <> 'OPEN' then raise exception 'product_sale_link_invalid' using errcode = '42501'; end if;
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
    and (v_sale.id is null or plan.id = v_sale.plan_id);
  return jsonb_build_object('sellable', true, 'plans', v_plans,
    'terms', jsonb_build_object('version', v_gate ->> 'termsVersion', 'url', v_gate ->> 'termsUrl'),
    'sale', case when v_sale.id is not null then jsonb_build_object('planCode', v_sale.plan_code, 'validUntil', v_sale.valid_until) end);
end; $$;
revoke all on function public.eva_product_sale_offer(text) from public, anon, authenticated, service_role;
grant execute on function public.eva_product_sale_offer(text) to service_role;

-- Aceite dos termos: grava a evidência e deixa a assinatura em rascunho, sem loja. A edge segue pelo
-- mesmo despacho do checkout, com a venda como ator.
-- SECURITY DEFINER (justificativa): grava em tabelas privadas; EXECUTE só service_role e checa auth.role().
create function public.eva_product_sale_accept(p_input jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_gate jsonb; v_key uuid; v_code text := p_input ->> 'plan_code'; v_plan public.eva_product_plans;
  v_token text := p_input ->> 'token_hash'; v_status_hash text := p_input ->> 'status_token_hash';
  v_customer jsonb := p_input -> 'customer'; v_name text; v_document text; v_phone text; v_email text; v_store text;
  v_sale private.eva_product_sales; s private.eva_product_subscriptions; v_id uuid := gen_random_uuid(); v_sale_id uuid;
  v_today date := (now() at time zone 'America/Sao_Paulo')::date;
begin
  if auth.role() is distinct from 'service_role' or jsonb_typeof(p_input) is distinct from 'object' then
    raise exception 'product_sale_access_denied' using errcode = '42501'; end if;
  v_gate := private.eva_product_sale_gate();
  if v_gate is null then raise exception 'product_sale_disabled' using errcode = '42501'; end if;
  if coalesce(p_input ->> 'idempotency_key', '') !~ '^[0-9a-f]{8}-([0-9a-f]{4}-){3}[0-9a-f]{12}$'
    or coalesce(v_code, '') not in ('COMPLETO', 'IA') or coalesce(v_status_hash, '') !~ '^[0-9a-f]{64}$'
    or (v_token is not null and v_token !~ '^[0-9a-f]{64}$') or jsonb_typeof(v_customer) is distinct from 'object' then
    raise exception 'product_sale_invalid_input' using errcode = '22023'; end if;
  if p_input ->> 'accepted_terms_version' is distinct from v_gate ->> 'termsVersion' then
    raise exception 'product_sale_terms_outdated' using errcode = '22023'; end if;
  v_key := (p_input ->> 'idempotency_key')::uuid;
  v_name := btrim(coalesce(v_customer ->> 'legal_name', ''));
  v_document := coalesce(v_customer ->> 'document', '');
  v_phone := coalesce(v_customer ->> 'phone', '');
  v_email := lower(btrim(coalesce(v_customer ->> 'email', '')));
  v_store := btrim(coalesce(p_input ->> 'store_name', ''));
  if length(v_name) not between 3 and 180 or v_document !~ '^([0-9]{11}|[0-9]{14})$' or v_phone !~ '^[0-9]{10,13}$'
    or length(v_email) > 320 or v_email !~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$'
    or length(v_store) not between 2 and 120 then
    raise exception 'product_sale_invalid_customer' using errcode = '22023'; end if;

  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('product-sale:' || v_key, 0));
  select * into v_sale from private.eva_product_sales where idempotency_key = v_key for update;
  if v_sale.id is not null then
    -- Repetição do mesmo aceite: nada novo, só um token de consulta novo para esta aba.
    select * into strict s from private.eva_product_subscriptions where id = v_sale.subscription_id;
    if s.customer_document is distinct from v_document or s.plan_code is distinct from v_code then
      raise exception 'product_sale_idempotency_conflict' using errcode = '23505'; end if;
    update private.eva_product_sales set status_token_hash = v_status_hash, updated_at = now() where id = v_sale.id;
    return private.eva_product_subscription_context(s) || jsonb_build_object('saleKey', v_sale.id, 'actorKey', s.actor_user_id);
  end if;

  if v_token is not null then
    select * into v_sale from private.eva_product_sales where token_hash = v_token for update;
    if v_sale.id is null or v_sale.status <> 'OPEN' or v_sale.plan_code is distinct from v_code then
      raise exception 'product_sale_link_invalid' using errcode = '42501'; end if;
    if v_sale.valid_until < v_today then raise exception 'product_sale_link_expired' using errcode = '42501'; end if;
  elsif (v_gate ->> 'selfService')::boolean is not true then
    raise exception 'product_sale_link_invalid' using errcode = '42501';
  end if;
  v_plan := private.eva_product_sale_plan((v_gate ->> 'productId')::uuid, v_code);
  if v_plan.id is null then raise exception 'product_sale_plan_not_approved' using errcode = '42501'; end if;
  v_sale_id := coalesce(v_sale.id, gen_random_uuid());
  if v_sale.id is null then
    insert into private.eva_product_sales(id, empresa_id, product_id, plan_id, plan_code, source, valid_until)
    values (v_sale_id, (v_gate ->> 'empresaId')::uuid, (v_gate ->> 'productId')::uuid, v_plan.id, v_plan.code, 'SELF_SERVICE', v_today + 7)
    returning * into v_sale;
  end if;
  insert into private.eva_product_subscriptions(id, empresa_id, product_id, product_code, plan_id, plan_code, sale_id,
    actor_user_id, idempotency_key, external_reference, amount_cents, first_due_date,
    customer_legal_name, customer_document, customer_phone, seller_user_id, source_lead_id)
  values (v_id, v_sale.empresa_id, v_sale.product_id, 'MOBIPEDIDOS', v_plan.id, v_plan.code, v_sale_id,
    v_sale_id, v_key, 'EVA-MP-' || replace(v_id::text, '-', ''), v_plan.price_cents, v_today,
    v_name, v_document, v_phone, v_sale.seller_user_id, v_sale.lead_id)
  returning * into s;
  update private.eva_product_sales set status = 'ACCEPTED', accepted_at = now(), idempotency_key = v_key, subscription_id = s.id,
    status_token_hash = v_status_hash, terms_version = v_gate ->> 'termsVersion', store_name = v_store, customer_email = v_email,
    valid_until = v_today + 7,
    acceptance = jsonb_build_object('termsVersion', v_gate ->> 'termsVersion', 'termsUrl', v_gate ->> 'termsUrl',
      'acceptedByName', v_name, 'ipHash', p_input ->> 'ip_hash', 'userAgentHash', p_input ->> 'user_agent_hash'),
    updated_at = now()
  where id = v_sale_id;
  perform private.eva_product_subscription_record(s.id, 'prepared',
    jsonb_build_object('planCode', s.plan_code, 'amountCents', s.amount_cents, 'saleId', v_sale_id), null);
  return private.eva_product_subscription_context(s) || jsonb_build_object('saleKey', v_sale_id, 'actorKey', v_sale_id);
end; $$;
revoke all on function public.eva_product_sale_accept(jsonb) from public, anon, authenticated, service_role;
grant execute on function public.eva_product_sale_accept(jsonb) to service_role;

-- A página consulta depois do pagamento. Nunca devolve o e-mail inteiro.
-- SECURITY DEFINER (justificativa): lê tabelas privadas; EXECUTE só service_role e checa auth.role().
create function public.eva_product_sale_status(p_status_token_hash text)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v private.eva_product_sales; v_url text; v_slug text;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'product_sale_access_denied' using errcode = '42501'; end if;
  select * into v from private.eva_product_sales where status_token_hash = p_status_token_hash;
  if v.id is null then raise exception 'product_sale_link_invalid' using errcode = '42501'; end if;
  select p.payment_url into v_url from private.eva_product_subscription_open_period(v.subscription_id) p;
  select r.slug into v_slug from pedidos.restaurants r where r.id = v.restaurant_id;
  return jsonb_build_object(
    'status', case v.status when 'ACCEPTED' then 'PAYMENT_PENDING' when 'EXPIRED' then 'CANCELLED' else v.status end,
    'paymentUrl', case when v.status = 'ACCEPTED' then v_url end,
    'storeSlug', v_slug,
    'email', case when v.status = 'PROVISIONED' then left(v.customer_email, 1) || '***' || substr(v.customer_email, strpos(v.customer_email, '@')) end);
end; $$;
revoke all on function public.eva_product_sale_status(text) from public, anon, authenticated, service_role;
grant execute on function public.eva_product_sale_status(text) to service_role;

-- Mesmo corpo de 20261106153000. Sem loja ainda, o pagamento marca a venda e o worker cria a loja.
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

-- Expira as vendas vencidas e devolve as pagas que ainda não têm loja.
-- SECURITY DEFINER (justificativa): lê e grava tabelas privadas; EXECUTE só service_role e checa auth.role().
create function public.eva_product_sale_provision_due(p_limit integer default 10)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v record; v_items jsonb := '[]'::jsonb; v_today date := (now() at time zone 'America/Sao_Paulo')::date;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'product_sale_access_denied' using errcode = '42501'; end if;
  if p_limit is null or p_limit not between 1 and 50 then
    raise exception 'product_sale_invalid_input' using errcode = '22023'; end if;
  -- Sem pagamento em 7 dias: a cobrança aberta vai para o cancelamento que o worker já repete.
  for v in select x.id, x.subscription_id from private.eva_product_sales x
    where x.status = 'ACCEPTED' and x.valid_until < v_today order by x.valid_until, x.id
    for update skip locked limit 50
  loop
    update private.eva_product_subscriptions
    set cancel_status = case when provider_subscription_id is null and status in ('DRAFT', 'FAILED') then 'NOT_NEEDED' else 'REQUESTED' end,
        status = case when status in ('DRAFT', 'FAILED') then 'CANCELLED' else status end,
        version = version + 1, updated_at = now()
    where id = v.subscription_id and cancel_status = 'NONE' and status <> 'CANCELLED';
    update private.eva_product_sales set status = 'EXPIRED', updated_at = now() where id = v.id;
    perform private.eva_product_subscription_record(v.subscription_id, 'sale-expired', '{}'::jsonb, null);
  end loop;
  if private.eva_product_sale_gate() is null then return jsonb_build_object('items', '[]'::jsonb); end if;
  for v in select x.id, x.customer_email, x.store_name, x.admin_user_id, s.customer_legal_name
    from private.eva_product_sales x join private.eva_product_subscriptions s on s.id = x.subscription_id
    where x.status = 'PAID' and coalesce(x.provision_retry_after, x.updated_at) <= now()
      and private.eva_product_subscription_desired_plan(s.id) <> 'FREE'
    order by x.paid_at, x.id for update of x skip locked limit p_limit
  loop
    update private.eva_product_sales set provision_retry_after = now() + interval '1 minute' * power(2, least(provision_attempts, 9))
    where id = v.id;
    v_items := v_items || jsonb_build_array(jsonb_build_object('saleKey', v.id, 'email', v.customer_email,
      'name', v.customer_legal_name, 'adminUserId', v.admin_user_id));
  end loop;
  return jsonb_build_object('items', v_items);
end; $$;
revoke all on function public.eva_product_sale_provision_due(integer) from public, anon, authenticated, service_role;
grant execute on function public.eva_product_sale_provision_due(integer) to service_role;

-- Prende o usuário à venda. Nulo: procura o usuário que esta venda criou numa tentativa anterior.
-- Usuário de fora nunca entra: só o que carrega a marca desta venda.
-- SECURITY DEFINER (justificativa): lê auth.users e grava tabela privada; EXECUTE só service_role e checa auth.role().
create function public.eva_product_sale_provision_bind_user(p_sale_id uuid, p_user_id uuid default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v private.eva_product_sales; v_user uuid;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'product_sale_access_denied' using errcode = '42501'; end if;
  select * into v from private.eva_product_sales where id = p_sale_id for update;
  if v.id is null or v.status <> 'PAID' then raise exception 'product_sale_invalid_input' using errcode = '22023'; end if;
  select u.id into v_user from auth.users u
  where lower(u.email) = v.customer_email and u.raw_app_meta_data ->> 'eva_product_sale' = v.id::text
    and (p_user_id is null or u.id = p_user_id);
  if v_user is null then return jsonb_build_object('adminUserId', null); end if;
  -- O provisionamento exige perfil ativo. Perfil não dá papel nenhum na EVA: só a loja.
  insert into public.profiles(id, name, email, active)
  select v_user, left(s.customer_legal_name, 120), v.customer_email, true
  from private.eva_product_subscriptions s where s.id = v.subscription_id
  on conflict (id) do nothing;
  update private.eva_product_sales set admin_user_id = v_user, updated_at = now() where id = v.id;
  return jsonb_build_object('adminUserId', v_user);
end; $$;
revoke all on function public.eva_product_sale_provision_bind_user(uuid, uuid) from public, anon, authenticated, service_role;
grant execute on function public.eva_product_sale_provision_bind_user(uuid, uuid) to service_role;

-- A loja nasce aqui. O request_id da venda torna a repetição segura.
-- SECURITY DEFINER (justificativa): chama pedidos.mobipedidos_apply_eva_provision e grava tabelas privadas; EXECUTE só service_role e checa auth.role().
create function public.eva_product_sale_provision_apply(p_sale_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v private.eva_product_sales; s private.eva_product_subscriptions; v_receipt jsonb; v_restaurant uuid; v_sync text;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'product_sale_access_denied' using errcode = '42501'; end if;
  select * into v from private.eva_product_sales where id = p_sale_id for update;
  if v.id is null or v.status <> 'PAID' or v.admin_user_id is null then
    raise exception 'product_sale_invalid_input' using errcode = '22023'; end if;
  select * into strict s from private.eva_product_subscriptions where id = v.subscription_id for update;
  v_receipt := pedidos.mobipedidos_apply_eva_provision(jsonb_strip_nulls(jsonb_build_object(
    'request_id', v.provision_request_id,
    'idempotency_key', 'eva-product-sale:' || v.id,
    'customer_id', v.id,
    'customer_unit_id', v.customer_unit_id,
    'subscription_id', s.id,
    'offer_code', 'MOBIPEDIDOS_LIVRE_2026',
    'action', 'provision',
    'display_name', v.store_name,
    'legal_name', left(s.customer_legal_name, 200),
    'cnpj', case when length(s.customer_document) = 14 then s.customer_document end,
    'admin', jsonb_build_object('eva_user_id', v.admin_user_id, 'name', left(s.customer_legal_name, 120), 'email', v.customer_email))));
  v_restaurant := (v_receipt ->> 'restaurant_id')::uuid;
  update private.eva_product_subscriptions set restaurant_id = v_restaurant, version = version + 1, updated_at = now() where id = s.id;
  v_sync := private.eva_product_subscription_sync(s.id);
  update private.eva_product_sales set status = 'PROVISIONED', restaurant_id = v_restaurant, provision_error_code = null, updated_at = now()
  where id = v.id;
  update public.eva_data_quality_issues set status = 'RESOLVED', resolved_at = now()
  where empresa_id = v.empresa_id and entity_type = 'product.sale' and entity_id = v.id
    and issue_code = 'cobranca_travada' and status = 'OPEN';
  perform private.eva_product_subscription_record(s.id, 'sale-provisioned',
    jsonb_build_object('saleId', v.id, 'restaurantId', v_restaurant, 'sync', v_sync), null);
  return jsonb_build_object('saleKey', v.id, 'restaurantId', v_restaurant, 'status', 'PROVISIONED');
end; $$;
revoke all on function public.eva_product_sale_provision_apply(uuid) from public, anon, authenticated, service_role;
grant execute on function public.eva_product_sale_provision_apply(uuid) to service_role;

-- O cliente pagou e a loja não nasceu: uma pessoa precisa saber. e-mail já usado não se resolve repetindo.
-- SECURITY DEFINER (justificativa): grava tabela privada e abre o alerta; EXECUTE só service_role e checa auth.role().
create function public.eva_product_sale_provision_fail(p_sale_id uuid, p_code text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v private.eva_product_sales;
begin
  if auth.role() is distinct from 'service_role' or coalesce(p_code, '') !~ '^[a-z0-9_]{1,60}$' then
    raise exception 'product_sale_access_denied' using errcode = '42501'; end if;
  update private.eva_product_sales
  set provision_attempts = provision_attempts + 1, provision_error_code = p_code,
      status = case when p_code = 'email_in_use' or provision_attempts + 1 >= 10 then 'FAILED' else status end,
      updated_at = now()
  where id = p_sale_id and status = 'PAID' returning * into v;
  if v.id is null then raise exception 'product_sale_invalid_input' using errcode = '22023'; end if;
  if v.status = 'FAILED' or v.provision_attempts >= 3 then
    perform private.eva_cobranca_travada(v.empresa_id, v.product_id, 'product.sale', v.id, 'venda_produto_sem_loja',
      jsonb_build_object('code', p_code, 'attempts', v.provision_attempts));
  end if;
  return jsonb_build_object('saleKey', v.id, 'status', v.status, 'attempts', v.provision_attempts);
end; $$;
revoke all on function public.eva_product_sale_provision_fail(uuid, text) from public, anon, authenticated, service_role;
grant execute on function public.eva_product_sale_provision_fail(uuid, text) to service_role;

notify pgrst, 'reload schema';
commit;
