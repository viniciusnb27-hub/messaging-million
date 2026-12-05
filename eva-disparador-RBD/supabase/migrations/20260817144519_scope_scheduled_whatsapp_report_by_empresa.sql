begin;

-- Keep the three-argument public contract for e-mail schedules, but make the
-- previous WhatsApp path unreachable: it had no tenant argument and therefore
-- could only be owner-scoped. The old implementation remains private to this
-- wrapper under a non-public name.
alter function public.get_scheduled_report_snapshot(uuid, text, jsonb)
  rename to get_scheduled_email_report_snapshot_legacy;

revoke all on function public.get_scheduled_email_report_snapshot_legacy(uuid, text, jsonb)
  from public, anon, authenticated, service_role;

create or replace function public.get_scheduled_report_snapshot(
  p_user_id uuid,
  p_channel text,
  p_filters jsonb default '{}'::jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
begin
  if (select auth.role()) <> 'service_role' then
    raise exception 'service role required' using errcode = '42501';
  end if;

  if p_channel <> 'email' then
    raise exception 'empresa scope is required for scheduled WhatsApp reports'
      using errcode = '42501';
  end if;

  return public.get_scheduled_email_report_snapshot_legacy(p_user_id, p_channel, p_filters);
end;
$$;

revoke all on function public.get_scheduled_report_snapshot(uuid, text, jsonb)
  from public, anon, authenticated;
grant execute on function public.get_scheduled_report_snapshot(uuid, text, jsonb) to service_role;

-- WhatsApp schedules use an explicit tenant overload. It validates the saved
-- report owner at execution time, so a later membership revocation fails
-- closed instead of producing a cross-tenant e-mail summary.
create or replace function public.get_scheduled_report_snapshot(
  p_user_id uuid,
  p_empresa_id uuid,
  p_channel text,
  p_filters jsonb default '{}'::jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_from timestamptz := coalesce(
    nullif(p_filters ->> 'from', '')::timestamptz,
    date_trunc('month', now() at time zone 'America/Sao_Paulo') at time zone 'America/Sao_Paulo'
  );
  v_to timestamptz := coalesce(nullif(p_filters ->> 'to', '')::timestamptz, now());
  v_campaign_id uuid := nullif(p_filters ->> 'campaign_id', '')::uuid;
  v_agent_id uuid := nullif(p_filters ->> 'agent_id', '')::uuid;
  v_device_id uuid := nullif(p_filters ->> 'device_id', '')::uuid;
  v_ddd text := nullif(regexp_replace(coalesce(p_filters ->> 'ddd', ''), '\D', '', 'g'), '');
  v_state text := nullif(upper(trim(coalesce(p_filters ->> 'state', ''))), '');
  v_macro_region text := nullif(lower(trim(coalesce(p_filters ->> 'macro_region', ''))), '');
  v_statuses jsonb := case when jsonb_typeof(p_filters -> 'statuses') = 'array'
    then p_filters -> 'statuses' else '[]'::jsonb end;
  v_profile_user_id uuid := private.eva_resolve_profile_user_id(p_user_id);
begin
  if (select auth.role()) <> 'service_role' then
    raise exception 'service role required' using errcode = '42501';
  end if;
  if p_channel <> 'whatsapp' then
    raise exception 'this overload is reserved for WhatsApp schedules' using errcode = '22023';
  end if;
  if p_empresa_id is null then
    raise exception 'empresa scope is required for scheduled WhatsApp reports'
      using errcode = '42501';
  end if;
  if v_to < v_from then
    raise exception 'report end must not precede report start' using errcode = '22007';
  end if;
  if v_profile_user_id is null or not exists (
    select 1
    from public.crm_empresa_members membership
    join public.crm_empresas empresa on empresa.id = membership.empresa_id
    where membership.empresa_id = p_empresa_id
      and membership.user_id = v_profile_user_id
      and membership.active
      and empresa.active
  ) then
    raise exception 'scheduled report empresa access denied' using errcode = '42501';
  end if;

  return (
    with contacts as (
      select
        contact.id,
        contact.campaign_id,
        campaign.name as campaign_name,
        contact.status::text as status,
        coalesce(contact.sent_at, contact.last_attempt_at, contact.created_at, campaign.created_at) as event_at,
        regexp_replace(coalesce(contact.phone, ''), '\D', '', 'g') as phone_digits
      from public.blast_contacts contact
      join public.blast_campaigns campaign on campaign.id = contact.campaign_id
      where campaign.user_id = p_user_id
        and campaign.empresa_id = p_empresa_id
        and coalesce(contact.sent_at, contact.last_attempt_at, contact.created_at, campaign.created_at)
          between v_from and v_to
        and (v_agent_id is null or campaign.agent_id = v_agent_id)
        and (v_device_id is null or contact.sent_device_id = v_device_id)
        and (v_campaign_id is null or contact.campaign_id = v_campaign_id)
        and (jsonb_array_length(v_statuses) = 0 or exists (
          select 1 from jsonb_array_elements_text(v_statuses) selected(status)
          where selected.status = contact.status::text
        ))
    ), normalized as (
      select contacts.*,
        case when phone_digits like '55%' and length(phone_digits) >= 12
          then substring(phone_digits from 3 for 2) else substring(phone_digits from 1 for 2) end as ddd
      from contacts
    ), geo as (
      select normalized.*,
        case ddd
          when '11' then 'SP' when '12' then 'SP' when '13' then 'SP' when '14' then 'SP'
          when '15' then 'SP' when '16' then 'SP' when '17' then 'SP' when '18' then 'SP' when '19' then 'SP'
          when '21' then 'RJ' when '22' then 'RJ' when '24' then 'RJ'
          when '27' then 'ES' when '28' then 'ES'
          when '31' then 'MG' when '32' then 'MG' when '33' then 'MG' when '34' then 'MG'
          when '35' then 'MG' when '37' then 'MG' when '38' then 'MG'
          when '41' then 'PR' when '42' then 'PR' when '43' then 'PR' when '44' then 'PR' when '45' then 'PR' when '46' then 'PR'
          when '47' then 'SC' when '48' then 'SC' when '49' then 'SC'
          when '51' then 'RS' when '53' then 'RS' when '54' then 'RS' when '55' then 'RS'
          when '61' then 'DF/GO' when '62' then 'GO' when '63' then 'TO' when '64' then 'GO'
          when '65' then 'MT' when '66' then 'MT' when '67' then 'MS'
          when '68' then 'AC' when '69' then 'RO'
          when '71' then 'BA' when '73' then 'BA' when '74' then 'BA' when '75' then 'BA' when '77' then 'BA'
          when '79' then 'SE'
          when '81' then 'PE' when '82' then 'AL' when '83' then 'PB' when '84' then 'RN'
          when '85' then 'CE' when '86' then 'PI' when '87' then 'PE' when '88' then 'CE' when '89' then 'PI'
          when '91' then 'PA' when '92' then 'AM' when '93' then 'PA' when '94' then 'PA'
          when '95' then 'RR' when '96' then 'AP' when '97' then 'AM' when '98' then 'MA' when '99' then 'MA'
          else null end as state
      from normalized
    ), facts as (
      select geo.*,
        case when state in ('AC', 'AM', 'AP', 'PA', 'RO', 'RR', 'TO') then 'norte'
          when state in ('AL', 'BA', 'CE', 'MA', 'PB', 'PE', 'PI', 'RN', 'SE') then 'nordeste'
          when state in ('DF', 'DF/GO', 'GO', 'MS', 'MT') then 'centro-oeste'
          when state in ('ES', 'MG', 'RJ', 'SP') then 'sudeste'
          when state in ('PR', 'RS', 'SC') then 'sul'
          else 'nao-identificado' end as macro_region
      from geo
      where (v_ddd is null or ddd = v_ddd)
        and (v_state is null or state = v_state)
        and (v_macro_region is null or (case
          when state in ('AC', 'AM', 'AP', 'PA', 'RO', 'RR', 'TO') then 'norte'
          when state in ('AL', 'BA', 'CE', 'MA', 'PB', 'PE', 'PI', 'RN', 'SE') then 'nordeste'
          when state in ('DF', 'DF/GO', 'GO', 'MS', 'MT') then 'centro-oeste'
          when state in ('ES', 'MG', 'RJ', 'SP') then 'sudeste'
          when state in ('PR', 'RS', 'SC') then 'sul'
          else 'nao-identificado' end) = v_macro_region)
    ), summary as (
      select count(*)::integer as total_contacts,
        count(*) filter (where status in ('sent', 'replied'))::integer as prospected,
        count(*) filter (where status = 'replied')::integer as replies
      from facts
    ), daily as (
      select day::date as date,
        count(fact.id) filter (where fact.status in ('sent', 'replied') and fact.event_at::date = day::date)::integer as prospected,
        count(fact.id) filter (where fact.status = 'replied' and fact.event_at::date = day::date)::integer as replies,
        0::integer as clinic_accounts
      from generate_series(v_from::date, v_to::date, interval '1 day') day
      left join facts fact on true
      group by day
    ), campaign_rows as (
      select campaign_id, max(campaign_name) as campaign_name, count(*)::integer as total_contacts,
        count(*) filter (where status in ('sent', 'replied'))::integer as prospected,
        count(*) filter (where status = 'error')::integer as errors,
        count(*) filter (where status = 'delivery_unknown')::integer as delivery_unknown,
        count(*) filter (where status = 'replied')::integer as replies
      from facts
      group by campaign_id
    ), geography_rows as (
      select coalesce(nullif(ddd, ''), 'Não identificado') as ddd,
        coalesce(state, 'Não identificado') as state,
        macro_region,
        count(*)::integer as total_contacts,
        count(*) filter (where status in ('sent', 'replied'))::integer as prospected,
        count(*) filter (where status = 'replied')::integer as replies
      from facts
      group by ddd, state, macro_region
    )
    select jsonb_build_object(
      'generated_at', now(), 'channel', 'whatsapp',
      'summary', (select jsonb_build_object(
        'total_contacts', total_contacts, 'prospected', prospected, 'replies', replies,
        'clinic_accounts', 0,
        'reply_rate', case when prospected > 0 then round((replies::numeric / prospected) * 100) else 0 end,
        'conversion_rate', 0
      ) from summary),
      'daily', coalesce((select jsonb_agg(to_jsonb(daily) order by date) from daily), '[]'::jsonb),
      'by_campaign', coalesce((select jsonb_agg(jsonb_build_object(
        'campaign_id', campaign_id, 'campaign_name', campaign_name, 'total_contacts', total_contacts,
        'prospected', prospected, 'errors', errors, 'delivery_unknown', delivery_unknown, 'replies', replies
      ) order by campaign_name) from campaign_rows), '[]'::jsonb),
      'by_geography', coalesce((select jsonb_agg(jsonb_build_object(
        'ddd', ddd, 'state', state, 'macro_region', macro_region,
        'total_contacts', total_contacts, 'prospected', prospected, 'replies', replies
      ) order by macro_region, state, ddd) from geography_rows), '[]'::jsonb)
    )
  );
end;
$$;

revoke all on function public.get_scheduled_report_snapshot(uuid, uuid, text, jsonb)
  from public, anon, authenticated;
grant execute on function public.get_scheduled_report_snapshot(uuid, uuid, text, jsonb) to service_role;

commit;
