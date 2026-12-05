-- 20261020240000_eva_permissoes_authenticated: synthetic, rolled back, no provider effect.
-- The CRM history RPCs are called AS authenticated (the other CRM tests call them as
-- postgres, which is why "permission denied for schema private" never showed up in CI).
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

-- The fix only matters because authenticated has no USAGE on private (prod and repo).
select extensions.is(
  has_schema_privilege('authenticated', 'private', 'USAGE'),
  false,
  'authenticated has no USAGE on schema private'
);

insert into auth.users(id, email) values
  ('15000000-0000-4000-8000-00000000000a', 'permissoes-seller-a@example.invalid'),
  ('15000000-0000-4000-8000-00000000000b', 'permissoes-seller-b@example.invalid');
insert into public.profiles(id, name, active) values
  ('15000000-0000-4000-8000-00000000000a', 'Vendedor A', true),
  ('15000000-0000-4000-8000-00000000000b', 'Vendedor B', true)
on conflict (id) do update set active = true;
insert into public.user_roles(user_id, role) values
  ('15000000-0000-4000-8000-00000000000a', 'seller'::public.app_role),
  ('15000000-0000-4000-8000-00000000000b', 'seller'::public.app_role);
insert into public.crm_empresas(id, name, slug, active) values
  ('25000000-0000-4000-8000-00000000000a', 'Permissoes A', 'permissoes-a', true),
  ('25000000-0000-4000-8000-00000000000b', 'Permissoes B', 'permissoes-b', true);
insert into public.crm_empresa_members(empresa_id, user_id, role, active) values
  ('25000000-0000-4000-8000-00000000000a', '15000000-0000-4000-8000-00000000000a', 'seller', true),
  ('25000000-0000-4000-8000-00000000000b', '15000000-0000-4000-8000-00000000000b', 'seller', true);

set local session_replication_role = replica;
insert into public.pipelines(id, name, owner_id, position, empresa_id) values
  ('75000000-0000-4000-8000-00000000000a', 'Funil A', '15000000-0000-4000-8000-00000000000a', 0, '25000000-0000-4000-8000-00000000000a');
insert into public.pipeline_stages(id, pipeline_id, name, position, color, empresa_id) values
  ('76000000-0000-4000-8000-00000000000a', '75000000-0000-4000-8000-00000000000a', 'Novo', 0, '#64748b', '25000000-0000-4000-8000-00000000000a');
insert into public.crm_leads(id, empresa_id, pipeline_id, stage_id, contact_name, contact_number, assigned_seller_id, lifecycle_status) values
  ('85000000-0000-4000-8000-0000000000a1', '25000000-0000-4000-8000-00000000000a', '75000000-0000-4000-8000-00000000000a', '76000000-0000-4000-8000-00000000000a', 'Lead um', '5541911112222', '15000000-0000-4000-8000-00000000000a', 'active'),
  ('85000000-0000-4000-8000-0000000000a2', '25000000-0000-4000-8000-00000000000a', '75000000-0000-4000-8000-00000000000a', '76000000-0000-4000-8000-00000000000a', 'Lead dois', '5541911112222', '15000000-0000-4000-8000-00000000000a', 'active');
set local session_replication_role = origin;

-- ── 1. The lead History tab loads for a signed-in seller ─────────────────────────────────
set local role authenticated;
select set_config('request.jwt.claim.sub', '15000000-0000-4000-8000-00000000000a', true);
select set_config('request.jwt.claims', '{"sub":"15000000-0000-4000-8000-00000000000a","role":"authenticated"}', true);

select extensions.lives_ok(
  $$select * from public.crm_get_lead_timeline('85000000-0000-4000-8000-0000000000a1', 100)$$,
  'seller A reads the lead timeline without touching schema private'
);
select extensions.lives_ok(
  $$select * from public.crm_get_lead_identities('85000000-0000-4000-8000-0000000000a1')$$,
  'seller A reads the lead identities without touching schema private'
);
select extensions.lives_ok(
  $$select * from public.crm_find_lead_duplicates('85000000-0000-4000-8000-0000000000a1')$$,
  'seller A reads the lead duplicates without touching schema private'
);

-- ── 2. Another company still sees nothing ────────────────────────────────────────────────
select set_config('request.jwt.claim.sub', '15000000-0000-4000-8000-00000000000b', true);
select set_config('request.jwt.claims', '{"sub":"15000000-0000-4000-8000-00000000000b","role":"authenticated"}', true);

select extensions.is(
  (select count(*)::integer from public.crm_get_lead_timeline('85000000-0000-4000-8000-0000000000a1', 100)),
  0,
  'seller B gets no timeline row of a lead of company A'
);
select extensions.is(
  (select count(*)::integer from public.crm_get_lead_identities('85000000-0000-4000-8000-0000000000a1')),
  0,
  'seller B gets no identity of a lead of company A'
);
select extensions.is(
  (select count(*)::integer from public.crm_find_lead_duplicates('85000000-0000-4000-8000-0000000000a1')),
  0,
  'seller B gets no duplicate of a lead of company A'
);
reset role;

-- ── 3. Grants: signed-in only, and the chip plan can filter agents by company ────────────
select extensions.ok(
  not has_function_privilege('anon', 'public.crm_get_lead_timeline(uuid,integer)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.crm_get_lead_identities(uuid)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.crm_find_lead_duplicates(uuid)', 'EXECUTE'),
  'anon cannot call the CRM history RPCs'
);
select extensions.ok(
  (select prosecdef from pg_proc where oid = 'public.crm_get_lead_timeline(uuid,integer)'::regprocedure)
  and not (select prosecdef from pg_proc where oid = 'public.crm_get_lead_identities(uuid)'::regprocedure)
  and not (select prosecdef from pg_proc where oid = 'public.crm_find_lead_duplicates(uuid)'::regprocedure),
  'only the timeline wrapper is SECURITY DEFINER; identities and duplicates stay under RLS'
);
select extensions.ok(
  has_column_privilege('authenticated', 'public.agents', 'empresa_id', 'SELECT'),
  'authenticated can filter agents by empresa_id'
);

select * from extensions.finish();
rollback;
