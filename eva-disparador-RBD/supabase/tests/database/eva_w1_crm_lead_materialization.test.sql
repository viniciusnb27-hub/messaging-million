begin;

create extension if not exists pgtap with schema extensions;
select plan(22);

select has_table('private', 'eva_crm_lead_materialization_events', 'W1 persists an idempotency ledger in private');
select has_function(
  'public',
  'eva_crm_materialize_lead_for_new_message',
  array['uuid'],
  'W1 exposes one explicit message projector'
);
select ok(
  has_function_privilege(
    'service_role',
    'public.eva_crm_materialize_lead_for_new_message(uuid)',
    'execute'
  ),
  'service role can invoke the W1 projector'
);
select ok(
  not has_function_privilege(
    'authenticated',
    'public.eva_crm_materialize_lead_for_new_message(uuid)',
    'execute'
  ),
  'authenticated cannot invoke the W1 projector'
);
select ok(
  not has_function_privilege(
    'anon',
    'public.eva_crm_materialize_lead_for_new_message(uuid)',
    'execute'
  ),
  'anon cannot invoke the W1 projector'
);
select ok(
  not has_table_privilege('authenticated', 'private.eva_crm_lead_materialization_events', 'SELECT'),
  'authenticated cannot read W1 materialization ledger'
);

set local session_replication_role = replica;

insert into public.crm_empresas(id, name, slug, active) values
  ('a2710000-0000-0000-0000-000000000001', 'W1 tenant A', 'w1-tenant-a', true),
  ('a2710000-0000-0000-0000-000000000002', 'W1 tenant B', 'w1-tenant-b', true);

insert into public.pipelines(id, name, owner_id, position, empresa_id) values
  ('a2710000-0000-0000-0000-000000000011', 'W1 pipeline A', 'a2710000-0000-0000-0000-000000000101', 0, 'a2710000-0000-0000-0000-000000000001'),
  ('a2710000-0000-0000-0000-000000000012', 'W1 pipeline B', 'a2710000-0000-0000-0000-000000000102', 0, 'a2710000-0000-0000-0000-000000000002');

insert into public.pipeline_stages(id, pipeline_id, name, position, color, empresa_id) values
  ('a2710000-0000-0000-0000-000000000021', 'a2710000-0000-0000-0000-000000000011', 'W1 A entry', 0, 'slate', 'a2710000-0000-0000-0000-000000000001'),
  ('a2710000-0000-0000-0000-000000000022', 'a2710000-0000-0000-0000-000000000012', 'W1 B entry', 0, 'slate', 'a2710000-0000-0000-0000-000000000002');

insert into public.agents(
  id, user_id, name, type, status, llm_provider, crm_enabled,
  crm_pipeline_id, crm_default_stage_id, crm_assignment, empresa_id
) values
  ('a2710000-0000-0000-0000-000000000031', 'a2710000-0000-0000-0000-000000000101', 'W1 CRM agent A', 'receptive', 'active', 'openai', true, 'a2710000-0000-0000-0000-000000000011', 'a2710000-0000-0000-0000-000000000021', 'unassigned', 'a2710000-0000-0000-0000-000000000001'),
  ('a2710000-0000-0000-0000-000000000032', 'a2710000-0000-0000-0000-000000000102', 'W1 CRM agent B', 'receptive', 'active', 'openai', true, 'a2710000-0000-0000-0000-000000000012', 'a2710000-0000-0000-0000-000000000022', 'unassigned', 'a2710000-0000-0000-0000-000000000002'),
  ('a2710000-0000-0000-0000-000000000033', 'a2710000-0000-0000-0000-000000000101', 'W1 no CRM agent', 'receptive', 'active', 'openai', false, null, null, 'unassigned', 'a2710000-0000-0000-0000-000000000001'),
  ('a2710000-0000-0000-0000-000000000034', 'a2710000-0000-0000-0000-000000000101', 'W1 handoff target', 'receptive', 'active', 'openai', false, null, null, 'unassigned', 'a2710000-0000-0000-0000-000000000001');

-- The handoff-link tables are optional in the clean CI schema.  Keep this
-- projection test portable: seed the link only when the runtime schema has
-- the feature, while the lead assertions remain authoritative either way.
do $$
begin
  if to_regclass('public.agent_links') is not null then
    execute $sql$
      insert into public.agent_links(empresa_id, pipeline_stage_id, target_agent_id, enabled)
      values ('a2710000-0000-0000-0000-000000000001',
              'a2710000-0000-0000-0000-000000000021',
              'a2710000-0000-0000-0000-000000000034', true)
    $sql$;
  end if;
end
$$;

insert into public.conversations(
  id, agent_id, contact_number, contact_name, empresa_id, created_at
) values
  ('a2710000-0000-0000-0000-000000000041', 'a2710000-0000-0000-0000-000000000031', '5511999900001', 'W1 person A', 'a2710000-0000-0000-0000-000000000001', now()),
  ('a2710000-0000-0000-0000-000000000042', 'a2710000-0000-0000-0000-000000000032', '5511999900001', 'W1 person B', 'a2710000-0000-0000-0000-000000000002', now()),
  ('a2710000-0000-0000-0000-000000000043', 'a2710000-0000-0000-0000-000000000033', '5511999900003', 'W1 no CRM', 'a2710000-0000-0000-0000-000000000001', now()),
  ('a2710000-0000-0000-0000-000000000044', 'a2710000-0000-0000-0000-000000000031', '5511999900004', 'W1 assistant only', 'a2710000-0000-0000-0000-000000000001', now()),
  ('a2710000-0000-0000-0000-000000000045', 'a2710000-0000-0000-0000-000000000031', '5511999900005', 'W1 historic', 'a2710000-0000-0000-0000-000000000001', now() - interval '2 days');

insert into public.messages(id, conversation_id, role, content, created_at) values
  ('a2710000-0000-0000-0000-000000000051', 'a2710000-0000-0000-0000-000000000041', 'user', 'new inbound A', now()),
  ('a2710000-0000-0000-0000-000000000052', 'a2710000-0000-0000-0000-000000000042', 'user', 'new inbound B', now()),
  ('a2710000-0000-0000-0000-000000000053', 'a2710000-0000-0000-0000-000000000043', 'user', 'new inbound not eligible', now()),
  ('a2710000-0000-0000-0000-000000000054', 'a2710000-0000-0000-0000-000000000044', 'assistant', 'assistant output', now()),
  ('a2710000-0000-0000-0000-000000000055', 'a2710000-0000-0000-0000-000000000045', 'user', 'historic inbound', now() - interval '2 days');

set local session_replication_role = origin;

-- Keep the suite independent from the wall-clock instant at which the migration
-- is applied, while preserving the production cutover rule for historic data.
update private.eva_crm_lead_materialization_cutover
set new_event_not_before = now() - interval '1 hour'
where singleton;

-- Older/minimal CI baselines predate the routing metadata used by the
-- materializer. Add those optional fixture columns inside this transaction so
-- the function can be exercised without changing the production migration or
-- requiring the clean schema to already contain later CRM fields.
alter table public.crm_leads add column if not exists routing_status text;
alter table public.crm_leads add column if not exists routing_source text;
alter table public.crm_leads add column if not exists routing_due_at timestamptz;

create temporary table w1_a_result as
select public.eva_crm_materialize_lead_for_new_message('a2710000-0000-0000-0000-000000000051') as lead_id;

create temporary table w1_handoff_count (count integer) on commit drop;
do $$
begin
  if to_regclass('public.agent_handoff_jobs') is not null then
    execute $sql$
      insert into w1_handoff_count
      select count(*)::integer
      from public.agent_handoff_jobs
      where conversation_id = 'a2710000-0000-0000-0000-000000000041'
    $sql$;
  else
    insert into w1_handoff_count values (0);
  end if;
end
$$;

select isnt((select lead_id from w1_a_result), null::uuid, 'a new inbound event materializes a lead');
select is(
  (select empresa_id from public.crm_leads where id = (select lead_id from w1_a_result)),
  'a2710000-0000-0000-0000-000000000001'::uuid,
  'materialized lead stays in the conversation tenant'
);
select is(
  (select outcome from private.eva_crm_lead_materialization_events where message_id = 'a2710000-0000-0000-0000-000000000051'),
  'materialized',
  'ledger records the materialized outcome'
);
select is(
  (select count from w1_handoff_count),
  0,
  'initial W1 materialization does not enqueue pipeline handoff (or handoff is unavailable in clean CI)'
);
select is(
  public.eva_crm_materialize_lead_for_new_message('a2710000-0000-0000-0000-000000000051'),
  (select lead_id from w1_a_result),
  'the same message retry returns the original lead id'
);
select is(
  (select count(*)::integer from private.eva_crm_lead_materialization_events where message_id = 'a2710000-0000-0000-0000-000000000051'),
  1,
  'the same message creates exactly one ledger row'
);

create temporary table w1_b_result as
select public.eva_crm_materialize_lead_for_new_message('a2710000-0000-0000-0000-000000000052') as lead_id;

select isnt((select lead_id from w1_b_result), (select lead_id from w1_a_result), 'same phone in another tenant cannot reuse tenant A lead');
select is(
  (select empresa_id from public.crm_leads where id = (select lead_id from w1_b_result)),
  'a2710000-0000-0000-0000-000000000002'::uuid,
  'same phone in another tenant materializes only in tenant B'
);
select is(
  (select count(*)::integer from public.crm_leads where empresa_id = 'a2710000-0000-0000-0000-000000000001' and contact_number = '5511999900001'),
  1,
  'tenant B event cannot duplicate tenant A lead'
);

select is(
  public.eva_crm_materialize_lead_for_new_message('a2710000-0000-0000-0000-000000000053'),
  null::uuid,
  'a non-CRM agent records a not-eligible observation without a lead'
);
select is(
  (select outcome from private.eva_crm_lead_materialization_events where message_id = 'a2710000-0000-0000-0000-000000000053'),
  'not_eligible',
  'not-eligible inbound event is durably idempotent'
);
select is(
  (select count(*)::integer from public.crm_leads where conversation_id = 'a2710000-0000-0000-0000-000000000043'),
  0,
  'a not-eligible observation does not create a partial CRM lead'
);
select throws_ok(
  $$select public.eva_crm_materialize_lead_for_new_message('a2710000-0000-0000-0000-000000000054')$$,
  '22023',
  'only inbound user messages can materialize a CRM lead',
  'assistant output cannot become a lead source'
);
select is(
  (select count(*)::integer from private.eva_crm_lead_materialization_events where message_id = 'a2710000-0000-0000-0000-000000000054'),
  0,
  'assistant output rejection leaves no materialization event'
);
select throws_ok(
  $$select public.eva_crm_materialize_lead_for_new_message('a2710000-0000-0000-0000-000000000055')$$,
  '22023',
  'message predates CRM lead materialization cutover',
  'historic messages are rejected instead of backfilled'
);
select is(
  (select count(*)::integer from private.eva_crm_lead_materialization_events where message_id = 'a2710000-0000-0000-0000-000000000055'),
  0,
  'historic rejection leaves no materialization event'
);

select * from finish();
rollback;
