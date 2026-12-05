-- MobiPedidos: parceiros e comissão da IA de cardápio (migration 20261110501500).
-- Flag desligada (fail closed), vínculo por código, autoindicação, ledger idempotente por evento,
-- produto excluído, estorno, relatórios (próprio parceiro e backoffice) e grants.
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

-- ---------------------------------------------------------------------------
-- Fixtures
-- ---------------------------------------------------------------------------
insert into auth.users (id, aud, role, email, created_at, updated_at) values
  ('c8a00000-0000-4000-8000-000000000001', 'authenticated', 'authenticated', 'pt-admin@example.test', now(), now()),
  ('c8a00000-0000-4000-8000-000000000002', 'authenticated', 'authenticated', 'pt-partner@example.test', now(), now()),
  ('c8a00000-0000-4000-8000-000000000003', 'authenticated', 'authenticated', 'pt-other@example.test', now(), now());
insert into public.profiles (id, name, active) values
  ('c8a00000-0000-4000-8000-000000000001', 'Admin PT', true),
  ('c8a00000-0000-4000-8000-000000000002', 'Parceiro PT', true),
  ('c8a00000-0000-4000-8000-000000000003', 'Outro PT', true)
on conflict (id) do update set active = excluded.active;
insert into public.user_roles (user_id, role) values
  ('c8a00000-0000-4000-8000-000000000001', 'admin')
on conflict do nothing;

insert into pedidos.tenants (id, name, slug) values
  ('c8000000-0000-4000-8000-000000000001', 'PT Tenant', 'pt-tenant');
insert into pedidos.restaurants (id, tenant_id, name, slug) values
  ('c8100000-0000-4000-8000-000000000001', 'c8000000-0000-4000-8000-000000000001', 'PT Loja A', 'pt-loja-a'),
  ('c8100000-0000-4000-8000-000000000002', 'c8000000-0000-4000-8000-000000000001', 'PT Loja B', 'pt-loja-b'),
  ('c8100000-0000-4000-8000-000000000003', 'c8000000-0000-4000-8000-000000000001', 'PT Loja do Parceiro', 'pt-loja-parceiro');
insert into pedidos.memberships (tenant_id, restaurant_id, user_id, role) values
  ('c8000000-0000-4000-8000-000000000001', 'c8100000-0000-4000-8000-000000000003', 'c8a00000-0000-4000-8000-000000000002', 'merchant_owner');

-- Só para as conferências do próprio teste (rollback no fim).
grant usage on schema pedidos_private to service_role;
grant select on pedidos_private.partner_commission_ledger, pedidos_private.partner_referrals to service_role;

do $$
declare
  v jsonb;
begin
  -- 1. Flag desligada: nada grava, relatórios recusam.
  perform pg_temp.as_service();
  v := pedidos.partner_upsert('agencia01', 'Agência Um', 'agency', 'c8a00000-0000-4000-8000-000000000002');
  perform pg_temp.ok((v ->> 'code') = 'AGENCIA01', 'upsert normaliza o código');
  perform pedidos.partner_upsert('CONSULT02', 'Consultor Dois', 'consultant', null, 3000);
  v := pedidos.partner_attach_referral('c8100000-0000-4000-8000-000000000001', 'AGENCIA01');
  perform pg_temp.ok((v ->> 'status') = 'disabled', 'attach com flag desligada devolve disabled');
  v := pedidos.partner_record_payment('evt-off', 'c8100000-0000-4000-8000-000000000001', 6900, 'MOBIPEDIDOS_IA');
  perform pg_temp.ok((v ->> 'status') = 'disabled', 'record com flag desligada devolve disabled');
  perform pg_temp.ok(not exists (select 1 from pedidos_private.partner_referrals), 'flag desligada não vincula');
  perform pg_temp.ok(not exists (select 1 from pedidos_private.partner_commission_ledger), 'flag desligada não grava ledger');
  perform pg_temp.logout();

  perform pg_temp.login('c8a00000-0000-4000-8000-000000000002');
  perform pg_temp.expect_error('select public.eva_pedidos_partner_report()', 'MP-PARTNER-503-DISABLED');
  perform pg_temp.logout();

  update pedidos_private.runtime_flags set enabled = true where key = 'pedidos_partners_enabled';

  -- 2. Vínculo.
  perform pg_temp.as_service();
  v := pedidos.partner_attach_referral('c8100000-0000-4000-8000-000000000001', ' agencia01 ');
  perform pg_temp.ok((v ->> 'status') = 'attached', 'attach vincula pela forma normalizada');
  v := pedidos.partner_attach_referral('c8100000-0000-4000-8000-000000000001', 'AGENCIA01');
  perform pg_temp.ok((v ->> 'status') = 'attached', 'attach repetido é idempotente');
  v := pedidos.partner_attach_referral('c8100000-0000-4000-8000-000000000001', 'CONSULT02');
  perform pg_temp.ok((v ->> 'status') = 'already_attached', 'primeiro vínculo não é trocado');
  v := pedidos.partner_attach_referral('c8100000-0000-4000-8000-000000000002', 'NAOEXISTE');
  perform pg_temp.ok((v ->> 'status') = 'unknown_code', 'código desconhecido');
  v := pedidos.partner_attach_referral('c8100000-0000-4000-8000-000000000002', 'x');
  perform pg_temp.ok((v ->> 'status') = 'invalid', 'código malformado');
  v := pedidos.partner_attach_referral('c8100000-0000-4000-8000-000000000003', 'AGENCIA01');
  perform pg_temp.ok((v ->> 'status') = 'self_referral', 'parceiro não indica a própria loja');
  v := pedidos.partner_attach_referral('c8100000-0000-4000-8000-000000000002', 'CONSULT02');
  perform pg_temp.ok((v ->> 'status') = 'attached', 'loja B vinculada ao consultor');

  -- 3. Ledger idempotente, qualquer módulo pago, comissão configurável.
  v := pedidos.partner_record_payment('evt-1', 'c8100000-0000-4000-8000-000000000001', 6900, 'mobipedidos_ia');
  perform pg_temp.ok((v ->> 'status') = 'recorded' and (v ->> 'commission_cents')::bigint = 1725, '25% de 6900 = 1725');
  v := pedidos.partner_record_payment('evt-1', 'c8100000-0000-4000-8000-000000000001', 6900, 'MOBIPEDIDOS_IA');
  perform pg_temp.ok((v ->> 'status') = 'duplicate', 'mesmo evento não duplica');
  v := pedidos.partner_record_payment('evt-1', 'c8100000-0000-4000-8000-000000000001', 9999, 'MOBIPEDIDOS_IA');
  perform pg_temp.ok((v ->> 'status') = 'event_conflict', 'mesmo evento com payload diferente é conflito');
  v := pedidos.partner_record_payment('evt-2', 'c8100000-0000-4000-8000-000000000001', 2000, 'MOBIPEDIDOS_AUDIO');
  perform pg_temp.ok((v ->> 'commission_cents')::bigint = 500, 'módulo novo entra sem lista fixa');
  v := pedidos.partner_record_payment('evt-3', 'c8100000-0000-4000-8000-000000000002', 6900, 'MOBIPEDIDOS_IA');
  perform pg_temp.ok((v ->> 'commission_cents')::bigint = 2070, '30% do consultor');
  v := pedidos.partner_record_payment('evt-4', 'c8100000-0000-4000-8000-000000000003', 6900, 'MOBIPEDIDOS_IA');
  perform pg_temp.ok((v ->> 'status') = 'no_referral', 'loja sem indicação não gera comissão');
  v := pedidos.partner_record_payment('evt-5', 'c8100000-0000-4000-8000-000000000001', 0, 'MOBIPEDIDOS_IA');
  perform pg_temp.ok((v ->> 'status') = 'invalid', 'valor zero recusado');

  perform pedidos.partner_set_product_eligibility('MOBIPEDIDOS_EXTRA', false);
  v := pedidos.partner_record_payment('evt-6', 'c8100000-0000-4000-8000-000000000001', 1000, 'MOBIPEDIDOS_EXTRA');
  perform pg_temp.ok((v ->> 'status') = 'product_not_eligible', 'produto marcado como não elegível');

  -- Mudar a comissão não reescreve o passado.
  perform pedidos.partner_upsert('AGENCIA01', 'Agência Um', 'agency', 'c8a00000-0000-4000-8000-000000000002', 2000);
  perform pg_temp.ok((select commission_bps from pedidos_private.partner_commission_ledger where event_id = 'evt-1') = 2500,
    'ledger guarda o bps do pagamento');

  -- Parceiro suspenso não gera comissão nova.
  perform pedidos.partner_upsert('CONSULT02', 'Consultor Dois', 'consultant', null, 3000, 'suspended');
  v := pedidos.partner_record_payment('evt-7', 'c8100000-0000-4000-8000-000000000002', 6900, 'MOBIPEDIDOS_IA');
  perform pg_temp.ok((v ->> 'status') = 'partner_inactive', 'parceiro suspenso');

  -- 4. Estorno.
  v := pedidos.partner_void_payment('evt-2', 'estorno');
  perform pg_temp.ok((v ->> 'status') = 'voided', 'estorno anula');
  v := pedidos.partner_void_payment('evt-2');
  perform pg_temp.ok((v ->> 'status') = 'duplicate', 'estorno idempotente');
  v := pedidos.partner_void_payment('evt-nao');
  perform pg_temp.ok((v ->> 'status') = 'not_found', 'estorno de evento desconhecido');
  perform pg_temp.logout();

  -- 5. Relatório do parceiro.
  perform pg_temp.login('c8a00000-0000-4000-8000-000000000002');
  v := public.eva_pedidos_partner_report();
  perform pg_temp.ok((v -> 'partner' ->> 'code') = 'AGENCIA01', 'relatório do próprio parceiro');
  perform pg_temp.ok(jsonb_array_length(v -> 'stores') = 1, 'só lojas do próprio parceiro');
  perform pg_temp.ok((v -> 'totals' ->> 'due_cents')::bigint = 1725, 'devido exclui estorno e outro parceiro');
  perform pg_temp.ok(jsonb_array_length(v -> 'month_entries') = 2, 'lançamentos do mês');
  perform pg_temp.expect_error('select public.eva_mobipedidos_backoffice_partners()', 'MP-BACKOFFICE-403');
  perform pg_temp.expect_denied($q$select pedidos.partner_record_payment('evt-x', 'c8100000-0000-4000-8000-000000000001', 100, 'MOBIPEDIDOS_IA')$q$);
  perform pg_temp.expect_denied($q$select pedidos.partner_attach_referral('c8100000-0000-4000-8000-000000000002', 'AGENCIA01')$q$);
  perform pg_temp.expect_denied('select count(*) from pedidos_private.partner_commission_ledger');
  perform pg_temp.logout();

  perform pg_temp.login('c8a00000-0000-4000-8000-000000000003');
  perform pg_temp.expect_error('select public.eva_pedidos_partner_report()', 'MP-PARTNER-403');
  perform pg_temp.logout();

  -- 6. Backoffice.
  perform pg_temp.login('c8a00000-0000-4000-8000-000000000001');
  v := public.eva_mobipedidos_backoffice_partners();
  perform pg_temp.ok(jsonb_array_length(v -> 'partners') = 2, 'backoffice vê todos os parceiros');
  perform pg_temp.ok((v -> 'excluded_products') = '["MOBIPEDIDOS_EXTRA"]'::jsonb, 'backoffice vê produtos excluídos');
  perform pg_temp.logout();
end;
$$;

-- 7. Grants.
do $$
begin
  perform pg_temp.ok(not has_function_privilege('anon', 'public.eva_pedidos_partner_report(date)', 'EXECUTE'), 'anon fora do relatório');
  perform pg_temp.ok(not has_function_privilege('authenticated', 'pedidos.partner_record_payment(text, uuid, bigint, text)', 'EXECUTE'), 'record só service_role');
  perform pg_temp.ok(not has_function_privilege('authenticated', 'pedidos.partner_upsert(text, text, text, uuid, integer, text)', 'EXECUTE'), 'upsert só service_role');
  perform pg_temp.ok(has_function_privilege('service_role', 'pedidos.partner_attach_referral(uuid, text)', 'EXECUTE'), 'attach para service_role');
  perform pg_temp.ok((select bool_and(c.relrowsecurity) from pg_class c
    where c.oid in ('pedidos_private.partners'::regclass, 'pedidos_private.partner_referrals'::regclass,
                    'pedidos_private.partner_products'::regclass, 'pedidos_private.partner_commission_ledger'::regclass)),
    'RLS ligada nas tabelas novas');
end;
$$;

select pass('pedidos_partners: fail closed, vínculo, ledger idempotente, relatórios e grants');
select * from finish();
rollback;
