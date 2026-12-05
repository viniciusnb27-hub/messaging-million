CREATE TABLE public.pipelines (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  name text NOT NULL,
  owner_id uuid NOT NULL,
  position integer NOT NULL DEFAULT 0,
  created_at timestamptz NOT NULL DEFAULT now()
);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.pipelines TO authenticated;
GRANT ALL ON public.pipelines TO service_role;
ALTER TABLE public.pipelines ENABLE ROW LEVEL SECURITY;

CREATE TABLE public.pipeline_stages (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  pipeline_id uuid NOT NULL REFERENCES public.pipelines(id) ON DELETE CASCADE,
  name text NOT NULL,
  position integer NOT NULL DEFAULT 0,
  color text NOT NULL DEFAULT 'slate'
);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.pipeline_stages TO authenticated;
GRANT ALL ON public.pipeline_stages TO service_role;
ALTER TABLE public.pipeline_stages ENABLE ROW LEVEL SECURITY;

CREATE TABLE public.pipeline_sellers (
  pipeline_id uuid NOT NULL REFERENCES public.pipelines(id) ON DELETE CASCADE,
  seller_id uuid NOT NULL,
  position integer NOT NULL DEFAULT 0,
  PRIMARY KEY (pipeline_id, seller_id)
);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.pipeline_sellers TO authenticated;
GRANT ALL ON public.pipeline_sellers TO service_role;
ALTER TABLE public.pipeline_sellers ENABLE ROW LEVEL SECURITY;

CREATE TABLE public.crm_leads (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  pipeline_id uuid NOT NULL REFERENCES public.pipelines(id) ON DELETE CASCADE,
  stage_id uuid NOT NULL REFERENCES public.pipeline_stages(id) ON DELETE RESTRICT,
  conversation_id uuid REFERENCES public.conversations(id) ON DELETE SET NULL,
  contact_name text NOT NULL,
  contact_number text NOT NULL,
  assigned_seller_id uuid,
  value numeric(14,2),
  notes text NOT NULL DEFAULT '',
  position integer NOT NULL DEFAULT 0,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (conversation_id)
);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.crm_leads TO authenticated;
GRANT ALL ON public.crm_leads TO service_role;
ALTER TABLE public.crm_leads ENABLE ROW LEVEL SECURITY;
CREATE INDEX crm_leads_pipeline_stage_position_idx ON public.crm_leads (pipeline_id, stage_id, position);
CREATE INDEX crm_leads_assigned_seller_idx ON public.crm_leads (assigned_seller_id);
CREATE INDEX crm_leads_conversation_idx ON public.crm_leads (conversation_id);
CREATE TRIGGER update_crm_leads_updated_at BEFORE UPDATE ON public.crm_leads FOR EACH ROW EXECUTE FUNCTION public.update_updated_at_column();

CREATE TABLE public.pipeline_rr_state (
  pipeline_id uuid PRIMARY KEY REFERENCES public.pipelines(id) ON DELETE CASCADE,
  last_index integer NOT NULL DEFAULT -1
);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.pipeline_rr_state TO authenticated;
GRANT ALL ON public.pipeline_rr_state TO service_role;
ALTER TABLE public.pipeline_rr_state ENABLE ROW LEVEL SECURITY;

CREATE OR REPLACE FUNCTION private.can_access_pipeline(_user uuid, _pipeline uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public, private
AS $$
  SELECT private.has_role(_user, 'admin'::public.app_role)
    OR EXISTS (
      SELECT 1 FROM public.pipeline_sellers ps
      WHERE ps.pipeline_id = _pipeline AND ps.seller_id = _user
    )
$$;
REVOKE ALL ON FUNCTION private.can_access_pipeline(uuid, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION private.can_access_pipeline(uuid, uuid) TO authenticated, service_role;

CREATE OR REPLACE FUNCTION private.can_access_crm_conversation(_user uuid, _conversation uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public, private
AS $$
  SELECT private.has_role(_user, 'admin'::public.app_role)
    OR EXISTS (
      SELECT 1 FROM public.crm_leads cl
      WHERE cl.conversation_id = _conversation
        AND cl.assigned_seller_id = _user
    )
$$;
REVOKE ALL ON FUNCTION private.can_access_crm_conversation(uuid, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION private.can_access_crm_conversation(uuid, uuid) TO authenticated, service_role;

CREATE POLICY "Admins manage pipelines" ON public.pipelines FOR ALL TO authenticated
  USING (private.has_role(auth.uid(), 'admin'))
  WITH CHECK (private.has_role(auth.uid(), 'admin') AND owner_id = auth.uid());
CREATE POLICY "Sellers view assigned pipelines" ON public.pipelines FOR SELECT TO authenticated
  USING (EXISTS (SELECT 1 FROM public.pipeline_sellers ps WHERE ps.pipeline_id = id AND ps.seller_id = auth.uid()));

CREATE POLICY "Admins manage pipeline stages" ON public.pipeline_stages FOR ALL TO authenticated
  USING (private.has_role(auth.uid(), 'admin'))
  WITH CHECK (private.has_role(auth.uid(), 'admin'));
CREATE POLICY "Members view pipeline stages" ON public.pipeline_stages FOR SELECT TO authenticated
  USING (private.can_access_pipeline(auth.uid(), pipeline_id));

CREATE POLICY "Admins manage pipeline sellers" ON public.pipeline_sellers FOR ALL TO authenticated
  USING (private.has_role(auth.uid(), 'admin'))
  WITH CHECK (private.has_role(auth.uid(), 'admin'));
CREATE POLICY "Sellers view own pipeline memberships" ON public.pipeline_sellers FOR SELECT TO authenticated
  USING (seller_id = auth.uid());

CREATE POLICY "Admins manage CRM leads" ON public.crm_leads FOR ALL TO authenticated
  USING (private.has_role(auth.uid(), 'admin'))
  WITH CHECK (private.has_role(auth.uid(), 'admin'));
CREATE POLICY "Sellers view own CRM leads" ON public.crm_leads FOR SELECT TO authenticated
  USING (private.has_role(auth.uid(), 'seller') AND assigned_seller_id = auth.uid());
CREATE POLICY "Sellers insert own CRM leads" ON public.crm_leads FOR INSERT TO authenticated
  WITH CHECK (private.has_role(auth.uid(), 'seller') AND assigned_seller_id = auth.uid() AND private.can_access_pipeline(auth.uid(), pipeline_id));
CREATE POLICY "Sellers update own CRM leads" ON public.crm_leads FOR UPDATE TO authenticated
  USING (private.has_role(auth.uid(), 'seller') AND assigned_seller_id = auth.uid())
  WITH CHECK (private.has_role(auth.uid(), 'seller') AND assigned_seller_id = auth.uid() AND private.can_access_pipeline(auth.uid(), pipeline_id));
CREATE POLICY "Sellers delete own CRM leads" ON public.crm_leads FOR DELETE TO authenticated
  USING (private.has_role(auth.uid(), 'seller') AND assigned_seller_id = auth.uid());

CREATE POLICY "Admins manage round robin state" ON public.pipeline_rr_state FOR ALL TO authenticated
  USING (private.has_role(auth.uid(), 'admin'))
  WITH CHECK (private.has_role(auth.uid(), 'admin'));

ALTER POLICY "Users select conversations" ON public.conversations
  USING (
    private.has_role(auth.uid(), 'admin')
    OR private.can_access_crm_conversation(auth.uid(), id)
    OR EXISTS (SELECT 1 FROM public.agents WHERE agents.id = conversations.agent_id AND agents.user_id = auth.uid())
    OR (device_id IS NOT NULL AND private.user_can_access_device(auth.uid(), device_id))
  );
ALTER POLICY "Users update conversations" ON public.conversations
  USING (
    private.has_role(auth.uid(), 'admin')
    OR private.can_access_crm_conversation(auth.uid(), id)
    OR EXISTS (SELECT 1 FROM public.agents WHERE agents.id = conversations.agent_id AND agents.user_id = auth.uid())
    OR (device_id IS NOT NULL AND private.user_can_access_device(auth.uid(), device_id))
  )
  WITH CHECK (
    private.has_role(auth.uid(), 'admin')
    OR private.can_access_crm_conversation(auth.uid(), id)
    OR EXISTS (SELECT 1 FROM public.agents WHERE agents.id = conversations.agent_id AND agents.user_id = auth.uid())
    OR (device_id IS NOT NULL AND private.user_can_access_device(auth.uid(), device_id))
  );
ALTER POLICY "Users select messages" ON public.messages
  USING (
    private.has_role(auth.uid(), 'admin')
    OR private.can_access_crm_conversation(auth.uid(), conversation_id)
    OR EXISTS (SELECT 1 FROM public.conversations c JOIN public.agents a ON a.id = c.agent_id WHERE c.id = messages.conversation_id AND a.user_id = auth.uid())
    OR EXISTS (SELECT 1 FROM public.conversations c WHERE c.id = messages.conversation_id AND c.device_id IS NOT NULL AND private.user_can_access_device(auth.uid(), c.device_id))
  );
ALTER POLICY "Users insert messages" ON public.messages
  WITH CHECK (
    private.has_role(auth.uid(), 'admin')
    OR private.can_access_crm_conversation(auth.uid(), conversation_id)
    OR EXISTS (SELECT 1 FROM public.conversations c JOIN public.agents a ON a.id = c.agent_id WHERE c.id = messages.conversation_id AND a.user_id = auth.uid())
    OR EXISTS (SELECT 1 FROM public.conversations c WHERE c.id = messages.conversation_id AND c.device_id IS NOT NULL AND private.user_can_access_device(auth.uid(), c.device_id))
  );