begin;

create extension if not exists pgtap with schema extensions;
select extensions.plan(30);

insert into auth.users(
  id, instance_id, aud, role, email, encrypted_password,
  email_confirmed_at, raw_app_meta_data, created_at, updated_at
) values
  ('c9100000-0000-4000-8000-000000000001', '00000000-0000-0000-0000-000000000000',
   'authenticated', 'authenticated', 'crm-archive-owner@example.test', 'unused',
   now(), '{"provider":"email"}', now(), now()),
  ('c9100000-0000-4000-8000-000000000002', '00000000-0000-0000-0000-000000000000',
   'authenticated', 'authenticated', 'crm-archive-patient@example.test', 'unused',
   now(), '{"provider":"email"}', now(), now());

insert into public.profiles(id, name, email, active) values
  ('c9100000-0000-4000-8000-000000000001', 'CRM archive synthetic owner', 'crm-archive-owner@example.test', true),
  ('c9100000-0000-4000-8000-000000000002', 'CRM archive synthetic patient', 'crm-archive-patient@example.test', true)
on conflict (id) do update set active = true;

insert into public.user_roles(user_id, role) values
  ('c9100000-0000-4000-8000-000000000001', 'c_level'),
  ('c9100000-0000-4000-8000-000000000002', 'client')
on conflict (user_id, role) do nothing;

insert into private.eva_c_level_owner(singleton, user_id, active, appointed_by, appointment_reason)
values (true, 'c9100000-0000-4000-8000-000000000001', true,
        'c9100000-0000-4000-8000-000000000001', 'Synthetic CRM archive pgTAP fixture')
on conflict (singleton) do update set user_id = excluded.user_id, active = true;

insert into public.crm_empresas(id, name, slug, active)
values ('8669ed16-61bf-41e1-a95a-35d27ea2972e', 'MobiMedical', 'mobimedical-67043320000108', true)
on conflict (id) do update set name = excluded.name, slug = excluded.slug, active = true;

insert into public.crm_empresa_members(empresa_id, user_id, role, active)
values ('8669ed16-61bf-41e1-a95a-35d27ea2972e', 'c9100000-0000-4000-8000-000000000001', 'admin', true)
on conflict (empresa_id, user_id) do update set role = 'admin', active = true;

insert into public.pipelines(id, name, owner_id, position, empresa_id)
values ('c8100000-0000-4000-8000-000000000001', 'CRM archive pgTAP pipeline',
        'c9100000-0000-4000-8000-000000000001', 1, '8669ed16-61bf-41e1-a95a-35d27ea2972e')
on conflict (id) do update set empresa_id = excluded.empresa_id;

insert into public.pipeline_stages(id, pipeline_id, name, position, empresa_id)
values ('c8100000-0000-4000-8000-000000000002', 'c8100000-0000-4000-8000-000000000001',
        'CRM archive pgTAP stage', 1, '8669ed16-61bf-41e1-a95a-35d27ea2972e')
on conflict (id) do update set empresa_id = excluded.empresa_id;

insert into public.agents(id, user_id, empresa_id, name, type, status)
values ('c7100000-0000-4000-8000-000000000001', 'c9100000-0000-4000-8000-000000000001',
        '8669ed16-61bf-41e1-a95a-35d27ea2972e', 'CRM archive synthetic agent', 'prospecting', 'active')
on conflict (id) do nothing;

insert into public.conversations(id, agent_id, empresa_id, contact_number, status)
values ('c7100000-0000-4000-8000-000000000002', 'c7100000-0000-4000-8000-000000000001',
        '8669ed16-61bf-41e1-a95a-35d27ea2972e', '5511988888888', 'closed')
on conflict (id) do nothing;

insert into public.crm_leads(id, pipeline_id, stage_id, contact_name, empresa_id, lifecycle_status)
values
  ('c6100000-0000-4000-8000-000000000001', 'c8100000-0000-4000-8000-000000000001',
   'c8100000-0000-4000-8000-000000000002', 'CRM archive eligible synthetic lead',
   '8669ed16-61bf-41e1-a95a-35d27ea2972e', 'active'),
  ('c6100000-0000-4000-8000-000000000002', 'c8100000-0000-4000-8000-000000000001',
   'c8100000-0000-4000-8000-000000000002', 'CRM archive linked synthetic patient',
   '8669ed16-61bf-41e1-a95a-35d27ea2972e', 'qualified'),
  ('c6100000-0000-4000-8000-000000000003', 'c8100000-0000-4000-8000-000000000001',
   'c8100000-0000-4000-8000-000000000002', 'CRM archive closed-conversation lead',
   '8669ed16-61bf-41e1-a95a-35d27ea2972e', 'qualified')
on conflict (id) do update set lifecycle_status = excluded.lifecycle_status;

update public.crm_leads
set conversation_id = 'c7100000-0000-4000-8000-000000000002', contact_number = '5511988888888'
where id = 'c6100000-0000-4000-8000-000000000003';

insert into public.eva_client_auth_links(empresa_id, client_id, user_id, status, created_by)
values ('8669ed16-61bf-41e1-a95a-35d27ea2972e', 'c6100000-0000-4000-8000-000000000002',
        'c9100000-0000-4000-8000-000000000002', 'ACTIVE', 'c9100000-0000-4000-8000-000000000001');

insert into public.crm_contact_suppressions(empresa_id, lead_id, channel, reason, source)
values ('8669ed16-61bf-41e1-a95a-35d27ea2972e', 'c6100000-0000-4000-8000-000000000001',
        'whatsapp', 'Synthetic opt-out preserved by archive', 'pgTAP');

select extensions.ok(
  not has_function_privilege('anon', 'public.eva_crm_mobimedical_lead_archive_preview(uuid)', 'EXECUTE'),
  'anon cannot preview the MobiMedical archive command'
);
select extensions.ok(
  not has_function_privilege('anon', 'public.eva_crm_mobimedical_lead_archive_for_actor(uuid,integer,text,text,text)', 'EXECUTE'),
  'anon cannot execute the archive command'
);
select extensions.ok(
  not has_function_privilege('service_role', 'public.eva_crm_mobimedical_lead_archive_preview(uuid)', 'EXECUTE')
  and not has_function_privilege('service_role', 'public.eva_crm_mobimedical_lead_archive_for_actor(uuid,integer,text,text,text)', 'EXECUTE')
  and not has_function_privilege('service_role', 'public.eva_crm_mobimedical_lead_archive_restore_for_actor(uuid,uuid,text,text)', 'EXECUTE'),
  'service role cannot invoke archive endpoints with an asserted human actor id'
);
select extensions.ok(
  not has_schema_privilege('authenticated', 'private', 'USAGE')
  and not has_function_privilege('authenticated', 'private.eva_crm_mobimedical_lead_archive_preview_for_actor(uuid)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'private.eva_crm_mobimedical_lead_archive_for_actor(uuid,integer,text,text,text)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'private.eva_crm_mobimedical_lead_archive_restore_for_actor(uuid,uuid,text,text)', 'EXECUTE'),
  'authenticated callers cannot access private archive internals directly'
);
select extensions.ok(
  has_function_privilege('authenticated', 'public.eva_crm_mobimedical_lead_archive_preview(uuid)', 'EXECUTE'),
  'authenticated users can reach the guarded C-Level preview wrapper'
);
select extensions.ok(
  has_function_privilege('authenticated', 'public.eva_crm_mobimedical_lead_archive_for_actor(uuid,integer,text,text,text)', 'EXECUTE')
  and has_function_privilege('authenticated', 'public.eva_crm_mobimedical_lead_archive_restore_for_actor(uuid,uuid,text,text)', 'EXECUTE'),
  'authenticated role can reach guarded archive and restore wrappers'
);
select extensions.ok(
  exists (
    select 1
    from pg_catalog.pg_trigger trigger_row
    join pg_catalog.pg_class child on child.oid = trigger_row.tgrelid
    where child.oid = 'public.eva_client_auth_links'::regclass
      and trigger_row.tgname like 'eva_mm_archive_guard_%'
      and not trigger_row.tgisinternal
  ),
  'active patient links have a late-reference guard'
);
select extensions.ok(
  not exists (
    select 1
    from pg_catalog.pg_trigger trigger_row
    where trigger_row.tgrelid = 'private.eva_crm_lead_archive_items'::regclass
      and trigger_row.tgname like 'eva_mm_archive_guard_%'
      and not trigger_row.tgisinternal
  ),
  'archive snapshot rows are not blocked by the late-reference guard'
);

select set_config('request.jwt.claim.sub', 'c9100000-0000-4000-8000-000000000001', true);
select set_config('request.jwt.claim.role', 'authenticated', true);
select set_config('request.jwt.claims', '{"sub":"c9100000-0000-4000-8000-000000000001","role":"authenticated"}', true);
set local role authenticated;

select set_config('request.jwt.claim.sub', 'c9100000-0000-4000-8000-000000000002', true);
select set_config('request.jwt.claims', '{"sub":"c9100000-0000-4000-8000-000000000002","role":"authenticated"}', true);
select extensions.throws_ok(
  $q$select public.eva_crm_mobimedical_lead_archive_preview('c9100000-0000-4000-8000-000000000001')$q$,
  '42501', 'crm_lead_archive_c_level_actor_required',
  'authenticated patient cannot impersonate the C-Level owner by supplying the owner UUID'
);
select set_config('request.jwt.claim.sub', 'c9100000-0000-4000-8000-000000000001', true);
select set_config('request.jwt.claims', '{"sub":"c9100000-0000-4000-8000-000000000001","role":"authenticated"}', true);
reset role;
select extensions.throws_ok(
  $q$update public.crm_leads set lifecycle_status = 'archived'
     where id = 'c6100000-0000-4000-8000-000000000002'$q$,
  '55000', 'crm_lead_archive_command_required',
  'direct archival cannot bypass the audited command'
);
select extensions.throws_ok(
  $q$update public.crm_leads
     set empresa_id = '8669ed16-61bf-41e1-a95a-35d27ea2972f', lifecycle_status = 'archived'
     where id = 'c6100000-0000-4000-8000-000000000002'$q$,
  '55000', 'crm_lead_archive_company_transfer_denied',
  'MobiMedical leads cannot bypass archive governance through tenant reassignment'
);
select extensions.throws_ok(
  $q$insert into public.crm_leads(id,pipeline_id,stage_id,contact_name,empresa_id,lifecycle_status)
     values ('c6100000-0000-4000-8000-000000000004','c8100000-0000-4000-8000-000000000001',
             'c8100000-0000-4000-8000-000000000002','Unauthorized archived lead',
             '8669ed16-61bf-41e1-a95a-35d27ea2972e','archived')$q$,
  '55000', 'crm_lead_archive_command_required',
  'MobiMedical leads cannot be inserted directly into archived state'
);
select extensions.ok(
  private.eva_crm_mobimedical_archive_catalog_approved('crm.lead.mobimedical.archive_unlinked'),
  'archive handler requires the active high-risk approval catalog contract'
);
select extensions.ok(
  private.eva_crm_mobimedical_archive_catalog_approved('crm.lead.mobimedical.restore_archive'),
  'restore handler requires the active high-risk approval catalog contract'
);
set local role authenticated;

select set_config(
  'test.crm_archive_preview',
  public.eva_crm_mobimedical_lead_archive_preview('c9100000-0000-4000-8000-000000000001')::text,
  true
);
reset role;
select extensions.is(
  (current_setting('test.crm_archive_preview')::jsonb ->> 'eligibleLeadCount')::integer,
  1,
  'preview excludes patient-linked and conversation-linked leads'
);

set local role authenticated;
select set_config(
  'test.crm_archive_result',
  public.eva_crm_mobimedical_lead_archive_for_actor(
    'c9100000-0000-4000-8000-000000000001',
    (current_setting('test.crm_archive_preview')::jsonb ->> 'eligibleLeadCount')::integer,
    current_setting('test.crm_archive_preview')::jsonb ->> 'fingerprintSha256',
    'crm-mobimedical-reset-pgtap-key',
    'Synthetic authorized MobiMedical reset'
  )::text,
  true
);
reset role;
select extensions.is(
  (current_setting('test.crm_archive_result')::jsonb ->> 'archivedLeadCount')::integer,
  (current_setting('test.crm_archive_preview')::jsonb ->> 'eligibleLeadCount')::integer,
  'archive uses exactly the previewed cohort'
);
select extensions.is(
  (current_setting('test.crm_archive_result')::jsonb ->> 'externalEffects')::boolean,
  false,
  'archive receipt confirms zero external effects'
);
-- eva_commands is intentionally not directly readable by API roles; inspect the
-- audit row as the migration test owner.
select extensions.ok(
  exists (
    select 1
    from public.eva_commands command_row
    where command_row.id = (current_setting('test.crm_archive_result')::jsonb ->> 'commandId')::uuid
      and command_row.actor_user_id = 'c9100000-0000-4000-8000-000000000001'
      and command_row.approved_by = 'c9100000-0000-4000-8000-000000000001'
      and command_row.approved_at is not null
      and command_row.payload ->> 'humanApprovalMode' = 'C_LEVEL_OWNER_INVOCATION'
  ),
  'archive command records the authenticated C-Level owner invocation as approval'
);
select extensions.is(
  (select lifecycle_status from public.crm_leads where id = 'c6100000-0000-4000-8000-000000000001'),
  'archived',
  'eligible MobiMedical lead is recoverably archived'
);
select extensions.is(
  (select lifecycle_status from public.crm_leads where id = 'c6100000-0000-4000-8000-000000000002'),
  'qualified',
  'lead with active patient-auth linkage remains untouched'
);
select extensions.is(
  (select lifecycle_status from public.crm_leads where id = 'c6100000-0000-4000-8000-000000000003'),
  'qualified',
  'lead linked to a closed conversation remains outside the archive cohort'
);
select extensions.is(
  (select count(*)::integer from public.crm_contact_suppressions
   where empresa_id = '8669ed16-61bf-41e1-a95a-35d27ea2972e'
     and lead_id = 'c6100000-0000-4000-8000-000000000001'
     and active),
  1,
  'contact suppression remains preserved'
);
select extensions.ok(
  not exists (
    select 1 from public.crm_search_leads(
      'c8100000-0000-4000-8000-000000000001', null, null, null, null, 1000, 0
    ) lead_row where lead_row.id = 'c6100000-0000-4000-8000-000000000001'
  ),
  'default CRM search hides archived MobiMedical rows'
);
select extensions.ok(
  exists (
    select 1 from public.crm_search_leads(
      'c8100000-0000-4000-8000-000000000001', null, null, null, 'archived', 1000, 0
    ) lead_row where lead_row.id = 'c6100000-0000-4000-8000-000000000001'
  ),
  'explicit archived filter retains access to the history'
);
select extensions.throws_ok(
  $q$insert into public.eva_client_auth_links(empresa_id,client_id,user_id,status,created_by)
     values ('8669ed16-61bf-41e1-a95a-35d27ea2972e','c6100000-0000-4000-8000-000000000001',
             'c9100000-0000-4000-8000-000000000002','ACTIVE','c9100000-0000-4000-8000-000000000001')$q$,
  '55000', 'crm_lead_archived_reference_denied',
  'a late patient link cannot attach to an archived MobiMedical lead'
);
select extensions.throws_ok(
  $q$update public.crm_leads
     set conversation_id = 'c7100000-0000-4000-8000-000000000002'
     where id = 'c6100000-0000-4000-8000-000000000001'$q$,
  '55000', 'crm_lead_archived_conversation_link_denied',
  'a conversation cannot be attached after a lead is archived'
);

set local role authenticated;
select set_config(
  'test.crm_archive_replay',
  public.eva_crm_mobimedical_lead_archive_for_actor(
    'c9100000-0000-4000-8000-000000000001',
    (current_setting('test.crm_archive_preview')::jsonb ->> 'eligibleLeadCount')::integer,
    current_setting('test.crm_archive_preview')::jsonb ->> 'fingerprintSha256',
    'crm-mobimedical-reset-pgtap-key',
    'Synthetic authorized MobiMedical reset'
  )::text,
  true
);
reset role;
select extensions.is(
  (current_setting('test.crm_archive_replay')::jsonb ->> 'replayed')::boolean,
  true,
  'matching idempotency key safely replays the archive receipt'
);
reset role;
set local role authenticated;

select set_config(
  'test.crm_restore_result',
  public.eva_crm_mobimedical_lead_archive_restore_for_actor(
    'c9100000-0000-4000-8000-000000000001',
    (current_setting('test.crm_archive_result')::jsonb ->> 'commandId')::uuid,
    'crm-mobimedical-restore-pgtap-key',
    'Synthetic authorized restore test'
  )::text,
  true
);
reset role;
select extensions.is(
  (current_setting('test.crm_restore_result')::jsonb ->> 'restoredLeadCount')::integer,
  (current_setting('test.crm_archive_preview')::jsonb ->> 'eligibleLeadCount')::integer,
  'restore reverses the same complete batch'
);
set local role authenticated;
select extensions.throws_ok(
  $q$select public.eva_crm_mobimedical_lead_archive_for_actor(
      'c9100000-0000-4000-8000-000000000001',
      (current_setting('test.crm_archive_preview')::jsonb ->> 'eligibleLeadCount')::integer,
      current_setting('test.crm_archive_preview')::jsonb ->> 'fingerprintSha256',
      'crm-mobimedical-reset-second-pgtap-key',
      'Synthetic second reset blocked'
    )$q$,
  '55000', 'crm_lead_archive_already_executed',
  'a second cleanup batch is blocked even after restore'
);
reset role;
select extensions.is(
  (select lifecycle_status from public.crm_leads where id = 'c6100000-0000-4000-8000-000000000001'),
  'active',
  'restore returns the prior lifecycle status'
);

select * from extensions.finish();
rollback;
