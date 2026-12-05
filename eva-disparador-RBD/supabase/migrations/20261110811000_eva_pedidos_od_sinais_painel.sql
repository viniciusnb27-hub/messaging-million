-- MobiPedidos, Open Delivery (OD-F1): sinais de canal caído e leitura do painel de Integrações.
--
-- 1. pedidos_private.channel_od_signals: por loja e por parceiro, último pedido recebido, último
--    evento, último erro e falhas seguidas. Só o service_role lê (alerta de canal caído).
-- 2. pedidos.mobipedidos_channel_record_signal: a edge pedidos-channels grava o sinal. Só service_role.
-- 3. public.eva_mobipedidos_od_overview: leitura do painel "Pedidos Open Delivery" (admin ou c_level,
--    a mesma trava da Gestão MobiPedidos). Credencial só como "gravada ou não": o valor nunca sai do Vault.
-- 4. Flag por empresa eva.integration_mobipedidos_od_pedidos, desligada. Liga e desliga pelo painel
--    (eva_admin_set_feature_flag, que já exige permissão e grava auditoria).
--
-- Nenhuma chamada externa, nenhum agendamento, nenhum secret. Não aplicar em produção sem o dono pedir.
-- dono: Ederson (dono do MobiPedidos) liga e desliga eva.integration_mobipedidos_od_pedidos.
--
-- Rollback (forward-fix): drop function public.eva_mobipedidos_od_overview(),
-- pedidos.mobipedidos_channel_record_signal(uuid, text, text); drop table pedidos_private.channel_od_signals.
-- padrao-eva: nome-livre as funções seguem o prefixo mobipedidos_ do produto.
-- SECURITY DEFINER (justificativa): a tabela de sinais, a de parceiros e o cofre são privados; o acesso é só por estas funções, com EXECUTE restrito (service_role, ou authenticated com a trava de backoffice) e search_path vazio.
begin;

insert into private.eva_feature_flag_defaults (flag_key, enabled)
values ('eva.integration_mobipedidos_od_pedidos', false)
on conflict (flag_key) do nothing;

create table pedidos_private.channel_od_signals (
  restaurant_id uuid not null references pedidos.restaurants(id),
  channel_code text not null references pedidos_private.channel_od_partners(channel_code),
  tenant_id uuid not null references pedidos.tenants(id),
  connection_id uuid references pedidos.channel_connections(id),
  last_order_at timestamptz,
  last_event_at timestamptz,
  last_ok_at timestamptz,
  last_error_code text check (last_error_code is null or last_error_code ~ '^MP-[A-Z]+-[0-9]{3}-[A-Z_]+$'),
  last_error_at timestamptz,
  consecutive_failures integer not null default 0 check (consecutive_failures >= 0),
  updated_at timestamptz not null default now(),
  primary key (restaurant_id, channel_code),
  constraint channel_od_signals_restaurant_tenant_scope_fkey
    foreign key (restaurant_id, tenant_id) references pedidos.restaurants (id, tenant_id)
);
create index channel_od_signals_tenant_idx on pedidos_private.channel_od_signals (tenant_id);
create index channel_od_signals_tenant_scope_idx on pedidos_private.channel_od_signals (restaurant_id, tenant_id);
create index channel_od_signals_channel_idx on pedidos_private.channel_od_signals (channel_code);
create index channel_od_signals_connection_idx on pedidos_private.channel_od_signals (connection_id);
create index channel_od_signals_failing_idx on pedidos_private.channel_od_signals (consecutive_failures)
  where consecutive_failures > 0;
alter table pedidos_private.channel_od_signals enable row level security;
alter table pedidos_private.channel_od_signals force row level security;
revoke all on pedidos_private.channel_od_signals from public, anon, authenticated, service_role;
grant select on pedidos_private.channel_od_signals to service_role;
create policy channel_od_signals_service_role_read on pedidos_private.channel_od_signals
  for select to service_role using (true);

-- p_kind: order (pedido novo gravado), ok (evento processado), polled (consulta ao canal funcionou), error (falha; p_error_code é só o código).
create or replace function pedidos.mobipedidos_channel_record_signal(
  p_connection_id uuid,
  p_kind text,
  p_error_code text default null
) returns void
language plpgsql security definer set search_path = ''
as $$
declare
  v_conn pedidos.channel_connections%rowtype;
  v_code text := case when p_error_code ~ '^MP-[A-Z]+-[0-9]{3}-[A-Z_]+$' then p_error_code else 'MP-CHANNEL-500-UNEXPECTED' end;
begin
  if not pedidos_private.mobipedidos_is_service_caller() then
    raise exception 'MP-CHANNEL-403-FORBIDDEN' using errcode = 'P0001';
  end if;
  if p_kind not in ('order', 'ok', 'polled', 'error') then
    raise exception 'MP-CHANNEL-400-SIGNAL' using errcode = 'P0001';
  end if;
  select c.* into v_conn from pedidos.channel_connections c where c.id = p_connection_id;
  if not found
    or not exists (select 1 from pedidos_private.channel_od_partners p where p.channel_code = v_conn.channel_code) then
    return;
  end if;

  insert into pedidos_private.channel_od_signals as s (
    restaurant_id, channel_code, tenant_id, connection_id,
    last_order_at, last_event_at, last_ok_at, last_error_code, last_error_at, consecutive_failures
  ) values (
    v_conn.restaurant_id, v_conn.channel_code, v_conn.tenant_id, v_conn.id,
    case when p_kind = 'order' then now() end,
    case when p_kind in ('order', 'ok') then now() end,
    case when p_kind in ('order', 'ok', 'polled') then now() end,
    case when p_kind = 'error' then v_code end,
    case when p_kind = 'error' then now() end,
    case when p_kind = 'error' then 1 else 0 end
  )
  on conflict (restaurant_id, channel_code) do update set
    connection_id = excluded.connection_id,
    last_order_at = coalesce(excluded.last_order_at, s.last_order_at),
    last_event_at = coalesce(excluded.last_event_at, s.last_event_at),
    last_ok_at = coalesce(excluded.last_ok_at, s.last_ok_at),
    last_error_code = case when p_kind = 'error' then excluded.last_error_code else s.last_error_code end,
    last_error_at = case when p_kind = 'error' then excluded.last_error_at else s.last_error_at end,
    consecutive_failures = case when p_kind = 'error' then s.consecutive_failures + 1 else 0 end,
    updated_at = now();
end;
$$;
revoke all on function pedidos.mobipedidos_channel_record_signal(uuid, text, text) from public, anon, authenticated, service_role;
grant execute on function pedidos.mobipedidos_channel_record_signal(uuid, text, text) to service_role;

-- Painel: parceiros, conexões, credencial (gravada ou não) e sinais. Sem URL de credencial nem segredo.
create or replace function public.eva_mobipedidos_od_overview()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_app constant uuid := '00000000-0000-0000-0000-000000000000';
  v_partners jsonb;
  v_stores jsonb;
begin
  perform pedidos_private.mobipedidos_backoffice_require();

  select coalesce(jsonb_agg(jsonb_build_object(
    'channel_code', p.channel_code,
    'display_name', p.display_name,
    'docs_url', p.docs_url,
    'auth_mode', p.auth_mode,
    'events_mode', p.events_mode,
    'enabled', p.enabled,
    'configured', (p.base_url is not null and (p.auth_mode = 'shop_token' or p.auth_url is not null)),
    'credentials', jsonb_build_object(
      'mask', '••••••••',
      'client_id', case when p.auth_mode = 'app_token'
        then pedidos_private.channel_secret_has(v_app, p.channel_code, 'client_id')
        else coalesce(bool_and(pedidos_private.channel_secret_has(c.restaurant_id, p.channel_code, 'client_id'))
          filter (where c.id is not null), false) end,
      'client_secret', case when p.auth_mode = 'app_token'
        then pedidos_private.channel_secret_has(v_app, p.channel_code, 'client_secret')
        else coalesce(bool_and(pedidos_private.channel_secret_has(c.restaurant_id, p.channel_code, 'client_secret'))
          filter (where c.id is not null), false) end,
      'access_token', coalesce(bool_and(pedidos_private.channel_secret_has(c.restaurant_id, p.channel_code, 'access_token'))
          filter (where c.id is not null), false)
    ),
    'connections', jsonb_build_object(
      'total', count(c.id),
      'active', count(c.id) filter (where c.status = 'active'),
      'sandbox', count(c.id) filter (where c.status = 'sandbox'),
      'pending_approval', count(c.id) filter (where c.status = 'pending_approval')
    ),
    'last_order_at', max(s.last_order_at),
    'last_error_at', max(s.last_error_at),
    'max_consecutive_failures', coalesce(max(s.consecutive_failures), 0)
  ) order by p.channel_code), '[]'::jsonb)
  into v_partners
  from pedidos_private.channel_od_partners p
  left join pedidos.channel_connections c on c.channel_code = p.channel_code
  left join pedidos_private.channel_od_signals s
    on s.restaurant_id = c.restaurant_id and s.channel_code = p.channel_code
  group by p.channel_code, p.display_name, p.docs_url, p.auth_mode, p.events_mode, p.enabled,
    p.base_url, p.auth_url;

  select coalesce(jsonb_agg(jsonb_build_object(
    'restaurant_id', x.restaurant_id,
    'store_name', x.name,
    'channel_code', x.channel_code,
    'last_order_at', x.last_order_at,
    'last_error_at', x.last_error_at,
    'last_error_code', x.last_error_code,
    'consecutive_failures', x.consecutive_failures
  ) order by x.consecutive_failures desc, x.updated_at desc), '[]'::jsonb)
  into v_stores
  from (
    select s.*, r.name
    from pedidos_private.channel_od_signals s
    join pedidos.restaurants r on r.id = s.restaurant_id
    order by s.consecutive_failures desc, s.updated_at desc
    limit 200
  ) x;

  return jsonb_build_object(
    'generated_at', now(),
    'od_enabled', coalesce(
      (select f.enabled from pedidos_private.runtime_flags f where f.key = 'od_channels_enabled'), false),
    'partners', v_partners,
    'stores', v_stores
  );
end;
$$;
revoke all on function public.eva_mobipedidos_od_overview() from public, anon, authenticated, service_role;
grant execute on function public.eva_mobipedidos_od_overview() to authenticated;

commit;
