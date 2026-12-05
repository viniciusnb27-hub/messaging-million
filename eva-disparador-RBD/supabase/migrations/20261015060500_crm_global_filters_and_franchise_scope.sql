-- CRM filters use the canonical lead, product, franchise and finance authorities.
-- Keep routing metadata nullable for legacy leads until routing is explicitly decided.
begin;

alter table public.crm_leads
  add column if not exists routing_status text,
  add column if not exists routing_source text,
  add column if not exists routing_due_at timestamptz;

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
   and private.eva_business_unit_can_access_scoped(u.empresa_id,auth.uid(),u.id,'franchise.read.all','franchise.own.read')
 )
$$;
revoke all on function private.crm_franchise_queue_lead_visible(uuid,uuid,uuid) from public,anon;
grant execute on function private.crm_franchise_queue_lead_visible(uuid,uuid,uuid) to authenticated,service_role;

create or replace function private.crm_franchise_lead_visible(p_empresa_id uuid,p_lead_id uuid,p_assigned_seller_id uuid,p_business_unit_id uuid default null)
returns boolean language plpgsql stable security definer set search_path=''
as $$
declare v_user uuid:=auth.uid(); v_own boolean; v_all boolean;
begin
 if coalesce(auth.jwt()->>'role','')='service_role' then return true; end if;
 if v_user is null or not private.crm_has_empresa_access(p_empresa_id) then return false; end if;
 v_own:=private.eva_has_capability(p_empresa_id,v_user,'franchise.own.read');
 v_all:=private.eva_has_capability(p_empresa_id,v_user,'franchise.read.all');
 if p_business_unit_id is not null then
  if not private.eva_business_unit_can_access_scoped(p_empresa_id,v_user,p_business_unit_id,'franchise.read.all','franchise.own.read')
   and not private.crm_is_empresa_admin(p_empresa_id) and not private.eva_finance_is_c_level(p_empresa_id) then return false; end if;
  return (
   exists(select 1 from private.eva_lead_commercial_assignments a
    join private.eva_business_units unit on unit.id=a.franchise_business_unit_id
     and unit.empresa_id=a.empresa_id and unit.active
     and unit.unit_type in ('franchise_external','franchise_like')
    where a.empresa_id=p_empresa_id and a.lead_id=p_lead_id and a.active
     and a.franchise_business_unit_id=p_business_unit_id and a.seller_user_id=p_assigned_seller_id)
   or private.crm_franchise_queue_lead_visible(p_empresa_id,p_lead_id,p_business_unit_id)
   or (
    (private.crm_is_empresa_admin(p_empresa_id) or private.eva_finance_is_c_level(p_empresa_id)
     or v_all or private.eva_has_capability(p_empresa_id,v_user,'finance.management.read'))
    and exists(select 1 from public.crm_leads l
     join public.crm_lead_intake_queues q on q.id=coalesce(l.lead_queue_id,l.claimed_from_queue_id) and q.empresa_id=l.empresa_id and q.active
     join private.eva_business_units u on u.id=p_business_unit_id and u.empresa_id=q.empresa_id
      and u.source_commercial_team_id=q.commercial_team_id and u.active
      and u.unit_type in ('franchise_external','franchise_like')
     where l.id=p_lead_id and l.empresa_id=p_empresa_id
      and ((l.lead_queue_id=q.id and l.assigned_seller_id is null) or l.claimed_from_queue_id=q.id)
      and (select count(*) from private.eva_business_units mapped where mapped.empresa_id=q.empresa_id
       and mapped.source_commercial_team_id=q.commercial_team_id)=1)
   )
  );
 end if;
 if v_own and not v_all and not private.crm_is_empresa_admin(p_empresa_id) and not private.eva_finance_is_c_level(p_empresa_id) then
  -- Own-only actors need a canonical active franchise unit for every lead.
  -- The assignment table has a unique lead_id, so this is a single unit binding.
  return exists(select 1 from private.eva_lead_commercial_assignments a
   join private.eva_business_units unit on unit.id=a.franchise_business_unit_id
    and unit.empresa_id=a.empresa_id and unit.active
    and unit.unit_type in ('franchise_external','franchise_like')
   where a.empresa_id=p_empresa_id and a.lead_id=p_lead_id and a.active
    and a.seller_user_id=p_assigned_seller_id
    and private.eva_business_unit_can_access_scoped(p_empresa_id,v_user,a.franchise_business_unit_id,'franchise.read.all','franchise.own.read'))
   or private.crm_franchise_queue_lead_visible(p_empresa_id,p_lead_id,null);
 end if;
 if v_all or private.crm_is_empresa_admin(p_empresa_id) or private.eva_finance_is_c_level(p_empresa_id)
   or private.eva_has_capability(p_empresa_id,v_user,'finance.management.read') then
  return true;
 end if;
 -- A company member without global franchise access may see a franchise queue
 -- lead only through active membership in its uniquely mapped, accessible unit.
 -- Classify a queue as franchise-scoped only from canonical franchise evidence:
 -- the commercial team's franchise owner or a franchise unit mapping (including
 -- inactive mappings). Unclassified/internal queues retain their normal company
 -- access. The visibility helper then validates active, unique scope.
 if exists(select 1 from public.crm_leads l
   join public.crm_lead_intake_queues q on q.id=coalesce(l.lead_queue_id,l.claimed_from_queue_id)
    and q.empresa_id=l.empresa_id
   left join public.commercial_teams team on team.id=q.commercial_team_id and team.empresa_id=q.empresa_id
   where l.empresa_id=p_empresa_id and l.id=p_lead_id
    and ((l.lead_queue_id=q.id and l.assigned_seller_id is null)
      or (l.claimed_from_queue_id=q.id and l.assigned_seller_id is not null))
    and (team.franchise_user_id is not null
      or exists(select 1 from private.eva_business_units mapped
       where mapped.empresa_id=q.empresa_id
        and mapped.source_commercial_team_id=q.commercial_team_id
        and mapped.unit_type in ('franchise_external','franchise_like')))) then
  return private.crm_franchise_queue_lead_visible(p_empresa_id,p_lead_id,null);
 end if;
 return true;
end
$$;
revoke all on function private.crm_franchise_lead_visible(uuid,uuid,uuid,uuid) from public,anon;
grant execute on function private.crm_franchise_lead_visible(uuid,uuid,uuid,uuid) to authenticated,service_role;

create or replace function public.crm_actor_has_franchise_read_scope(
  p_empresa_id uuid,
  p_scope text
) returns boolean
language sql
stable
security definer
set search_path=''
as $$
  select auth.uid() is not null
    and p_scope in ('own','any')
    and private.crm_has_empresa_access(p_empresa_id)
    and (
      private.eva_has_capability(p_empresa_id,auth.uid(),'franchise.own.read')
      or (p_scope='any' and private.eva_has_capability(p_empresa_id,auth.uid(),'franchise.read.all'))
    )
$$;
revoke all on function public.crm_actor_has_franchise_read_scope(uuid,text) from public,anon,authenticated,service_role;
grant execute on function public.crm_actor_has_franchise_read_scope(uuid,text) to authenticated,service_role;


-- Public definer bridge for the narrow company-admin/C-Level CRM catalogue scope.
-- Authenticated policies must not resolve the inaccessible private schema directly.
create or replace function public.crm_actor_has_company_crm_read(p_empresa_id uuid)
returns boolean language sql stable security definer set search_path=''
as $$
 select auth.uid() is not null
  and private.crm_has_empresa_access(p_empresa_id)
  and (private.crm_is_empresa_admin(p_empresa_id) or private.eva_finance_is_c_level(p_empresa_id))
$$;
revoke all on function public.crm_actor_has_company_crm_read(uuid) from public,anon,authenticated,service_role;
grant execute on function public.crm_actor_has_company_crm_read(uuid) to authenticated,service_role;

create or replace function public.crm_search_leads(
  p_pipeline_id uuid,
  p_search text default null,
  p_stage_id uuid default null,
  p_seller_id uuid default null,
  p_lifecycle_status text default null,
  p_limit integer default 1000,
  p_offset integer default 0
)
returns setof public.crm_leads
language sql
stable
security invoker
set search_path = ''
as $$
  select lead.*
  from public.crm_leads lead
  where lead.pipeline_id = p_pipeline_id
    and (p_stage_id is null or lead.stage_id = p_stage_id)
    and (p_seller_id is null or lead.assigned_seller_id = p_seller_id)
    and (lead.lifecycle_status = p_lifecycle_status or (p_lifecycle_status is null and lead.lifecycle_status is distinct from 'archived'))
    and (
      nullif(btrim(p_search), '') is null
      or lead.contact_name ilike '%' || btrim(p_search) || '%'
      or coalesce(lead.contact_number, '') ilike '%' || btrim(p_search) || '%'
      or coalesce(lead.primary_email, '') ilike '%' || btrim(p_search) || '%'
      or exists (
        select 1 from public.crm_lead_identities identity_row
        where identity_row.lead_id = lead.id and identity_row.empresa_id = lead.empresa_id
          and (identity_row.canonical_value ilike '%' || regexp_replace(btrim(p_search), '[[:space:]]', '', 'g') || '%'
            or coalesce(identity_row.display_value, '') ilike '%' || btrim(p_search) || '%')
      )
    )
  order by lead.updated_at desc, lead.id
  limit least(greatest(coalesce(p_limit, 1000), 1), 1000)
  offset greatest(coalesce(p_offset, 0), 0)
$$;

revoke all on function public.crm_search_leads(uuid, text, uuid, uuid, text, integer, integer)
  from public, anon;
grant execute on function public.crm_search_leads(uuid, text, uuid, uuid, text, integer, integer)
  to authenticated, service_role;

create or replace function public.crm_get_lead_business_unit_options()
returns table(id uuid,empresa_id uuid,name text) language sql stable security definer set search_path=''
as $$
 select u.id,u.empresa_id,u.name from private.eva_business_units u
 where u.active and u.unit_type in ('franchise_external','franchise_like')
  and private.crm_has_empresa_access(u.empresa_id)
  and (
   private.crm_is_empresa_admin(u.empresa_id)
   or private.eva_finance_is_c_level(u.empresa_id)
   or private.eva_has_capability(u.empresa_id,auth.uid(),'finance.management.read')
   or private.eva_business_unit_can_access_scoped(
     u.empresa_id,auth.uid(),u.id,'franchise.read.all','franchise.own.read')
  )
 order by u.name,u.id
$$;
revoke all on function public.crm_get_lead_business_unit_options() from public,anon;
grant execute on function public.crm_get_lead_business_unit_options() to authenticated,service_role;

create or replace function public.crm_lead_finance_status_matches(p_empresa_id uuid,p_lead_id uuid,p_portfolio_status text,p_business_unit_id uuid default null)
returns boolean language plpgsql stable security definer set search_path=''
as $$
declare v_user uuid:=auth.uid(); v_privileged boolean;
begin
 if v_user is null or not private.crm_has_empresa_access(p_empresa_id) or p_portfolio_status not in ('paid','delinquent') then return false; end if;
 v_privileged:=private.crm_is_empresa_admin(p_empresa_id) or private.eva_finance_is_c_level(p_empresa_id)
  or private.eva_has_capability(p_empresa_id,v_user,'finance.management.read');
 if not exists(select 1 from public.crm_leads l where l.id=p_lead_id and l.empresa_id=p_empresa_id) then return false; end if;
 if p_business_unit_id is not null and not exists(select 1 from private.eva_business_units u
  where u.id=p_business_unit_id and u.empresa_id=p_empresa_id and u.active
   and (v_privileged or private.eva_business_unit_can_access_scoped(p_empresa_id,v_user,u.id,'franchise.read.all','franchise.own.read'))) then return false; end if;
 return exists(select 1 from public.eva_finance_contracts c where c.empresa_id=p_empresa_id and c.source_lead_id=p_lead_id
  and c.status in ('active','suspended','completed') and c.cancelled_at is null
  and ((v_privileged and (p_business_unit_id is null or exists(select 1 from private.eva_franchise_customer_assignments fa
       where fa.empresa_id=c.empresa_id and fa.contract_id=c.id and fa.business_unit_id=p_business_unit_id and fa.active)))
    or (not v_privileged and exists(select 1 from private.eva_franchise_customer_assignments fa
       join private.eva_business_units u on u.id=fa.business_unit_id and u.empresa_id=fa.empresa_id and u.active
       where fa.empresa_id=c.empresa_id and fa.contract_id=c.id and fa.active
        and (p_business_unit_id is null or fa.business_unit_id=p_business_unit_id)
        and private.eva_business_unit_can_access_scoped(fa.empresa_id,v_user,fa.business_unit_id,'franchise.read.all','franchise.own.read'))))
  and ((p_portfolio_status='delinquent' and c.status in ('active','suspended')
    and exists(select 1 from public.eva_finance_installments i where i.contract_id=c.id and i.empresa_id=c.empresa_id
     and (i.status='overdue' or (i.status = 'pending' and i.due_date<current_date))))
   or (p_portfolio_status='paid' and c.status in ('active','completed')
    and exists(select 1 from public.eva_finance_installments i where i.contract_id=c.id and i.empresa_id=c.empresa_id
     and (i.status='paid' or exists(select 1 from public.eva_finance_payments p where p.installment_id=i.id and p.empresa_id=i.empresa_id and p.status='confirmed')))
    and not exists(select 1 from public.eva_finance_installments i where i.contract_id=c.id and i.empresa_id=c.empresa_id
     and (i.status='overdue' or (i.status = 'pending' and i.due_date<current_date)))))
 );
end
$$;
revoke all on function public.crm_lead_finance_status_matches(uuid,uuid,text,uuid) from public,anon;
grant execute on function public.crm_lead_finance_status_matches(uuid,uuid,text,uuid) to authenticated,service_role;

create or replace function public.crm_lead_franchise_attendant_matches(
 p_empresa_id uuid,p_lead_id uuid,p_business_unit_id uuid,p_seller_user_id uuid
) returns boolean language sql stable security definer set search_path=''
as $$
 select auth.uid() is not null
  and private.crm_has_empresa_access(p_empresa_id)
  and private.crm_franchise_lead_visible(
    p_empresa_id,p_lead_id,p_seller_user_id,p_business_unit_id)
  and (
   (p_seller_user_id is not null and exists (
    select 1 from private.eva_lead_commercial_assignments a
    join private.eva_business_units u
     on u.id=a.franchise_business_unit_id and u.empresa_id=a.empresa_id and u.active
      and u.unit_type in ('franchise_external','franchise_like')
    where a.empresa_id=p_empresa_id and a.lead_id=p_lead_id
     and a.seller_user_id=p_seller_user_id and a.active
     and (p_business_unit_id is null or a.franchise_business_unit_id=p_business_unit_id)
     and (
      private.crm_is_empresa_admin(p_empresa_id)
      or private.eva_finance_is_c_level(p_empresa_id)
      or private.eva_has_capability(p_empresa_id,auth.uid(),'finance.management.read')
      or private.eva_business_unit_can_access_scoped(
        p_empresa_id,auth.uid(),u.id,'franchise.read.all','franchise.own.read')
     )
   ))
   or exists (
    select 1 from public.crm_leads l
    join public.crm_lead_intake_queues q
     on q.id=coalesce(l.lead_queue_id,l.claimed_from_queue_id)
      and q.empresa_id=l.empresa_id and q.active
    join private.eva_business_units u
     on u.empresa_id=q.empresa_id and u.source_commercial_team_id=q.commercial_team_id
      and u.active and u.unit_type in ('franchise_external','franchise_like')
    where l.empresa_id=p_empresa_id and l.id=p_lead_id
     and ((l.lead_queue_id=q.id and l.assigned_seller_id is null)
      or (l.claimed_from_queue_id=q.id and l.assigned_seller_id is not null))
     and (p_business_unit_id is null or u.id=p_business_unit_id)
     and (select count(*) from private.eva_business_units mapped
      where mapped.empresa_id=q.empresa_id
       and mapped.source_commercial_team_id=q.commercial_team_id)=1
   )
  )
$$;
revoke all on function public.crm_lead_franchise_attendant_matches(uuid,uuid,uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function public.crm_lead_franchise_attendant_matches(uuid,uuid,uuid,uuid) to authenticated,service_role;

create or replace function public.crm_lead_franchise_attendant_matches_any(
 p_empresa_id uuid,p_lead_id uuid,p_business_unit_ids uuid[],p_seller_user_id uuid
) returns boolean language sql stable security definer set search_path=''
as $$
 select auth.uid() is not null and private.crm_has_empresa_access(p_empresa_id)
  and case when coalesce(cardinality(p_business_unit_ids),0)=0
   then public.crm_lead_franchise_attendant_matches(p_empresa_id,p_lead_id,null,p_seller_user_id)
   else exists(select 1 from unnest(p_business_unit_ids) selected(id)
    where public.crm_lead_franchise_attendant_matches(p_empresa_id,p_lead_id,selected.id,p_seller_user_id)) end
$$;
revoke all on function public.crm_lead_franchise_attendant_matches_any(uuid,uuid,uuid[],uuid) from public,anon,authenticated,service_role;
grant execute on function public.crm_lead_franchise_attendant_matches_any(uuid,uuid,uuid[],uuid) to authenticated,service_role;

create or replace function public.crm_lead_finance_status_matches_any(
 p_empresa_id uuid,p_lead_id uuid,p_portfolio_status text,p_business_unit_ids uuid[]
) returns boolean language sql stable security definer set search_path=''
as $$
 select auth.uid() is not null and private.crm_has_empresa_access(p_empresa_id)
  and case when coalesce(cardinality(p_business_unit_ids),0)=0
   then public.crm_lead_finance_status_matches(p_empresa_id,p_lead_id,p_portfolio_status,null)
   else exists(select 1 from unnest(p_business_unit_ids) selected(id)
    where public.crm_lead_finance_status_matches(p_empresa_id,p_lead_id,p_portfolio_status,selected.id)) end
$$;
revoke all on function public.crm_lead_finance_status_matches_any(uuid,uuid,text,uuid[]) from public,anon,authenticated,service_role;
grant execute on function public.crm_lead_finance_status_matches_any(uuid,uuid,text,uuid[]) to authenticated,service_role;

create or replace function public.crm_search_lead_visible(
 p_empresa_id uuid,p_lead_id uuid,p_assigned_seller_id uuid
) returns boolean
language plpgsql stable security definer set search_path=''
as $$
begin
 if coalesce(auth.jwt()->>'role','') = 'service_role' then
  return private.crm_franchise_lead_visible(
   p_empresa_id,p_lead_id,p_assigned_seller_id,null);
 end if;
 if auth.uid() is null then return false; end if;
 if not private.crm_has_empresa_access(p_empresa_id) then
  return false;
 end if;
 return private.crm_franchise_lead_visible(
  p_empresa_id,p_lead_id,p_assigned_seller_id,null);
end
$$;
revoke all on function public.crm_search_lead_visible(uuid,uuid,uuid)
 from public,anon,authenticated,service_role;
grant execute on function public.crm_search_lead_visible(uuid,uuid,uuid)
 to authenticated,service_role;

-- Franchise read policy is restrictive so it ANDs with existing CRM policies.
drop policy if exists crm_franchise_lead_read_scope on public.crm_leads;
create policy crm_franchise_lead_read_scope on public.crm_leads
  as restrictive for select to authenticated
  using (public.crm_search_lead_visible(empresa_id, id, assigned_seller_id));

drop policy if exists crm_c_level_company_leads_select on public.crm_leads;
drop policy if exists crm_privileged_company_leads_select on public.crm_leads;
create policy crm_privileged_company_leads_select on public.crm_leads
  as permissive for select to authenticated
  using (public.crm_actor_has_company_crm_read(empresa_id));

drop policy if exists crm_company_capability_pipeline_select on public.pipelines;
create policy crm_company_capability_pipeline_select on public.pipelines
  for select to authenticated
  using (
    public.crm_actor_has_company_crm_read(empresa_id)
    or public.crm_actor_has_franchise_read_scope(empresa_id, 'any')
  );

drop policy if exists crm_company_capability_pipeline_stages_select on public.pipeline_stages;
create policy crm_company_capability_pipeline_stages_select on public.pipeline_stages
  for select to authenticated
  using (
    public.crm_actor_has_company_crm_read(empresa_id)
    or public.crm_actor_has_franchise_read_scope(empresa_id, 'any')
    and exists (
      select 1 from public.pipelines pipeline
      where pipeline.id = pipeline_stages.pipeline_id
        and pipeline.empresa_id = pipeline_stages.empresa_id
    )
  );

drop policy if exists crm_franchise_assigned_leads_select on public.crm_leads;
create policy crm_franchise_assigned_leads_select on public.crm_leads
  as permissive for select to authenticated
  using (
    public.crm_actor_has_franchise_read_scope(empresa_id, 'own')
    and public.crm_search_lead_visible(empresa_id, id, assigned_seller_id)
  );


create function public.crm_search_leads_filtered(
 p_pipeline_id uuid default null,p_search text default null,p_stage_id uuid default null,p_seller_id uuid default null,
 p_business_unit_ids uuid[] default null,p_lifecycle_status text default null,p_routed_product_ids uuid[] default null,
 p_origin_source text default null,p_attendant_type text default null,p_portfolio_status text default null,
 p_limit integer default 1000,p_after_created_at timestamptz default null,p_after_id uuid default null
) returns setof public.crm_leads language sql stable security invoker set search_path=''
as $$
 select l.* from public.crm_leads l
 where (p_pipeline_id is null or l.pipeline_id=p_pipeline_id)
  and (p_stage_id is null or l.stage_id=p_stage_id)
  and (p_seller_id is null or l.assigned_seller_id=p_seller_id)
  and public.crm_search_lead_visible(l.empresa_id,l.id,l.assigned_seller_id)
  and (coalesce(cardinality(p_business_unit_ids),0)=0 or public.crm_lead_franchise_attendant_matches_any(
    l.empresa_id,l.id,p_business_unit_ids,l.assigned_seller_id))
  and (coalesce(cardinality(p_routed_product_ids),0)=0 or exists(select 1 from public.eva_products product
   where product.id=any(p_routed_product_ids) and product.code in ('MOBIMEDICAL','FREEMOBI')
    and (l.routed_product_id=product.id or (l.routed_product_id is null and exists(select 1 from public.pipelines p where p.id=l.pipeline_id and p.product_key=product.code)))))
  and (nullif(btrim(p_origin_source),'') is null or exists(select 1 from public.crm_lead_origins o where o.empresa_id=l.empresa_id and o.lead_id=l.id and btrim(o.source)=btrim(p_origin_source)))
  and (p_attendant_type is null
   or (p_attendant_type='ai' and left(coalesce(l.routing_source,''),3)='ai_' and l.assigned_seller_id is null and l.lead_queue_id is null and l.claimed_from_queue_id is null)
   or (p_attendant_type='assigned' and (l.assigned_seller_id is not null or l.lead_queue_id is not null or l.claimed_from_queue_id is not null))
   or (p_attendant_type='franchise' and public.crm_lead_franchise_attendant_matches_any(l.empresa_id,l.id,p_business_unit_ids,l.assigned_seller_id)))
  and (p_portfolio_status is null or public.crm_lead_finance_status_matches_any(
    l.empresa_id,l.id,p_portfolio_status,p_business_unit_ids))
  and (p_lifecycle_status is null or l.lifecycle_status=p_lifecycle_status)
  and (nullif(btrim(p_search),'') is null or l.contact_name ilike '%'||btrim(p_search)||'%'
   or coalesce(l.contact_number,'') ilike '%'||btrim(p_search)||'%' or coalesce(l.primary_email,'') ilike '%'||btrim(p_search)||'%'
   or exists(select 1 from public.crm_lead_identities i where i.lead_id=l.id and i.empresa_id=l.empresa_id
    and (i.canonical_value ilike '%'||regexp_replace(btrim(p_search),'[[:space:]]','','g')||'%' or coalesce(i.display_value,'') ilike '%'||btrim(p_search)||'%')))
  and (p_after_created_at is null or (p_after_id is not null and (l.created_at,l.id)<(p_after_created_at,p_after_id)))
 order by l.created_at desc,l.id desc limit least(greatest(coalesce(p_limit,1000),1),1000)
$$;
revoke all on function public.crm_search_leads_filtered(uuid,text,uuid,uuid,uuid[],text,uuid[],text,text,text,integer,timestamptz,uuid) from public,anon;
grant execute on function public.crm_search_leads_filtered(uuid,text,uuid,uuid,uuid[],text,uuid[],text,text,text,integer,timestamptz,uuid) to authenticated,service_role;

commit;
