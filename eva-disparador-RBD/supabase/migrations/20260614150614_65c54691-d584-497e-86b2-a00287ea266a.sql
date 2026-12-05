DROP POLICY "Admins manage pipelines" ON public.pipelines;
CREATE POLICY "Admins manage pipelines" ON public.pipelines FOR ALL TO authenticated
  USING (private.has_role(auth.uid(), 'admin'))
  WITH CHECK (private.has_role(auth.uid(), 'admin'));

ALTER TABLE public.pipeline_stages ADD CONSTRAINT pipeline_stages_pipeline_id_id_key UNIQUE (pipeline_id, id);
ALTER TABLE public.crm_leads DROP CONSTRAINT crm_leads_stage_id_fkey;
ALTER TABLE public.crm_leads ADD CONSTRAINT crm_leads_pipeline_stage_fkey
  FOREIGN KEY (pipeline_id, stage_id) REFERENCES public.pipeline_stages(pipeline_id, id) ON DELETE RESTRICT;

CREATE OR REPLACE FUNCTION private.assign_crm_lead_round_robin()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, private
AS $$
DECLARE
  seller_count integer;
  next_index integer;
  next_seller uuid;
BEGIN
  IF NEW.assigned_seller_id IS NOT NULL THEN RETURN NEW; END IF;

  SELECT count(*) INTO seller_count
  FROM public.pipeline_sellers
  WHERE pipeline_id = NEW.pipeline_id;
  IF seller_count = 0 THEN RETURN NEW; END IF;

  INSERT INTO public.pipeline_rr_state (pipeline_id, last_index)
  VALUES (NEW.pipeline_id, -1)
  ON CONFLICT (pipeline_id) DO NOTHING;

  SELECT (last_index + 1) % seller_count INTO next_index
  FROM public.pipeline_rr_state
  WHERE pipeline_id = NEW.pipeline_id
  FOR UPDATE;

  SELECT seller_id INTO next_seller
  FROM public.pipeline_sellers
  WHERE pipeline_id = NEW.pipeline_id
  ORDER BY position, seller_id
  OFFSET next_index LIMIT 1;

  NEW.assigned_seller_id := next_seller;
  UPDATE public.pipeline_rr_state SET last_index = next_index WHERE pipeline_id = NEW.pipeline_id;
  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION private.assign_crm_lead_round_robin() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION private.assign_crm_lead_round_robin() TO service_role;

CREATE TRIGGER assign_crm_lead_round_robin
BEFORE INSERT ON public.crm_leads
FOR EACH ROW EXECUTE FUNCTION private.assign_crm_lead_round_robin();