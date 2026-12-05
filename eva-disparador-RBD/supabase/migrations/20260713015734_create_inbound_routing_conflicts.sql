CREATE TABLE public.inbound_routing_conflicts (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  device_id uuid NOT NULL REFERENCES public.devices(id) ON DELETE CASCADE,
  external_message_id text NOT NULL,
  instance_name text,
  contact_number text NOT NULL,
  contact_name text,
  content text,
  media_url text,
  media_type public.media_type,
  status text NOT NULL DEFAULT 'unresolved'
    CHECK (status IN ('unresolved', 'resolved', 'discarded')),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (device_id, external_message_id)
);

ALTER TABLE public.inbound_routing_conflicts ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.inbound_routing_conflicts FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.inbound_routing_conflicts TO authenticated;
GRANT ALL ON public.inbound_routing_conflicts TO service_role;

CREATE POLICY "Users read routing conflicts for accessible devices"
ON public.inbound_routing_conflicts
FOR SELECT TO authenticated
USING (private.user_can_access_device((select auth.uid()), device_id));

CREATE INDEX idx_inbound_routing_conflicts_unresolved
  ON public.inbound_routing_conflicts (created_at, id)
  WHERE status = 'unresolved';

CREATE OR REPLACE FUNCTION public.enqueue_inbound_routing_conflict(
  p_device_id uuid,
  p_external_message_id text,
  p_instance_name text,
  p_contact_number text,
  p_contact_name text,
  p_content text,
  p_media_url text,
  p_media_type public.media_type
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  conflict_id uuid;
BEGIN
  IF p_external_message_id IS NULL OR btrim(p_external_message_id) = '' THEN
    RAISE EXCEPTION 'External message id is required';
  END IF;

  INSERT INTO public.inbound_routing_conflicts (
    device_id,
    external_message_id,
    instance_name,
    contact_number,
    contact_name,
    content,
    media_url,
    media_type
  ) VALUES (
    p_device_id,
    p_external_message_id,
    p_instance_name,
    p_contact_number,
    p_contact_name,
    p_content,
    p_media_url,
    p_media_type
  )
  ON CONFLICT (device_id, external_message_id) DO UPDATE
  SET updated_at = now()
  RETURNING id INTO conflict_id;

  RETURN conflict_id;
END;
$$;

REVOKE ALL ON FUNCTION public.enqueue_inbound_routing_conflict(
  uuid, text, text, text, text, text, text, public.media_type
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.enqueue_inbound_routing_conflict(
  uuid, text, text, text, text, text, text, public.media_type
) TO service_role;

CREATE OR REPLACE FUNCTION public.start_blast_campaign(p_campaign_id uuid)
RETURNS public.blast_campaigns
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  campaign_row public.blast_campaigns;
BEGIN
  SELECT * INTO campaign_row
  FROM public.blast_campaigns
  WHERE id = p_campaign_id
  FOR UPDATE;

  IF campaign_row.id IS NULL
    OR campaign_row.user_id <> (select auth.uid()) THEN
    RAISE EXCEPTION 'Campaign not found';
  END IF;

  IF campaign_row.status = 'completed' THEN
    RAISE EXCEPTION 'Completed campaigns cannot be restarted';
  END IF;

  IF campaign_row.error_message LIKE 'Cancelamento em andamento%' THEN
    RAISE EXCEPTION 'Campaign cancellation is still in progress';
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.blast_contacts
    WHERE campaign_id = p_campaign_id
      AND status = 'delivery_unknown'
  ) THEN
    RAISE EXCEPTION 'Resolve unknown deliveries before restarting the campaign';
  END IF;

  WITH ordered_contacts AS (
    SELECT contact.id,
      row_number() OVER (ORDER BY contact.next_attempt_at NULLS FIRST, contact.id) - 1 AS position
    FROM public.blast_contacts contact
    WHERE contact.campaign_id = p_campaign_id
      AND contact.status = 'pending'
  )
  UPDATE public.blast_contacts contact
  SET next_attempt_at = GREATEST(now(), COALESCE(campaign_row.scheduled_at, now()))
        + make_interval(
          secs => ordered_contacts.position::integer * GREATEST(campaign_row.interval_seconds, 5)
        ),
      claimed_at = NULL,
      claim_token = NULL,
      error_message = NULL
  FROM ordered_contacts
  WHERE contact.id = ordered_contacts.id;

  UPDATE public.blast_campaigns
  SET status = 'running',
      started_at = COALESCE(started_at, now()),
      completed_at = NULL,
      error_message = NULL
  WHERE id = p_campaign_id
  RETURNING * INTO campaign_row;

  RETURN campaign_row;
END;
$$;

REVOKE ALL ON FUNCTION public.start_blast_campaign(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.start_blast_campaign(uuid) TO authenticated;

CREATE OR REPLACE FUNCTION public.control_blast_campaign(
  p_campaign_id uuid,
  p_action text
)
RETURNS public.blast_campaigns
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  campaign_row public.blast_campaigns;
BEGIN
  IF p_action NOT IN ('pause', 'cancel') THEN
    RAISE EXCEPTION 'Invalid campaign action';
  END IF;

  SELECT * INTO campaign_row
  FROM public.blast_campaigns
  WHERE id = p_campaign_id
  FOR UPDATE;

  IF campaign_row.id IS NULL
    OR campaign_row.user_id <> (select auth.uid()) THEN
    RAISE EXCEPTION 'Campaign not found';
  END IF;

  IF p_action = 'pause' THEN
    UPDATE public.blast_campaigns
    SET status = 'paused',
        error_message = NULL
    WHERE id = p_campaign_id
      AND status = 'running'
    RETURNING * INTO campaign_row;
  ELSE
    UPDATE public.blast_contacts
    SET status = 'cancelled',
        next_attempt_at = NULL,
        claimed_at = NULL,
        claim_token = NULL,
        error_message = 'Cancelado pelo usuário'
    WHERE campaign_id = p_campaign_id
      AND status = 'pending';

    UPDATE public.blast_contacts
    SET metadata = jsonb_set(
          COALESCE(metadata, '{}'::jsonb),
          '{cancel_requested}',
          'true'::jsonb,
          true
        )
    WHERE campaign_id = p_campaign_id
      AND status = 'processing';

    IF EXISTS (
      SELECT 1 FROM public.blast_contacts
      WHERE campaign_id = p_campaign_id
        AND status = 'processing'
    ) THEN
      UPDATE public.blast_campaigns
      SET status = 'paused',
          completed_at = NULL,
          error_message = 'Cancelamento em andamento; envios já iniciados podem ser concluídos.'
      WHERE id = p_campaign_id
        AND status IN ('pending', 'running', 'paused', 'error')
      RETURNING * INTO campaign_row;
    ELSE
      UPDATE public.blast_campaigns
      SET status = 'completed',
          completed_at = now(),
          error_message = 'Campanha cancelada pelo usuário.'
      WHERE id = p_campaign_id
        AND status IN ('pending', 'running', 'paused', 'error')
      RETURNING * INTO campaign_row;
    END IF;
  END IF;

  IF campaign_row.id IS NULL THEN
    RAISE EXCEPTION 'Campaign cannot transition from its current status';
  END IF;

  RETURN campaign_row;
END;
$$;

REVOKE ALL ON FUNCTION public.control_blast_campaign(uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.control_blast_campaign(uuid, text) TO authenticated;

CREATE OR REPLACE FUNCTION public.resolve_blast_contact(
  p_contact_id uuid,
  p_resolution text
)
RETURNS public.blast_contacts
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  resolved public.blast_contacts;
  resolved_campaign_id uuid;
BEGIN
  IF (select auth.uid()) IS NULL THEN
    RAISE EXCEPTION 'Authentication required';
  END IF;
  IF p_resolution NOT IN ('mark_sent', 'retry', 'cancel') THEN
    RAISE EXCEPTION 'Invalid resolution';
  END IF;

  SELECT contact.campaign_id INTO resolved_campaign_id
  FROM public.blast_contacts contact
  JOIN public.blast_campaigns campaign ON campaign.id = contact.campaign_id
  WHERE contact.id = p_contact_id
    AND campaign.user_id = (select auth.uid());
  IF resolved_campaign_id IS NULL THEN
    RAISE EXCEPTION 'Contact not found';
  END IF;

  IF p_resolution = 'mark_sent' THEN
    UPDATE public.blast_contacts
    SET status = 'sent',
        sent_at = COALESCE(sent_at, now()),
        claimed_at = NULL,
        claim_token = NULL,
        next_attempt_at = NULL,
        error_message = NULL
    WHERE id = p_contact_id
      AND status = 'delivery_unknown'
    RETURNING * INTO resolved;
  ELSIF p_resolution = 'retry' THEN
    UPDATE public.blast_contacts
    SET status = 'pending',
        sent_at = NULL,
        claimed_at = NULL,
        claim_token = NULL,
        next_attempt_at = now(),
        error_message = NULL
    WHERE id = p_contact_id
      AND status = 'delivery_unknown'
      AND COALESCE(metadata ->> 'cancel_requested', 'false') <> 'true'
    RETURNING * INTO resolved;
  ELSE
    UPDATE public.blast_contacts
    SET status = 'cancelled',
        sent_at = NULL,
        claimed_at = NULL,
        claim_token = NULL,
        next_attempt_at = NULL,
        error_message = 'Cancelado pelo usuário'
    WHERE id = p_contact_id
      AND status IN ('pending', 'processing', 'delivery_unknown', 'error')
    RETURNING * INTO resolved;
  END IF;

  IF resolved.id IS NULL THEN
    RAISE EXCEPTION 'Contact cannot be resolved from its current status';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM public.blast_contacts
    WHERE campaign_id = resolved_campaign_id
      AND status IN ('pending', 'processing', 'delivery_unknown')
  ) THEN
    UPDATE public.blast_campaigns
    SET status = 'completed',
        completed_at = now(),
        error_message = NULL
    WHERE id = resolved_campaign_id;
  END IF;

  RETURN resolved;
END;
$$;

REVOKE ALL ON FUNCTION public.resolve_blast_contact(uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.resolve_blast_contact(uuid, text) TO authenticated;
