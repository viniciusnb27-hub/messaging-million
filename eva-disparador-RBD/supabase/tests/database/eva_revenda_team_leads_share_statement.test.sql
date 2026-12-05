begin;

create extension if not exists pgtap with schema extensions;
select plan(54);

-- Fixture-only identifiers; everything rolls back with this transaction.
insert into auth.users (
  id, instance_id, aud, role, email, encrypted_password, email_confirmed_at,
  raw_app_meta_data, raw_user_meta_data, created_at, updated_at
) values
  ('e7070000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'rteam-owner@example.test', 'not-used', now(), '{"provider":"email"}', '{}'::jsonb, now(), now()),
  ('e7070000-0000-0000-0000-000000000002', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'rteam-leader-a@example.test', 'not-used', now(), '{"provider":"email"}', '{}'::jsonb, now(), now()),
  ('e7070000-0000-0000-0000-000000000003', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'rteam-leader-b@example.test', 'not-used', now(), '{"provider":"email"}', '{}'::jsonb, now(), now()),
  ('e7070000-0000-0000-0000-000000000004', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'rteam-seller-a@example.test', 'not-used', now(), '{"provider":"email"}', '{}'::jsonb, now(), now()),
  ('e7070000-0000-0000-0000-000000000005', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'rteam-seller-c@example.test', 'not-used', now(), '{"provider":"email"}', '{}'::jsonb, now(), now()),
  ('e7070000-0000-0000-0000-000000000006', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'rteam-seller-out@example.test', 'not-used', now(), '{"provider":"email"}', '{}'::jsonb, now(), now())
on conflict (id) do nothing;

insert into public.profiles (id, name, email, active) values
  ('e7070000-0000-0000-0000-000000000001', 'Team Owner', 'rteam-owner@example.test', true),
  ('e7070000-0000-0000-0000-000000000002', 'Team Leader A', 'rteam-leader-a@example.test', true),
  ('e7070000-0000-0000-0000-000000000003', 'Team Leader B', 'rteam-leader-b@example.test', true),
  ('e7070000-0000-0000-0000-000000000004', 'Seller A', 'rteam-seller-a@example.test', true),
  ('e7070000-0000-0000-0000-000000000005', 'Seller C', 'rteam-seller-c@example.test', true),
  ('e7070000-0000-0000-0000-000000000006', 'Seller Outside', 'rteam-seller-out@example.test', true)
on conflict (id) do update set name = excluded.name, email = excluded.email, active = true;

insert into public.crm_empresas (id, name, slug, active) values
  ('e7070000-0000-0000-0000-000000000010', 'Revenda Team Tenant', 'revenda-team-tenant', true)
on conflict (id) do update set active = true;

insert into public.crm_empresa_members (empresa_id, user_id, role, permissions, active) values
  ('e7070000-0000-0000-0000-000000000010', 'e7070000-0000-0000-0000-000000000001', 'admin', '{}'::jsonb, true),
  ('e7070000-0000-0000-0000-000000000010', 'e7070000-0000-0000-0000-000000000002', 'operator', '{}'::jsonb, true),
  ('e7070000-0000-0000-0000-000000000010', 'e7070000-0000-0000-0000-000000000003', 'operator', '{}'::jsonb, true),
  ('e7070000-0000-0000-0000-000000000010', 'e7070000-0000-0000-0000-000000000004', 'operator', '{}'::jsonb, true),
  ('e7070000-0000-0000-0000-000000000010', 'e7070000-0000-0000-0000-000000000005', 'operator', '{}'::jsonb, true),
  ('e7070000-0000-0000-0000-000000000010', 'e7070000-0000-0000-0000-000000000006', 'operator', '{}'::jsonb, true)
on conflict (empresa_id, user_id) do update set active = excluded.active;

insert into public.user_roles (user_id, role) values
  ('e7070000-0000-0000-0000-000000000001', 'c_level'),
  ('e7070000-0000-0000-0000-000000000002', 'franchise_manager'),
  ('e7070000-0000-0000-0000-000000000003', 'franchise_manager'),
  ('e7070000-0000-0000-0000-000000000004', 'seller'),
  ('e7070000-0000-0000-0000-000000000005', 'seller'),
  ('e7070000-0000-0000-0000-000000000006', 'seller')
on conflict do nothing;

insert into private.eva_c_level_owner(singleton, user_id, active, appointed_by, appointment_reason)
values (true, 'e7070000-0000-0000-0000-000000000001', true, 'e7070000-0000-0000-0000-000000000001', 'revenda team pgTAP owner')
on conflict (singleton) do update set user_id = excluded.user_id, active = true,
  appointed_by = excluded.appointed_by, appointment_reason = excluded.appointment_reason,
  revoked_at = null, revoked_by = null, revocation_reason = null;

insert into public.pipelines(id,name,owner_id,position,empresa_id)
values('e7070000-0000-0000-0000-000000000301','Revenda team pipeline','e7070000-0000-0000-0000-000000000001',0,'e7070000-0000-0000-0000-000000000010');
insert into public.pipeline_stages(id,pipeline_id,name,position,color,empresa_id)
values('e7070000-0000-0000-0000-000000000302','e7070000-0000-0000-0000-000000000301','New',0,'slate','e7070000-0000-0000-0000-000000000010');
-- Seller A and the outside seller already sell on this pipeline; seller C is seated on demand.
insert into public.pipeline_sellers(pipeline_id,seller_id,position,empresa_id) values
  ('e7070000-0000-0000-0000-000000000301','e7070000-0000-0000-0000-000000000004',0,'e7070000-0000-0000-0000-000000000010'),
  ('e7070000-0000-0000-0000-000000000301','e7070000-0000-0000-0000-000000000006',1,'e7070000-0000-0000-0000-000000000010');

select has_function('public', 'eva_revenda_team_member_set', array['uuid','uuid','uuid','boolean','text','text','text'], 'team member command exists');
select has_function('public', 'eva_revenda_reassign_lead', array['uuid','uuid','uuid','uuid','text','text'], 'lead reassignment command exists');
select has_function('public', 'eva_revenda_share_statement', array['uuid','uuid','date'], 'share statement exists');
select ok(
  not has_function_privilege('anon', 'public.eva_revenda_share_statement(uuid,uuid,date)', 'execute'),
  'anon cannot read a share statement'
);

-- Registering a reseller now also opens its own intake queue.
select set_config('request.jwt.claims', '{"sub":"e7070000-0000-0000-0000-000000000001","role":"authenticated"}', true);
set local role authenticated;
select lives_ok(
  $$select set_config('rteam.unit_a', public.eva_revenda_create(
    'e7070000-0000-0000-0000-000000000010','Revenda A','RTEAM-A',
    'e7070000-0000-0000-0000-000000000002','team pgTAP reseller','rteam-a-create-01')::text, true)$$,
  'owner registers reseller A'
);
reset role;
select set_config('rteam.unit_id', (current_setting('rteam.unit_a', true)::jsonb)->>'businessUnitId', true);
select set_config('rteam.team_id', (current_setting('rteam.unit_a', true)::jsonb)->>'teamId', true);
select set_config('rteam.queue_id', (select q.id::text from public.crm_lead_intake_queues q
  where q.commercial_team_id=current_setting('rteam.team_id', true)::uuid and q.active), true);
select is(
  (select count(*)::integer from public.crm_lead_intake_queues q
    where q.commercial_team_id=current_setting('rteam.team_id', true)::uuid and q.active
      and q.name='Revenda RTEAM-A - fila' and not q.is_default_inbound),
  1,
  'the reseller gets exactly one non-default intake queue'
);

-- Only the owner adds sellers; the candidates are company sellers.
select set_config('request.jwt.claims', '{"sub":"e7070000-0000-0000-0000-000000000001","role":"authenticated"}', true);
set local role authenticated;
select is(
  jsonb_array_length(public.eva_revenda_team_candidates('e7070000-0000-0000-0000-000000000010',
    current_setting('rteam.unit_id', true)::uuid)->'candidates'),
  4,
  'the three company sellers and the unit leader are candidates'
);
reset role;

select set_config('request.jwt.claims', '{"sub":"e7070000-0000-0000-0000-000000000002","role":"authenticated"}', true);
set local role authenticated;
select throws_ok(
  format($$select public.eva_revenda_team_member_set('e7070000-0000-0000-0000-000000000010',%L,'e7070000-0000-0000-0000-000000000004',true,null,'leader adds a seller','rteam-leader-add-01')$$,
    current_setting('rteam.unit_id', true)),
  '22023', 'revenda_contract_type_required', 'a new seller needs CLT or MEI'
);
reset role;

select set_config('request.jwt.claims', '{"sub":"e7070000-0000-0000-0000-000000000001","role":"authenticated"}', true);
set local role authenticated;
select lives_ok(
  format($$select public.eva_revenda_team_member_set('e7070000-0000-0000-0000-000000000010',%L,'e7070000-0000-0000-0000-000000000004',true,'MEI','owner adds seller A','rteam-owner-add-a')$$,
    current_setting('rteam.unit_id', true)),
  'owner adds seller A'
);
select lives_ok(
  format($$select public.eva_revenda_set_sales_ready('e7070000-0000-0000-0000-000000000010',%L,true,'team pgTAP release','rteam-ready-01')$$,
    current_setting('rteam.unit_id', true)),
  'owner releases reseller A for sales'
);
reset role;

-- The leader brings her own CLT seller and sets the month goal.
select set_config('request.jwt.claims', '{"sub":"e7070000-0000-0000-0000-000000000002","role":"authenticated"}', true);
set local role authenticated;
select lives_ok(
  format($$select public.eva_revenda_team_member_set('e7070000-0000-0000-0000-000000000010',%L,'e7070000-0000-0000-0000-000000000005',true,'CLT','leader adds seller C','rteam-leader-add-c')$$,
    current_setting('rteam.unit_id', true)),
  'the leader adds a company seller to her team as CLT'
);
select lives_ok(
  format($$select public.eva_revenda_seller_goal_set('e7070000-0000-0000-0000-000000000010',%L,'e7070000-0000-0000-0000-000000000005','2026-10-01',5000,'October goal for seller C','rteam-goal-c-10')$$,
    current_setting('rteam.unit_id', true)),
  'the leader sets the October goal of seller C'
);
reset role;
select set_config('request.jwt.claims', '{"sub":"e7070000-0000-0000-0000-000000000005","role":"authenticated"}', true);
set local role authenticated;
select throws_ok(
  format($$select public.eva_revenda_seller_goal_set('e7070000-0000-0000-0000-000000000010',%L,'e7070000-0000-0000-0000-000000000005','2026-10-01',0,'seller sets own goal','rteam-goal-self-01')$$,
    current_setting('rteam.unit_id', true)),
  '42501', 'revenda_manager_required', 'a seller cannot set their own goal'
);
reset role;
select is(
  (select contract_type from public.commercial_team_members
    where team_id=current_setting('rteam.team_id', true)::uuid and seller_user_id='e7070000-0000-0000-0000-000000000005'),
  'CLT',
  'the engagement type is stored on the team seat'
);
select is(
  (select active from public.crm_lead_intake_queue_members
    where queue_id=current_setting('rteam.queue_id', true)::uuid and seller_user_id='e7070000-0000-0000-0000-000000000004'),
  true,
  'an added seller joins the reseller queue'
);

select set_config('request.jwt.claims', '{"sub":"e7070000-0000-0000-0000-000000000004","role":"authenticated"}', true);
set local role authenticated;
select throws_ok(
  format($$select public.eva_revenda_team_member_set('e7070000-0000-0000-0000-000000000010',%L,'e7070000-0000-0000-0000-000000000005',false,null,'seller removes a peer','rteam-seller-off-01')$$,
    current_setting('rteam.unit_id', true)),
  '42501', 'revenda_manager_required', 'a seller cannot manage the team'
);
reset role;
select set_config('request.jwt.claims', '{"sub":"e7070000-0000-0000-0000-000000000003","role":"authenticated"}', true);
set local role authenticated;
select throws_ok(
  format($$select public.eva_revenda_team_member_set('e7070000-0000-0000-0000-000000000010',%L,'e7070000-0000-0000-0000-000000000005',false,null,'other leader removes','rteam-leaderb-off-01')$$,
    current_setting('rteam.unit_id', true)),
  '42501', 'revenda_manager_required', 'another reseller leader cannot manage this team'
);
reset role;

-- A prospect seller A registers for themselves belongs to the reseller.
select set_config('request.jwt.claims', '{"sub":"e7070000-0000-0000-0000-000000000004","role":"authenticated"}', true);
insert into public.crm_leads(id,empresa_id,pipeline_id,stage_id,contact_name,lifecycle_status,assigned_seller_id)
values('e7070000-0000-0000-0000-000000000401','e7070000-0000-0000-0000-000000000010','e7070000-0000-0000-0000-000000000301',
  'e7070000-0000-0000-0000-000000000302','Prospect of seller A','active','e7070000-0000-0000-0000-000000000004');
select is(
  (select claimed_from_queue_id::text from public.crm_leads where id='e7070000-0000-0000-0000-000000000401'),
  current_setting('rteam.queue_id', true),
  'a self-registered prospect is claimed from the reseller queue'
);
select ok(
  private.crm_franchise_queue_lead_visible('e7070000-0000-0000-0000-000000000010','e7070000-0000-0000-0000-000000000401',null),
  'the reseller seller sees their own reseller lead'
);
select set_config('request.jwt.claims', '{"sub":"e7070000-0000-0000-0000-000000000006","role":"authenticated"}', true);
select ok(
  not private.crm_franchise_queue_lead_visible('e7070000-0000-0000-0000-000000000010','e7070000-0000-0000-0000-000000000401',null),
  'a company seller outside the reseller does not see it'
);
-- The same insert by a server path (no session) keeps today's behaviour.
select set_config('request.jwt.claims', '{}', true);
insert into public.crm_leads(id,empresa_id,pipeline_id,stage_id,contact_name,lifecycle_status,assigned_seller_id)
values('e7070000-0000-0000-0000-000000000402','e7070000-0000-0000-0000-000000000010','e7070000-0000-0000-0000-000000000301',
  'e7070000-0000-0000-0000-000000000302','Server lead','active','e7070000-0000-0000-0000-000000000004');
select is(
  (select claimed_from_queue_id from public.crm_leads where id='e7070000-0000-0000-0000-000000000402'),
  null::uuid,
  'a server-created lead is never attributed to a reseller'
);

-- The leader deactivates seller A; the queue follows and visibility ends.
select set_config('request.jwt.claims', '{"sub":"e7070000-0000-0000-0000-000000000002","role":"authenticated"}', true);
set local role authenticated;
select lives_ok(
  format($$select public.eva_revenda_team_member_set('e7070000-0000-0000-0000-000000000010',%L,'e7070000-0000-0000-0000-000000000004',false,null,'seller A left the team','rteam-leader-off-a')$$,
    current_setting('rteam.unit_id', true)),
  'the leader deactivates seller A'
);
reset role;
select is(
  (select active from public.crm_lead_intake_queue_members
    where queue_id=current_setting('rteam.queue_id', true)::uuid and seller_user_id='e7070000-0000-0000-0000-000000000004'),
  false,
  'a deactivated seller leaves the reseller queue'
);
select set_config('request.jwt.claims', '{"sub":"e7070000-0000-0000-0000-000000000004","role":"authenticated"}', true);
select ok(
  not private.crm_franchise_queue_lead_visible('e7070000-0000-0000-0000-000000000010','e7070000-0000-0000-0000-000000000401',null),
  'a deactivated seller no longer sees the reseller lead'
);

-- Redistribution stays inside the team and keeps the reseller attribution.
select set_config('request.jwt.claims', '{"sub":"e7070000-0000-0000-0000-000000000002","role":"authenticated"}', true);
set local role authenticated;
select throws_ok(
  format($$select public.eva_revenda_reassign_lead('e7070000-0000-0000-0000-000000000010',%L,'e7070000-0000-0000-0000-000000000401','e7070000-0000-0000-0000-000000000006','move outside the team','rteam-move-out-01')$$,
    current_setting('rteam.unit_id', true)),
  '22023', 'revenda_seller_not_in_team', 'a lead cannot move to a seller outside the team'
);
select throws_ok(
  format($$select public.eva_revenda_reassign_lead('e7070000-0000-0000-0000-000000000010',%L,'e7070000-0000-0000-0000-000000000402','e7070000-0000-0000-0000-000000000005','move a corporate lead','rteam-move-corp-01')$$,
    current_setting('rteam.unit_id', true)),
  '22023', 'revenda_lead_not_found', 'a corporate lead cannot be taken by the reseller'
);
select lives_ok(
  format($$select public.eva_revenda_reassign_lead('e7070000-0000-0000-0000-000000000010',%L,'e7070000-0000-0000-0000-000000000401','e7070000-0000-0000-0000-000000000005','seller A left, seller C follows up','rteam-move-c-01')$$,
    current_setting('rteam.unit_id', true)),
  'the leader moves the lead to seller C'
);
select is(
  (public.eva_revenda_team_performance('e7070000-0000-0000-0000-000000000010', null, '2026-10-01')->'sellers'
    -> 0 ->> 'name'),
  'Seller C',
  'active sellers are listed first in the team numbers'
);
select is(
  (select (s->>'openLeads')::integer from jsonb_array_elements(
    public.eva_revenda_team_performance('e7070000-0000-0000-0000-000000000010', null, '2026-10-01')->'sellers') s
    where s->>'userId'='e7070000-0000-0000-0000-000000000005'),
  1,
  'seller C now has one open reseller lead'
);
reset role;
select is(
  (select assigned_seller_id::text||'|'||claimed_from_queue_id::text from public.crm_leads where id='e7070000-0000-0000-0000-000000000401'),
  'e7070000-0000-0000-0000-000000000005|'||current_setting('rteam.queue_id', true),
  'the moved lead keeps the reseller queue'
);
select is(
  (select count(*)::integer from public.crm_lead_audit_events
    where lead_id='e7070000-0000-0000-0000-000000000401' and action='lead_reassigned'),
  1,
  'the move is audited on the lead'
);

-- AI handoff: the original pipeline rotation runs first (stubbed here, because the
-- production body differs from the repository copy), then the wrapper hands the
-- new lead to the next reseller seller and records the reseller queue.
create or replace function public.create_crm_lead_for_transfer_pipeline_rr(_conversation_id uuid)
returns public.crm_leads language plpgsql security definer set search_path = '' as $stub$
declare v_lead public.crm_leads;
begin
  insert into public.crm_leads(empresa_id,pipeline_id,stage_id,contact_name,lifecycle_status,assigned_seller_id)
  values('e7070000-0000-0000-0000-000000000010','e7070000-0000-0000-0000-000000000301',
    'e7070000-0000-0000-0000-000000000302','AI handoff','active','e7070000-0000-0000-0000-000000000006')
  returning * into v_lead;
  return v_lead;
end; $stub$;
select set_config('request.jwt.claims', '{"sub":"e7070000-0000-0000-0000-000000000002","role":"authenticated"}', true);
set local role authenticated;
select lives_ok(
  format($$select public.eva_revenda_team_member_set('e7070000-0000-0000-0000-000000000010',%L,'e7070000-0000-0000-0000-000000000004',true,null,'seller A is back','rteam-leader-back-a')$$,
    current_setting('rteam.unit_id', true)),
  'the leader reactivates seller A and keeps the MEI type'
);
reset role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select set_config('rteam.handoff_1', (public.create_crm_lead_for_transfer(gen_random_uuid())).assigned_seller_id::text, true);
select set_config('rteam.handoff_2', (public.create_crm_lead_for_transfer(gen_random_uuid())).assigned_seller_id::text, true);
select is(
  (select array_agg(x order by x) from unnest(array[current_setting('rteam.handoff_1', true),
    current_setting('rteam.handoff_2', true)]) x),
  array['e7070000-0000-0000-0000-000000000004','e7070000-0000-0000-0000-000000000005'],
  'two handoffs go to the two active reseller sellers in rotation'
);
select is(
  (select count(*)::integer from public.crm_leads
    where contact_name='AI handoff' and claimed_from_queue_id=current_setting('rteam.queue_id', true)::uuid
      and lead_queue_id is null and assigned_seller_id<>'e7070000-0000-0000-0000-000000000006'),
  2,
  'a handed-off lead is attributed to the reseller queue, not the pipeline seller'
);
select ok(
  not has_function_privilege('authenticated', 'public.create_crm_lead_for_transfer(uuid)', 'execute'),
  'signed-in users cannot trigger an AI handoff'
);

-- A second reseller (leader B, seller D) is released: handoffs now alternate between resellers.
insert into auth.users (
  id, instance_id, aud, role, email, encrypted_password, email_confirmed_at,
  raw_app_meta_data, raw_user_meta_data, created_at, updated_at
) values ('e7070000-0000-0000-0000-000000000007', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'rteam-seller-d@example.test', 'not-used', now(), '{"provider":"email"}', '{}'::jsonb, now(), now())
on conflict (id) do nothing;
insert into public.profiles (id, name, email, active)
values ('e7070000-0000-0000-0000-000000000007', 'Seller D', 'rteam-seller-d@example.test', true)
on conflict (id) do update set active = true;
insert into public.crm_empresa_members (empresa_id, user_id, role, permissions, active)
values ('e7070000-0000-0000-0000-000000000010', 'e7070000-0000-0000-0000-000000000007', 'operator', '{}'::jsonb, true)
on conflict (empresa_id, user_id) do update set active = true;
insert into public.user_roles (user_id, role) values ('e7070000-0000-0000-0000-000000000007', 'seller')
on conflict do nothing;

select set_config('request.jwt.claims', '{"sub":"e7070000-0000-0000-0000-000000000001","role":"authenticated"}', true);
set local role authenticated;
select set_config('rteam.unit_b', public.eva_revenda_create(
  'e7070000-0000-0000-0000-000000000010','Revenda B','RTEAM-B',
  'e7070000-0000-0000-0000-000000000003','second pgTAP reseller','rteam-b-create-01')::text, true);
reset role;
select set_config('request.jwt.claims', '{"sub":"e7070000-0000-0000-0000-000000000003","role":"authenticated"}', true);
set local role authenticated;
select public.eva_revenda_team_member_set('e7070000-0000-0000-0000-000000000010',
  ((current_setting('rteam.unit_b', true)::jsonb)->>'businessUnitId')::uuid,
  'e7070000-0000-0000-0000-000000000007',true,'MEI','leader B adds seller D','rteam-b-add-d');
reset role;
select set_config('request.jwt.claims', '{"sub":"e7070000-0000-0000-0000-000000000001","role":"authenticated"}', true);
set local role authenticated;
select public.eva_revenda_set_sales_ready('e7070000-0000-0000-0000-000000000010',
  ((current_setting('rteam.unit_b', true)::jsonb)->>'businessUnitId')::uuid,true,'second reseller release','rteam-b-ready-01');
reset role;

select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select set_config('rteam.handoff_3', (public.create_crm_lead_for_transfer(gen_random_uuid())).id::text, true);
select set_config('rteam.handoff_4', (public.create_crm_lead_for_transfer(gen_random_uuid())).id::text, true);
select set_config('rteam.handoff_5', (public.create_crm_lead_for_transfer(gen_random_uuid())).id::text, true);
select is(
  (select array_agg(u.code order by x.n)
     from unnest(array[current_setting('rteam.handoff_3', true),current_setting('rteam.handoff_4', true),
       current_setting('rteam.handoff_5', true)]) with ordinality x(lead_id,n)
     join public.crm_leads l on l.id=x.lead_id::uuid
     join public.crm_lead_intake_queues q on q.id=l.claimed_from_queue_id
     join private.eva_business_units u on u.source_commercial_team_id=q.commercial_team_id),
  array['RTEAM-B','RTEAM-A','RTEAM-B'],
  'with two ready resellers the handoffs alternate between them, newest reseller first'
);
select is(
  (select assigned_seller_id from public.crm_leads where id=current_setting('rteam.handoff_3', true)::uuid),
  'e7070000-0000-0000-0000-000000000007'::uuid,
  'the second reseller handoff goes to its own active seller'
);

-- Share statement fixtures. Ordinary triggers/FKs are off only while inserting them.
set local session_replication_role = replica;
insert into private.eva_franchise_tax_references(id,empresa_id,version,tax_regime,regime_detail,rate_bps,effective_from,reason,command_id,approved_by)
values('e7070000-0000-0000-0000-000000000701','e7070000-0000-0000-0000-000000000010','tax-rteam-v1','SIMPLES_NACIONAL','Anexo V, faixa 1',1550,'2026-10-01','team pgTAP reference tax','e7070000-0000-0000-0000-000000000791','e7070000-0000-0000-0000-000000000001');
insert into private.eva_franchise_lsx_cost_references(id,empresa_id,version,tier_code,min_lives,max_lives,cost_per_life_cents,effective_from,reason,command_id,approved_by)
values('e7070000-0000-0000-0000-000000000702','e7070000-0000-0000-0000-000000000010','lsx-rteam-v1','UNDER_500',0,499,690,'2026-10-01','team pgTAP LSX reference','e7070000-0000-0000-0000-000000000792','e7070000-0000-0000-0000-000000000001');
insert into public.eva_finance_offers(id,empresa_id,name,billing_interval,amount_cents,active)
values('e7070000-0000-0000-0000-000000000801','e7070000-0000-0000-0000-000000000010','Plano Dual','monthly',5990,true);
insert into private.eva_patient_plan_offer_terms(offer_id,empresa_id,product_id,plan_code,amount_cents,total_lives,approval_command_id,approval_version,approved_by)
values('e7070000-0000-0000-0000-000000000801','e7070000-0000-0000-0000-000000000010','e7070000-0000-0000-0000-000000000802','DUAL',5990,2,'e7070000-0000-0000-0000-000000000803','rteam-test','e7070000-0000-0000-0000-000000000001');
insert into public.eva_finance_customers(id,empresa_id,person_kind,legal_name,legacy_source,legacy_id) values
  ('e7070000-0000-0000-0000-000000000501','e7070000-0000-0000-0000-000000000010','person','Revenda team customer','test','rteam-customer');
insert into public.eva_finance_contracts(id,empresa_id,customer_id,offer_id,seller_user_id,contract_number,status,gross_amount_cents,legacy_source,legacy_id,business_unit_id,commercial_snapshot) values
  ('e7070000-0000-0000-0000-000000000601','e7070000-0000-0000-0000-000000000010','e7070000-0000-0000-0000-000000000501',null,'e7070000-0000-0000-0000-000000000005','RT-1','active',3990,'test','rt-1',current_setting('rteam.unit_id', true)::uuid,'{"patientPlan":{"planCode":"INDIVIDUAL","totalLives":1}}'),
  ('e7070000-0000-0000-0000-000000000602','e7070000-0000-0000-0000-000000000010','e7070000-0000-0000-0000-000000000501','e7070000-0000-0000-0000-000000000801','e7070000-0000-0000-0000-000000000005','RT-2','active',5990,'test','rt-2',current_setting('rteam.unit_id', true)::uuid,'{}'),
  ('e7070000-0000-0000-0000-000000000603','e7070000-0000-0000-0000-000000000010','e7070000-0000-0000-0000-000000000501',null,'e7070000-0000-0000-0000-000000000005','RT-3','active',3990,'test','rt-3',current_setting('rteam.unit_id', true)::uuid,'{}');
insert into public.eva_finance_payments(id,empresa_id,installment_id,provider,provider_payment_id,status,amount_cents,paid_at) values
  ('e7070000-0000-0000-0000-000000000901','e7070000-0000-0000-0000-000000000010','e7070000-0000-0000-0000-000000000991','fixture','rteam-pay-1','confirmed',3990,'2026-10-10 15:00:00+00'),
  ('e7070000-0000-0000-0000-000000000902','e7070000-0000-0000-0000-000000000010','e7070000-0000-0000-0000-000000000992','fixture','rteam-pay-2','confirmed',5990,'2026-10-11 15:00:00+00'),
  ('e7070000-0000-0000-0000-000000000903','e7070000-0000-0000-0000-000000000010','e7070000-0000-0000-0000-000000000993','fixture','rteam-pay-3','confirmed',3990,'2026-10-12 15:00:00+00');
insert into public.eva_finance_receivables(empresa_id,payment_id,gross_amount_cents,tax_amount_cents,net_amount_cents,status,available_at,source_contract_id) values
  ('e7070000-0000-0000-0000-000000000010','e7070000-0000-0000-0000-000000000901',3990,0,3990,'available','2026-10-10 15:00:00+00','e7070000-0000-0000-0000-000000000601'),
  ('e7070000-0000-0000-0000-000000000010','e7070000-0000-0000-0000-000000000902',5990,0,5990,'available','2026-10-11 15:00:00+00','e7070000-0000-0000-0000-000000000602'),
  ('e7070000-0000-0000-0000-000000000010','e7070000-0000-0000-0000-000000000903',3990,0,3990,'available','2026-10-12 15:00:00+00','e7070000-0000-0000-0000-000000000603');
-- RT-3 is cancelled in November, inside its 3 commission months.
update public.eva_finance_contracts set status='cancelled',cancelled_at='2026-11-05 12:00:00+00'
 where id='e7070000-0000-0000-0000-000000000603';
set local session_replication_role = origin;

select set_config('request.jwt.claims', '{"sub":"e7070000-0000-0000-0000-000000000002","role":"authenticated"}', true);
set local role authenticated;
select lives_ok(
  $$select set_config('rteam.statement', public.eva_revenda_share_statement('e7070000-0000-0000-0000-000000000010', null, '2026-10-01')::text, true)$$,
  'the leader reads the month statement of their own reseller'
);
reset role;
-- 30% x (3990 - round(3990 x 15.5%) - 1 x 690) = 30% x 2682 = 805.
select is(
  (select (l->>'shareCents')::bigint from jsonb_array_elements(current_setting('rteam.statement', true)::jsonb->'lines') l
    where l->>'contractNumber'='RT-1'),
  805::bigint,
  'a checkout sale with lives on the contract previews 805'
);
-- 30% x (5990 - 928 - 2 x 690) = 30% x 3682 = 1105 (lives from the offer plan terms).
select is(
  (select l->>'coveredLivesSource'||'|'||(l->>'shareCents') from jsonb_array_elements(current_setting('rteam.statement', true)::jsonb->'lines') l
    where l->>'contractNumber'='RT-2'),
  'offer|1105',
  'a seller-assisted sale takes the lives from the offer and previews 1105'
);
select is(
  (select l->>'status' from jsonb_array_elements(current_setting('rteam.statement', true)::jsonb->'lines') l
    where l->>'contractNumber'='RT-3'),
  'missing_lives',
  'a contract without lives evidence shows no share instead of guessing'
);
select is(
  (current_setting('rteam.statement', true)::jsonb->'totals'->>'shareCents')::bigint,
  1910::bigint,
  'the month share preview totals 805 + 1105'
);
select is(
  current_setting('rteam.statement', true)::jsonb->'payout'->>'status',
  'paused',
  'the payout stays paused'
);

select set_config('request.jwt.claims', '{"sub":"e7070000-0000-0000-0000-000000000003","role":"authenticated"}', true);
set local role authenticated;
select throws_ok(
  format($$select public.eva_revenda_share_statement('e7070000-0000-0000-0000-000000000010', %L, '2026-10-01')$$,
    current_setting('rteam.unit_id', true)),
  '42501', 'Sem acesso a unidade', 'another reseller leader cannot read this statement'
);
reset role;
select set_config('request.jwt.claims', '{"sub":"e7070000-0000-0000-0000-000000000005","role":"authenticated"}', true);
set local role authenticated;
select throws_ok(
  $$select public.eva_revenda_share_statement('e7070000-0000-0000-0000-000000000010', null, '2026-10-01')$$,
  '42501', 'revenda_explicit_assignment_required', 'a seller cannot read the reseller statement'
);
reset role;

-- Seller commission owed by the reseller. Seller C is CLT with a 5000 goal in October:
-- RT-1 3990 stays under the goal (0), RT-2 5990 earns its excess 4980, RT-3 3990 earns all.
-- Each is paid in 3 monthly thirds: October due = 1660 + 1330 = 2990.
select set_config('request.jwt.claims', '{"sub":"e7070000-0000-0000-0000-000000000005","role":"authenticated"}', true);
set local role authenticated;
select lives_ok(
  $$select set_config('rteam.seller_c', public.eva_seller_commission_preview('e7070000-0000-0000-0000-000000000010', '2026-10-01')::text, true)$$,
  'seller C reads their own commission'
);
reset role;
select is(
  (current_setting('rteam.seller_c', true)::jsonb->>'contractType')||'|'||
  (current_setting('rteam.seller_c', true)::jsonb->>'commissionDueCents')||'|'||
  (current_setting('rteam.seller_c', true)::jsonb->>'goalProgressPercent'),
  'CLT|2990|279',
  'a CLT seller earns only above the goal, in thirds, with goal progress'
);
-- RT-3 is cancelled in November: its November and December thirds are cancelled.
select is(
  (current_setting('rteam.seller_c', true)::jsonb->>'upcomingCents')::bigint,
  3320::bigint,
  'only the RT-2 thirds stay scheduled after the RT-3 cancellation'
);
select set_config('request.jwt.claims', '{"sub":"e7070000-0000-0000-0000-000000000002","role":"authenticated"}', true);
set local role authenticated;
select is(
  (select (s->>'commissionDueCents')||'|'||(s->>'cancelledCents') from jsonb_array_elements(
    public.eva_revenda_seller_commission_statement('e7070000-0000-0000-0000-000000000010', null, '2026-11-01')->'sellers') s
    where s->>'userId'='e7070000-0000-0000-0000-000000000005'),
  '1660|1330',
  'in November the reseller owes the RT-2 third and the RT-3 third is cancelled'
);
reset role;
select set_config('request.jwt.claims', '{"sub":"e7070000-0000-0000-0000-000000000006","role":"authenticated"}', true);
set local role authenticated;
select is(
  public.eva_seller_commission_preview('e7070000-0000-0000-0000-000000000010', '2026-10-01')->>'status',
  'not_franchise_seller',
  'a company seller outside any reseller gets no reseller commission'
);
reset role;
select set_config('request.jwt.claims', '{"sub":"e7070000-0000-0000-0000-000000000003","role":"authenticated"}', true);
set local role authenticated;
select throws_ok(
  format($$select public.eva_revenda_seller_commission_statement('e7070000-0000-0000-0000-000000000010', %L, '2026-10-01')$$,
    current_setting('rteam.unit_id', true)),
  '42501', 'Sem acesso a unidade', 'another reseller leader cannot read what this reseller owes'
);
reset role;

-- The frozen accrual uses the same lives fallback and the statement then shows it frozen.
select isnt(private.eva_franchise_accrue_share_for_payment('e7070000-0000-0000-0000-000000000902'), null,
  'a seller-assisted payment now accrues once the references exist');
select is(
  (select share_cents::text||'|'||(basis_snapshot->>'coveredLivesSource') from private.eva_franchise_share_entries
    where payment_id='e7070000-0000-0000-0000-000000000902'),
  '1105|offer',
  'the frozen entry matches the preview and records where the lives came from'
);

-- A post-paid company sale (20261019230200). 5 lives x 9,90 = 4950 a month, accepted
-- on 21/12: the first invoice is pro rata (4950 x 11/31 = 1756). MEI seller A earns
-- 100% of the monthly value, 4950, in thirds of 1650 from the payment month.
set local session_replication_role = replica;
insert into public.eva_finance_contracts(id,empresa_id,customer_id,seller_user_id,contract_number,status,gross_amount_cents,billing_interval,payment_terms,billing_mode,lives_count,monthly_amount_cents,legacy_source,legacy_id,business_unit_id) values
  ('e7070000-0000-0000-0000-000000000604','e7070000-0000-0000-0000-000000000010','e7070000-0000-0000-0000-000000000501','e7070000-0000-0000-0000-000000000004','RT-4','active',4950,'monthly','recurring','POSTPAID',5,4950,'test','rt-4',current_setting('rteam.unit_id', true)::uuid);
insert into public.eva_finance_payments(id,empresa_id,installment_id,provider,provider_payment_id,status,amount_cents,paid_at) values
  ('e7070000-0000-0000-0000-000000000904','e7070000-0000-0000-0000-000000000010','e7070000-0000-0000-0000-000000000994','fixture','rteam-pay-4','confirmed',1756,'2027-01-08 15:00:00+00');
insert into public.eva_finance_receivables(empresa_id,payment_id,gross_amount_cents,tax_amount_cents,net_amount_cents,status,available_at,source_contract_id) values
  ('e7070000-0000-0000-0000-000000000010','e7070000-0000-0000-0000-000000000904',1756,0,1756,'available','2027-01-08 15:00:00+00','e7070000-0000-0000-0000-000000000604');
set local session_replication_role = origin;
select set_config('request.jwt.claims', '{"sub":"e7070000-0000-0000-0000-000000000002","role":"authenticated"}', true);
set local role authenticated;
select is(
  (select (s->>'commissionDueCents')||'|'||(s->>'upcomingCents') from jsonb_array_elements(
    public.eva_revenda_seller_commission_statement('e7070000-0000-0000-0000-000000000010', null, '2027-01-01')->'sellers') s
    where s->>'userId'='e7070000-0000-0000-0000-000000000004'),
  '1650|3300',
  'a post-paid sale whose first invoice is pro rata still pays the MEI seller the full monthly value in thirds'
);
reset role;

select * from finish();
rollback;
