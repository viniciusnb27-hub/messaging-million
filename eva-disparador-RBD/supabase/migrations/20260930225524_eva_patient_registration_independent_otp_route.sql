begin;

-- Product-owner decision 2026-09-30: the existing MobiMedical WhatsApp sender
-- is also the independent portal-registration channel. Selecting that sender
-- must not require enabling clinical provisioning or consultation effects.
-- Actual OTP delivery retains its own two explicit worker flags and internal
-- authentication. This migration enables neither those flags nor any clinic.
create or replace function private.eva_patient_self_registration_active_route()
returns table(empresa_id uuid,agent_id uuid,device_id uuid,provider text,api_url text,instance_name text)
language sql
stable
security definer
set search_path = ''
as $$
  with routes as (
    select config.empresa_id,agent.id agent_id,device.id device_id,
           device.provider::text provider,device.api_url,device.instance_name
      from public.eva_clinic_product_config config
      join public.eva_products product
        on product.id=config.product_id and product.code='MOBIMEDICAL' and product.status='active'
      join public.agents agent
        on agent.id=config.default_agent_id and agent.empresa_id=config.empresa_id
       and agent.type='receptive' and agent.status='active'
      join public.agent_devices binding
        on binding.agent_id=agent.id and binding.lifecycle='active'
      join public.devices device
        on device.id=binding.device_id and device.status='connected' and device.provider='uazapi'
      join public.device_empresa_assignments assignment
        on assignment.device_id=device.id and assignment.empresa_id=config.empresa_id
       and assignment.released_at is null
     where config.provider_key='MOBIMEDICAL'
  )
  select route.empresa_id,route.agent_id,route.device_id,route.provider,route.api_url,route.instance_name
    from routes route
   where (select count(*) from routes)=1;
$$;

-- Preserve the existing private, server-only helper boundary. Public-facing
-- requests still enter through the narrowly scoped service-role RPCs.
revoke all on function private.eva_patient_self_registration_active_route()
  from public, anon, authenticated, service_role;

commit;
