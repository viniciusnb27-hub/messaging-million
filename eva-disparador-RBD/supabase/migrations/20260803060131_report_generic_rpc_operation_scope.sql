begin;

-- Production-only history brought into the repository on 2026-10-23. Production
-- (cuzhggjtfamlhdvbzafj) has this version recorded with these statements in
-- supabase_migrations.schema_migrations. Production already has this version, so
-- this file is never re-applied there; it exists only so a replay from zero
-- (CI db-local) matches production.
-- DML removed: none.

CREATE OR REPLACE FUNCTION public.get_operational_report(
  p_empresa_id uuid,
  p_filters jsonb DEFAULT '{}'::jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
AS $$
DECLARE
  v_from timestamptz;
  v_to timestamptz;
  v_agent_id uuid;
  v_device_id uuid;
  v_campaign_id uuid;
  v_ddd text;
  v_state text;
  v_macro_region text;
  v_statuses jsonb;
BEGIN
  IF p_empresa_id IS NULL
     OR NOT EXISTS (
       SELECT 1 FROM public.crm_empresas empresa
       WHERE empresa.id = p_empresa_id AND empresa.active
     ) THEN
    RAISE EXCEPTION 'active report operation required' USING ERRCODE = '42501';
  END IF;
  PERFORM private.eva_assert_empresa_capability(p_empresa_id, 'reports:view');

  p_filters := COALESCE(p_filters, '{}'::jsonb);

  v_from := COALESCE(
    NULLIF(p_filters ->> 'from', '')::timestamptz,
    date_trunc('month', now() AT TIME ZONE 'America/Sao_Paulo') AT TIME ZONE 'America/Sao_Paulo'
  );
  v_to := COALESCE(NULLIF(p_filters ->> 'to', '')::timestamptz, now());
  IF v_to < v_from THEN
    RAISE EXCEPTION 'report end must not precede report start' USING ERRCODE = '22007';
  END IF;

  v_agent_id := NULLIF(p_filters ->> 'agent_id', '')::uuid;
  v_device_id := NULLIF(p_filters ->> 'device_id', '')::uuid;
  v_campaign_id := NULLIF(p_filters ->> 'campaign_id', '')::uuid;
  v_ddd := NULLIF(regexp_replace(COALESCE(p_filters ->> 'ddd', ''), E'\\D', '', 'g'), '');
  v_state := NULLIF(upper(trim(COALESCE(p_filters ->> 'state', ''))), '');
  v_macro_region := NULLIF(lower(trim(COALESCE(p_filters ->> 'macro_region', ''))), '');
  v_statuses := CASE
    WHEN jsonb_typeof(p_filters -> 'statuses') = 'array' THEN p_filters -> 'statuses'
    ELSE '[]'::jsonb
  END;

  RETURN (
    WITH raw_contacts AS (
      SELECT
        contact.id,
        contact.campaign_id,
        campaign.name AS campaign_name,
        campaign.agent_id,
        agent.name AS agent_name,
        contact.sent_device_id AS device_id,
        device.name AS device_name,
        contact.status::text AS status,
        contact.sent_at,
        contact.last_attempt_at,
        contact.created_at,
        regexp_replace(COALESCE(contact.phone, ''), E'\\D', '', 'g') AS phone_digits
      FROM public.blast_contacts AS contact
      JOIN public.blast_campaigns AS campaign ON campaign.id = contact.campaign_id AND campaign.empresa_id = p_empresa_id
      JOIN public.agents AS agent ON agent.id = campaign.agent_id AND agent.empresa_id = p_empresa_id
      LEFT JOIN public.devices AS device ON device.id = contact.sent_device_id AND EXISTS (SELECT 1 FROM public.device_empresa_assignments assignment WHERE assignment.device_id = device.id AND assignment.empresa_id = p_empresa_id AND assignment.released_at IS NULL)
      WHERE COALESCE(contact.sent_at, contact.last_attempt_at, contact.created_at, campaign.created_at)
        BETWEEN v_from AND v_to
        AND (contact.sent_device_id IS NULL OR device.id IS NOT NULL)
        AND (v_agent_id IS NULL OR campaign.agent_id = v_agent_id)
        AND (v_device_id IS NULL OR contact.sent_device_id = v_device_id)
        AND (v_campaign_id IS NULL OR campaign.id = v_campaign_id)
        AND (
          jsonb_array_length(v_statuses) = 0
          OR EXISTS (
            SELECT 1
            FROM jsonb_array_elements_text(v_statuses) AS selected(status)
            WHERE selected.status = contact.status::text
          )
        )
    ),
    contacts_with_geo AS (
      SELECT
        raw_contacts.*,
        CASE
          WHEN phone_digits LIKE '55%' AND length(phone_digits) >= 12
            THEN substring(phone_digits FROM 3 FOR 2)
          ELSE substring(phone_digits FROM 1 FOR 2)
        END AS ddd,
        CASE
          WHEN phone_digits LIKE '55%' THEN phone_digits
          WHEN phone_digits = '' THEN ''
          ELSE '55' || phone_digits
        END AS canonical_phone
      FROM raw_contacts
    ),
    filtered_contacts AS (
      SELECT
        contacts_with_geo.*,
        CASE ddd
          WHEN '11' THEN 'SP' WHEN '12' THEN 'SP' WHEN '13' THEN 'SP' WHEN '14' THEN 'SP'
          WHEN '15' THEN 'SP' WHEN '16' THEN 'SP' WHEN '17' THEN 'SP' WHEN '18' THEN 'SP' WHEN '19' THEN 'SP'
          WHEN '21' THEN 'RJ' WHEN '22' THEN 'RJ' WHEN '24' THEN 'RJ'
          WHEN '27' THEN 'ES' WHEN '28' THEN 'ES'
          WHEN '31' THEN 'MG' WHEN '32' THEN 'MG' WHEN '33' THEN 'MG' WHEN '34' THEN 'MG'
          WHEN '35' THEN 'MG' WHEN '37' THEN 'MG' WHEN '38' THEN 'MG'
          WHEN '41' THEN 'PR' WHEN '42' THEN 'PR' WHEN '43' THEN 'PR' WHEN '44' THEN 'PR' WHEN '45' THEN 'PR' WHEN '46' THEN 'PR'
          WHEN '47' THEN 'SC' WHEN '48' THEN 'SC' WHEN '49' THEN 'SC'
          WHEN '51' THEN 'RS' WHEN '53' THEN 'RS' WHEN '54' THEN 'RS' WHEN '55' THEN 'RS'
          WHEN '61' THEN 'DF/GO' WHEN '62' THEN 'GO' WHEN '63' THEN 'TO' WHEN '64' THEN 'GO'
          WHEN '65' THEN 'MT' WHEN '66' THEN 'MT' WHEN '67' THEN 'MS'
          WHEN '68' THEN 'AC' WHEN '69' THEN 'RO'
          WHEN '71' THEN 'BA' WHEN '73' THEN 'BA' WHEN '74' THEN 'BA' WHEN '75' THEN 'BA' WHEN '77' THEN 'BA'
          WHEN '79' THEN 'SE'
          WHEN '81' THEN 'PE' WHEN '82' THEN 'AL' WHEN '83' THEN 'PB' WHEN '84' THEN 'RN'
          WHEN '85' THEN 'CE' WHEN '86' THEN 'PI' WHEN '87' THEN 'PE' WHEN '88' THEN 'CE' WHEN '89' THEN 'PI'
          WHEN '91' THEN 'PA' WHEN '92' THEN 'AM' WHEN '93' THEN 'PA' WHEN '94' THEN 'PA'
          WHEN '95' THEN 'RR' WHEN '96' THEN 'AP' WHEN '97' THEN 'AM' WHEN '98' THEN 'MA' WHEN '99' THEN 'MA'
          ELSE NULL
        END AS state
      FROM contacts_with_geo
    ),
    scoped_contacts AS (
      SELECT
        filtered_contacts.*,
        CASE
          WHEN state IN ('AC', 'AM', 'AP', 'PA', 'RO', 'RR', 'TO') THEN 'norte'
          WHEN state IN ('AL', 'BA', 'CE', 'MA', 'PB', 'PE', 'PI', 'RN', 'SE') THEN 'nordeste'
          WHEN state IN ('DF', 'DF/GO', 'GO', 'MS', 'MT') THEN 'centro-oeste'
          WHEN state IN ('ES', 'MG', 'RJ', 'SP') THEN 'sudeste'
          WHEN state IN ('PR', 'RS', 'SC') THEN 'sul'
          ELSE 'nao-identificado'
        END AS macro_region
      FROM filtered_contacts
    ),
    selected_contacts AS (
      SELECT *
      FROM scoped_contacts
      WHERE (v_ddd IS NULL OR ddd = v_ddd)
        AND (v_state IS NULL OR state = v_state)
        AND (v_macro_region IS NULL OR macro_region = v_macro_region)
    ),
    sent_contacts AS (
      SELECT *
      FROM selected_contacts
      WHERE status IN ('sent', 'replied')
        AND sent_at IS NOT NULL
    ),
    reply_matches AS (
      SELECT DISTINCT ON (conversation.id)
        sent_contact.id AS contact_id,
        conversation.id AS conversation_id,
        conversation.created_at AS replied_at
      FROM public.conversations AS conversation
      JOIN public.agents AS conversation_agent ON conversation_agent.id = conversation.agent_id AND conversation_agent.empresa_id = p_empresa_id
      JOIN LATERAL (
        SELECT contact.id
        FROM sent_contacts AS contact
        WHERE contact.agent_id = conversation.agent_id
          AND contact.canonical_phone <> ''
          AND contact.canonical_phone = CASE
            WHEN regexp_replace(COALESCE(conversation.contact_number, ''), E'\\D', '', 'g') LIKE '55%'
              THEN regexp_replace(COALESCE(conversation.contact_number, ''), E'\\D', '', 'g')
            ELSE '55' || regexp_replace(COALESCE(conversation.contact_number, ''), E'\\D', '', 'g')
          END
          AND contact.sent_at <= conversation.created_at
        ORDER BY contact.sent_at DESC, contact.id
        LIMIT 1
      ) AS sent_contact ON true
      WHERE conversation.created_at BETWEEN v_from AND v_to
        AND (conversation.device_id IS NULL OR EXISTS (SELECT 1 FROM public.device_empresa_assignments assignment WHERE assignment.device_id = conversation.device_id AND assignment.empresa_id = p_empresa_id AND assignment.released_at IS NULL))
      ORDER BY conversation.id, sent_contact.id
    ),
    replies_by_contact AS (
      SELECT contact_id, min(replied_at) AS replied_at
      FROM reply_matches
      GROUP BY contact_id
    ),
    clinic_matches AS (
      SELECT DISTINCT ON (conversation.id)
        sent_contact.id AS contact_id,
        conversation.id AS conversation_id,
        conversation.clinic_account_created_at AS created_at,
        conversation.clinic_account_created_at_source AS source
      FROM public.conversations AS conversation
      JOIN public.agents AS conversation_agent ON conversation_agent.id = conversation.agent_id AND conversation_agent.empresa_id = p_empresa_id
      JOIN LATERAL (
        SELECT contact.id
        FROM sent_contacts AS contact
        WHERE contact.agent_id = conversation.agent_id
          AND contact.canonical_phone <> ''
          AND contact.canonical_phone = CASE
            WHEN regexp_replace(COALESCE(conversation.contact_number, ''), E'\\D', '', 'g') LIKE '55%'
              THEN regexp_replace(COALESCE(conversation.contact_number, ''), E'\\D', '', 'g')
            ELSE '55' || regexp_replace(COALESCE(conversation.contact_number, ''), E'\\D', '', 'g')
          END
          AND contact.sent_at <= conversation.clinic_account_created_at
        ORDER BY contact.sent_at DESC, contact.id
        LIMIT 1
      ) AS sent_contact ON true
      WHERE conversation.clinic_account_created = true
        AND conversation.clinic_account_created_at BETWEEN v_from AND v_to
        AND (conversation.device_id IS NULL OR EXISTS (SELECT 1 FROM public.device_empresa_assignments assignment WHERE assignment.device_id = conversation.device_id AND assignment.empresa_id = p_empresa_id AND assignment.released_at IS NULL))
      ORDER BY conversation.id, sent_contact.id
    ),
    clinics_by_contact AS (
      SELECT contact_id, min(created_at) AS created_at, bool_or(source = 'estimated') AS estimated
      FROM clinic_matches
      GROUP BY contact_id
    ),
    contact_facts AS (
      SELECT
        contact.*,
        reply.replied_at,
        clinic.created_at AS clinic_account_created_at,
        COALESCE(clinic.estimated, false) AS clinic_account_estimated
      FROM selected_contacts AS contact
      LEFT JOIN replies_by_contact AS reply ON reply.contact_id = contact.id
      LEFT JOIN clinics_by_contact AS clinic ON clinic.contact_id = contact.id
    ),
    daily_rows AS (
      SELECT
        day::date AS date,
        count(contact.id) FILTER (
          WHERE contact.status IN ('sent', 'replied')
            AND contact.sent_at::date = day::date
        )::integer AS prospected,
        count(contact.id) FILTER (WHERE contact.replied_at::date = day::date)::integer AS replies,
        count(contact.id) FILTER (WHERE contact.clinic_account_created_at::date = day::date)::integer AS clinic_accounts
      FROM generate_series(v_from::date, v_to::date, interval '1 day') AS day
      LEFT JOIN contact_facts AS contact ON true
      GROUP BY day
      ORDER BY day
    ),
    agent_rows AS (
      SELECT
        agent_id,
        max(agent_name) AS agent_name,
        count(*)::integer AS total_contacts,
        count(*) FILTER (WHERE status IN ('sent', 'replied'))::integer AS prospected,
        count(*) FILTER (WHERE replied_at IS NOT NULL)::integer AS replies,
        count(*) FILTER (WHERE clinic_account_created_at IS NOT NULL)::integer AS clinic_accounts
      FROM contact_facts
      GROUP BY agent_id
    ),
    campaign_rows AS (
      SELECT
        campaign_id,
        max(campaign_name) AS campaign_name,
        max(agent_name) AS agent_name,
        count(*)::integer AS total_contacts,
        count(*) FILTER (WHERE status IN ('sent', 'replied'))::integer AS prospected,
        count(*) FILTER (WHERE status = 'error')::integer AS errors,
        count(*) FILTER (WHERE status = 'pending')::integer AS pending,
        count(*) FILTER (WHERE status = 'delivery_unknown')::integer AS delivery_unknown,
        count(*) FILTER (WHERE replied_at IS NOT NULL)::integer AS replies,
        count(*) FILTER (WHERE clinic_account_created_at IS NOT NULL)::integer AS clinic_accounts
      FROM contact_facts
      GROUP BY campaign_id
    ),
    geography_rows AS (
      SELECT
        COALESCE(NULLIF(ddd, ''), 'Não identificado') AS ddd,
        COALESCE(state, 'Não identificado') AS state,
        CASE macro_region
          WHEN 'norte' THEN 'Norte'
          WHEN 'nordeste' THEN 'Nordeste'
          WHEN 'centro-oeste' THEN 'Centro-Oeste'
          WHEN 'sudeste' THEN 'Sudeste'
          WHEN 'sul' THEN 'Sul'
          ELSE 'Não identificado'
        END AS macro_region,
        count(*)::integer AS total_contacts,
        count(*) FILTER (WHERE status IN ('sent', 'replied'))::integer AS prospected,
        count(*) FILTER (WHERE replied_at IS NOT NULL)::integer AS replies,
        count(*) FILTER (WHERE clinic_account_created_at IS NOT NULL)::integer AS clinic_accounts
      FROM contact_facts
      GROUP BY ddd, state, macro_region
    ),
    summary_row AS (
      SELECT
        count(*)::integer AS total_contacts,
        count(*) FILTER (WHERE status IN ('sent', 'replied'))::integer AS prospected,
        count(*) FILTER (WHERE status = 'pending')::integer AS pending,
        count(*) FILTER (WHERE status = 'processing')::integer AS processing,
        count(*) FILTER (WHERE status = 'error')::integer AS errors,
        count(*) FILTER (WHERE status = 'delivery_unknown')::integer AS delivery_unknown,
        count(*) FILTER (WHERE status = 'cancelled')::integer AS cancelled,
        count(*) FILTER (WHERE replied_at IS NOT NULL)::integer AS replies,
        count(*) FILTER (WHERE clinic_account_created_at IS NOT NULL)::integer AS clinic_accounts,
        count(*) FILTER (WHERE clinic_account_estimated)::integer AS historical_estimated_count,
        count(DISTINCT campaign_id) FILTER (WHERE status = 'processing')::integer AS running_campaigns
      FROM contact_facts
    )
    SELECT jsonb_build_object(
      'summary', (
        SELECT jsonb_build_object(
          'total_contacts', total_contacts,
          'prospected', prospected,
          'pending', pending,
          'processing', processing,
          'errors', errors,
          'delivery_unknown', delivery_unknown,
          'cancelled', cancelled,
          'replies', replies,
          'clinic_accounts', clinic_accounts,
          'historical_estimated_count', historical_estimated_count,
          'running_campaigns', (
            SELECT count(*)::integer
            FROM public.blast_campaigns AS campaign
            JOIN public.agents AS report_agent ON report_agent.id = campaign.agent_id AND report_agent.empresa_id = p_empresa_id
            WHERE campaign.empresa_id = p_empresa_id
              AND (campaign.device_id IS NULL OR EXISTS (SELECT 1 FROM public.device_empresa_assignments assignment WHERE assignment.device_id = campaign.device_id AND assignment.empresa_id = p_empresa_id AND assignment.released_at IS NULL))
              AND campaign.status = 'running'
              AND (v_agent_id IS NULL OR campaign.agent_id = v_agent_id)
              AND (v_campaign_id IS NULL OR campaign.id = v_campaign_id)
              AND (v_device_id IS NULL OR campaign.device_id = v_device_id)
          ),
          'messages', (
            SELECT count(*)::integer
            FROM public.messages AS report_message
            JOIN public.conversations AS report_conversation ON report_conversation.id = report_message.conversation_id
            JOIN public.agents AS report_agent ON report_agent.id = report_conversation.agent_id AND report_agent.empresa_id = p_empresa_id
            WHERE report_message.created_at BETWEEN v_from AND v_to
              AND (report_conversation.device_id IS NULL OR EXISTS (SELECT 1 FROM public.device_empresa_assignments assignment WHERE assignment.device_id = report_conversation.device_id AND assignment.empresa_id = p_empresa_id AND assignment.released_at IS NULL))
          ),
          'reply_rate', CASE WHEN prospected > 0 THEN round((replies::numeric / prospected) * 100) ELSE 0 END,
          'conversion_rate', CASE WHEN replies > 0 THEN round((clinic_accounts::numeric / replies) * 100) ELSE 0 END
        )
        FROM summary_row
      ),
      'daily', COALESCE((SELECT jsonb_agg(to_jsonb(daily_rows) ORDER BY date) FROM daily_rows), '[]'::jsonb),
      'by_agent', COALESCE((
        SELECT jsonb_agg(
          jsonb_build_object(
            'agent_id', agent_id,
            'agent_name', agent_name,
            'total_contacts', total_contacts,
            'prospected', prospected,
            'replies', replies,
            'clinic_accounts', clinic_accounts,
            'reply_rate', CASE WHEN prospected > 0 THEN round((replies::numeric / prospected) * 100) ELSE 0 END,
            'conversion_rate', CASE WHEN replies > 0 THEN round((clinic_accounts::numeric / replies) * 100) ELSE 0 END
          ) ORDER BY agent_name
        )
        FROM agent_rows
      ), '[]'::jsonb),
      'by_campaign', COALESCE((
        SELECT jsonb_agg(
          jsonb_build_object(
            'campaign_id', campaign_id,
            'campaign_name', campaign_name,
            'agent_name', agent_name,
            'total_contacts', total_contacts,
            'prospected', prospected,
            'pending', pending,
            'errors', errors,
            'delivery_unknown', delivery_unknown,
            'replies', replies,
            'clinic_accounts', clinic_accounts,
            'reply_rate', CASE WHEN prospected > 0 THEN round((replies::numeric / prospected) * 100) ELSE 0 END,
            'conversion_rate', CASE WHEN replies > 0 THEN round((clinic_accounts::numeric / replies) * 100) ELSE 0 END
          ) ORDER BY campaign_name
        )
        FROM campaign_rows
      ), '[]'::jsonb),
      'by_geography', COALESCE((
        SELECT jsonb_agg(
          jsonb_build_object(
            'ddd', ddd,
            'state', state,
            'macro_region', macro_region,
            'total_contacts', total_contacts,
            'prospected', prospected,
            'replies', replies,
            'clinic_accounts', clinic_accounts,
            'reply_rate', CASE WHEN prospected > 0 THEN round((replies::numeric / prospected) * 100) ELSE 0 END,
            'conversion_rate', CASE WHEN replies > 0 THEN round((clinic_accounts::numeric / replies) * 100) ELSE 0 END
          ) ORDER BY macro_region, state, ddd
        )
        FROM geography_rows
      ), '[]'::jsonb),
      'filtered_records', COALESCE((
        SELECT jsonb_agg(
          jsonb_build_object(
            'campaign_name', campaign_name,
            'agent_name', agent_name,
            'device_name', device_name,
            'status', status,
            'event_at', COALESCE(sent_at, last_attempt_at, created_at),
            'ddd', COALESCE(NULLIF(ddd, ''), 'Não identificado'),
            'state', COALESCE(state, 'Não identificado'),
            'macro_region', CASE macro_region
              WHEN 'norte' THEN 'Norte'
              WHEN 'nordeste' THEN 'Nordeste'
              WHEN 'centro-oeste' THEN 'Centro-Oeste'
              WHEN 'sudeste' THEN 'Sudeste'
              WHEN 'sul' THEN 'Sul'
              ELSE 'Não identificado'
            END
          ) ORDER BY COALESCE(sent_at, last_attempt_at, created_at) DESC
        )
        FROM (SELECT * FROM contact_facts ORDER BY COALESCE(sent_at, last_attempt_at, created_at) DESC LIMIT 10000) AS export_rows
      ), '[]'::jsonb),
      'records_truncated', (SELECT count(*) > 10000 FROM contact_facts),
      'filter_options', jsonb_build_object(
        'campaigns', COALESCE((
          SELECT jsonb_agg(jsonb_build_object('id', campaign.id, 'name', campaign.name) ORDER BY campaign.name)
          FROM public.blast_campaigns campaign
          JOIN public.agents option_agent ON option_agent.id = campaign.agent_id AND option_agent.empresa_id = p_empresa_id
          WHERE campaign.empresa_id = p_empresa_id
            AND (campaign.device_id IS NULL OR EXISTS (SELECT 1 FROM public.device_empresa_assignments assignment WHERE assignment.device_id = campaign.device_id AND assignment.empresa_id = p_empresa_id AND assignment.released_at IS NULL))
        ), '[]'::jsonb),
        'agents', COALESCE((
          SELECT jsonb_agg(jsonb_build_object('id', agent.id, 'name', agent.name) ORDER BY agent.name)
          FROM public.agents agent
          WHERE agent.empresa_id = p_empresa_id
        ), '[]'::jsonb),
        'devices', COALESCE((
          SELECT jsonb_agg(jsonb_build_object('id', device.id, 'name', device.name) ORDER BY device.name)
          FROM public.devices device
          JOIN public.device_empresa_assignments assignment ON assignment.device_id = device.id AND assignment.empresa_id = p_empresa_id AND assignment.released_at IS NULL
        ), '[]'::jsonb),
        'ddds', COALESCE((
          SELECT jsonb_agg(ddd ORDER BY ddd)
          FROM (SELECT DISTINCT ddd FROM selected_contacts WHERE ddd <> '') AS options
        ), '[]'::jsonb),
        'states', COALESCE((
          SELECT jsonb_agg(state ORDER BY state)
          FROM (SELECT DISTINCT state FROM selected_contacts WHERE state IS NOT NULL) AS options
        ), '[]'::jsonb),
        'macro_regions', COALESCE((
          SELECT jsonb_agg(macro_region ORDER BY macro_region)
          FROM (SELECT DISTINCT macro_region FROM selected_contacts) AS options
        ), '[]'::jsonb)
      )
    )
  );
END;
$$;

revoke all on function public.get_operational_report(jsonb)
  from public, anon, authenticated, service_role;
revoke all on function public.get_operational_report(uuid, jsonb)
  from public, anon;
grant execute on function public.get_operational_report(uuid, jsonb)
  to authenticated, service_role;

commit;
