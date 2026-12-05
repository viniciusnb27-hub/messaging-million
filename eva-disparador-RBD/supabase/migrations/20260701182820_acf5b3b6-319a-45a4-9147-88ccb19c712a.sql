
CREATE OR REPLACE FUNCTION private.user_owns_agent(_user_id uuid, _agent_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE SECURITY DEFINER
SET search_path = public
AS $$
  SELECT EXISTS (SELECT 1 FROM public.agents WHERE id = _agent_id AND user_id = _user_id)
$$;

DROP POLICY IF EXISTS "Users manage own agent_devices" ON public.agent_devices;
CREATE POLICY "Users manage own agent_devices" ON public.agent_devices
FOR ALL
USING (private.user_owns_agent(auth.uid(), agent_id))
WITH CHECK (private.user_owns_agent(auth.uid(), agent_id));
