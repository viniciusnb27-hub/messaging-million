-- MobiPedidos: correções da revisão de segurança de 06/11/2026. Forward-fix, nada liga flag.
--
-- 1. Canal: conexão nova ou com merchant trocado nasce 'pending_approval' e não entra em polling,
--    webhook nem ingestão até pedidos.mobipedidos_channel_approve_connection (service_role, com
--    evidência). Conexão 'active' não troca de merchant. Sandbox sem aprovação volta para pendência.
-- 2. Freemobi: client_id único entre lojas (pedidos_private.delivery_client_id_owners, só o hash).
-- 3. Limpeza de cotação vencida e não usada, junto da limpeza de contatos.
-- 4. Cotação: o hash cobre todos os campos enviados ao Logistic Service. Bairro vazio na cotação
--    aceita qualquer bairro no pedido, porque a tela pode cotar antes de o cliente preencher.
-- 5. Limpeza de contatos sem flag e sem edge: pedidos_private.mobipedidos_purge_transient_data.
--    Nasce agendável com pedidos_private.mobipedidos_schedule_purge, que esta migration não chama.
-- 6. Exclusão e retenção por pedido: apagam order_contacts, zeram order_items.notes, alcançam pedido
--    sem customer_id e aceitam telefone ou hash (customers.phone_hash, HMAC com segredo do Vault).
-- 7. Entregador só lê o contato do pedido que está entregando (mesma regra de courier_access).
-- 8. tracking_url só https://, com gatilho e check em delivery_dispatches.
-- 10. Erro do SPA: release e stack entram no fingerprint.
--
-- Rollback: forward-fix. Reaplicar os corpos de 20261110121000, 20261110140100 e 20261110200000;
-- drop function pedidos.mobipedidos_channel_approve_connection(uuid, text),
-- pedidos.mobipedidos_erase_customer_by_phone(uuid, text, text),
-- pedidos.od_service_store_quote(uuid, jsonb, bigint, integer, text, integer),
-- pedidos_private.mobipedidos_schedule_purge(text), pedidos_private.mobipedidos_purge_transient_data(),
-- pedidos_private.mobipedidos_anonymize_orders(uuid, uuid, uuid[]),
-- pedidos_private.mobipedidos_anonymize_by_order(uuid, uuid, uuid, text),
-- pedidos_private.mobipedidos_phone_hash(uuid, text), pedidos_private.od_address_fingerprint(jsonb, boolean);
-- drop trigger delivery_dispatches_safe_tracking on pedidos.delivery_dispatches;
-- drop table pedidos_private.delivery_client_id_owners; alter table pedidos.customers drop column phone_hash;
-- recriar channel_connections_status_check sem 'pending_approval', depois de mover essas linhas.
-- padrao-eva: nome-livre as funções seguem os prefixos od_ e mobipedidos_ do produto.
-- SECURITY DEFINER (justificativa): tabelas de pedidos_private e o Vault não são alcançáveis por papel de API; search_path vazio, nomes qualificados e papel checado na entrada.
-- Não aplicar em produção sem o dono.
begin;

-- ---------------------------------------------------------------------------
-- 1. Conexão de canal: posse do merchant.
-- ---------------------------------------------------------------------------
alter table pedidos.channel_connections drop constraint channel_connections_status_check;
alter table pedidos.channel_connections add constraint channel_connections_status_check
  check (status in ('disabled', 'pending_approval', 'sandbox', 'active', 'error'));

update pedidos.channel_connections
set status = 'pending_approval', updated_at = now()
where status = 'sandbox';

create or replace function pedidos.mobipedidos_channel_connect(
  p_restaurant_id uuid,
  p_channel_code text,
  p_external_merchant_id text
) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_tenant_id uuid;
  v_current pedidos.channel_connections%rowtype;
  v_merchant text := btrim(p_external_merchant_id);
  v_id uuid;
  v_status text;
begin
  perform pedidos_private.mobipedidos_channel_member(
    p_restaurant_id, array['merchant_owner', 'merchant_admin']::pedidos.membership_role[]);
  if not coalesce(
    (select f.enabled from pedidos_private.runtime_flags f where f.key = 'channels_connect_enabled'), false
  ) then
    raise exception 'MP-CHANNEL-503-DISABLED' using errcode = 'P0001';
  end if;
  if p_channel_code not in ('ifood', '99food')
    or nullif(v_merchant, '') is null or length(p_external_merchant_id) > 120 then
    raise exception 'MP-CHANNEL-400-CONNECTION' using errcode = 'P0001';
  end if;
  if exists (
    select 1 from pedidos.channel_connections c
    where c.channel_code = p_channel_code and c.external_merchant_id = v_merchant
      and c.restaurant_id <> p_restaurant_id
  ) then
    raise exception 'MP-CHANNEL-409-MERCHANT_TAKEN' using errcode = 'P0001';
  end if;

  select c.* into v_current from pedidos.channel_connections c
  where c.restaurant_id = p_restaurant_id and c.channel_code = p_channel_code
  for update;
  if found and v_current.external_merchant_id is not distinct from v_merchant then
    return jsonb_build_object('id', v_current.id, 'status', v_current.status);
  end if;
  if found and v_current.status = 'active' then
    raise exception 'MP-CHANNEL-409-ACTIVE_CONNECTION' using errcode = 'P0001';
  end if;

  select r.tenant_id into v_tenant_id from pedidos.restaurants r where r.id = p_restaurant_id;
  insert into pedidos.channel_connections (tenant_id, restaurant_id, channel_code, status, external_merchant_id)
  values (v_tenant_id, p_restaurant_id, p_channel_code, 'pending_approval', v_merchant)
  on conflict (restaurant_id, channel_code) do update
    set external_merchant_id = excluded.external_merchant_id, status = 'pending_approval',
        store_state = 'unknown', store_state_at = null, last_error = null, updated_at = now()
  returning id, status into v_id, v_status;

  insert into pedidos_private.audit_log (
    tenant_id, restaurant_id, actor_user_id, action, entity_type, entity_id, after_data
  ) values (
    v_tenant_id, p_restaurant_id, pedidos_private.current_user_id(), 'channel.connect', 'channel_connection', v_id,
    jsonb_build_object('channel_code', p_channel_code, 'status', v_status)
  );
  return jsonb_build_object('id', v_id, 'status', v_status);
end;
$$;

revoke all on function pedidos.mobipedidos_channel_connect(uuid, text, text) from public, anon, authenticated, service_role;
grant execute on function pedidos.mobipedidos_channel_connect(uuid, text, text) to authenticated;

-- Aprovação do backoffice. Sobe só até 'sandbox': ir para 'active' segue manual, na homologação.
create or replace function pedidos.mobipedidos_channel_approve_connection(
  p_connection_id uuid,
  p_evidence text
) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_conn pedidos.channel_connections%rowtype;
begin
  if nullif(btrim(p_evidence), '') is null then
    raise exception 'MP-CHANNEL-400-EVIDENCE' using errcode = 'P0001';
  end if;
  update pedidos.channel_connections c
  set status = 'sandbox', updated_at = now()
  where c.id = p_connection_id and c.status = 'pending_approval'
  returning c.* into v_conn;
  if not found then
    raise exception 'MP-CHANNEL-404-CONNECTION' using errcode = 'P0001';
  end if;
  insert into pedidos_private.audit_log (
    tenant_id, restaurant_id, actor_user_id, action, entity_type, entity_id, after_data
  ) values (
    v_conn.tenant_id, v_conn.restaurant_id, pedidos_private.current_user_id(), 'channel.approve',
    'channel_connection', v_conn.id,
    jsonb_build_object('channel_code', v_conn.channel_code, 'evidence', left(btrim(p_evidence), 200))
  );
  return jsonb_build_object('id', v_conn.id, 'status', v_conn.status);
end;
$$;

revoke all on function pedidos.mobipedidos_channel_approve_connection(uuid, text) from public, anon, authenticated, service_role;
grant execute on function pedidos.mobipedidos_channel_approve_connection(uuid, text) to service_role;

-- ---------------------------------------------------------------------------
-- 2. client_id da Freemobi: uma loja por credencial. Só o hash, o valor fica no Vault.
-- ---------------------------------------------------------------------------
create table pedidos_private.delivery_client_id_owners (
  restaurant_id uuid primary key references pedidos.restaurants(id),
  tenant_id uuid not null references pedidos.tenants(id),
  client_id_hash text not null unique check (client_id_hash ~ '^[0-9a-f]{64}$'),
  updated_at timestamptz not null default now(),
  constraint delivery_client_id_owners_restaurant_tenant_scope_fkey
    foreign key (restaurant_id, tenant_id) references pedidos.restaurants (id, tenant_id)
);
create index delivery_client_id_owners_tenant_idx on pedidos_private.delivery_client_id_owners (tenant_id);
create index delivery_client_id_owners_tenant_scope_idx
  on pedidos_private.delivery_client_id_owners (restaurant_id, tenant_id);
alter table pedidos_private.delivery_client_id_owners enable row level security;
alter table pedidos_private.delivery_client_id_owners force row level security;
revoke all on pedidos_private.delivery_client_id_owners from public, anon, authenticated, service_role;
create policy delivery_client_id_owners_service_role_only on pedidos_private.delivery_client_id_owners
  for all to service_role using (true) with check (true);

create or replace function pedidos.od_service_put_credentials(
  p_restaurant_id uuid, p_client_id text, p_client_secret text
) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_tenant_id uuid;
begin
  perform pedidos_private.od_require_service();
  select r.tenant_id into v_tenant_id from pedidos.restaurants r where r.id = p_restaurant_id;
  if not found or nullif(btrim(p_client_id), '') is null then
    raise exception 'MP-DELIVERY-400-PAYLOAD' using errcode = 'P0001';
  end if;
  begin
    insert into pedidos_private.delivery_client_id_owners (restaurant_id, tenant_id, client_id_hash)
    values (p_restaurant_id, v_tenant_id, pedidos_private.mobipedidos_sha256(btrim(p_client_id)))
    on conflict (restaurant_id) do update
      set client_id_hash = excluded.client_id_hash, updated_at = now();
  exception when unique_violation then
    raise exception 'MP-DELIVERY-409-CLIENT_ID_TAKEN' using errcode = 'P0001';
  end;
  perform pedidos_private.channel_secret_put(p_restaurant_id, 'freemobi', 'client_id', p_client_id);
  perform pedidos_private.channel_secret_put(p_restaurant_id, 'freemobi', 'client_secret', p_client_secret);
  return jsonb_build_object('restaurant_id', p_restaurant_id, 'has_credentials', true);
end;
$$;

revoke all on function pedidos.od_service_put_credentials(uuid, text, text) from public, anon, authenticated;
grant execute on function pedidos.od_service_put_credentials(uuid, text, text) to service_role;

-- ---------------------------------------------------------------------------
-- 3 e 5. Limpeza sem depender de flag nem de edge.
-- ---------------------------------------------------------------------------
create index if not exists delivery_quotes_unused_expiry_idx
  on pedidos.delivery_quotes (expires_at) where consumed_order_id is null;

create or replace function pedidos_private.mobipedidos_purge_transient_data()
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_contacts integer;
  v_channel integer;
  v_quotes integer;
begin
  delete from pedidos_private.order_contacts c
  where c.expires_at <= now()
     or exists (
       select 1 from pedidos.delivery_dispatches d
       where d.order_id = c.order_id and d.state in ('finished', 'cancelled', 'returned')
     );
  get diagnostics v_contacts = row_count;

  delete from pedidos_private.channel_order_contacts c where c.purge_after <= now();
  get diagnostics v_channel = row_count;

  -- Cotação usada fica: é a prova do frete cobrado no pedido.
  delete from pedidos.delivery_quotes q
  where q.consumed_order_id is null and q.expires_at < now() - interval '1 hour';
  get diagnostics v_quotes = row_count;

  return jsonb_build_object('order_contacts', v_contacts, 'channel_contacts', v_channel, 'quotes', v_quotes);
end;
$$;

revoke all on function pedidos_private.mobipedidos_purge_transient_data() from public, anon, authenticated, service_role;

create or replace function pedidos.od_service_purge_contacts()
returns integer
language plpgsql security definer set search_path = ''
as $$
begin
  perform pedidos_private.od_require_service();
  return (pedidos_private.mobipedidos_purge_transient_data() ->> 'order_contacts')::integer;
end;
$$;

revoke all on function pedidos.od_service_purge_contacts() from public, anon, authenticated;
grant execute on function pedidos.od_service_purge_contacts() to service_role;

create or replace function pedidos.mobipedidos_channel_purge_contacts()
returns integer
language plpgsql security definer set search_path = ''
as $$
begin
  return (pedidos_private.mobipedidos_purge_transient_data() ->> 'channel_contacts')::integer;
end;
$$;

revoke all on function pedidos.mobipedidos_channel_purge_contacts() from public, anon, authenticated, service_role;
grant execute on function pedidos.mobipedidos_channel_purge_contacts() to service_role;

-- O job roda SQL direto: não precisa de pg_net, de segredo nem de edge ligada.
-- Desfazer: select pedidos_private.mobipedidos_unschedule_worker('purge').
create or replace function pedidos_private.mobipedidos_schedule_purge(p_schedule text default null)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_job_name text := 'mobipedidos:purge';
  v_schedule text := coalesce(nullif(btrim(p_schedule), ''), '*/10 * * * *');
  v_job_id bigint;
begin
  if not exists (select 1 from pg_catalog.pg_extension where extname = 'pg_cron') then
    raise exception 'pg_cron não está ligado neste projeto (Database > Extensions)';
  end if;
  execute 'select cron.schedule($1, $2, $3)'
    into v_job_id
    using v_job_name, v_schedule, 'select pedidos_private.mobipedidos_purge_transient_data();';
  return jsonb_build_object('jobName', v_job_name, 'jobId', v_job_id, 'schedule', v_schedule);
end;
$$;

revoke all on function pedidos_private.mobipedidos_schedule_purge(text) from public, anon, authenticated, service_role;

-- ---------------------------------------------------------------------------
-- 4. Cotação presa a todos os campos enviados.
-- ---------------------------------------------------------------------------
create or replace function pedidos_private.od_address_fingerprint(
  p_address jsonb, p_with_neighborhood boolean default true
) returns text
language sql immutable set search_path = ''
as $$
  select pedidos_private.mobipedidos_sha256(concat_ws('|',
    regexp_replace(coalesce(p_address ->> 'postal_code', ''), '[^0-9]', '', 'g'),
    lower(regexp_replace(btrim(coalesce(p_address ->> 'number', '')), '\s+', ' ', 'g')),
    lower(regexp_replace(btrim(coalesce(p_address ->> 'street', '')), '\s+', ' ', 'g')),
    lower(regexp_replace(btrim(coalesce(p_address ->> 'city', '')), '\s+', ' ', 'g')),
    lower(btrim(coalesce(p_address ->> 'state', ''))),
    case when p_with_neighborhood
      then lower(regexp_replace(btrim(coalesce(p_address ->> 'neighborhood', '')), '\s+', ' ', 'g'))
      else '' end
  ));
$$;

revoke all on function pedidos_private.od_address_fingerprint(jsonb, boolean) from public, anon, authenticated;

drop function pedidos.od_service_store_quote(uuid, text, text, bigint, integer, text, integer);

create or replace function pedidos.od_service_store_quote(
  p_restaurant_id uuid, p_address jsonb, p_fee_cents bigint, p_eta_minutes integer,
  p_vehicle text, p_ttl_seconds integer
) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_restaurant pedidos.restaurants%rowtype;
  v_quote pedidos.delivery_quotes%rowtype;
begin
  perform pedidos_private.od_require_service();
  select r.* into v_restaurant from pedidos.restaurants r where r.id = p_restaurant_id;
  if not found or jsonb_typeof(p_address) is distinct from 'object'
    or p_fee_cents is null or p_fee_cents < 0 or p_fee_cents > 100000000 then
    raise exception 'MP-DELIVERY-400-PAYLOAD' using errcode = 'P0001';
  end if;
  insert into pedidos.delivery_quotes (
    tenant_id, restaurant_id, address_hash, fee_cents, eta_minutes, vehicle, expires_at
  ) values (
    v_restaurant.tenant_id, v_restaurant.id,
    pedidos_private.od_address_fingerprint(p_address),
    p_fee_cents, p_eta_minutes, left(p_vehicle, 40),
    now() + make_interval(secs => least(greatest(coalesce(p_ttl_seconds, 300), 30), 1800))
  ) returning * into v_quote;
  return jsonb_build_object('delivery_quote_id', v_quote.id, 'fee_cents', v_quote.fee_cents,
    'eta_minutes', v_quote.eta_minutes, 'expires_at', v_quote.expires_at);
end;
$$;

revoke all on function pedidos.od_service_store_quote(uuid, jsonb, bigint, integer, text, integer) from public, anon, authenticated;
grant execute on function pedidos.od_service_store_quote(uuid, jsonb, bigint, integer, text, integer) to service_role;

create or replace function pedidos_private.mobipedidos_resolve_delivery_fee(
  p_restaurant_id uuid, p_zone_fee_cents bigint, p_payload jsonb
) returns bigint
language plpgsql security definer set search_path = ''
as $$
declare
  v_profile pedidos.delivery_profiles%rowtype;
  v_quote pedidos.delivery_quotes%rowtype;
  v_quote_text text := p_payload ->> 'delivery_quote_id';
  v_address jsonb := p_payload #> '{delivery,address}';
begin
  if not pedidos_private.od_enabled(p_restaurant_id) then
    return p_zone_fee_cents;
  end if;
  select p.* into v_profile from pedidos.delivery_profiles p where p.restaurant_id = p_restaurant_id;

  if v_quote_text is null or v_quote_text = '' then
    -- Plano B: sem cotação vale a zona da loja; a loja pode exigir cotação (só retirada sem ela).
    if v_profile.fallback_mode = 'pickup_only' then
      raise exception 'MP-DELIVERY-422-QUOTE_REQUIRED' using errcode = 'P0001';
    end if;
    return p_zone_fee_cents;
  end if;

  if not pedidos_private.mobipedidos_is_uuid(v_quote_text) then
    raise exception 'MP-DELIVERY-409-QUOTE_INVALID' using errcode = 'P0001';
  end if;
  select q.* into v_quote from pedidos.delivery_quotes q where q.id = v_quote_text::uuid;
  -- Cotação de outra loja é tratada como inexistente: não revela que existe.
  if not found or v_quote.restaurant_id <> p_restaurant_id then
    raise exception 'MP-DELIVERY-409-QUOTE_INVALID' using errcode = 'P0001';
  end if;
  if v_quote.consumed_order_id is not null then
    raise exception 'MP-DELIVERY-409-QUOTE_USED' using errcode = 'P0001';
  end if;
  if v_quote.expires_at <= now() then
    raise exception 'MP-DELIVERY-409-QUOTE_EXPIRED' using errcode = 'P0001';
  end if;
  if v_quote.address_hash is distinct from pedidos_private.od_address_fingerprint(v_address)
    and v_quote.address_hash is distinct from pedidos_private.od_address_fingerprint(v_address, false) then
    raise exception 'MP-DELIVERY-409-QUOTE_INVALID' using errcode = 'P0001';
  end if;
  return v_quote.fee_cents;
end;
$$;

revoke all on function pedidos_private.mobipedidos_resolve_delivery_fee(uuid, bigint, jsonb) from public, anon, authenticated, service_role;

drop function pedidos_private.od_address_hash(text, text);

-- ---------------------------------------------------------------------------
-- 6. Exclusão e retenção.
-- ---------------------------------------------------------------------------
alter table pedidos.customers
  add column if not exists phone_hash text check (phone_hash is null or phone_hash ~ '^[0-9a-f]{64}$');
create index if not exists customers_restaurant_phone_hash_idx
  on pedidos.customers (restaurant_id, phone_hash) where phone_hash is not null;

-- HMAC por loja: o mesmo telefone não liga clientes de lojas diferentes nem é revertido sem o segredo.
create or replace function pedidos_private.mobipedidos_phone_hash(p_restaurant_id uuid, p_phone text)
returns text
language sql stable security definer set search_path = ''
as $$
  select encode(extensions.hmac(
    convert_to(p_restaurant_id::text || ':' || p_phone, 'UTF8'), decode(s.decrypted_secret, 'hex'), 'sha256'), 'hex')
  from vault.decrypted_secrets s
  where s.name = 'mobipedidos_tracking_token_hmac'
  limit 1;
$$;

revoke all on function pedidos_private.mobipedidos_phone_hash(uuid, text) from public, anon, authenticated, service_role;

create or replace function pedidos_private.mobipedidos_after_order_created(
  p_order_id uuid, p_payload jsonb
) returns void
language plpgsql security definer set search_path = ''
as $$
declare
  v_order pedidos.orders%rowtype;
  v_phone text;
  v_quote_text text := p_payload ->> 'delivery_quote_id';
begin
  select o.* into v_order from pedidos.orders o where o.id = p_order_id;
  if not found then
    return;
  end if;

  v_phone := regexp_replace(coalesce(p_payload #>> '{consumer,phone}', ''), '[^0-9]', '', 'g');
  -- Cada pedido cria um cliente: o hash é o que permite achar todos numa exclusão por telefone.
  if v_order.customer_id is not null and v_phone ~ '^[0-9]{8,20}$' then
    update pedidos.customers c
    set phone_hash = pedidos_private.mobipedidos_phone_hash(v_order.restaurant_id, v_phone)
    where c.id = v_order.customer_id;
  end if;

  if v_order.order_type <> 'delivery' or not pedidos_private.od_enabled(v_order.restaurant_id) then
    return;
  end if;

  if v_quote_text is not null and v_quote_text <> '' and pedidos_private.mobipedidos_is_uuid(v_quote_text) then
    update pedidos.delivery_quotes
    set consumed_order_id = v_order.id
    where id = v_quote_text::uuid and restaurant_id = v_order.restaurant_id and consumed_order_id is null;
  end if;

  if v_phone ~ '^[0-9]{8,20}$' then
    insert into pedidos_private.order_contacts (order_id, tenant_id, restaurant_id, phone, expires_at)
    values (v_order.id, v_order.tenant_id, v_order.restaurant_id, v_phone, now() + interval '24 hours')
    on conflict (order_id) do nothing;
  end if;
end;
$$;

revoke all on function pedidos_private.mobipedidos_after_order_created(uuid, jsonb) from public, anon, authenticated, service_role;

create or replace function pedidos_private.mobipedidos_anonymize_orders(
  p_tenant_id uuid,
  p_restaurant_id uuid,
  p_order_ids uuid[]
) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_orders integer := 0;
  v_items integer := 0;
  v_contacts integer := 0;
  v_channel integer := 0;
begin
  update pedidos.orders o
     set customer_display_name = 'Cliente removido',
         delivery_address = case when o.delivery_address is null then null else '{"anonymized":true}'::jsonb end,
         notes = null
   where o.id = any (p_order_ids)
     and o.restaurant_id = p_restaurant_id
     and o.tenant_id = p_tenant_id
     and (o.customer_display_name <> 'Cliente removido' or o.notes is not null
          or o.delivery_address is distinct from
             case when o.delivery_address is null then null else '{"anonymized":true}'::jsonb end);
  get diagnostics v_orders = row_count;

  update pedidos.order_items i
     set notes = null
   where i.order_id = any (p_order_ids)
     and i.restaurant_id = p_restaurant_id
     and i.tenant_id = p_tenant_id
     and i.notes is not null;
  get diagnostics v_items = row_count;

  delete from pedidos_private.order_contacts k
   where k.order_id = any (p_order_ids)
     and k.restaurant_id = p_restaurant_id
     and k.tenant_id = p_tenant_id;
  get diagnostics v_contacts = row_count;

  update pedidos_private.channel_order_contacts k
     set phone = null, localizer = null, localizer_expires_at = null
   where k.order_id = any (p_order_ids)
     and k.restaurant_id = p_restaurant_id
     and k.tenant_id = p_tenant_id
     and (k.phone is not null or k.localizer is not null);
  get diagnostics v_channel = row_count;

  return jsonb_build_object('orders', v_orders, 'items', v_items, 'contacts', v_contacts + v_channel);
end;
$$;

revoke all on function pedidos_private.mobipedidos_anonymize_orders(uuid, uuid, uuid[]) from public, anon, authenticated, service_role;

create or replace function pedidos_private.mobipedidos_anonymize_customer(
  p_tenant_id uuid,
  p_restaurant_id uuid,
  p_customer_id uuid,
  p_reason text
) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_ids uuid[];
  v_done jsonb;
  v_addresses integer := 0;
begin
  select coalesce(array_agg(o.id), '{}') into v_ids
  from pedidos.orders o
  where o.customer_id = p_customer_id and o.restaurant_id = p_restaurant_id and o.tenant_id = p_tenant_id;
  v_done := pedidos_private.mobipedidos_anonymize_orders(p_tenant_id, p_restaurant_id, v_ids);

  delete from pedidos.customer_addresses a
   where a.customer_id = p_customer_id and a.restaurant_id = p_restaurant_id and a.tenant_id = p_tenant_id;
  get diagnostics v_addresses = row_count;

  update pedidos.customers c
     set display_name = 'Cliente removido', phone_last4 = null, phone_hash = null, user_id = null
   where c.id = p_customer_id and c.restaurant_id = p_restaurant_id and c.tenant_id = p_tenant_id;

  v_done := v_done || jsonb_build_object('addresses', v_addresses);
  insert into pedidos_private.audit_log (tenant_id, restaurant_id, actor_user_id, action, entity_type, entity_id, after_data)
  values (p_tenant_id, p_restaurant_id, pedidos_private.current_user_id(), 'customer_pii_anonymized', 'customer',
          p_customer_id, v_done || jsonb_build_object('reason', p_reason));
  return v_done;
end;
$$;

revoke all on function pedidos_private.mobipedidos_anonymize_customer(uuid, uuid, uuid, text) from public, anon, authenticated, service_role;

-- Pedido com cliente leva o cliente inteiro; pedido sem cliente é anonimizado sozinho.
create or replace function pedidos_private.mobipedidos_anonymize_by_order(
  p_tenant_id uuid,
  p_restaurant_id uuid,
  p_order_id uuid,
  p_reason text
) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_customer_id uuid;
  v_done jsonb;
begin
  select o.customer_id into v_customer_id
  from pedidos.orders o
  where o.id = p_order_id and o.restaurant_id = p_restaurant_id and o.tenant_id = p_tenant_id;
  if v_customer_id is not null then
    return pedidos_private.mobipedidos_anonymize_customer(p_tenant_id, p_restaurant_id, v_customer_id, p_reason);
  end if;
  v_done := pedidos_private.mobipedidos_anonymize_orders(p_tenant_id, p_restaurant_id, array[p_order_id])
    || jsonb_build_object('addresses', 0);
  insert into pedidos_private.audit_log (tenant_id, restaurant_id, actor_user_id, action, entity_type, entity_id, after_data)
  values (p_tenant_id, p_restaurant_id, pedidos_private.current_user_id(), 'customer_pii_anonymized', 'order',
          p_order_id, v_done || jsonb_build_object('reason', p_reason));
  return v_done;
end;
$$;

revoke all on function pedidos_private.mobipedidos_anonymize_by_order(uuid, uuid, uuid, text) from public, anon, authenticated, service_role;

create or replace function pedidos.mobipedidos_erase_customer_data(
  p_restaurant_id uuid,
  p_order_id uuid
) returns jsonb
language plpgsql security definer set search_path = ''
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
  if exists (
    select 1 from pedidos.orders o
    where o.restaurant_id = p_restaurant_id
      and (o.id = v_order.id or o.customer_id = v_order.customer_id)
      and o.status not in ('completed', 'cancelled')
  ) then
    raise exception using errcode = 'P0001', message = 'MP-PRIVACY-409-OPEN_ORDER';
  end if;

  return pedidos_private.mobipedidos_anonymize_by_order(
    v_order.tenant_id, p_restaurant_id, v_order.id, 'erasure_request');
end;
$$;

revoke all on function pedidos.mobipedidos_erase_customer_data(uuid, uuid) from public, anon, authenticated, service_role;
grant execute on function pedidos.mobipedidos_erase_customer_data(uuid, uuid) to authenticated;

-- Acha os pedidos pelo hash do cliente e pelos contatos ainda retidos. Não grava telefone em auditoria.
create or replace function pedidos.mobipedidos_erase_customer_by_phone(
  p_restaurant_id uuid,
  p_phone text default null,
  p_phone_hash text default null
) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_digits text := regexp_replace(coalesce(p_phone, ''), '[^0-9]', '', 'g');
  v_hash text := lower(btrim(p_phone_hash));
  v_tenant_id uuid;
  v_ids uuid[];
  v_id uuid;
  v_done jsonb;
  v_orders integer := 0;
  v_contacts integer := 0;
begin
  perform pedidos_private.mobipedidos_require_role(
    p_restaurant_id, array['merchant_owner', 'merchant_admin']::pedidos.membership_role[], 'PRIVACY');
  if v_digits !~ '^[0-9]{8,20}$' and coalesce(v_hash, '') !~ '^[0-9a-f]{64}$' then
    raise exception using errcode = 'P0001', message = 'MP-PRIVACY-400-PAYLOAD';
  end if;
  if v_digits ~ '^[0-9]{8,20}$' then
    v_hash := coalesce(v_hash, pedidos_private.mobipedidos_phone_hash(p_restaurant_id, v_digits));
  end if;

  select r.tenant_id into v_tenant_id from pedidos.restaurants r where r.id = p_restaurant_id;
  select coalesce(array_agg(distinct m.order_id), '{}') into v_ids
  from (
    select o.id as order_id
    from pedidos.orders o
    join pedidos.customers c on c.id = o.customer_id
    where o.restaurant_id = p_restaurant_id and c.restaurant_id = p_restaurant_id and c.phone_hash = v_hash
    union all
    select k.order_id from pedidos_private.order_contacts k
    where k.restaurant_id = p_restaurant_id and k.phone = v_digits
    union all
    select k.order_id from pedidos_private.channel_order_contacts k
    where k.restaurant_id = p_restaurant_id
      and regexp_replace(coalesce(k.phone, ''), '[^0-9]', '', 'g') = v_digits and v_digits <> ''
  ) m;
  if cardinality(v_ids) = 0 then
    raise exception using errcode = 'P0001', message = 'MP-PRIVACY-404-ORDER';
  end if;
  if exists (
    select 1 from pedidos.orders o
    where o.id = any (v_ids) and o.status not in ('completed', 'cancelled')
  ) then
    raise exception using errcode = 'P0001', message = 'MP-PRIVACY-409-OPEN_ORDER';
  end if;

  foreach v_id in array v_ids loop
    v_done := pedidos_private.mobipedidos_anonymize_by_order(v_tenant_id, p_restaurant_id, v_id, 'erasure_request');
    v_orders := v_orders + (v_done ->> 'orders')::integer;
    v_contacts := v_contacts + (v_done ->> 'contacts')::integer;
  end loop;
  return jsonb_build_object('orders', v_orders, 'contacts', v_contacts);
end;
$$;

revoke all on function pedidos.mobipedidos_erase_customer_by_phone(uuid, text, text) from public, anon, authenticated, service_role;
grant execute on function pedidos.mobipedidos_erase_customer_by_phone(uuid, text, text) to authenticated;

create or replace function pedidos.mobipedidos_pii_retention_run(p_batch integer default 200)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_flag pedidos_private.runtime_flags%rowtype;
  v_days integer;
  v_row record;
  v_customers integer := 0;
  v_orders integer := 0;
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
    select distinct on (coalesce(o.customer_id, o.id)) o.id, o.customer_id, o.tenant_id, o.restaurant_id
    from pedidos.orders o
    where o.status in ('completed', 'cancelled')
      and o.updated_at < now() - make_interval(days => v_days)
      and (o.customer_display_name <> 'Cliente removido' or o.notes is not null
           or exists (select 1 from pedidos.order_items i where i.order_id = o.id and i.notes is not null))
      -- O cliente inteiro precisa estar parado: nenhum pedido em andamento nem dentro do prazo.
      and not exists (
        select 1 from pedidos.orders other
        where other.customer_id = o.customer_id
          and (other.status not in ('completed', 'cancelled')
               or other.updated_at >= now() - make_interval(days => v_days))
      )
    limit p_batch
  loop
    perform pedidos_private.mobipedidos_anonymize_by_order(v_row.tenant_id, v_row.restaurant_id, v_row.id, 'retention');
    if v_row.customer_id is null then
      v_orders := v_orders + 1;
    else
      v_customers := v_customers + 1;
    end if;
  end loop;

  return jsonb_build_object('skipped', false, 'days', v_days, 'customers', v_customers, 'orders', v_orders);
end;
$$;

revoke all on function pedidos.mobipedidos_pii_retention_run(integer) from public, anon, authenticated, service_role;
grant execute on function pedidos.mobipedidos_pii_retention_run(integer) to service_role;

-- ---------------------------------------------------------------------------
-- 7. Contato do canal: entregador só no pedido que está entregando.
-- ---------------------------------------------------------------------------
create or replace function pedidos.mobipedidos_channel_order_contact(p_order_id uuid)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_contact pedidos_private.channel_order_contacts%rowtype;
  v_role pedidos.membership_role;
begin
  select c.* into v_contact from pedidos_private.channel_order_contacts c where c.order_id = p_order_id;
  if not found then
    -- Sem contato e pedido alheio respondem igual.
    raise exception 'MP-CHANNEL-404-CONTACT' using errcode = 'P0001';
  end if;
  v_role := pedidos_private.mobipedidos_channel_member(
    v_contact.restaurant_id,
    array['merchant_owner', 'merchant_admin', 'manager', 'operator', 'courier']::pedidos.membership_role[]);
  -- mobipedidos_order_customer_details só devolve linha com courier_access: entrega dele, em andamento.
  if v_role = 'courier' and (
    not exists (select 1 from pedidos.mobipedidos_order_customer_details(array[p_order_id]))
    or exists (select 1 from pedidos.orders o where o.id = p_order_id and o.status in ('completed', 'cancelled'))
  ) then
    raise exception 'MP-CHANNEL-404-CONTACT' using errcode = 'P0001';
  end if;
  insert into pedidos_private.audit_log (
    tenant_id, restaurant_id, actor_user_id, action, entity_type, entity_id
  ) values (
    v_contact.tenant_id, v_contact.restaurant_id, pedidos_private.current_user_id(),
    'order.channel_contact.read', 'order', v_contact.order_id
  );
  return jsonb_build_object(
    'phone', v_contact.phone,
    'localizer', v_contact.localizer,
    'localizer_expires_at', v_contact.localizer_expires_at
  );
end;
$$;

revoke all on function pedidos.mobipedidos_channel_order_contact(uuid) from public, anon, authenticated, service_role;
grant execute on function pedidos.mobipedidos_channel_order_contact(uuid) to authenticated;

-- ---------------------------------------------------------------------------
-- 8. tracking_url só https://. O valor vem do Logistic Service e vira href no navegador.
-- ---------------------------------------------------------------------------
create or replace function pedidos_private.od_is_safe_tracking_url(p_url text)
returns boolean
language sql immutable set search_path = ''
as $$
  select p_url ~ '^https://[A-Za-z0-9.-]+(:[0-9]{1,5})?([/?#][^[:space:][:cntrl:]"<>\\]*)?$';
$$;

revoke all on function pedidos_private.od_is_safe_tracking_url(text) from public, anon, authenticated;

-- Evento com URL ruim segue valendo: só a URL é descartada, e fica a última boa.
create or replace function pedidos_private.od_keep_safe_tracking_url()
returns trigger
language plpgsql set search_path = ''
as $$
begin
  if new.tracking_url is not null and not pedidos_private.od_is_safe_tracking_url(new.tracking_url) then
    new.tracking_url := case when tg_op = 'UPDATE' then old.tracking_url end;
  end if;
  return new;
end;
$$;

revoke all on function pedidos_private.od_keep_safe_tracking_url() from public, anon, authenticated;

update pedidos.delivery_dispatches
set tracking_url = null
where tracking_url is not null and not pedidos_private.od_is_safe_tracking_url(tracking_url);

drop trigger if exists delivery_dispatches_safe_tracking on pedidos.delivery_dispatches;
create trigger delivery_dispatches_safe_tracking
  before insert or update of tracking_url on pedidos.delivery_dispatches
  for each row execute function pedidos_private.od_keep_safe_tracking_url();

alter table pedidos.delivery_dispatches add constraint delivery_dispatches_tracking_https_check
  check (tracking_url is null or pedidos_private.od_is_safe_tracking_url(tracking_url));

-- ---------------------------------------------------------------------------
-- 10. Erro do SPA: mensagem igual com release ou stack diferente não some na deduplicação.
-- ---------------------------------------------------------------------------
create or replace function pedidos.mobipedidos_log_client_error(
  p_message text,
  p_stack text,
  p_route text,
  p_source text,
  p_release text
) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_message text := left(btrim(coalesce(p_message, '')), 300);
  v_route text := left(coalesce(nullif(btrim(p_route), ''), '/'), 200);
  v_stack text := left(p_stack, 1500);
  v_release text := left(p_release, 80);
  v_fingerprint text;
begin
  if v_message = '' or p_source is null or p_source not in ('boundary', 'window', 'promise') then
    raise exception using errcode = 'P0001', message = 'MP-CLIENT-400-PAYLOAD';
  end if;
  v_fingerprint := left(md5(concat_ws('|', v_message, v_route, coalesce(v_release, ''), coalesce(v_stack, ''))), 32);
  -- Mesma falha repetida na mesma hora conta uma vez só: o log não vira vetor de enchente.
  if exists (
    select 1 from pedidos_private.client_error_log l
    where l.fingerprint = v_fingerprint and l.created_at > now() - interval '1 hour'
  ) then
    return jsonb_build_object('logged', false, 'deduplicated', true);
  end if;
  insert into pedidos_private.client_error_log (fingerprint, message, stack, route, source, release)
  values (v_fingerprint, v_message, v_stack, v_route, p_source, v_release);
  -- Faxina oportunista: 30 dias bastam para investigar.
  if random() < 0.02 then
    delete from pedidos_private.client_error_log where created_at < now() - interval '30 days';
  end if;
  return jsonb_build_object('logged', true, 'deduplicated', false);
end;
$$;

revoke all on function pedidos.mobipedidos_log_client_error(text, text, text, text, text) from public, anon, authenticated, service_role;
grant execute on function pedidos.mobipedidos_log_client_error(text, text, text, text, text) to service_role;

commit;
