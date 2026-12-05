BEGIN;

REVOKE ALL ON FUNCTION public.get_operational_report(jsonb) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.get_operational_report(jsonb) FROM anon;
REVOKE ALL ON FUNCTION public.get_operational_report(jsonb) FROM service_role;
GRANT EXECUTE ON FUNCTION public.get_operational_report(jsonb) TO authenticated;

COMMIT;
