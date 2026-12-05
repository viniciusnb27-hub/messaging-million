-- MobiPedidos x Open Delivery Logistics (frente F3): saúde por loja e provedor + RPC de status do card
-- "Entregadores parceiros" (Integrações do portal C-Level). Faixa 20261110870000..689999. Nasce desligado.
-- Não aplicar em produção sem o dono pedir.
--
-- * pedidos_private.delivery_provider_health: último sucesso, último erro, código e falhas seguidas, por loja e
--   provedor. Só o service role escreve (pela edge); o alerta de canal caído da EVA lê esta tabela.
-- * pedidos.mobipedidos_od_logistics_status: dono, admin ou gerente da loja veem o estado, com o client_id
--   mascarado. O segredo e o token do gatilho nunca saem do cofre.
-- * Flag pedidos_private.runtime_flags 'eva.integration_mobipedidos_logistica' (falsa): liga o card.
--
-- SECURITY DEFINER (justificativa): a tabela é privada e o cofre só abre por funções; a record_* roda só para
-- service_role (od_require_service) e a status checa o papel da loja dentro da função. Sem anon/public.
-- padrao-eva: nome-livre prolonga as funções od_* e mobipedidos_od_* das migrations anteriores do módulo.
--
-- Rollback (SQL): drop function pedidos.mobipedidos_od_logistics_status(uuid);
-- drop function pedidos.od_service_record_provider_health(uuid, text, boolean, text);
-- drop table pedidos_private.delivery_provider_health; delete da flag.
begin;

insert into pedidos_private.runtime_flags (key, enabled, value)
values ('eva.integration_mobipedidos_logistica', false, '{}'::jsonb)
on conflict (key) do nothing;

create table if not exists pedidos_private.delivery_provider_health (
  restaurant_id uuid not null references pedidos.restaurants (id) on delete cascade,
  provider text not null check (provider in ('freemobi', 'foody', 'husky', 'machine', 'pickngo', 'mottu')),
  last_success_at timestamptz,
  last_error_at timestamptz,
  last_error_code text,
  consecutive_failures integer not null default 0 check (consecutive_failures >= 0),
  updated_at timestamptz not null default now(),
  primary key (restaurant_id, provider)
);
alter table pedidos_private.delivery_provider_health enable row level security;
revoke all on pedidos_private.delivery_provider_health from public, anon, authenticated;
create policy delivery_provider_health_deny on pedidos_private.delivery_provider_health using (false);

create or replace function pedidos.od_service_record_provider_health(
  p_restaurant_id uuid, p_provider text, p_ok boolean, p_error_code text
) returns void
language plpgsql security definer set search_path = ''
as $$
begin
  perform pedidos_private.od_require_service();
  if p_restaurant_id is null or p_ok is null
    or p_provider is null or p_provider not in ('freemobi', 'foody', 'husky', 'machine', 'pickngo', 'mottu') then
    raise exception 'MP-DELIVERY-400-PAYLOAD' using errcode = 'P0001';
  end if;
  insert into pedidos_private.delivery_provider_health as h (
    restaurant_id, provider, last_success_at, last_error_at, last_error_code, consecutive_failures
  ) values (
    p_restaurant_id, p_provider,
    case when p_ok then now() end,
    case when p_ok then null else now() end,
    case when p_ok then null else left(coalesce(p_error_code, 'ERROR'), 80) end,
    case when p_ok then 0 else 1 end
  )
  on conflict (restaurant_id, provider) do update set
    last_success_at = case when p_ok then now() else h.last_success_at end,
    last_error_at = case when p_ok then h.last_error_at else now() end,
    last_error_code = case when p_ok then h.last_error_code else left(coalesce(p_error_code, 'ERROR'), 80) end,
    consecutive_failures = case when p_ok then 0 else h.consecutive_failures + 1 end,
    updated_at = now();
end;
$$;

create or replace function pedidos.mobipedidos_od_logistics_status(p_restaurant_id uuid)
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_selected text;
  v_profile_enabled boolean;
  v_providers jsonb;
begin
  if pedidos_private.current_user_id() is null
    or not pedidos_private.has_restaurant_role(p_restaurant_id,
      array['merchant_owner','merchant_admin','manager']::pedidos.membership_role[]) then
    raise exception 'MP-DELIVERY-403-FORBIDDEN' using errcode = 'P0001';
  end if;
  select p.provider, p.enabled into v_selected, v_profile_enabled
  from pedidos.delivery_profiles p where p.restaurant_id = p_restaurant_id;

  select coalesce(jsonb_agg(x.item order by x.ord), '[]'::jsonb) into v_providers
  from (
    select t.ord, jsonb_build_object(
      'provider', t.provider,
      'selected', t.provider = v_selected,
      'flag_enabled', case when t.provider = 'freemobi' then true else coalesce((
        select f.enabled from pedidos_private.runtime_flags f where f.key = t.provider || '_delivery_enabled'), false) end,
      'has_credentials', pedidos_private.channel_secret_has(p_restaurant_id, t.provider, 'client_secret'),
      -- Lê o cofre direto: channel_secret_get exige o papel service_role, e aqui o chamador é o dono da loja.
      'client_id_masked', (
        select left(ds.decrypted_secret, 2) || '****'
        from vault.decrypted_secrets ds
        where ds.name = pedidos_private.channel_secret_name(p_restaurant_id, t.provider, 'client_id')),
      'has_webhook_token', pedidos_private.channel_secret_has(p_restaurant_id, t.provider, 'webhook_token'),
      'last_success_at', h.last_success_at,
      'last_error_at', h.last_error_at,
      'last_error_code', h.last_error_code,
      'consecutive_failures', coalesce(h.consecutive_failures, 0)
    ) as item
    from unnest(array['freemobi', 'foody', 'husky', 'machine', 'pickngo', 'mottu']) with ordinality as t(provider, ord)
    left join pedidos_private.delivery_provider_health h
      on h.restaurant_id = p_restaurant_id and h.provider = t.provider
  ) x;

  return jsonb_build_object(
    'integration_enabled', coalesce((select f.enabled from pedidos_private.runtime_flags f
      where f.key = 'eva.integration_mobipedidos_logistica'), false),
    'module_enabled', coalesce((select f.enabled from pedidos_private.runtime_flags f
      where f.key = 'od_logistics_enabled'), false),
    'selected_provider', v_selected,
    'profile_enabled', coalesce(v_profile_enabled, false),
    'providers', v_providers
  );
end;
$$;

revoke all on function pedidos.od_service_record_provider_health(uuid, text, boolean, text) from public, anon, authenticated;
grant execute on function pedidos.od_service_record_provider_health(uuid, text, boolean, text) to service_role;
revoke all on function pedidos.mobipedidos_od_logistics_status(uuid) from public, anon, authenticated;
grant execute on function pedidos.mobipedidos_od_logistics_status(uuid) to authenticated, service_role;

commit;
