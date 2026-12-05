ALTER TABLE public.agents
  ADD COLUMN crm_enabled boolean NOT NULL DEFAULT false,
  ADD COLUMN crm_pipeline_id uuid NULL REFERENCES public.pipelines(id) ON DELETE SET NULL,
  ADD COLUMN crm_default_stage_id uuid NULL REFERENCES public.pipeline_stages(id) ON DELETE SET NULL,
  ADD COLUMN crm_assignment text NOT NULL DEFAULT 'round_robin';

ALTER TABLE public.agents ADD CONSTRAINT agents_crm_assignment_check
  CHECK (crm_assignment IN ('round_robin', 'unassigned'));

DROP TRIGGER IF EXISTS assign_crm_lead_round_robin ON public.crm_leads;
DROP FUNCTION IF EXISTS private.assign_crm_lead_round_robin();

CREATE OR REPLACE FUNCTION public.create_crm_lead_for_transfer(_conversation_id uuid)
RETURNS public.crm_leads
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, private
AS $$
DECLARE
  _conversation public.conversations;
  _agent public.agents;
  _existing public.crm_leads;
  _stage_id uuid;
  _seller_id uuid;
  _seller_count integer;
  _next_index integer;
  _position integer;
  _created public.crm_leads;
BEGIN
  SELECT * INTO _existing FROM public.crm_leads WHERE conversation_id = _conversation_id;
  IF FOUND THEN RETURN _existing; END IF;

  SELECT * INTO _conversation FROM public.conversations WHERE id = _conversation_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Conversation not found'; END IF;

  SELECT * INTO _agent FROM public.agents WHERE id = _conversation.agent_id;
  IF NOT FOUND OR NOT _agent.crm_enabled OR _agent.crm_pipeline_id IS NULL THEN RETURN NULL; END IF;

  PERFORM pg_advisory_xact_lock(hashtextextended(_agent.crm_pipeline_id::text, 0));

  SELECT * INTO _existing FROM public.crm_leads WHERE conversation_id = _conversation_id;
  IF FOUND THEN RETURN _existing; END IF;

  IF _agent.crm_default_stage_id IS NOT NULL AND EXISTS (
    SELECT 1 FROM public.pipeline_stages
    WHERE id = _agent.crm_default_stage_id AND pipeline_id = _agent.crm_pipeline_id
  ) THEN
    _stage_id := _agent.crm_default_stage_id;
  ELSE
    SELECT id INTO _stage_id FROM public.pipeline_stages
    WHERE pipeline_id = _agent.crm_pipeline_id
    ORDER BY position, id LIMIT 1;
  END IF;
  IF _stage_id IS NULL THEN RAISE EXCEPTION 'CRM pipeline has no stages'; END IF;

  IF _agent.crm_assignment = 'round_robin' THEN
    SELECT count(*) INTO _seller_count FROM public.pipeline_sellers
    WHERE pipeline_id = _agent.crm_pipeline_id;
    IF _seller_count > 0 THEN
      INSERT INTO public.pipeline_rr_state (pipeline_id, last_index)
      VALUES (_agent.crm_pipeline_id, -1)
      ON CONFLICT (pipeline_id) DO NOTHING;

      SELECT (last_index + 1) % _seller_count INTO _next_index
      FROM public.pipeline_rr_state
      WHERE pipeline_id = _agent.crm_pipeline_id
      FOR UPDATE;

      SELECT seller_id INTO _seller_id FROM public.pipeline_sellers
      WHERE pipeline_id = _agent.crm_pipeline_id
      ORDER BY position, seller_id OFFSET _next_index LIMIT 1;

      UPDATE public.pipeline_rr_state SET last_index = _next_index
      WHERE pipeline_id = _agent.crm_pipeline_id;
    END IF;
  END IF;

  SELECT COALESCE(max(position), -1) + 1 INTO _position FROM public.crm_leads
  WHERE pipeline_id = _agent.crm_pipeline_id AND stage_id = _stage_id;

  INSERT INTO public.crm_leads (
    pipeline_id, stage_id, conversation_id, contact_name, contact_number,
    assigned_seller_id, position
  ) VALUES (
    _agent.crm_pipeline_id, _stage_id, _conversation.id,
    COALESCE(NULLIF(_conversation.contact_name, ''), _conversation.contact_number),
    _conversation.contact_number, _seller_id, _position
  )
  ON CONFLICT (conversation_id) DO UPDATE SET conversation_id = EXCLUDED.conversation_id
  RETURNING * INTO _created;

  RETURN _created;
END;
$$;
REVOKE ALL ON FUNCTION public.create_crm_lead_for_transfer(uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.create_crm_lead_for_transfer(uuid) TO service_role;

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_publication_tables
    WHERE pubname = 'supabase_realtime' AND schemaname = 'public' AND tablename = 'crm_leads'
  ) THEN
    ALTER PUBLICATION supabase_realtime ADD TABLE public.crm_leads;
  END IF;
END $$;