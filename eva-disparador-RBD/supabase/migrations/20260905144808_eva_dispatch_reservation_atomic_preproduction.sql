-- Forward only. No provider invocation, activation or repayment of used attempts.
-- A denied final gate rolls back only the reservation made in this transaction.
create or replace function public.eva_reserve_authorized_whatsapp_dispatch(
  p_empresa_id uuid,
  p_campaign_id uuid,
  p_delivery_id uuid,
  p_claim_token uuid,
  p_destination text,
  p_attempt_key uuid
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_phone text;
  v_authorization jsonb;
  v_reason text := 'authorization_unavailable';
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'service_role_required' using errcode = '42501';
  end if;

  -- Pin the delivery identity and current claim while checking the DB gates.
  select contact.phone into v_phone
    from public.blast_contacts contact
    join public.blast_campaigns campaign on campaign.id = contact.campaign_id
   where contact.id = p_delivery_id and contact.campaign_id = p_campaign_id
     and campaign.empresa_id = p_empresa_id
     and contact.status = 'processing' and contact.claim_token = p_claim_token
   for update of contact;
  if not found or p_attempt_key is null then
    return jsonb_build_object('allowed', false, 'reason', 'dispatch_not_authorized');
  end if;

  begin
    if private.eva_whatsapp_destination_hash(v_phone) is distinct from
       private.eva_whatsapp_destination_hash(p_destination) then
      return jsonb_build_object('allowed', false, 'reason', 'dispatch_not_authorized');
    end if;
    v_reason := 'reservation_unavailable';
    if public.eva_reserve_whatsapp_destination(
      p_empresa_id, p_campaign_id, p_destination, p_attempt_key
    ) is distinct from true then
      raise exception 'dispatch_reservation_denied';
    end if;
    if public.eva_whatsapp_destination_reservation_valid(
      p_empresa_id, p_campaign_id, p_destination, p_attempt_key
    ) is distinct from true then
      raise exception 'dispatch_reservation_denied';
    end if;
    v_reason := 'authorization_unavailable';
    v_authorization := public.eva_campaign_dispatch_authorize(
      'whatsapp', p_campaign_id, p_delivery_id, p_claim_token
    );
    if (v_authorization -> 'allowed') is distinct from 'true'::jsonb then
      v_reason := 'dispatch_not_authorized';
      raise exception 'dispatch_reservation_denied';
    end if;
    return jsonb_build_object('allowed', true, 'reason', 'authorized');
  exception when others then
    -- PostgreSQL rolls back this subtransaction before entering the handler.
    -- Never expose SQL/provider/allowlist details and never refund after success.
    return jsonb_build_object('allowed', false, 'reason', v_reason);
  end;
end;
$$;

revoke all on function public.eva_reserve_authorized_whatsapp_dispatch(uuid, uuid, uuid, uuid, text, uuid)
  from public, anon, authenticated;
grant execute on function public.eva_reserve_authorized_whatsapp_dispatch(uuid, uuid, uuid, uuid, text, uuid)
  to service_role;
