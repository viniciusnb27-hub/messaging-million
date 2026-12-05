REVOKE ALL ON FUNCTION public.has_role(uuid, public.app_role) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.has_role(uuid, public.app_role) FROM anon;
GRANT EXECUTE ON FUNCTION public.has_role(uuid, public.app_role) TO authenticated, service_role;
REVOKE ALL ON FUNCTION public.user_can_access_device(uuid, uuid) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.user_can_access_device(uuid, uuid) FROM anon;
GRANT EXECUTE ON FUNCTION public.user_can_access_device(uuid, uuid) TO authenticated, service_role;