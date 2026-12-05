
-- Fix messages DELETE/UPDATE policies with seller-aware guards
DROP POLICY IF EXISTS "Users delete messages" ON public.messages;
CREATE POLICY "Users delete messages" ON public.messages FOR DELETE TO authenticated
USING (
  private.has_role(auth.uid(), 'admin'::app_role)
  OR (private.has_role(auth.uid(), 'seller'::app_role) AND private.can_access_crm_conversation(auth.uid(), conversation_id))
  OR ((NOT private.has_role(auth.uid(), 'seller'::app_role)) AND (
    EXISTS (SELECT 1 FROM conversations c JOIN agents a ON a.id = c.agent_id
            WHERE c.id = messages.conversation_id AND a.user_id = auth.uid())
    OR EXISTS (SELECT 1 FROM conversations c
               WHERE c.id = messages.conversation_id AND c.device_id IS NOT NULL
                 AND private.user_can_access_device(auth.uid(), c.device_id))
  ))
);

DROP POLICY IF EXISTS "Users update messages" ON public.messages;
CREATE POLICY "Users update messages" ON public.messages FOR UPDATE TO authenticated
USING (
  private.has_role(auth.uid(), 'admin'::app_role)
  OR (private.has_role(auth.uid(), 'seller'::app_role) AND private.can_access_crm_conversation(auth.uid(), conversation_id))
  OR ((NOT private.has_role(auth.uid(), 'seller'::app_role)) AND (
    EXISTS (SELECT 1 FROM conversations c JOIN agents a ON a.id = c.agent_id
            WHERE c.id = messages.conversation_id AND a.user_id = auth.uid())
    OR EXISTS (SELECT 1 FROM conversations c
               WHERE c.id = messages.conversation_id AND c.device_id IS NOT NULL
                 AND private.user_can_access_device(auth.uid(), c.device_id))
  ))
)
WITH CHECK (
  private.has_role(auth.uid(), 'admin'::app_role)
  OR (private.has_role(auth.uid(), 'seller'::app_role) AND private.can_access_crm_conversation(auth.uid(), conversation_id))
  OR ((NOT private.has_role(auth.uid(), 'seller'::app_role)) AND (
    EXISTS (SELECT 1 FROM conversations c JOIN agents a ON a.id = c.agent_id
            WHERE c.id = messages.conversation_id AND a.user_id = auth.uid())
    OR EXISTS (SELECT 1 FROM conversations c
               WHERE c.id = messages.conversation_id AND c.device_id IS NOT NULL
                 AND private.user_can_access_device(auth.uid(), c.device_id))
  ))
);

-- Restrict agent_devices and device_daily_usage policies to authenticated role only
DROP POLICY IF EXISTS "Users manage own agent_devices" ON public.agent_devices;
CREATE POLICY "Users manage own agent_devices" ON public.agent_devices FOR ALL TO authenticated
USING (private.user_owns_agent(auth.uid(), agent_id))
WITH CHECK (private.user_owns_agent(auth.uid(), agent_id));

DROP POLICY IF EXISTS "Users read own device usage" ON public.device_daily_usage;
CREATE POLICY "Users read own device usage" ON public.device_daily_usage FOR SELECT TO authenticated
USING (EXISTS (SELECT 1 FROM devices d WHERE d.id = device_daily_usage.device_id AND d.user_id = auth.uid()));

-- Lock down SECURITY DEFINER functions: revoke from anon/public, grant only where needed
REVOKE ALL ON FUNCTION public.create_crm_lead_for_transfer(uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.create_crm_lead_for_transfer(uuid) TO service_role;

REVOKE ALL ON FUNCTION public.find_blast_agent_for_reply(uuid, text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.find_blast_agent_for_reply(uuid, text) TO service_role;

REVOKE ALL ON FUNCTION public.increment_device_usage(uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.increment_device_usage(uuid) TO service_role;

-- ensure_lead_tasks is called from the authenticated frontend
REVOKE ALL ON FUNCTION public.ensure_lead_tasks(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.ensure_lead_tasks(uuid) TO authenticated, service_role;
