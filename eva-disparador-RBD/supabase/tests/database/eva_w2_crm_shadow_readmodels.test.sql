begin;

create extension if not exists pgtap with schema extensions;
select plan(20);

select has_function(
  'public', 'eva_customer_360_current_moment', array['uuid', 'uuid'],
  'W2 Customer360 Current Moment projection exists'
);
select has_function(
  'public', 'eva_crm_control_tower_snapshot', array['uuid', 'integer'],
  'W2 Control Tower projection exists'
);
select has_function(
  'public', 'eva_next_best_action_proposals', array['uuid', 'uuid', 'integer'],
  'W2 Next Best Action proposal projection exists'
);
select ok(
  not has_function_privilege('anon', 'public.eva_customer_360_current_moment(uuid,uuid)', 'execute'),
  'anonymous callers cannot read Current Moment'
);
select ok(
  not has_function_privilege('anon', 'public.eva_crm_control_tower_snapshot(uuid,integer)', 'execute'),
  'anonymous callers cannot read Control Tower'
);
select ok(
  not has_function_privilege('anon', 'public.eva_next_best_action_proposals(uuid,uuid,integer)', 'execute'),
  'anonymous callers cannot read Next Best Action proposals'
);

set local session_replication_role = replica;

insert into auth.users(id) values
  ('a2720000-0000-0000-0000-000000000001'),
  ('a2720000-0000-0000-0000-000000000002');

insert into public.crm_empresas(id, name, slug, active) values
  ('a2720000-0000-0000-0000-000000000011', 'W2 tenant A', 'w2-tenant-a', true),
  ('a2720000-0000-0000-0000-000000000012', 'W2 tenant B', 'w2-tenant-b', true);

insert into public.crm_empresa_members(empresa_id, user_id, role, active) values
  ('a2720000-0000-0000-0000-000000000011', 'a2720000-0000-0000-0000-000000000001', 'admin', true),
  ('a2720000-0000-0000-0000-000000000012', 'a2720000-0000-0000-0000-000000000002', 'admin', true);

insert into private.eva_user_capability_overrides(empresa_id, user_id, capability, effect, reason) values
  ('a2720000-0000-0000-0000-000000000011', 'a2720000-0000-0000-0000-000000000001', 'sales.workspace.read', 'grant', 'W2 tenant-A read-model test')
on conflict (empresa_id, user_id, capability) do update
set effect = excluded.effect, reason = excluded.reason;

insert into public.pipelines(id, name, owner_id, position, empresa_id) values
  ('a2720000-0000-0000-0000-000000000021', 'W2 pipeline', 'a2720000-0000-0000-0000-000000000001', 0, 'a2720000-0000-0000-0000-000000000011');

insert into public.pipeline_stages(id, pipeline_id, name, position, color, empresa_id) values
  ('a2720000-0000-0000-0000-000000000022', 'a2720000-0000-0000-0000-000000000021', 'W2 entry', 0, 'slate', 'a2720000-0000-0000-0000-000000000011');

insert into public.agents(id, user_id, name, type, status, llm_provider, empresa_id) values
  ('a2720000-0000-0000-0000-000000000023', 'a2720000-0000-0000-0000-000000000001', 'W2 read agent', 'receptive', 'active', 'openai', 'a2720000-0000-0000-0000-000000000011');

insert into public.conversations(id, agent_id, contact_number, contact_name, empresa_id, created_at) values
  ('a2720000-0000-0000-0000-000000000024', 'a2720000-0000-0000-0000-000000000023', '5511999990001', 'W2 contact', 'a2720000-0000-0000-0000-000000000011', now() - interval '10 minutes');

insert into public.crm_leads(
  id, empresa_id, pipeline_id, stage_id, conversation_id, contact_name, contact_number,
  assigned_seller_id, lifecycle_status, next_action_at
) values (
  'a2720000-0000-0000-0000-000000000025',
  'a2720000-0000-0000-0000-000000000011',
  'a2720000-0000-0000-0000-000000000021',
  'a2720000-0000-0000-0000-000000000022',
  'a2720000-0000-0000-0000-000000000024',
  'W2 contact', '5511999990001',
  'a2720000-0000-0000-0000-000000000001',
  'active', now() - interval '1 minute'
);

insert into public.messages(id, conversation_id, role, content, created_at) values
  ('a2720000-0000-0000-0000-000000000026', 'a2720000-0000-0000-0000-000000000024', 'user', 'This must never be exposed by Current Moment.', now() - interval '30 seconds');

insert into public.crm_campaign_delivery_events(
  id, empresa_id, campaign_kind, campaign_id, lead_id, channel, event_type, occurred_at, source_event_key
) values (
  'a2720000-0000-0000-0000-000000000027',
  'a2720000-0000-0000-0000-000000000011',
  'whatsapp', 'a2720000-0000-0000-0000-000000000028',
  'a2720000-0000-0000-0000-000000000025', 'whatsapp', 'replied', now() - interval '20 seconds', 'w2:reply:1'
);

insert into public.eva_action_items(
  id, empresa_id, source_domain, source_type, source_id, title, priority, status, due_at
) values (
  'a2720000-0000-0000-0000-000000000029',
  'a2720000-0000-0000-0000-000000000011',
  'CRM', 'LEAD', 'a2720000-0000-0000-0000-000000000025',
  'Review W2 lead', 'HIGH', 'OPEN', now() + interval '1 hour'
);

set local session_replication_role = origin;
select set_config('request.jwt.claims', '{"sub":"a2720000-0000-0000-0000-000000000001","role":"authenticated"}', true);
set local role authenticated;

select is(
  public.eva_customer_360_current_moment(
    'a2720000-0000-0000-0000-000000000011',
    'a2720000-0000-0000-0000-000000000025'
  )->>'mode',
  'SHADOW_READ_ONLY',
  'Current Moment is explicitly SHADOW read-only'
);
select is(
  public.eva_customer_360_current_moment(
    'a2720000-0000-0000-0000-000000000011',
    'a2720000-0000-0000-0000-000000000025'
  )->'currentMoment'->'conversation'->>'status',
  'AVAILABLE',
  'Current Moment carries an available conversation observation'
);
select ok(
  public.eva_customer_360_current_moment(
    'a2720000-0000-0000-0000-000000000011',
    'a2720000-0000-0000-0000-000000000025'
  ) #>> '{currentMoment,conversation,value,content}' is null,
  'Current Moment does not expose message content'
);
select is(
  public.eva_customer_360_current_moment(
    'a2720000-0000-0000-0000-000000000011',
    'a2720000-0000-0000-0000-000000000025'
  )->'currentMoment'->'delivery'->>'status',
  'AVAILABLE',
  'Current Moment reuses delivery evidence for the same tenant lead'
);
select is(
  public.eva_customer_360_current_moment(
    'a2720000-0000-0000-0000-000000000011',
    'a2720000-0000-0000-0000-000000000025'
  )->'currentMoment'->'handoff'->>'status',
  'UNAVAILABLE',
  'Current Moment explicitly marks unavailable handoff authority in the narrow schema'
);
select is(
  public.eva_crm_control_tower_snapshot(
    'a2720000-0000-0000-0000-000000000011', 50
  )->'sources'->'handoffs'->>'unavailableReason',
  case
    when to_regclass('public.agent_handoff_jobs') is null then 'HANDOFF_AUTHORITY_UNAVAILABLE'
    else 'NO_HANDOFF_OBSERVATION'
  end,
  'Control Tower preserves explicit handoff unavailability without manufacturing counters'
);
select is(
  public.eva_customer_360_current_moment(
    'a2720000-0000-0000-0000-000000000011',
    'a2720000-0000-0000-0000-000000000025'
  )->'currentMoment'->'paymentActivation'->>'status',
  'UNAVAILABLE',
  'missing payment evidence is explicit rather than represented as zero'
);
select is(
  public.eva_crm_control_tower_snapshot('a2720000-0000-0000-0000-000000000011', 50)->>'externalEffects',
  'false',
  'Control Tower explicitly leaves external effects off'
);
select is(
  public.eva_crm_control_tower_snapshot('a2720000-0000-0000-0000-000000000011', 50)->'sources'->'delivery'->'value'->>'replied',
  '1',
  'Control Tower aggregates existing delivery evidence'
);
select is(
  (select count(*)::integer from public.eva_action_items where empresa_id = 'a2720000-0000-0000-0000-000000000011'),
  1,
  'Next Best Action has no pre-existing extra action item'
);
select is(
  jsonb_array_length(public.eva_next_best_action_proposals(
    'a2720000-0000-0000-0000-000000000011',
    'a2720000-0000-0000-0000-000000000025',
    50
  )->'proposals'),
  2,
  'Next Best Action composes existing Action Center and CRM proposals'
);
select is(
  public.eva_next_best_action_proposals(
    'a2720000-0000-0000-0000-000000000011',
    'a2720000-0000-0000-0000-000000000025',
    50
  )->>'externalEffects',
  'false',
  'Next Best Action explicitly keeps external effects off'
);
select is(
  (select count(*)::integer from public.eva_action_items where empresa_id = 'a2720000-0000-0000-0000-000000000011'),
  1,
  'Next Best Action does not mutate Action Center'
);

reset role;
select set_config('request.jwt.claims', '{"sub":"a2720000-0000-0000-0000-000000000002","role":"authenticated"}', true);
set local role authenticated;
select throws_ok(
  $$select public.eva_customer_360_current_moment('a2720000-0000-0000-0000-000000000011', 'a2720000-0000-0000-0000-000000000025')$$,
  '42501',
  'Customer360 Current Moment access denied',
  'another tenant cannot read tenant-A Current Moment'
);

reset role;
select * from finish();
rollback;
