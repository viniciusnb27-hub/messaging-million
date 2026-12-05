begin;

-- Production-only history brought into the repository on 2026-10-23. Production
-- (cuzhggjtfamlhdvbzafj) has this version recorded with these statements in
-- supabase_migrations.schema_migrations. Production already has this version, so
-- this file is never re-applied there; it exists only so a replay from zero
-- (CI db-local) matches production.
-- DML removed: none.

create or replace function public.get_email_operational_report(
  p_empresa_id uuid,
  p_filters jsonb default '{}'::jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_from timestamptz := coalesce(nullif(p_filters ->> 'from', '')::timestamptz, date_trunc('month', now()));
  v_to timestamptz := coalesce(nullif(p_filters ->> 'to', '')::timestamptz, now());
  v_campaign_id uuid := nullif(p_filters ->> 'campaign_id', '')::uuid;
  v_category text := nullif(lower(trim(coalesce(p_filters ->> 'category', ''))), '');
  v_ddd text := nullif(regexp_replace(coalesce(p_filters ->> 'ddd', ''), '\D', '', 'g'), '');
  v_state text := nullif(upper(trim(coalesce(p_filters ->> 'state', ''))), '');
  v_macro_region text := nullif(lower(trim(coalesce(p_filters ->> 'macro_region', ''))), '');
  v_statuses jsonb := case when jsonb_typeof(p_filters -> 'statuses') = 'array' then p_filters -> 'statuses' else '[]'::jsonb end;
begin
  p_filters := coalesce(p_filters, '{}'::jsonb);
  if p_empresa_id is null
     or not exists (select 1 from public.crm_empresas where id = p_empresa_id and active) then
    raise exception 'active report operation required' using errcode = '42501';
  end if;
  perform private.eva_assert_empresa_capability(p_empresa_id, 'reports:view');
  if v_to < v_from then raise exception 'report end must not precede report start' using errcode = '22007'; end if;
  if v_category is not null and v_category not in ('marketing', 'transactional') then
    raise exception 'invalid email campaign category' using errcode = '22023';
  end if;

  return (
    with facts as (
      select outbox.id, outbox.campaign_id, campaign.name as campaign_name, outbox.status,
        coalesce(outbox.delivered_at, outbox.accepted_at, outbox.last_attempt_at, outbox.created_at) as event_at,
        recipient.ddd, recipient.state, recipient.macro_region
      from public.email_delivery_outbox outbox
      join public.email_campaigns campaign
        on campaign.id = outbox.campaign_id and campaign.empresa_id = p_empresa_id
      left join public.email_campaign_recipients recipient
        on recipient.id = outbox.recipient_id and recipient.campaign_id = campaign.id
      where outbox.empresa_id = p_empresa_id
        and coalesce(outbox.delivered_at, outbox.accepted_at, outbox.last_attempt_at, outbox.created_at) between v_from and v_to
        and (v_campaign_id is null or outbox.campaign_id = v_campaign_id)
        and (v_category is null or campaign.category = v_category)
        and (v_ddd is null or recipient.ddd = v_ddd)
        and (v_state is null or recipient.state = v_state)
        and (v_macro_region is null or recipient.macro_region = v_macro_region)
        and (jsonb_array_length(v_statuses) = 0 or exists (
          select 1 from jsonb_array_elements_text(v_statuses) selected(status)
          where selected.status = outbox.status
        ))
    ), summary as (
      select count(*)::integer as total_contacts,
        count(*) filter (where status in ('accepted','delivered'))::integer as prospected,
        count(*) filter (where status = 'delivered')::integer as delivered,
        count(*) filter (where status = 'bounced')::integer as bounced,
        count(*) filter (where status = 'complained')::integer as complained,
        count(*) filter (where status = 'suppressed')::integer as suppressed,
        count(*) filter (where status = 'delivery_unknown')::integer as delivery_unknown
      from facts
    ), daily as (
      select day::date as date,
        count(fact.id) filter (where fact.status in ('accepted','delivered'))::integer as prospected,
        0::integer as replies, 0::integer as clinic_accounts
      from generate_series(v_from::date, v_to::date, interval '1 day') day
      left join facts fact on fact.event_at::date = day::date
      group by day order by day
    ), campaign_rows as (
      select campaign_id, max(campaign_name) as campaign_name, count(*)::integer as total_contacts,
        count(*) filter (where status in ('accepted','delivered'))::integer as prospected,
        count(*) filter (where status = 'bounced')::integer as errors,
        count(*) filter (where status = 'delivery_unknown')::integer as delivery_unknown
      from facts group by campaign_id
    ), geography_rows as (
      select coalesce(nullif(ddd,''),'Não identificado') as ddd,
        coalesce(state,'Não identificado') as state, coalesce(macro_region,'nao-identificado') as macro_region,
        count(*)::integer as total_contacts,
        count(*) filter (where status in ('accepted','delivered'))::integer as prospected
      from facts group by ddd, state, macro_region
    )
    select jsonb_build_object(
      'summary', (select jsonb_build_object(
        'total_contacts', total_contacts, 'prospected', prospected, 'delivered', delivered,
        'bounced', bounced, 'complained', complained, 'suppressed', suppressed,
        'delivery_unknown', delivery_unknown, 'replies', 0, 'clinic_accounts', 0,
        'reply_rate', 0, 'conversion_rate', 0
      ) from summary),
      'daily', coalesce((select jsonb_agg(to_jsonb(daily) order by date) from daily), '[]'::jsonb),
      'by_agent', '[]'::jsonb,
      'by_campaign', coalesce((select jsonb_agg(jsonb_build_object(
        'campaign_id', campaign_id, 'campaign_name', campaign_name, 'total_contacts', total_contacts,
        'prospected', prospected, 'errors', errors, 'delivery_unknown', delivery_unknown,
        'replies', 0, 'clinic_accounts', 0, 'reply_rate', 0, 'conversion_rate', 0
      ) order by campaign_name) from campaign_rows), '[]'::jsonb),
      'by_geography', coalesce((select jsonb_agg(jsonb_build_object(
        'ddd', ddd, 'state', state, 'macro_region', macro_region, 'total_contacts', total_contacts,
        'prospected', prospected, 'replies', 0, 'clinic_accounts', 0,
        'reply_rate', 0, 'conversion_rate', 0
      ) order by macro_region, state, ddd) from geography_rows), '[]'::jsonb),
      'filtered_records', coalesce((select jsonb_agg(jsonb_build_object(
        'campaign_name', campaign_name, 'agent_name', 'E-mail', 'device_name', null,
        'status', status, 'event_at', event_at, 'ddd', coalesce(nullif(ddd,''),'Não identificado'),
        'state', coalesce(state,'Não identificado'), 'macro_region', coalesce(macro_region,'Não identificado')
      ) order by event_at desc) from (select * from facts order by event_at desc limit 10000) records), '[]'::jsonb),
      'records_truncated', (select count(*) > 10000 from facts),
      'filter_options', jsonb_build_object(
        'campaigns', coalesce((select jsonb_agg(jsonb_build_object('id', id, 'name', name) order by name)
          from public.email_campaigns where empresa_id = p_empresa_id), '[]'::jsonb),
        'agents', '[]'::jsonb, 'devices', '[]'::jsonb,
        'statuses', jsonb_build_array('pending','sending','accepted','delivered','bounced','complained','suppressed','failed','delivery_unknown','cancelled'),
        'ddds', coalesce((select jsonb_agg(ddd order by ddd) from (select distinct ddd from facts where ddd is not null and ddd <> '') options), '[]'::jsonb),
        'states', coalesce((select jsonb_agg(state order by state) from (select distinct state from facts where state is not null) options), '[]'::jsonb),
        'macro_regions', coalesce((select jsonb_agg(macro_region order by macro_region) from (select distinct macro_region from facts where macro_region is not null) options), '[]'::jsonb)
      )
    )
  );
end;
$$;

revoke all on function public.get_email_operational_report(jsonb)
  from public, anon, authenticated, service_role;
revoke all on function public.get_email_operational_report(uuid, jsonb) from public, anon;
grant execute on function public.get_email_operational_report(uuid, jsonb)
  to authenticated, service_role;

commit;
