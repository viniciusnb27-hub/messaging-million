-- Trem Vendas MVP / F3: "Sem atendente" para a vendedora do lead (20261120600000).
-- A vendedora sem acesso ao chip vê e resolve só a mensagem do número do lead atribuído a ela,
-- na mesma empresa do chip, e só com a flag eva.sem_atendente_vendedora ligada nessa empresa.
-- Quem tem acesso ao chip continua igual. O escopo restritivo da franquia é coberto em
-- eva_franquia_sem_atendente_escopo_f50j.test.sql. Tudo sintético e revertido no fim.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

-- 01 dono do chip (membro da empresa E1) · 02 vendedora A (lead em E1, sem acesso ao chip)
-- 03 vendedora B (lead com o mesmo número, mas em E2) · 04 vendedora C (sem lead)
insert into auth.users(id, email) values
  ('f3a00000-0000-4000-8000-000000000001', 'f3-dono@example.invalid'),
  ('f3a00000-0000-4000-8000-000000000002', 'f3-vend-a@example.invalid'),
  ('f3a00000-0000-4000-8000-000000000003', 'f3-vend-b@example.invalid'),
  ('f3a00000-0000-4000-8000-000000000004', 'f3-vend-c@example.invalid');
insert into public.profiles(id, name, active) values
  ('f3a00000-0000-4000-8000-000000000001', 'F3 Dono', true),
  ('f3a00000-0000-4000-8000-000000000002', 'F3 Vend A', true),
  ('f3a00000-0000-4000-8000-000000000003', 'F3 Vend B', true),
  ('f3a00000-0000-4000-8000-000000000004', 'F3 Vend C', true)
on conflict (id) do update set active = true;
insert into public.crm_empresas(id, name, slug, active) values
  ('f3a00000-0000-4000-8000-000000000010', 'F3 Empresa 1', 'f3-empresa-1', true),
  ('f3a00000-0000-4000-8000-000000000011', 'F3 Empresa 2', 'f3-empresa-2', true);
insert into public.crm_empresa_members(empresa_id, user_id, role, active) values
  ('f3a00000-0000-4000-8000-000000000010', 'f3a00000-0000-4000-8000-000000000001', 'seller', true);
insert into public.user_roles(user_id, role) values
  ('f3a00000-0000-4000-8000-000000000002', 'seller'::public.app_role),
  ('f3a00000-0000-4000-8000-000000000003', 'seller'::public.app_role),
  ('f3a00000-0000-4000-8000-000000000004', 'seller'::public.app_role)
on conflict do nothing;
-- Fixtures sem triggers (rodízio, Academy, atribuição), como em eva_g4_crm_vendedor.
set local session_replication_role = replica;
insert into public.devices(id, user_id, name, instance_name, provider, status) values
  ('f3a00000-0000-4000-8000-000000000020', 'f3a00000-0000-4000-8000-000000000001', 'chip-f3', 'chipf3', 'uazapi', 'connected');
insert into public.device_empresa_assignments(device_id, empresa_id, assigned_by) values
  ('f3a00000-0000-4000-8000-000000000020', 'f3a00000-0000-4000-8000-000000000010', 'f3a00000-0000-4000-8000-000000000001');

insert into public.pipelines(id, name, owner_id, position, empresa_id) values
  ('f3a00000-0000-4000-8000-000000000301', 'F3 pipeline 1', 'f3a00000-0000-4000-8000-000000000001', 0,
   'f3a00000-0000-4000-8000-000000000010'),
  ('f3a00000-0000-4000-8000-000000000311', 'F3 pipeline 2', 'f3a00000-0000-4000-8000-000000000001', 0,
   'f3a00000-0000-4000-8000-000000000011');
insert into public.pipeline_stages(id, pipeline_id, name, position, color, empresa_id) values
  ('f3a00000-0000-4000-8000-000000000302', 'f3a00000-0000-4000-8000-000000000301', 'Novo', 0, 'slate',
   'f3a00000-0000-4000-8000-000000000010'),
  ('f3a00000-0000-4000-8000-000000000312', 'f3a00000-0000-4000-8000-000000000311', 'Novo', 0, 'slate',
   'f3a00000-0000-4000-8000-000000000011');
insert into public.pipeline_sellers(pipeline_id, seller_id, position, empresa_id) values
  ('f3a00000-0000-4000-8000-000000000301', 'f3a00000-0000-4000-8000-000000000002', 1,
   'f3a00000-0000-4000-8000-000000000010'),
  ('f3a00000-0000-4000-8000-000000000311', 'f3a00000-0000-4000-8000-000000000003', 1,
   'f3a00000-0000-4000-8000-000000000011');

-- Lead A (E1, vendedora A) e lead B (E2, vendedora B, MESMO número de outra mensagem do chip de E1).
insert into public.crm_leads(id, empresa_id, pipeline_id, stage_id, contact_name, contact_number,
  lifecycle_status, assigned_seller_id) values
  ('f3a00000-0000-4000-8000-000000000401', 'f3a00000-0000-4000-8000-000000000010',
   'f3a00000-0000-4000-8000-000000000301', 'f3a00000-0000-4000-8000-000000000302', 'Lead A',
   '5541922220001', 'active', 'f3a00000-0000-4000-8000-000000000002'),
  ('f3a00000-0000-4000-8000-000000000402', 'f3a00000-0000-4000-8000-000000000011',
   'f3a00000-0000-4000-8000-000000000311', 'f3a00000-0000-4000-8000-000000000312', 'Lead B',
   '5541922220002', 'active', 'f3a00000-0000-4000-8000-000000000003');

-- Mensagens no chip de E1: do lead A, do número do lead B e de um número sem lead.
insert into public.inbound_routing_conflicts(id, device_id, external_message_id, contact_number, content, reason) values
  ('f3a00000-0000-4000-8000-000000000501', 'f3a00000-0000-4000-8000-000000000020', 'f3-wamid-a', '+55 (41) 92222-0001', 'Oi A', 'no_route_agent'),
  ('f3a00000-0000-4000-8000-000000000502', 'f3a00000-0000-4000-8000-000000000020', 'f3-wamid-b', '5541922220002', 'Oi B', 'no_route_agent'),
  ('f3a00000-0000-4000-8000-000000000503', 'f3a00000-0000-4000-8000-000000000020', 'f3-wamid-x', '5541922229999', 'Oi X', 'no_route_agent');

set local session_replication_role = origin;

create function pg_temp.as_user(p_user text) returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', p_user, 'role', 'authenticated')::text, true),
         set_config('request.jwt.claim.sub', p_user, true),
         set_config('request.jwt.claim.role', 'authenticated', true);
$$;
create function pg_temp.expect_error(p_sql text, p_message text) returns text language plpgsql as $$
begin
  begin execute p_sql;
  exception when others then
    if sqlerrm not like '%' || p_message || '%' then raise; end if;
    return extensions.pass('Negado: ' || p_message);
  end;
  raise exception 'Negação esperada não ocorreu: %', p_message;
end; $$;

-- Contrato da migration.
select extensions.is((select enabled from private.eva_feature_flag_defaults where flag_key = 'eva.sem_atendente_vendedora'),
  false, 'a flag eva.sem_atendente_vendedora nasce desligada');
select extensions.ok(not has_function_privilege('anon', 'private.eva_inbound_unrouted_lead_seller(uuid,text)', 'execute'),
  'anon não executa a regra do vendedor do lead');
select extensions.is((select p.prosecdef::text || ':' || coalesce(array_to_string(p.proconfig, ','), '')
    from pg_proc p where p.oid = 'public.eva_inbound_unrouted_resolve(uuid,text)'::regprocedure),
  'true:search_path=""', 'o resolve segue DEFINER, agora com search_path vazio');
select extensions.ok(exists(select 1 from pg_policies where schemaname = 'public' and tablename = 'inbound_routing_conflicts'
    and policyname = 'Franquia só vê sem atendente do próprio escopo' and permissive = 'RESTRICTIVE'),
  'a policy RESTRICTIVE da franquia continua na tabela');

-- Flag desligada: a vendedora A não vê nada.
select pg_temp.as_user('f3a00000-0000-4000-8000-000000000002');
set local role authenticated;
select extensions.is((select count(*)::integer from public.inbound_routing_conflicts
    where id::text like 'f3a00000-%'), 0, 'flag desligada: vendedora A não vê nada');
reset role;

-- Liga a flag na empresa do chip.
insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled)
values ('f3a00000-0000-4000-8000-000000000010', 'eva.sem_atendente_vendedora', true);

-- Vendedora A: só a mensagem do lead dela.
select pg_temp.as_user('f3a00000-0000-4000-8000-000000000002');
set local role authenticated;
select extensions.is((select array_agg(id::text order by id) from public.inbound_routing_conflicts
    where id::text like 'f3a00000-%'), array['f3a00000-0000-4000-8000-000000000501'],
  'vendedora A vê só a mensagem do lead A');
reset role;

-- Vendedora B: o lead dela é de outra empresa; mesmo número no chip de E1 não aparece.
select pg_temp.as_user('f3a00000-0000-4000-8000-000000000003');
set local role authenticated;
select extensions.is((select count(*)::integer from public.inbound_routing_conflicts
    where id::text like 'f3a00000-%'), 0, 'vendedora B, de outra empresa, não vê nada');
reset role;

-- Vendedora C: sem lead, nada.
select pg_temp.as_user('f3a00000-0000-4000-8000-000000000004');
set local role authenticated;
select extensions.is((select count(*)::integer from public.inbound_routing_conflicts
    where id::text like 'f3a00000-%'), 0, 'vendedora sem lead não vê nada');
reset role;

-- Dono do chip: continua vendo todas.
select pg_temp.as_user('f3a00000-0000-4000-8000-000000000001');
set local role authenticated;
select extensions.is((select count(*)::integer from public.inbound_routing_conflicts
    where id::text like 'f3a00000-%'), 3, 'quem tem acesso ao chip continua vendo tudo do chip');
reset role;

-- Anon não vê.
select set_config('request.jwt.claims', '{"role":"anon"}', true);
select set_config('request.jwt.claim.sub', '', true);
select set_config('request.jwt.claim.role', 'anon', true);
set local role anon;
select pg_temp.expect_error('select count(*) from public.inbound_routing_conflicts', 'permission denied');
reset role;

-- Resolve: a vendedora A não resolve a mensagem de outro número; resolve a do lead dela.
select pg_temp.as_user('f3a00000-0000-4000-8000-000000000002');
select pg_temp.expect_error($q$select public.eva_inbound_unrouted_resolve('f3a00000-0000-4000-8000-000000000502', 'resolved')$q$,
  'inbound_unrouted_not_found');
select pg_temp.expect_error($q$select public.eva_inbound_unrouted_resolve('f3a00000-0000-4000-8000-000000000503', 'discarded')$q$,
  'inbound_unrouted_not_found');
select extensions.is((public.eva_inbound_unrouted_resolve('f3a00000-0000-4000-8000-000000000501', 'resolved')).status,
  'resolved', 'vendedora A resolve a mensagem do lead dela');

-- Vendedora B não resolve a mensagem do lead de outra vendedora.
insert into public.inbound_routing_conflicts(id, device_id, external_message_id, contact_number, content, reason) values
  ('f3a00000-0000-4000-8000-000000000504', 'f3a00000-0000-4000-8000-000000000020', 'f3-wamid-a2', '5541922220001', 'Oi de novo', 'no_route_agent');
select pg_temp.as_user('f3a00000-0000-4000-8000-000000000003');
select pg_temp.expect_error($q$select public.eva_inbound_unrouted_resolve('f3a00000-0000-4000-8000-000000000504', 'resolved')$q$,
  'inbound_unrouted_not_found');

-- Dono do chip resolve como antes.
select pg_temp.as_user('f3a00000-0000-4000-8000-000000000001');
select extensions.is((public.eva_inbound_unrouted_resolve('f3a00000-0000-4000-8000-000000000503', 'discarded')).status,
  'discarded', 'quem tem acesso ao chip resolve como antes');

-- Flag desligada de novo: a vendedora A não resolve mais.
update private.eva_feature_flag_overrides set enabled = false
 where empresa_id = 'f3a00000-0000-4000-8000-000000000010' and flag_key = 'eva.sem_atendente_vendedora';
select pg_temp.as_user('f3a00000-0000-4000-8000-000000000002');
select pg_temp.expect_error($q$select public.eva_inbound_unrouted_resolve('f3a00000-0000-4000-8000-000000000504', 'resolved')$q$,
  'inbound_unrouted_not_found');

select * from extensions.finish();
rollback;
