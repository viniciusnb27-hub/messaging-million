-- Corrige eva_mobipedidos_od_overview: dava 42803 "aggregate function calls cannot be nested"
-- (jsonb_agg envolvendo count/bool_and/max), então o painel "Pedidos Open Delivery" nunca carregava.
-- Agora cada parceiro é agregado numa subconsulta e o jsonb_agg roda por fora. Mesmo retorno, mesmas
-- travas (admin ou c_level), mesmo GRANT. Só substitui a função; aditiva.
-- Rollback (forward-fix): nova migration com a versão anterior da função.
-- SECURITY DEFINER (justificativa): a tabela de sinais, a de parceiros e o cofre são privados; o acesso é só por esta função, com EXECUTE restrito a authenticated com a trava de backoffice e search_path vazio.
begin;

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
    'channel_code', a.channel_code,
    'display_name', a.display_name,
    'docs_url', a.docs_url,
    'auth_mode', a.auth_mode,
    'events_mode', a.events_mode,
    'enabled', a.enabled,
    'configured', a.configured,
    'credentials', jsonb_build_object(
      'mask', '••••••••',
      'client_id', a.has_client_id,
      'client_secret', a.has_client_secret,
      'access_token', a.has_access_token
    ),
    'connections', jsonb_build_object(
      'total', a.conn_total,
      'active', a.conn_active,
      'sandbox', a.conn_sandbox,
      'pending_approval', a.conn_pending
    ),
    'last_order_at', a.last_order_at,
    'last_error_at', a.last_error_at,
    'max_consecutive_failures', a.max_failures
  ) order by a.channel_code), '[]'::jsonb)
  into v_partners
  from (
    select
      p.channel_code, p.display_name, p.docs_url, p.auth_mode, p.events_mode, p.enabled,
      (p.base_url is not null and (p.auth_mode = 'shop_token' or p.auth_url is not null)) as configured,
      case when p.auth_mode = 'app_token'
        then pedidos_private.channel_secret_has(v_app, p.channel_code, 'client_id')
        else coalesce(bool_and(pedidos_private.channel_secret_has(c.restaurant_id, p.channel_code, 'client_id'))
          filter (where c.id is not null), false) end as has_client_id,
      case when p.auth_mode = 'app_token'
        then pedidos_private.channel_secret_has(v_app, p.channel_code, 'client_secret')
        else coalesce(bool_and(pedidos_private.channel_secret_has(c.restaurant_id, p.channel_code, 'client_secret'))
          filter (where c.id is not null), false) end as has_client_secret,
      coalesce(bool_and(pedidos_private.channel_secret_has(c.restaurant_id, p.channel_code, 'access_token'))
        filter (where c.id is not null), false) as has_access_token,
      count(c.id) as conn_total,
      count(c.id) filter (where c.status = 'active') as conn_active,
      count(c.id) filter (where c.status = 'sandbox') as conn_sandbox,
      count(c.id) filter (where c.status = 'pending_approval') as conn_pending,
      max(s.last_order_at) as last_order_at,
      max(s.last_error_at) as last_error_at,
      coalesce(max(s.consecutive_failures), 0) as max_failures
    from pedidos_private.channel_od_partners p
    left join pedidos.channel_connections c on c.channel_code = p.channel_code
    left join pedidos_private.channel_od_signals s
      on s.restaurant_id = c.restaurant_id and s.channel_code = p.channel_code
    group by p.channel_code, p.display_name, p.docs_url, p.auth_mode, p.events_mode, p.enabled,
      p.base_url, p.auth_url
  ) a;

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
