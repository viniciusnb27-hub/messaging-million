
CREATE OR REPLACE FUNCTION public.ensure_lead_tasks(_lead_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = public
AS $$
BEGIN
  INSERT INTO public.lead_tasks (lead_id, template_id, title, icon, position)
  SELECT _lead_id, t.id, t.title, t.icon, t.position
  FROM public.activity_templates t
  WHERE t.is_active = true
  ON CONFLICT (lead_id, template_id) WHERE template_id IS NOT NULL DO NOTHING;
END;
$$;
