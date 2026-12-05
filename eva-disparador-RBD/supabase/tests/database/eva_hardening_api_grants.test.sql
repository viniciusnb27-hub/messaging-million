-- Supabase audit hardening (20261020100000..100200): anon is closed, and the
-- patient portal, the CRM and the seller/franchise RPCs still work for a
-- logged-in user. Synthetic data only; everything rolls back.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

-- ---------------------------------------------------------------------------
-- A2. anon: nothing in public except the PostgREST hook and the patient gate.
-- ---------------------------------------------------------------------------
select is(
  (select count(*)::integer from information_schema.role_table_grants
   where grantee = 'anon' and table_schema = 'public'),
  0, 'anon has no privilege on any public table or view');
select is(
  (select count(*)::integer from information_schema.column_privileges
   where grantee = 'anon' and table_schema = 'public'),
  0, 'anon has no column privilege in public');
select is(
  (select count(*)::integer from pg_class c join pg_namespace n on n.oid = c.relnamespace
   where n.nspname = 'public' and c.relkind = 'S'
     -- The CASE keeps the planner from calling it on a non-sequence first.
     and case when c.relkind = 'S'
              then has_sequence_privilege('anon', c.oid, 'USAGE, SELECT, UPDATE')
              else false end),
  0, 'anon has no sequence privilege in public');
select is(
  (select coalesce(array_agg(p.proname::text order by p.proname), '{}')
   from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'public'
     and not exists (select 1 from pg_depend d where d.classid = 'pg_proc'::regclass
                     and d.objid = p.oid and d.deptype = 'e')
     and has_function_privilege('anon', p.oid, 'EXECUTE')),
  array['eva_enforce_patient_data_api', 'eva_patient_auth_session_gate'],
  'anon executes only the PostgREST pre-request hook and the patient session gate '
  '(new public functions need: revoke all on function ... from public, anon)');

-- A2. authenticated keeps row access (RLS decides) but loses table-level DDL-ish rights.
select is(
  (select count(*)::integer from pg_class c join pg_namespace n on n.oid = c.relnamespace
   where n.nspname = 'public' and c.relkind in ('r', 'p', 'v', 'm', 'f')
     and (has_table_privilege('authenticated', c.oid, 'TRUNCATE')
       or has_table_privilege('authenticated', c.oid, 'TRIGGER')
       or has_table_privilege('authenticated', c.oid, 'REFERENCES'))),
  0, 'authenticated has no TRUNCATE, TRIGGER or REFERENCES in public');
select ok(
  has_table_privilege('authenticated', 'public.crm_leads', 'SELECT')
  and has_table_privilege('authenticated', 'public.crm_leads', 'INSERT')
  and has_table_privilege('authenticated', 'public.crm_leads', 'UPDATE')
  and has_table_privilege('authenticated', 'public.crm_leads', 'DELETE')
  and has_table_privilege('authenticated', 'public.conversations', 'SELECT')
  and has_table_privilege('authenticated', 'public.messages', 'SELECT')
  and has_table_privilege('authenticated', 'public.profiles', 'UPDATE'),
  'authenticated keeps SELECT/INSERT/UPDATE/DELETE on the CRM tables');
select ok(
  has_table_privilege('service_role', 'public.crm_leads', 'SELECT')
  and has_table_privilege('service_role', 'public.crm_leads', 'TRUNCATE'),
  'service_role is unchanged');

-- Every function an RLS policy for logged-in users depends on is still executable.
select is(
  (select coalesce(array_agg(distinct p.oid::regprocedure::text), '{}')
   from pg_policy pol
   join pg_class cls on cls.oid = pol.polrelid
   join pg_namespace nsp on nsp.oid = cls.relnamespace
   join pg_depend dep on dep.classid = 'pg_policy'::regclass and dep.objid = pol.oid
     and dep.refclassid = 'pg_proc'::regclass
   join pg_proc p on p.oid = dep.refobjid
   where nsp.nspname = 'public'
     and (0::oid = any(pol.polroles) or 'authenticated'::regrole::oid = any(pol.polroles))
     and not has_function_privilege('authenticated', p.oid, 'EXECUTE')),
  '{}'::text[],
  'authenticated can execute every function used by its RLS policies');

-- The PostgREST hook chain still runs for a logged-in user.
select ok(has_function_privilege('authenticated', 'public.eva_enforce_patient_data_api()', 'EXECUTE')
  and has_function_privilege('authenticated', 'public.eva_patient_auth_session_gate()', 'EXECUTE')
  and has_function_privilege('authenticated', 'public.eva_assert_active_profile()', 'EXECUTE')
  and has_function_privilege('authenticated', 'public.eva_assert_portal_session_if_enforced()', 'EXECUTE'),
  'authenticated runs the pre-request hook chain');

-- Browser RPCs of the patient portal, the seller screen and the franchise/reseller screens.
select is(
  (select coalesce(array_agg(distinct p.oid::regprocedure::text), '{}')
   from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'public'
     and p.proname = any(array[
       'eva_patient_sales_proposals', 'eva_patient_plan_financial_context', 'eva_patient_plan_self_context',
       'eva_patient_plan_resume', 'eva_patient_plan_identity_confirm', 'eva_patient_plan_claim_dependent',
       'eva_patient_plan_dependent_slot_assign', 'eva_patient_privacy_policy_status',
       'eva_patient_principal_self_preview', 'eva_patient_principal_self_confirm',
       'eva_patient_clinic_trial_eligibility', 'eva_patient_clinic_trial_status',
       'eva_patient_clinic_paid_status',
       'eva_seller_proposal_quote', 'eva_seller_proposal_save', 'eva_seller_proposal_cancel',
       'eva_seller_proposals_for_lead', 'eva_seller_my_proposals', 'eva_seller_commission_preview',
       'eva_seller_action_queue', 'eva_seller_workspace_summary', 'eva_seller_lead_timeline',
       'eva_seller_set_stage', 'eva_seller_stage_options', 'eva_seller_set_next_action',
       'eva_seller_set_opportunity_value',
       'eva_revenda_workspace', 'eva_revenda_management_summary', 'eva_revenda_team_candidates',
       'eva_revenda_team_member_set', 'eva_revenda_seller_goal_set', 'eva_revenda_reassign_lead',
       'eva_revenda_team_performance', 'eva_revenda_share_statement',
       'eva_revenda_seller_commission_statement',
       'eva_franchise_customers', 'eva_franchise_finance_summary', 'eva_franchise_management_summary',
       'eva_franchise_bi_summary'
     ])
     and not has_function_privilege('authenticated', p.oid, 'EXECUTE')),
  '{}'::text[],
  'authenticated can execute the patient portal, seller and franchise RPCs');

-- ---------------------------------------------------------------------------
-- A2. New objects are no longer born open to anon.
-- ---------------------------------------------------------------------------
-- Migrations run as postgres, so its default privileges are the ones that matter.
set local role postgres;
create table public.eva_hardening_probe (id bigint generated always as identity primary key, note text);
create function public.eva_hardening_probe_fn() returns integer language sql as 'select 1';
reset role;
select ok(not has_table_privilege('anon', 'public.eva_hardening_probe', 'SELECT')
  and not has_table_privilege('anon', 'public.eva_hardening_probe', 'INSERT')
  and not has_table_privilege('anon', 'public.eva_hardening_probe', 'DELETE'),
  'a new table gives anon nothing');
-- Row access for authenticated on a new table comes from each migration's own
-- grants (local Supabase gives none by default), so only the removals are checked.
select ok(not has_table_privilege('authenticated', 'public.eva_hardening_probe', 'TRUNCATE')
  and not has_table_privilege('authenticated', 'public.eva_hardening_probe', 'TRIGGER'),
  'a new table gives authenticated no TRUNCATE/TRIGGER');
select ok(not has_sequence_privilege('anon', pg_get_serial_sequence('public.eva_hardening_probe', 'id'), 'USAGE'),
  'a new sequence gives anon nothing');
select ok(not exists (
    select 1 from pg_proc p, aclexplode(p.proacl) a
    where p.oid = 'public.eva_hardening_probe_fn()'::regprocedure and a.grantee = 'anon'::regrole),
  'a new function carries no explicit anon grant');
drop function public.eva_hardening_probe_fn();
drop table public.eva_hardening_probe;

-- ---------------------------------------------------------------------------
-- A3. No public policy recomputes the caller per row.
-- ---------------------------------------------------------------------------
select is(
  (select coalesce(array_agg(tablename || '.' || policyname order by 1), '{}')
   from pg_policies
   where schemaname = 'public'
     and (coalesce(qual, '') || ' ' || coalesce(with_check, ''))
         ~ '(?<!SELECT )auth\.(uid|jwt|role|email)\(\)'),
  '{}'::text[],
  'every public policy wraps auth.* in (select ...)');
select ok(
  (select bool_or(qual like '%( SELECT auth.uid() AS uid)%')
   from pg_policies where schemaname = 'public' and tablename = 'crm_leads'
     and policyname = 'Sellers view own CRM leads'),
  'the seller lead policy was rewritten, not dropped');

-- ---------------------------------------------------------------------------
-- M5 / M6 / M3
-- ---------------------------------------------------------------------------
select ok(case when to_regprocedure('public.crm_start_account_access(uuid)') is null then true
  else not has_function_privilege('authenticated', to_regprocedure('public.crm_start_account_access(uuid)'), 'EXECUTE') end,
  'the legacy account access without empresa is closed to the browser');
select is(
  (select coalesce(array_agg(cls.relname || '.' || con.conname order by 1), '{}')
   from pg_constraint con
   join pg_class cls on cls.oid = con.conrelid
   join pg_namespace nsp on nsp.oid = cls.relnamespace
   where con.contype = 'f' and nsp.nspname = 'public'
     and cls.relname in ('crm_leads', 'crm_lead_audit_events', 'crm_campaign_delivery_events',
       'eva_finance_contracts', 'eva_finance_contract_items', 'eva_finance_receivables',
       'eva_finance_payments', 'eva_finance_commissions', 'agent_message_jobs', 'blast_campaigns')
     and not exists (
       select 1 from pg_index idx
       where idx.indrelid = con.conrelid
         and (select array_agg(a.attnum order by a.attnum)
              from generate_series(0, cardinality(con.conkey) - 1) g(i)
              join pg_attribute a on a.attrelid = idx.indrelid and a.attnum = idx.indkey[g.i])
           = (select array_agg(k order by k) from unnest(con.conkey) k))),
  '{}'::text[],
  'every foreign key on the funnel and finance tables has a covering index');
select ok((select public from storage.buckets where id = 'agent-media'),
  'agent-media stays public: WhatsApp fetches the agent media by URL');

-- ---------------------------------------------------------------------------
-- Fixture: two empresas, one seller each, one lead each.
-- ---------------------------------------------------------------------------
set local session_replication_role = replica;
insert into auth.users(id) values
('e7a10000-0000-4000-8000-000000000002'),
('e7a10000-0000-4000-8000-000000000003'),
('e7a10000-0000-4000-8000-000000000009');
insert into public.profiles(id, name) values
('e7a10000-0000-4000-8000-000000000002', 'Vendedor A'),
('e7a10000-0000-4000-8000-000000000003', 'Vendedor B')
on conflict (id) do nothing;
insert into public.crm_empresas(id, name, slug, active) values
('e7a10000-0000-4000-8000-000000000001', 'Hardening A', 'hardening-a', true),
('e7a10000-0000-4000-8000-000000000101', 'Hardening B', 'hardening-b', true);
insert into public.crm_empresa_members(empresa_id, user_id, role, active) values
('e7a10000-0000-4000-8000-000000000001', 'e7a10000-0000-4000-8000-000000000002', 'seller', true),
('e7a10000-0000-4000-8000-000000000101', 'e7a10000-0000-4000-8000-000000000003', 'seller', true);
insert into public.user_roles(user_id, role) values
('e7a10000-0000-4000-8000-000000000002', 'seller'::public.app_role),
('e7a10000-0000-4000-8000-000000000003', 'seller'::public.app_role);
insert into public.pipelines(id, name, owner_id, position, empresa_id) values
('e7a10000-0000-4000-8000-000000000010', 'Pipeline A', 'e7a10000-0000-4000-8000-000000000002', 0,
 'e7a10000-0000-4000-8000-000000000001'),
('e7a10000-0000-4000-8000-000000000110', 'Pipeline B', 'e7a10000-0000-4000-8000-000000000003', 0,
 'e7a10000-0000-4000-8000-000000000101');
insert into public.pipeline_stages(id, pipeline_id, name, position, color, empresa_id) values
('e7a10000-0000-4000-8000-000000000011', 'e7a10000-0000-4000-8000-000000000010', 'Novo', 0, '#64748b',
 'e7a10000-0000-4000-8000-000000000001'),
('e7a10000-0000-4000-8000-000000000111', 'e7a10000-0000-4000-8000-000000000110', 'Novo', 0, '#64748b',
 'e7a10000-0000-4000-8000-000000000101');
-- A seller works a pipeline through pipeline_sellers (private.can_access_pipeline).
insert into public.pipeline_sellers(pipeline_id, seller_id, position, empresa_id) values
('e7a10000-0000-4000-8000-000000000010', 'e7a10000-0000-4000-8000-000000000002', 0,
 'e7a10000-0000-4000-8000-000000000001'),
('e7a10000-0000-4000-8000-000000000110', 'e7a10000-0000-4000-8000-000000000003', 0,
 'e7a10000-0000-4000-8000-000000000101');
insert into public.crm_leads(id, empresa_id, pipeline_id, stage_id, contact_name, assigned_seller_id, lifecycle_status) values
('e7a10000-0000-4000-8000-000000000020', 'e7a10000-0000-4000-8000-000000000001', 'e7a10000-0000-4000-8000-000000000010',
 'e7a10000-0000-4000-8000-000000000011', 'Lead A', 'e7a10000-0000-4000-8000-000000000002', 'active'),
('e7a10000-0000-4000-8000-000000000120', 'e7a10000-0000-4000-8000-000000000101', 'e7a10000-0000-4000-8000-000000000110',
 'e7a10000-0000-4000-8000-000000000111', 'Lead B', 'e7a10000-0000-4000-8000-000000000003', 'active');
set local session_replication_role = origin;

insert into private.eva_sales_proposal_price_tiers
  (empresa_id, customer_kind, plan_code, min_lives, max_lives, unit_amount_cents, source, effective_from)
values
('e7a10000-0000-4000-8000-000000000001', 'PERSON', 'INDIVIDUAL', 1, 1, 3990, 'test', date '2026-10-15'),
('e7a10000-0000-4000-8000-000000000001', 'COMPANY', 'COMPANY_LIVES', 5, 25, 2490, 'test', date '2026-10-15');

-- ---------------------------------------------------------------------------
-- anon, as PostgREST would run it.
-- ---------------------------------------------------------------------------
select set_config('request.jwt.claims', '{"role":"anon"}', true);
set local role anon;
select throws_ok($$select count(*) from public.crm_leads$$, '42501', null, 'anon cannot read leads');
select throws_ok($$select count(*) from public.profiles$$, '42501', null, 'anon cannot read profiles');
select throws_ok($$delete from public.messages$$, '42501', null, 'anon cannot delete messages');
select throws_ok($$select public.eva_seller_my_proposals('e7a10000-0000-4000-8000-000000000001')$$,
  '42501', null, 'anon cannot call seller RPCs');
select is(public.eva_patient_auth_session_gate(), true, 'anon still runs the patient session gate');
reset role;

-- ---------------------------------------------------------------------------
-- CRM as a logged-in seller: RLS still lets the seller work on the own lead
-- and still hides the other empresa.
-- ---------------------------------------------------------------------------
select set_config('request.jwt.claim.sub', 'e7a10000-0000-4000-8000-000000000002', true);
select set_config('request.jwt.claims',
  '{"sub":"e7a10000-0000-4000-8000-000000000002","role":"authenticated"}', true);
set local role authenticated;
select is(
  (select array_agg(id::text order by id) from public.crm_leads
   where id in ('e7a10000-0000-4000-8000-000000000020', 'e7a10000-0000-4000-8000-000000000120')),
  array['e7a10000-0000-4000-8000-000000000020'],
  'seller A sees the own lead and not the lead of empresa B');
with changed as (
     update public.crm_leads set contact_name = 'Lead A renomeado'
     where id = 'e7a10000-0000-4000-8000-000000000020' returning 1)
select is((select count(*)::integer from changed), 1, 'seller A updates the own lead');
with changed as (
     update public.crm_leads set contact_name = 'invasao'
     where id = 'e7a10000-0000-4000-8000-000000000120' returning 1)
select is((select count(*)::integer from changed), 0, 'seller A cannot update the lead of empresa B');
select throws_ok($$truncate public.crm_leads$$, '42501', null, 'a seller cannot truncate leads');

-- Seller RPCs (proposal screen) as the logged-in seller.
select is(
  (public.eva_seller_proposal_quote('e7a10000-0000-4000-8000-000000000001', 'COMPANY', 'COMPANY_LIVES', 10)
   ->>'monthlyAmountCents')::bigint,
  24900::bigint, 'seller quote works as authenticated');
select is(
  public.eva_seller_proposal_save('e7a10000-0000-4000-8000-000000000001', jsonb_build_object(
    'leadId', 'e7a10000-0000-4000-8000-000000000020', 'customerKind', 'PERSON', 'planCode', 'INDIVIDUAL',
    'holderCpf', '529.982.247-25', 'send', true))->>'status',
  'SENT', 'seller saves and sends a proposal as authenticated');
select is(
  jsonb_array_length(public.eva_seller_my_proposals('e7a10000-0000-4000-8000-000000000001')),
  1, 'seller lists the own proposals as authenticated');
select is(
  public.eva_seller_commission_preview('e7a10000-0000-4000-8000-000000000001')->>'businessUnitId',
  null, 'franchise commission preview answers a seller outside a reseller as authenticated');

-- Profile: the seller edits the own name but not the own plan.
with changed as (
     update public.profiles set name = 'Vendedor A2'
     where id = 'e7a10000-0000-4000-8000-000000000002' returning 1)
select is((select count(*)::integer from changed), 1, 'a user still edits the own profile');
select throws_ok(
  $$update public.profiles set plan = 'enterprise' where id = 'e7a10000-0000-4000-8000-000000000002'$$,
  '42501', 'profile_plan_service_role_required', 'a user cannot change the own plan');
reset role;

-- Patient portal: the patient RPC runs its own guard (not a privilege error).
select set_config('request.jwt.claim.sub', 'e7a10000-0000-4000-8000-000000000009', true);
select set_config('request.jwt.claims',
  '{"sub":"e7a10000-0000-4000-8000-000000000009","role":"authenticated","session_id":"x"}', true);
set local role authenticated;
select throws_ok($$select public.eva_patient_sales_proposals()$$, '42501', 'patient_plan_access_denied',
  'the patient portal RPC is reachable and its own session guard decides');
reset role;

-- The server can still set a plan.
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
set local role service_role;
select lives_ok(
  $$update public.profiles set plan = 'pro' where id = 'e7a10000-0000-4000-8000-000000000002'$$,
  'service_role can change a plan');
reset role;
select is((select plan::text from public.profiles where id = 'e7a10000-0000-4000-8000-000000000002'),
  'pro', 'plan changed only by the server');

select * from finish();
rollback;
