-- Synthetic test: WhatsApp messages without an agent go to the Inbox queue.
-- No provider, conversation or message is touched; everything rolls back.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

insert into auth.users(id, email) values
  ('e8222000-0000-4000-8000-000000000001', 'unrouted-owner@example.invalid'),
  ('e8222000-0000-4000-8000-000000000002', 'unrouted-stranger@example.invalid');
insert into public.devices(id, user_id, name, instance_name, provider, status) values
  ('e8222000-0000-4000-8000-000000000020', 'e8222000-0000-4000-8000-000000000001', 'chip-unrouted', 'chipunrouted', 'uazapi', 'connected');
-- Device access (user_can_access_device) requires an active device assignment to a
-- company the owner can access (active profile + active membership); the stranger has none.
insert into public.profiles(id, name, active) values
  ('e8222000-0000-4000-8000-000000000001', 'Dono do chip', true),
  ('e8222000-0000-4000-8000-000000000002', 'Estranho', true)
on conflict (id) do update set active = true;
insert into public.crm_empresas(id, name, slug, active) values
  ('e8222000-0000-4000-8000-000000000010', 'Unrouted empresa', 'unrouted-empresa', true);
insert into public.crm_empresa_members(empresa_id, user_id, role, active) values
  ('e8222000-0000-4000-8000-000000000010', 'e8222000-0000-4000-8000-000000000001', 'seller', true);
insert into public.device_empresa_assignments(device_id, empresa_id, assigned_by) values
  ('e8222000-0000-4000-8000-000000000020', 'e8222000-0000-4000-8000-000000000010', 'e8222000-0000-4000-8000-000000000001');

create function pg_temp.expect_error(p_sql text, p_message text) returns text language plpgsql as $$
begin
  begin execute p_sql;
  exception when others then
    if sqlerrm not like '%' || p_message || '%' then raise; end if;
    return extensions.pass('Denied: ' || p_message);
  end;
  raise exception 'Expected denial did not occur: %', p_message;
end; $$;

select ok(not has_function_privilege('authenticated',
  'public.eva_inbound_unrouted_record(uuid,text,text,text,text,text,text,public.media_type,text)', 'EXECUTE'),
  'only the webhook (service_role) records unrouted messages');
select ok(has_function_privilege('authenticated', 'public.eva_inbound_unrouted_resolve(uuid,text)', 'EXECUTE'),
  'signed-in users resolve through the RPC');
select ok(not has_table_privilege('authenticated', 'public.inbound_routing_conflicts', 'UPDATE'),
  'no direct update on the queue');

select set_config('request.jwt.claim.role', 'authenticated', true);
select pg_temp.expect_error($q$select public.eva_inbound_unrouted_record('e8222000-0000-4000-8000-000000000020',
  'wamid-1', 'chipunrouted', '5541999990001', 'Maria', 'Oi', null, null, 'no_route_agent')$q$, 'service_role_required');

select set_config('request.jwt.claim.role', 'service_role', true);
create temp table recorded as
select public.eva_inbound_unrouted_record('e8222000-0000-4000-8000-000000000020',
  'wamid-1', 'chipunrouted', '5541999990001', 'Maria', 'Oi, quero saber da telemedicina', null, null, 'no_route_agent') as id;
select is(public.eva_inbound_unrouted_record('e8222000-0000-4000-8000-000000000020',
  'wamid-1', 'chipunrouted', '5541999990001', 'Maria', 'Oi, quero saber da telemedicina', null, null, 'no_route_agent'),
  (select id from recorded), 'a webhook retry does not duplicate the message');
select is((select reason || ':' || status from public.inbound_routing_conflicts where id = (select id from recorded)),
  'no_route_agent:unresolved', 'the message waits in the queue with its reason');
select pg_temp.expect_error($q$select public.eva_inbound_unrouted_record('e8222000-0000-4000-8000-000000000020',
  'wamid-2', 'chipunrouted', '5541999990001', 'Maria', 'Oi', null, null, 'routing_conflict')$q$, 'invalid_request');

-- A user without access to the chip cannot touch it.
select set_config('request.jwt.claims', '{"sub":"e8222000-0000-4000-8000-000000000002","role":"authenticated"}', true);
select set_config('request.jwt.claim.sub', 'e8222000-0000-4000-8000-000000000002', true);
select set_config('request.jwt.claim.role', 'authenticated', true);
select pg_temp.expect_error(format($q$select public.eva_inbound_unrouted_resolve(%L, 'resolved')$q$,
  (select id from recorded)), 'inbound_unrouted_not_found');

-- The chip owner marks it as answered.
select set_config('request.jwt.claims', '{"sub":"e8222000-0000-4000-8000-000000000001","role":"authenticated"}', true);
select set_config('request.jwt.claim.sub', 'e8222000-0000-4000-8000-000000000001', true);
select is((public.eva_inbound_unrouted_resolve((select id from recorded), 'resolved')).status, 'resolved',
  'the chip owner marks the message as answered');
select is((select resolved_by::text from public.inbound_routing_conflicts where id = (select id from recorded)),
  'e8222000-0000-4000-8000-000000000001', 'who answered is stored');
select is((public.eva_inbound_unrouted_resolve((select id from recorded), 'discarded')).status, 'resolved',
  'a resolved message does not change again');

select * from finish();
rollback;
