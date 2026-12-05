-- Saved reports are an ownership-scoped capability. Public shares carry a
-- deliberately reduced snapshot so they never become an export endpoint.

CREATE TABLE IF NOT EXISTS public.report_presets (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  name text NOT NULL CHECK (char_length(btrim(name)) BETWEEN 1 AND 100),
  channel text NOT NULL CHECK (channel IN ('whatsapp', 'email')),
  filters jsonb NOT NULL DEFAULT '{}'::jsonb,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (user_id, name)
);

CREATE TABLE IF NOT EXISTS public.report_shares (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  preset_id uuid NOT NULL REFERENCES public.report_presets(id) ON DELETE CASCADE,
  token_hash text NOT NULL UNIQUE CHECK (token_hash ~ '^[0-9a-f]{64}$'),
  snapshot jsonb NOT NULL,
  expires_at timestamptz NOT NULL,
  revoked_at timestamptz,
  accessed_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT now(),
  CHECK (expires_at > created_at)
);

CREATE TABLE IF NOT EXISTS public.report_delivery_schedules (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  preset_id uuid NOT NULL REFERENCES public.report_presets(id) ON DELETE CASCADE,
  recipient_email text NOT NULL CHECK (recipient_email = lower(btrim(recipient_email))),
  cadence text NOT NULL CHECK (cadence IN ('daily', 'weekly')),
  local_hour integer NOT NULL CHECK (local_hour BETWEEN 0 AND 23),
  weekday integer CHECK (weekday BETWEEN 0 AND 6),
  timezone text NOT NULL DEFAULT 'America/Sao_Paulo',
  status text NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'paused')),
  next_run_at timestamptz NOT NULL,
  last_enqueued_at timestamptz,
  claimed_at timestamptz,
  claim_token uuid,
  failure_count integer NOT NULL DEFAULT 0 CHECK (failure_count >= 0),
  last_error text,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  CHECK ((cadence = 'daily' AND weekday IS NULL) OR (cadence = 'weekly' AND weekday IS NOT NULL))
);

CREATE INDEX IF NOT EXISTS idx_report_presets_user_updated
  ON public.report_presets (user_id, updated_at DESC);
CREATE INDEX IF NOT EXISTS idx_report_shares_token_active
  ON public.report_shares (token_hash, expires_at)
  WHERE revoked_at IS NULL;
CREATE INDEX IF NOT EXISTS idx_report_delivery_schedules_claim
  ON public.report_delivery_schedules (status, next_run_at)
  WHERE status = 'active';

DROP TRIGGER IF EXISTS update_report_presets_updated_at ON public.report_presets;
CREATE TRIGGER update_report_presets_updated_at
  BEFORE UPDATE ON public.report_presets
  FOR EACH ROW EXECUTE FUNCTION public.update_updated_at_column();
DROP TRIGGER IF EXISTS update_report_delivery_schedules_updated_at ON public.report_delivery_schedules;
CREATE TRIGGER update_report_delivery_schedules_updated_at
  BEFORE UPDATE ON public.report_delivery_schedules
  FOR EACH ROW EXECUTE FUNCTION public.update_updated_at_column();

ALTER TABLE public.report_presets ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.report_shares ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.report_delivery_schedules ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON public.report_presets, public.report_shares, public.report_delivery_schedules
  FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.report_presets, public.report_shares, public.report_delivery_schedules TO authenticated;
GRANT ALL ON public.report_presets, public.report_shares, public.report_delivery_schedules TO service_role;

CREATE POLICY "Users read own report presets"
  ON public.report_presets FOR SELECT TO authenticated
  USING (user_id = (SELECT auth.uid()));
CREATE POLICY "Users read own report shares"
  ON public.report_shares FOR SELECT TO authenticated
  USING (EXISTS (
    SELECT 1 FROM public.report_presets preset
    WHERE preset.id = report_shares.preset_id
      AND preset.user_id = (SELECT auth.uid())
  ));
CREATE POLICY "Users read own report schedules"
  ON public.report_delivery_schedules FOR SELECT TO authenticated
  USING (EXISTS (
    SELECT 1 FROM public.report_presets preset
    WHERE preset.id = report_delivery_schedules.preset_id
      AND preset.user_id = (SELECT auth.uid())
  ));

-- Reuse the durable e-mail outbox for reports, but keep the category distinct
-- so campaign consent and recipient state are never conflated with internal
-- operational summaries.
ALTER TABLE public.email_delivery_outbox
  DROP CONSTRAINT IF EXISTS email_delivery_outbox_category_check;
ALTER TABLE public.email_delivery_outbox
  ADD CONSTRAINT email_delivery_outbox_category_check
  CHECK (category IN ('marketing', 'transactional', 'test', 'report'));

CREATE OR REPLACE FUNCTION public.claim_report_delivery_schedules(
  p_limit integer,
  p_worker_id uuid
)
RETURNS SETOF public.report_delivery_schedules
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  IF p_limit < 1 OR p_limit > 25 THEN
    RAISE EXCEPTION 'invalid claim limit' USING ERRCODE = '22023';
  END IF;

  RETURN QUERY
  WITH candidates AS (
    SELECT schedule.id
    FROM public.report_delivery_schedules schedule
    WHERE schedule.status = 'active'
      AND (
        schedule.next_run_at <= now()
        OR (schedule.claimed_at < now() - interval '10 minutes')
      )
    ORDER BY schedule.next_run_at, schedule.created_at
    FOR UPDATE SKIP LOCKED
    LIMIT p_limit
  )
  UPDATE public.report_delivery_schedules schedule
  SET claimed_at = now(), claim_token = p_worker_id
  FROM candidates
  WHERE schedule.id = candidates.id
  RETURNING schedule.*;
END;
$$;
REVOKE ALL ON FUNCTION public.claim_report_delivery_schedules(integer, uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.claim_report_delivery_schedules(integer, uuid) TO service_role;

CREATE OR REPLACE FUNCTION public.complete_report_delivery_schedule(
  p_schedule_id uuid,
  p_worker_id uuid,
  p_success boolean,
  p_error text DEFAULT NULL
)
RETURNS public.report_delivery_schedules
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  schedule_row public.report_delivery_schedules;
  local_now timestamp;
  local_candidate timestamp;
  days_to_add integer;
BEGIN
  SELECT * INTO schedule_row
  FROM public.report_delivery_schedules
  WHERE id = p_schedule_id
    AND claim_token = p_worker_id
  FOR UPDATE;

  IF schedule_row.id IS NULL THEN
    RAISE EXCEPTION 'report schedule claim lost' USING ERRCODE = 'P0002';
  END IF;

  IF NOT p_success THEN
    UPDATE public.report_delivery_schedules
    SET claimed_at = NULL,
        claim_token = NULL,
        failure_count = failure_count + 1,
        last_error = left(COALESCE(p_error, 'Falha ao preparar o relatório.'), 240),
        next_run_at = now() + interval '5 minutes'
    WHERE id = schedule_row.id
    RETURNING * INTO schedule_row;
    RETURN schedule_row;
  END IF;

  local_now := now() AT TIME ZONE schedule_row.timezone;
  local_candidate := date_trunc('day', local_now) + make_interval(hours => schedule_row.local_hour);
  IF schedule_row.cadence = 'daily' THEN
    IF local_candidate <= local_now THEN local_candidate := local_candidate + interval '1 day'; END IF;
  ELSE
    days_to_add := (schedule_row.weekday - extract(dow FROM local_now)::integer + 7) % 7;
    local_candidate := local_candidate + make_interval(days => days_to_add);
    IF local_candidate <= local_now THEN local_candidate := local_candidate + interval '7 days'; END IF;
  END IF;

  UPDATE public.report_delivery_schedules
  SET claimed_at = NULL,
      claim_token = NULL,
      failure_count = 0,
      last_error = NULL,
      last_enqueued_at = now(),
      next_run_at = local_candidate AT TIME ZONE schedule_row.timezone
  WHERE id = schedule_row.id
  RETURNING * INTO schedule_row;
  RETURN schedule_row;
END;
$$;
REVOKE ALL ON FUNCTION public.complete_report_delivery_schedule(uuid, uuid, boolean, text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.complete_report_delivery_schedule(uuid, uuid, boolean, text) TO service_role;

-- This is callable only by a service-role worker. It deliberately establishes
-- the saved report owner's JWT context before invoking the user-facing RPCs,
-- preserving their ownership predicates while avoiding a stored user token.
CREATE OR REPLACE FUNCTION public.get_scheduled_report_snapshot(
  p_user_id uuid,
  p_channel text,
  p_filters jsonb DEFAULT '{}'::jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_from timestamptz := COALESCE(NULLIF(p_filters ->> 'from', '')::timestamptz, date_trunc('month', now()));
  v_to timestamptz := COALESCE(NULLIF(p_filters ->> 'to', '')::timestamptz, now());
  v_campaign_id uuid := NULLIF(p_filters ->> 'campaign_id', '')::uuid;
  v_agent_id uuid := NULLIF(p_filters ->> 'agent_id', '')::uuid;
  v_device_id uuid := NULLIF(p_filters ->> 'device_id', '')::uuid;
  v_category text := NULLIF(lower(trim(COALESCE(p_filters ->> 'category', ''))), '');
  v_ddd text := NULLIF(regexp_replace(COALESCE(p_filters ->> 'ddd', ''), '\D', '', 'g'), '');
  v_state text := NULLIF(upper(trim(COALESCE(p_filters ->> 'state', ''))), '');
  v_macro_region text := NULLIF(lower(trim(COALESCE(p_filters ->> 'macro_region', ''))), '');
  v_statuses jsonb := CASE WHEN jsonb_typeof(p_filters -> 'statuses') = 'array' THEN p_filters -> 'statuses' ELSE '[]'::jsonb END;
BEGIN
  IF (SELECT auth.role()) <> 'service_role' THEN
    RAISE EXCEPTION 'service role required' USING ERRCODE = '42501';
  END IF;
  IF p_channel NOT IN ('whatsapp', 'email') THEN
    RAISE EXCEPTION 'invalid report channel' USING ERRCODE = '22023';
  END IF;
  IF v_to < v_from THEN
    RAISE EXCEPTION 'report end must not precede report start' USING ERRCODE = '22007';
  END IF;

  -- Do not call the interactive report RPCs here. This function is executed
  -- with service_role and therefore applies ownership predicates explicitly
  -- in every source query rather than relying on the caller's RLS context.
  IF p_channel = 'email' THEN
    RETURN (
      WITH facts AS (
        SELECT
          outbox.id,
          outbox.status,
          outbox.campaign_id,
          campaign.name AS campaign_name,
          COALESCE(outbox.delivered_at, outbox.accepted_at, outbox.last_attempt_at, outbox.created_at) AS event_at,
          recipient.ddd,
          recipient.state,
          recipient.macro_region
        FROM public.email_delivery_outbox outbox
        JOIN public.email_campaigns campaign ON campaign.id = outbox.campaign_id
        LEFT JOIN public.email_campaign_recipients recipient ON recipient.id = outbox.recipient_id
        WHERE outbox.user_id = p_user_id
          AND campaign.user_id = p_user_id
          AND COALESCE(outbox.delivered_at, outbox.accepted_at, outbox.last_attempt_at, outbox.created_at) BETWEEN v_from AND v_to
          AND (v_campaign_id IS NULL OR outbox.campaign_id = v_campaign_id)
          AND (v_category IS NULL OR campaign.category = v_category)
          AND (v_ddd IS NULL OR recipient.ddd = v_ddd)
          AND (v_state IS NULL OR recipient.state = v_state)
          AND (v_macro_region IS NULL OR recipient.macro_region = v_macro_region)
          AND (jsonb_array_length(v_statuses) = 0 OR EXISTS (
            SELECT 1 FROM jsonb_array_elements_text(v_statuses) selected(status)
            WHERE selected.status = outbox.status
          ))
      ), summary AS (
        SELECT
          count(*)::integer AS total_contacts,
          count(*) FILTER (WHERE status IN ('accepted', 'delivered'))::integer AS prospected,
          count(*) FILTER (WHERE status = 'delivered')::integer AS delivered,
          count(*) FILTER (WHERE status = 'bounced')::integer AS bounced,
          count(*) FILTER (WHERE status = 'complained')::integer AS complained,
          count(*) FILTER (WHERE status = 'delivery_unknown')::integer AS delivery_unknown
        FROM facts
      ), daily AS (
        SELECT day::date AS date,
          count(fact.id) FILTER (WHERE fact.status IN ('accepted', 'delivered'))::integer AS prospected,
          0::integer AS replies,
          0::integer AS clinic_accounts
        FROM generate_series(v_from::date, v_to::date, interval '1 day') day
        LEFT JOIN facts fact ON fact.event_at::date = day::date
        GROUP BY day
      ), campaign_rows AS (
        SELECT campaign_id, max(campaign_name) AS campaign_name,
          count(*)::integer AS total_contacts,
          count(*) FILTER (WHERE status IN ('accepted', 'delivered'))::integer AS prospected,
          count(*) FILTER (WHERE status = 'bounced')::integer AS errors,
          count(*) FILTER (WHERE status = 'delivery_unknown')::integer AS delivery_unknown
        FROM facts GROUP BY campaign_id
      ), geography_rows AS (
        SELECT COALESCE(NULLIF(ddd, ''), 'Não identificado') AS ddd,
          COALESCE(state, 'Não identificado') AS state,
          COALESCE(macro_region, 'nao-identificado') AS macro_region,
          count(*)::integer AS total_contacts,
          count(*) FILTER (WHERE status IN ('accepted', 'delivered'))::integer AS prospected
        FROM facts GROUP BY ddd, state, macro_region
      )
      SELECT jsonb_build_object(
        'generated_at', now(), 'channel', 'email',
        'summary', (SELECT jsonb_build_object(
          'total_contacts', total_contacts, 'prospected', prospected, 'delivered', delivered,
          'bounced', bounced, 'complained', complained, 'delivery_unknown', delivery_unknown,
          'replies', 0, 'clinic_accounts', 0, 'reply_rate', 0, 'conversion_rate', 0
        ) FROM summary),
        'daily', COALESCE((SELECT jsonb_agg(to_jsonb(daily) ORDER BY date) FROM daily), '[]'::jsonb),
        'by_campaign', COALESCE((SELECT jsonb_agg(jsonb_build_object(
          'campaign_id', campaign_id, 'campaign_name', campaign_name, 'total_contacts', total_contacts,
          'prospected', prospected, 'errors', errors, 'delivery_unknown', delivery_unknown
        ) ORDER BY campaign_name) FROM campaign_rows), '[]'::jsonb),
        'by_geography', COALESCE((SELECT jsonb_agg(jsonb_build_object(
          'ddd', ddd, 'state', state, 'macro_region', macro_region,
          'total_contacts', total_contacts, 'prospected', prospected, 'replies', 0
        ) ORDER BY macro_region, state, ddd) FROM geography_rows), '[]'::jsonb)
      )
    );
  END IF;

  RETURN (
    WITH contacts AS (
      SELECT
        contact.id,
        contact.campaign_id,
        campaign.name AS campaign_name,
        contact.status::text AS status,
        COALESCE(contact.sent_at, contact.last_attempt_at, contact.created_at, campaign.created_at) AS event_at,
        regexp_replace(COALESCE(contact.phone, ''), '\D', '', 'g') AS phone_digits
      FROM public.blast_contacts contact
      JOIN public.blast_campaigns campaign ON campaign.id = contact.campaign_id
      WHERE campaign.user_id = p_user_id
        AND COALESCE(contact.sent_at, contact.last_attempt_at, contact.created_at, campaign.created_at) BETWEEN v_from AND v_to
        AND (v_agent_id IS NULL OR campaign.agent_id = v_agent_id)
        AND (v_device_id IS NULL OR contact.sent_device_id = v_device_id)
        AND (v_campaign_id IS NULL OR contact.campaign_id = v_campaign_id)
        AND (jsonb_array_length(v_statuses) = 0 OR EXISTS (
          SELECT 1 FROM jsonb_array_elements_text(v_statuses) selected(status)
          WHERE selected.status = contact.status::text
        ))
    ), normalized AS (
      SELECT contacts.*,
        CASE WHEN phone_digits LIKE '55%' AND length(phone_digits) >= 12 THEN substring(phone_digits FROM 3 FOR 2) ELSE substring(phone_digits FROM 1 FOR 2) END AS ddd
      FROM contacts
    ), geo AS (
      SELECT normalized.*,
        CASE ddd
          WHEN '11' THEN 'SP' WHEN '12' THEN 'SP' WHEN '13' THEN 'SP' WHEN '14' THEN 'SP' WHEN '15' THEN 'SP' WHEN '16' THEN 'SP' WHEN '17' THEN 'SP' WHEN '18' THEN 'SP' WHEN '19' THEN 'SP'
          WHEN '21' THEN 'RJ' WHEN '22' THEN 'RJ' WHEN '24' THEN 'RJ' WHEN '27' THEN 'ES' WHEN '28' THEN 'ES'
          WHEN '31' THEN 'MG' WHEN '32' THEN 'MG' WHEN '33' THEN 'MG' WHEN '34' THEN 'MG' WHEN '35' THEN 'MG' WHEN '37' THEN 'MG' WHEN '38' THEN 'MG'
          WHEN '41' THEN 'PR' WHEN '42' THEN 'PR' WHEN '43' THEN 'PR' WHEN '44' THEN 'PR' WHEN '45' THEN 'PR' WHEN '46' THEN 'PR'
          WHEN '47' THEN 'SC' WHEN '48' THEN 'SC' WHEN '49' THEN 'SC' WHEN '51' THEN 'RS' WHEN '53' THEN 'RS' WHEN '54' THEN 'RS' WHEN '55' THEN 'RS'
          WHEN '61' THEN 'DF/GO' WHEN '62' THEN 'GO' WHEN '63' THEN 'TO' WHEN '64' THEN 'GO' WHEN '65' THEN 'MT' WHEN '66' THEN 'MT' WHEN '67' THEN 'MS'
          WHEN '68' THEN 'AC' WHEN '69' THEN 'RO' WHEN '71' THEN 'BA' WHEN '73' THEN 'BA' WHEN '74' THEN 'BA' WHEN '75' THEN 'BA' WHEN '77' THEN 'BA' WHEN '79' THEN 'SE'
          WHEN '81' THEN 'PE' WHEN '82' THEN 'AL' WHEN '83' THEN 'PB' WHEN '84' THEN 'RN' WHEN '85' THEN 'CE' WHEN '86' THEN 'PI' WHEN '87' THEN 'PE' WHEN '88' THEN 'CE' WHEN '89' THEN 'PI'
          WHEN '91' THEN 'PA' WHEN '92' THEN 'AM' WHEN '93' THEN 'PA' WHEN '94' THEN 'PA' WHEN '95' THEN 'RR' WHEN '96' THEN 'AP' WHEN '97' THEN 'AM' WHEN '98' THEN 'MA' WHEN '99' THEN 'MA'
          ELSE NULL END AS state
      FROM normalized
    ), facts AS (
      SELECT geo.*,
        CASE WHEN state IN ('AC', 'AM', 'AP', 'PA', 'RO', 'RR', 'TO') THEN 'norte'
          WHEN state IN ('AL', 'BA', 'CE', 'MA', 'PB', 'PE', 'PI', 'RN', 'SE') THEN 'nordeste'
          WHEN state IN ('DF', 'DF/GO', 'GO', 'MS', 'MT') THEN 'centro-oeste'
          WHEN state IN ('ES', 'MG', 'RJ', 'SP') THEN 'sudeste'
          WHEN state IN ('PR', 'RS', 'SC') THEN 'sul'
          ELSE 'nao-identificado' END AS macro_region
      FROM geo
      WHERE (v_ddd IS NULL OR ddd = v_ddd)
        AND (v_state IS NULL OR state = v_state)
        AND (v_macro_region IS NULL OR (CASE WHEN state IN ('AC', 'AM', 'AP', 'PA', 'RO', 'RR', 'TO') THEN 'norte' WHEN state IN ('AL', 'BA', 'CE', 'MA', 'PB', 'PE', 'PI', 'RN', 'SE') THEN 'nordeste' WHEN state IN ('DF', 'DF/GO', 'GO', 'MS', 'MT') THEN 'centro-oeste' WHEN state IN ('ES', 'MG', 'RJ', 'SP') THEN 'sudeste' WHEN state IN ('PR', 'RS', 'SC') THEN 'sul' ELSE 'nao-identificado' END) = v_macro_region)
    ), summary AS (
      SELECT count(*)::integer AS total_contacts,
        count(*) FILTER (WHERE status IN ('sent', 'replied'))::integer AS prospected,
        count(*) FILTER (WHERE status = 'replied')::integer AS replies
      FROM facts
    ), daily AS (
      SELECT day::date AS date,
        count(fact.id) FILTER (WHERE fact.status IN ('sent', 'replied') AND fact.event_at::date = day::date)::integer AS prospected,
        count(fact.id) FILTER (WHERE fact.status = 'replied' AND fact.event_at::date = day::date)::integer AS replies,
        0::integer AS clinic_accounts
      FROM generate_series(v_from::date, v_to::date, interval '1 day') day LEFT JOIN facts fact ON true GROUP BY day
    ), campaign_rows AS (
      SELECT campaign_id, max(campaign_name) AS campaign_name, count(*)::integer AS total_contacts,
        count(*) FILTER (WHERE status IN ('sent', 'replied'))::integer AS prospected,
        count(*) FILTER (WHERE status = 'error')::integer AS errors,
        count(*) FILTER (WHERE status = 'delivery_unknown')::integer AS delivery_unknown,
        count(*) FILTER (WHERE status = 'replied')::integer AS replies
      FROM facts GROUP BY campaign_id
    ), geography_rows AS (
      SELECT COALESCE(NULLIF(ddd, ''), 'Não identificado') AS ddd, COALESCE(state, 'Não identificado') AS state, macro_region,
        count(*)::integer AS total_contacts, count(*) FILTER (WHERE status IN ('sent', 'replied'))::integer AS prospected,
        count(*) FILTER (WHERE status = 'replied')::integer AS replies
      FROM facts GROUP BY ddd, state, macro_region
    )
    SELECT jsonb_build_object(
      'generated_at', now(), 'channel', 'whatsapp',
      'summary', (SELECT jsonb_build_object('total_contacts', total_contacts, 'prospected', prospected, 'replies', replies, 'clinic_accounts', 0, 'reply_rate', CASE WHEN prospected > 0 THEN round((replies::numeric / prospected) * 100) ELSE 0 END, 'conversion_rate', 0) FROM summary),
      'daily', COALESCE((SELECT jsonb_agg(to_jsonb(daily) ORDER BY date) FROM daily), '[]'::jsonb),
      'by_campaign', COALESCE((SELECT jsonb_agg(jsonb_build_object('campaign_id', campaign_id, 'campaign_name', campaign_name, 'total_contacts', total_contacts, 'prospected', prospected, 'errors', errors, 'delivery_unknown', delivery_unknown, 'replies', replies) ORDER BY campaign_name) FROM campaign_rows), '[]'::jsonb),
      'by_geography', COALESCE((SELECT jsonb_agg(jsonb_build_object('ddd', ddd, 'state', state, 'macro_region', macro_region, 'total_contacts', total_contacts, 'prospected', prospected, 'replies', replies) ORDER BY macro_region, state, ddd) FROM geography_rows), '[]'::jsonb)
    )
  );
END;
$$;
REVOKE ALL ON FUNCTION public.get_scheduled_report_snapshot(uuid, text, jsonb) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.get_scheduled_report_snapshot(uuid, text, jsonb) TO service_role;
