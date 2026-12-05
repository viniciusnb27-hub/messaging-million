-- Email delivery foundation. This migration is additive and deliberately
-- separate from the WhatsApp campaign queue so an email provider incident can
-- never affect the existing messaging flow.

CREATE TABLE IF NOT EXISTS public.email_templates (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  name text NOT NULL CHECK (char_length(btrim(name)) BETWEEN 1 AND 120),
  description text,
  category text NOT NULL DEFAULT 'marketing' CHECK (category IN ('marketing', 'transactional')),
  subject_template text NOT NULL CHECK (char_length(btrim(subject_template)) BETWEEN 1 AND 250),
  html_template text NOT NULL CHECK (char_length(btrim(html_template)) BETWEEN 1 AND 200000),
  text_template text,
  active boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS public.email_campaigns (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  template_id uuid REFERENCES public.email_templates(id) ON DELETE SET NULL,
  name text NOT NULL CHECK (char_length(btrim(name)) BETWEEN 1 AND 160),
  category text NOT NULL CHECK (category IN ('marketing', 'transactional')),
  topic text NOT NULL DEFAULT 'marketing' CHECK (char_length(btrim(topic)) BETWEEN 1 AND 80),
  status text NOT NULL DEFAULT 'draft' CHECK (status IN ('draft', 'scheduled', 'running', 'paused', 'completed', 'cancelled')),
  from_name text NOT NULL DEFAULT 'EVA' CHECK (char_length(btrim(from_name)) BETWEEN 1 AND 120),
  from_email text NOT NULL DEFAULT 'comunicacao@mail.yattatecnologia.com' CHECK (from_email = lower(btrim(from_email))),
  reply_to text,
  subject_template text NOT NULL CHECK (char_length(btrim(subject_template)) BETWEEN 1 AND 250),
  html_template text NOT NULL CHECK (char_length(btrim(html_template)) BETWEEN 1 AND 200000),
  text_template text,
  scheduled_at timestamptz,
  started_at timestamptz,
  completed_at timestamptz,
  rate_per_minute integer NOT NULL DEFAULT 60 CHECK (rate_per_minute BETWEEN 1 AND 600),
  error_message text,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS public.email_campaign_recipients (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  campaign_id uuid NOT NULL REFERENCES public.email_campaigns(id) ON DELETE CASCADE,
  email text NOT NULL CHECK (email = lower(btrim(email))),
  name text,
  phone text,
  ddd text,
  state text,
  macro_region text,
  custom_vars jsonb NOT NULL DEFAULT '{}'::jsonb,
  consent_source text,
  consented_at timestamptz,
  status text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'queued', 'accepted', 'delivered', 'bounced', 'complained', 'suppressed', 'failed', 'delivery_unknown', 'cancelled')),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (campaign_id, email)
);

CREATE TABLE IF NOT EXISTS public.email_subscriptions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  email text NOT NULL CHECK (email = lower(btrim(email))),
  topic text NOT NULL DEFAULT 'marketing' CHECK (char_length(btrim(topic)) BETWEEN 1 AND 80),
  status text NOT NULL DEFAULT 'subscribed' CHECK (status IN ('subscribed', 'unsubscribed', 'suppressed')),
  consent_source text,
  consented_at timestamptz,
  unsubscribed_at timestamptz,
  updated_at timestamptz NOT NULL DEFAULT now(),
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (user_id, email, topic)
);

CREATE TABLE IF NOT EXISTS public.email_suppressions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  email text NOT NULL CHECK (email = lower(btrim(email))),
  reason text NOT NULL CHECK (reason IN ('bounce', 'complaint', 'unsubscribe', 'manual')),
  provider_event_id text,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (user_id, email)
);

CREATE TABLE IF NOT EXISTS public.email_delivery_outbox (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  campaign_id uuid REFERENCES public.email_campaigns(id) ON DELETE SET NULL,
  recipient_id uuid REFERENCES public.email_campaign_recipients(id) ON DELETE SET NULL,
  category text NOT NULL CHECK (category IN ('marketing', 'transactional', 'test')),
  provider text NOT NULL DEFAULT 'resend' CHECK (provider = 'resend'),
  recipient_email text NOT NULL CHECK (recipient_email = lower(btrim(recipient_email))),
  subject text,
  html_content text,
  text_content text,
  status text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'sending', 'accepted', 'delivered', 'bounced', 'complained', 'suppressed', 'failed', 'delivery_unknown', 'cancelled')),
  idempotency_key text NOT NULL,
  unsubscribe_token_hash text,
  attempt_count integer NOT NULL DEFAULT 0 CHECK (attempt_count >= 0),
  next_attempt_at timestamptz DEFAULT now(),
  claimed_at timestamptz,
  claim_token uuid,
  provider_message_id text,
  provider_category text,
  provider_code text,
  last_error text,
  last_attempt_at timestamptz,
  accepted_at timestamptz,
  delivered_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (idempotency_key),
  UNIQUE (campaign_id, recipient_id)
);

CREATE TABLE IF NOT EXISTS public.email_delivery_events (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  outbox_id uuid NOT NULL REFERENCES public.email_delivery_outbox(id) ON DELETE CASCADE,
  provider_event_id text NOT NULL,
  event_type text NOT NULL CHECK (event_type IN ('email.sent', 'email.delivered', 'email.bounced', 'email.complained', 'email.opened', 'email.clicked', 'email.unsubscribed')),
  occurred_at timestamptz NOT NULL,
  received_at timestamptz NOT NULL DEFAULT now(),
  detail jsonb NOT NULL DEFAULT '{}'::jsonb,
  UNIQUE (provider_event_id)
);

CREATE INDEX IF NOT EXISTS idx_email_templates_user_updated
  ON public.email_templates (user_id, updated_at DESC);
CREATE INDEX IF NOT EXISTS idx_email_campaigns_user_created
  ON public.email_campaigns (user_id, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_email_campaign_recipients_campaign_status
  ON public.email_campaign_recipients (campaign_id, status, created_at);
CREATE INDEX IF NOT EXISTS idx_email_campaign_recipients_geography
  ON public.email_campaign_recipients (campaign_id, ddd, state, macro_region);
CREATE INDEX IF NOT EXISTS idx_email_subscriptions_user_email
  ON public.email_subscriptions (user_id, email, topic);
CREATE INDEX IF NOT EXISTS idx_email_suppressions_user_email
  ON public.email_suppressions (user_id, email);
CREATE INDEX IF NOT EXISTS idx_email_delivery_outbox_claim
  ON public.email_delivery_outbox (status, next_attempt_at, created_at)
  WHERE status IN ('pending', 'sending');
CREATE INDEX IF NOT EXISTS idx_email_delivery_outbox_campaign_status
  ON public.email_delivery_outbox (campaign_id, status, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_email_delivery_outbox_campaign_accepted
  ON public.email_delivery_outbox (campaign_id, accepted_at DESC)
  WHERE accepted_at IS NOT NULL;
CREATE INDEX IF NOT EXISTS idx_email_delivery_outbox_unsubscribe_hash
  ON public.email_delivery_outbox (unsubscribe_token_hash)
  WHERE unsubscribe_token_hash IS NOT NULL;
CREATE INDEX IF NOT EXISTS idx_email_delivery_events_outbox_occurred
  ON public.email_delivery_events (outbox_id, occurred_at DESC);

DROP TRIGGER IF EXISTS update_email_templates_updated_at ON public.email_templates;
CREATE TRIGGER update_email_templates_updated_at
  BEFORE UPDATE ON public.email_templates
  FOR EACH ROW EXECUTE FUNCTION public.update_updated_at_column();
DROP TRIGGER IF EXISTS update_email_campaigns_updated_at ON public.email_campaigns;
CREATE TRIGGER update_email_campaigns_updated_at
  BEFORE UPDATE ON public.email_campaigns
  FOR EACH ROW EXECUTE FUNCTION public.update_updated_at_column();
DROP TRIGGER IF EXISTS update_email_campaign_recipients_updated_at ON public.email_campaign_recipients;
CREATE TRIGGER update_email_campaign_recipients_updated_at
  BEFORE UPDATE ON public.email_campaign_recipients
  FOR EACH ROW EXECUTE FUNCTION public.update_updated_at_column();
DROP TRIGGER IF EXISTS update_email_subscriptions_updated_at ON public.email_subscriptions;
CREATE TRIGGER update_email_subscriptions_updated_at
  BEFORE UPDATE ON public.email_subscriptions
  FOR EACH ROW EXECUTE FUNCTION public.update_updated_at_column();
DROP TRIGGER IF EXISTS update_email_delivery_outbox_updated_at ON public.email_delivery_outbox;
CREATE TRIGGER update_email_delivery_outbox_updated_at
  BEFORE UPDATE ON public.email_delivery_outbox
  FOR EACH ROW EXECUTE FUNCTION public.update_updated_at_column();

ALTER TABLE public.email_templates ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.email_campaigns ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.email_campaign_recipients ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.email_subscriptions ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.email_suppressions ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.email_delivery_outbox ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.email_delivery_events ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON public.email_templates, public.email_campaigns, public.email_campaign_recipients,
  public.email_subscriptions, public.email_suppressions, public.email_delivery_outbox,
  public.email_delivery_events FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.email_templates, public.email_campaigns, public.email_campaign_recipients,
  public.email_subscriptions, public.email_suppressions, public.email_delivery_outbox,
  public.email_delivery_events TO authenticated;
GRANT ALL ON public.email_templates, public.email_campaigns, public.email_campaign_recipients,
  public.email_subscriptions, public.email_suppressions, public.email_delivery_outbox,
  public.email_delivery_events TO service_role;
GRANT USAGE, SELECT ON SEQUENCE public.email_delivery_events_id_seq TO service_role;

CREATE POLICY "Users read own email templates"
  ON public.email_templates FOR SELECT TO authenticated
  USING (user_id = (SELECT auth.uid()));
CREATE POLICY "Users read own email campaigns"
  ON public.email_campaigns FOR SELECT TO authenticated
  USING (user_id = (SELECT auth.uid()));
CREATE POLICY "Users read own email campaign recipients"
  ON public.email_campaign_recipients FOR SELECT TO authenticated
  USING (EXISTS (
    SELECT 1 FROM public.email_campaigns campaign
    WHERE campaign.id = email_campaign_recipients.campaign_id
      AND campaign.user_id = (SELECT auth.uid())
  ));
CREATE POLICY "Users read own email subscriptions"
  ON public.email_subscriptions FOR SELECT TO authenticated
  USING (user_id = (SELECT auth.uid()));
CREATE POLICY "Users read own email suppressions"
  ON public.email_suppressions FOR SELECT TO authenticated
  USING (user_id = (SELECT auth.uid()));
CREATE POLICY "Users read own email deliveries"
  ON public.email_delivery_outbox FOR SELECT TO authenticated
  USING (user_id = (SELECT auth.uid()));
CREATE POLICY "Users read own email delivery events"
  ON public.email_delivery_events FOR SELECT TO authenticated
  USING (EXISTS (
    SELECT 1 FROM public.email_delivery_outbox outbox
    WHERE outbox.id = email_delivery_events.outbox_id
      AND outbox.user_id = (SELECT auth.uid())
  ));

CREATE OR REPLACE FUNCTION public.start_email_campaign(p_campaign_id uuid)
RETURNS public.email_campaigns
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  campaign_row public.email_campaigns;
BEGIN
  SELECT * INTO campaign_row
  FROM public.email_campaigns
  WHERE id = p_campaign_id
  FOR UPDATE;

  IF campaign_row.id IS NULL OR campaign_row.user_id <> (SELECT auth.uid()) THEN
    RAISE EXCEPTION 'email campaign not found' USING ERRCODE = 'P0002';
  END IF;
  IF campaign_row.status IN ('completed', 'cancelled') THEN
    RAISE EXCEPTION 'email campaign cannot be restarted' USING ERRCODE = '22023';
  END IF;

  UPDATE public.email_campaign_recipients recipient
  SET status = 'suppressed'
  WHERE recipient.campaign_id = campaign_row.id
    AND campaign_row.category = 'marketing'
    AND (
      recipient.consented_at IS NULL
      OR recipient.consent_source IS NULL
      OR EXISTS (
        SELECT 1 FROM public.email_suppressions suppression
        WHERE suppression.user_id = campaign_row.user_id
          AND suppression.email = recipient.email
      )
      OR NOT EXISTS (
        SELECT 1 FROM public.email_subscriptions subscription
        WHERE subscription.user_id = campaign_row.user_id
          AND subscription.email = recipient.email
          AND subscription.topic = campaign_row.topic
          AND subscription.status = 'subscribed'
          AND subscription.consented_at IS NOT NULL
      )
    );

  INSERT INTO public.email_delivery_outbox (
    user_id, campaign_id, recipient_id, category, recipient_email, idempotency_key, next_attempt_at
  )
  SELECT
    campaign_row.user_id,
    campaign_row.id,
    recipient.id,
    campaign_row.category,
    recipient.email,
    'email:' || campaign_row.id::text || ':' || recipient.id::text,
    GREATEST(now(), COALESCE(campaign_row.scheduled_at, now()))
  FROM public.email_campaign_recipients recipient
  WHERE recipient.campaign_id = campaign_row.id
    AND recipient.status = 'pending'
    AND (
      campaign_row.category = 'transactional'
      OR (
        recipient.consented_at IS NOT NULL
        AND recipient.consent_source IS NOT NULL
        AND NOT EXISTS (
          SELECT 1 FROM public.email_suppressions suppression
          WHERE suppression.user_id = campaign_row.user_id
            AND suppression.email = recipient.email
        )
        AND EXISTS (
          SELECT 1 FROM public.email_subscriptions subscription
          WHERE subscription.user_id = campaign_row.user_id
            AND subscription.email = recipient.email
            AND subscription.topic = campaign_row.topic
            AND subscription.status = 'subscribed'
            AND subscription.consented_at IS NOT NULL
        )
      )
    )
  ON CONFLICT (campaign_id, recipient_id) DO NOTHING;

  WITH ordered AS (
    SELECT
      outbox.id,
      row_number() OVER (ORDER BY recipient.created_at, recipient.id) - 1 AS position
    FROM public.email_delivery_outbox outbox
    JOIN public.email_campaign_recipients recipient ON recipient.id = outbox.recipient_id
    WHERE outbox.campaign_id = campaign_row.id
      AND outbox.status = 'pending'
  )
  UPDATE public.email_delivery_outbox outbox
  SET next_attempt_at = GREATEST(now(), COALESCE(campaign_row.scheduled_at, now()))
    + ((ordered.position::numeric * 60) / campaign_row.rate_per_minute) * interval '1 second'
  FROM ordered
  WHERE outbox.id = ordered.id;

  UPDATE public.email_campaign_recipients recipient
  SET status = 'queued'
  WHERE recipient.campaign_id = campaign_row.id
    AND recipient.status = 'pending'
    AND EXISTS (
      SELECT 1 FROM public.email_delivery_outbox outbox
      WHERE outbox.recipient_id = recipient.id
    );

  UPDATE public.email_campaigns
  SET status = 'running',
      started_at = COALESCE(started_at, now()),
      completed_at = NULL,
      error_message = CASE
        WHEN NOT EXISTS (
          SELECT 1 FROM public.email_delivery_outbox outbox
          WHERE outbox.campaign_id = campaign_row.id
            AND outbox.status IN ('pending', 'sending')
        ) THEN 'Nenhum destinatário elegível possui consentimento ativo para esta campanha.'
        ELSE NULL
      END
  WHERE id = campaign_row.id
  RETURNING * INTO campaign_row;

  IF campaign_row.error_message IS NOT NULL THEN
    UPDATE public.email_campaigns
    SET status = 'paused'
    WHERE id = campaign_row.id
    RETURNING * INTO campaign_row;
  END IF;

  RETURN campaign_row;
END;
$$;
REVOKE ALL ON FUNCTION public.start_email_campaign(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.start_email_campaign(uuid) TO authenticated;

CREATE OR REPLACE FUNCTION public.control_email_campaign(
  p_campaign_id uuid,
  p_action text
)
RETURNS public.email_campaigns
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  campaign_row public.email_campaigns;
BEGIN
  IF p_action NOT IN ('pause', 'cancel') THEN
    RAISE EXCEPTION 'invalid email campaign action' USING ERRCODE = '22023';
  END IF;
  SELECT * INTO campaign_row FROM public.email_campaigns WHERE id = p_campaign_id FOR UPDATE;
  IF campaign_row.id IS NULL OR campaign_row.user_id <> (SELECT auth.uid()) THEN
    RAISE EXCEPTION 'email campaign not found' USING ERRCODE = 'P0002';
  END IF;

  IF p_action = 'pause' THEN
    UPDATE public.email_campaigns
    SET status = 'paused', error_message = NULL
    WHERE id = p_campaign_id AND status IN ('scheduled', 'running')
    RETURNING * INTO campaign_row;
  ELSE
    UPDATE public.email_delivery_outbox
    SET status = 'cancelled', next_attempt_at = NULL, claimed_at = NULL, claim_token = NULL,
        last_error = 'Cancelado pelo usuário'
    WHERE campaign_id = p_campaign_id AND status = 'pending';
    UPDATE public.email_campaign_recipients
    SET status = 'cancelled'
    WHERE campaign_id = p_campaign_id AND status IN ('pending', 'queued');
    UPDATE public.email_campaigns
    SET status = 'cancelled', completed_at = now(), error_message = 'Campanha cancelada pelo usuário.'
    WHERE id = p_campaign_id
    RETURNING * INTO campaign_row;
  END IF;

  IF campaign_row.id IS NULL THEN
    RAISE EXCEPTION 'email campaign cannot transition from its current status' USING ERRCODE = '22023';
  END IF;
  RETURN campaign_row;
END;
$$;
REVOKE ALL ON FUNCTION public.control_email_campaign(uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.control_email_campaign(uuid, text) TO authenticated;

CREATE OR REPLACE FUNCTION public.claim_email_delivery_outbox(
  p_limit integer,
  p_worker_id uuid
)
RETURNS SETOF public.email_delivery_outbox
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  IF p_limit < 1 OR p_limit > 50 THEN
    RAISE EXCEPTION 'invalid claim limit' USING ERRCODE = '22023';
  END IF;
  RETURN QUERY
  WITH candidates AS (
    SELECT outbox.id
    FROM public.email_delivery_outbox outbox
    LEFT JOIN public.email_campaigns campaign ON campaign.id = outbox.campaign_id
    WHERE (
      outbox.category = 'test' OR outbox.campaign_id IS NULL OR campaign.status = 'running'
    )
    AND (
      (outbox.status = 'pending' AND outbox.next_attempt_at <= now())
      OR (outbox.status = 'sending' AND outbox.claimed_at < now() - interval '10 minutes')
    )
    ORDER BY outbox.next_attempt_at, outbox.created_at
    FOR UPDATE OF outbox SKIP LOCKED
    LIMIT p_limit
  )
  UPDATE public.email_delivery_outbox outbox
  SET status = 'sending',
      claimed_at = now(),
      claim_token = p_worker_id,
      attempt_count = outbox.attempt_count + 1,
      last_attempt_at = now(),
      last_error = NULL
  FROM candidates
  WHERE outbox.id = candidates.id
  RETURNING outbox.*;
END;
$$;
REVOKE ALL ON FUNCTION public.claim_email_delivery_outbox(integer, uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.claim_email_delivery_outbox(integer, uuid) TO service_role;

CREATE OR REPLACE FUNCTION public.resolve_email_delivery(
  p_outbox_id uuid,
  p_resolution text
)
RETURNS public.email_delivery_outbox
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  result public.email_delivery_outbox;
BEGIN
  IF p_resolution NOT IN ('mark_accepted', 'retry', 'cancel') THEN
    RAISE EXCEPTION 'invalid email delivery resolution' USING ERRCODE = '22023';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM public.email_delivery_outbox outbox
    WHERE outbox.id = p_outbox_id AND outbox.user_id = (SELECT auth.uid())
  ) THEN
    RAISE EXCEPTION 'email delivery not found' USING ERRCODE = 'P0002';
  END IF;
  IF p_resolution = 'mark_accepted' THEN
    UPDATE public.email_delivery_outbox
    SET status = 'accepted', accepted_at = COALESCE(accepted_at, now()), claimed_at = NULL,
        claim_token = NULL, next_attempt_at = NULL, last_error = NULL
    WHERE id = p_outbox_id AND status = 'delivery_unknown'
    RETURNING * INTO result;
  ELSIF p_resolution = 'retry' THEN
    UPDATE public.email_delivery_outbox
    SET status = 'pending', claimed_at = NULL, claim_token = NULL, next_attempt_at = now(), last_error = NULL
    WHERE id = p_outbox_id AND status = 'delivery_unknown'
    RETURNING * INTO result;
  ELSE
    UPDATE public.email_delivery_outbox
    SET status = 'cancelled', claimed_at = NULL, claim_token = NULL, next_attempt_at = NULL,
        last_error = 'Cancelado pelo usuário'
    WHERE id = p_outbox_id AND status IN ('pending', 'sending', 'delivery_unknown', 'failed')
    RETURNING * INTO result;
  END IF;
  IF result.id IS NULL THEN
    RAISE EXCEPTION 'email delivery cannot be resolved from its current status' USING ERRCODE = '22023';
  END IF;
  RETURN result;
END;
$$;
REVOKE ALL ON FUNCTION public.resolve_email_delivery(uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.resolve_email_delivery(uuid, text) TO authenticated;

CREATE OR REPLACE FUNCTION public.get_email_campaign_overview()
RETURNS jsonb
LANGUAGE sql
STABLE
SECURITY INVOKER
SET search_path = public, pg_temp
AS $$
  WITH owned_campaigns AS (
    SELECT campaign.*
    FROM public.email_campaigns campaign
    WHERE campaign.user_id = (SELECT auth.uid())
  ), campaign_stats AS (
    SELECT
      outbox.campaign_id,
      count(*)::integer AS total,
      count(*) FILTER (WHERE outbox.status IN ('accepted', 'delivered'))::integer AS accepted,
      count(*) FILTER (WHERE outbox.status = 'delivered')::integer AS delivered,
      count(*) FILTER (WHERE outbox.status = 'bounced')::integer AS bounced,
      count(*) FILTER (WHERE outbox.status = 'complained')::integer AS complained,
      count(*) FILTER (WHERE outbox.status = 'suppressed')::integer AS suppressed,
      count(*) FILTER (WHERE outbox.status = 'delivery_unknown')::integer AS delivery_unknown
    FROM public.email_delivery_outbox outbox
    WHERE outbox.user_id = (SELECT auth.uid())
    GROUP BY outbox.campaign_id
  )
  SELECT jsonb_build_object(
    'templates', COALESCE((
      SELECT jsonb_agg(to_jsonb(template) ORDER BY template.updated_at DESC)
      FROM public.email_templates template
      WHERE template.user_id = (SELECT auth.uid())
    ), '[]'::jsonb),
    'campaigns', COALESCE((
      SELECT jsonb_agg(
        to_jsonb(campaign) || jsonb_build_object(
          'total_recipients', COALESCE(stats.total, 0),
          'accepted_count', COALESCE(stats.accepted, 0),
          'delivered_count', COALESCE(stats.delivered, 0),
          'bounced_count', COALESCE(stats.bounced, 0),
          'complained_count', COALESCE(stats.complained, 0),
          'suppressed_count', COALESCE(stats.suppressed, 0),
          'delivery_unknown_count', COALESCE(stats.delivery_unknown, 0)
        ) ORDER BY campaign.created_at DESC
      )
      FROM owned_campaigns campaign
      LEFT JOIN campaign_stats stats ON stats.campaign_id = campaign.id
    ), '[]'::jsonb),
    'subscriptions', COALESCE((
      SELECT jsonb_agg(to_jsonb(subscription) ORDER BY subscription.updated_at DESC)
      FROM (
        SELECT * FROM public.email_subscriptions
        WHERE user_id = (SELECT auth.uid())
        ORDER BY updated_at DESC
        LIMIT 100
      ) subscription
    ), '[]'::jsonb),
    'suppressions', COALESCE((
      SELECT jsonb_agg(to_jsonb(suppression) ORDER BY suppression.created_at DESC)
      FROM (
        SELECT * FROM public.email_suppressions
        WHERE user_id = (SELECT auth.uid())
        ORDER BY created_at DESC
        LIMIT 100
      ) suppression
    ), '[]'::jsonb)
  );
$$;
REVOKE ALL ON FUNCTION public.get_email_campaign_overview() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_email_campaign_overview() TO authenticated;

CREATE OR REPLACE FUNCTION public.get_email_operational_report(
  p_filters jsonb DEFAULT '{}'::jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_from timestamptz := COALESCE(NULLIF(p_filters ->> 'from', '')::timestamptz, date_trunc('month', now()));
  v_to timestamptz := COALESCE(NULLIF(p_filters ->> 'to', '')::timestamptz, now());
  v_campaign_id uuid := NULLIF(p_filters ->> 'campaign_id', '')::uuid;
  v_category text := NULLIF(lower(trim(COALESCE(p_filters ->> 'category', ''))), '');
  v_ddd text := NULLIF(regexp_replace(COALESCE(p_filters ->> 'ddd', ''), '\\D', '', 'g'), '');
  v_state text := NULLIF(upper(trim(COALESCE(p_filters ->> 'state', ''))), '');
  v_macro_region text := NULLIF(lower(trim(COALESCE(p_filters ->> 'macro_region', ''))), '');
  v_statuses jsonb := CASE WHEN jsonb_typeof(p_filters -> 'statuses') = 'array' THEN p_filters -> 'statuses' ELSE '[]'::jsonb END;
BEGIN
  IF (SELECT auth.uid()) IS NULL THEN
    RAISE EXCEPTION 'authentication required' USING ERRCODE = '42501';
  END IF;
  IF v_to < v_from THEN
    RAISE EXCEPTION 'report end must not precede report start' USING ERRCODE = '22007';
  END IF;
  IF v_category IS NOT NULL AND v_category NOT IN ('marketing', 'transactional') THEN
    RAISE EXCEPTION 'invalid email campaign category' USING ERRCODE = '22023';
  END IF;
  RETURN (
    WITH facts AS (
      SELECT
        outbox.id, outbox.campaign_id, campaign.name AS campaign_name, outbox.status,
        COALESCE(outbox.delivered_at, outbox.accepted_at, outbox.last_attempt_at, outbox.created_at) AS event_at,
        recipient.ddd, recipient.state, recipient.macro_region
      FROM public.email_delivery_outbox outbox
      JOIN public.email_campaigns campaign ON campaign.id = outbox.campaign_id
      LEFT JOIN public.email_campaign_recipients recipient ON recipient.id = outbox.recipient_id
      WHERE outbox.user_id = (SELECT auth.uid())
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
        count(*) FILTER (WHERE status = 'suppressed')::integer AS suppressed,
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
      ORDER BY day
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
      'summary', (SELECT jsonb_build_object(
        'total_contacts', total_contacts, 'prospected', prospected,
        'delivered', delivered, 'bounced', bounced, 'complained', complained,
        'suppressed', suppressed, 'delivery_unknown', delivery_unknown,
        'replies', 0, 'clinic_accounts', 0, 'reply_rate', 0, 'conversion_rate', 0
      ) FROM summary),
      'daily', COALESCE((SELECT jsonb_agg(to_jsonb(daily) ORDER BY date) FROM daily), '[]'::jsonb),
      'by_agent', '[]'::jsonb,
      'by_campaign', COALESCE((SELECT jsonb_agg(jsonb_build_object(
        'campaign_id', campaign_id, 'campaign_name', campaign_name, 'total_contacts', total_contacts,
        'prospected', prospected, 'errors', errors, 'delivery_unknown', delivery_unknown,
        'replies', 0, 'clinic_accounts', 0, 'reply_rate', 0, 'conversion_rate', 0
      ) ORDER BY campaign_name) FROM campaign_rows), '[]'::jsonb),
      'by_geography', COALESCE((SELECT jsonb_agg(jsonb_build_object(
        'ddd', ddd, 'state', state, 'macro_region', macro_region, 'total_contacts', total_contacts,
        'prospected', prospected, 'replies', 0, 'clinic_accounts', 0,
        'reply_rate', 0, 'conversion_rate', 0
      ) ORDER BY macro_region, state, ddd) FROM geography_rows), '[]'::jsonb),
      'filtered_records', COALESCE((SELECT jsonb_agg(jsonb_build_object(
        'campaign_name', campaign_name, 'agent_name', 'E-mail', 'device_name', NULL,
        'status', status, 'event_at', event_at, 'ddd', COALESCE(NULLIF(ddd, ''), 'Não identificado'),
        'state', COALESCE(state, 'Não identificado'), 'macro_region', COALESCE(macro_region, 'Não identificado')
      ) ORDER BY event_at DESC) FROM (SELECT * FROM facts ORDER BY event_at DESC LIMIT 10000) records), '[]'::jsonb),
      'records_truncated', (SELECT count(*) > 10000 FROM facts),
      'filter_options', jsonb_build_object(
        'campaigns', COALESCE((SELECT jsonb_agg(jsonb_build_object('id', id, 'name', name) ORDER BY name)
          FROM public.email_campaigns WHERE user_id = (SELECT auth.uid())), '[]'::jsonb),
        'agents', '[]'::jsonb, 'devices', '[]'::jsonb,
        'statuses', jsonb_build_array('pending', 'sending', 'accepted', 'delivered', 'bounced', 'complained', 'suppressed', 'failed', 'delivery_unknown', 'cancelled'),
        'ddds', COALESCE((SELECT jsonb_agg(ddd ORDER BY ddd) FROM (SELECT DISTINCT ddd FROM facts WHERE ddd IS NOT NULL AND ddd <> '') opts), '[]'::jsonb),
        'states', COALESCE((SELECT jsonb_agg(state ORDER BY state) FROM (SELECT DISTINCT state FROM facts WHERE state IS NOT NULL) opts), '[]'::jsonb),
        'macro_regions', COALESCE((SELECT jsonb_agg(macro_region ORDER BY macro_region) FROM (SELECT DISTINCT macro_region FROM facts WHERE macro_region IS NOT NULL) opts), '[]'::jsonb)
      )
    )
  );
END;
$$;
REVOKE ALL ON FUNCTION public.get_email_operational_report(jsonb) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.get_email_operational_report(jsonb) TO authenticated;
