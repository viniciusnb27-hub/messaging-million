begin;

create extension if not exists pgtap with schema extensions;
select plan(35);

-- All identities and CRM records are isolated to this transaction.  The test
-- deliberately uses Supabase JWT claims plus the authenticated database role;
-- it does not stub auth.uid() or any authorization helper.
set local session_replication_role = replica;

insert into auth.users(
  id, instance_id, aud, role, email, encrypted_password, email_confirmed_at,
  raw_app_meta_data, raw_user_meta_data, created_at, updated_at
) values
  ('c9050000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'commercial-owner@example.test', 'not-used', now(), '{"provider":"email"}'::jsonb, '{}'::jsonb, now(), now()),
  ('c9050000-0000-0000-0000-000000000002', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'commercial-seller-a@example.test', 'not-used', now(), '{"provider":"email"}'::jsonb, '{}'::jsonb, now(), now()),
  ('c9050000-0000-0000-0000-000000000003', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'commercial-seller-b@example.test', 'not-used', now(), '{"provider":"email"}'::jsonb, '{}'::jsonb, now(), now()),
  ('c9050000-0000-0000-0000-000000000004', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'commercial-supervisor@example.test', 'not-used', now(), '{"provider":"email"}'::jsonb, '{}'::jsonb, now(), now())
on conflict (id) do nothing;

set local session_replication_role = origin;

insert into public.profiles(id, name, email, active) values
  ('c9050000-0000-0000-0000-000000000001', 'Commercial Owner', 'commercial-owner@example.test', true),
  ('c9050000-0000-0000-0000-000000000002', 'Commercial Seller A', 'commercial-seller-a@example.test', true),
  ('c9050000-0000-0000-0000-000000000003', 'Commercial Seller B', 'commercial-seller-b@example.test', true),
  ('c9050000-0000-0000-0000-000000000004', 'Commercial Supervisor', 'commercial-supervisor@example.test', true)
on conflict (id) do update set active = true;

insert into public.crm_empresas(id, name, slug, active) values
  ('c9050000-0000-0000-0000-000000000101', 'Commercial Scope A', 'commercial-scope-a', true),
  ('c9050000-0000-0000-0000-000000000102', 'Commercial Scope B', 'commercial-scope-b', true)
on conflict (id) do update set active = true;

insert into public.crm_empresa_members(empresa_id, user_id, role, permissions, active) values
  ('c9050000-0000-0000-0000-000000000101', 'c9050000-0000-0000-0000-000000000001', 'admin', '{}'::jsonb, true),
  ('c9050000-0000-0000-0000-000000000101', 'c9050000-0000-0000-0000-000000000002', 'seller', '{}'::jsonb, true),
  ('c9050000-0000-0000-0000-000000000101', 'c9050000-0000-0000-0000-000000000003', 'seller', '{}'::jsonb, true),
  ('c9050000-0000-0000-0000-000000000101', 'c9050000-0000-0000-0000-000000000004', 'operator', '{}'::jsonb, true),
  ('c9050000-0000-0000-0000-000000000102', 'c9050000-0000-0000-0000-000000000002', 'seller', '{}'::jsonb, true)
on conflict (empresa_id, user_id) do update set active = true, permissions = excluded.permissions;

insert into public.user_roles(user_id, role) values
  ('c9050000-0000-0000-0000-000000000001', 'c_level'::public.app_role),
  ('c9050000-0000-0000-0000-000000000002', 'seller'::public.app_role),
  ('c9050000-0000-0000-0000-000000000003', 'seller'::public.app_role),
  ('c9050000-0000-0000-0000-000000000004', 'supervisor'::public.app_role)
on conflict do nothing;

insert into private.eva_c_level_owner(singleton, user_id, active, appointed_by, appointment_reason)
values (true, 'c9050000-0000-0000-0000-000000000001', true, 'c9050000-0000-0000-0000-000000000001', 'isolated commercial authority owner fixture')
on conflict (singleton) do update set
  user_id = excluded.user_id,
  active = true,
  appointed_by = excluded.appointed_by,
  appointment_reason = excluded.appointment_reason;

insert into public.commercial_teams(id, empresa_id, name, supervisor_user_id, active)
values ('c9050000-0000-0000-0000-000000000111', 'c9050000-0000-0000-0000-000000000101', 'Commercial Scope Team', 'c9050000-0000-0000-0000-000000000004', true)
on conflict (id) do update set active = true, supervisor_user_id = excluded.supervisor_user_id;

insert into public.commercial_team_members(team_id, seller_user_id, active) values
  ('c9050000-0000-0000-0000-000000000111', 'c9050000-0000-0000-0000-000000000002', true),
  ('c9050000-0000-0000-0000-000000000111', 'c9050000-0000-0000-0000-000000000003', true)
on conflict (team_id, seller_user_id) do update set active = true;

insert into public.pipelines(id, name, owner_id, position, empresa_id) values
  ('c9050000-0000-0000-0000-000000000121', 'Commercial Scope Pipeline A', 'c9050000-0000-0000-0000-000000000001', 0, 'c9050000-0000-0000-0000-000000000101'),
  ('c9050000-0000-0000-0000-000000000122', 'Commercial Scope Pipeline B', 'c9050000-0000-0000-0000-000000000002', 0, 'c9050000-0000-0000-0000-000000000102');

insert into public.pipeline_stages(id, pipeline_id, name, position, color, empresa_id) values
  ('c9050000-0000-0000-0000-000000000131', 'c9050000-0000-0000-0000-000000000121', 'New', 0, '#2563eb', 'c9050000-0000-0000-0000-000000000101'),
  ('c9050000-0000-0000-0000-000000000132', 'c9050000-0000-0000-0000-000000000122', 'New', 0, '#2563eb', 'c9050000-0000-0000-0000-000000000102');

insert into public.pipeline_sellers(pipeline_id, seller_id, position, empresa_id) values
  ('c9050000-0000-0000-0000-000000000121', 'c9050000-0000-0000-0000-000000000002', 0, 'c9050000-0000-0000-0000-000000000101'),
  ('c9050000-0000-0000-0000-000000000121', 'c9050000-0000-0000-0000-000000000003', 1, 'c9050000-0000-0000-0000-000000000101'),
  ('c9050000-0000-0000-0000-000000000122', 'c9050000-0000-0000-0000-000000000002', 0, 'c9050000-0000-0000-0000-000000000102')
on conflict (pipeline_id, seller_id) do update set
  position = excluded.position,
  empresa_id = excluded.empresa_id;

insert into public.crm_leads(
  id, empresa_id, pipeline_id, stage_id, contact_name, assigned_seller_id, lifecycle_status
) values
  ('c9050000-0000-0000-0000-000000000201', 'c9050000-0000-0000-0000-000000000101', 'c9050000-0000-0000-0000-000000000121', 'c9050000-0000-0000-0000-000000000131', 'Seller A lead', 'c9050000-0000-0000-0000-000000000002', 'active'),
  ('c9050000-0000-0000-0000-000000000202', 'c9050000-0000-0000-0000-000000000101', 'c9050000-0000-0000-0000-000000000121', 'c9050000-0000-0000-0000-000000000131', 'Seller B lead', 'c9050000-0000-0000-0000-000000000003', 'active'),
  ('c9050000-0000-0000-0000-000000000203', 'c9050000-0000-0000-0000-000000000101', 'c9050000-0000-0000-0000-000000000121', 'c9050000-0000-0000-0000-000000000131', 'Unassigned lead', null, 'active'),
  ('c9050000-0000-0000-0000-000000000204', 'c9050000-0000-0000-0000-000000000102', 'c9050000-0000-0000-0000-000000000122', 'c9050000-0000-0000-0000-000000000132', 'Company B lead', 'c9050000-0000-0000-0000-000000000002', 'active');

insert into public.eva_command_catalog(
  command_type, domain, record_type, mutation_mode, required_capability,
  risk_class, requires_human_approval, external_effect, active
) values (
  'test.crm.commercial-record-overwrite', 'CRM', 'TEST', 'UPSERT_RECORD',
  'sales.pipeline.manage', 'HIGH', false, false, true
)
on conflict (command_type) do update set
  domain = excluded.domain,
  record_type = excluded.record_type,
  mutation_mode = excluded.mutation_mode,
  required_capability = excluded.required_capability,
  risk_class = excluded.risk_class,
  requires_human_approval = excluded.requires_human_approval,
  external_effect = excluded.external_effect,
  active = true;

select ok(
  has_function_privilege('authenticated', 'public.eva_crm_set_commercial_authority(uuid,uuid,text,text,text,text)', 'EXECUTE'),
  'authenticated users reach the guarded commercial authority RPC'
);
select ok(
  not has_function_privilege('anon', 'public.eva_crm_set_commercial_authority(uuid,uuid,text,text,text,text)', 'EXECUTE'),
  'anon cannot call the commercial authority RPC'
);

select set_config('request.jwt.claims', '{"sub":"c9050000-0000-0000-0000-000000000002","role":"authenticated"}', true);
set local role authenticated;
select lives_ok(
  $$select public.eva_crm_set_commercial_authority('c9050000-0000-0000-0000-000000000101', 'c9050000-0000-0000-0000-000000000201', 'USER', 'USER', 'HUMAN_DIRECT', 'commercial-scope-own')$$,
  'assigned seller can update commercial authority for own lead'
);
reset role;
select is(
  (select jsonb_build_array(operational_owner, sale_actor, commercial_attribution) from public.crm_leads where id = 'c9050000-0000-0000-0000-000000000201'),
  jsonb_build_array('USER', 'USER', 'HUMAN_DIRECT'),
  'own seller update persists the governed commercial authority triad'
);
select is(
  (select external_effect from public.eva_commands where idempotency_key = 'commercial-scope-own'),
  false,
  'own seller authority command remains internal only'
);

select set_config('request.jwt.claims', '{"sub":"c9050000-0000-0000-0000-000000000003","role":"authenticated"}', true);
set local role authenticated;
select throws_ok(
  $$select public.eva_crm_set_commercial_authority('c9050000-0000-0000-0000-000000000101', 'c9050000-0000-0000-0000-000000000201', 'EVA', 'EVA', 'EVA_DIRECT', 'commercial-scope-cross-seller')$$,
  '42501',
  null::text,
  'other seller cannot update a lead outside the actor scope'
);
reset role;
select is((select operational_owner from public.crm_leads where id = 'c9050000-0000-0000-0000-000000000201'), 'USER', 'cross-seller denial leaves the lead unchanged');
select is((select count(*)::bigint from public.crm_lead_audit_events where lead_id = 'c9050000-0000-0000-0000-000000000201' and action = 'commercial_authority_set'), 1::bigint, 'cross-seller denial creates no audit event');
select is((select count(*)::bigint from public.eva_commands where idempotency_key = 'commercial-scope-cross-seller'), 0::bigint, 'cross-seller denial creates no command');

select set_config('request.jwt.claims', '{"sub":"c9050000-0000-0000-0000-000000000002","role":"authenticated"}', true);
set local role authenticated;
select throws_ok(
  $$select public.eva_crm_set_commercial_authority('c9050000-0000-0000-0000-000000000101', 'c9050000-0000-0000-0000-000000000203', 'EVA', 'EVA', 'EVA_DIRECT', 'commercial-scope-unassigned')$$,
  '42501',
  null::text,
  'seller cannot update an unassigned lead'
);
reset role;
select is((select operational_owner from public.crm_leads where id = 'c9050000-0000-0000-0000-000000000203'), null, 'unassigned denial leaves the lead unchanged');

select set_config('request.jwt.claims', '{"sub":"c9050000-0000-0000-0000-000000000002","role":"authenticated"}', true);
set local role authenticated;
select throws_ok(
  $$select public.eva_crm_set_commercial_authority('c9050000-0000-0000-0000-000000000102', 'c9050000-0000-0000-0000-000000000201', 'EVA', 'EVA', 'EVA_DIRECT', 'commercial-scope-company-mismatch')$$,
  '22023',
  null::text,
  'seller cannot target a lead through another company context'
);
reset role;
select is((select operational_owner from public.crm_leads where id = 'c9050000-0000-0000-0000-000000000201'), 'USER', 'company-context mismatch leaves source lead unchanged');

select set_config('request.jwt.claims', '{"sub":"c9050000-0000-0000-0000-000000000001","role":"authenticated"}', true);
set local role authenticated;
select lives_ok(
  $$select public.eva_crm_set_commercial_authority('c9050000-0000-0000-0000-000000000101', 'c9050000-0000-0000-0000-000000000202', 'TEAM', 'HYBRID', 'EVA_ASSISTED', 'commercial-scope-owner-cross')$$,
  'canonical owner can update another seller lead'
);
select lives_ok(
  $$select public.eva_crm_set_commercial_authority('c9050000-0000-0000-0000-000000000101', 'c9050000-0000-0000-0000-000000000203', 'UNASSIGNED', 'UNKNOWN', 'UNKNOWN', 'commercial-scope-owner-unassigned')$$,
  'canonical owner can update an unassigned lead'
);
reset role;

select set_config('request.jwt.claims', '{"sub":"c9050000-0000-0000-0000-000000000004","role":"authenticated"}', true);
set local role authenticated;
select throws_ok(
  $$select public.eva_crm_set_commercial_authority('c9050000-0000-0000-0000-000000000101', 'c9050000-0000-0000-0000-000000000202', 'TEAM', 'HYBRID', 'EVA_ASSISTED', 'commercial-scope-supervisor')$$,
  '42501',
  null::text,
  'supervisor team-read authority does not create commercial write authority'
);
reset role;
select is((select count(*)::bigint from public.eva_commands where idempotency_key = 'commercial-scope-supervisor'), 0::bigint, 'supervisor denial creates no command');

select set_config('request.jwt.claims', '{"sub":"c9050000-0000-0000-0000-000000000002","role":"authenticated"}', true);
set local role authenticated;
select lives_ok(
  $$select public.eva_command_submit('c9050000-0000-0000-0000-000000000101', 'crm.lead.commercial-authority.set', 'crm.lead', 'c9050000-0000-0000-0000-000000000201', null, jsonb_build_object('id', 'c9050000-0000-0000-0000-000000000201', 'customerId', 'c9050000-0000-0000-0000-000000000201', 'operationalOwner', 'USER', 'saleActor', 'USER', 'commercialAttribution', 'HUMAN_DIRECT'), 'BUSINESS_RULE', 'commercial-scope-direct-own', false)$$,
  'direct command with consistent target identifiers remains legitimate for the assigned seller'
);
reset role;
select is(
  (select record_type from public.eva_operational_records where id = 'c9050000-0000-0000-0000-000000000201'),
  'LEAD_COMMERCIAL_AUTHORITY',
  'legitimate direct command retains the protected typed record'
);

select set_config('request.jwt.claims', '{"sub":"c9050000-0000-0000-0000-000000000002","role":"authenticated"}', true);
set local role authenticated;
select throws_ok(
  $$select public.eva_command_submit('c9050000-0000-0000-0000-000000000101', 'crm.lead.commercial-authority.set', 'crm.lead', 'c9050000-0000-0000-0000-000000000202', null, jsonb_build_object('id', 'c9050000-0000-0000-0000-000000000202', 'operationalOwner', 'EVA', 'saleActor', 'EVA', 'commercialAttribution', 'EVA_DIRECT'), 'BUSINESS_RULE', 'commercial-scope-direct-cross-seller', false)$$,
  '42501',
  null::text,
  'direct command cannot bypass other-seller authority scope'
);
select throws_ok(
  $$select public.eva_command_submit('c9050000-0000-0000-0000-000000000101', 'crm.lead.commercial-authority.set', 'crm.lead', 'c9050000-0000-0000-0000-000000000201', null, jsonb_build_object('id', 'c9050000-0000-0000-0000-000000000202', 'operationalOwner', 'EVA', 'saleActor', 'EVA', 'commercialAttribution', 'EVA_DIRECT'), 'BUSINESS_RULE', 'commercial-scope-direct-mismatched-id', false)$$,
  '22023',
  null::text,
  'direct command rejects mismatched aggregate and payload lead IDs'
);
select throws_ok(
  $$select public.eva_command_submit('c9050000-0000-0000-0000-000000000101', 'test.crm.commercial-record-overwrite', 'crm.lead', 'c9050000-0000-0000-0000-000000000202', null, jsonb_build_object('id', 'c9050000-0000-0000-0000-000000000202', 'customerId', 'c9050000-0000-0000-0000-000000000202', 'title', 'attempt to overwrite seller B protected authority record', 'status', 'APPLIED'), 'BUSINESS_RULE', 'commercial-scope-generic-overwrite', false)$$,
  '42501',
  null::text,
  'another CRM command type cannot overwrite the protected commercial authority record'
);
reset role;
select is((select count(*)::bigint from public.eva_commands where idempotency_key in ('commercial-scope-direct-cross-seller', 'commercial-scope-direct-mismatched-id', 'commercial-scope-generic-overwrite')), 0::bigint, 'denied direct commands create no command records');
select is((select record_type from public.eva_operational_records where id = 'c9050000-0000-0000-0000-000000000202'), 'LEAD_COMMERCIAL_AUTHORITY', 'generic cross-seller command denial preserves the protected record type');
select is((select metadata->>'commercialAttribution' from public.eva_operational_records where id = 'c9050000-0000-0000-0000-000000000202'), 'EVA_ASSISTED', 'generic cross-seller command denial preserves commercial attribution metadata');

update public.crm_leads
set assigned_seller_id = 'c9050000-0000-0000-0000-000000000003'
where id = 'c9050000-0000-0000-0000-000000000201';
select set_config('request.jwt.claims', '{"sub":"c9050000-0000-0000-0000-000000000002","role":"authenticated"}', true);
set local role authenticated;
select throws_ok(
  $$select public.eva_crm_set_commercial_authority('c9050000-0000-0000-0000-000000000101', 'c9050000-0000-0000-0000-000000000201', 'USER', 'USER', 'HUMAN_DIRECT', 'commercial-scope-own')$$,
  '42501',
  null::text,
  'portfolio transfer revokes seller access before an old idempotency key can replay'
);
select throws_ok(
  $$select public.eva_command_submit('c9050000-0000-0000-0000-000000000101', 'crm.lead.commercial-authority.set', 'crm.lead', 'c9050000-0000-0000-0000-000000000201', null, jsonb_build_object('id', 'c9050000-0000-0000-0000-000000000201', 'customerId', 'c9050000-0000-0000-0000-000000000201', 'operationalOwner', 'USER', 'saleActor', 'USER', 'commercialAttribution', 'HUMAN_DIRECT'), 'BUSINESS_RULE', 'commercial-scope-own', false)$$,
  '42501',
  null::text,
  'portfolio transfer revokes direct command replay before idempotency lookup'
);
reset role;
select is((select count(*)::bigint from public.eva_commands where idempotency_key = 'commercial-scope-own'), 1::bigint, 'replay denial creates no second authority command after portfolio transfer');

-- A valid own-portfolio request must not borrow another lead's replay key.
update public.crm_leads set assigned_seller_id='c9050000-0000-0000-0000-000000000002'
where id='c9050000-0000-0000-0000-000000000203';
set local role authenticated;
select throws_ok(
  $$select public.eva_command_submit('c9050000-0000-0000-0000-000000000101', 'crm.lead.commercial-authority.set', 'crm.lead', 'c9050000-0000-0000-0000-000000000203', null, jsonb_build_object('id','c9050000-0000-0000-0000-000000000203','customerId','c9050000-0000-0000-0000-000000000203'), 'BUSINESS_RULE', 'commercial-scope-own', false)$$,
  '22023', null::text, 'own lead cannot reuse an idempotency key bound to another lead'
);
reset role;

insert into public.crm_leads(id,empresa_id,pipeline_id,stage_id,contact_name,assigned_seller_id,lifecycle_status)
values ('c9050000-0000-0000-0000-000000000205','c9050000-0000-0000-0000-000000000101','c9050000-0000-0000-0000-000000000121','c9050000-0000-0000-0000-000000000131','Typed collision fixture','c9050000-0000-0000-0000-000000000002','active');
insert into public.eva_command_catalog(command_type,domain,record_type,mutation_mode,required_capability,risk_class,requires_human_approval,external_effect)
values ('crm.partner.upsert','CRM','PARTNER','UPSERT_RECORD','sales.pipeline.manage','MEDIUM',false,false)
on conflict(command_type) do nothing;
set local role authenticated;
select lives_ok(
  $$select public.eva_command_submit('c9050000-0000-0000-0000-000000000101','crm.partner.upsert','crm.partner','c9050000-0000-0000-0000-000000000205',null,'{"title":"Ordinary partner","status":"OPEN"}'::jsonb,'BUSINESS_RULE','commercial-scope-partner',false)$$,
  'ordinary partner command remains available'
);
select throws_ok(
  $$select public.eva_crm_set_commercial_authority('c9050000-0000-0000-0000-000000000101','c9050000-0000-0000-0000-000000000205','USER','USER','HUMAN_DIRECT','commercial-scope-typed-collision')$$,
  '42501',null::text,'commercial authority cannot be materialized into a previously reserved partner record'
);
reset role;
select is((select commercial_attribution from public.crm_leads where id='c9050000-0000-0000-0000-000000000205'),null,'typed collision rolls back commercial lead mutation');

set local session_replication_role=replica;
insert into auth.users(id) values ('c9050000-0000-0000-0000-000000000005');
set local session_replication_role=origin;
insert into public.profiles(id,name,email,active) values ('c9050000-0000-0000-0000-000000000005','Noncanonical admin','commercial-admin@example.test',true);
insert into public.user_roles(user_id,role) values ('c9050000-0000-0000-0000-000000000005','admin'::public.app_role);
insert into public.crm_empresa_members(empresa_id,user_id,role,active) values ('c9050000-0000-0000-0000-000000000101','c9050000-0000-0000-0000-000000000005','admin',true);
select set_config('request.jwt.claims','{"sub":"c9050000-0000-0000-0000-000000000005","role":"authenticated"}',true);
set local role authenticated;
select throws_ok(
  $$update public.crm_leads set operational_owner='EVA',sale_actor='EVA',commercial_attribution='EVA_DIRECT' where id='c9050000-0000-0000-0000-000000000201'$$,
  '42501',null::text,'legacy CRM admin policy cannot bypass commercial portfolio authority'
);
select lives_ok(
  $$update public.crm_leads set contact_name='Ordinary admin edit preserved' where id='c9050000-0000-0000-0000-000000000201'$$,
  'ordinary noncommercial admin CRM edits remain available'
);
reset role;
select is((select commercial_attribution from public.crm_leads where id='c9050000-0000-0000-0000-000000000201'),'HUMAN_DIRECT','direct admin denial preserves commercial attribution');

select * from finish();
rollback;
