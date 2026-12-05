begin;

create unique index if not exists charge_reissues_replacement_unique_idx
  on public.charge_reissues(replacement_charge_id)
  where replacement_charge_id is not null;

create index if not exists public_payment_copy_requests_expiry_idx
  on public.public_payment_copy_requests(
    organization_id,
    status,
    expires_at
  );

create or replace function app.expire_public_payment_sessions(
  target_organization_id uuid,
  target_time timestamptz default timezone('utc', now())
)
returns jsonb
language plpgsql
security definer
set search_path = public, app
as $$
declare
  v_sessions integer;
  v_challenges integer;
  v_copy_requests integer;
begin
  update public.public_payment_sessions
  set status = 'EXPIRED'
  where organization_id = target_organization_id
    and status = 'ACTIVE'
    and expires_at <= target_time;
  get diagnostics v_sessions = row_count;

  update public.public_payment_challenges
  set status = 'EXPIRED'
  where organization_id = target_organization_id
    and status = 'PENDING'
    and expires_at <= target_time;
  get diagnostics v_challenges = row_count;

  update public.public_payment_copy_requests
  set status = 'EXPIRED'
  where organization_id = target_organization_id
    and status = 'ISSUED'
    and expires_at is not null
    and expires_at <= target_time;
  get diagnostics v_copy_requests = row_count;

  return jsonb_build_object(
    'sessionsExpired', v_sessions,
    'challengesExpired', v_challenges,
    'copyRequestsExpired', v_copy_requests
  );
end;
$$;

revoke all on function app.expire_public_payment_sessions(uuid, timestamptz)
  from public, anon, authenticated;
grant execute on function app.expire_public_payment_sessions(uuid, timestamptz)
  to service_role;

commit;
