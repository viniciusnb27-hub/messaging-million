-- Gestão MobiPedidos na EVA, fase 1 (somente leitura). Contrato:
-- docs/mobipedidos-gestao/CONTRATO.md; forma no cliente tipado
-- src/lib/eva/mobipedidos-backoffice.ts.
--
-- * Quatro RPCs em public (overview, stores, store, health) que leem os schemas
--   pedidos/pedidos_private. Nenhuma muda dado.
-- * Sem PII de cliente final: nada de customers, customer_addresses,
--   customer_display_name, delivery_address, notes ou payload de evento. Só
--   agregados por loja.
-- * Pedidos de teste (orders.is_test) ficam fora de todas as contagens e do GMV.
-- * GMV é dinheiro do restaurante, não receita da Yatta.
-- * Lojas arquivadas (restaurants.status = 'archived') ficam fora da visão geral e
--   da lista; o detalhe ainda abre por id.
-- * Campo sem fonte vira null; nada é inventado.
--
-- padrao-eva: nome-livre as funções internas ficam em pedidos_private com o prefixo mobipedidos_ do schema do produto (mesma convenção das migrations *_eva_pedidos_*), e o gate tem o nome fixado no contrato.
--
-- Só aditiva: nenhuma tabela ou coluna nova; um índice parcial novo em
-- pedidos.orders (created_at) where not is_test, para os agregados globais do
-- mês/24h sem varrer pedidos de teste. Nada liga sozinho.
-- Não aplicar em produção sem o dono pedir. Rollback: forward-fix (drop das
-- funções desta migration).

begin;

create index if not exists orders_nontest_created_idx
  on pedidos.orders (created_at)
  where not is_test;

-- ---------------------------------------------------------------------------
-- Gate de acesso.
-- ---------------------------------------------------------------------------
-- Mecanismo: papel interno da EVA em public.user_roles, lido por
-- private.has_role (que resolve o perfil EVA e exige profiles.active). Vale
-- 'admin' ou 'c_level', os mesmos papéis das telas internas de equipe em
-- src/lib/eva/v11/modules.ts (Integrações, Controle financeiro etc.). É o
-- recorte mais restrito que cobre admin e o suporte interno: a EVA não tem papel
-- próprio de suporte, e o suporte interno opera com 'admin'. Vendedor,
-- supervisor, gerente, franquia, cliente e paciente ficam de fora.
create or replace function pedidos_private.mobipedidos_backoffice_can_read()
returns boolean
language sql
stable
set search_path = ''
as $$
  select auth.uid() is not null
    and (private.has_role(auth.uid(), 'admin'::public.app_role)
      or private.has_role(auth.uid(), 'c_level'::public.app_role));
$$;

revoke all on function pedidos_private.mobipedidos_backoffice_can_read()
  from public, anon, authenticated, service_role;

create or replace function pedidos_private.mobipedidos_backoffice_require()
returns void
language plpgsql
stable
set search_path = ''
as $$
begin
  if not coalesce(pedidos_private.mobipedidos_backoffice_can_read(), false) then
    raise exception 'MP-BACKOFFICE-403' using errcode = '42501';
  end if;
end;
$$;

revoke all on function pedidos_private.mobipedidos_backoffice_require()
  from public, anon, authenticated, service_role;

-- ---------------------------------------------------------------------------
-- Linha de loja (uma fonte para lista, visão geral e detalhe).
-- ---------------------------------------------------------------------------
-- plan_code: entitlement_cache.capabilities.plan_code (20261023152200).
-- orders_limit: entitlement_cache.limits.orders_per_month; sem chave = sem limite (null).
-- orders_month: pedidos não-teste desde o 1º dia do mês no fuso da loja
--   (mesma regra do gatilho de limite do plano).
-- menu_*: última versão publicada (menu_versions.status = 'published').
-- accepting_orders: loja ativa + store_settings.accepting_orders; sem settings = false.
-- provision_status: último comando da EVA em integration_inbox (source 'eva',
--   mobipedidos.provision.*): processed/duplicate -> applied, received -> pending,
--   dead_letter -> failed; sem comando = null.
-- eva_customer_id: eva_installations.eva_customer_id (o provisionamento grava o
--   customer_id da EVA ali); null se não for uuid. A tabela
--   mobipedidos_eva_subject_mappings guarda o usuário (subject), não o cliente.
--
-- Filtro e página são aplicados aqui, antes das subconsultas em orders:
-- p_search (padrão ilike já escapado), p_after_* (cursor por (name, id)),
-- p_filter e p_limit (null = sem limite). Só free_near/free_over dependem da
-- contagem do mês e por isso só limitam depois dos agregados (e só para lojas FREE).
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
        or (p_filter = 'idle_7d' and not exists (
          select 1 from pedidos.orders o
          where o.restaurant_id = r.id and not o.is_test and o.created_at >= now() - interval '7 days'))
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
  ) om on true
  left join lateral (
    select o.created_at
    from pedidos.orders o
    where o.restaurant_id = b.id and not o.is_test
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

-- ---------------------------------------------------------------------------
-- RPCs.
-- ---------------------------------------------------------------------------

-- SECURITY DEFINER (justificativa): os schemas pedidos/pedidos_private não dão
-- leitura entre lojas ao authenticated (RLS por membership da loja). A função
-- exige o gate pedidos_private.mobipedidos_backoffice_can_read (admin/c_level da
-- EVA) antes de qualquer leitura e devolve só agregados, sem PII de cliente final.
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
      'idle_7d', count(*) filter (where r.last_order_at is null or r.last_order_at < now() - interval '7 days')),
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
  where not o.is_test and o.created_at >= v_month;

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

-- SECURITY DEFINER (justificativa): mesma da visão geral; lista lojas de todos os
-- tenants só para quem passa no gate, com campos de loja (sem PII de cliente final).
-- Cursor estável: base64 de {"n": nome, "i": id}, ordem (name, id).
create or replace function public.eva_mobipedidos_backoffice_stores(
  p_search text default null,
  p_filter text default null,
  p_cursor text default null,
  p_limit integer default 50
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_limit integer := least(greatest(coalesce(p_limit, 50), 1), 200);
  v_search text := nullif(btrim(coalesce(p_search, '')), '');
  v_pattern text;
  v_cursor jsonb;
  v_after_name text;
  v_after_id uuid;
  v_items jsonb;
  v_count integer;
  v_last_name text;
  v_last_id uuid;
begin
  perform pedidos_private.mobipedidos_backoffice_require();

  if p_filter is not null and p_filter not in ('paused', 'idle_7d', 'no_menu', 'free_near', 'free_over') then
    raise exception 'MP-BACKOFFICE-400' using errcode = '22023';
  end if;

  if p_cursor is not null then
    begin
      v_cursor := convert_from(decode(p_cursor, 'base64'), 'UTF8')::jsonb;
      v_after_name := v_cursor ->> 'n';
      v_after_id := (v_cursor ->> 'i')::uuid;
    exception when others then
      raise exception 'MP-BACKOFFICE-400' using errcode = '22023';
    end;
    if v_after_name is null or v_after_id is null then
      raise exception 'MP-BACKOFFICE-400' using errcode = '22023';
    end if;
  end if;

  if v_search is not null then
    v_pattern := '%' || replace(replace(replace(v_search, '\', '\\'), '%', '\%'), '_', '\_') || '%';
  end if;

  with page as (
    select r.*
    from pedidos_private.mobipedidos_backoffice_store_rows(
      null, v_pattern, p_filter, v_after_name, v_after_id, v_limit + 1) r
    order by r.name, r.restaurant_id
  ), numbered as (
    select p.*, row_number() over (order by p.name, p.restaurant_id) as n
    from page p
  )
  select
    coalesce(jsonb_agg(x.item order by x.n) filter (where x.n <= v_limit), '[]'::jsonb),
    count(*)::integer,
    (array_agg(x.name order by x.n) filter (where x.n <= v_limit))[v_limit],
    (array_agg(x.restaurant_id order by x.n) filter (where x.n <= v_limit))[v_limit]
  into v_items, v_count, v_last_name, v_last_id
  from numbered x;

  return jsonb_build_object(
    'items', v_items,
    'next_cursor', case when v_count > v_limit then
      translate(encode(convert_to(jsonb_build_object('n', v_last_name, 'i', v_last_id)::text, 'UTF8'), 'base64'), E'\n', '')
    end
  );
end;
$$;

revoke all on function public.eva_mobipedidos_backoffice_stores(text, text, text, integer) from public, anon;
grant execute on function public.eva_mobipedidos_backoffice_stores(text, text, text, integer) to authenticated;

-- SECURITY DEFINER (justificativa): mesma da visão geral; detalhe de uma loja de
-- qualquer tenant só para quem passa no gate. Equipe só por contagem de papel,
-- zonas/horários são dados da loja, pedidos só agregados por dia.
-- billable_month: medição do mês (fuso da loja) em order_billable_events dos
-- pedidos não-teste: 'billable' = ainda faturável, 'reversed' = estornado.
-- team.staff = operator + kitchen + cashier + courier + viewer.
create or replace function public.eva_mobipedidos_backoffice_store(p_restaurant_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_row record;
  v_tz text;
  v_month timestamptz;
  v_today date;
  v_entitlement jsonb;
  v_provisioning jsonb;
  v_team jsonb;
  v_hours jsonb;
  v_zones jsonb;
  v_billable jsonb;
  v_by_day jsonb;
begin
  perform pedidos_private.mobipedidos_backoffice_require();

  select r.* into v_row
  from pedidos_private.mobipedidos_backoffice_store_rows(p_restaurant_id => p_restaurant_id) r
  where p_restaurant_id is not null;
  if not found then
    raise exception 'MP-BACKOFFICE-404' using errcode = 'P0002';
  end if;

  select r.timezone into v_tz from pedidos.restaurants r where r.id = p_restaurant_id;
  v_month := date_trunc('month', now() at time zone v_tz) at time zone v_tz;
  v_today := (now() at time zone v_tz)::date;

  select jsonb_build_object(
      'plan_code', case when upper(e.capabilities ->> 'plan_code') in ('FREE', 'COMPLETO', 'IA')
                        then upper(e.capabilities ->> 'plan_code') end,
      'active', e.status = 'active' and (e.valid_until is null or e.valid_until > now()),
      'limits', e.limits,
      'updated_at', e.updated_at)
  into v_entitlement
  from pedidos.entitlement_cache e
  where e.restaurant_id = p_restaurant_id and e.product_code = 'MOBIPEDIDOS';

  select coalesce(jsonb_agg(jsonb_build_object('at', x.received_at, 'status', x.status, 'detail', x.detail)
           order by x.received_at desc), '[]'::jsonb)
  into v_provisioning
  from (
    select ib.received_at,
      case ib.status
        when 'processed' then 'applied'
        when 'duplicate' then 'applied'
        when 'received' then 'pending'
        when 'dead_letter' then 'failed'
        else ib.status::text
      end as status,
      nullif(concat_ws(': ', substr(ib.event_type, length('mobipedidos.provision.') + 1),
        case when ib.last_error is not null then 'falha_processamento'
             else ib.receipt ->> 'status' end), '') as detail
    from pedidos_private.integration_inbox ib
    left join pedidos.eva_installations i on i.restaurant_id = p_restaurant_id
    where ib.source = 'eva'
      and ib.event_type like 'mobipedidos.provision.%'
      and (ib.receipt ->> 'restaurant_id' = p_restaurant_id::text
        or (i.eva_unit_id is not null and lower(ib.payload ->> 'customer_unit_id') = i.eva_unit_id))
    order by ib.received_at desc
    limit 20
  ) x;

  select jsonb_build_object(
      'merchant_owner', count(*) filter (where m.role = 'merchant_owner'),
      'merchant_admin', count(*) filter (where m.role = 'merchant_admin'),
      'manager', count(*) filter (where m.role = 'manager'),
      'staff', count(*) filter (where m.role in ('operator', 'kitchen', 'cashier', 'courier', 'viewer')))
  into v_team
  from pedidos.memberships m
  where m.restaurant_id = p_restaurant_id and m.status = 'active';

  select coalesce(jsonb_agg(jsonb_build_object(
      'weekday', h.day_of_week,
      'opens', to_char(h.opens_at, 'HH24:MI'),
      'closes', to_char(h.closes_at, 'HH24:MI')) order by h.day_of_week), '[]'::jsonb)
  into v_hours
  from pedidos.business_hours h
  where h.restaurant_id = p_restaurant_id and not h.is_closed;

  select coalesce(jsonb_agg(jsonb_build_object(
      'name', z.name,
      'fee_cents', z.fee_cents,
      'min_order_cents', z.min_order_cents,
      'eta_minutes', z.max_minutes) order by z.name, z.id), '[]'::jsonb)
  into v_zones
  from pedidos.delivery_zones z
  where z.restaurant_id = p_restaurant_id and z.is_active;

  select jsonb_build_object(
      'billable', count(*) filter (where b.state = 'billable'),
      'reversed', count(*) filter (where b.state = 'reversed'))
  into v_billable
  from pedidos_private.order_billable_events b
  join pedidos.orders o on o.id = b.order_id
  where o.restaurant_id = p_restaurant_id and not o.is_test and o.created_at >= v_month;

  select jsonb_agg(jsonb_build_object(
      'day', to_char(d.day, 'YYYY-MM-DD'),
      'orders', coalesce(a.orders, 0),
      'gmv_cents', coalesce(a.gmv_cents, 0)) order by d.day)
  into v_by_day
  from generate_series((v_today - 29)::timestamp, v_today::timestamp, interval '1 day') as d(day)
  left join (
    select (o.created_at at time zone v_tz)::date as day,
      count(*) as orders,
      coalesce(sum(o.total_cents) filter (where o.status <> 'cancelled'), 0)::bigint as gmv_cents
    from pedidos.orders o
    where o.restaurant_id = p_restaurant_id
      and not o.is_test
      and o.created_at >= (v_today - 29)::timestamp at time zone v_tz
    group by 1
  ) a on a.day = d.day::date;

  return jsonb_build_object(
    'store', v_row.item || jsonb_build_object('created_at', v_row.created_at),
    'entitlement', v_entitlement,
    'provisioning', v_provisioning,
    'team', v_team,
    'hours', v_hours,
    'zones', v_zones,
    'billable_month', v_billable,
    'orders_by_day', v_by_day
  );
end;
$$;

revoke all on function public.eva_mobipedidos_backoffice_store(uuid) from public, anon;
grant execute on function public.eva_mobipedidos_backoffice_store(uuid) to authenticated;

-- SECURITY DEFINER (justificativa): mesma da visão geral; lê filas internas de
-- pedidos_private (sem grant ao authenticated) e devolve só contagens e datas.
-- billable_queue: eventos de medição no outbox do MobiPedidos
-- (mobipedidos.order.billable*.v1): pending/processing/retry = pendente,
-- dead_letter = falha.
-- provisioning: comandos da EVA em integration_inbox dos últimos 7 dias:
-- received = pendente, dead_letter = falha. Na fila de cobrança, a falha
-- (dead_letter) também conta só os últimos 7 dias; a pendente não tem janela
-- (item parado é o alerta).
create or replace function public.eva_mobipedidos_backoffice_health()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_queue jsonb;
  v_provisioning jsonb;
  v_orders jsonb;
begin
  perform pedidos_private.mobipedidos_backoffice_require();

  select jsonb_build_object(
      'pending', count(*) filter (where e.status in ('pending', 'processing', 'retry')),
      'failed', count(*) filter (where e.status = 'dead_letter' and e.created_at >= now() - interval '7 days'),
      'oldest_pending_at', min(e.created_at) filter (where e.status in ('pending', 'processing', 'retry')))
  into v_queue
  from pedidos_private.outbox_events e
  where e.status in ('pending', 'processing', 'retry', 'dead_letter')
    and e.event_type in ('mobipedidos.order.billable.v1', 'mobipedidos.order.billable_reversed.v1');

  select jsonb_build_object(
      'failed_24h', count(*) filter (where ib.status = 'dead_letter' and ib.received_at >= now() - interval '24 hours'),
      'pending', count(*) filter (where ib.status = 'received'))
  into v_provisioning
  from pedidos_private.integration_inbox ib
  where ib.source = 'eva'
    and ib.event_type like 'mobipedidos.provision.%'
    and ib.received_at >= now() - interval '7 days'
    and ib.status in ('received', 'dead_letter');

  select jsonb_build_object(
      'created', count(*),
      'cancelled', count(*) filter (where o.status = 'cancelled'))
  into v_orders
  from pedidos.orders o
  where not o.is_test and o.created_at >= now() - interval '24 hours';

  return jsonb_build_object(
    'generated_at', now(),
    'billable_queue', v_queue,
    'provisioning', v_provisioning,
    'orders_24h', v_orders
  );
end;
$$;

revoke all on function public.eva_mobipedidos_backoffice_health() from public, anon;
grant execute on function public.eva_mobipedidos_backoffice_health() to authenticated;

commit;
