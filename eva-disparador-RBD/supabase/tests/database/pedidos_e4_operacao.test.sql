-- MobiPedidos E4: log de erro do SPA, rate limit compartilhado, exclusão e retenção de PII.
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

create or replace function pg_temp.as_user(p_user uuid) returns void
language plpgsql as $$
begin
  perform set_config('request.jwt.claims', json_build_object('sub', p_user, 'role', 'authenticated')::text, true);
  execute 'set local role authenticated';
end;
$$;

create or replace function pg_temp.as_admin() returns void
language plpgsql as $$
begin
  execute 'reset role';
  perform set_config('request.jwt.claims', '', true);
end;
$$;

insert into pedidos.tenants (id, name, slug) values
  ('a7000000-0000-4000-8000-000000000001', 'E4 Tenant', 'e4-tenant');
insert into pedidos.restaurants (id, tenant_id, name, slug) values
  ('a7100000-0000-4000-8000-000000000001', 'a7000000-0000-4000-8000-000000000001', 'E4 Loja', 'e4-loja');
insert into pedidos.memberships (tenant_id, restaurant_id, user_id, role) values
  ('a7000000-0000-4000-8000-000000000001', 'a7100000-0000-4000-8000-000000000001', 'a7900000-0000-4000-8000-000000000001', 'merchant_owner'),
  ('a7000000-0000-4000-8000-000000000001', 'a7100000-0000-4000-8000-000000000001', 'a7900000-0000-4000-8000-000000000002', 'manager');
insert into pedidos.customers (id, tenant_id, restaurant_id, display_name, phone_last4) values
  ('a7200000-0000-4000-8000-000000000001', 'a7000000-0000-4000-8000-000000000001', 'a7100000-0000-4000-8000-000000000001', 'Maria Sintetica', '4321');
insert into pedidos.customer_addresses (tenant_id, restaurant_id, customer_id, street, number, postal_code) values
  ('a7000000-0000-4000-8000-000000000001', 'a7100000-0000-4000-8000-000000000001', 'a7200000-0000-4000-8000-000000000001', 'Rua Sintetica', '10', '01001-000');
set local role service_role;
select pedidos.mobipedidos_publish_menu('a7100000-0000-4000-8000-000000000001',
  '{"categories": [{"name": "Lanches", "products": [{"name": "X", "price_cents": 1000}]}]}'::jsonb);
reset role;

insert into pedidos.orders (id, tenant_id, restaurant_id, menu_version_id, customer_id, tracking_token_hash, order_number,
  status, order_type, payment_method, subtotal_cents, total_cents, customer_display_name, delivery_address, notes)
select 'a7300000-0000-4000-8000-000000000001', 'a7000000-0000-4000-8000-000000000001', 'a7100000-0000-4000-8000-000000000001',
  mv.id, 'a7200000-0000-4000-8000-000000000001', 'e4-hash-0001', '1', 'new', 'delivery', 'cash', 5000, 5000,
  'Maria Sintetica', '{"street":"Rua Sintetica"}'::jsonb, 'portao azul'
from pedidos.menu_versions mv
where mv.restaurant_id = 'a7100000-0000-4000-8000-000000000001' and mv.status = 'published'
limit 1;

do $$
declare
  c_store constant uuid := 'a7100000-0000-4000-8000-000000000001';
  c_order constant uuid := 'a7300000-0000-4000-8000-000000000001';
  c_owner constant uuid := 'a7900000-0000-4000-8000-000000000001';
  c_manager constant uuid := 'a7900000-0000-4000-8000-000000000002';
  v jsonb;
  v_total bigint;
begin
  -- Rate limit compartilhado: o terceiro acerto na janela é recusado; entrada inválida falha.
  v := pedidos.mobipedidos_rate_limit_hit('e4:ip:1', 2, 60);
  perform pg_temp.ok((v ->> 'allowed')::boolean, 'primeiro acerto passa');
  v := pedidos.mobipedidos_rate_limit_hit('e4:ip:1', 2, 60);
  perform pg_temp.ok((v ->> 'allowed')::boolean, 'segundo acerto passa');
  v := pedidos.mobipedidos_rate_limit_hit('e4:ip:1', 2, 60);
  perform pg_temp.ok(not (v ->> 'allowed')::boolean and (v ->> 'retry_after_seconds')::int >= 1, 'terceiro acerto é recusado com retry');
  perform pg_temp.ok((pedidos.mobipedidos_rate_limit_hit('e4:ip:2', 2, 60) ->> 'allowed')::boolean, 'outra chave tem balde próprio');
  perform pg_temp.expect_error($q$select pedidos.mobipedidos_rate_limit_hit('', 2, 60)$q$, 'MP-RATE-400-PAYLOAD');
  perform pg_temp.expect_error($q$select pedidos.mobipedidos_rate_limit_hit('k', 0, 60)$q$, 'MP-RATE-400-PAYLOAD');
  perform pg_temp.ok(not has_function_privilege('authenticated', 'pedidos.mobipedidos_rate_limit_hit(text, integer, integer)', 'EXECUTE')
    and not has_function_privilege('anon', 'pedidos.mobipedidos_rate_limit_hit(text, integer, integer)', 'EXECUTE')
    and has_function_privilege('service_role', 'pedidos.mobipedidos_rate_limit_hit(text, integer, integer)', 'EXECUTE'),
    'rate limit só para service_role');

  -- Log de erro do SPA: grava uma vez, repetição vira deduplicada, origem inválida falha.
  v := pedidos.mobipedidos_log_client_error('boom', 'stack', '/ops/orders', 'window', 'abc123');
  perform pg_temp.ok((v ->> 'logged')::boolean, 'erro novo é gravado');
  v := pedidos.mobipedidos_log_client_error('boom', 'stack', '/ops/orders', 'window', 'abc123');
  perform pg_temp.ok(not (v ->> 'logged')::boolean and (v ->> 'deduplicated')::boolean, 'repetição na hora é deduplicada');
  perform pg_temp.expect_error($q$select pedidos.mobipedidos_log_client_error('x', null, '/', 'outro', null)$q$, 'MP-CLIENT-400-PAYLOAD');
  perform pg_temp.ok(not has_function_privilege('authenticated', 'pedidos.mobipedidos_log_client_error(text, text, text, text, text)', 'EXECUTE'),
    'log de erro fechado para o navegador');

  -- Exclusão de PII sob pedido: papel, pedido em andamento, anonimização sem tocar em valores.
  perform pg_temp.as_user(c_manager);
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_erase_customer_data(%L, %L)', c_store, c_order), 'MP-PRIVACY-403-FORBIDDEN');
  perform pg_temp.as_user(c_owner);
  perform pg_temp.expect_error(format('select pedidos.mobipedidos_erase_customer_data(%L, %L)', c_store, c_order), 'MP-PRIVACY-409-OPEN_ORDER');
  perform pg_temp.as_admin();
  update pedidos.orders set status = 'completed' where id = c_order;
  perform pg_temp.as_user(c_owner);
  v := pedidos.mobipedidos_erase_customer_data(c_store, c_order);
  perform pg_temp.as_admin();
  perform pg_temp.ok((v ->> 'orders')::int = 1 and (v ->> 'addresses')::int = 1, 'conta o que anonimizou');
  perform pg_temp.ok((select customer_display_name = 'Cliente removido' and notes is null
      and delivery_address = '{"anonymized":true}'::jsonb from pedidos.orders where id = c_order), 'pedido anonimizado');
  perform pg_temp.ok((select display_name = 'Cliente removido' and phone_last4 is null
      from pedidos.customers where id = 'a7200000-0000-4000-8000-000000000001'), 'cliente anonimizado');
  perform pg_temp.ok(not exists (select 1 from pedidos.customer_addresses where customer_id = 'a7200000-0000-4000-8000-000000000001'),
    'endereços salvos apagados');
  select total_cents into v_total from pedidos.orders where id = c_order;
  perform pg_temp.ok(v_total = 5000, 'valor do pedido intacto');
  perform pg_temp.ok(exists (select 1 from pedidos_private.audit_log
    where action = 'customer_pii_anonymized' and after_data ->> 'reason' = 'erasure_request' and after_data::text !~ 'Maria'),
    'auditoria sem PII');

  -- Retenção: desligada pula; ligada só age no cliente parado há mais que o prazo.
  perform pg_temp.ok((pedidos.mobipedidos_pii_retention_run(10) ->> 'skipped')::boolean, 'flag desligada não anonimiza');
  perform pg_temp.ok(not has_function_privilege('authenticated', 'pedidos.mobipedidos_pii_retention_run(integer)', 'EXECUTE'),
    'retenção só para service_role');

  update pedidos.customers set display_name = 'Joao Sintetico', phone_last4 = '9999' where id = 'a7200000-0000-4000-8000-000000000001';
  update pedidos.orders set customer_display_name = 'Joao Sintetico', notes = 'obs' where id = c_order;
  update pedidos_private.runtime_flags set enabled = true, value = '{"days": 30}' where key = 'pii_retention';

  -- Pedido recente: nada acontece.
  perform pg_temp.ok((pedidos.mobipedidos_pii_retention_run(10) ->> 'customers')::int = 0, 'dentro do prazo não anonimiza');

  -- Pedido antigo: o gatilho de updated_at é pulado só para recuar a data.
  set local session_replication_role = replica;
  update pedidos.orders set updated_at = now() - interval '40 days' where id = c_order;
  set local session_replication_role = origin;
  v := pedidos.mobipedidos_pii_retention_run(10);
  perform pg_temp.ok((v ->> 'customers')::int = 1, 'fora do prazo anonimiza o cliente');
  perform pg_temp.ok((select customer_display_name = 'Cliente removido' from pedidos.orders where id = c_order), 'pedido antigo anonimizado');
  perform pg_temp.ok((pedidos.mobipedidos_pii_retention_run(10) ->> 'customers')::int = 0, 'segunda rodada é idempotente');

  update pedidos_private.runtime_flags set value = '{"days": 5}' where key = 'pii_retention';
  perform pg_temp.ok((pedidos.mobipedidos_pii_retention_run(10) ->> 'skipped')::boolean, 'prazo fora de 30 a 3650 pula');
end;
$$;

select pass('E4: log de erro, rate limit compartilhado, exclusão e retenção de PII');
select * from finish();
rollback;
