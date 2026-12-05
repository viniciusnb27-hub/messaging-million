-- Keep the browser projection required by DevicesPage without exposing provider credentials.
revoke select on table public.devices from authenticated;
revoke select (
  api_url,
  api_token,
  admin_token,
  instance_token,
  evolution_api_url,
  evolution_api_key
) on table public.devices from authenticated;

grant select (
  id,
  user_id,
  name,
  provider,
  instance_name,
  phone_number,
  status,
  qr_code,
  pair_code,
  last_connected_at,
  created_at,
  health_score,
  provider_state,
  failure_streak,
  last_health_check_at,
  last_error_code,
  circuit_open_until
) on table public.devices to authenticated;
