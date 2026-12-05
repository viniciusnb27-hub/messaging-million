ALTER TABLE public.pipeline_sellers ADD CONSTRAINT pipeline_sellers_pipeline_seller_key UNIQUE (pipeline_id, seller_id);
ALTER TABLE public.crm_leads ADD CONSTRAINT crm_leads_assigned_pipeline_seller_fkey
  FOREIGN KEY (pipeline_id, assigned_seller_id)
  REFERENCES public.pipeline_sellers(pipeline_id, seller_id)
  ON DELETE RESTRICT;

ALTER POLICY "Users select conversations" ON public.conversations
  USING (
    private.has_role(auth.uid(), 'admin')
    OR (private.has_role(auth.uid(), 'seller') AND private.can_access_crm_conversation(auth.uid(), id))
    OR (
      NOT private.has_role(auth.uid(), 'seller')
      AND (
        EXISTS (SELECT 1 FROM public.agents WHERE agents.id = conversations.agent_id AND agents.user_id = auth.uid())
        OR (device_id IS NOT NULL AND private.user_can_access_device(auth.uid(), device_id))
      )
    )
  );
ALTER POLICY "Users update conversations" ON public.conversations
  USING (
    private.has_role(auth.uid(), 'admin')
    OR (private.has_role(auth.uid(), 'seller') AND private.can_access_crm_conversation(auth.uid(), id))
    OR (
      NOT private.has_role(auth.uid(), 'seller')
      AND (
        EXISTS (SELECT 1 FROM public.agents WHERE agents.id = conversations.agent_id AND agents.user_id = auth.uid())
        OR (device_id IS NOT NULL AND private.user_can_access_device(auth.uid(), device_id))
      )
    )
  )
  WITH CHECK (
    private.has_role(auth.uid(), 'admin')
    OR (private.has_role(auth.uid(), 'seller') AND private.can_access_crm_conversation(auth.uid(), id))
    OR (
      NOT private.has_role(auth.uid(), 'seller')
      AND (
        EXISTS (SELECT 1 FROM public.agents WHERE agents.id = conversations.agent_id AND agents.user_id = auth.uid())
        OR (device_id IS NOT NULL AND private.user_can_access_device(auth.uid(), device_id))
      )
    )
  );
ALTER POLICY "Users insert conversations" ON public.conversations
  WITH CHECK (
    NOT private.has_role(auth.uid(), 'seller')
    AND EXISTS (SELECT 1 FROM public.agents WHERE agents.id = conversations.agent_id AND agents.user_id = auth.uid())
  );
ALTER POLICY "Users delete conversations" ON public.conversations
  USING (
    NOT private.has_role(auth.uid(), 'seller')
    AND EXISTS (SELECT 1 FROM public.agents WHERE agents.id = conversations.agent_id AND agents.user_id = auth.uid())
  );

ALTER POLICY "Users select messages" ON public.messages
  USING (
    private.has_role(auth.uid(), 'admin')
    OR (private.has_role(auth.uid(), 'seller') AND private.can_access_crm_conversation(auth.uid(), conversation_id))
    OR (
      NOT private.has_role(auth.uid(), 'seller')
      AND (
        EXISTS (SELECT 1 FROM public.conversations c JOIN public.agents a ON a.id = c.agent_id WHERE c.id = messages.conversation_id AND a.user_id = auth.uid())
        OR EXISTS (SELECT 1 FROM public.conversations c WHERE c.id = messages.conversation_id AND c.device_id IS NOT NULL AND private.user_can_access_device(auth.uid(), c.device_id))
      )
    )
  );
ALTER POLICY "Users insert messages" ON public.messages
  WITH CHECK (
    private.has_role(auth.uid(), 'admin')
    OR (private.has_role(auth.uid(), 'seller') AND private.can_access_crm_conversation(auth.uid(), conversation_id))
    OR (
      NOT private.has_role(auth.uid(), 'seller')
      AND (
        EXISTS (SELECT 1 FROM public.conversations c JOIN public.agents a ON a.id = c.agent_id WHERE c.id = messages.conversation_id AND a.user_id = auth.uid())
        OR EXISTS (SELECT 1 FROM public.conversations c WHERE c.id = messages.conversation_id AND c.device_id IS NOT NULL AND private.user_can_access_device(auth.uid(), c.device_id))
      )
    )
  );