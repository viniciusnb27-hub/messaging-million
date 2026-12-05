-- Synthetic database contract only: no patient, provider, or production data.
-- Trem Vendas MVP (20261120400000): flag eva.venda_pix_chat do marcador OPEN_PLAN_CHECKOUT.
-- Nasce DESLIGADA e só o serviço lê. Toda linha é fixture e volta no rollback.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

select extensions.is(
  (select enabled from private.eva_feature_flag_defaults where flag_key = 'eva.venda_pix_chat'),
  false, 'a flag eva.venda_pix_chat nasce desligada');
select extensions.ok(
  has_function_privilege('service_role', 'public.eva_whatsapp_chat_venda_pix(uuid)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.eva_whatsapp_chat_venda_pix(uuid)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.eva_whatsapp_chat_venda_pix(uuid)', 'EXECUTE'),
  'a flag do PIX pelo chat só é lida pelo serviço');
select extensions.is(
  (select array_to_string(p.proconfig, ',') from pg_proc p
    where p.oid = 'public.eva_whatsapp_chat_venda_pix(uuid)'::regprocedure),
  'search_path=""', 'a função tem search_path vazio');

-- ── Fixtures ─────────────────────────────────────────────────────────────────────────────────
set local session_replication_role = replica;
insert into auth.users(id, aud, role, email, created_at, updated_at) values
  ('f9204000-0000-4000-8000-0000000000a1', 'authenticated', 'authenticated', 'pix.owner@example.invalid', now(), now());
insert into public.profiles(id, active) values ('f9204000-0000-4000-8000-0000000000a1', true)
on conflict (id) do update set active = true;
insert into public.crm_empresas(id, name, slug) values
  ('f9204000-0000-4000-8000-000000000001', 'Pix chat fixture', 'pix-chat-fixture');
insert into public.agents(id, user_id, name, status) values
  ('f9204000-0000-4000-8000-0000000000b1', 'f9204000-0000-4000-8000-0000000000a1', 'Synthetic receptive', 'active');
insert into public.conversations(id, agent_id, contact_number, contact_name, empresa_id, last_message_at, created_at) values
  ('f9204000-0000-4000-8000-0000000000d1', 'f9204000-0000-4000-8000-0000000000b1',
   '5541999940001', 'Lead sintetico', 'f9204000-0000-4000-8000-000000000001', now(), now());
set local session_replication_role = origin;

create function pg_temp.act_as_service() returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object('role', 'service_role')::text, true);
  select set_config('request.jwt.claim.role', 'service_role', true);
$$;

select pg_temp.act_as_service();
set local role service_role;
select extensions.is(
  public.eva_whatsapp_chat_venda_pix('f9204000-0000-4000-8000-0000000000d1'),
  false, 'flag desligada: o serviço lê false');
select extensions.is(
  public.eva_whatsapp_chat_venda_pix('f9204000-0000-4000-8000-0000000000ff'),
  false, 'conversa inexistente: false');
reset role;

insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled)
values ('f9204000-0000-4000-8000-000000000001', 'eva.venda_pix_chat', true);
set local role service_role;
select extensions.is(
  public.eva_whatsapp_chat_venda_pix('f9204000-0000-4000-8000-0000000000d1'),
  true, 'flag ligada na empresa: o serviço lê true');
reset role;

set local role anon;
select extensions.throws_ok(
  $$select public.eva_whatsapp_chat_venda_pix('f9204000-0000-4000-8000-0000000000d1')$$,
  '42501', null, 'anon não lê a flag do PIX pelo chat');
reset role;

select * from extensions.finish();
rollback;
