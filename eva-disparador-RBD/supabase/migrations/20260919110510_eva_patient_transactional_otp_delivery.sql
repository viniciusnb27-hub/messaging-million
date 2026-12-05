begin;

-- Transactional OTP delivery is a narrow, service-only extension of the
-- completed-consultation boundary.  The plaintext is intentionally absent
-- from every durable row, event, and audit payload.
-- The base OTP challenge table is introduced later in this immutable history.
-- Keep this historical extension compatible with both the already-materialized
-- production schema and a schema-only replay; the forward migration after the
-- base table makes the final columns mandatory.
do $$
begin
  if to_regclass('private.eva_patient_first_access_otp_challenges') is not null then
    alter table private.eva_patient_first_access_otp_challenges
      add column if not exists delivery_outbox_id uuid,
      add column if not exists delivery_claimed_at timestamptz,
      add column if not exists bound_user_id uuid;
  end if;
end;
$$;

alter table public.message_delivery_outbox
  drop constraint if exists message_delivery_outbox_source_check;
alter table public.message_delivery_outbox
  add constraint message_delivery_outbox_source_check check (
    source in ('agent', 'followup', 'appointment_reminder', 'transfer',
      'clinic_activation', 'seller_distribution', 'manual', 'clinic_first_access_otp')
  );

create or replace function public.eva_patient_first_access_otp_candidates(p_limit integer default 10)
returns setof jsonb language plpgsql security definer
set search_path = pg_catalog, public, private, auth
as $$
declare r record;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'patient_first_access_otp_candidates_denied' using errcode = '42501';
  end if;
  for r in
    select h.id handoff_id, h.empresa_id, h.product_id,
           regexp_replace(coalesce(l.contact_number, ''), '[^0-9]', '', 'g') phone,
           d.id device_id, d.provider, d.api_url, d.instance_name,
           d.api_token, d.instance_token, d.admin_token
      from private.eva_patient_whatsapp_clinic_guest_handoffs h
      join private.eva_clinic_provider_completion_receipts c on c.handoff_id = h.id
      join public.crm_leads l on l.id = h.lead_id and l.empresa_id = h.empresa_id
      join public.devices d on d.id = (select ch.device_id from private.eva_patient_first_access_challenges ch where ch.id = h.challenge_id)
      join public.device_empresa_assignments a on a.device_id = d.id and a.empresa_id = h.empresa_id and a.released_at is null
     where h.guest_state = 'FIRST_CONSULTATION_PENDING'
       and h.expires_at > now() and d.status = 'connected' and d.provider = 'uazapi'
       and length(regexp_replace(coalesce(l.contact_number, ''), '[^0-9]', '', 'g')) between 10 and 15
       and not exists (select 1 from private.eva_patient_first_access_otp_challenges o where o.handoff_id = h.id and o.status in ('ISSUED','VERIFIED','COMPLETED'))
     order by h.redeemed_at
     limit greatest(1, least(coalesce(p_limit, 10), 50))
  loop
    return next jsonb_build_object('handoffId', r.handoff_id, 'empresaId', r.empresa_id,
      'productId', r.product_id, 'phone', r.phone, 'deviceId', r.device_id,
      'provider', r.provider, 'apiUrl', r.api_url, 'instanceName', r.instance_name,
      'apiToken', r.api_token, 'instanceToken', r.instance_token, 'adminToken', r.admin_token);
  end loop;
end;
$$;

create or replace function public.eva_patient_first_access_otp_delivery_record(
  p_otp_id uuid, p_outbox_id uuid
) returns boolean language plpgsql security definer
set search_path = pg_catalog, public, private, auth
as $$
begin
  if auth.role() is distinct from 'service_role' or p_otp_id is null or p_outbox_id is null then
    raise exception 'patient_first_access_otp_delivery_record_denied' using errcode = '42501';
  end if;
  update private.eva_patient_first_access_otp_challenges
     set delivery_outbox_id = p_outbox_id, delivery_claimed_at = now(), updated_at = now()
   where id = p_otp_id and status = 'ISSUED' and delivery_outbox_id is null;
  return found;
end;
$$;

create or replace function public.eva_patient_first_access_otp_delivery_failed(p_otp_id uuid)
returns boolean language plpgsql security definer
set search_path = pg_catalog, public, private, auth
as $$
begin
  if auth.role() is distinct from 'service_role' or p_otp_id is null then
    raise exception 'patient_first_access_otp_delivery_failed_denied' using errcode = '42501';
  end if;
  update private.eva_patient_first_access_otp_challenges
     set status = 'EXPIRED', delivery_outbox_id = null, delivery_claimed_at = null, updated_at = now()
   where id = p_otp_id and status = 'ISSUED';
  return found;
end;
$$;

create or replace function public.eva_patient_first_access_otp_context(
  p_handoff_id uuid, p_otp_sha256 text, p_cpf_digits text
) returns jsonb language plpgsql security definer
set search_path = pg_catalog, public, private, auth
as $$
declare v_otp_id uuid; v_result jsonb;
begin
  if auth.role() is distinct from 'service_role' or p_handoff_id is null then
    raise exception 'patient_first_access_otp_context_denied' using errcode = '42501';
  end if;
  select id into v_otp_id from private.eva_patient_first_access_otp_challenges
   where handoff_id = p_handoff_id order by created_at desc limit 1;
  if v_otp_id is null then return jsonb_build_object('outcome', 'UNAVAILABLE'); end if;
  if exists (select 1 from private.eva_patient_first_access_otp_challenges where id = v_otp_id and status = 'COMPLETED') then
    if exists (select 1 from private.eva_patient_first_access_otp_challenges o
      join private.eva_patient_whatsapp_clinic_guest_handoffs h on h.id = o.handoff_id
      where o.id = v_otp_id and o.otp_sha256 = p_otp_sha256
        and h.cpf_sha256 = encode(sha256(convert_to(regexp_replace(coalesce(p_cpf_digits, ''), '[^0-9]', '', 'g'), 'UTF8')), 'hex')) then
      return jsonb_build_object('outcome', 'COMPLETED', 'otpId', v_otp_id,
        'email', (select lower(nullif(btrim(l.primary_email), ''))
          from private.eva_patient_whatsapp_clinic_guest_handoffs h
          join public.crm_leads l on l.id = h.lead_id and l.empresa_id = h.empresa_id
          where h.id = p_handoff_id),
        'phone', (select regexp_replace(coalesce(l.contact_number, ''), '[^0-9]', '', 'g')
          from private.eva_patient_whatsapp_clinic_guest_handoffs h
          join public.crm_leads l on l.id = h.lead_id and l.empresa_id = h.empresa_id
          where h.id = p_handoff_id));
    end if;
    return jsonb_build_object('outcome', 'UNAVAILABLE');
  end if;
  v_result := public.eva_patient_first_access_otp_verify(v_otp_id, p_otp_sha256, p_cpf_digits);
  if v_result->>'outcome' <> 'VERIFIED' then return v_result; end if;
  return v_result || jsonb_build_object('otpId', v_otp_id,
    'email', (select lower(nullif(btrim(l.primary_email), ''))
      from private.eva_patient_whatsapp_clinic_guest_handoffs h
      join public.crm_leads l on l.id = h.lead_id and l.empresa_id = h.empresa_id
      where h.id = p_handoff_id),
    'phone', (select regexp_replace(coalesce(l.contact_number, ''), '[^0-9]', '', 'g')
      from private.eva_patient_whatsapp_clinic_guest_handoffs h
      join public.crm_leads l on l.id = h.lead_id and l.empresa_id = h.empresa_id
      where h.id = p_handoff_id));
end;
$$;

create or replace function public.eva_patient_first_access_otp_prepare_bind(
  p_otp_id uuid, p_user_id uuid
) returns jsonb
language plpgsql security definer
set search_path = pg_catalog, public, private, auth
as $$
declare v_status text; v_user uuid;
begin
  if auth.role() is distinct from 'service_role' or p_otp_id is null or p_user_id is null then
    raise exception 'patient_first_access_otp_prepare_bind_denied' using errcode = '42501';
  end if;
  select status, bound_user_id into v_status, v_user from private.eva_patient_first_access_otp_challenges where id = p_otp_id for update;
  if v_status = 'COMPLETED' and v_user = p_user_id then
    return jsonb_build_object('outcome', 'COMPLETED', 'replayed', true);
  end if;
  if v_status = 'COMPLETED' then return jsonb_build_object('outcome', 'UNAVAILABLE'); end if;
  if v_status <> 'VERIFIED' then return jsonb_build_object('outcome', 'UNAVAILABLE'); end if;
  return jsonb_build_object('outcome', 'READY');
end;
$$;

create or replace function public.eva_patient_first_access_otp_record_bound_user(
  p_otp_id uuid, p_user_id uuid
) returns jsonb language plpgsql security definer
set search_path = pg_catalog, public, private, auth
as $$
begin
  if auth.role() is distinct from 'service_role' or p_otp_id is null or p_user_id is null then
    raise exception 'patient_first_access_otp_record_bound_user_denied' using errcode = '42501';
  end if;
  update private.eva_patient_first_access_otp_challenges
     set bound_user_id = p_user_id, updated_at = now()
   where id = p_otp_id and status = 'COMPLETED' and (bound_user_id is null or bound_user_id = p_user_id);
  if not found then return jsonb_build_object('outcome', 'UNAVAILABLE'); end if;
  return jsonb_build_object('outcome', 'COMPLETED');
end;
$$;

revoke all on function public.eva_patient_first_access_otp_candidates(integer) from public, anon, authenticated;
grant execute on function public.eva_patient_first_access_otp_candidates(integer) to service_role;
revoke all on function public.eva_patient_first_access_otp_delivery_record(uuid, uuid) from public, anon, authenticated;
grant execute on function public.eva_patient_first_access_otp_delivery_record(uuid, uuid) to service_role;
revoke all on function public.eva_patient_first_access_otp_delivery_failed(uuid) from public, anon, authenticated;
grant execute on function public.eva_patient_first_access_otp_delivery_failed(uuid) to service_role;
revoke all on function public.eva_patient_first_access_otp_context(uuid, text, text) from public, anon, authenticated;
grant execute on function public.eva_patient_first_access_otp_context(uuid, text, text) to service_role;
revoke all on function public.eva_patient_first_access_otp_prepare_bind(uuid, uuid) from public, anon, authenticated;
grant execute on function public.eva_patient_first_access_otp_prepare_bind(uuid, uuid) to service_role;
revoke all on function public.eva_patient_first_access_otp_record_bound_user(uuid, uuid) from public, anon, authenticated;
grant execute on function public.eva_patient_first_access_otp_record_bound_user(uuid, uuid) to service_role;
commit;
