begin;

-- Production-only history brought into the repository on 2026-10-23. Production
-- (cuzhggjtfamlhdvbzafj) has this version recorded with these statements in
-- supabase_migrations.schema_migrations. Production already has this version, so
-- this file is never re-applied there; it exists only so a replay from zero
-- (CI db-local) matches production.
-- DML removed: none.

-- "admin" is the existing representation of EVA C-Level in crm_empresa_members.
-- Keep the rule centralized so the UI and the Edge Functions never infer it
-- from client-side claims or profile metadata.
create or replace function private.crm_is_c_level_for_empresa(p_empresa_id uuid, p_user_id uuid default auth.uid())
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select p_user_id is not null and exists (
    select 1 from public.crm_empresa_members member
    where member.empresa_id = p_empresa_id
      and member.user_id = p_user_id
      and member.active
      and member.role = 'admin'
  )
$$;
revoke all on function private.crm_is_c_level_for_empresa(uuid, uuid) from public, anon;
grant execute on function private.crm_is_c_level_for_empresa(uuid, uuid) to authenticated, service_role;

create table if not exists public.crm_cofre_company_settings (
  empresa_id uuid primary key references public.crm_empresas(id) on delete cascade,
  campaign_cooldown_hours integer not null default 72 check (campaign_cooldown_hours between 1 and 2160),
  whatsapp_enabled boolean not null default true,
  email_enabled boolean not null default true,
  updated_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (whatsapp_enabled or email_enabled)
);
alter table public.crm_cofre_company_settings enable row level security;
revoke all on public.crm_cofre_company_settings from public, anon;
grant select, insert, update on public.crm_cofre_company_settings to authenticated;
grant all on public.crm_cofre_company_settings to service_role;
drop policy if exists crm_cofre_company_settings_c_level_read on public.crm_cofre_company_settings;
create policy crm_cofre_company_settings_c_level_read on public.crm_cofre_company_settings
  for select to authenticated using (private.crm_is_c_level_for_empresa(empresa_id));
drop policy if exists crm_cofre_company_settings_c_level_manage on public.crm_cofre_company_settings;
create policy crm_cofre_company_settings_c_level_manage on public.crm_cofre_company_settings
  for all to authenticated using (private.crm_is_c_level_for_empresa(empresa_id))
  with check (private.crm_is_c_level_for_empresa(empresa_id));
drop trigger if exists update_crm_cofre_company_settings_updated_at on public.crm_cofre_company_settings;
create trigger update_crm_cofre_company_settings_updated_at
  before update on public.crm_cofre_company_settings
  for each row execute function public.update_updated_at_column();

-- The snapshot reservation receives the tenant policy at execution time. The
-- original argument stays for backward compatibility, but it cannot bypass a
-- configured cooldown anymore.
create or replace function public.reserve_cofre_campaign_recipient(
  p_campaign_kind text,
  p_campaign_id uuid,
  p_snapshot_recipient_id uuid,
  p_reservation_minutes integer default 30,
  p_cooldown_hours integer default null
)
returns uuid
language plpgsql
security invoker
set search_path = ''
as $$
declare
  recipient_row record;
  reservation_id uuid;
  policy_cooldown_hours integer;
begin
  if p_campaign_kind not in ('whatsapp', 'email') then raise exception 'invalid campaign kind' using errcode = '22023'; end if;
  if p_reservation_minutes not between 1 and 1440 then raise exception 'invalid reservation window' using errcode = '22023'; end if;
  select recipient.id, recipient.empresa_id, recipient.snapshot_id, recipient.product_key,
         recipient.cnpj_digits, recipient.channel, recipient.contact_key
    into recipient_row
  from public.crm_campaign_snapshot_recipients recipient
  join public.crm_campaign_snapshots snapshot on snapshot.id = recipient.snapshot_id
  where recipient.id = p_snapshot_recipient_id and snapshot.campaign_kind = p_campaign_kind
    and snapshot.campaign_id = p_campaign_id and recipient.empresa_id = snapshot.empresa_id
    and recipient.channel = p_campaign_kind and snapshot.finalized_at is not null;
  if recipient_row.id is null or recipient_row.cnpj_digits is null or recipient_row.contact_key is null then
    raise exception 'eligible finalized snapshot recipient not found' using errcode = 'P0002';
  end if;
  select settings.campaign_cooldown_hours into policy_cooldown_hours
  from public.crm_cofre_company_settings settings where settings.empresa_id = recipient_row.empresa_id;
  policy_cooldown_hours := coalesce(policy_cooldown_hours, 72);
  if p_cooldown_hours is not null and p_cooldown_hours not between 1 and 2160 then raise exception 'invalid cooldown window' using errcode = '22023'; end if;
  policy_cooldown_hours := coalesce(p_cooldown_hours, policy_cooldown_hours);
  if private.crm_cofre_is_globally_blocked(recipient_row.channel, recipient_row.contact_key) then
    raise exception 'contact globally blocked' using errcode = '42501';
  end if;
  insert into public.crm_campaign_recipient_reservations (
    empresa_id,campaign_kind,campaign_id,snapshot_id,snapshot_recipient_id,product_key,cnpj_digits,channel,contact_key,state,reserved_at,reservation_expires_at,cooldown_until
  ) values (
    recipient_row.empresa_id,p_campaign_kind,p_campaign_id,recipient_row.snapshot_id,recipient_row.id,recipient_row.product_key,recipient_row.cnpj_digits,recipient_row.channel,recipient_row.contact_key,'reserved',now(),now()+make_interval(mins=>p_reservation_minutes),now()+make_interval(hours=>policy_cooldown_hours)
  ) on conflict (empresa_id,product_key,cnpj_digits,channel) do update set
    campaign_kind=excluded.campaign_kind,campaign_id=excluded.campaign_id,snapshot_id=excluded.snapshot_id,snapshot_recipient_id=excluded.snapshot_recipient_id,contact_key=excluded.contact_key,state='reserved',reserved_at=now(),reservation_expires_at=excluded.reservation_expires_at,cooldown_until=excluded.cooldown_until,updated_at=now()
  where public.crm_campaign_recipient_reservations.campaign_id=excluded.campaign_id
     or public.crm_campaign_recipient_reservations.reservation_expires_at<=now()
     or public.crm_campaign_recipient_reservations.cooldown_until<=now()
  returning id into reservation_id;
  return reservation_id;
end $$;
revoke all on function public.reserve_cofre_campaign_recipient(text, uuid, uuid, integer, integer) from public, anon, authenticated;
grant execute on function public.reserve_cofre_campaign_recipient(text, uuid, uuid, integer, integer) to service_role;

-- Lifecycle events are an automation-only journal. Paid is intentionally not
-- accepted here: only the financial confirmation path may write it.
create or replace function public.record_cofre_campaign_state(
  p_campaign_kind text, p_campaign_id uuid, p_product_key text, p_cnpj text,
  p_channel text, p_contact_key text, p_state text, p_metadata jsonb default '{}'::jsonb
)
returns public.crm_company_product_contacts
language plpgsql
security definer
set search_path = ''
as $$
declare
  empresa_id_value uuid;
  cnpj_value text := regexp_replace(coalesce(p_cnpj,''),'[^0-9]','','g');
  product_value text := lower(btrim(coalesce(p_product_key,'')));
  company_ref_value uuid;
  result_row public.crm_company_product_contacts;
  final_state text;
begin
  if (select auth.role()) <> 'service_role' then raise exception 'automation service required' using errcode = '42501'; end if;
  if p_campaign_kind='whatsapp' then select empresa_id into empresa_id_value from public.blast_campaigns where id=p_campaign_id;
  elsif p_campaign_kind='email' then select empresa_id into empresa_id_value from public.email_campaigns where id=p_campaign_id;
  else raise exception 'invalid campaign kind' using errcode='22023'; end if;
  if empresa_id_value is null or cnpj_value !~ '^[0-9]{14}$' or product_value !~ '^[a-z0-9][a-z0-9._-]{0,63}$'
    or p_channel not in ('whatsapp','email','other') or btrim(coalesce(p_contact_key,'')) !~ '^[a-f0-9]{64}$'
    or p_state not in ('new','contacted','responded','qualified','sold','returned','lost','blocked','opt_out')
    or jsonb_typeof(coalesce(p_metadata,'{}'::jsonb)) <> 'object' or octet_length(coalesce(p_metadata,'{}'::jsonb)::text)>8192 then
    raise exception 'invalid lifecycle payload' using errcode='22023';
  end if;
  final_state := case when p_state='opt_out' then 'blocked' else p_state end;
  insert into public.crm_company_refs (empresa_id,cnpj_digits,source_key,last_seen_at)
  values (empresa_id_value,cnpj_value,'cofre',now())
  on conflict (empresa_id,cnpj_digits) do update set last_seen_at=excluded.last_seen_at returning id into company_ref_value;
  insert into public.crm_company_product_contacts (empresa_id,company_ref_id,cnpj_digits,product_key,channel,contact_key,lifecycle_state,last_campaign_kind,last_campaign_id,last_actor_user_id,first_contacted_at,last_state_at,metadata)
  values (empresa_id_value,company_ref_value,cnpj_value,product_value,p_channel,btrim(p_contact_key),final_state,p_campaign_kind,p_campaign_id,null,case when final_state<>'new' then now() else null end,now(),coalesce(p_metadata,'{}'::jsonb))
  on conflict (empresa_id,product_key,cnpj_digits,channel,contact_key) do update set lifecycle_state=excluded.lifecycle_state,last_campaign_kind=excluded.last_campaign_kind,last_campaign_id=excluded.last_campaign_id,last_actor_user_id=null,first_contacted_at=coalesce(public.crm_company_product_contacts.first_contacted_at,excluded.first_contacted_at),last_state_at=now(),metadata=public.crm_company_product_contacts.metadata||excluded.metadata,updated_at=now()
  returning * into result_row;
  insert into public.crm_company_product_events (empresa_id,company_ref_id,cnpj_digits,product_key,channel,contact_key,event_type,campaign_kind,campaign_id,actor_user_id,metadata)
  values (empresa_id_value,company_ref_value,cnpj_value,product_value,p_channel,btrim(p_contact_key),p_state,p_campaign_kind,p_campaign_id,null,coalesce(p_metadata,'{}'::jsonb));
  if p_state in ('blocked','opt_out') then
    insert into private.crm_global_contact_blocks(channel,contact_key,reason_code,created_by)
    values (p_channel,btrim(p_contact_key),case when p_state='opt_out' then 'opt_out' else 'suppressed' end,null)
    on conflict(channel,contact_key) do update set active=true,reason_code=excluded.reason_code,revoked_at=null;
  end if;
  return result_row;
end $$;
revoke all on function public.record_cofre_campaign_state(text, uuid, text, text, text, text, text, jsonb) from public, anon, authenticated;
grant execute on function public.record_cofre_campaign_state(text, uuid, text, text, text, text, text, jsonb) to service_role;

-- Financial events use a distinct privileged path. The ERP/payment confirmation
-- worker is the only caller and supplies the immutable payment reference.
create or replace function public.record_cofre_financial_payment(
  p_empresa_id uuid, p_cnpj text, p_product_key text, p_channel text,
  p_contact_key text, p_payment_reference text, p_metadata jsonb default '{}'::jsonb
)
returns public.crm_company_product_contacts
language plpgsql security definer set search_path = '' as $$
declare v_cnpj text := regexp_replace(coalesce(p_cnpj,''),'[^0-9]','','g'); v_product text := lower(btrim(coalesce(p_product_key,''))); v_ref uuid; v_result public.crm_company_product_contacts;
begin
  if (select auth.role()) <> 'service_role' then raise exception 'financial service required' using errcode='42501'; end if;
  if v_cnpj !~ '^[0-9]{14}$' or v_product !~ '^[a-z0-9][a-z0-9._-]{0,63}$' or p_channel not in ('whatsapp','email','other') or btrim(coalesce(p_contact_key,'')) !~ '^[a-f0-9]{64}$' or char_length(btrim(coalesce(p_payment_reference,''))) not between 8 and 160 or jsonb_typeof(coalesce(p_metadata,'{}'::jsonb))<>'object' then raise exception 'invalid financial lifecycle payload' using errcode='22023'; end if;
  insert into public.crm_company_refs(empresa_id,cnpj_digits,source_key,last_seen_at) values(p_empresa_id,v_cnpj,'financeiro',now()) on conflict(empresa_id,cnpj_digits) do update set last_seen_at=excluded.last_seen_at returning id into v_ref;
  insert into public.crm_company_product_contacts(empresa_id,company_ref_id,cnpj_digits,product_key,channel,contact_key,lifecycle_state,last_state_at,metadata) values(p_empresa_id,v_ref,v_cnpj,v_product,p_channel,btrim(p_contact_key),'paid',now(),coalesce(p_metadata,'{}'::jsonb)||jsonb_build_object('payment_reference',p_payment_reference)) on conflict(empresa_id,product_key,cnpj_digits,channel,contact_key) do update set lifecycle_state='paid',last_state_at=now(),metadata=public.crm_company_product_contacts.metadata||excluded.metadata,updated_at=now() returning * into v_result;
  insert into public.crm_company_product_events(empresa_id,company_ref_id,cnpj_digits,product_key,channel,contact_key,event_type,metadata) values(p_empresa_id,v_ref,v_cnpj,v_product,p_channel,btrim(p_contact_key),'paid',coalesce(p_metadata,'{}'::jsonb)||jsonb_build_object('payment_reference',p_payment_reference));
  return v_result;
end $$;
revoke all on function public.record_cofre_financial_payment(uuid,text,text,text,text,text,jsonb) from public, anon, authenticated;
grant execute on function public.record_cofre_financial_payment(uuid,text,text,text,text,text,jsonb) to service_role;

commit;
