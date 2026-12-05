begin;

-- The previous overload accepted only filters and consequently had no company
-- boundary. Keep its endpoint fail-closed while consumers move to the scoped
-- contract below; do not silently select an arbitrary company.
create or replace function public.get_operational_report(
  p_filters jsonb default '{}'::jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
begin
  raise exception 'empresa scope is required for operational reporting'
    using errcode = '42501';
end;
$$;

create or replace function public.get_operational_report(
  p_empresa_id uuid,
  p_filters jsonb default '{}'::jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_from timestamptz;
  v_to timestamptz;
  v_agent_id uuid;
  v_device_id uuid;
  v_campaign_id uuid;
  v_ddd text;
  v_state text;
  v_macro_region text;
  v_statuses jsonb;
begin
  if auth.uid() is null or p_empresa_id is null then
    raise exception 'authentication and empresa scope are required' using errcode = '42501';
  end if;

  if not private.crm_has_empresa_access(p_empresa_id)
    or not exists (
      select 1 from public.crm_empresas empresa
      where empresa.id = p_empresa_id and empresa.active
    ) then
    raise exception 'empresa access denied' using errcode = '42501';
  end if;

  p_filters := coalesce(p_filters, '{}'::jsonb);
  v_from := coalesce(
    nullif(p_filters ->> 'from', '')::timestamptz,
    date_trunc('month', now() at time zone 'America/Sao_Paulo') at time zone 'America/Sao_Paulo'
  );
  v_to := coalesce(nullif(p_filters ->> 'to', '')::timestamptz, now());
  if v_to < v_from then
    raise exception 'report end must not precede report start' using errcode = '22007';
  end if;

  v_agent_id := nullif(p_filters ->> 'agent_id', '')::uuid;
  v_device_id := nullif(p_filters ->> 'device_id', '')::uuid;
  v_campaign_id := nullif(p_filters ->> 'campaign_id', '')::uuid;
  v_ddd := nullif(regexp_replace(coalesce(p_filters ->> 'ddd', ''), '\\D', '', 'g'), '');
  v_state := nullif(upper(trim(coalesce(p_filters ->> 'state', ''))), '');
  v_macro_region := nullif(lower(trim(coalesce(p_filters ->> 'macro_region', ''))), '');
  v_statuses := case when jsonb_typeof(p_filters -> 'statuses') = 'array'
    then p_filters -> 'statuses' else '[]'::jsonb end;

  return (
    with raw_contacts as (
      select
        contact.id, contact.campaign_id, campaign.name as campaign_name,
        campaign.agent_id, agent.name as agent_name,
        contact.sent_device_id as device_id, device.name as device_name,
        contact.status::text as status, contact.sent_at, contact.last_attempt_at, contact.created_at,
        regexp_replace(coalesce(contact.phone, ''), '\\D', '', 'g') as phone_digits
      from public.blast_contacts contact
      join public.blast_campaigns campaign
        on campaign.id = contact.campaign_id and campaign.empresa_id = p_empresa_id
      join public.agents agent on agent.id = campaign.agent_id
      left join public.devices device on device.id = contact.sent_device_id
      where coalesce(contact.sent_at, contact.last_attempt_at, contact.created_at, campaign.created_at)
          between v_from and v_to
        and (v_agent_id is null or campaign.agent_id = v_agent_id)
        and (v_device_id is null or contact.sent_device_id = v_device_id)
        and (v_campaign_id is null or campaign.id = v_campaign_id)
        and (jsonb_array_length(v_statuses) = 0 or exists (
          select 1 from jsonb_array_elements_text(v_statuses) selected(status)
          where selected.status = contact.status::text
        ))
    ), contacts_with_geo as (
      select raw_contacts.*,
        case when phone_digits like '55%' and length(phone_digits) >= 12
          then substring(phone_digits from 3 for 2) else substring(phone_digits from 1 for 2) end as ddd,
        case when phone_digits like '55%' then phone_digits when phone_digits = '' then ''
          else '55' || phone_digits end as canonical_phone
      from raw_contacts
    ), scoped_contacts as (
      select contacts_with_geo.*,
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
      from contacts_with_geo
    ), selected_contacts as (
      select scoped_contacts.*,
        case
          when state in ('AC','AM','AP','PA','RO','RR','TO') then 'norte'
          when state in ('AL','BA','CE','MA','PB','PE','PI','RN','SE') then 'nordeste'
          when state in ('DF','DF/GO','GO','MS','MT') then 'centro-oeste'
          when state in ('ES','MG','RJ','SP') then 'sudeste'
          when state in ('PR','RS','SC') then 'sul'
          else 'nao-identificado' end as macro_region
      from scoped_contacts
      where (v_ddd is null or ddd = v_ddd)
        and (v_state is null or state = v_state)
        and (v_macro_region is null or case
          when state in ('AC','AM','AP','PA','RO','RR','TO') then 'norte'
          when state in ('AL','BA','CE','MA','PB','PE','PI','RN','SE') then 'nordeste'
          when state in ('DF','DF/GO','GO','MS','MT') then 'centro-oeste'
          when state in ('ES','MG','RJ','SP') then 'sudeste'
          when state in ('PR','RS','SC') then 'sul'
          else 'nao-identificado' end = v_macro_region)
    ), sent_contacts as (
      select * from selected_contacts where status in ('sent', 'replied') and sent_at is not null
    ), reply_matches as (
      select distinct on (conversation.id)
        sent_contact.id as contact_id, conversation.id as conversation_id, conversation.created_at as replied_at
      from public.conversations conversation
      join lateral (
        select contact.id from sent_contacts contact
        where contact.agent_id = conversation.agent_id
          and contact.canonical_phone <> ''
          and contact.canonical_phone = case when regexp_replace(coalesce(conversation.contact_number, ''), '\\D', '', 'g') like '55%'
            then regexp_replace(coalesce(conversation.contact_number, ''), '\\D', '', 'g')
            else '55' || regexp_replace(coalesce(conversation.contact_number, ''), '\\D', '', 'g') end
          and contact.sent_at <= conversation.created_at
        order by contact.sent_at desc, contact.id limit 1
      ) sent_contact on true
      where conversation.empresa_id = p_empresa_id and conversation.created_at between v_from and v_to
      order by conversation.id, sent_contact.id
    ), clinics_matches as (
      select distinct on (conversation.id)
        sent_contact.id as contact_id, conversation.id as conversation_id,
        conversation.clinic_account_created_at as created_at,
        conversation.clinic_account_created_at_source as source
      from public.conversations conversation
      join lateral (
        select contact.id from sent_contacts contact
        where contact.agent_id = conversation.agent_id and contact.canonical_phone <> ''
          and contact.canonical_phone = case when regexp_replace(coalesce(conversation.contact_number, ''), '\\D', '', 'g') like '55%'
            then regexp_replace(coalesce(conversation.contact_number, ''), '\\D', '', 'g')
            else '55' || regexp_replace(coalesce(conversation.contact_number, ''), '\\D', '', 'g') end
          and contact.sent_at <= conversation.clinic_account_created_at
        order by contact.sent_at desc, contact.id limit 1
      ) sent_contact on true
      where conversation.empresa_id = p_empresa_id and conversation.clinic_account_created = true
        and conversation.clinic_account_created_at between v_from and v_to
      order by conversation.id, sent_contact.id
    ), replies_by_contact as (
      select contact_id, min(replied_at) as replied_at from reply_matches group by contact_id
    ), clinics_by_contact as (
      select contact_id, min(created_at) as created_at, bool_or(source = 'estimated') as estimated
      from clinics_matches group by contact_id
    ), contact_facts as (
      select contact.*, reply.replied_at, clinic.created_at as clinic_account_created_at,
        coalesce(clinic.estimated, false) as clinic_account_estimated
      from selected_contacts contact
      left join replies_by_contact reply on reply.contact_id = contact.id
      left join clinics_by_contact clinic on clinic.contact_id = contact.id
    ), summary_row as (
      select count(*)::integer as total_contacts,
        count(*) filter (where status in ('sent','replied'))::integer as prospected,
        count(*) filter (where status = 'pending')::integer as pending,
        count(*) filter (where status = 'processing')::integer as processing,
        count(*) filter (where status = 'error')::integer as errors,
        count(*) filter (where status = 'delivery_unknown')::integer as delivery_unknown,
        count(*) filter (where status = 'cancelled')::integer as cancelled,
        count(*) filter (where replied_at is not null)::integer as replies,
        count(*) filter (where clinic_account_created_at is not null)::integer as clinic_accounts,
        count(*) filter (where clinic_account_estimated)::integer as historical_estimated_count
      from contact_facts
    ), daily_rows as (
      select day::date as date,
        count(contact.id) filter (where contact.status in ('sent','replied') and contact.sent_at::date = day::date)::integer as prospected,
        count(contact.id) filter (where contact.replied_at::date = day::date)::integer as replies,
        count(contact.id) filter (where contact.clinic_account_created_at::date = day::date)::integer as clinic_accounts
      from generate_series(v_from::date, v_to::date, interval '1 day') day
      left join contact_facts contact on true group by day order by day
    ), agent_rows as (
      select agent_id, max(agent_name) as agent_name, count(*)::integer as total_contacts,
        count(*) filter (where status in ('sent','replied'))::integer as prospected,
        count(*) filter (where replied_at is not null)::integer as replies,
        count(*) filter (where clinic_account_created_at is not null)::integer as clinic_accounts
      from contact_facts group by agent_id
    ), campaign_rows as (
      select campaign_id, max(campaign_name) as campaign_name, max(agent_name) as agent_name,
        count(*)::integer as total_contacts, count(*) filter (where status in ('sent','replied'))::integer as prospected,
        count(*) filter (where status = 'error')::integer as errors,
        count(*) filter (where status = 'pending')::integer as pending,
        count(*) filter (where status = 'delivery_unknown')::integer as delivery_unknown,
        count(*) filter (where replied_at is not null)::integer as replies,
        count(*) filter (where clinic_account_created_at is not null)::integer as clinic_accounts
      from contact_facts group by campaign_id
    ), geography_rows as (
      select coalesce(nullif(ddd,''),'Não identificado') as ddd, coalesce(state,'Não identificado') as state,
        case macro_region when 'norte' then 'Norte' when 'nordeste' then 'Nordeste' when 'centro-oeste' then 'Centro-Oeste'
          when 'sudeste' then 'Sudeste' when 'sul' then 'Sul' else 'Não identificado' end as macro_region,
        count(*)::integer as total_contacts, count(*) filter (where status in ('sent','replied'))::integer as prospected,
        count(*) filter (where replied_at is not null)::integer as replies,
        count(*) filter (where clinic_account_created_at is not null)::integer as clinic_accounts
      from contact_facts group by ddd, state, macro_region
    )
    select jsonb_build_object(
      'summary', (select jsonb_build_object(
        'total_contacts', total_contacts, 'prospected', prospected, 'pending', pending, 'processing', processing,
        'errors', errors, 'delivery_unknown', delivery_unknown, 'cancelled', cancelled, 'replies', replies,
        'clinic_accounts', clinic_accounts, 'historical_estimated_count', historical_estimated_count,
        'running_campaigns', (select count(*)::integer from public.blast_campaigns campaign where campaign.empresa_id = p_empresa_id
          and campaign.status = 'running' and (v_agent_id is null or campaign.agent_id = v_agent_id)
          and (v_campaign_id is null or campaign.id = v_campaign_id) and (v_device_id is null or campaign.device_id = v_device_id)),
        'messages', (select count(*)::integer from public.messages message join public.conversations conversation on conversation.id = message.conversation_id
          where conversation.empresa_id = p_empresa_id and message.created_at between v_from and v_to),
        'reply_rate', case when prospected > 0 then round((replies::numeric / prospected) * 100) else 0 end,
        'conversion_rate', case when replies > 0 then round((clinic_accounts::numeric / replies) * 100) else 0 end
      ) from summary_row),
      'daily', coalesce((select jsonb_agg(to_jsonb(daily_rows) order by date) from daily_rows), '[]'::jsonb),
      'by_agent', coalesce((select jsonb_agg(jsonb_build_object('agent_id',agent_id,'agent_name',agent_name,'total_contacts',total_contacts,'prospected',prospected,'replies',replies,'clinic_accounts',clinic_accounts,'reply_rate',case when prospected > 0 then round((replies::numeric / prospected) * 100) else 0 end,'conversion_rate',case when replies > 0 then round((clinic_accounts::numeric / replies) * 100) else 0 end) order by agent_name) from agent_rows), '[]'::jsonb),
      'by_campaign', coalesce((select jsonb_agg(jsonb_build_object('campaign_id',campaign_id,'campaign_name',campaign_name,'agent_name',agent_name,'total_contacts',total_contacts,'prospected',prospected,'pending',pending,'errors',errors,'delivery_unknown',delivery_unknown,'replies',replies,'clinic_accounts',clinic_accounts,'reply_rate',case when prospected > 0 then round((replies::numeric / prospected) * 100) else 0 end,'conversion_rate',case when replies > 0 then round((clinic_accounts::numeric / replies) * 100) else 0 end) order by campaign_name) from campaign_rows), '[]'::jsonb),
      'by_geography', coalesce((select jsonb_agg(jsonb_build_object('ddd',ddd,'state',state,'macro_region',macro_region,'total_contacts',total_contacts,'prospected',prospected,'replies',replies,'clinic_accounts',clinic_accounts,'reply_rate',case when prospected > 0 then round((replies::numeric / prospected) * 100) else 0 end,'conversion_rate',case when replies > 0 then round((clinic_accounts::numeric / replies) * 100) else 0 end) order by macro_region,state,ddd) from geography_rows), '[]'::jsonb),
      'filtered_records', coalesce((select jsonb_agg(jsonb_build_object('campaign_name',campaign_name,'agent_name',agent_name,'device_name',device_name,'status',status,'event_at',coalesce(sent_at,last_attempt_at,created_at),'ddd',coalesce(nullif(ddd,''),'Não identificado'),'state',coalesce(state,'Não identificado'),'macro_region',case macro_region when 'norte' then 'Norte' when 'nordeste' then 'Nordeste' when 'centro-oeste' then 'Centro-Oeste' when 'sudeste' then 'Sudeste' when 'sul' then 'Sul' else 'Não identificado' end) order by coalesce(sent_at,last_attempt_at,created_at) desc) from (select * from contact_facts order by coalesce(sent_at,last_attempt_at,created_at) desc limit 10000) export_rows), '[]'::jsonb),
      'records_truncated', (select count(*) > 10000 from contact_facts),
      'filter_options', jsonb_build_object(
        'campaigns', coalesce((select jsonb_agg(jsonb_build_object('id',id,'name',name) order by name) from public.blast_campaigns campaign where campaign.empresa_id = p_empresa_id), '[]'::jsonb),
        'agents', coalesce((select jsonb_agg(jsonb_build_object('id',agent.id,'name',agent.name) order by agent.name) from public.agents agent where exists (select 1 from public.blast_campaigns campaign where campaign.empresa_id = p_empresa_id and campaign.agent_id = agent.id)), '[]'::jsonb),
        'devices', coalesce((select jsonb_agg(jsonb_build_object('id',device.id,'name',device.name) order by device.name) from public.devices device where exists (select 1 from public.blast_campaigns campaign where campaign.empresa_id = p_empresa_id and campaign.device_id = device.id)), '[]'::jsonb),
        'ddds', coalesce((select jsonb_agg(ddd order by ddd) from (select distinct ddd from selected_contacts where ddd <> '') options), '[]'::jsonb),
        'states', coalesce((select jsonb_agg(state order by state) from (select distinct state from selected_contacts where state is not null) options), '[]'::jsonb),
        'macro_regions', coalesce((select jsonb_agg(macro_region order by macro_region) from (select distinct macro_region from selected_contacts) options), '[]'::jsonb)
      )
    )
  );
end;
$$;

revoke all on function public.get_operational_report(jsonb) from public, anon, service_role;
grant execute on function public.get_operational_report(jsonb) to authenticated;
revoke all on function public.get_operational_report(uuid, jsonb) from public, anon, service_role;
grant execute on function public.get_operational_report(uuid, jsonb) to authenticated;

commit;
