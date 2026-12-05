-- The PostgREST schema cache can temporarily retain the historical no-argument
-- signature. Keep that signature as a secure internal wrapper while the worker
-- continues to use the existing atomic claim implementation.
CREATE OR REPLACE FUNCTION public.claim_agent_message_jobs()
RETURNS SETOF public.agent_message_jobs
LANGUAGE sql
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT *
  FROM public.claim_agent_message_jobs(5, gen_random_uuid());
$$;

REVOKE ALL ON FUNCTION public.claim_agent_message_jobs()
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.claim_agent_message_jobs()
  TO service_role;

NOTIFY pgrst, 'reload schema';
