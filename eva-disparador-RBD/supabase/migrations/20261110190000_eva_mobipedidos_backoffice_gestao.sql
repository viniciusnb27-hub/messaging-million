-- MobiPedidos: gestão da Diretoria (E3). Só leitura. Flags seguem como estão.
--
-- 1. Corrige dois defeitos da visão geral e da lista de lojas: loja com menos de 7 dias não conta como
--    parada, e o plano só aparece com o entitlement ativo (loja suspensa deixa de aparecer como COMPLETO).
-- 2. Novas RPCs de leitura, mesmo gate de 20261106154000 (admin ou c_level), sem PII de cliente final,
--    sem segredo, sem payload e sem erro cru:
--    eva_mobipedidos_backoffice_onboarding, _pendencies, _health_stores, _store_channels.
--
-- Rollback: recriar mobipedidos_backoffice_store_rows e eva_mobipedidos_backoffice_overview de
-- 20261110170500 e dropar as quatro funções novas.
-- padrao-eva: nome-livre mobipedidos_backoffice_store_rows é a função de 20261110170500, com o mesmo nome.
-- SECURITY DEFINER (justificativa): as mesmas de 20261106154000. Cada função lê dados de todas as lojas
-- só depois de mobipedidos_backoffice_require (admin ou c_level) e devolve agregados sem PII.
-- Não aplicar em produção sem o dono.

begin;

create or replace function pedidos_private.mobipedidos_backoffice_store_rows(
  p_restaurant_id uuid default null,
  p_search text default null,
  p_filter text default null,
  p_after_name text default null,
  p_after_id uuid default null,
  p_limit integer default null
)
returns table (
  restaurant_id uuid,
  name text,
  slug text,
  created_at timestamptz,
  plan_code text,
  orders_month bigint,
  orders_limit integer,
  menu_version integer,
  accepting_orders boolean,
  last_order_at timestamptz,
  item jsonb
)
language sql
stable
set search_path = ''
as $$
  with base as (
    select
      r.id,
      r.name,
      r.slug,
      r.created_at,
      case when upper(e.capabilities ->> 'plan_code') in ('FREE', 'COMPLETO', 'IA')
            and e.status = 'active' and (e.valid_until is null or e.valid_until > now())
           then upper(e.capabilities ->> 'plan_code') end as plan_code,
      case when (e.limits ->> 'orders_per_month') ~ '^[0-9]{1,9}$'
           then (e.limits ->> 'orders_per_month')::integer end as orders_limit,
      (r.status = 'active' and r.is_active and coalesce(s.accepting_orders, false)) as accepting_orders,
      case when i.eva_customer_id ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
           then i.eva_customer_id::uuid end as eva_customer_id,
      i.eva_unit_id,
      date_trunc('month', now() at time zone r.timezone) at time zone r.timezone as month_start
    from pedidos.restaurants r
    left join pedidos.entitlement_cache e
      on e.restaurant_id = r.id and e.product_code = 'MOBIPEDIDOS'
    left join pedidos.store_settings s on s.restaurant_id = r.id
    left join pedidos.eva_installations i on i.restaurant_id = r.id
    where ((p_restaurant_id is null and r.status <> 'archived')
        or r.id = p_restaurant_id)
      and (p_search is null or r.name ilike p_search or r.slug ilike p_search)
      and (p_after_id is null or (r.name, r.id) > (p_after_name, p_after_id))
      and (p_filter is null
        or (p_filter = 'paused'
          and not (r.status = 'active' and r.is_active and coalesce(s.accepting_orders, false)))
        or (p_filter = 'idle_7d' and r.created_at < now() - interval '7 days' and not exists (
          select 1 from pedidos.orders o
          where o.restaurant_id = r.id and not o.is_test and o.created_at >= now() - interval '7 days'
            and o.status <> 'awaiting_payment'
            and not (o.status = 'cancelled' and o.payment_status = 'failed')))
        or (p_filter = 'no_menu' and not exists (
          select 1 from pedidos.menu_versions v
          where v.restaurant_id = r.id and v.status = 'published'))
        or (p_filter in ('free_near', 'free_over')
          and upper(e.capabilities ->> 'plan_code') = 'FREE'
          and (e.limits ->> 'orders_per_month') ~ '^[0-9]{1,9}$'))
    order by r.name, r.id
    limit case when p_filter in ('free_near', 'free_over') then null else p_limit end
  )
  select
    b.id,
    b.name,
    b.slug,
    b.created_at,
    b.plan_code,
    om.orders_month,
    b.orders_limit,
    mv.version,
    b.accepting_orders,
    lo.created_at,
    jsonb_build_object(
      'restaurant_id', b.id,
      'name', b.name,
      'slug', b.slug,
      'plan_code', b.plan_code,
      'orders_month', om.orders_month,
      'orders_limit', b.orders_limit,
      'menu_version', mv.version,
      'menu_published_at', mv.published_at,
      'accepting_orders', b.accepting_orders,
      'last_order_at', lo.created_at,
      'provision_status', pv.status,
      'eva_customer_id', b.eva_customer_id
    )
  from base b
  left join lateral (
    select count(*)::bigint as orders_month
    from pedidos.orders o
    where o.restaurant_id = b.id and not o.is_test and o.created_at >= b.month_start
      and o.status <> 'awaiting_payment'
      and not (o.status = 'cancelled' and o.payment_status = 'failed')
  ) om on true
  left join lateral (
    select o.created_at
    from pedidos.orders o
    where o.restaurant_id = b.id and not o.is_test
      and o.status <> 'awaiting_payment'
      and not (o.status = 'cancelled' and o.payment_status = 'failed')
    order by o.created_at desc
    limit 1
  ) lo on true
  left join lateral (
    select v.version, v.published_at
    from pedidos.menu_versions v
    where v.restaurant_id = b.id and v.status = 'published'
    order by v.published_at desc, v.version desc
    limit 1
  ) mv on true
  left join lateral (
    select case ib.status
             when 'processed' then 'applied'
             when 'duplicate' then 'applied'
             when 'received' then 'pending'
             when 'dead_letter' then 'failed'
           end as status
    from pedidos_private.integration_inbox ib
    where ib.source = 'eva'
      and ib.event_type like 'mobipedidos.provision.%'
      and (ib.receipt ->> 'restaurant_id' = b.id::text
        or (b.eva_unit_id is not null and lower(ib.payload ->> 'customer_unit_id') = b.eva_unit_id))
    order by ib.received_at desc
    limit 1
  ) pv on true
  where p_filter is null
     or p_filter not in ('free_near', 'free_over')
     or (p_filter = 'free_near' and b.orders_limit > 0
       and om.orders_month < b.orders_limit and om.orders_month * 100 >= b.orders_limit * 80)
     or (p_filter = 'free_over' and om.orders_month >= b.orders_limit)
  order by b.name, b.id
  limit p_limit;
$$;

revoke all on function pedidos_private.mobipedidos_backoffice_store_rows(uuid, text, text, text, uuid, integer)
  from public, anon, authenticated, service_role;

create or replace function public.eva_mobipedidos_backoffice_overview()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_tz constant text := 'America/Sao_Paulo';
  v_today timestamptz := date_trunc('day', now() at time zone v_tz) at time zone v_tz;
  v_month timestamptz := date_trunc('month', now() at time zone v_tz) at time zone v_tz;
  v_stores jsonb;
  v_plans jsonb;
  v_free jsonb;
  v_orders jsonb;
  v_gmv bigint;
begin
  perform pedidos_private.mobipedidos_backoffice_require();

  with r as (
    select * from pedidos_private.mobipedidos_backoffice_store_rows()
  ), plans as (
    select r.plan_code, count(*) as stores
    from r
    group by r.plan_code
  )
  select jsonb_build_object(
      'total', count(*),
      'menu_published', count(*) filter (where r.menu_version is not null),
      'accepting_orders', count(*) filter (where r.accepting_orders),
      'paused', count(*) filter (where not r.accepting_orders),
      'idle_7d', count(*) filter (where r.created_at < now() - interval '7 days'
        and (r.last_order_at is null or r.last_order_at < now() - interval '7 days'))),
    jsonb_build_object(
      'near', count(*) filter (where r.plan_code = 'FREE' and r.orders_limit > 0
        and r.orders_month < r.orders_limit and r.orders_month * 100 >= r.orders_limit * 80),
      'over', count(*) filter (where r.plan_code = 'FREE' and r.orders_limit is not null
        and r.orders_month >= r.orders_limit),
      'threshold_pct', 80),
    (select coalesce(jsonb_agg(jsonb_build_object('plan_code', p.plan_code, 'stores', p.stores)
       order by p.plan_code nulls last), '[]'::jsonb) from plans p)
  into v_stores, v_free, v_plans
  from r;

  select jsonb_build_object(
      'today', count(*) filter (where o.created_at >= v_today),
      'month', count(*)),
    coalesce(sum(o.total_cents) filter (where o.status <> 'cancelled'), 0)::bigint
  into v_orders, v_gmv
  from pedidos.orders o
  join pedidos.restaurants r on r.id = o.restaurant_id and r.status <> 'archived'
  where not o.is_test and o.created_at >= v_month
    and o.status <> 'awaiting_payment'
    and not (o.status = 'cancelled' and o.payment_status = 'failed');

  return jsonb_build_object(
    'generated_at', now(),
    'stores', v_stores,
    'orders', v_orders,
    'gmv_month_cents', v_gmv,
    'plans', v_plans,
    'free_limit', v_free
  );
end;
$$;

revoke all on function public.eva_mobipedidos_backoffice_overview() from public, anon;
grant execute on function public.eva_mobipedidos_backoffice_overview() to authenticated;

-- ---------------------------------------------------------------------------
-- Implantação: sete etapas por loja. "Primeiro login" não entra: não há fonte (sem dado).
-- ---------------------------------------------------------------------------
create or replace function public.eva_mobipedidos_backoffice_onboarding(p_limit integer default 100)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_limit integer := least(greatest(coalesce(p_limit, 100), 1), 200);
  v_summary jsonb;
  v_items jsonb;
begin
  perform pedidos_private.mobipedidos_backoffice_require();

  with t as (
    select
      r.restaurant_id, r.name, r.slug, r.created_at,
      exists (select 1 from pedidos.eva_installations i
              where i.restaurant_id = r.restaurant_id and i.status = 'active') as provisioned,
      (r.menu_version is not null) as menu_published,
      exists (select 1 from pedidos.business_hours h
              where h.restaurant_id = r.restaurant_id and not h.is_closed) as hours,
      exists (select 1 from pedidos.delivery_zones z
              where z.restaurant_id = r.restaurant_id and z.is_active) as zone,
      coalesce(r.accepting_orders, false) as accepting,
      (r.last_order_at is not null) as first_order,
      exists (select 1 from pedidos.orders o
              where o.restaurant_id = r.restaurant_id and not o.is_test
                and o.payment_status = 'paid') as first_paid_order
    from pedidos_private.mobipedidos_backoffice_store_rows() r
  ), d as (
    select t.*,
      (t.provisioned::integer + t.menu_published::integer + t.hours::integer + t.zone::integer
        + t.accepting::integer + t.first_order::integer + t.first_paid_order::integer) as done
    from t
  ), top as (
    select * from d order by d.done, d.name, d.restaurant_id limit v_limit
  )
  select
    (select jsonb_build_object(
        'stores', count(*),
        'provisioned', count(*) filter (where d.provisioned),
        'menu_published', count(*) filter (where d.menu_published),
        'hours', count(*) filter (where d.hours),
        'zone', count(*) filter (where d.zone),
        'accepting', count(*) filter (where d.accepting),
        'first_order', count(*) filter (where d.first_order),
        'first_paid_order', count(*) filter (where d.first_paid_order),
        'ready', count(*) filter (where d.provisioned and d.menu_published and d.hours and d.zone and d.accepting))
     from d),
    (select coalesce(jsonb_agg(jsonb_build_object(
        'restaurant_id', x.restaurant_id,
        'name', x.name,
        'slug', x.slug,
        'created_at', x.created_at,
        'steps', jsonb_build_object(
          'provisioned', x.provisioned, 'menu_published', x.menu_published, 'hours', x.hours,
          'zone', x.zone, 'accepting', x.accepting, 'first_order', x.first_order,
          'first_paid_order', x.first_paid_order),
        'done', x.done,
        'total', 7,
        'ready', (x.provisioned and x.menu_published and x.hours and x.zone and x.accepting),
        'next_step', case
          when not x.provisioned then 'provisioned'
          when not x.menu_published then 'menu_published'
          when not x.hours then 'hours'
          when not x.zone then 'zone'
          when not x.accepting then 'accepting'
          when not x.first_order then 'first_order'
          when not x.first_paid_order then 'first_paid_order'
        end) order by x.done, x.name, x.restaurant_id), '[]'::jsonb)
     from top x)
  into v_summary, v_items;

  return jsonb_build_object('generated_at', now(), 'total_steps', 7, 'summary', v_summary, 'items', v_items);
end;
$$;

revoke all on function public.eva_mobipedidos_backoffice_onboarding(integer) from public, anon;
grant execute on function public.eva_mobipedidos_backoffice_onboarding(integer) to authenticated;

-- ---------------------------------------------------------------------------
-- Pendências da Yatta. Só códigos, contagens e datas: nunca texto de erro, payload ou PII.
-- Ordem: severidade, depois mais antiga.
-- ---------------------------------------------------------------------------
create or replace function public.eva_mobipedidos_backoffice_pendencies()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_items jsonb;
  v_counts jsonb;
begin
  perform pedidos_private.mobipedidos_backoffice_require();

  with st as (
    select r.restaurant_id, r.name, r.created_at, r.plan_code, r.orders_limit, r.orders_month,
           r.menu_version, r.item ->> 'provision_status' as provision_status
    from pedidos_private.mobipedidos_backoffice_store_rows() r
  ), pend as (
    select 'provisioning_failed' as kind, 'critical' as severity, s.restaurant_id, s.name,
      1::bigint as qty,
      (select max(ib.received_at) from pedidos_private.integration_inbox ib
        where ib.source = 'eva' and ib.event_type like 'mobipedidos.provision.%' and ib.status = 'dead_letter'
          and ib.receipt ->> 'restaurant_id' = s.restaurant_id::text) as since
    from st s where s.provision_status = 'failed'
    union all
    select 'provisioning_pending', 'warning', s.restaurant_id, s.name, 1::bigint,
      (select max(ib.received_at) from pedidos_private.integration_inbox ib
        where ib.source = 'eva' and ib.event_type like 'mobipedidos.provision.%' and ib.status = 'received'
          and ib.receipt ->> 'restaurant_id' = s.restaurant_id::text)
    from st s where s.provision_status = 'pending'
    union all
    select 'billable_failed', 'critical', e.restaurant_id, s.name, count(*), min(e.created_at)
    from pedidos_private.outbox_events e join st s on s.restaurant_id = e.restaurant_id
    where e.status = 'dead_letter' and e.created_at >= now() - interval '7 days'
      and e.event_type in ('mobipedidos.order.billable.v1', 'mobipedidos.order.billable_reversed.v1')
    group by e.restaurant_id, s.name
    union all
    select 'payment_review', 'critical', c.restaurant_id, s.name, count(*), min(c.updated_at)
    from pedidos_private.payment_charges c join st s on s.restaurant_id = c.restaurant_id
    where c.status = 'review'
    group by c.restaurant_id, s.name
    union all
    select 'payment_dispute', 'critical', c.restaurant_id, s.name, count(*), min(c.updated_at)
    from pedidos_private.payment_charges c join st s on s.restaurant_id = c.restaurant_id
    where c.dispute_status = 'open'
    group by c.restaurant_id, s.name
    union all
    select 'refund_failed', 'critical', f.restaurant_id, s.name, count(*), min(f.created_at)
    from pedidos_private.payment_refunds f join st s on s.restaurant_id = f.restaurant_id
    where f.status in ('failed', 'dead')
    group by f.restaurant_id, s.name
    union all
    select 'delivery_needs_merchant', 'warning', d.restaurant_id, s.name, count(*), min(d.updated_at)
    from pedidos.delivery_dispatches d join st s on s.restaurant_id = d.restaurant_id
    where d.needs_merchant_action
      and d.state in ('requested', 'sending', 'pending', 'accepted', 'in_progress', 'cancel_requested')
    group by d.restaurant_id, s.name
    union all
    select 'delivery_request_failed', 'warning', d.restaurant_id, s.name, count(*), min(d.updated_at)
    from pedidos.delivery_dispatches d join st s on s.restaurant_id = d.restaurant_id
    where d.state = 'request_failed' and d.updated_at >= now() - interval '7 days'
    group by d.restaurant_id, s.name
    union all
    select 'free_over', 'warning', s.restaurant_id, s.name, s.orders_month, null::timestamptz
    from st s where s.plan_code = 'FREE' and s.orders_limit is not null and s.orders_month >= s.orders_limit
    union all
    select 'free_near', 'info', s.restaurant_id, s.name, s.orders_month, null::timestamptz
    from st s where s.plan_code = 'FREE' and s.orders_limit > 0 and s.orders_month < s.orders_limit
      and s.orders_month * 100 >= s.orders_limit * 80
    union all
    select 'no_menu', 'warning', s.restaurant_id, s.name, 1::bigint, s.created_at
    from st s where s.menu_version is null and s.created_at < now() - interval '3 days'
  ), ranked as (
    select p.*, case p.severity when 'critical' then 0 when 'warning' then 1 else 2 end as rank
    from pend p
  ), top as (
    select * from ranked order by rank, since nulls last, name, kind limit 300
  )
  select
    coalesce(jsonb_agg(jsonb_build_object(
      'kind', k.kind, 'severity', k.severity, 'restaurant_id', k.restaurant_id,
      'name', k.name, 'count', k.qty, 'since', k.since)
      order by k.rank, k.since nulls last, k.name, k.kind), '[]'::jsonb),
    jsonb_build_object(
      'critical', count(*) filter (where k.severity = 'critical'),
      'warning', count(*) filter (where k.severity = 'warning'),
      'info', count(*) filter (where k.severity = 'info'))
  into v_items, v_counts
  from top k;

  return jsonb_build_object('generated_at', now(), 'counts', v_counts, 'items', v_items);
end;
$$;

revoke all on function public.eva_mobipedidos_backoffice_pendencies() from public, anon;
grant execute on function public.eva_mobipedidos_backoffice_pendencies() to authenticated;

-- ---------------------------------------------------------------------------
-- Saúde por loja: semáforo e motivos em código. "no_data" quando não há o que avaliar.
-- ---------------------------------------------------------------------------
create or replace function public.eva_mobipedidos_backoffice_health_stores()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_items jsonb;
begin
  perform pedidos_private.mobipedidos_backoffice_require();

  with w as (
    select r.restaurant_id, r.name, r.created_at, r.accepting_orders, r.last_order_at,
      r.item ->> 'provision_status' as provision_status,
      (select count(*) from pedidos.orders o
        where o.restaurant_id = r.restaurant_id and not o.is_test
          and o.created_at >= now() - interval '7 days' and o.status <> 'awaiting_payment'
          and not (o.status = 'cancelled' and o.payment_status = 'failed')) as orders_7d,
      (select count(*) from pedidos.orders o
        where o.restaurant_id = r.restaurant_id and not o.is_test and o.status = 'cancelled'
          and o.created_at >= now() - interval '7 days'
          and o.payment_status <> 'failed') as cancelled_7d,
      (select count(*) from pedidos_private.outbox_events e
        where e.restaurant_id = r.restaurant_id and e.status = 'dead_letter'
          and e.created_at >= now() - interval '7 days'
          and e.event_type in ('mobipedidos.order.billable.v1', 'mobipedidos.order.billable_reversed.v1')) as billable_failed,
      (select count(*) from pedidos_private.outbox_events e
        where e.restaurant_id = r.restaurant_id and e.status in ('pending', 'processing', 'retry')
          and e.created_at < now() - interval '1 hour'
          and e.event_type in ('mobipedidos.order.billable.v1', 'mobipedidos.order.billable_reversed.v1')) as billable_pending,
      (select count(*) from pedidos_private.payment_charges c
        where c.restaurant_id = r.restaurant_id and c.status = 'review') as payment_review,
      (select count(*) from pedidos.delivery_dispatches d
        where d.restaurant_id = r.restaurant_id and d.state = 'request_failed'
          and d.updated_at >= now() - interval '7 days') as delivery_failed
    from pedidos_private.mobipedidos_backoffice_store_rows() r
  ), z as (
    select w.*,
      array_remove(array[
        case when w.provision_status = 'failed' then 'provisioning_failed' end,
        case when w.provision_status = 'pending' then 'provisioning_pending' end,
        case when w.billable_failed > 0 then 'billable_failed' end,
        case when w.billable_pending > 0 then 'billable_pending' end,
        case when w.payment_review > 0 then 'payment_review' end,
        case when w.delivery_failed > 0 then 'delivery_failed' end,
        case when w.orders_7d >= 10 and w.cancelled_7d * 100 >= w.orders_7d * 20 then 'cancel_rate' end,
        case when w.accepting_orders and w.orders_7d = 0 and w.last_order_at is not null
               and w.created_at < now() - interval '7 days' then 'idle_7d' end
      ], null) as reasons
    from w
  ), y as (
    select z.*,
      case
        when 'provisioning_failed' = any (z.reasons) or 'billable_failed' = any (z.reasons)
          or 'payment_review' = any (z.reasons) then 'critical'
        when cardinality(z.reasons) > 0 then 'attention'
        when z.orders_7d = 0 and z.last_order_at is null then 'no_data'
        else 'ok'
      end as level
    from z
  )
  select coalesce(jsonb_agg(jsonb_build_object(
      'restaurant_id', y.restaurant_id,
      'name', y.name,
      'level', y.level,
      'reasons', to_jsonb(y.reasons),
      'last_order_at', y.last_order_at,
      'orders_7d', y.orders_7d,
      'cancelled_7d', y.cancelled_7d,
      'billable_failed', y.billable_failed,
      'billable_pending', y.billable_pending,
      'payment_review', y.payment_review,
      'delivery_failed_7d', y.delivery_failed)
    order by case y.level when 'critical' then 0 when 'attention' then 1 when 'ok' then 2 else 3 end,
      y.name, y.restaurant_id), '[]'::jsonb)
  into v_items
  from y;

  return jsonb_build_object('generated_at', now(), 'items', v_items);
end;
$$;

revoke all on function public.eva_mobipedidos_backoffice_health_stores() from public, anon;
grant execute on function public.eva_mobipedidos_backoffice_health_stores() to authenticated;

-- ---------------------------------------------------------------------------
-- Gateway de pagamento e Freemobi de uma loja. Nunca devolve chave, token, documento, conta do
-- gateway, endereço de coleta nem credencial: só estados, contagens e "tem/não tem".
-- ---------------------------------------------------------------------------
create or replace function public.eva_mobipedidos_backoffice_store_channels(p_restaurant_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_settings pedidos_private.store_payment_settings%rowtype;
  v_account pedidos_private.store_payment_accounts%rowtype;
  v_profile pedidos.delivery_profiles%rowtype;
  v_charges jsonb;
  v_dispatches jsonb;
  v_last_at timestamptz;
  v_last_error text;
begin
  perform pedidos_private.mobipedidos_backoffice_require();

  if not exists (select 1 from pedidos.restaurants r where r.id = p_restaurant_id) then
    raise exception 'MP-BACKOFFICE-404' using errcode = 'P0002';
  end if;

  select s.* into v_settings from pedidos_private.store_payment_settings s where s.restaurant_id = p_restaurant_id;
  select a.* into v_account from pedidos_private.store_payment_accounts a
  where a.restaurant_id = p_restaurant_id and a.gateway = v_settings.gateway
    and a.environment = v_settings.environment;

  select coalesce(jsonb_object_agg(c.status, c.qty), '{}'::jsonb) into v_charges
  from (select pc.status, count(*) as qty from pedidos_private.payment_charges pc
        where pc.restaurant_id = p_restaurant_id and pc.created_at >= now() - interval '30 days'
        group by pc.status) c;

  select p.* into v_profile from pedidos.delivery_profiles p where p.restaurant_id = p_restaurant_id;

  select coalesce(jsonb_object_agg(d.state, d.qty), '{}'::jsonb) into v_dispatches
  from (select dd.state, count(*) as qty from pedidos.delivery_dispatches dd
        where dd.restaurant_id = p_restaurant_id and dd.created_at >= now() - interval '30 days'
        group by dd.state) d;

  select max(dd.created_at) into v_last_at
  from pedidos.delivery_dispatches dd where dd.restaurant_id = p_restaurant_id;
  select x.error_code into v_last_error
  from pedidos.delivery_dispatches x
  where x.restaurant_id = p_restaurant_id and x.error_code is not null
  order by x.updated_at desc
  limit 1;

  return jsonb_build_object(
    'generated_at', now(),
    'payment', jsonb_build_object(
      'flag_enabled', coalesce(private.eva_patient_plan_flag(null::uuid, 'eva.mobipedidos_consumer_pix'), false),
      'ready', pedidos_private.mobipedidos_online_pix_ready(p_restaurant_id),
      'configured', v_settings.restaurant_id is not null,
      'gateway', v_settings.gateway,
      'environment', v_settings.environment,
      'pix_enabled', coalesce(v_settings.pix_enabled, false),
      'account_status', v_account.status,
      'api_key_set', v_account.api_key_set_at is not null,
      'webhook_token_set', v_account.webhook_token_sha256 is not null,
      'charges_30d', v_charges,
      'refunds_failed', (select count(*) from pedidos_private.payment_refunds f
                          where f.restaurant_id = p_restaurant_id and f.status in ('failed', 'dead'))
    ),
    'freemobi', jsonb_build_object(
      'flag_enabled', coalesce((select f.enabled from pedidos_private.runtime_flags f
                                 where f.key = 'od_logistics_enabled'), false),
      'configured', v_profile.restaurant_id is not null,
      'enabled', coalesce(v_profile.enabled, false),
      'dispatch_mode', v_profile.dispatch_mode,
      'fallback_mode', v_profile.fallback_mode,
      'pickup_address_set', coalesce(v_profile.pickup_address <> '{}'::jsonb, false),
      'credentials_set', pedidos_private.channel_secret_has(p_restaurant_id, 'freemobi', 'client_id')
        and pedidos_private.channel_secret_has(p_restaurant_id, 'freemobi', 'client_secret'),
      'quotes_30d', (select count(*) from pedidos.delivery_quotes q
                      where q.restaurant_id = p_restaurant_id and q.created_at >= now() - interval '30 days'),
      'dispatches_30d', v_dispatches,
      'needs_merchant_action', (select count(*) from pedidos.delivery_dispatches d
                                 where d.restaurant_id = p_restaurant_id and d.needs_merchant_action
                                   and d.state in ('requested', 'sending', 'pending', 'accepted',
                                                   'in_progress', 'cancel_requested')),
      'last_dispatch_at', v_last_at,
      'last_error_code', v_last_error
    )
  );
end;
$$;

revoke all on function public.eva_mobipedidos_backoffice_store_channels(uuid) from public, anon;
grant execute on function public.eva_mobipedidos_backoffice_store_channels(uuid) to authenticated;

commit;
