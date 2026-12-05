CREATE SCHEMA IF NOT EXISTS private;
REVOKE ALL ON SCHEMA private FROM PUBLIC, anon;
GRANT USAGE ON SCHEMA private TO authenticated, service_role;

CREATE OR REPLACE FUNCTION private.has_role(_user_id uuid, _role public.app_role)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public
AS $$ SELECT EXISTS (SELECT 1 FROM public.user_roles WHERE user_id = _user_id AND role = _role) $$;
REVOKE ALL ON FUNCTION private.has_role(uuid, public.app_role) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION private.has_role(uuid, public.app_role) TO authenticated, service_role;

CREATE OR REPLACE FUNCTION private.user_can_access_device(_user uuid, _device uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public
AS $$ SELECT EXISTS (SELECT 1 FROM public.devices WHERE id = _device AND user_id = _user) OR EXISTS (SELECT 1 FROM public.client_device_access WHERE user_id = _user AND device_id = _device) $$;
REVOKE ALL ON FUNCTION private.user_can_access_device(uuid, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION private.user_can_access_device(uuid, uuid) TO authenticated, service_role;

ALTER POLICY "Users can view own access" ON public.client_device_access USING (auth.uid() = user_id OR private.has_role(auth.uid(), 'admin'));
ALTER POLICY "Admins manage access" ON public.client_device_access USING (private.has_role(auth.uid(), 'admin')) WITH CHECK (private.has_role(auth.uid(), 'admin'));
ALTER POLICY "Users select own or granted devices" ON public.devices USING (auth.uid() = user_id OR private.user_can_access_device(auth.uid(), id));
ALTER POLICY "Clients can view agents of granted devices" ON public.agents USING (device_id IS NOT NULL AND private.user_can_access_device(auth.uid(), device_id));
ALTER POLICY "Users select conversations" ON public.conversations USING (EXISTS (SELECT 1 FROM public.agents WHERE agents.id = conversations.agent_id AND agents.user_id = auth.uid()) OR (device_id IS NOT NULL AND private.user_can_access_device(auth.uid(), device_id)));
ALTER POLICY "Users update conversations" ON public.conversations USING (EXISTS (SELECT 1 FROM public.agents WHERE agents.id = conversations.agent_id AND agents.user_id = auth.uid()) OR (device_id IS NOT NULL AND private.user_can_access_device(auth.uid(), device_id))) WITH CHECK (EXISTS (SELECT 1 FROM public.agents WHERE agents.id = conversations.agent_id AND agents.user_id = auth.uid()) OR (device_id IS NOT NULL AND private.user_can_access_device(auth.uid(), device_id)));
ALTER POLICY "Users select messages" ON public.messages USING (EXISTS (SELECT 1 FROM public.conversations c JOIN public.agents a ON a.id = c.agent_id WHERE c.id = messages.conversation_id AND a.user_id = auth.uid()) OR EXISTS (SELECT 1 FROM public.conversations c WHERE c.id = messages.conversation_id AND c.device_id IS NOT NULL AND private.user_can_access_device(auth.uid(), c.device_id)));
ALTER POLICY "Users insert messages" ON public.messages WITH CHECK (EXISTS (SELECT 1 FROM public.conversations c JOIN public.agents a ON a.id = c.agent_id WHERE c.id = messages.conversation_id AND a.user_id = auth.uid()) OR EXISTS (SELECT 1 FROM public.conversations c WHERE c.id = messages.conversation_id AND c.device_id IS NOT NULL AND private.user_can_access_device(auth.uid(), c.device_id)));
ALTER POLICY "Users select appointments" ON public.appointments USING (auth.uid() = user_id OR (device_id IS NOT NULL AND private.user_can_access_device(auth.uid(), device_id)));

DROP FUNCTION public.user_can_access_device(uuid, uuid);
DROP FUNCTION public.has_role(uuid, public.app_role);