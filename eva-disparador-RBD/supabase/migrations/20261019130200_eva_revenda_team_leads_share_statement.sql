-- Franchise (revenda) ready to sell: its own intake queue, its CLT/MEI sellers and
-- their goals, AI handoffs in rotation to reseller sellers, lead redistribution
-- inside the team, per-seller numbers, the seller commission the reseller owes
-- and the 30% share statement. Additive only. Posting, month close, wallet credit
-- and payout stay paused by 20261015065849; nothing here credits, posts or pays
-- any franchise share or seller commission: Eva only computes and shows.
begin;

insert into public.eva_command_catalog(
  command_type,domain,record_type,mutation_mode,required_capability,risk_class,
  requires_human_approval,external_effect
) values
  ('commercial.revenda.team-member','PEOPLE','BUSINESS_UNIT','CUSTOM','franchise.own.read','HIGH',false,false),
  ('commercial.revenda.lead-reassign','CRM','LEAD','CUSTOM','franchise.own.read','MEDIUM',false,false),
  ('commercial.revenda.seller-goal','PEOPLE','BUSINESS_UNIT','CUSTOM','franchise.own.read','MEDIUM',false,false)
on conflict(command_type) do nothing;

-- How the reseller engages each seller. Drives the seller commission rule:
-- MEI earns on every paid sale, CLT only on production above the month goal.
alter table public.commercial_team_members
  add column if not exists contract_type text check (contract_type in ('CLT','MEI'));

-- Month goal per reseller seller (CLT commission threshold). Private; read and
-- written only through the scoped RPCs below.
create table private.eva_revenda_seller_goals (
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  business_unit_id uuid not null references private.eva_business_units(id) on delete restrict,
  seller_user_id uuid not null references public.profiles(id) on delete restrict,
  period_month date not null check (date_trunc('month',period_month)::date=period_month),
  target_cents bigint not null check (target_cents between 0 and 100000000),
  command_id uuid not null references public.eva_commands(id) on delete restrict,
  set_by uuid not null references auth.users(id),
  set_at timestamptz not null default now(),
  primary key (business_unit_id,seller_user_id,period_month)
);
alter table private.eva_revenda_seller_goals enable row level security;
revoke all on table private.eva_revenda_seller_goals from public,anon,authenticated;

-- Handoff rotation cursor: the seller who received an AI handoff least recently goes next.
create table private.eva_revenda_handoff_cursor (
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  seller_user_id uuid not null references public.profiles(id) on delete cascade,
  last_assigned_at timestamptz not null,
  primary key (empresa_id,seller_user_id)
);
alter table private.eva_revenda_handoff_cursor enable row level security;
revoke all on table private.eva_revenda_handoff_cursor from public,anon,authenticated;

-- Same idea one level up: the reseller that received a handoff least recently goes next.
create table private.eva_revenda_handoff_unit_cursor (
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  business_unit_id uuid not null references private.eva_business_units(id) on delete cascade,
  last_assigned_at timestamptz not null,
  primary key (empresa_id,business_unit_id)
);
alter table private.eva_revenda_handoff_unit_cursor enable row level security;
revoke all on table private.eva_revenda_handoff_unit_cursor from public,anon,authenticated;

-- Owner (C-Level + org.manage) or the unit's own franchise leader. Returns the
-- actor and whether it acted as the owner. The leader must still hold the scoped
-- franchise.own.read grant, so a role change revokes the power at once.
create function private.eva_revenda_assert_unit_manager(p_empresa_id uuid,p_business_unit_id uuid)
returns table(actor uuid,is_owner boolean,unit_id uuid)
language plpgsql stable security definer set search_path = '' as $$
declare v_actor uuid := private.eva_resolve_profile_user_id(auth.uid()); v_unit private.eva_business_units;
  v_owner boolean;
begin
  if auth.uid() is null or not coalesce(private.eva_profile_is_active(v_actor),false)
    or not coalesce(private.eva_is_member(p_empresa_id,v_actor),false) then
    raise exception 'revenda_manager_required' using errcode='42501';
  end if;
  select * into v_unit from private.eva_business_units u
   where u.id=p_business_unit_id and u.empresa_id=p_empresa_id and u.active
     and u.unit_type='franchise_external' and u.commercial_model='mobimedical_revenda_20261004';
  if not found then raise exception 'revenda_not_found' using errcode='22023'; end if;
  v_owner := coalesce(private.eva_is_c_level_owner(v_actor),false)
    and coalesce(private.eva_has_capability(p_empresa_id,v_actor,'org.manage'),false);
  if not v_owner and not (v_unit.franchise_owner_user_id=v_actor
    and coalesce(private.eva_has_capability(p_empresa_id,v_actor,'franchise.own.read'),false)) then
    raise exception 'revenda_manager_required' using errcode='42501';
  end if;
  return query select v_actor,v_owner,v_unit.id;
end; $$;

-- One active intake queue per reseller team; its members mirror the team.
-- Never touches the company's default inbound flag of an existing queue.
create function private.eva_revenda_ensure_intake_queue(p_business_unit_id uuid) returns uuid
language plpgsql security definer set search_path = '' as $$
declare v_unit private.eva_business_units; v_queue uuid;
begin
  select * into v_unit from private.eva_business_units u where u.id=p_business_unit_id;
  if not found or not v_unit.active or v_unit.commercial_model<>'mobimedical_revenda_20261004'
    or v_unit.source_commercial_team_id is null then
    return null;
  end if;
  select q.id into v_queue from public.crm_lead_intake_queues q
   where q.empresa_id=v_unit.empresa_id and q.commercial_team_id=v_unit.source_commercial_team_id and q.active
   order by q.created_at,q.id limit 1;
  if v_queue is null then
    insert into public.crm_lead_intake_queues(empresa_id,name,commercial_team_id,is_default_inbound,active)
    values(v_unit.empresa_id,left('Revenda '||v_unit.code||' - fila',120),v_unit.source_commercial_team_id,false,true)
    on conflict(empresa_id,name) do nothing
    returning id into v_queue;
    if v_queue is null then
      raise exception 'revenda_queue_name_taken' using errcode='23505';
    end if;
  end if;
  insert into public.crm_lead_intake_queue_members(queue_id,seller_user_id,active)
  select v_queue,m.seller_user_id,m.active from public.commercial_team_members m
   where m.team_id=v_unit.source_commercial_team_id
  on conflict(queue_id,seller_user_id) do update set active=excluded.active,updated_at=now()
    where public.crm_lead_intake_queue_members.active is distinct from excluded.active;
  return v_queue;
end; $$;

create function private.eva_revenda_unit_queue_trigger() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  perform private.eva_revenda_ensure_intake_queue(new.id);
  return new;
end; $$;
create trigger trg_eva_revenda_unit_queue
  after insert or update of commercial_model,source_commercial_team_id,active on private.eva_business_units
  for each row when (new.active and new.commercial_model='mobimedical_revenda_20261004'
    and new.source_commercial_team_id is not null)
  execute function private.eva_revenda_unit_queue_trigger();

-- A prospect a reseller seller registers for themselves belongs to the reseller:
-- it is recorded as claimed from the reseller queue, which the contract origin
-- trigger already maps to the unit. Server inserts (no auth.uid()) are unchanged.
create function private.eva_revenda_stamp_self_created_lead() returns trigger
language plpgsql security definer set search_path = '' as $$
declare v_queue uuid; v_count integer;
begin
  if auth.uid() is null or new.assigned_seller_id is distinct from auth.uid()
    or new.lead_queue_id is not null or new.claimed_from_queue_id is not null then
    return new;
  end if;
  select count(*),min(q.id::text)::uuid into v_count,v_queue
  from private.eva_business_units u
  join public.commercial_team_members m on m.team_id=u.source_commercial_team_id
   and m.seller_user_id=new.assigned_seller_id and m.active
  cross join lateral (select q.id from public.crm_lead_intake_queues q
    where q.empresa_id=u.empresa_id and q.commercial_team_id=u.source_commercial_team_id and q.active
    order by q.created_at,q.id limit 1) q
  where u.empresa_id=new.empresa_id and u.active and u.unit_type='franchise_external'
    and u.commercial_model='mobimedical_revenda_20261004';
  -- Ambiguous membership (two resellers) never guesses an attribution.
  if v_count<>1 then return new; end if;
  new.claimed_from_queue_id := v_queue;
  new.claimed_at := coalesce(new.claimed_at,now());
  return new;
end; $$;
create trigger trg_eva_revenda_self_created_lead
  before insert on public.crm_leads
  for each row execute function private.eva_revenda_stamp_self_created_lead();

-- Same predicate as 20261015060500, plus: an active seller of the unit's own
-- team (and queue) sees the reseller leads of that queue that are open or
-- assigned to them. Before this, only the unit leader passed the scoped check,
-- so the reseller's sellers could not open their own leads.
create or replace function private.crm_franchise_queue_lead_visible(p_empresa_id uuid,p_lead_id uuid,p_business_unit_id uuid default null)
returns boolean language sql stable security definer set search_path=''
as $$
 select auth.uid() is not null and exists (
  select 1 from public.crm_leads l
  join public.crm_lead_intake_queues q on q.id=coalesce(l.lead_queue_id,l.claimed_from_queue_id) and q.empresa_id=l.empresa_id and q.active
  join public.crm_lead_intake_queue_members m on m.queue_id=q.id and m.seller_user_id=auth.uid() and m.active
  join private.eva_business_units u on u.empresa_id=q.empresa_id and u.source_commercial_team_id=q.commercial_team_id and u.active
   and u.unit_type in ('franchise_external','franchise_like')
  where l.empresa_id=p_empresa_id and l.id=p_lead_id
   and ((l.lead_queue_id=q.id and l.assigned_seller_id is null)
    or (l.claimed_from_queue_id=q.id and l.assigned_seller_id=auth.uid()))
   and (p_business_unit_id is null or u.id=p_business_unit_id)
   -- Require exactly one mapping in total. An inactive duplicate still makes
   -- the queue ambiguous and must not grant franchise visibility.
   and (select count(*) from private.eva_business_units mapped where mapped.empresa_id=q.empresa_id and mapped.source_commercial_team_id=q.commercial_team_id)=1
   and (private.eva_business_unit_can_access_scoped(u.empresa_id,auth.uid(),u.id,'franchise.read.all','franchise.own.read')
    or exists(select 1 from public.commercial_team_members tm
      join public.crm_empresa_members em on em.empresa_id=u.empresa_id and em.user_id=tm.seller_user_id and em.active
      where tm.team_id=u.source_commercial_team_id and tm.seller_user_id=auth.uid() and tm.active))
 )
$$;
revoke all on function private.crm_franchise_queue_lead_visible(uuid,uuid,uuid) from public,anon;
grant execute on function private.crm_franchise_queue_lead_visible(uuid,uuid,uuid) to authenticated,service_role;

-- Who may sit on a reseller team: an active company member with the seller role,
-- or the unit's own leader (who also sells and enters the handoff rotation).
create function private.eva_revenda_seller_eligible(p_empresa_id uuid,p_unit private.eva_business_units,p_user_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists(select 1 from public.profiles p
      join public.crm_empresa_members em on em.user_id=p.id and em.empresa_id=p_empresa_id and em.active
      where p.id=p_user_id and p.active)
    and (exists(select 1 from public.user_roles r where r.user_id=p_user_id and r.role::text='seller')
      or p_unit.franchise_owner_user_id=p_user_id)
    and not exists(select 1 from public.commercial_team_members m
      join private.eva_business_units other on other.source_commercial_team_id=m.team_id
       and other.active and other.commercial_model='mobimedical_revenda_20261004' and other.id<>p_unit.id
      where m.seller_user_id=p_user_id and m.active);
$$;

-- Owner or unit leader: company sellers that may join this reseller. The leader
-- sees names only; the owner also sees the e-mail to tell homonyms apart.
create function public.eva_revenda_team_candidates(p_empresa_id uuid,p_business_unit_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_owner boolean; v_unit private.eva_business_units; v_rows jsonb;
begin
  select m.is_owner into v_owner
    from private.eva_revenda_assert_unit_manager(p_empresa_id,p_business_unit_id) m;
  select * into v_unit from private.eva_business_units u where u.id=p_business_unit_id;
  select coalesce(jsonb_agg(jsonb_build_object('userId',p.id,'name',coalesce(p.name,'Sem nome'),
      'email',case when v_owner then p.email end)
    order by p.name,p.id),'[]'::jsonb) into v_rows
  from public.profiles p
  where not exists(select 1 from public.commercial_team_members m
      where m.team_id=v_unit.source_commercial_team_id and m.seller_user_id=p.id)
    and private.eva_revenda_seller_eligible(p_empresa_id,v_unit,p.id);
  return jsonb_build_object('candidates',v_rows);
end; $$;

-- Owner or unit leader adds, (re)activates or deactivates a team seller and
-- records the engagement (CLT/MEI). The queue membership follows the team.
create function public.eva_revenda_team_member_set(
  p_empresa_id uuid,p_business_unit_id uuid,p_seller_user_id uuid,p_active boolean,
  p_contract_type text,p_reason text,p_idempotency_key text
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_actor uuid; v_owner boolean; v_unit private.eva_business_units;
  v_command public.eva_commands; v_payload jsonb; v_result jsonb;
  v_command_id uuid := gen_random_uuid(); v_existing public.commercial_team_members;
  v_type text := nullif(upper(btrim(coalesce(p_contract_type,''))),'');
begin
  if p_business_unit_id is null or p_seller_user_id is null or p_active is null
    or (v_type is not null and v_type not in ('CLT','MEI'))
    or char_length(btrim(coalesce(p_reason,''))) not between 5 and 500
    or char_length(btrim(coalesce(p_idempotency_key,''))) not between 8 and 200 then
    raise exception 'revenda_invalid_input' using errcode='22023';
  end if;
  select m.actor,m.is_owner into v_actor,v_owner
    from private.eva_revenda_assert_unit_manager(p_empresa_id,p_business_unit_id) m;
  select * into v_unit from private.eva_business_units u where u.id=p_business_unit_id;
  if v_unit.source_commercial_team_id is null then
    raise exception 'revenda_not_ready_for_sales' using errcode='22023';
  end if;
  v_payload := jsonb_build_object('businessUnitId',v_unit.id,'sellerUserId',p_seller_user_id,
    'active',p_active,'contractType',v_type,'reason',btrim(p_reason));
  perform pg_advisory_xact_lock(hashtextextended('revenda-team:'||v_unit.id::text,0));
  select * into v_command from public.eva_commands where empresa_id=p_empresa_id
    and command_type='commercial.revenda.team-member' and idempotency_key=btrim(p_idempotency_key);
  if found then
    if v_command.actor_user_id is distinct from v_actor or v_command.payload is distinct from v_payload then
      raise exception 'revenda_idempotency_conflict' using errcode='22023';
    end if;
    return v_command.result;
  end if;

  select * into v_existing from public.commercial_team_members m
   where m.team_id=v_unit.source_commercial_team_id and m.seller_user_id=p_seller_user_id;
  if not found and v_type is null then
    raise exception 'revenda_contract_type_required' using errcode='22023';
  end if;
  if p_active and not private.eva_revenda_seller_eligible(p_empresa_id,v_unit,p_seller_user_id) then
    if exists(select 1 from public.commercial_team_members m
        join private.eva_business_units other on other.source_commercial_team_id=m.team_id
         and other.active and other.commercial_model='mobimedical_revenda_20261004' and other.id<>v_unit.id
        where m.seller_user_id=p_seller_user_id and m.active) then
      raise exception 'revenda_seller_in_other_revenda' using errcode='23505';
    end if;
    raise exception 'revenda_seller_not_eligible' using errcode='22023';
  end if;

  insert into public.commercial_team_members(team_id,seller_user_id,active,contract_type)
  values(v_unit.source_commercial_team_id,p_seller_user_id,p_active,v_type)
  on conflict(team_id,seller_user_id) do update set active=excluded.active,
    contract_type=coalesce(excluded.contract_type,public.commercial_team_members.contract_type),
    updated_at=now();
  perform private.eva_revenda_ensure_intake_queue(v_unit.id);

  v_result := jsonb_build_object('businessUnitId',v_unit.id,'sellerUserId',p_seller_user_id,
    'active',p_active,'contractType',coalesce(v_type,v_existing.contract_type),
    'commandId',v_command_id,'externalEffects',false);
  insert into public.eva_commands(id,empresa_id,command_type,aggregate_type,aggregate_id,
    idempotency_key,payload,status,required_capability,risk_class,external_effect,dry_run,
    reason_code,result,actor_user_id,approved_by,approved_at)
  values(v_command_id,p_empresa_id,'commercial.revenda.team-member','commercial.business_unit',v_unit.id,
    btrim(p_idempotency_key),v_payload,'EXECUTED','franchise.own.read','HIGH',false,false,
    case when v_owner then 'CLEVEL_DECISION' else 'USER_REQUEST' end,v_result,v_actor,v_actor,now());
  insert into public.eva_event_ledger(empresa_id,aggregate_type,aggregate_id,event_type,
    reason_code,payload,causation_id,actor_user_id)
  values(p_empresa_id,'commercial.business_unit',v_unit.id,'commercial.revenda.team_member_changed',
    case when v_owner then 'CLEVEL_DECISION' else 'USER_REQUEST' end,v_payload||v_result,v_command_id,v_actor);
  return v_result;
end; $$;

-- Owner or unit leader sets a seller's month goal (the CLT commission threshold).
create function public.eva_revenda_seller_goal_set(
  p_empresa_id uuid,p_business_unit_id uuid,p_seller_user_id uuid,p_period_month date,
  p_target_cents bigint,p_reason text,p_idempotency_key text
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_actor uuid; v_owner boolean; v_unit private.eva_business_units;
  v_command public.eva_commands; v_payload jsonb; v_result jsonb; v_command_id uuid := gen_random_uuid();
begin
  if p_business_unit_id is null or p_seller_user_id is null or p_period_month is null
    or date_trunc('month',p_period_month)::date<>p_period_month
    or p_target_cents is null or p_target_cents not between 0 and 100000000
    or char_length(btrim(coalesce(p_reason,''))) not between 5 and 500
    or char_length(btrim(coalesce(p_idempotency_key,''))) not between 8 and 200 then
    raise exception 'revenda_invalid_input' using errcode='22023';
  end if;
  select m.actor,m.is_owner into v_actor,v_owner
    from private.eva_revenda_assert_unit_manager(p_empresa_id,p_business_unit_id) m;
  select * into v_unit from private.eva_business_units u where u.id=p_business_unit_id;
  if not exists(select 1 from public.commercial_team_members m
      where m.team_id=v_unit.source_commercial_team_id and m.seller_user_id=p_seller_user_id) then
    raise exception 'revenda_seller_not_in_team' using errcode='22023';
  end if;
  v_payload := jsonb_build_object('businessUnitId',v_unit.id,'sellerUserId',p_seller_user_id,
    'periodMonth',p_period_month,'targetCents',p_target_cents,'reason',btrim(p_reason));
  select * into v_command from public.eva_commands where empresa_id=p_empresa_id
    and command_type='commercial.revenda.seller-goal' and idempotency_key=btrim(p_idempotency_key);
  if found then
    if v_command.actor_user_id is distinct from v_actor or v_command.payload is distinct from v_payload then
      raise exception 'revenda_idempotency_conflict' using errcode='22023';
    end if;
    return v_command.result;
  end if;
  v_result := jsonb_build_object('businessUnitId',v_unit.id,'sellerUserId',p_seller_user_id,
    'periodMonth',p_period_month,'targetCents',p_target_cents,'commandId',v_command_id,'externalEffects',false);
  insert into public.eva_commands(id,empresa_id,command_type,aggregate_type,aggregate_id,
    idempotency_key,payload,status,required_capability,risk_class,external_effect,dry_run,
    reason_code,result,actor_user_id,approved_by,approved_at)
  values(v_command_id,p_empresa_id,'commercial.revenda.seller-goal','commercial.business_unit',v_unit.id,
    btrim(p_idempotency_key),v_payload,'EXECUTED','franchise.own.read','MEDIUM',false,false,
    case when v_owner then 'CLEVEL_DECISION' else 'USER_REQUEST' end,v_result,v_actor,v_actor,now());
  insert into private.eva_revenda_seller_goals(empresa_id,business_unit_id,seller_user_id,period_month,
    target_cents,command_id,set_by)
  values(p_empresa_id,v_unit.id,p_seller_user_id,p_period_month,p_target_cents,v_command_id,v_actor)
  on conflict(business_unit_id,seller_user_id,period_month) do update
    set target_cents=excluded.target_cents,command_id=excluded.command_id,set_by=excluded.set_by,set_at=now();
  return v_result;
end; $$;

-- A lead's owner must be a seller of its pipeline (crm_leads_assigned_pipeline_seller_fkey).
-- Before a reseller seller receives a lead, seat them at the end of that pipeline.
create function private.eva_revenda_ensure_pipeline_seller(p_pipeline_id uuid,p_seller_user_id uuid)
returns void language sql security definer set search_path = '' as $$
  insert into public.pipeline_sellers(pipeline_id,seller_id,position,empresa_id)
  select p.id,p_seller_user_id,
    coalesce((select max(ps.position) from public.pipeline_sellers ps where ps.pipeline_id=p.id),-1)+1,
    p.empresa_id
    from public.pipelines p
   where p.id=p_pipeline_id
  on conflict (pipeline_id,seller_id) do nothing;
$$;

-- Owner or leader moves a reseller lead to another active seller of the same
-- team. The lead keeps its reseller queue, so the future sale stays attributed.
create function public.eva_revenda_reassign_lead(
  p_empresa_id uuid,p_business_unit_id uuid,p_lead_id uuid,p_seller_user_id uuid,
  p_reason text,p_idempotency_key text
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_actor uuid; v_owner boolean; v_unit private.eva_business_units; v_lead public.crm_leads;
  v_command public.eva_commands; v_payload jsonb; v_result jsonb; v_command_id uuid := gen_random_uuid();
begin
  if p_business_unit_id is null or p_lead_id is null or p_seller_user_id is null
    or char_length(btrim(coalesce(p_reason,''))) not between 5 and 500
    or char_length(btrim(coalesce(p_idempotency_key,''))) not between 8 and 200 then
    raise exception 'revenda_invalid_input' using errcode='22023';
  end if;
  select m.actor,m.is_owner into v_actor,v_owner
    from private.eva_revenda_assert_unit_manager(p_empresa_id,p_business_unit_id) m;
  select * into v_unit from private.eva_business_units u where u.id=p_business_unit_id;
  v_payload := jsonb_build_object('businessUnitId',v_unit.id,'leadId',p_lead_id,
    'sellerUserId',p_seller_user_id,'reason',btrim(p_reason));
  select * into v_command from public.eva_commands where empresa_id=p_empresa_id
    and command_type='commercial.revenda.lead-reassign' and idempotency_key=btrim(p_idempotency_key);
  if found then
    if v_command.actor_user_id is distinct from v_actor or v_command.payload is distinct from v_payload then
      raise exception 'revenda_idempotency_conflict' using errcode='22023';
    end if;
    return v_command.result;
  end if;

  select l.* into v_lead from public.crm_leads l
  join public.crm_lead_intake_queues q on q.id=coalesce(l.claimed_from_queue_id,l.lead_queue_id)
   and q.empresa_id=l.empresa_id and q.commercial_team_id=v_unit.source_commercial_team_id
  where l.id=p_lead_id and l.empresa_id=p_empresa_id
  for update of l;
  if not found then raise exception 'revenda_lead_not_found' using errcode='22023'; end if;
  if v_lead.lifecycle_status in ('converted','lost','archived') then
    raise exception 'revenda_lead_closed' using errcode='22023';
  end if;
  if not exists(select 1 from public.commercial_team_members m
      join public.crm_empresa_members em on em.empresa_id=p_empresa_id and em.user_id=m.seller_user_id and em.active
      join public.profiles p on p.id=m.seller_user_id and p.active
      where m.team_id=v_unit.source_commercial_team_id and m.seller_user_id=p_seller_user_id and m.active) then
    raise exception 'revenda_seller_not_in_team' using errcode='22023';
  end if;

  perform private.eva_revenda_ensure_pipeline_seller(v_lead.pipeline_id,p_seller_user_id);
  update public.crm_leads set assigned_seller_id=p_seller_user_id,
    claimed_from_queue_id=coalesce(claimed_from_queue_id,lead_queue_id),
    lead_queue_id=null,
    claimed_at=coalesce(claimed_at,now()),
    updated_at=now()
  where id=v_lead.id;
  insert into public.crm_lead_audit_events(empresa_id,lead_id,actor_user_id,source,action,metadata)
  values(p_empresa_id,v_lead.id,v_actor,'eva_revenda','lead_reassigned',
    jsonb_build_object('businessUnitId',v_unit.id,'fromSellerUserId',v_lead.assigned_seller_id,
      'toSellerUserId',p_seller_user_id,'commandId',v_command_id));

  v_result := jsonb_build_object('leadId',v_lead.id,'sellerUserId',p_seller_user_id,
    'previousSellerUserId',v_lead.assigned_seller_id,'commandId',v_command_id,'externalEffects',false);
  insert into public.eva_commands(id,empresa_id,command_type,aggregate_type,aggregate_id,
    idempotency_key,payload,status,required_capability,risk_class,external_effect,dry_run,
    reason_code,result,actor_user_id,approved_by,approved_at)
  values(v_command_id,p_empresa_id,'commercial.revenda.lead-reassign','crm.lead',v_lead.id,
    btrim(p_idempotency_key),v_payload,'EXECUTED','franchise.own.read','MEDIUM',false,false,
    case when v_owner then 'CLEVEL_DECISION' else 'USER_REQUEST' end,v_result,v_actor,v_actor,now());
  return v_result;
end; $$;

-- Covered lives of a contract: the patient checkout snapshot, else the lives the
-- accepted seller proposal wrote on the contract (commercial_snapshot.lives),
-- else the approved plan terms of its offer. Never a default: missing stays missing.
create function private.eva_revenda_contract_covered_lives(p_contract_id uuid)
returns table(lives integer,source text)
language sql stable security definer set search_path = '' as $$
  select coalesce(
      case when jsonb_typeof(c.commercial_snapshot->'patientPlan'->'totalLives')='number'
        then (c.commercial_snapshot->'patientPlan'->>'totalLives')::integer end,
      case when jsonb_typeof(c.commercial_snapshot->'lives')='number'
        then (c.commercial_snapshot->>'lives')::integer end,
      terms.total_lives),
    case when jsonb_typeof(c.commercial_snapshot->'patientPlan'->'totalLives')='number'
        or jsonb_typeof(c.commercial_snapshot->'lives')='number' then 'contract'
      when terms.total_lives is not null then 'offer' else 'missing' end
  from public.eva_finance_contracts c
  left join private.eva_patient_plan_offer_terms terms
    on terms.offer_id=c.offer_id and terms.empresa_id=c.empresa_id
  where c.id=p_contract_id;
$$;

create or replace function private.eva_franchise_company_covered_lives(p_empresa_id uuid) returns integer
language sql stable security definer set search_path = '' as $$
  select coalesce(sum(greatest(coalesce(lives.lives,0),0)),0)::integer
    from public.eva_finance_contracts c
    cross join lateral private.eva_revenda_contract_covered_lives(c.id) lives
   where c.empresa_id=p_empresa_id and c.status='active' and c.cancelled_at is null;
$$;

-- Same frozen formula as 20261017000100; the only change is that covered lives
-- fall back to the offer's approved plan terms. Still runs only when the
-- finance_posting runtime gate fires the receivable trigger.
create or replace function private.eva_franchise_accrue_share_for_payment(p_payment_id uuid)
returns uuid
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
declare
  v_receivable public.eva_finance_receivables;
  v_payment public.eva_finance_payments;
  v_contract public.eva_finance_contracts;
  v_assignment private.eva_franchise_customer_assignments;
  v_unit private.eva_business_units;
  v_ref private.eva_franchise_lsx_cost_references;
  v_tax_ref private.eva_franchise_tax_references;
  v_tax bigint;
  v_lives integer;
  v_lives_source text;
  v_company_lives integer;
  v_on date;
  v_lsx bigint;
  v_base bigint;
  v_share bigint;
  v_id uuid;
begin
  select * into v_receivable from public.eva_finance_receivables
   where payment_id=p_payment_id and status='available' and reversed_at is null;
  if not found or v_receivable.source_contract_id is null then return null; end if;
  select * into v_payment from public.eva_finance_payments where id=p_payment_id;
  select * into v_contract from public.eva_finance_contracts where id=v_receivable.source_contract_id;
  if not found or v_contract.status not in ('active','completed') or v_contract.cancelled_at is not null then
    return null;
  end if;

  -- The server-stamped contract origin wins; the legacy assignment is a fallback.
  if v_contract.business_unit_id is not null then
    select * into v_unit from private.eva_business_units
     where id=v_contract.business_unit_id and empresa_id=v_contract.empresa_id and active;
  else
    select * into v_assignment from private.eva_franchise_customer_assignments
     where empresa_id=v_contract.empresa_id and customer_id=v_contract.customer_id and active
       and (contract_id is null or contract_id=v_contract.id)
     order by (contract_id=v_contract.id) desc,assigned_at desc limit 1;
    if not found then return null; end if;
    select * into v_unit from private.eva_business_units where id=v_assignment.business_unit_id and active;
  end if;
  if not found or v_unit.unit_type<>'franchise_external' or v_unit.external_share_bps<>3000 then
    return null;
  end if;

  -- Fail closed: no covered-lives evidence or no approved LSX reference means no entry.
  select lives.lives,lives.source into v_lives,v_lives_source
    from private.eva_revenda_contract_covered_lives(v_contract.id) lives;
  if v_lives is null or v_lives <= 0 then return null; end if;

  v_on := (coalesce(v_payment.paid_at,v_receivable.available_at,now()) at time zone 'America/Sao_Paulo')::date;
  v_company_lives := private.eva_franchise_company_covered_lives(v_contract.empresa_id);
  select * into v_ref from private.eva_franchise_lsx_cost_references r
   where r.empresa_id=v_contract.empresa_id
     and r.effective_from<=v_on and (r.effective_until is null or r.effective_until>v_on)
     and r.min_lives<=v_company_lives and (r.max_lives is null or v_company_lives<=r.max_lives)
   order by r.effective_from desc,r.created_at desc limit 1;
  if not found then return null; end if;
  -- Reference tax of the issuing company in force on the payment date.
  select * into v_tax_ref from private.eva_franchise_tax_references t
   where t.empresa_id=v_contract.empresa_id and t.effective_from<=v_on
   order by t.effective_from desc limit 1;
  if not found then return null; end if;

  v_tax := round(v_receivable.gross_amount_cents*v_tax_ref.rate_bps/10000.0)::bigint;
  v_lsx := v_lives::bigint*v_ref.cost_per_life_cents;
  v_base := greatest(v_receivable.gross_amount_cents-v_tax-v_lsx,0);
  v_share := round(v_base*3000/10000.0)::bigint;

  -- First calculation is frozen; a replay never rewrites the snapshot.
  insert into private.eva_franchise_share_entries(
    empresa_id,business_unit_id,payment_id,gross_received_cents,tax_cents,eligible_base_cents,
    share_bps,share_cents,status,covered_lives,lsx_reference_id,lsx_cost_cents,tax_reference_id,basis_snapshot
  ) values(
    v_contract.empresa_id,v_unit.id,p_payment_id,v_receivable.gross_amount_cents,
    v_tax,v_base,3000,v_share,'accrued',v_lives,v_ref.id,v_lsx,v_tax_ref.id,
    jsonb_build_object(
      'policyVersion','franchise-share-20261016',
      'formula','30% x max(0, received - received x taxReferenceRate - lives x lsxReferencePerLife)',
      'receivedCents',v_receivable.gross_amount_cents,
      'taxCents',v_tax,
      'taxReference',jsonb_build_object('id',v_tax_ref.id,'version',v_tax_ref.version,
        'taxRegime',v_tax_ref.tax_regime,'regimeDetail',v_tax_ref.regime_detail,
        'rateBps',v_tax_ref.rate_bps,'effectiveFrom',v_tax_ref.effective_from),
      'receivableTaxCents',v_receivable.tax_amount_cents,
      'coveredLives',v_lives,
      'coveredLivesSource',v_lives_source,
      'companyCoveredLives',v_company_lives,
      'lsxReference',jsonb_build_object('id',v_ref.id,'version',v_ref.version,
        'tierCode',v_ref.tier_code,'costPerLifeCents',v_ref.cost_per_life_cents,
        'effectiveFrom',v_ref.effective_from),
      'lsxCostCents',v_lsx,
      'eligibleBaseCents',v_base,
      'shareBps',3000,
      'shareCents',v_share,
      'lsxMinimumGap','mobimedical_cost_not_deducted',
      'contractId',v_contract.id,
      'businessUnitId',v_unit.id,
      'calculatedOn',v_on
    )
  ) on conflict(business_unit_id,payment_id) do nothing
  returning id into v_id;
  if v_id is null then
    select id into v_id from private.eva_franchise_share_entries
     where business_unit_id=v_unit.id and payment_id=p_payment_id;
  end if;
  return v_id;
end;
$$;

-- Per-seller numbers of one month for the unit (leader, owner or global reader).
create function public.eva_revenda_team_performance(
  p_empresa_id uuid,p_business_unit_id uuid default null,p_period_month date default null
) returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_unit private.eva_business_units := private.eva_revenda_resolve_unit(p_empresa_id,p_business_unit_id);
  v_month date; v_start timestamptz; v_end timestamptz; v_rows jsonb; v_unassigned integer;
begin
  v_month := coalesce(p_period_month,date_trunc('month',now() at time zone 'America/Sao_Paulo')::date);
  if date_trunc('month',v_month)::date<>v_month then
    raise exception 'revenda_period_invalid' using errcode='22023';
  end if;
  v_start := v_month::timestamp at time zone 'America/Sao_Paulo';
  v_end := (v_month + interval '1 month')::timestamp at time zone 'America/Sao_Paulo';

  with unit_leads as (
    select l.id,l.assigned_seller_id,l.lifecycle_status,l.created_at
      from public.crm_leads l
      join public.crm_lead_intake_queues q on q.id=coalesce(l.claimed_from_queue_id,l.lead_queue_id)
     where l.empresa_id=p_empresa_id and q.empresa_id=p_empresa_id
       and v_unit.source_commercial_team_id is not null
       and q.commercial_team_id=v_unit.source_commercial_team_id
  ), unit_receipts as (
    select c.id as contract_id,c.seller_user_id,r.gross_amount_cents
      from public.eva_finance_contracts c
      join public.eva_finance_receivables r on r.source_contract_id=c.id and r.empresa_id=p_empresa_id
      join public.eva_finance_payments p on p.id=r.payment_id
     where c.empresa_id=p_empresa_id and c.business_unit_id=v_unit.id
       and r.status='available' and r.reversed_at is null and p.status='confirmed'
       and coalesce(p.paid_at,r.available_at)>=v_start and coalesce(p.paid_at,r.available_at)<v_end
  )
  select coalesce(jsonb_agg(jsonb_build_object(
    'userId',m.seller_user_id,'name',coalesce(pr.name,m.seller_user_id::text),'active',m.active,
    'contractType',m.contract_type,
    'goalCents',(select g.target_cents from private.eva_revenda_seller_goals g
      where g.business_unit_id=v_unit.id and g.seller_user_id=m.seller_user_id and g.period_month=v_month),
    'openLeads',(select count(*) from unit_leads ul where ul.assigned_seller_id=m.seller_user_id
      and ul.lifecycle_status in ('active','qualified')),
    'newLeadsInMonth',(select count(*) from unit_leads ul where ul.assigned_seller_id=m.seller_user_id
      and ul.created_at>=v_start and ul.created_at<v_end),
    'convertedLeads',(select count(*) from unit_leads ul where ul.assigned_seller_id=m.seller_user_id
      and ul.lifecycle_status='converted'),
    'contractsInMonth',(select count(*) from public.eva_finance_contracts c
      where c.empresa_id=p_empresa_id and c.business_unit_id=v_unit.id and c.seller_user_id=m.seller_user_id
        and c.cancelled_at is null and c.status<>'draft' and c.created_at>=v_start and c.created_at<v_end),
    'paidContractsInMonth',(select count(distinct ur.contract_id) from unit_receipts ur where ur.seller_user_id=m.seller_user_id),
    'receivedInMonthCents',(select coalesce(sum(ur.gross_amount_cents),0) from unit_receipts ur where ur.seller_user_id=m.seller_user_id)
  ) order by m.active desc,pr.name,m.seller_user_id),'[]'::jsonb) into v_rows
  from public.commercial_team_members m
  left join public.profiles pr on pr.id=m.seller_user_id
  where m.team_id=v_unit.source_commercial_team_id;

  select count(*) into v_unassigned from public.crm_leads l
    join public.crm_lead_intake_queues q on q.id=l.lead_queue_id
   where l.empresa_id=p_empresa_id and l.assigned_seller_id is null
     and v_unit.source_commercial_team_id is not null
     and q.commercial_team_id=v_unit.source_commercial_team_id
     and l.lifecycle_status in ('active','qualified');

  return jsonb_build_object('businessUnitId',v_unit.id,'periodMonth',v_month,
    'sellers',v_rows,'unassignedOpenLeads',v_unassigned,'externalEffects',false);
end; $$;

-- Month statement of the 30% share, per confirmed receipt of a unit contract.
-- A frozen accrual wins; otherwise it is a preview with the same formula and
-- references. Nothing is credited or paid: payout stays paused.
create function public.eva_revenda_share_statement(
  p_empresa_id uuid,p_business_unit_id uuid default null,p_period_month date default null
) returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_unit private.eva_business_units := private.eva_revenda_resolve_unit(p_empresa_id,p_business_unit_id);
  v_month date; v_start timestamptz; v_end timestamptz; v_company_lives integer;
  v_rows jsonb; v_totals jsonb; v_tax private.eva_franchise_tax_references;
  v_lsx private.eva_franchise_lsx_cost_references;
begin
  v_month := coalesce(p_period_month,date_trunc('month',now() at time zone 'America/Sao_Paulo')::date);
  if date_trunc('month',v_month)::date<>v_month then
    raise exception 'revenda_period_invalid' using errcode='22023';
  end if;
  v_start := v_month::timestamp at time zone 'America/Sao_Paulo';
  v_end := (v_month + interval '1 month')::timestamp at time zone 'America/Sao_Paulo';
  v_company_lives := private.eva_franchise_company_covered_lives(p_empresa_id);

  with receipts as (
    select r.payment_id,c.id as contract_id,c.contract_number,c.seller_user_id,
      r.gross_amount_cents as received_cents,coalesce(p.paid_at,r.available_at) as paid_at,
      ((coalesce(p.paid_at,r.available_at)) at time zone 'America/Sao_Paulo')::date as paid_on,
      lives.lives,lives.source as lives_source
    from public.eva_finance_contracts c
    join public.eva_finance_receivables r on r.source_contract_id=c.id and r.empresa_id=p_empresa_id
    join public.eva_finance_payments p on p.id=r.payment_id
    cross join lateral private.eva_revenda_contract_covered_lives(c.id) lives
    where c.empresa_id=p_empresa_id and c.business_unit_id=v_unit.id
      and r.status='available' and r.reversed_at is null and p.status='confirmed'
      and coalesce(p.paid_at,r.available_at)>=v_start and coalesce(p.paid_at,r.available_at)<v_end
  ), priced as (
    select rc.*,entry.id as entry_id,entry.tax_cents as entry_tax,entry.lsx_cost_cents as entry_lsx,
      entry.eligible_base_cents as entry_base,entry.share_cents as entry_share,entry.covered_lives as entry_lives,
      tax.rate_bps,lsx.cost_per_life_cents
    from receipts rc
    left join private.eva_franchise_share_entries entry
      on entry.business_unit_id=v_unit.id and entry.payment_id=rc.payment_id
    left join lateral (select t.rate_bps from private.eva_franchise_tax_references t
      where t.empresa_id=p_empresa_id and t.effective_from<=rc.paid_on
      order by t.effective_from desc limit 1) tax on true
    left join lateral (select l.cost_per_life_cents from private.eva_franchise_lsx_cost_references l
      where l.empresa_id=p_empresa_id and l.effective_from<=rc.paid_on
        and (l.effective_until is null or l.effective_until>rc.paid_on)
        and l.min_lives<=v_company_lives and (l.max_lives is null or v_company_lives<=l.max_lives)
      order by l.effective_from desc,l.created_at desc limit 1) lsx on true
  ), lines as (
    select pr.*,
      case when pr.entry_id is not null then 'frozen'
        when coalesce(pr.lives,0)<=0 then 'missing_lives'
        when pr.rate_bps is null or pr.cost_per_life_cents is null then 'missing_reference'
        else 'preview' end as line_status,
      case when pr.entry_id is not null then pr.entry_tax
        when pr.rate_bps is not null then round(pr.received_cents*pr.rate_bps/10000.0)::bigint end as tax_cents,
      case when pr.entry_id is not null then pr.entry_lsx
        when pr.cost_per_life_cents is not null and coalesce(pr.lives,0)>0
          then pr.lives::bigint*pr.cost_per_life_cents end as lsx_cents
    from priced pr
  ), computed as (
    select ln.*,
      case when ln.entry_id is not null then ln.entry_base
        when ln.line_status='preview' then greatest(ln.received_cents-ln.tax_cents-ln.lsx_cents,0) end as base_cents
    from lines ln
  ), share_lines as (
    select cp.*,
      case when cp.entry_id is not null then cp.entry_share
        when cp.line_status='preview' then round(cp.base_cents*3000/10000.0)::bigint end as share_cents
    from computed cp
  )
  select coalesce(jsonb_agg(jsonb_build_object(
      'paymentId',f.payment_id,'contractId',f.contract_id,'contractNumber',f.contract_number,
      'sellerUserId',f.seller_user_id,'paidAt',f.paid_at,'receivedCents',f.received_cents,
      'coveredLives',coalesce(f.entry_lives,f.lives),'coveredLivesSource',f.lives_source,
      'taxCents',f.tax_cents,'lsxCents',f.lsx_cents,'baseCents',f.base_cents,'shareCents',f.share_cents,
      'status',f.line_status) order by f.paid_at,f.payment_id),'[]'::jsonb),
    jsonb_build_object(
      'receivedCents',coalesce(sum(f.received_cents),0),
      'taxCents',coalesce(sum(f.tax_cents) filter (where f.share_cents is not null),0),
      'lsxCents',coalesce(sum(f.lsx_cents) filter (where f.share_cents is not null),0),
      'baseCents',coalesce(sum(f.base_cents),0),
      'shareCents',coalesce(sum(f.share_cents),0),
      'frozenShareCents',coalesce(sum(f.share_cents) filter (where f.line_status='frozen'),0),
      'previewShareCents',coalesce(sum(f.share_cents) filter (where f.line_status='preview'),0),
      'linesWithoutShare',count(*) filter (where f.share_cents is null),
      'payments',count(*))
    into v_rows,v_totals
  from share_lines f;

  select * into v_tax from private.eva_franchise_tax_references t
   where t.empresa_id=p_empresa_id and t.effective_from<=least(current_date,(v_month + interval '1 month' - interval '1 day')::date)
   order by t.effective_from desc limit 1;
  select * into v_lsx from private.eva_franchise_lsx_cost_references l
   where l.empresa_id=p_empresa_id
     and l.effective_from<=least(current_date,(v_month + interval '1 month' - interval '1 day')::date)
     and (l.effective_until is null or l.effective_until>least(current_date,(v_month + interval '1 month' - interval '1 day')::date))
     and l.min_lives<=v_company_lives and (l.max_lives is null or v_company_lives<=l.max_lives)
   order by l.effective_from desc,l.created_at desc limit 1;

  return jsonb_build_object('businessUnitId',v_unit.id,'periodMonth',v_month,
    'shareBps',3000,
    'references',jsonb_build_object(
      'taxRateBps',v_tax.rate_bps,'taxVersion',v_tax.version,'taxRegimeDetail',v_tax.regime_detail,
      'lsxCostPerLifeCents',v_lsx.cost_per_life_cents,'lsxVersion',v_lsx.version,'lsxTierCode',v_lsx.tier_code),
    'lines',v_rows,'totals',v_totals,
    'payout',jsonb_build_object('status','paused','reason','FRANCHISE_SHARE_BASIS_PENDING_NF_LSX'),
    'mode','statement','externalEffects',false);
end; $$;

-- Eva sells alone whenever it can. When it cannot (5+ lives, the customer asks
-- for a person, an impasse) it hands the conversation over, and the receiver is
-- a seller of a reseller released for sales, in two rotations: first across the
-- ready resellers (the one that received a handoff least recently goes next), then
-- inside that reseller (present sellers first, then the least recently assigned).
-- With a single ready reseller every handoff goes to its team.
create function private.eva_revenda_pick_handoff_seller(p_empresa_id uuid)
returns table(seller_user_id uuid,queue_id uuid,business_unit_id uuid)
language plpgsql security definer set search_path = '' as $$
declare v_seller uuid; v_queue uuid; v_unit uuid;
begin
  perform pg_advisory_xact_lock(hashtextextended('revenda-handoff:'||p_empresa_id::text,0));
  select pool.member_id,pool.member_queue_id,pool.member_unit_id into v_seller,v_queue,v_unit
  from (
    select m.seller_user_id as member_id,q.id as member_queue_id,u.id as member_unit_id,
      exists(select 1 from private.eva_sales_seller_routing_presence presence
        where presence.empresa_id=p_empresa_id and presence.seller_user_id=m.seller_user_id
          and presence.status='available'
          and (presence.available_until is null or presence.available_until>now())) as present,
      cursor_row.last_assigned_at,unit_cursor.last_assigned_at as unit_last_assigned_at
    from private.eva_business_units u
    join public.commercial_team_members m on m.team_id=u.source_commercial_team_id and m.active
    join public.profiles p on p.id=m.seller_user_id and p.active
    join public.crm_empresa_members em on em.empresa_id=u.empresa_id and em.user_id=m.seller_user_id and em.active
    cross join lateral (select queue.id from public.crm_lead_intake_queues queue
      where queue.empresa_id=u.empresa_id and queue.commercial_team_id=u.source_commercial_team_id and queue.active
      order by queue.created_at,queue.id limit 1) q
    join public.crm_lead_intake_queue_members qm on qm.queue_id=q.id and qm.seller_user_id=m.seller_user_id and qm.active
    left join private.eva_revenda_handoff_cursor cursor_row
      on cursor_row.empresa_id=p_empresa_id and cursor_row.seller_user_id=m.seller_user_id
    left join private.eva_revenda_handoff_unit_cursor unit_cursor
      on unit_cursor.empresa_id=p_empresa_id and unit_cursor.business_unit_id=u.id
    where u.empresa_id=p_empresa_id and u.active and u.unit_type='franchise_external'
      and u.commercial_model='mobimedical_revenda_20261004' and u.revenda_sales_ready
      and (select count(*) from private.eva_business_units mapped
        where mapped.empresa_id=u.empresa_id and mapped.source_commercial_team_id=u.source_commercial_team_id)=1
  ) pool
  order by pool.unit_last_assigned_at asc nulls first,pool.member_unit_id,
    pool.present desc,pool.last_assigned_at asc nulls first,pool.member_id
  limit 1;
  if v_seller is null then return; end if;
  insert into private.eva_revenda_handoff_cursor(empresa_id,seller_user_id,last_assigned_at)
  values(p_empresa_id,v_seller,clock_timestamp())
  on conflict on constraint eva_revenda_handoff_cursor_pkey do update set last_assigned_at=excluded.last_assigned_at;
  insert into private.eva_revenda_handoff_unit_cursor(empresa_id,business_unit_id,last_assigned_at)
  values(p_empresa_id,v_unit,clock_timestamp())
  on conflict on constraint eva_revenda_handoff_unit_cursor_pkey do update set last_assigned_at=excluded.last_assigned_at;
  return query select v_seller,v_queue,v_unit;
end; $$;

-- The AI handoff RPC keeps its production body (it differs from the repository
-- copy) under a new name; the public name becomes a wrapper that, for a lead the
-- handoff has just created, moves it to the next reseller seller and records it
-- as claimed from the reseller queue, so the sale and the share stay with the
-- reseller. Without a reseller seller the original pipeline rotation stands.
do $$
begin
  if not exists(select 1 from pg_catalog.pg_proc p
      where p.oid='public.create_crm_lead_for_transfer(uuid)'::regprocedure
        and p.prorettype='public.crm_leads'::regtype
        and p.proargnames=array['_conversation_id']) then
    raise exception 'create_crm_lead_for_transfer has an unexpected signature; review before wrapping';
  end if;
end $$;
alter function public.create_crm_lead_for_transfer(uuid) rename to create_crm_lead_for_transfer_pipeline_rr;
revoke all on function public.create_crm_lead_for_transfer_pipeline_rr(uuid) from public,anon,authenticated,service_role;

create function public.create_crm_lead_for_transfer(_conversation_id uuid)
returns public.crm_leads
language plpgsql security definer set search_path = '' as $$
declare v_existing boolean; v_lead public.crm_leads; v_previous uuid;
  v_seller uuid; v_queue uuid; v_unit uuid;
begin
  v_existing := exists(select 1 from public.crm_leads l where l.conversation_id=_conversation_id);
  v_lead := public.create_crm_lead_for_transfer_pipeline_rr(_conversation_id);
  -- Only a lead this handoff created; an existing lead keeps its owner and queue.
  if v_existing or v_lead.id is null or v_lead.lead_queue_id is not null
    or v_lead.claimed_from_queue_id is not null then
    return v_lead;
  end if;
  select pick.seller_user_id,pick.queue_id,pick.business_unit_id into v_seller,v_queue,v_unit
    from private.eva_revenda_pick_handoff_seller(v_lead.empresa_id) pick;
  if v_seller is null then return v_lead; end if;
  v_previous := v_lead.assigned_seller_id;
  perform private.eva_revenda_ensure_pipeline_seller(v_lead.pipeline_id,v_seller);
  update public.crm_leads set assigned_seller_id=v_seller,claimed_from_queue_id=v_queue,
    lead_queue_id=null,claimed_at=now(),updated_at=now()
  where id=v_lead.id
  returning * into v_lead;
  insert into public.crm_lead_audit_events(empresa_id,lead_id,actor_user_id,source,action,metadata)
  values(v_lead.empresa_id,v_lead.id,null,'eva_revenda','ai_handoff_assigned',
    jsonb_build_object('businessUnitId',v_unit,'sellerUserId',v_seller,'pipelineSellerUserId',v_previous));
  return v_lead;
end; $$;

-- Seller commission owed by the reseller (Yatta does not pay sellers): one
-- monthly value of the plan sold, counted only on a paid first charge, paid in
-- 3 monthly installments from the month of that payment (annual upfront: one
-- installment of gross/12). Installments due in or after the cancellation month
-- are cancelled. MEI earns on every paid sale; CLT only on the month production
-- above their goal (the excess of each sale); no type or no CLT goal earns 0.
create function private.eva_revenda_seller_commission(
  p_empresa_id uuid,p_unit private.eva_business_units,p_seller uuid,p_month date
) returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_rows jsonb;
begin
  with members as (
    select m.seller_user_id,m.active,m.contract_type,coalesce(pr.name,m.seller_user_id::text) as name,
      (select g.target_cents from private.eva_revenda_seller_goals g
        where g.business_unit_id=p_unit.id and g.seller_user_id=m.seller_user_id and g.period_month=p_month) as goal_cents
      from public.commercial_team_members m
      left join public.profiles pr on pr.id=m.seller_user_id
     where m.team_id=p_unit.source_commercial_team_id and (p_seller is null or m.seller_user_id=p_seller)
  ), sales as (
    select c.id as contract_id,c.contract_number,c.seller_user_id,fr.paid_at as first_paid_at,
      date_trunc('month',fr.paid_at at time zone 'America/Sao_Paulo')::date as sale_month,
      case when c.billing_interval='annual' then round(c.gross_amount_cents/12.0)::bigint
        else c.gross_amount_cents end as monthly_value,
      case when c.billing_interval='annual' then 1 else 3 end as installment_count,
      case when c.cancelled_at is not null
        then date_trunc('month',c.cancelled_at at time zone 'America/Sao_Paulo')::date end as cancel_month
    from public.eva_finance_contracts c
    join members mb on mb.seller_user_id=c.seller_user_id
    cross join lateral (
      -- The original first charge, reversed or not, so a refund never shifts the sale month.
      select coalesce(p.paid_at,r.available_at) as paid_at,r.status,r.reversed_at,
        p.status as payment_status,p.amount_cents
      from public.eva_finance_receivables r join public.eva_finance_payments p on p.id=r.payment_id
      where r.empresa_id=p_empresa_id and r.source_contract_id=c.id
      order by coalesce(p.paid_at,r.available_at,r.created_at),r.id limit 1
    ) fr
    where c.empresa_id=p_empresa_id and c.business_unit_id=p_unit.id
      and ((c.billing_interval='monthly' and c.payment_terms='recurring')
        or (c.billing_interval='annual' and c.payment_terms='upfront'))
      and fr.status='available' and fr.reversed_at is null and fr.payment_status='confirmed'
      and fr.amount_cents>=c.gross_amount_cents
  ), ranked as (
    select s.*,mb.contract_type,
      (select g.target_cents from private.eva_revenda_seller_goals g
        where g.business_unit_id=p_unit.id and g.seller_user_id=s.seller_user_id and g.period_month=s.sale_month) as sale_goal_cents,
      coalesce(sum(s.monthly_value) over (partition by s.seller_user_id,s.sale_month
        order by s.first_paid_at,s.contract_id rows between unbounded preceding and 1 preceding),0)::bigint as production_before
    from sales s join members mb on mb.seller_user_id=s.seller_user_id
  ), based as (
    select r.*,
      case when r.contract_type='MEI' then r.monthly_value
        when r.contract_type='CLT' and r.sale_goal_cents is not null
          then greatest(0,least(r.monthly_value,r.production_before+r.monthly_value-r.sale_goal_cents))
        else 0 end::bigint as commission_cents
    from ranked r
  ), installments as (
    select b.*,k as installment_number,(b.sale_month+make_interval(months=>k-1))::date as due_month,
      (case when k<b.installment_count then b.commission_cents/b.installment_count
        else b.commission_cents-(b.commission_cents/b.installment_count)*(b.installment_count-1) end)::bigint as amount_cents
    from based b cross join lateral generate_series(1,b.installment_count) k
    where b.commission_cents>0
  ), statused as (
    select i.*,
      case when i.cancel_month is not null and i.due_month>=i.cancel_month then 'cancelled'
        when i.due_month=p_month then 'due'
        when i.due_month>p_month then 'scheduled'
        else 'past' end as status
    from installments i
  )
  select coalesce(jsonb_agg(jsonb_build_object(
    'userId',mb.seller_user_id,'name',mb.name,'active',mb.active,'contractType',mb.contract_type,
    'goalCents',mb.goal_cents,
    'productionCents',(select coalesce(sum(s.monthly_value),0)::bigint from sales s
      where s.seller_user_id=mb.seller_user_id and s.sale_month=p_month),
    'goalProgressPercent',case when mb.contract_type='CLT' and coalesce(mb.goal_cents,0)>0 then
      round((select coalesce(sum(s.monthly_value),0) from sales s
        where s.seller_user_id=mb.seller_user_id and s.sale_month=p_month)*100.0/mb.goal_cents) end,
    'paidSalesInMonth',(select count(*) from sales s
      where s.seller_user_id=mb.seller_user_id and s.sale_month=p_month),
    'commissionDueCents',(select coalesce(sum(st.amount_cents),0)::bigint from statused st
      where st.seller_user_id=mb.seller_user_id and st.status='due'),
    'cancelledCents',(select coalesce(sum(st.amount_cents),0)::bigint from statused st
      where st.seller_user_id=mb.seller_user_id and st.status='cancelled' and st.due_month=p_month),
    'upcomingCents',(select coalesce(sum(st.amount_cents),0)::bigint from statused st
      where st.seller_user_id=mb.seller_user_id and st.status='scheduled'),
    'status',case when mb.contract_type is null then 'contract_type_missing'
      when mb.contract_type='CLT' and mb.goal_cents is null then 'goal_missing' else 'ok' end,
    'installments',(select coalesce(jsonb_agg(jsonb_build_object(
        'contractId',st.contract_id,'contractNumber',st.contract_number,'saleMonth',st.sale_month,
        'installmentNumber',st.installment_number,'installmentCount',st.installment_count,
        'amountCents',st.amount_cents,'dueMonth',st.due_month,'status',st.status)
        order by st.due_month,st.contract_id,st.installment_number),'[]'::jsonb)
      from statused st where st.seller_user_id=mb.seller_user_id
        and (st.due_month=p_month or st.status='scheduled'))
  ) order by mb.active desc,mb.name,mb.seller_user_id),'[]'::jsonb) into v_rows
  from members mb;
  return v_rows;
end; $$;

-- Leader, owner or global reader: what the reseller owes each seller this month.
create function public.eva_revenda_seller_commission_statement(
  p_empresa_id uuid,p_business_unit_id uuid default null,p_period_month date default null
) returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_unit private.eva_business_units := private.eva_revenda_resolve_unit(p_empresa_id,p_business_unit_id);
  v_month date; v_sellers jsonb;
begin
  v_month := coalesce(p_period_month,date_trunc('month',now() at time zone 'America/Sao_Paulo')::date);
  if date_trunc('month',v_month)::date<>v_month then
    raise exception 'revenda_period_invalid' using errcode='22023';
  end if;
  v_sellers := private.eva_revenda_seller_commission(p_empresa_id,v_unit,null,v_month);
  return jsonb_build_object('businessUnitId',v_unit.id,'periodMonth',v_month,'payer','franchise',
    'sellers',v_sellers,
    'totals',jsonb_build_object(
      'commissionDueCents',(select coalesce(sum((s->>'commissionDueCents')::bigint),0) from jsonb_array_elements(v_sellers) s),
      'cancelledCents',(select coalesce(sum((s->>'cancelledCents')::bigint),0) from jsonb_array_elements(v_sellers) s),
      'upcomingCents',(select coalesce(sum((s->>'upcomingCents')::bigint),0) from jsonb_array_elements(v_sellers) s)),
    'mode','preview','externalEffects',false);
end; $$;

-- A seller's own commission (for "Minhas vendas"); always auth.uid() itself.
create function public.eva_seller_commission_preview(p_empresa_id uuid,p_period_month date default null)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_actor uuid := auth.uid(); v_month date; v_unit private.eva_business_units;
  v_count integer; v_row jsonb;
begin
  if v_actor is null or not coalesce(private.eva_is_member(p_empresa_id,v_actor),false) then
    raise exception 'seller_session_required' using errcode='42501';
  end if;
  v_month := coalesce(p_period_month,date_trunc('month',now() at time zone 'America/Sao_Paulo')::date);
  if date_trunc('month',v_month)::date<>v_month then
    raise exception 'revenda_period_invalid' using errcode='22023';
  end if;
  -- The reseller where the seller is active; else the single one they ever belonged to.
  select count(*) into v_count from private.eva_business_units u
    join public.commercial_team_members m on m.team_id=u.source_commercial_team_id and m.seller_user_id=v_actor and m.active
   where u.empresa_id=p_empresa_id and u.active and u.commercial_model='mobimedical_revenda_20261004';
  if v_count=1 then
    select u.* into v_unit from private.eva_business_units u
      join public.commercial_team_members m on m.team_id=u.source_commercial_team_id and m.seller_user_id=v_actor and m.active
     where u.empresa_id=p_empresa_id and u.active and u.commercial_model='mobimedical_revenda_20261004';
  elsif v_count=0 and (select count(*) from private.eva_business_units u
      join public.commercial_team_members m on m.team_id=u.source_commercial_team_id and m.seller_user_id=v_actor
     where u.empresa_id=p_empresa_id and u.commercial_model='mobimedical_revenda_20261004')=1 then
    select u.* into v_unit from private.eva_business_units u
      join public.commercial_team_members m on m.team_id=u.source_commercial_team_id and m.seller_user_id=v_actor
     where u.empresa_id=p_empresa_id and u.commercial_model='mobimedical_revenda_20261004';
  end if;
  if v_unit.id is null then
    return jsonb_build_object('sellerUserId',v_actor,'periodMonth',v_month,'businessUnitId',null,
      'revendaName',null,'contractType',null,'goalCents',null,'productionCents',0,'goalProgressPercent',null,
      'paidSalesInMonth',0,'commissionDueCents',0,'cancelledCents',0,'upcomingCents',0,
      'installments','[]'::jsonb,'status','not_franchise_seller','mode','preview','externalEffects',false);
  end if;
  v_row := private.eva_revenda_seller_commission(p_empresa_id,v_unit,v_actor,v_month)->0;
  return (v_row - 'userId' - 'name' - 'active')||jsonb_build_object('sellerUserId',v_actor,
    'periodMonth',v_month,'businessUnitId',v_unit.id,'revendaName',v_unit.name,
    'mode','preview','externalEffects',false);
end; $$;

revoke all on function private.eva_revenda_assert_unit_manager(uuid,uuid) from public,anon,authenticated,service_role;
revoke all on function private.eva_revenda_ensure_intake_queue(uuid) from public,anon,authenticated,service_role;
revoke all on function private.eva_revenda_unit_queue_trigger() from public,anon,authenticated,service_role;
revoke all on function private.eva_revenda_stamp_self_created_lead() from public,anon,authenticated,service_role;
revoke all on function private.eva_revenda_seller_eligible(uuid,private.eva_business_units,uuid) from public,anon,authenticated,service_role;
revoke all on function private.eva_revenda_contract_covered_lives(uuid) from public,anon,authenticated,service_role;
revoke all on function private.eva_franchise_company_covered_lives(uuid) from public,anon,authenticated,service_role;
revoke all on function private.eva_franchise_accrue_share_for_payment(uuid) from public,anon,authenticated;
revoke all on function private.eva_revenda_pick_handoff_seller(uuid) from public,anon,authenticated,service_role;
revoke all on function private.eva_revenda_ensure_pipeline_seller(uuid,uuid) from public,anon,authenticated,service_role;
revoke all on function private.eva_revenda_seller_commission(uuid,private.eva_business_units,uuid,date) from public,anon,authenticated,service_role;
-- Same grant as the original handoff RPC (20260702030105): the AI workers only.
revoke all on function public.create_crm_lead_for_transfer(uuid) from public,anon,authenticated;
grant execute on function public.create_crm_lead_for_transfer(uuid) to service_role;
revoke all on function public.eva_revenda_team_candidates(uuid,uuid) from public,anon,service_role;
revoke all on function public.eva_revenda_team_member_set(uuid,uuid,uuid,boolean,text,text,text) from public,anon,service_role;
revoke all on function public.eva_revenda_seller_goal_set(uuid,uuid,uuid,date,bigint,text,text) from public,anon,service_role;
revoke all on function public.eva_revenda_reassign_lead(uuid,uuid,uuid,uuid,text,text) from public,anon,service_role;
revoke all on function public.eva_revenda_team_performance(uuid,uuid,date) from public,anon,service_role;
revoke all on function public.eva_revenda_share_statement(uuid,uuid,date) from public,anon,service_role;
revoke all on function public.eva_revenda_seller_commission_statement(uuid,uuid,date) from public,anon,service_role;
revoke all on function public.eva_seller_commission_preview(uuid,date) from public,anon,service_role;
grant execute on function public.eva_revenda_team_candidates(uuid,uuid) to authenticated;
grant execute on function public.eva_revenda_team_member_set(uuid,uuid,uuid,boolean,text,text,text) to authenticated;
grant execute on function public.eva_revenda_seller_goal_set(uuid,uuid,uuid,date,bigint,text,text) to authenticated;
grant execute on function public.eva_revenda_reassign_lead(uuid,uuid,uuid,uuid,text,text) to authenticated;
grant execute on function public.eva_revenda_team_performance(uuid,uuid,date) to authenticated;
grant execute on function public.eva_revenda_share_statement(uuid,uuid,date) to authenticated;
grant execute on function public.eva_revenda_seller_commission_statement(uuid,uuid,date) to authenticated;
grant execute on function public.eva_seller_commission_preview(uuid,date) to authenticated;

commit;
