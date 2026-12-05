-- MobiPedidos E4: operação segura. Tudo nasce desligado.
--
-- 1. pedidos_private.client_error_log + pedidos.mobipedidos_log_client_error: erro do SPA, sem PII.
--    Só a edge pedidos-client-error (service_role) grava, atrás da flag EVA_PEDIDOS_CLIENT_ERROR_ENABLED.
-- 2. pedidos_private.rate_limit_buckets + pedidos.mobipedidos_rate_limit_hit: rate limit compartilhado
--    entre instâncias da edge. A edge só usa com PEDIDOS_RATE_LIMIT_SHARED=true; falha aberta para o
--    limite em memória se a RPC cair.
-- 3. Retenção e exclusão de PII do consumidor:
--    * runtime_flags 'pii_retention' (enabled=false, value.days=null): o prazo é decisão do dono.
--      pedidos.mobipedidos_pii_retention_run (service_role) só age com a flag ligada e prazo válido
--      (30 a 3650 dias) e só em pedido encerrado.
--    * pedidos.mobipedidos_erase_customer_data (dono e admin): anonimiza o cliente de um pedido
--      sob solicitação; recusa se houver pedido em andamento. Grava auditoria sem PII.
--    Anonimizar mantém valores, itens, status, histórico, ledger e eventos cobráveis: nada
--    append-only é editado. Troca nome por 'Cliente removido', endereço por {"anonymized":true},
--    zera observações, telefone (últimos 4), endereços salvos e contato de canal.
--
-- Rollback: forward-fix. drop function pedidos.mobipedidos_log_client_error(text, text, text, text, text),
-- pedidos.mobipedidos_rate_limit_hit(text, integer, integer), pedidos.mobipedidos_erase_customer_data(uuid, uuid),
-- pedidos.mobipedidos_pii_retention_run(integer), pedidos_private.mobipedidos_anonymize_customer(uuid, uuid, uuid, text);
-- drop table pedidos_private.client_error_log, pedidos_private.rate_limit_buckets;
-- delete from pedidos_private.runtime_flags where key = 'pii_retention'.
-- padrao-eva: nome-livre as funções do schema pedidos seguem o prefixo mobipedidos_ do produto.
-- SECURITY DEFINER (justificativa): grava e lê tabelas de pedidos_private, que nenhum papel de API alcança; search_path vazio, nomes qualificados e papel checado na entrada.
-- Não aplicar em produção sem o dono.
begin;

-- ---------------------------------------------------------------------------
-- 1. Erro do SPA
-- ---------------------------------------------------------------------------
create table pedidos_private.client_error_log (
  id bigint generated always as identity primary key,
  fingerprint text not null check (length(fingerprint) between 8 and 64),
  message text not null check (length(message) between 1 and 300),
  stack text check (stack is null or length(stack) <= 1500),
  route text not null check (length(route) between 1 and 200),
  source text not null check (source in ('boundary', 'window', 'promise')),
  release text check (release is null or length(release) <= 80),
  created_at timestamptz not null default now()
);
create index client_error_log_created_idx on pedidos_private.client_error_log (created_at desc);
create index client_error_log_fingerprint_idx on pedidos_private.client_error_log (fingerprint, created_at desc);
alter table pedidos_private.client_error_log enable row level security;
alter table pedidos_private.client_error_log force row level security;
revoke all on pedidos_private.client_error_log from public, anon, authenticated, service_role;
create policy client_error_log_service_role_only on pedidos_private.client_error_log
  for all to service_role using (true) with check (true);

create or replace function pedidos.mobipedidos_log_client_error(
  p_message text,
  p_stack text,
  p_route text,
  p_source text,
  p_release text
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_message text := left(btrim(coalesce(p_message, '')), 300);
  v_route text := left(coalesce(nullif(btrim(p_route), ''), '/'), 200);
  v_fingerprint text;
begin
  if v_message = '' or p_source is null or p_source not in ('boundary', 'window', 'promise') then
    raise exception using errcode = 'P0001', message = 'MP-CLIENT-400-PAYLOAD';
  end if;
  v_fingerprint := left(md5(v_message || '|' || v_route), 32);
  -- Mesma falha repetida na mesma hora conta uma vez só: o log não vira vetor de enchente.
  if exists (
    select 1 from pedidos_private.client_error_log l
    where l.fingerprint = v_fingerprint and l.created_at > now() - interval '1 hour'
  ) then
    return jsonb_build_object('logged', false, 'deduplicated', true);
  end if;
  insert into pedidos_private.client_error_log (fingerprint, message, stack, route, source, release)
  values (v_fingerprint, v_message, left(p_stack, 1500), v_route, p_source, left(p_release, 80));
  -- Faxina oportunista: 30 dias bastam para investigar.
  if random() < 0.02 then
    delete from pedidos_private.client_error_log where created_at < now() - interval '30 days';
  end if;
  return jsonb_build_object('logged', true, 'deduplicated', false);
end;
$$;

revoke all on function pedidos.mobipedidos_log_client_error(text, text, text, text, text) from public, anon, authenticated, service_role;
grant execute on function pedidos.mobipedidos_log_client_error(text, text, text, text, text) to service_role;

-- ---------------------------------------------------------------------------
-- 2. Rate limit compartilhado (janela fixa)
-- ---------------------------------------------------------------------------
create table pedidos_private.rate_limit_buckets (
  bucket_key text not null check (length(bucket_key) between 1 and 200),
  window_start timestamptz not null,
  hits integer not null default 0 check (hits >= 0),
  primary key (bucket_key, window_start)
);
create index rate_limit_buckets_window_idx on pedidos_private.rate_limit_buckets (window_start);
alter table pedidos_private.rate_limit_buckets enable row level security;
alter table pedidos_private.rate_limit_buckets force row level security;
revoke all on pedidos_private.rate_limit_buckets from public, anon, authenticated, service_role;
create policy rate_limit_buckets_service_role_only on pedidos_private.rate_limit_buckets
  for all to service_role using (true) with check (true);

create or replace function pedidos.mobipedidos_rate_limit_hit(
  p_key text,
  p_limit integer,
  p_window_seconds integer
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_start timestamptz;
  v_hits integer;
  v_retry integer;
begin
  if p_key is null or length(p_key) not between 1 and 200
    or p_limit is null or p_limit not between 1 and 100000
    or p_window_seconds is null or p_window_seconds not between 1 and 3600 then
    raise exception using errcode = 'P0001', message = 'MP-RATE-400-PAYLOAD';
  end if;
  v_start := to_timestamp(floor(extract(epoch from now()) / p_window_seconds) * p_window_seconds);

  insert into pedidos_private.rate_limit_buckets as b (bucket_key, window_start, hits)
  values (p_key, v_start, 1)
  on conflict (bucket_key, window_start) do update set hits = b.hits + 1
  returning b.hits into v_hits;

  if random() < 0.01 then
    delete from pedidos_private.rate_limit_buckets where window_start < now() - interval '2 hours';
  end if;

  v_retry := greatest(1, ceil(extract(epoch from (v_start + make_interval(secs => p_window_seconds) - now())))::integer);
  return jsonb_build_object(
    'allowed', v_hits <= p_limit,
    'hits', v_hits,
    'retry_after_seconds', case when v_hits <= p_limit then 0 else v_retry end);
end;
$$;

revoke all on function pedidos.mobipedidos_rate_limit_hit(text, integer, integer) from public, anon, authenticated, service_role;
grant execute on function pedidos.mobipedidos_rate_limit_hit(text, integer, integer) to service_role;

-- ---------------------------------------------------------------------------
-- 3. Retenção e exclusão de PII do consumidor
-- ---------------------------------------------------------------------------
insert into pedidos_private.runtime_flags (key, enabled, value)
values ('pii_retention', false, '{"days": null}'::jsonb)
on conflict (key) do nothing;

create or replace function pedidos_private.mobipedidos_anonymize_customer(
  p_tenant_id uuid,
  p_restaurant_id uuid,
  p_customer_id uuid,
  p_reason text
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_orders integer := 0;
  v_addresses integer := 0;
  v_contacts integer := 0;
begin
  update pedidos.orders o
     set customer_display_name = 'Cliente removido',
         delivery_address = case when o.delivery_address is null then null else '{"anonymized":true}'::jsonb end,
         notes = null
   where o.customer_id = p_customer_id
     and o.restaurant_id = p_restaurant_id
     and o.tenant_id = p_tenant_id
     and (o.customer_display_name <> 'Cliente removido' or o.notes is not null);
  get diagnostics v_orders = row_count;

  delete from pedidos.customer_addresses a
   where a.customer_id = p_customer_id and a.restaurant_id = p_restaurant_id and a.tenant_id = p_tenant_id;
  get diagnostics v_addresses = row_count;

  update pedidos.customers c
     set display_name = 'Cliente removido', phone_last4 = null, user_id = null
   where c.id = p_customer_id and c.restaurant_id = p_restaurant_id and c.tenant_id = p_tenant_id;

  update pedidos_private.channel_order_contacts k
     set phone = null, localizer = null, localizer_expires_at = null
   where k.restaurant_id = p_restaurant_id
     and k.tenant_id = p_tenant_id
     and k.order_id in (select o.id from pedidos.orders o where o.customer_id = p_customer_id)
     and (k.phone is not null or k.localizer is not null);
  get diagnostics v_contacts = row_count;

  insert into pedidos_private.audit_log (tenant_id, restaurant_id, actor_user_id, action, entity_type, entity_id, after_data)
  values (p_tenant_id, p_restaurant_id, pedidos_private.current_user_id(), 'customer_pii_anonymized', 'customer',
          p_customer_id, jsonb_build_object('reason', p_reason, 'orders', v_orders, 'addresses', v_addresses, 'contacts', v_contacts));

  return jsonb_build_object('orders', v_orders, 'addresses', v_addresses, 'contacts', v_contacts);
end;
$$;

revoke all on function pedidos_private.mobipedidos_anonymize_customer(uuid, uuid, uuid, text) from public, anon, authenticated, service_role;

create or replace function pedidos.mobipedidos_erase_customer_data(
  p_restaurant_id uuid,
  p_order_id uuid
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_order pedidos.orders%rowtype;
begin
  perform pedidos_private.mobipedidos_require_role(
    p_restaurant_id, array['merchant_owner', 'merchant_admin']::pedidos.membership_role[], 'PRIVACY');

  select o.* into v_order from pedidos.orders o
  where o.id = p_order_id and o.restaurant_id = p_restaurant_id;
  if not found then
    raise exception using errcode = 'P0001', message = 'MP-PRIVACY-404-ORDER';
  end if;
  if v_order.customer_id is null then
    raise exception using errcode = 'P0001', message = 'MP-PRIVACY-422-NO_CUSTOMER';
  end if;
  if exists (
    select 1 from pedidos.orders o
    where o.customer_id = v_order.customer_id and o.restaurant_id = p_restaurant_id
      and o.status not in ('completed', 'cancelled')
  ) then
    raise exception using errcode = 'P0001', message = 'MP-PRIVACY-409-OPEN_ORDER';
  end if;

  return pedidos_private.mobipedidos_anonymize_customer(
    v_order.tenant_id, p_restaurant_id, v_order.customer_id, 'erasure_request');
end;
$$;

revoke all on function pedidos.mobipedidos_erase_customer_data(uuid, uuid) from public, anon, authenticated, service_role;
grant execute on function pedidos.mobipedidos_erase_customer_data(uuid, uuid) to authenticated;

create or replace function pedidos.mobipedidos_pii_retention_run(p_batch integer default 200)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_flag pedidos_private.runtime_flags%rowtype;
  v_days integer;
  v_row record;
  v_customers integer := 0;
begin
  select f.* into v_flag from pedidos_private.runtime_flags f where f.key = 'pii_retention';
  v_days := case when v_flag.value ->> 'days' ~ '^[0-9]{1,4}$' then (v_flag.value ->> 'days')::integer end;
  if not found or not v_flag.enabled or v_days is null or v_days not between 30 and 3650 then
    return jsonb_build_object('skipped', true);
  end if;
  if p_batch is null or p_batch not between 1 and 1000 then
    raise exception using errcode = 'P0001', message = 'MP-PRIVACY-400-PAYLOAD';
  end if;

  for v_row in
    select distinct on (o.customer_id) o.customer_id, o.tenant_id, o.restaurant_id
    from pedidos.orders o
    where o.customer_id is not null
      and o.status in ('completed', 'cancelled')
      and o.updated_at < now() - make_interval(days => v_days)
      and (o.customer_display_name <> 'Cliente removido' or o.notes is not null)
      -- O cliente inteiro precisa estar parado: nenhum pedido em andamento nem dentro do prazo.
      and not exists (
        select 1 from pedidos.orders other
        where other.customer_id = o.customer_id
          and (other.status not in ('completed', 'cancelled')
               or other.updated_at >= now() - make_interval(days => v_days))
      )
    limit p_batch
  loop
    perform pedidos_private.mobipedidos_anonymize_customer(v_row.tenant_id, v_row.restaurant_id, v_row.customer_id, 'retention');
    v_customers := v_customers + 1;
  end loop;

  return jsonb_build_object('skipped', false, 'days', v_days, 'customers', v_customers);
end;
$$;

revoke all on function pedidos.mobipedidos_pii_retention_run(integer) from public, anon, authenticated, service_role;
grant execute on function pedidos.mobipedidos_pii_retention_run(integer) to service_role;

commit;
