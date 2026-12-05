begin;

create extension if not exists pgtap with schema extensions;
select extensions.plan(16);

-- Fixtures use their own ids; the cleanup function takes the expected list as
-- an argument, so production ids are never needed here.
insert into auth.users(
  id, instance_id, aud, role, email, encrypted_password,
  email_confirmed_at, raw_app_meta_data, created_at, updated_at
) values
  ('c9200000-0000-4000-8000-000000000001', '00000000-0000-0000-0000-000000000000',
   'authenticated', 'authenticated', 'cleanup-owner@example.test', 'unused',
   now(), '{"provider":"email"}', now(), now()),
  ('c9200000-0000-4000-8000-000000000002', '00000000-0000-0000-0000-000000000000',
   'authenticated', 'authenticated', 'cleanup-patient@example.test', 'unused',
   now(), '{"provider":"email"}', now(), now());

insert into public.profiles(id, name, email, active) values
  ('c9200000-0000-4000-8000-000000000001', 'Cleanup synthetic owner', 'cleanup-owner@example.test', true),
  ('c9200000-0000-4000-8000-000000000002', 'Cleanup synthetic patient', 'cleanup-patient@example.test', true)
on conflict (id) do update set active = true;

insert into public.user_roles(user_id, role) values
  ('c9200000-0000-4000-8000-000000000001', 'c_level'),
  ('c9200000-0000-4000-8000-000000000002', 'client')
on conflict (user_id, role) do nothing;

insert into private.eva_c_level_owner(singleton, user_id, active, appointed_by, appointment_reason)
values (true, 'c9200000-0000-4000-8000-000000000001', true,
        'c9200000-0000-4000-8000-000000000001', 'Synthetic cleanup pgTAP fixture')
on conflict (singleton) do update set user_id = excluded.user_id, active = true;

insert into public.crm_empresas(id, name, slug, active)
values ('8669ed16-61bf-41e1-a95a-35d27ea2972e', 'MobiMedical', 'mobimedical-67043320000108', true)
on conflict (id) do update set name = excluded.name, slug = excluded.slug, active = true;

insert into public.crm_empresa_members(empresa_id, user_id, role, active)
values ('8669ed16-61bf-41e1-a95a-35d27ea2972e', 'c9200000-0000-4000-8000-000000000001', 'admin', true)
on conflict (empresa_id, user_id) do update set role = 'admin', active = true;

insert into public.pipelines(id, name, owner_id, position, empresa_id)
values ('c8200000-0000-4000-8000-000000000001', 'Cleanup pgTAP pipeline',
        'c9200000-0000-4000-8000-000000000001', 1, '8669ed16-61bf-41e1-a95a-35d27ea2972e')
on conflict (id) do update set empresa_id = excluded.empresa_id;

insert into public.pipeline_stages(id, pipeline_id, name, position, empresa_id)
values ('c8200000-0000-4000-8000-000000000002', 'c8200000-0000-4000-8000-000000000001',
        'Cleanup pgTAP stage', 1, '8669ed16-61bf-41e1-a95a-35d27ea2972e')
on conflict (id) do update set empresa_id = excluded.empresa_id;

insert into public.agents(id, user_id, empresa_id, name, type, status)
values ('c7200000-0000-4000-8000-000000000001', 'c9200000-0000-4000-8000-000000000001',
        '8669ed16-61bf-41e1-a95a-35d27ea2972e', 'Cleanup synthetic agent', 'prospecting', 'active')
on conflict (id) do nothing;

-- A closed, archived conversation (the lead may be archived) and an active one.
-- conversations_archive_closed_check: an archived row must be closed, paused and
-- not waiting for a reply.
insert into public.conversations(id, agent_id, empresa_id, contact_number, status, archived_at, agent_paused, is_waiting_reply)
values ('c7200000-0000-4000-8000-000000000002', 'c7200000-0000-4000-8000-000000000001',
        '8669ed16-61bf-41e1-a95a-35d27ea2972e', '5511977770001', 'closed', now(), true, false),
       ('c7200000-0000-4000-8000-000000000003', 'c7200000-0000-4000-8000-000000000001',
        '8669ed16-61bf-41e1-a95a-35d27ea2972e', '5511977770003', 'active', null, false, false)
on conflict (id) do nothing;

insert into public.crm_leads(id, pipeline_id, stage_id, contact_name, contact_number, empresa_id, lifecycle_status)
values
  ('c6200000-0000-4000-8000-000000000001', 'c8200000-0000-4000-8000-000000000001',
   'c8200000-0000-4000-8000-000000000002', 'Cleanup Teste A', '5511977770001',
   '8669ed16-61bf-41e1-a95a-35d27ea2972e', 'active'),
  ('c6200000-0000-4000-8000-000000000002', 'c8200000-0000-4000-8000-000000000001',
   'c8200000-0000-4000-8000-000000000002', 'Cleanup Teste B', '5511977770002',
   '8669ed16-61bf-41e1-a95a-35d27ea2972e', 'active'),
  ('c6200000-0000-4000-8000-000000000003', 'c8200000-0000-4000-8000-000000000001',
   'c8200000-0000-4000-8000-000000000002', 'Cleanup Real Paciente', '5511977770003',
   '8669ed16-61bf-41e1-a95a-35d27ea2972e', 'active')
on conflict (id) do update set lifecycle_status = excluded.lifecycle_status;

update public.crm_leads set conversation_id = 'c7200000-0000-4000-8000-000000000002'
 where id = 'c6200000-0000-4000-8000-000000000001';
update public.crm_leads set conversation_id = 'c7200000-0000-4000-8000-000000000003'
 where id = 'c6200000-0000-4000-8000-000000000003';

insert into public.eva_client_auth_links(empresa_id, client_id, user_id, status, created_by)
values ('8669ed16-61bf-41e1-a95a-35d27ea2972e', 'c6200000-0000-4000-8000-000000000003',
        'c9200000-0000-4000-8000-000000000002', 'ACTIVE', 'c9200000-0000-4000-8000-000000000001');

-- public.crm_manual_sales exists only in production (not in the repo migration
-- history); a minimal stand-in lets this test exercise the sales part.
create table if not exists public.crm_manual_sales (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null,
  seller_id uuid,
  lead_id uuid,
  customer_name text,
  product_name text,
  gross_amount numeric,
  status text not null default 'pending_validation',
  notes text not null default '',
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

insert into public.crm_manual_sales(id, empresa_id, seller_id, customer_name, product_name, gross_amount, status, notes)
values
  ('c5200000-0000-4000-8000-000000000001', '8669ed16-61bf-41e1-a95a-35d27ea2972e',
   'c9200000-0000-4000-8000-000000000001', 'Cleanup DEMO sale', 'Demo', 100, 'pending_validation',
   '[EVA_DEMO_SALES_20260821] dado sintético'),
  ('c5200000-0000-4000-8000-000000000002', '8669ed16-61bf-41e1-a95a-35d27ea2972e',
   'c9200000-0000-4000-8000-000000000001', 'Cleanup real sale', 'Real', 100, 'pending_validation',
   'venda real');

-- 1-2. The helpers are not reachable by API roles.
select extensions.ok(
  not has_function_privilege('anon', 'private.eva_cleanup_test_data_20261019(jsonb)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'private.eva_cleanup_test_data_20261019(jsonb)', 'EXECUTE')
  and not has_function_privilege('service_role', 'private.eva_cleanup_test_data_20261019(jsonb)', 'EXECUTE'),
  'cleanup function is not executable by API roles'
);
select extensions.ok(
  not has_function_privilege('anon', 'private.eva_undo_cleanup_test_data_20261019(uuid)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'private.eva_undo_cleanup_test_data_20261019(uuid)', 'EXECUTE')
  and not has_function_privilege('service_role', 'private.eva_undo_cleanup_test_data_20261019(uuid)', 'EXECUTE'),
  'undo function is not executable by API roles'
);

-- 3. A database without the target ids is a no-op.
select extensions.is(
  private.eva_cleanup_test_data_20261019(
    '{"leads":[{"id":"c6200000-0000-4000-8000-0000000000ff","name":"x","phone":"1"}],"sales":[]}'::jsonb
  ) ->> 'skipped',
  'true',
  'absent ids are a no-op'
);

-- 4. A lead with a patient link aborts and nothing changes.
select extensions.throws_like(
  $$select private.eva_cleanup_test_data_20261019(
    '{"leads":[{"id":"c6200000-0000-4000-8000-000000000003","name":"Cleanup Real Paciente","phone":"5511977770003"}],"sales":[]}'::jsonb)$$,
  'PARE:%',
  'a patient-linked lead aborts the run'
);
-- 5. A name that differs from the inventory aborts.
select extensions.throws_like(
  $$select private.eva_cleanup_test_data_20261019(
    '{"leads":[{"id":"c6200000-0000-4000-8000-000000000002","name":"Outro nome","phone":"5511977770002"}],"sales":[]}'::jsonb)$$,
  'PARE:%',
  'a name that differs from the inventory aborts the run'
);
-- 6. Partial presence (one id missing) is drift and aborts.
select extensions.throws_like(
  $$select private.eva_cleanup_test_data_20261019(
    '{"leads":[{"id":"c6200000-0000-4000-8000-000000000002","name":"Cleanup Teste B","phone":"5511977770002"},{"id":"c6200000-0000-4000-8000-0000000000ff","name":"x","phone":"1"}],"sales":[]}'::jsonb)$$,
  'PARE:%',
  'partial presence aborts the run'
);
-- 7. A real (non-DEMO) manual sale aborts.
select extensions.throws_like(
  $$select private.eva_cleanup_test_data_20261019(
    '{"leads":[{"id":"c6200000-0000-4000-8000-000000000002","name":"Cleanup Teste B","phone":"5511977770002"}],"sales":[{"id":"c5200000-0000-4000-8000-000000000002","customer":"Cleanup real sale"}]}'::jsonb)$$,
  'PARE:%',
  'a real manual sale aborts the run'
);
select extensions.is(
  (select count(*) from public.crm_leads
    where id in ('c6200000-0000-4000-8000-000000000001','c6200000-0000-4000-8000-000000000002','c6200000-0000-4000-8000-000000000003')
      and lifecycle_status = 'active'),
  3::bigint,
  'aborted runs changed nothing'
);

-- 9. The good run.
select private.eva_cleanup_test_data_20261019(
  '{"leads":[{"id":"c6200000-0000-4000-8000-000000000001","name":"Cleanup Teste A","phone":"5511977770001"},{"id":"c6200000-0000-4000-8000-000000000002","name":"Cleanup Teste B","phone":"5511977770002"}],"sales":[{"id":"c5200000-0000-4000-8000-000000000001","customer":"Cleanup DEMO sale"}]}'::jsonb
);
select extensions.is(
  (select count(*) from public.crm_leads
    where id in ('c6200000-0000-4000-8000-000000000001','c6200000-0000-4000-8000-000000000002')
      and lifecycle_status = 'archived' and conversation_id is null),
  2::bigint,
  'both test leads are archived and detached from the conversation'
);
select extensions.is(
  (select lifecycle_status from public.crm_leads where id = 'c6200000-0000-4000-8000-000000000003'),
  'active',
  'the patient-linked lead is untouched'
);
select extensions.is(
  (select status from public.crm_manual_sales where id = 'c5200000-0000-4000-8000-000000000001')
  || ',' ||
  (select status from public.crm_manual_sales where id = 'c5200000-0000-4000-8000-000000000002'),
  'cancelled,pending_validation',
  'only the listed demo sale is cancelled'
);
select extensions.is(
  (select count(*) from public.conversations where id = 'c7200000-0000-4000-8000-000000000002'),
  1::bigint,
  'the conversation is kept'
);
select extensions.ok(
  exists (
    select 1 from public.eva_commands c
    where c.command_type = 'crm.lead.mobimedical.archive_unlinked'
      and c.idempotency_key = 'limpeza-teste-1'
      and c.status = 'EXECUTED'
      and (select count(*) from private.eva_crm_lead_archive_items i where i.batch_id = c.id) = 2
  ) and (select count(*) from public.crm_lead_audit_events
          where action = 'lead_archived_for_mobimedical_reset'
            and lead_id in ('c6200000-0000-4000-8000-000000000001','c6200000-0000-4000-8000-000000000002')) = 2,
  'the governed command, its two items and the audit events exist'
);

-- 14. Replay is idempotent; 15. undo restores; 16. a second undo aborts.
select extensions.is(
  private.eva_cleanup_test_data_20261019(
    '{"leads":[{"id":"c6200000-0000-4000-8000-000000000001","name":"Cleanup Teste A","phone":"5511977770001"},{"id":"c6200000-0000-4000-8000-000000000002","name":"Cleanup Teste B","phone":"5511977770002"}],"sales":[{"id":"c5200000-0000-4000-8000-000000000001","customer":"Cleanup DEMO sale"}]}'::jsonb
  ) ->> 'replayed',
  'true',
  'running the same list again is a replay'
);
select private.eva_undo_cleanup_test_data_20261019(
  (select id from public.eva_commands
    where command_type = 'crm.lead.mobimedical.archive_unlinked'
      and idempotency_key = 'limpeza-teste-1')
);
select extensions.ok(
  (select count(*) from public.crm_leads
    where id in ('c6200000-0000-4000-8000-000000000001','c6200000-0000-4000-8000-000000000002')
      and lifecycle_status = 'active') = 2
  and (select conversation_id from public.crm_leads where id = 'c6200000-0000-4000-8000-000000000001')
      = 'c7200000-0000-4000-8000-000000000002'
  and (select status from public.crm_manual_sales where id = 'c5200000-0000-4000-8000-000000000001')
      = 'pending_validation',
  'undo restores leads, the conversation link and the demo sale'
);
select extensions.throws_like(
  $$select private.eva_undo_cleanup_test_data_20261019(
    (select id from public.eva_commands
      where command_type = 'crm.lead.mobimedical.archive_unlinked'
        and idempotency_key = 'limpeza-teste-1'))$$,
  'PARE:%',
  'a second undo aborts'
);

select * from extensions.finish();
rollback;
