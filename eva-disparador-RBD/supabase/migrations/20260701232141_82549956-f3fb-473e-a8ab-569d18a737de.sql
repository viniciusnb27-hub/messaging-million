
-- =============== activity_templates (global catalog) ===============
CREATE TABLE public.activity_templates (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  title text NOT NULL,
  icon text NOT NULL DEFAULT 'CheckCircle2',
  position integer NOT NULL DEFAULT 0,
  is_active boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

GRANT SELECT ON public.activity_templates TO authenticated;
GRANT ALL ON public.activity_templates TO service_role;

ALTER TABLE public.activity_templates ENABLE ROW LEVEL SECURITY;

CREATE POLICY "Anyone authenticated can view activity templates"
  ON public.activity_templates FOR SELECT TO authenticated USING (true);

CREATE POLICY "Only admins can insert activity templates"
  ON public.activity_templates FOR INSERT TO authenticated
  WITH CHECK (private.has_role(auth.uid(), 'admin'::app_role));

CREATE POLICY "Only admins can update activity templates"
  ON public.activity_templates FOR UPDATE TO authenticated
  USING (private.has_role(auth.uid(), 'admin'::app_role))
  WITH CHECK (private.has_role(auth.uid(), 'admin'::app_role));

CREATE POLICY "Only admins can delete activity templates"
  ON public.activity_templates FOR DELETE TO authenticated
  USING (private.has_role(auth.uid(), 'admin'::app_role));

CREATE TRIGGER activity_templates_updated_at
  BEFORE UPDATE ON public.activity_templates
  FOR EACH ROW EXECUTE FUNCTION public.update_updated_at_column();

-- Seed defaults
INSERT INTO public.activity_templates (title, icon, position) VALUES
  ('Fazer follow-up',                'Repeat',       10),
  ('Ligar para o lead',              'Phone',        20),
  ('Enviar mensagem no WhatsApp',    'MessageCircle',30),
  ('Enviar proposta por e-mail',     'Mail',         40),
  ('Agendar reunião',                'CalendarClock',50),
  ('Registrar resultado',            'ClipboardCheck',60);

-- =============== lead_tasks ===============
CREATE TABLE public.lead_tasks (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  lead_id uuid NOT NULL REFERENCES public.crm_leads(id) ON DELETE CASCADE,
  template_id uuid REFERENCES public.activity_templates(id) ON DELETE SET NULL,
  title text NOT NULL,
  icon text NOT NULL DEFAULT 'CheckCircle2',
  due_date date,
  done boolean NOT NULL DEFAULT false,
  done_by uuid,
  done_at timestamptz,
  created_by uuid,
  position integer NOT NULL DEFAULT 0,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE UNIQUE INDEX lead_tasks_unique_template
  ON public.lead_tasks(lead_id, template_id)
  WHERE template_id IS NOT NULL;

CREATE INDEX lead_tasks_lead_id_idx ON public.lead_tasks(lead_id);

GRANT SELECT, INSERT, UPDATE, DELETE ON public.lead_tasks TO authenticated;
GRANT ALL ON public.lead_tasks TO service_role;

ALTER TABLE public.lead_tasks ENABLE ROW LEVEL SECURITY;

-- Helper: user has access to a given lead (admin OR owning seller)
CREATE OR REPLACE FUNCTION private.user_can_access_lead(_user_id uuid, _lead_id uuid)
RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public, private
AS $$
  SELECT
    private.has_role(_user_id, 'admin'::app_role)
    OR EXISTS (
      SELECT 1 FROM public.crm_leads l
      WHERE l.id = _lead_id
        AND private.has_role(_user_id, 'seller'::app_role)
        AND l.assigned_seller_id = _user_id
    );
$$;

CREATE POLICY "Users manage tasks of accessible leads"
  ON public.lead_tasks FOR ALL TO authenticated
  USING (private.user_can_access_lead(auth.uid(), lead_id))
  WITH CHECK (private.user_can_access_lead(auth.uid(), lead_id));

CREATE TRIGGER lead_tasks_updated_at
  BEFORE UPDATE ON public.lead_tasks
  FOR EACH ROW EXECUTE FUNCTION public.update_updated_at_column();

-- =============== RPC: ensure_lead_tasks ===============
CREATE OR REPLACE FUNCTION public.ensure_lead_tasks(_lead_id uuid)
RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
BEGIN
  INSERT INTO public.lead_tasks (lead_id, template_id, title, icon, position)
  SELECT _lead_id, t.id, t.title, t.icon, t.position
  FROM public.activity_templates t
  WHERE t.is_active = true
  ON CONFLICT (lead_id, template_id) WHERE template_id IS NOT NULL DO NOTHING;
END;
$$;

GRANT EXECUTE ON FUNCTION public.ensure_lead_tasks(uuid) TO authenticated;
