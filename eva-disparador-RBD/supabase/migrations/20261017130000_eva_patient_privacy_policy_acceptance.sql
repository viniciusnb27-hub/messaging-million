-- Patient portal Privacy Policy: a versioned registry and an append-only
-- acceptance log. The text itself ships with the app
-- (src/lib/patient-privacy-policy-content.ts); the database keeps only the
-- version id, effective date and SHA-256 so an acceptance proves which exact
-- text the patient saw. A new text requires a new forward migration that
-- inserts a new version; the portal then asks every patient again.
--
-- Existing consent records do not fit: eva_patient_self_registration_consents
-- is bound to one registration challenge and one fixed version, and the clinic
-- native terms are company-level metadata without per-patient acceptance.
--
-- Both RPCs are SECURITY DEFINER because patients have no usage on the private
-- schema. They act only for auth.uid(), only for an enrolled patient account
-- whose native session passes the same BFF proof/unlock gate as every other
-- patient call (private.eva_patient_auth_session_allowed), and are granted to
-- authenticated only.
begin;

create table private.eva_patient_privacy_policy_versions (
  version_id text primary key check (version_id ~ '^[a-z0-9][a-z0-9.-]{2,79}$'),
  effective_at timestamptz not null,
  content_sha256 text not null unique check (content_sha256 ~ '^[0-9a-f]{64}$'),
  created_at timestamptz not null default now()
);

-- No foreign key to auth.users: proof of acceptance is kept for the exercise
-- of rights (LGPD arts. 16, II, and 37) even after the identity is removed.
create table private.eva_patient_privacy_acceptances (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null,
  version_id text not null references private.eva_patient_privacy_policy_versions(version_id),
  content_sha256 text not null check (content_sha256 ~ '^[0-9a-f]{64}$'),
  accepted_at timestamptz not null default now(),
  native_session_id uuid,
  user_agent text check (user_agent is null or char_length(user_agent) between 1 and 512),
  -- Keyed HMAC computed by the BFF; the raw IP is never sent or stored.
  ip_hash text check (ip_hash is null or ip_hash ~ '^[0-9a-f]{64}$'),
  channel text not null default 'PATIENT_PORTAL' check (channel = 'PATIENT_PORTAL'),
  unique (user_id, version_id)
);

alter table private.eva_patient_privacy_policy_versions enable row level security;
alter table private.eva_patient_privacy_acceptances enable row level security;
revoke all on private.eva_patient_privacy_policy_versions, private.eva_patient_privacy_acceptances
  from public, anon, authenticated, service_role;

create function private.eva_patient_privacy_append_only()
returns trigger language plpgsql set search_path='' as $$
begin
  raise exception 'patient_privacy_records_append_only' using errcode='42501';
end; $$;
revoke all on function private.eva_patient_privacy_append_only() from public, anon, authenticated, service_role;

create trigger eva_patient_privacy_versions_append_only
  before update or delete on private.eva_patient_privacy_policy_versions
  for each row execute function private.eva_patient_privacy_append_only();
create trigger eva_patient_privacy_versions_no_truncate
  before truncate on private.eva_patient_privacy_policy_versions
  for each statement execute function private.eva_patient_privacy_append_only();
create trigger eva_patient_privacy_acceptances_append_only
  before update or delete on private.eva_patient_privacy_acceptances
  for each row execute function private.eva_patient_privacy_append_only();
create trigger eva_patient_privacy_acceptances_no_truncate
  before truncate on private.eva_patient_privacy_acceptances
  for each statement execute function private.eva_patient_privacy_append_only();

-- Must match PATIENT_PRIVACY_POLICY in src/lib/patient-privacy-policy.ts.
insert into private.eva_patient_privacy_policy_versions(version_id, effective_at, content_sha256)
values ('portal-paciente-privacidade-v1', '2026-10-16T00:00:00-03:00',
  'fcf9290e5bc387f2b5c8dadc1f0fee719e1e0618c017686076de3efa5985609d');

create function private.eva_patient_privacy_actor()
returns uuid language plpgsql stable security definer set search_path='' as $$
declare v_user uuid:=auth.uid();
begin
  if v_user is null
    or not exists(select 1 from private.eva_patient_auth_accounts a where a.user_id=v_user)
    or not coalesce(private.eva_patient_auth_session_allowed(), false) then
    raise exception 'patient_privacy_access_denied' using errcode='42501';
  end if;
  return v_user;
end; $$;
revoke all on function private.eva_patient_privacy_actor() from public, anon, authenticated, service_role;

create function public.eva_patient_privacy_policy_status()
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare
  v_user uuid:=private.eva_patient_privacy_actor();
  v private.eva_patient_privacy_policy_versions;
  v_at timestamptz;
begin
  select * into v from private.eva_patient_privacy_policy_versions
    where effective_at<=now() order by effective_at desc, version_id desc limit 1;
  if v.version_id is null then
    return jsonb_build_object('accepted', false, 'versionId', null, 'contentSha256', null);
  end if;
  select a.accepted_at into v_at from private.eva_patient_privacy_acceptances a
    where a.user_id=v_user and a.version_id=v.version_id and a.content_sha256=v.content_sha256;
  return jsonb_build_object('accepted', v_at is not null, 'versionId', v.version_id,
    'contentSha256', v.content_sha256, 'effectiveAt', v.effective_at, 'acceptedAt', v_at);
end; $$;
revoke all on function public.eva_patient_privacy_policy_status() from public, anon, service_role;
grant execute on function public.eva_patient_privacy_policy_status() to authenticated;

create function public.eva_patient_privacy_policy_accept(
  p_version_id text, p_content_sha256 text, p_user_agent text default null, p_ip_hash text default null)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  v_user uuid:=private.eva_patient_privacy_actor();
  v private.eva_patient_privacy_policy_versions;
  v_session text:=auth.jwt()->>'session_id';
  v_agent text;
  v_at timestamptz;
begin
  select * into v from private.eva_patient_privacy_policy_versions
    where effective_at<=now() order by effective_at desc, version_id desc limit 1;
  -- Only the exact current text can be accepted; an older tab must reload.
  if v.version_id is null or p_version_id is distinct from v.version_id
    or p_content_sha256 is distinct from v.content_sha256 then
    raise exception 'patient_privacy_version_mismatch' using errcode='22023';
  end if;
  if p_ip_hash is not null and p_ip_hash !~ '^[0-9a-f]{64}$' then
    raise exception 'patient_privacy_invalid_request' using errcode='22023';
  end if;
  v_agent:=nullif(left(btrim(regexp_replace(coalesce(p_user_agent, ''), '[[:cntrl:]]', '', 'g')), 512), '');
  insert into private.eva_patient_privacy_acceptances(
    user_id, version_id, content_sha256, native_session_id, user_agent, ip_hash)
  values (v_user, v.version_id, v.content_sha256,
    case when coalesce(v_session, '') ~* '^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$' then v_session::uuid end,
    v_agent, p_ip_hash)
  on conflict (user_id, version_id) do nothing;
  select a.accepted_at into v_at from private.eva_patient_privacy_acceptances a
    where a.user_id=v_user and a.version_id=v.version_id;
  return jsonb_build_object('accepted', true, 'versionId', v.version_id,
    'contentSha256', v.content_sha256, 'effectiveAt', v.effective_at, 'acceptedAt', v_at);
end; $$;
revoke all on function public.eva_patient_privacy_policy_accept(text, text, text, text) from public, anon, service_role;
grant execute on function public.eva_patient_privacy_policy_accept(text, text, text, text) to authenticated;

notify pgrst, 'reload schema';
commit;
