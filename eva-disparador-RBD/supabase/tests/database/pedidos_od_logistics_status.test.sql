-- MobiPedidos x Open Delivery Logistics: saúde por provedor e RPC de status do card (frente F3).
-- Roda no banco local (`supabase db reset`), dados sintéticos, tudo em rollback. Nunca contra projeto remoto.
begin;
create extension if not exists pgtap with schema extensions;
select plan(1);

create or replace function pg_temp.ok(p_value boolean, p_message text) returns void
language plpgsql as $$
begin
  if p_value is distinct from true then
    raise exception 'ASSERTION FAILED: %', p_message;
  end if;
end;
$$;

create or replace function pg_temp.expect_denied(p_sql text) returns void
language plpgsql as $$
begin
  begin
    execute p_sql;
  exception when others then
    return;
  end;
  raise exception 'ASSERTION FAILED: expected an error but the statement succeeded: %', p_sql;
end;
$$;

create or replace function pg_temp.login(p_user uuid) returns void
language plpgsql as $$
begin
  perform set_config('request.jwt.claims', json_build_object('sub', p_user, 'role', 'authenticated')::text, true);
  execute 'set local role authenticated';
end;
$$;

create or replace function pg_temp.as_service() returns void
language plpgsql as $$
begin
  perform set_config('request.jwt.claims', json_build_object('role', 'service_role')::text, true);
  execute 'set local role service_role';
end;
$$;

create or replace function pg_temp.logout() returns void
language plpgsql as $$
begin
  execute 'reset role';
  perform set_config('request.jwt.claims', '', true);
end;
$$;

insert into pedidos.tenants (id, name, slug) values
  ('b6000000-0000-4000-8000-000000000001', 'ST Tenant Alpha', 'st-tenant-alpha'),
  ('b6000000-0000-4000-8000-000000000002', 'ST Tenant Beta', 'st-tenant-beta');
insert into pedidos.restaurants (id, tenant_id, name, slug) values
  ('b6100000-0000-4000-8000-000000000001', 'b6000000-0000-4000-8000-000000000001', 'ST Alpha', 'st-alpha'),
  ('b6100000-0000-4000-8000-000000000002', 'b6000000-0000-4000-8000-000000000002', 'ST Beta', 'st-beta');
insert into pedidos.memberships (tenant_id, restaurant_id, user_id, role) values
  ('b6000000-0000-4000-8000-000000000001', 'b6100000-0000-4000-8000-000000000001', 'b6900000-0000-4000-8000-000000000001', 'merchant_owner'),
  ('b6000000-0000-4000-8000-000000000001', 'b6100000-0000-4000-8000-000000000001', 'b6900000-0000-4000-8000-000000000002', 'kitchen'),
  ('b6000000-0000-4000-8000-000000000002', 'b6100000-0000-4000-8000-000000000002', 'b6900000-0000-4000-8000-000000000003', 'merchant_owner');


do $$
declare
  c_alpha constant uuid := 'b6100000-0000-4000-8000-000000000001';
  c_beta constant uuid := 'b6100000-0000-4000-8000-000000000002';
  c_owner constant uuid := 'b6900000-0000-4000-8000-000000000001';
  c_kitchen constant uuid := 'b6900000-0000-4000-8000-000000000002';
  c_owner_b constant uuid := 'b6900000-0000-4000-8000-000000000003';
  v_status jsonb;
  v_husky jsonb;
  v_rot jsonb;
begin
  perform pg_temp.ok((select enabled from pedidos_private.runtime_flags where key = 'eva.integration_mobipedidos_logistica') = false, 'flag do card nasce desligada');
  perform pg_temp.ok((select count(*) from pedidos_private.runtime_flags
    where key in ('husky_delivery_enabled', 'machine_delivery_enabled', 'pickngo_delivery_enabled', 'mottu_delivery_enabled')
      and enabled = false) = 4, 'flags dos 4 parceiros nascem desligadas');

  -- Tabela de saúde: fechada para authenticated; só o service role grava.
  perform pg_temp.login(c_owner);
  perform pg_temp.expect_denied('select * from pedidos_private.delivery_provider_health');
  perform pg_temp.expect_denied(format('select pedidos.od_service_record_provider_health(%L, %L, true, null)', c_alpha, 'husky'));
  perform pg_temp.logout();

  -- Falhas seguidas contam e o sucesso zera.
  perform pg_temp.as_service();
  perform pedidos.od_service_record_provider_health(c_alpha, 'husky', true, null);
  perform pedidos.od_service_record_provider_health(c_alpha, 'husky', false, 'UNAVAILABLE');
  perform pedidos.od_service_record_provider_health(c_alpha, 'husky', false, 'AUTH');
  perform pg_temp.logout();
  perform pg_temp.ok((select consecutive_failures from pedidos_private.delivery_provider_health where restaurant_id = c_alpha and provider = 'husky') = 2, 'duas falhas seguidas');
  perform pg_temp.as_service();
  perform pedidos.od_service_record_provider_health(c_alpha, 'husky', true, null);
  perform pg_temp.logout();
  perform pg_temp.ok((select consecutive_failures from pedidos_private.delivery_provider_health where restaurant_id = c_alpha and provider = 'husky') = 0, 'sucesso zera as falhas');
  perform pg_temp.ok((select last_error_code from pedidos_private.delivery_provider_health where restaurant_id = c_alpha and provider = 'husky') = 'AUTH', 'guarda o último código de erro');
  perform pg_temp.as_service();
  perform pg_temp.expect_denied(format('select pedidos.od_service_record_provider_health(%L, %L, true, null)', c_alpha, 'ifood'));
  perform pedidos.od_service_put_provider_credentials(c_alpha, 'husky', 'husky-client-id', 'segredo-husky-xyz-123', 'abcdef0123456789abcdef');
  perform pg_temp.logout();

  -- Rotação do token do gatilho: o anterior fica guardado com prazo; só o service role rotaciona.
  perform pg_temp.as_service();
  perform pedidos.od_service_put_provider_credentials(c_alpha, 'foody', 'foody-client-id', 'segredo-foody-xyz-123', 'aaaaaaaaaaaaaaaaaaaa');
  v_rot := pedidos.od_service_rotate_webhook_token(c_alpha, 'foody', 'bbbbbbbbbbbbbbbbbbbb', 3600);
  perform pg_temp.expect_denied(format('select pedidos.od_service_rotate_webhook_token(%L, %L, %L, 60)', c_alpha, 'freemobi', 'cccccccccccccccccccc'));
  perform pg_temp.logout();
  perform pg_temp.ok(v_rot ->> 'webhook_token' = 'bbbbbbbbbbbbbbbbbbbb' and (v_rot ->> 'previous_valid_until') is not null, 'rotação devolve o token novo e o fim da janela');
  perform pg_temp.ok((select ds.decrypted_secret from vault.decrypted_secrets ds where ds.name = pedidos_private.channel_secret_name(c_alpha, 'foody', 'webhook_token')) = 'bbbbbbbbbbbbbbbbbbbb'
    and (select ds.decrypted_secret from vault.decrypted_secrets ds where ds.name = pedidos_private.channel_secret_name(c_alpha, 'foody', 'webhook_token_prev')) = 'aaaaaaaaaaaaaaaaaaaa'
    and (select ds.decrypted_secret from vault.decrypted_secrets ds where ds.name = pedidos_private.channel_secret_name(c_alpha, 'foody', 'webhook_token_prev_until'))::timestamptz > now(), 'o token anterior segue guardado com prazo');
  perform pg_temp.login(c_owner);
  perform pg_temp.expect_denied(format('select pedidos.od_service_rotate_webhook_token(%L, %L, %L, 60)', c_alpha, 'foody', 'cccccccccccccccccccc'));
  perform pg_temp.logout();

  -- Status: dono vê; cozinha e dono de outra loja não.
  perform pg_temp.login(c_owner);
  v_status := pedidos.mobipedidos_od_logistics_status(c_alpha);
  perform pg_temp.logout();
  perform pg_temp.ok(jsonb_array_length(v_status -> 'providers') = 6, 'seis provedores no status');
  select p into v_husky from jsonb_array_elements(v_status -> 'providers') p where p ->> 'provider' = 'husky';
  perform pg_temp.ok((v_husky ->> 'has_credentials')::boolean and (v_husky ->> 'client_id_masked') = 'hu****', 'client_id mascarado');
  perform pg_temp.ok(v_status::text !~ 'segredo-husky' and v_status::text !~ 'abcdef0123456789' and v_status::text !~ 'husky-client-id', 'status não vaza segredo, token nem client_id inteiro');
  perform pg_temp.ok((v_husky ->> 'last_success_at') is not null and (v_husky ->> 'consecutive_failures')::int = 0, 'status traz a saúde');
  perform pg_temp.ok((v_status ->> 'integration_enabled')::boolean = false, 'status reflete a flag desligada');

  perform pg_temp.login(c_kitchen);
  perform pg_temp.expect_denied(format('select pedidos.mobipedidos_od_logistics_status(%L)', c_alpha));
  perform pg_temp.logout();
  perform pg_temp.login(c_owner_b);
  perform pg_temp.expect_denied(format('select pedidos.mobipedidos_od_logistics_status(%L)', c_alpha));
  v_status := pedidos.mobipedidos_od_logistics_status(c_beta);
  perform pg_temp.logout();
  perform pg_temp.ok((select bool_and(not (p ->> 'has_credentials')::boolean) from jsonb_array_elements(v_status -> 'providers') p), 'outra loja não enxerga credencial alheia');
end;
$$;

select ok(true, 'pedidos_od_logistics_status: saúde por provedor e status mascarado');
select * from finish();
rollback;
