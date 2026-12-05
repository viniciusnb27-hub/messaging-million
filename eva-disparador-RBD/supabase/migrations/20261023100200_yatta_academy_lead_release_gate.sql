begin;

-- Yatta Academy: lead release gate on public.crm_leads. Per company policy
-- (academy.eva_lead_release_policies: off | shadow | enforce) a seller only
-- receives leads while released by the Academy (enrolled, level/score, compliance,
-- approval, daily limit). Default for every company is off (no policy row).
--
-- Reconstructed from the production catalog (cuzhggjtfamlhdvbzafj) on 2026-10-23
-- because the cutover SQL was applied from another machine and never committed
-- (supabase_migrations.schema_migrations has this version with empty statements).
-- Production already has this version recorded, so this file is never re-applied
-- in production. Function bodies are pg_get_functiondef output, verbatim.
--
-- Scope: academy.lead_release_block_reason, academy.lead_release_allowed,
-- academy.my_lead_release_status, academy.crm_leads_release_gate,
-- academy.crm_leads_release_ledger, triggers yy_eva_academy_lead_release_gate and
-- yy_eva_academy_lead_release_ledger on public.crm_leads, and the EVA RPC
-- public.eva_academy_lead_release_status.

CREATE OR REPLACE FUNCTION academy.lead_release_block_reason(p_empresa_id uuid, p_seller_user_id uuid)
 RETURNS text
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_policy academy.eva_lead_release_policies%rowtype;
  v_score numeric;
  v_level integer;
  v_compliance text;
  v_blocked_until timestamptz;
  v_approved boolean;
  v_limit integer;
  v_status text;
  v_day_start timestamptz;
  v_today integer;
begin
  if p_empresa_id is null or p_seller_user_id is null then
    return null;
  end if;
  select * into v_policy from academy.eva_lead_release_policies where empresa_id = p_empresa_id;
  if not found or v_policy.mode = 'off' then
    return null;
  end if;
  if exists (
    select 1 from academy.eva_lead_release_exemptions e
    where e.empresa_id = p_empresa_id and e.seller_user_id = p_seller_user_id
      and (e.valid_until is null or e.valid_until > pg_catalog.now())
  ) then
    return null;
  end if;

  select s.score_total, s.current_level, s.compliance_status, s.blocked_until, s.approved, s.daily_lead_limit, p.central_status
    into v_score, v_level, v_compliance, v_blocked_until, v_approved, v_limit, v_status
  from academy.profiles p
  join academy.sellers s on s.profile_id = p.id
  where p.user_id = p_seller_user_id;
  if not found then
    return case when v_policy.require_enrollment then 'academy_not_enrolled' end;
  end if;

  if v_status is distinct from 'active' then return 'academy_profile_suspended'; end if;
  if v_blocked_until is not null and v_blocked_until > pg_catalog.now() then return 'academy_blocked'; end if;
  if v_compliance = 'failed' then return 'academy_compliance_failed'; end if;
  if v_level < v_policy.min_level then return 'academy_level_below_min'; end if;
  if v_policy.min_score is not null and v_score < v_policy.min_score then return 'academy_score_below_min'; end if;
  if v_policy.require_approved and not v_approved then return 'academy_not_approved'; end if;

  v_day_start := (pg_catalog.date_trunc('day', pg_catalog.now() at time zone v_policy.timezone)) at time zone v_policy.timezone;
  select count(*) into v_today
  from academy.eva_lead_assignments a
  where a.empresa_id = p_empresa_id and a.seller_user_id = p_seller_user_id and a.assigned_at >= v_day_start;
  if coalesce(v_limit, 0) <= 0 or v_today >= v_limit then
    return 'academy_daily_limit_reached';
  end if;
  return null;
end;
$function$;

CREATE OR REPLACE FUNCTION academy.lead_release_allowed(p_empresa_id uuid, p_seller_user_id uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  select p_seller_user_id is null
    or coalesce((select pol.mode from academy.eva_lead_release_policies pol where pol.empresa_id = p_empresa_id), 'off') <> 'enforce'
    or academy.lead_release_block_reason(p_empresa_id, p_seller_user_id) is null;
$function$;

CREATE OR REPLACE FUNCTION academy.my_lead_release_status(p_user_id uuid)
 RETURNS TABLE(empresa_id uuid, mode text, allowed boolean, block_reason text, assigned_today integer, daily_lead_limit integer)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  select pol.empresa_id,
    pol.mode,
    academy.lead_release_block_reason(pol.empresa_id, p_user_id) is null,
    academy.lead_release_block_reason(pol.empresa_id, p_user_id),
    (select count(*)::integer from academy.eva_lead_assignments a
      where a.empresa_id = pol.empresa_id and a.seller_user_id = p_user_id
        and a.assigned_at >= (pg_catalog.date_trunc('day', pg_catalog.now() at time zone pol.timezone)) at time zone pol.timezone),
    (select s.daily_lead_limit from academy.profiles p join academy.sellers s on s.profile_id = p.id where p.user_id = p_user_id)
  from academy.eva_lead_release_policies pol
  where pol.mode <> 'off';
$function$;

CREATE OR REPLACE FUNCTION academy.crm_leads_release_gate()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_policy academy.eva_lead_release_policies%rowtype;
  v_actor uuid := auth.uid();
  v_reason text;
  v_queue uuid;
begin
  if new.assigned_seller_id is null then
    return new;
  end if;
  if tg_op = 'UPDATE' and new.assigned_seller_id is not distinct from old.assigned_seller_id then
    return new;
  end if;
  select * into v_policy from academy.eva_lead_release_policies where empresa_id = new.empresa_id;
  if not found or v_policy.mode = 'off' then
    return new;
  end if;
  if tg_op = 'INSERT' and v_actor is not null and new.assigned_seller_id = v_actor and not v_policy.gate_self_created then
    return new;
  end if;

  -- Serializa a contagem diaria por vendedor.
  perform pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended('academy-lead-release:' || new.empresa_id::text || ':' || new.assigned_seller_id::text, 0)
  );
  v_reason := academy.lead_release_block_reason(new.empresa_id, new.assigned_seller_id);
  if v_reason is null then
    return new;
  end if;

  if v_policy.mode = 'shadow' then
    insert into academy.eva_lead_release_decisions(empresa_id, lead_id, seller_user_id, mode, reason, action, actor_user_id)
    values (new.empresa_id, new.id, new.assigned_seller_id, 'shadow', v_reason, 'would_block', v_actor);
    return new;
  end if;

  -- enforce, troca explicita feita por humano (retirar da fila, reatribuir, editar):
  -- recusa com motivo legivel pela UI.
  if v_actor is not null and tg_op = 'UPDATE' then
    raise exception 'academy_lead_release_blocked:%', v_reason
      using errcode = '42501',
            hint = 'Vendedor ainda nao liberado pela Yatta Academy para receber leads.';
  end if;

  -- enforce, caminho de servico (handoff IA, workers) ou INSERT (o vendedor pode ter sido
  -- escolhido por um trigger do EVA, nao pelo humano): nunca perde o lead e nunca gera erro.
  if tg_op = 'UPDATE' and old.assigned_seller_id is not null then
    insert into academy.eva_lead_release_decisions(empresa_id, lead_id, seller_user_id, mode, reason, action, actor_user_id)
    values (new.empresa_id, new.id, new.assigned_seller_id, 'enforce', v_reason, 'kept_previous_owner', v_actor);
    new.assigned_seller_id := old.assigned_seller_id;
    return new;
  end if;

  select q.id into v_queue
  from public.crm_lead_intake_queues q
  where q.empresa_id = new.empresa_id and q.is_default_inbound and q.active
  order by q.created_at, q.id
  limit 1;

  insert into academy.eva_lead_release_decisions(empresa_id, lead_id, seller_user_id, mode, reason, action, actor_user_id)
  values (new.empresa_id, new.id, new.assigned_seller_id, 'enforce', v_reason, 'rerouted_to_queue', v_actor);

  new.assigned_seller_id := null;
  new.lead_queue_id := coalesce(new.lead_queue_id, v_queue);
  new.routing_status := case when new.lead_queue_id is not null then 'queued' else 'unrouted' end;
  new.routing_due_at := case
    when new.lead_queue_id is not null then coalesce(new.routing_due_at, pg_catalog.now() + interval '10 minutes')
  end;
  return new;
end;
$function$;

CREATE OR REPLACE FUNCTION academy.crm_leads_release_ledger()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
  if new.assigned_seller_id is null then
    return null;
  end if;
  if tg_op = 'UPDATE' and new.assigned_seller_id is not distinct from old.assigned_seller_id then
    return null;
  end if;
  if not exists (
    select 1 from academy.eva_lead_release_policies pol
    where pol.empresa_id = new.empresa_id and pol.mode <> 'off'
  ) then
    return null;
  end if;
  insert into academy.eva_lead_assignments(empresa_id, lead_id, seller_user_id, previous_seller_user_id, actor_user_id)
  values (
    new.empresa_id, new.id, new.assigned_seller_id,
    case when tg_op = 'UPDATE' then old.assigned_seller_id end,
    auth.uid()
  );
  return null;
end;
$function$;

-- "yy_" keeps both triggers after the EVA routing triggers (alphabetical order),
-- so the gate sees the seller those triggers picked.
drop trigger if exists yy_eva_academy_lead_release_gate on public.crm_leads;
create trigger yy_eva_academy_lead_release_gate before insert or update on public.crm_leads for each row execute function academy.crm_leads_release_gate();
drop trigger if exists yy_eva_academy_lead_release_ledger on public.crm_leads;
create trigger yy_eva_academy_lead_release_ledger after insert or update on public.crm_leads for each row execute function academy.crm_leads_release_ledger();

CREATE OR REPLACE FUNCTION public.eva_academy_lead_release_status(p_empresa_id uuid)
 RETURNS TABLE(seller_user_id uuid, seller_name text, enrolled boolean, score_total integer, current_level integer, compliance_status text, approved boolean, daily_lead_limit integer, assigned_today integer, block_reason text, mode text)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_actor uuid := auth.uid();
  v_manager boolean;
begin
  if v_actor is null or not private.eva_is_member(p_empresa_id, v_actor) then
    raise exception 'Company membership required' using errcode = '42501';
  end if;
  v_manager := exists (
      select 1 from public.crm_empresa_members em
      where em.empresa_id = p_empresa_id and em.user_id = v_actor and em.active and em.role = 'admin'
    )
    or exists (
      select 1 from public.user_roles r
      where r.user_id = v_actor and r.role::text in ('admin', 'supervisor', 'sales_manager', 'c_level')
    );

  return query
  select em.user_id,
    coalesce(ap.name, pp.name),
    ap.id is not null,
    round(s.score_total)::integer,
    s.current_level,
    s.compliance_status,
    s.approved,
    s.daily_lead_limit,
    (select count(*)::integer from academy.eva_lead_assignments a
      where a.empresa_id = p_empresa_id and a.seller_user_id = em.user_id
        and a.assigned_at >= (pg_catalog.date_trunc('day', pg_catalog.now() at time zone coalesce(pol.timezone, 'America/Sao_Paulo'))) at time zone coalesce(pol.timezone, 'America/Sao_Paulo')),
    academy.lead_release_block_reason(p_empresa_id, em.user_id),
    coalesce(pol.mode, 'off')
  from public.crm_empresa_members em
  left join public.profiles pp on pp.id = em.user_id
  left join academy.profiles ap on ap.user_id = em.user_id
  left join academy.sellers s on s.profile_id = ap.id
  left join academy.eva_lead_release_policies pol on pol.empresa_id = p_empresa_id
  where em.empresa_id = p_empresa_id
    and em.active
    and em.role in ('seller', 'admin')
    and (v_manager or em.user_id = v_actor)
  order by 2;
end;
$function$;

-- Grants exactly as in production.
revoke all on function academy.lead_release_block_reason(uuid, uuid) from public, anon, authenticated;
revoke all on function academy.lead_release_allowed(uuid, uuid) from public, anon, authenticated;
revoke all on function academy.my_lead_release_status(uuid) from public, anon, authenticated;
revoke all on function academy.crm_leads_release_gate() from public, anon, authenticated, service_role, academy_app;
revoke all on function academy.crm_leads_release_ledger() from public, anon, authenticated, service_role, academy_app;
revoke all on function public.eva_academy_lead_release_status(uuid) from public, anon;
grant execute on function academy.lead_release_block_reason(uuid, uuid) to academy_app, service_role;
grant execute on function academy.lead_release_allowed(uuid, uuid) to academy_app, service_role;
grant execute on function academy.my_lead_release_status(uuid) to academy_app, service_role;
grant execute on function public.eva_academy_lead_release_status(uuid) to authenticated, service_role;

commit;
