-- Gestão MobiPedidos: aprovar conexão de canal e ler as vendas com falha (20261110250000).
-- Dados sintéticos, desfeitos no fim. Nunca rodar em projeto remoto.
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

create or replace function pg_temp.expect_error(p_sql text, p_code text) returns void
language plpgsql as $$
declare
  v_message text;
begin
  begin
    execute p_sql;
  exception when others then
    get stacked diagnostics v_message = message_text;
    if v_message is distinct from p_code then
      raise exception 'ASSERTION FAILED: expected %, got "%" for: %', p_code, v_message, p_sql;
    end if;
    return;
  end;
  raise exception 'ASSERTION FAILED: expected % but the statement succeeded: %', p_code, p_sql;
end;
$$;

create or replace function pg_temp.login(p_user uuid) returns void
language plpgsql as $$
begin
  perform set_config('request.jwt.claims', json_build_object('sub', p_user, 'role', 'authenticated')::text, true);
  execute 'set local role authenticated';
end;
$$;

create or replace function pg_temp.logout() returns void
language plpgsql as $$
begin
  execute 'reset role';
  perform set_config('request.jwt.claims', '', true);
end;
$$;

insert into auth.users (id, aud, role, email, created_at, updated_at) values
  ('ad000000-0000-4000-8000-000000000001', 'authenticated', 'authenticated', 'ca-admin@example.test', now(), now()),
  ('ad000000-0000-4000-8000-000000000003', 'authenticated', 'authenticated', 'ca-seller@example.test', now(), now());
insert into public.profiles (id, name, active) values
  ('ad000000-0000-4000-8000-000000000001', 'Admin CA', true),
  ('ad000000-0000-4000-8000-000000000003', 'Vendedor CA', true)
on conflict (id) do update set active = excluded.active;
insert into public.user_roles (user_id, role) values
  ('ad000000-0000-4000-8000-000000000001', 'admin'),
  ('ad000000-0000-4000-8000-000000000003', 'seller')
on conflict do nothing;

insert into pedidos.tenants (id, name, slug) values
  ('ad100000-0000-4000-8000-000000000001', 'CA Tenant', 'ca-tenant');
insert into pedidos.restaurants (id, tenant_id, name, slug, status, is_active) values
  ('ad200000-0000-4000-8000-000000000001', 'ad100000-0000-4000-8000-000000000001', 'Canal Alfa', 'ca-alfa', 'active', true);
insert into pedidos.channel_connections (id, tenant_id, restaurant_id, channel_code, status, external_merchant_id, last_error) values
  ('ad300000-0000-4000-8000-000000000001', 'ad100000-0000-4000-8000-000000000001',
   'ad200000-0000-4000-8000-000000000001', 'ifood', 'pending_approval', 'merchant-ca', 'texto cru do canal'),
  ('ad300000-0000-4000-8000-000000000002', 'ad100000-0000-4000-8000-000000000001',
   'ad200000-0000-4000-8000-000000000001', '99food', 'pending_approval', 'merchant-99', null);

do $$
declare
  v_conn uuid := 'ad300000-0000-4000-8000-000000000001';
  v_other uuid := 'ad300000-0000-4000-8000-000000000002';
  v_store uuid := 'ad200000-0000-4000-8000-000000000001';
  v_admin uuid := 'ad000000-0000-4000-8000-000000000001';
  v_seller uuid := 'ad000000-0000-4000-8000-000000000003';
  v_result jsonb;
begin
  -- Papel sem backoffice: recusa antes de tudo, inclusive antes de olhar a evidência.
  perform pg_temp.login(v_seller);
  perform pg_temp.expect_error(format('select public.eva_mobipedidos_backoffice_channel_approve(%L, %L, %L)',
    v_conn, 'print do portal', 'merchant-ca'), 'MP-BACKOFFICE-403');
  perform pg_temp.expect_error(format('select public.eva_mobipedidos_backoffice_channel_approve(%L, %L, %L)',
    v_conn, '', 'merchant-ca'), 'MP-BACKOFFICE-403');
  perform pg_temp.expect_error(format('select public.eva_mobipedidos_backoffice_store_channel_connections(%L)', v_store),
    'MP-BACKOFFICE-403');
  perform pg_temp.expect_error('select public.eva_mobipedidos_backoffice_failed_sales()', 'MP-BACKOFFICE-403');
  perform pg_temp.logout();
  perform pg_temp.ok((select status = 'pending_approval' from pedidos.channel_connections where id = v_conn),
    'recusa não muda a conexão');

  -- Grants: anon e service_role fora; a função interna segue só de service_role.
  perform pg_temp.ok(not has_function_privilege('anon', 'public.eva_mobipedidos_backoffice_channel_approve(uuid,text,text)', 'EXECUTE'), 'anon não aprova');
  perform pg_temp.ok(not has_function_privilege('service_role', 'public.eva_mobipedidos_backoffice_channel_approve(uuid,text,text)', 'EXECUTE'), 'service_role não usa o wrapper');
  perform pg_temp.ok(has_function_privilege('authenticated', 'public.eva_mobipedidos_backoffice_channel_approve(uuid,text,text)', 'EXECUTE'), 'authenticated chega ao wrapper');
  perform pg_temp.ok(not has_function_privilege('anon', 'public.eva_mobipedidos_backoffice_store_channel_connections(uuid)', 'EXECUTE'), 'anon não lê conexões');
  perform pg_temp.ok(not has_function_privilege('anon', 'public.eva_mobipedidos_backoffice_failed_sales(integer)', 'EXECUTE'), 'anon não lê vendas com falha');
  perform pg_temp.ok(not has_function_privilege('authenticated', 'pedidos.mobipedidos_channel_approve_connection(uuid,text)', 'EXECUTE'), 'função interna segue fechada');

  perform pg_temp.login(v_admin);
  v_result := public.eva_mobipedidos_backoffice_store_channel_connections(v_store);
  perform pg_temp.ok(jsonb_array_length(v_result -> 'items') = 2, 'lê as conexões da loja');
  perform pg_temp.ok(not (v_result::text like '%texto cru%'), 'erro cru do canal não sai');
  perform pg_temp.expect_error(format('select public.eva_mobipedidos_backoffice_store_channel_connections(%L)',
    'ad200000-0000-4000-8000-0000000000ff'), 'MP-BACKOFFICE-404');

  perform pg_temp.expect_error(format('select public.eva_mobipedidos_backoffice_channel_approve(%L, %L, %L)',
    v_conn, ' abc ', 'merchant-ca'), 'MP-CHANNEL-400-EVIDENCE');
  perform pg_temp.expect_error(format('select public.eva_mobipedidos_backoffice_channel_approve(%L, %L, %L)',
    v_conn, repeat('x', 201), 'merchant-ca'), 'MP-CHANNEL-400-EVIDENCE');
  perform pg_temp.expect_error(format('select public.eva_mobipedidos_backoffice_channel_approve(%L, %L, %L)',
    'ad300000-0000-4000-8000-0000000000ff', 'print do portal', 'merchant-ca'), 'MP-CHANNEL-404-CONNECTION');
  -- O lojista trocou o merchant depois que a tela abriu: a evidência era do anterior.
  perform pg_temp.expect_error(format('select public.eva_mobipedidos_backoffice_channel_approve(%L, %L, %L)',
    v_conn, 'print do portal', 'merchant-antigo'), 'MP-CHANNEL-409-MERCHANT_CHANGED');

  v_result := public.eva_mobipedidos_backoffice_channel_approve(v_conn, '  print do portal  ', 'merchant-ca');
  perform pg_temp.ok(v_result ->> 'status' = 'sandbox', 'aprovação devolve sandbox');
  perform pg_temp.expect_error(format('select public.eva_mobipedidos_backoffice_channel_approve(%L, %L, %L)',
    v_conn, 'print do portal', 'merchant-ca'), 'MP-CHANNEL-404-CONNECTION');
  perform pg_temp.logout();

  perform pg_temp.ok((select status = 'sandbox' from pedidos.channel_connections where id = v_conn), 'conexão aprovada vai para sandbox');
  perform pg_temp.ok((select status = 'pending_approval' from pedidos.channel_connections where id = v_other), 'a outra conexão segue pendente');
  perform pg_temp.ok((select count(*) = 1 and bool_and(a.actor_user_id = v_admin)
      and bool_and(a.after_data ->> 'evidence' = 'print do portal') and bool_and(a.restaurant_id = v_store)
    from pedidos_private.audit_log a where a.entity_id = v_conn and a.action = 'channel.approve'),
    'auditoria com o usuário logado e a evidência limpa');
end;
$$;

-- Vendas com falha: uma reprocessável, uma com o cancelamento já pego pelo worker, uma fora de FAILED.
insert into public.crm_empresas (id, name, slug) values
  ('ad400000-0000-4000-8000-000000000001', 'Vendedora CA', 'ca-vendedora') on conflict do nothing;

do $$
declare
  v_empresa uuid := 'ad400000-0000-4000-8000-000000000001';
  v_product uuid := (select id from public.eva_products where code = 'MOBIPEDIDOS');
  v_plan uuid := (select id from public.eva_product_plans where product_id = v_product and code = 'COMPLETO');
  v_admin uuid := 'ad000000-0000-4000-8000-000000000001';
  v_items jsonb;
  v_case record;
begin
  for v_case in select * from (values
    ('ad500000-0000-4000-8000-000000000001'::uuid, 'ad600000-0000-4000-8000-000000000001'::uuid, 'FAILED', 'REQUESTED', 0, 'Loja Boa', 'cliente.boa@example.test'),
    ('ad500000-0000-4000-8000-000000000002'::uuid, 'ad600000-0000-4000-8000-000000000002'::uuid, 'FAILED', 'REQUESTED', 1, 'Loja Fechada', 'cliente.fechada@example.test'),
    ('ad500000-0000-4000-8000-000000000003'::uuid, 'ad600000-0000-4000-8000-000000000003'::uuid, 'PAID', 'NONE', 0, 'Loja Paga', 'cliente.paga@example.test')
  ) t(sale_id, sub_id, sale_status, cancel_status, cancel_attempts, store_name, email) loop
    insert into private.eva_product_sales (id, empresa_id, product_id, plan_id, plan_code, source, status, valid_until,
      store_name, customer_email, provision_error_code, provision_attempts)
    values (v_case.sale_id, v_empresa, v_product, v_plan, 'COMPLETO', 'SELF_SERVICE', 'OPEN', current_date + 7,
      v_case.store_name, v_case.email, 'email_in_use', 2);
    insert into private.eva_product_subscriptions (id, empresa_id, product_id, product_code, plan_id, plan_code, actor_user_id,
      idempotency_key, external_reference, amount_cents, first_due_date, customer_legal_name, customer_document, customer_phone,
      status, cancel_status, cancel_attempts, sale_id)
    values (v_case.sub_id, v_empresa, v_product, 'MOBIPEDIDOS', v_plan, 'COMPLETO', v_admin, gen_random_uuid(),
      'EVA-MP-' || replace(v_case.sub_id::text, '-', ''), 9900, current_date, 'Cliente CA', '12345678901', '11999990000',
      'CREATED', v_case.cancel_status, v_case.cancel_attempts, v_case.sale_id);
    update private.eva_product_sales set subscription_id = v_case.sub_id, status = v_case.sale_status,
      accepted_at = now(), terms_version = '2026-11' where id = v_case.sale_id;
  end loop;

  perform pg_temp.login(v_admin);
  v_items := public.eva_mobipedidos_backoffice_failed_sales() -> 'items';
  perform pg_temp.logout();

  perform pg_temp.ok(jsonb_array_length(v_items) = 2, 'só venda FAILED aparece');
  perform pg_temp.ok(not (v_items::text like '%cliente.boa%') and not (v_items::text like '%cliente.fechada%'), 'e-mail inteiro não sai');
  perform pg_temp.ok((select i ->> 'email_hint' = 'c***@example.test' and (i ->> 'can_reprocess')::boolean
      and i ->> 'error_code' = 'email_in_use'
    from jsonb_array_elements(v_items) i where i ->> 'store_name' = 'Loja Boa'), 'venda reprocessável vem mascarada');
  perform pg_temp.ok((select not (i ->> 'can_reprocess')::boolean
    from jsonb_array_elements(v_items) i where i ->> 'store_name' = 'Loja Fechada'), 'cancelamento em curso fecha o reprocesso');
end;
$$;

select pass('aprovação de canal e leitura de vendas com falha da Gestão');
select * from finish();
rollback;
