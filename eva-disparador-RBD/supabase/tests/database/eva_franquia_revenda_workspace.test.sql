begin;

create extension if not exists pgtap with schema extensions;
select plan(28);

-- Fixture-only identifiers; everything rolls back with this transaction.
insert into auth.users (
  id, instance_id, aud, role, email, encrypted_password, email_confirmed_at,
  raw_app_meta_data, raw_user_meta_data, created_at, updated_at
) values
  ('e5050000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'franquia-owner@example.test', 'not-used', now(), '{"provider":"email"}', '{}'::jsonb, now(), now()),
  ('e5050000-0000-0000-0000-000000000002', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'franquia-leader-a@example.test', 'not-used', now(), '{"provider":"email"}', '{}'::jsonb, now(), now()),
  ('e5050000-0000-0000-0000-000000000003', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'franquia-leader-b@example.test', 'not-used', now(), '{"provider":"email"}', '{}'::jsonb, now(), now()),
  ('e5050000-0000-0000-0000-000000000004', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'franquia-seller@example.test', 'not-used', now(), '{"provider":"email"}', '{}'::jsonb, now(), now()),
  ('e5050000-0000-0000-0000-000000000005', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'franquia-supervisor@example.test', 'not-used', now(), '{"provider":"email"}', '{}'::jsonb, now(), now())
on conflict (id) do nothing;

insert into public.profiles (id, name, email, active) values
  ('e5050000-0000-0000-0000-000000000001', 'Franquia Owner', 'franquia-owner@example.test', true),
  ('e5050000-0000-0000-0000-000000000002', 'Leader A', 'franquia-leader-a@example.test', true),
  ('e5050000-0000-0000-0000-000000000003', 'Leader B', 'franquia-leader-b@example.test', true),
  ('e5050000-0000-0000-0000-000000000004', 'Seller A', 'franquia-seller@example.test', true),
  ('e5050000-0000-0000-0000-000000000005', 'Plain Supervisor', 'franquia-supervisor@example.test', true)
on conflict (id) do update set name = excluded.name, email = excluded.email, active = true;

insert into public.crm_empresas (id, name, slug, active) values
  ('e5050000-0000-0000-0000-000000000010', 'Franquia Tenant', 'franquia-tenant', true)
on conflict (id) do update set active = true;

insert into public.crm_empresa_members (empresa_id, user_id, role, permissions, active) values
  ('e5050000-0000-0000-0000-000000000010', 'e5050000-0000-0000-0000-000000000001', 'admin', '{}'::jsonb, true),
  ('e5050000-0000-0000-0000-000000000010', 'e5050000-0000-0000-0000-000000000002', 'operator', '{}'::jsonb, true),
  ('e5050000-0000-0000-0000-000000000010', 'e5050000-0000-0000-0000-000000000003', 'operator', '{}'::jsonb, true),
  ('e5050000-0000-0000-0000-000000000010', 'e5050000-0000-0000-0000-000000000004', 'operator', '{}'::jsonb, true),
  ('e5050000-0000-0000-0000-000000000010', 'e5050000-0000-0000-0000-000000000005', 'operator', '{}'::jsonb, true)
on conflict (empresa_id, user_id) do update set active = excluded.active;

insert into public.user_roles (user_id, role) values
  ('e5050000-0000-0000-0000-000000000001', 'c_level'),
  ('e5050000-0000-0000-0000-000000000002', 'franchise_manager'),
  ('e5050000-0000-0000-0000-000000000003', 'franchise_manager'),
  ('e5050000-0000-0000-0000-000000000004', 'seller'),
  ('e5050000-0000-0000-0000-000000000005', 'supervisor')
on conflict do nothing;

insert into private.eva_c_level_owner(singleton, user_id, active, appointed_by, appointment_reason)
values (true, 'e5050000-0000-0000-0000-000000000001', true, 'e5050000-0000-0000-0000-000000000001', 'franquia pgTAP owner')
on conflict (singleton) do update set user_id = excluded.user_id, active = true,
  appointed_by = excluded.appointed_by, appointment_reason = excluded.appointment_reason,
  revoked_at = null, revoked_by = null, revocation_reason = null;

-- Unit B belongs to Leader B and holds data Leader A must never see.
insert into private.eva_business_units (
  id, empresa_id, code, name, unit_type, consolidation_mode, ownership_percent, external_share_bps,
  supervisor_user_id, franchise_owner_user_id, active
) values (
  'e5050000-0000-0000-0000-000000000201', 'e5050000-0000-0000-0000-000000000010', 'FRANQUIA-B',
  'Franquia B', 'franchise_external', 'management_only', 0, 3000,
  'e5050000-0000-0000-0000-000000000003', 'e5050000-0000-0000-0000-000000000003', true
) on conflict (id) do update set active = true;

select has_function('public', 'eva_revenda_create', array['uuid','text','text','uuid','text','text'], 'reseller create command exists');
select has_function('public', 'eva_revenda_set_sales_ready', array['uuid','uuid','boolean','text','text'], 'sales-ready command exists');
select has_function('public', 'eva_revenda_workspace', array['uuid','uuid','date'], 'scoped franchise workspace exists');
select has_column('public', 'eva_finance_contracts', 'business_unit_id', 'contracts carry a server-stamped business unit');
select ok(
  not has_function_privilege('anon', 'public.eva_revenda_workspace(uuid,uuid,date)', 'execute'),
  'anon cannot execute the franchise workspace'
);

-- Only the appointed owner registers resellers.
select set_config('request.jwt.claims', '{"sub":"e5050000-0000-0000-0000-000000000002","role":"authenticated"}', true);
set local role authenticated;
select throws_ok(
  $$select public.eva_revenda_create('e5050000-0000-0000-0000-000000000010','Self Made','SELF01','e5050000-0000-0000-0000-000000000002','self registration attempt','self-create-key-01')$$,
  '42501', 'revenda_owner_required', 'a franchise leader cannot register a reseller'
);
reset role;

select set_config('request.jwt.claims', '{"sub":"e5050000-0000-0000-0000-000000000001","role":"authenticated"}', true);
set local role authenticated;
select throws_ok(
  $$select public.eva_revenda_create('e5050000-0000-0000-0000-000000000010','Supervisor Unit','SUPER01','e5050000-0000-0000-0000-000000000005','supervisor is not a franchise manager','super-create-key-01')$$,
  '42501', 'revenda_verified_leader_required', 'a leader without the franchise_manager role is rejected'
);
select lives_ok(
  $$select set_config('franquia_test.unit_a', public.eva_revenda_create(
    'e5050000-0000-0000-0000-000000000010','Franquia A','FRANQUIA-A',
    'e5050000-0000-0000-0000-000000000002','pilot reseller fixture','franquia-a-create-01')::text, true)$$,
  'owner registers the pilot reseller with an existing franchise manager'
);
select is(
  (current_setting('franquia_test.unit_a', true)::jsonb)->>'salesReady', 'false',
  'a new reseller starts blocked for sales'
);
reset role;

-- Seller A joins unit A's team; a lead arrives through unit A's queue.
insert into public.commercial_team_members (team_id, seller_user_id, active)
values (((current_setting('franquia_test.unit_a', true)::jsonb)->>'teamId')::uuid, 'e5050000-0000-0000-0000-000000000004', true)
on conflict (team_id, seller_user_id) do update set active = true;
insert into public.pipelines(id,name,owner_id,position,empresa_id)
values('e5050000-0000-0000-0000-000000000301','Franquia pipeline','e5050000-0000-0000-0000-000000000001',0,'e5050000-0000-0000-0000-000000000010');
insert into public.pipeline_stages(id,pipeline_id,name,position,color,empresa_id)
values('e5050000-0000-0000-0000-000000000302','e5050000-0000-0000-0000-000000000301','New',0,'slate','e5050000-0000-0000-0000-000000000010');
insert into public.pipeline_sellers(pipeline_id,seller_id,position,empresa_id)
values('e5050000-0000-0000-0000-000000000301','e5050000-0000-0000-0000-000000000004',0,'e5050000-0000-0000-0000-000000000010');
insert into public.crm_lead_intake_queues(id,empresa_id,name,commercial_team_id,active)
values('e5050000-0000-0000-0000-000000000303','e5050000-0000-0000-0000-000000000010','Franquia A queue',
  ((current_setting('franquia_test.unit_a', true)::jsonb)->>'teamId')::uuid,true);
insert into public.crm_leads(id,empresa_id,pipeline_id,stage_id,contact_name,lifecycle_status,lead_queue_id,assigned_seller_id)
values('e5050000-0000-0000-0000-000000000401','e5050000-0000-0000-0000-000000000010','e5050000-0000-0000-0000-000000000301',
  'e5050000-0000-0000-0000-000000000302','Franquia A lead','active','e5050000-0000-0000-0000-000000000303','e5050000-0000-0000-0000-000000000004');
insert into public.eva_finance_customers(id,empresa_id,person_kind,legal_name,source_lead_id,legacy_source,legacy_id)
values('e5050000-0000-0000-0000-000000000501','e5050000-0000-0000-0000-000000000010','person','Franquia A customer',
  'e5050000-0000-0000-0000-000000000401','test','franquia-a-customer');
-- Unit B customer, assigned directly (legacy path) for the isolation checks.
insert into public.eva_finance_customers(id,empresa_id,person_kind,legal_name,legacy_source,legacy_id)
values('e5050000-0000-0000-0000-000000000502','e5050000-0000-0000-0000-000000000010','person','Franquia B secret customer','test','franquia-b-customer');
insert into private.eva_franchise_customer_assignments(empresa_id,business_unit_id,customer_id,active)
values('e5050000-0000-0000-0000-000000000010','e5050000-0000-0000-0000-000000000201','e5050000-0000-0000-0000-000000000502',true);

select throws_ok(
  $$insert into public.eva_finance_contracts(empresa_id,customer_id,source_lead_id,contract_number,status,gross_amount_cents,legacy_source,legacy_id)
    values('e5050000-0000-0000-0000-000000000010','e5050000-0000-0000-0000-000000000501','e5050000-0000-0000-0000-000000000401','FRQ-BLOCKED','draft',3990,'test','frq-blocked')$$,
  '42501', 'revenda_sales_not_certified', 'a sale from an uncertified reseller fails closed'
);
select throws_ok(
  $$insert into public.eva_finance_contracts(empresa_id,customer_id,contract_number,status,gross_amount_cents,legacy_source,legacy_id,business_unit_id)
    values('e5050000-0000-0000-0000-000000000010','e5050000-0000-0000-0000-000000000501','FRQ-FORGED','draft',3990,'test','frq-forged','e5050000-0000-0000-0000-000000000201')$$,
  '42501', 'revenda_origin_requires_server_capture', 'a writer cannot supply its own business unit'
);

select set_config('request.jwt.claims', '{"sub":"e5050000-0000-0000-0000-000000000002","role":"authenticated"}', true);
set local role authenticated;
select throws_ok(
  format($$select public.eva_revenda_set_sales_ready('e5050000-0000-0000-0000-000000000010',%L,true,'leader self release','leader-ready-key-01')$$,
    (current_setting('franquia_test.unit_a', true)::jsonb)->>'businessUnitId'),
  '42501', 'revenda_owner_required', 'a leader cannot release their own unit for sales'
);
reset role;

select set_config('request.jwt.claims', '{"sub":"e5050000-0000-0000-0000-000000000001","role":"authenticated"}', true);
set local role authenticated;
select lives_ok(
  format($$select public.eva_revenda_set_sales_ready('e5050000-0000-0000-0000-000000000010',%L,true,'pilot release fixture','owner-ready-key-01')$$,
    (current_setting('franquia_test.unit_a', true)::jsonb)->>'businessUnitId'),
  'owner releases the pilot reseller for sales'
);
reset role;

insert into public.eva_finance_contracts(id,empresa_id,customer_id,source_lead_id,contract_number,status,gross_amount_cents,legacy_source,legacy_id)
values('e5050000-0000-0000-0000-000000000601','e5050000-0000-0000-0000-000000000010','e5050000-0000-0000-0000-000000000501',
  'e5050000-0000-0000-0000-000000000401','FRQ-A-1','draft',3990,'test','frq-a-1');
select is(
  (select business_unit_id::text from public.eva_finance_contracts where id='e5050000-0000-0000-0000-000000000601'),
  (current_setting('franquia_test.unit_a', true)::jsonb)->>'businessUnitId',
  'the contract is stamped with the franchise of the lead queue'
);
select is(
  (select seller_user_id from public.eva_finance_contracts where id='e5050000-0000-0000-0000-000000000601'),
  'e5050000-0000-0000-0000-000000000004'::uuid,
  'the active team seller is recorded as the contract seller'
);
select is(
  (select count(*)::integer from private.eva_franchise_customer_assignments
    where business_unit_id=((current_setting('franquia_test.unit_a', true)::jsonb)->>'businessUnitId')::uuid
      and customer_id='e5050000-0000-0000-0000-000000000501' and active),
  1,
  'the customer joins the franchise portfolio'
);
select throws_ok(
  $$update public.eva_finance_contracts set business_unit_id=null where id='e5050000-0000-0000-0000-000000000601'$$,
  '42501', 'revenda_contract_origin_immutable', 'the stamped origin cannot be removed later'
);

-- Leader A sees only unit A.
select set_config('request.jwt.claims', '{"sub":"e5050000-0000-0000-0000-000000000002","role":"authenticated"}', true);
set local role authenticated;
select lives_ok(
  $$select set_config('franquia_test.ws_a', public.eva_revenda_workspace('e5050000-0000-0000-0000-000000000010', null, '2026-10-01')::text, true)$$,
  'leader A resolves their own franchise without passing an id'
);
select is(
  (current_setting('franquia_test.ws_a', true)::jsonb)->'unit'->>'id',
  (current_setting('franquia_test.unit_a', true)::jsonb)->>'businessUnitId',
  'the implicit workspace is unit A'
);
select is(
  (select count(*)::integer from jsonb_array_elements((current_setting('franquia_test.ws_a', true)::jsonb)->'leads') l
    where l->>'id'='e5050000-0000-0000-0000-000000000401'),
  1,
  'leader A sees the lead of their queue'
);
select is(
  (select count(*)::integer from jsonb_array_elements((current_setting('franquia_test.ws_a', true)::jsonb)->'customers') c
    where c->>'id'='e5050000-0000-0000-0000-000000000502'),
  0,
  'unit B customers never appear in unit A workspace'
);
select is(
  (current_setting('franquia_test.ws_a', true)::jsonb)->>'shareBasisStatus',
  'pending_verified_nf_lsx_basis',
  'the share basis stays pending under the PR #426 gate'
);
select throws_ok(
  $$select public.eva_revenda_workspace('e5050000-0000-0000-0000-000000000010', 'e5050000-0000-0000-0000-000000000201', '2026-10-01')$$,
  '42501', 'Sem acesso a unidade', 'leader A cannot open unit B by explicit id'
);
select throws_ok(
  $$select public.eva_revenda_commission_sources('e5050000-0000-0000-0000-000000000010', 'e5050000-0000-0000-0000-000000000201', '2026-10-01')$$,
  '42501', 'Sem acesso a unidade', 'leader A cannot read unit B commission sources'
);
select throws_ok(
  $$select public.eva_revenda_management_summary('e5050000-0000-0000-0000-000000000010')$$,
  '42501', 'revenda_owner_required', 'leader A cannot list all resellers'
);
reset role;

-- Leader B sees only unit B, and not unit A's lead or customer.
select set_config('request.jwt.claims', '{"sub":"e5050000-0000-0000-0000-000000000003","role":"authenticated"}', true);
set local role authenticated;
select is(
  (public.eva_revenda_workspace('e5050000-0000-0000-0000-000000000010', null, '2026-10-01')->'unit'->>'id'),
  'e5050000-0000-0000-0000-000000000201',
  'leader B resolves unit B'
);
select throws_ok(
  format($$select public.eva_revenda_workspace('e5050000-0000-0000-0000-000000000010', %L, '2026-10-01')$$,
    (current_setting('franquia_test.unit_a', true)::jsonb)->>'businessUnitId'),
  '42501', 'Sem acesso a unidade', 'leader B cannot open unit A by explicit id'
);
reset role;

-- A seller has no franchise read scope.
select set_config('request.jwt.claims', '{"sub":"e5050000-0000-0000-0000-000000000004","role":"authenticated"}', true);
set local role authenticated;
select throws_ok(
  $$select public.eva_revenda_workspace('e5050000-0000-0000-0000-000000000010', null, '2026-10-01')$$,
  '42501', 'revenda_explicit_assignment_required', 'a seller cannot resolve any franchise workspace'
);
reset role;

select * from finish();
rollback;
