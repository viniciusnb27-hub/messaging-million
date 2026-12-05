-- MobiPedidos Order API Open Delivery (OD-F2), painel da Diretoria em Integrações.
--
-- Wrappers public.eva_mobipedidos_od_order_api_*, só admin ou c_level (mobipedidos_backoffice_require):
--   overview          status global, liga/desliga da loja, parceiros, credenciais e saúde por credencial
--   set_enabled       liga ou desliga a Order API de uma loja (desligada por padrão)
--   credential_create gera client_id/secret de um app parceiro; o segredo vem só nesta resposta
--   credential_revoke revoga e derruba os tokens
-- A flag de tela eva.integration_mobipedidos_od_order_api nasce desligada.
--
-- Não aplicar em produção sem o dono pedir.
-- Rollback (forward-fix): drop das quatro funções public.eva_mobipedidos_od_order_api_*.
-- dono: Diretoria (admin e c_level) liga e desliga o painel.
-- SECURITY DEFINER (justificativa): as tabelas od_ordering_* são privadas e sem GRANT para authenticated. Cada função passa primeiro por mobipedidos_backoffice_require (admin ou c_level) e tem search_path vazio.
begin;

insert into private.eva_feature_flag_defaults (flag_key, enabled)
values ('eva.integration_mobipedidos_od_order_api', false)
on conflict (flag_key) do nothing;

create function public.eva_mobipedidos_od_order_api_overview(p_restaurant_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_name text;
begin
  perform pedidos_private.mobipedidos_backoffice_require();
  select r.name into v_name from pedidos.restaurants r where r.id = p_restaurant_id;
  if v_name is null then
    raise exception 'MP-BACKOFFICE-404' using errcode = 'P0001';
  end if;
  return jsonb_build_object(
    'generated_at', now(),
    'restaurant', jsonb_build_object('id', p_restaurant_id, 'name', v_name),
    'platform_enabled', pedidos_private.od_ordering_enabled(),
    'store_enabled', pedidos_private.od_ordering_store_enabled(p_restaurant_id),
    'partners', coalesce((
      select jsonb_agg(jsonb_build_object(
        'code', p.code, 'name', p.name, 'kind', p.kind, 'maturity', p.maturity, 'notes', p.notes
      ) order by p.name)
      from pedidos.od_ordering_partners p where p.active
    ), '[]'::jsonb),
    'credentials', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', c.id,
        'partner_code', c.partner_code,
        'partner_name', p.name,
        'label', c.label,
        'environment', c.environment,
        'client_id', c.client_id,
        'secret_mask', 'mpods_••••••••',
        'webhook_url', c.webhook_url,
        'status', c.status,
        'locked', false,
        'created_at', c.created_at,
        'revoked_at', c.revoked_at,
        'last_used_at', c.last_used_at,
        'last_success_at', h.last_success_at,
        'last_error_at', h.last_error_at,
        'last_error_status', h.last_error_status,
        'consecutive_failures', coalesce(h.consecutive_failures, 0)
      ) order by c.created_at desc)
      from pedidos_private.od_ordering_credentials c
      join pedidos.od_ordering_partners p on p.code = c.partner_code
      left join pedidos_private.od_ordering_health h on h.credential_id = c.id
      where c.restaurant_id = p_restaurant_id
    ), '[]'::jsonb)
  );
end;
$$;

create function public.eva_mobipedidos_od_order_api_set_enabled(p_restaurant_id uuid, p_enabled boolean)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant uuid;
begin
  perform pedidos_private.mobipedidos_backoffice_require();
  select r.tenant_id into v_tenant from pedidos.restaurants r where r.id = p_restaurant_id;
  if v_tenant is null or p_enabled is null then
    raise exception 'MP-BACKOFFICE-404' using errcode = 'P0001';
  end if;
  insert into pedidos_private.od_ordering_stores as s (restaurant_id, tenant_id, enabled, updated_by)
  values (p_restaurant_id, v_tenant, p_enabled, pedidos_private.current_user_id())
  on conflict (restaurant_id) do update
    set enabled = excluded.enabled, updated_by = excluded.updated_by, updated_at = now();
  insert into pedidos_private.audit_log (
    tenant_id, restaurant_id, actor_user_id, action, entity_type, entity_id, after_data
  ) values (
    v_tenant, p_restaurant_id, pedidos_private.current_user_id(), 'od_ordering.store.' ||
    case when p_enabled then 'enable' else 'disable' end, 'restaurant', p_restaurant_id,
    jsonb_build_object('enabled', p_enabled)
  );
  return jsonb_build_object('restaurant_id', p_restaurant_id, 'store_enabled', p_enabled);
end;
$$;

create function public.eva_mobipedidos_od_order_api_credential_create(
  p_restaurant_id uuid, p_partner_code text, p_environment text, p_label text, p_webhook_url text
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform pedidos_private.mobipedidos_backoffice_require();
  return pedidos_private.od_ordering_create_credential(
    p_restaurant_id, p_partner_code, p_environment, p_label, p_webhook_url);
end;
$$;

create function public.eva_mobipedidos_od_order_api_credential_revoke(p_credential_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform pedidos_private.mobipedidos_backoffice_require();
  return pedidos_private.od_ordering_revoke_credential(p_credential_id);
end;
$$;

revoke all on function public.eva_mobipedidos_od_order_api_overview(uuid) from public, anon, authenticated, service_role;
grant execute on function public.eva_mobipedidos_od_order_api_overview(uuid) to authenticated;
revoke all on function public.eva_mobipedidos_od_order_api_set_enabled(uuid, boolean) from public, anon, authenticated, service_role;
grant execute on function public.eva_mobipedidos_od_order_api_set_enabled(uuid, boolean) to authenticated;
revoke all on function public.eva_mobipedidos_od_order_api_credential_create(uuid, text, text, text, text) from public, anon, authenticated, service_role;
grant execute on function public.eva_mobipedidos_od_order_api_credential_create(uuid, text, text, text, text) to authenticated;
revoke all on function public.eva_mobipedidos_od_order_api_credential_revoke(uuid) from public, anon, authenticated, service_role;
grant execute on function public.eva_mobipedidos_od_order_api_credential_revoke(uuid) to authenticated;

commit;
