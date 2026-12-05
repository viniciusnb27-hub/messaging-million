-- W2: Commercial intelligence read projections.
--
-- These functions intentionally do not create a parallel CRM, workflow engine,
-- queue, or command path.  They only compose the existing tenant-scoped CRM,
-- conversation, delivery, handoff and Finance V11 authorities into SHADOW
-- observations.  A missing observation is represented explicitly as
-- UNKNOWN/UNAVAILABLE; it is never converted into a business zero.

create or replace function private.eva_crm_shadow_observation(
  p_source text,
  p_freshness_at timestamptz,
  p_value jsonb default null,
  p_unavailable_reason text default null
) returns jsonb
language sql
immutable
security definer
set search_path = pg_catalog, public, private
as $$
  select jsonb_strip_nulls(jsonb_build_object(
    'source', p_source,
    'status', case
      when p_value is not null then 'AVAILABLE'
      when p_unavailable_reason is not null then 'UNAVAILABLE'
      else 'UNKNOWN'
    end,
    'freshnessAt', p_freshness_at,
    'value', p_value,
    'unavailableReason', p_unavailable_reason,
    'externalEffects', false
  ));
$$;

revoke all on function private.eva_crm_shadow_observation(text, timestamptz, jsonb, text)
  from public, anon, authenticated;

create or replace function public.eva_customer_360_current_moment(
  p_empresa_id uuid,
  p_customer_id uuid
) returns jsonb
language plpgsql
stable
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_user uuid := auth.uid();
  v_lead public.crm_leads;
  v_message jsonb;
  v_message_at timestamptz;
  v_delivery jsonb;
  v_delivery_at timestamptz;
  v_handoff jsonb;
  v_handoff_at timestamptz;
  v_handoff_authority_available boolean := to_regclass('public.agent_handoff_jobs') is not null;
  v_payment jsonb;
  v_payment_at timestamptz;
begin
  if v_user is null
    or not private.eva_has_capability(p_empresa_id, 'sales.workspace.read', v_user) then
    raise exception 'Customer360 Current Moment access denied' using errcode = '42501';
  end if;

  select * into v_lead
  from public.crm_leads lead
  where lead.id = p_customer_id
    and lead.empresa_id = p_empresa_id;
  if not found then
    raise exception 'Customer not found' using errcode = '22023';
  end if;

  -- The moment deliberately contains state/provenance, never message content,
  -- media URLs, phone numbers, aliases, clinical data, or provider payloads.
  if v_lead.conversation_id is not null then
    select
      jsonb_build_object('messageId', message.id, 'role', message.role, 'createdAt', message.created_at),
      message.created_at
    into v_message, v_message_at
    from public.messages message
    join public.conversations conversation on conversation.id = message.conversation_id
    where message.conversation_id = v_lead.conversation_id
      and conversation.empresa_id = p_empresa_id
    order by message.created_at desc, message.id desc
    limit 1;

    -- agent_handoff_jobs is an optional authority in the narrow CI baseline.
    -- Keep the production composition when it exists, but use dynamic SQL so
    -- function validation never resolves a missing optional table at deploy.
    if v_handoff_authority_available then
      execute $handoff$
        select
          jsonb_build_object(
            'handoffId', handoff.id,
            'status', handoff.status,
            'triggerSource', handoff.trigger_source,
            'createdAt', handoff.created_at,
            'completedAt', handoff.completed_at
          ),
          greatest(handoff.updated_at, handoff.created_at)
        from public.agent_handoff_jobs handoff
        where handoff.empresa_id = $1
          and handoff.conversation_id = $2
        order by greatest(handoff.updated_at, handoff.created_at) desc, handoff.id desc
        limit 1
      $handoff$
      into v_handoff, v_handoff_at
      using p_empresa_id, v_lead.conversation_id;
    end if;
  end if;

  select
    jsonb_build_object(
      'eventType', event.event_type,
      'channel', event.channel,
      'occurredAt', event.occurred_at
    ),
    event.occurred_at
  into v_delivery, v_delivery_at
  from public.crm_campaign_delivery_events event
  where event.empresa_id = p_empresa_id
    and event.lead_id = v_lead.id
  order by event.occurred_at desc, event.id desc
  limit 1;

  select
    jsonb_build_object(
      'paymentStatus', payment.status,
      'paidAt', payment.paid_at,
      'contractStatus', contract.status,
      'contractActivatedAt', contract.activated_at
    ),
    greatest(
      coalesce(payment.updated_at, payment.created_at),
      coalesce(contract.updated_at, contract.created_at)
    )
  into v_payment, v_payment_at
  from public.eva_finance_contracts contract
  left join public.eva_finance_installments installment
    on installment.contract_id = contract.id
   and installment.empresa_id = p_empresa_id
  left join public.eva_finance_payments payment
    on payment.installment_id = installment.id
   and payment.empresa_id = p_empresa_id
  where contract.empresa_id = p_empresa_id
    and contract.source_lead_id = v_lead.id
  order by coalesce(payment.updated_at, payment.created_at, contract.updated_at, contract.created_at) desc,
           contract.id desc
  limit 1;

  return jsonb_build_object(
    'snapshotClass', 'EVA_CUSTOMER360_CURRENT_MOMENT',
    'mode', 'SHADOW_READ_ONLY',
    'empresaId', p_empresa_id,
    'customerId', v_lead.id,
    'generatedAt', now(),
    'currentMoment', jsonb_build_object(
      'crm', private.eva_crm_shadow_observation(
        'crm_leads',
        v_lead.updated_at,
        jsonb_build_object(
          'lifecycleStatus', v_lead.lifecycle_status,
          'pipelineId', v_lead.pipeline_id,
          'stageId', v_lead.stage_id,
          'assignedSellerId', v_lead.assigned_seller_id,
          'nextActionAt', v_lead.next_action_at
        )
      ),
      'conversation', private.eva_crm_shadow_observation(
        'messages',
        v_message_at,
        v_message,
        case when v_lead.conversation_id is null then 'NO_CONVERSATION_LINKED' end
      ),
      'delivery', private.eva_crm_shadow_observation(
        'crm_campaign_delivery_events',
        v_delivery_at,
        v_delivery,
        case when v_delivery is null then 'NO_DELIVERY_OBSERVATION' end
      ),
      'handoff', private.eva_crm_shadow_observation(
        'agent_handoff_jobs',
        v_handoff_at,
        v_handoff,
        case
          when v_lead.conversation_id is null then 'NO_CONVERSATION_LINKED'
          when not v_handoff_authority_available then 'HANDOFF_AUTHORITY_UNAVAILABLE'
          when v_handoff is null then 'NO_HANDOFF_OBSERVATION'
        end
      ),
      'paymentActivation', private.eva_crm_shadow_observation(
        'eva_finance_contracts/eva_finance_payments',
        v_payment_at,
        v_payment,
        case when v_payment is null then 'NO_PAYMENT_OR_ACTIVATION_OBSERVATION' end
      )
    ),
    'externalEffects', false
  );
end;
$$;

revoke all on function public.eva_customer_360_current_moment(uuid, uuid)
  from public, anon;
grant execute on function public.eva_customer_360_current_moment(uuid, uuid) to authenticated;

create or replace function public.eva_crm_control_tower_snapshot(
  p_empresa_id uuid,
  p_limit integer default 50
) returns jsonb
language plpgsql
stable
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_user uuid := auth.uid();
  v_leads jsonb;
  v_delivery jsonb;
  v_handoffs jsonb;
  v_action_items jsonb;
  v_latest_lead_at timestamptz;
  v_latest_delivery_at timestamptz;
  v_latest_handoff_at timestamptz;
  v_handoff_authority_available boolean := to_regclass('public.agent_handoff_jobs') is not null;
  v_latest_action_at timestamptz;
begin
  if v_user is null
    or not private.eva_has_capability(p_empresa_id, 'sales.workspace.read', v_user) then
    raise exception 'Control Tower access denied' using errcode = '42501';
  end if;

  select
    jsonb_build_object(
      'active', count(*) filter (where lead.lifecycle_status = 'active'),
      'assigned', count(*) filter (where lead.assigned_seller_id is not null and lead.lifecycle_status = 'active'),
      'due', count(*) filter (where lead.next_action_at is not null and lead.next_action_at <= now() and lead.lifecycle_status = 'active'),
      'total', count(*)
    ),
    max(lead.updated_at)
  into v_leads, v_latest_lead_at
  from public.crm_leads lead
  where lead.empresa_id = p_empresa_id;

  select
    jsonb_build_object(
      'sent', count(*) filter (where event.event_type = 'sent'),
      'delivered', count(*) filter (where event.event_type = 'delivered'),
      'replied', count(*) filter (where event.event_type = 'replied'),
      'failed', count(*) filter (where event.event_type in ('failed', 'bounced', 'complained'))
    ),
    max(event.occurred_at)
  into v_delivery, v_latest_delivery_at
  from public.crm_campaign_delivery_events event
  where event.empresa_id = p_empresa_id;

  if v_handoff_authority_available then
    execute $handoffs$
      select
        jsonb_build_object(
          'pending', count(*) filter (where handoff.status in ('pending', 'processing', 'failed')),
          'completed', count(*) filter (where handoff.status = 'completed'),
          'superseded', count(*) filter (where handoff.status = 'superseded')
        ),
        max(greatest(handoff.updated_at, handoff.created_at))
      from public.agent_handoff_jobs handoff
      where handoff.empresa_id = $1
    $handoffs$
    into v_handoffs, v_latest_handoff_at
    using p_empresa_id;
  end if;

  select
    jsonb_build_object(
      'open', count(*) filter (where item.status in ('OPEN', 'IN_PROGRESS', 'BLOCKED')),
      'critical', count(*) filter (where item.priority = 'CRITICAL' and item.status in ('OPEN', 'IN_PROGRESS', 'BLOCKED')),
      'overdue', count(*) filter (where item.due_at is not null and item.due_at <= now() and item.status in ('OPEN', 'IN_PROGRESS', 'BLOCKED'))
    ),
    max(item.updated_at)
  into v_action_items, v_latest_action_at
  from public.eva_action_items item
  where item.empresa_id = p_empresa_id;

  return jsonb_build_object(
    'snapshotClass', 'EVA_CRM_CONTROL_TOWER',
    'mode', 'SHADOW_READ_ONLY',
    'empresaId', p_empresa_id,
    'generatedAt', now(),
    'limit', least(greatest(coalesce(p_limit, 50), 1), 250),
    'sources', jsonb_build_object(
      'leads', private.eva_crm_shadow_observation('crm_leads', v_latest_lead_at, v_leads),
      'delivery', private.eva_crm_shadow_observation('crm_campaign_delivery_events', v_latest_delivery_at, v_delivery, case when v_latest_delivery_at is null then 'NO_DELIVERY_OBSERVATION' end),
      'handoffs', private.eva_crm_shadow_observation(
        'agent_handoff_jobs',
        v_latest_handoff_at,
        v_handoffs,
        case
          when not v_handoff_authority_available then 'HANDOFF_AUTHORITY_UNAVAILABLE'
          when v_latest_handoff_at is null then 'NO_HANDOFF_OBSERVATION'
        end
      ),
      'actionItems', private.eva_crm_shadow_observation('eva_action_items', v_latest_action_at, v_action_items, case when v_latest_action_at is null then 'NO_ACTION_ITEM_OBSERVATION' end)
    ),
    'externalEffects', false
  );
end;
$$;

revoke all on function public.eva_crm_control_tower_snapshot(uuid, integer)
  from public, anon;
grant execute on function public.eva_crm_control_tower_snapshot(uuid, integer) to authenticated;

create or replace function public.eva_next_best_action_proposals(
  p_empresa_id uuid,
  p_customer_id uuid default null,
  p_limit integer default 50
) returns jsonb
language plpgsql
stable
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_user uuid := auth.uid();
  v_proposals jsonb;
begin
  if v_user is null
    or not private.eva_has_capability(p_empresa_id, 'sales.workspace.read', v_user) then
    raise exception 'Next Best Action access denied' using errcode = '42501';
  end if;

  if p_customer_id is not null and not exists (
    select 1 from public.crm_leads lead
    where lead.id = p_customer_id and lead.empresa_id = p_empresa_id
  ) then
    raise exception 'Customer not found' using errcode = '22023';
  end if;

  -- This is intentionally a proposal-only composer.  It reads existing Action
  -- Center rows and canonical next-action fields but never inserts, updates,
  -- submits or approves a Command Bus record.
  select coalesce(jsonb_agg(proposal order by (proposal->>'priorityRank')::integer desc, proposal->>'deadline' nulls last), '[]'::jsonb)
  into v_proposals
  from (
    select proposal
    from (
    select jsonb_build_object(
      'proposalId', 'action-item:' || item.id::text,
      'proposalType', 'EXISTING_ACTION_ITEM',
      'customerId', item.source_id,
      'reason', item.title,
      'priority', item.priority,
      'priorityRank', case item.priority when 'CRITICAL' then 4 when 'HIGH' then 3 when 'NORMAL' then 2 else 1 end,
      'deadline', item.due_at,
      'ownerUserId', item.owner_user_id,
      'confidence', 'VERIFIED',
      'source', jsonb_build_object('authority', 'eva_action_items', 'sourceId', item.id),
      'policyState', 'EXISTING_ACTION_REQUIRES_COMMAND_BUS_FOR_MUTATION',
      'mode', 'SHADOW_READ_ONLY',
      'externalEffects', false
    ) as proposal
    from public.eva_action_items item
    where item.empresa_id = p_empresa_id
      and item.status in ('OPEN', 'IN_PROGRESS', 'BLOCKED')
      and (p_customer_id is null or item.source_id = p_customer_id)

    union all

    select jsonb_build_object(
      'proposalId', 'crm-next-action:' || lead.id::text,
      'proposalType', 'CRM_NEXT_ACTION_REVIEW',
      'customerId', lead.id,
      'reason', 'Canonical CRM next action is due or scheduled for review.',
      'priority', case when lead.next_action_at <= now() then 'HIGH' else 'NORMAL' end,
      'priorityRank', case when lead.next_action_at <= now() then 3 else 2 end,
      'deadline', lead.next_action_at,
      'ownerUserId', lead.assigned_seller_id,
      'confidence', 'VERIFIED',
      'source', jsonb_build_object('authority', 'crm_leads', 'sourceId', lead.id),
      'policyState', 'PROPOSAL_ONLY_COMMAND_BUS_REQUIRED',
      'mode', 'SHADOW_READ_ONLY',
      'externalEffects', false
    )
    from public.crm_leads lead
    where lead.empresa_id = p_empresa_id
      and lead.lifecycle_status = 'active'
      and lead.next_action_at is not null
      and (p_customer_id is null or lead.id = p_customer_id)
    ) candidate
    order by (proposal->>'priorityRank')::integer desc, proposal->>'deadline' nulls last
    limit least(greatest(coalesce(p_limit, 50), 1), 250)
  ) limited;

  return jsonb_build_object(
    'snapshotClass', 'EVA_NEXT_BEST_ACTION_PROPOSALS',
    'mode', 'SHADOW_READ_ONLY',
    'empresaId', p_empresa_id,
    'customerId', p_customer_id,
    'generatedAt', now(),
    'proposals', v_proposals,
    'mutationPolicy', 'COMMAND_BUS_AND_HUMAN_POLICY_REQUIRED',
    'externalEffects', false
  );
end;
$$;

revoke all on function public.eva_next_best_action_proposals(uuid, uuid, integer)
  from public, anon;
grant execute on function public.eva_next_best_action_proposals(uuid, uuid, integer) to authenticated;

comment on function public.eva_customer_360_current_moment(uuid, uuid) is
  'Tenant-scoped SHADOW read model. Missing observations are UNKNOWN or UNAVAILABLE, never business zero. No external effects.';
comment on function public.eva_crm_control_tower_snapshot(uuid, integer) is
  'Tenant-scoped SHADOW Control Tower aggregate. Read-only and no external effects.';
comment on function public.eva_next_best_action_proposals(uuid, uuid, integer) is
  'Tenant-scoped proposal-only Next Best Action view over canonical CRM and Action Center. Never mutates or dispatches.';
