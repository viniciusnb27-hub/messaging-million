CREATE OR REPLACE FUNCTION public.is_current_user_admin()
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public, private
AS $$
  SELECT private.has_role(auth.uid(), 'admin'::public.app_role)
$$;
REVOKE ALL ON FUNCTION public.is_current_user_admin() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.is_current_user_admin() TO authenticated, service_role;

CREATE OR REPLACE FUNCTION private.protect_profile_active()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF NEW.active IS DISTINCT FROM OLD.active AND auth.role() <> 'service_role' THEN
    RAISE EXCEPTION 'Only administrators can change user status';
  END IF;
  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION private.protect_profile_active() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION private.protect_profile_active() TO service_role;

DROP TRIGGER IF EXISTS protect_profile_active ON public.profiles;
CREATE TRIGGER protect_profile_active
BEFORE UPDATE OF active ON public.profiles
FOR EACH ROW EXECUTE FUNCTION private.protect_profile_active();