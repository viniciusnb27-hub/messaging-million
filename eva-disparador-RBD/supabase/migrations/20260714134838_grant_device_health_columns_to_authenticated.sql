BEGIN;

-- These fields are operational state, not credentials. The devices screen
-- queries them together with the already-sanitized device metadata.
GRANT SELECT (
  provider_state,
  failure_streak,
  last_health_check_at,
  last_error_code,
  circuit_open_until
) ON public.devices TO authenticated;

COMMIT;
