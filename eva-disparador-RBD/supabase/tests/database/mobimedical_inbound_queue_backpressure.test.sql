-- Isolated regression proof: a burst keeps its CRM messages while only the
-- newest durable reply job remains eligible.  No provider is invoked.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

-- The isolated full-schema fixture predates the campaign-reply overlay.  The
-- production migration chain supplies these columns; add them only inside the
-- rolled-back fixture so the queue contract can be exercised here as well.
alter table public.conversations
  add column if not exists campaign_id uuid references public.blast_campaigns(id),
  add column if not exists blast_contact_id uuid references public.blast_contacts(id);

insert into auth.users(id,email) values
 ('a1100000-0000-4000-8000-000000000001','inbound-owner@example.invalid');
insert into public.profiles(id,active) values
 ('a1100000-0000-4000-8000-000000000001',true)
on conflict(id) do update set active=true;
insert into public.crm_empresas(id,name,slug) values
 ('a2100000-0000-4000-8000-000000000001','Inbound fixture','inbound-fixture');
insert into private.eva_inbound_processing_controls(
  empresa_id,queue_mode,max_pending_jobs,updated_reason
) values (
 'a2100000-0000-4000-8000-000000000001','reply_queue',5,'Synthetic backpressure verification'
);
-- Production requires an active company membership for every agent owner
-- (trigger crm_assign_agent_company).
insert into public.crm_empresa_members (empresa_id, user_id, role) values
  ('a2100000-0000-4000-8000-000000000001', 'a1100000-0000-4000-8000-000000000001', 'operator')
on conflict (empresa_id, user_id) do update set active = true;
insert into public.agents(id,user_id,empresa_id,name,type,status) values
 ('a3100000-0000-4000-8000-000000000001','a1100000-0000-4000-8000-000000000001',
 'a2100000-0000-4000-8000-000000000001','Inbound agent','receptive','active');
insert into public.devices(id,user_id,name,instance_name,provider,status) values
 ('a4100000-0000-4000-8000-000000000001','a1100000-0000-4000-8000-000000000001',
 'Inbound device','inboundfixture','uazapi','connected');
insert into public.device_empresa_assignments(device_id,empresa_id) values
 ('a4100000-0000-4000-8000-000000000001','a2100000-0000-4000-8000-000000000001');
insert into public.conversations(id,agent_id,device_id,empresa_id,contact_number) values
 ('a5100000-0000-4000-8000-000000000001','a3100000-0000-4000-8000-000000000001',
 'a4100000-0000-4000-8000-000000000001','a2100000-0000-4000-8000-000000000001',
 '5511999000001');

create function pg_temp.expect_error(p_sql text, p_message text) returns text language plpgsql as $$
begin
  begin
    execute p_sql;
  exception when others then
    if sqlerrm not like '%' || p_message || '%' then raise; end if;
    return extensions.pass('Denied: ' || p_message);
  end;
  raise exception 'Expected denial did not occur: %', p_message;
end;
$$;
select pg_temp.expect_error(
  'select public.claim_agent_message_jobs(null, gen_random_uuid())',
  'Invalid claim limit'
);
select pg_temp.expect_error(
  'select public.claim_agent_message_jobs(1, null)',
  'Invalid claim limit'
);
select pg_temp.expect_error(
  $$select public.enqueue_agent_message_job(
    'a6100000-0000-4000-8000-000000000001',
    'a5100000-0000-4000-8000-000000000001',
    'a3100000-0000-4000-8000-000000000001',
    'a4100000-0000-4000-8000-000000000001'
  )$$,
  'agent_message_job_inbound_message_mismatch'
);

insert into public.messages(id,conversation_id,role,content) values
 ('a6100000-0000-4000-8000-000000000001','a5100000-0000-4000-8000-000000000001','user','burst 1'),
 ('a6100000-0000-4000-8000-000000000002','a5100000-0000-4000-8000-000000000001','user','burst 2'),
 ('a6100000-0000-4000-8000-000000000003','a5100000-0000-4000-8000-000000000001','user','burst 3'),
 ('a6100000-0000-4000-8000-000000000004','a5100000-0000-4000-8000-000000000001','user','burst 4'),
 ('a6100000-0000-4000-8000-000000000005','a5100000-0000-4000-8000-000000000001','user','burst 5'),
 ('a6100000-0000-4000-8000-000000000006','a5100000-0000-4000-8000-000000000001','user','burst 6');

select public.enqueue_agent_message_job(
 ('a6100000-0000-4000-8000-00000000000'||n)::uuid,
 'a5100000-0000-4000-8000-000000000001',
 'a3100000-0000-4000-8000-000000000001',
 'a4100000-0000-4000-8000-000000000001')
from generate_series(1,6) n;

select extensions.is(
 (select count(*)::integer from public.messages where conversation_id='a5100000-0000-4000-8000-000000000001'),
 6,
 'The CRM keeps every inbound message');
select extensions.is(
 (select count(*)::integer from public.agent_message_jobs
   where conversation_id='a5100000-0000-4000-8000-000000000001' and status in ('pending','failed')),
 1,
 'Only the newest burst job remains eligible');
select extensions.is(
 (select count(*)::integer from public.agent_message_jobs
   where conversation_id='a5100000-0000-4000-8000-000000000001'
     and status='cancelled' and error_category='conversation_backpressure_coalesced'),
 5,
 'Superseded work is terminalized with a stable reason');
select extensions.ok(
 not has_function_privilege('anon','public.enqueue_agent_message_job(uuid,uuid,uuid,uuid)','EXECUTE')
 and not has_function_privilege('authenticated','public.enqueue_agent_message_job(uuid,uuid,uuid,uuid)','EXECUTE'),
  'Queue ingress remains service-only');

-- 20261024260200: with max_pending_jobs = 1 (production MobiMedical), a provider
-- redelivering the same webhook must not cancel that message's own pending job.
update private.eva_inbound_processing_controls set max_pending_jobs = 1
 where empresa_id = 'a2100000-0000-4000-8000-000000000001';
select public.enqueue_agent_message_job(
 'a6100000-0000-4000-8000-000000000006',
 'a5100000-0000-4000-8000-000000000001',
 'a3100000-0000-4000-8000-000000000001',
 'a4100000-0000-4000-8000-000000000001');
select extensions.is(
 (select status from public.agent_message_jobs
   where incoming_message_id = 'a6100000-0000-4000-8000-000000000006'),
 'pending',
 'A duplicate webhook keeps the job of its own message pending');
insert into public.messages(id,conversation_id,role,content) values
 ('a6100000-0000-4000-8000-000000000007','a5100000-0000-4000-8000-000000000001','user','burst 7');
select public.enqueue_agent_message_job(
 'a6100000-0000-4000-8000-000000000007',
 'a5100000-0000-4000-8000-000000000001',
 'a3100000-0000-4000-8000-000000000001',
 'a4100000-0000-4000-8000-000000000001');
select extensions.is(
 (select string_agg(incoming_message_id::text, ',') from public.agent_message_jobs
   where conversation_id = 'a5100000-0000-4000-8000-000000000001' and status in ('pending','failed')),
 'a6100000-0000-4000-8000-000000000007',
 'A new message still supersedes the older pending job');
select public.enqueue_agent_message_job(
 'a6100000-0000-4000-8000-000000000007',
 'a5100000-0000-4000-8000-000000000001',
 'a3100000-0000-4000-8000-000000000001',
 'a4100000-0000-4000-8000-000000000001');
select extensions.is(
 (select status from public.agent_message_jobs
   where incoming_message_id = 'a6100000-0000-4000-8000-000000000007'),
 'pending',
 'Redelivery of the newest message after a supersede keeps it pending');
select set_config('request.jwt.claim.role','service_role',true);
with updated as (
  update private.eva_inbound_processing_controls
     set queue_mode='capture_only'
   where empresa_id='a2100000-0000-4000-8000-000000000001'
  returning 1
)
select extensions.ok(
 not public.eva_inbound_reply_queue_allowed('a2100000-0000-4000-8000-000000000001'),
 'A capture_only company can persist CRM inbound without creating reply work'
) from updated;
select * from extensions.finish();
rollback;
