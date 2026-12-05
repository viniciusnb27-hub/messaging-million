-- One Asaas customer per CPF/CNPJ and Asaas account (PAC-02, 2026-10-23).
--
-- Every door that charges (patient plan, CRM sale, nominal PIX) looked the
-- customer up and, finding none, created one. Two requests of the same
-- person at the same time both found none and both created: one more
-- duplicate in an account that already has old ones. The Edge helper
-- _shared/asaas-customer.ts now asks this table first:
--   * MAPPED: the customer already chosen for this document is reused;
--   * LEASED: this request alone may search/choose/create for 60 seconds,
--     then records the customer;
--   * BUSY: another request holds the lease; this one fails closed, with no
--     provider write, and the person tries again.
-- Neither the API key nor the document is stored: the account is a SHA-256 of
-- the key (with a fixed prefix) and the person a SHA-256 of the digits.
--
-- SECURITY DEFINER: the table is private and the service role has no table
-- privilege (same pattern as the finance commands); EXECUTE only to
-- service_role, and each function checks auth.role() again.
create table private.eva_asaas_customer_links (
  account_scope text not null check (account_scope ~ '^[0-9a-f]{64}$'),
  document_sha256 text not null check (document_sha256 ~ '^[0-9a-f]{64}$'),
  customer_id text check (customer_id is null or customer_id ~ '^[A-Za-z0-9_-]{1,100}$'),
  lease_token uuid,
  lease_until timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  primary key (account_scope, document_sha256)
);
alter table private.eva_asaas_customer_links enable row level security;
revoke all on table private.eva_asaas_customer_links from public, anon, authenticated, service_role;
create policy eva_asaas_customer_links_no_client_access on private.eva_asaas_customer_links
  as restrictive for all to public using (false) with check (false);

create function public.eva_asaas_customer_claim(
  p_account_scope text,
  p_document_sha256 text,
  p_stale_customer_id text default null
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare link private.eva_asaas_customer_links;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode = '42501';
  end if;
  if coalesce(p_account_scope, '') !~ '^[0-9a-f]{64}$' or coalesce(p_document_sha256, '') !~ '^[0-9a-f]{64}$' then
    raise exception 'asaas_customer_link_invalid' using errcode = '22023';
  end if;
  insert into private.eva_asaas_customer_links(account_scope, document_sha256)
  values (p_account_scope, p_document_sha256) on conflict do nothing;
  select * into strict link from private.eva_asaas_customer_links
   where account_scope = p_account_scope and document_sha256 = p_document_sha256 for update;
  -- The caller found the mapped customer deleted or changed in Asaas.
  if p_stale_customer_id is not null and link.customer_id = p_stale_customer_id then
    update private.eva_asaas_customer_links set customer_id = null, updated_at = now()
     where account_scope = p_account_scope and document_sha256 = p_document_sha256 returning * into link;
  end if;
  if link.customer_id is not null then
    return jsonb_build_object('status', 'MAPPED', 'customerId', link.customer_id);
  end if;
  if link.lease_until > now() then
    return jsonb_build_object('status', 'BUSY');
  end if;
  update private.eva_asaas_customer_links
     set lease_token = gen_random_uuid(), lease_until = now() + interval '60 seconds', updated_at = now()
   where account_scope = p_account_scope and document_sha256 = p_document_sha256 returning * into link;
  return jsonb_build_object('status', 'LEASED', 'leaseToken', link.lease_token);
end; $$;

create function public.eva_asaas_customer_record(
  p_account_scope text,
  p_document_sha256 text,
  p_customer_id text,
  p_lease_token uuid
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare link private.eva_asaas_customer_links;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode = '42501';
  end if;
  if coalesce(p_customer_id, '') !~ '^[A-Za-z0-9_-]{1,100}$' then
    raise exception 'asaas_customer_link_invalid' using errcode = '22023';
  end if;
  select * into link from private.eva_asaas_customer_links
   where account_scope = p_account_scope and document_sha256 = p_document_sha256 for update;
  if link.account_scope is null then
    raise exception 'asaas_customer_link_missing' using errcode = '22023';
  end if;
  -- The first recorded customer wins; a late writer reads it back.
  if link.customer_id is not null then
    return jsonb_build_object('status', 'MAPPED', 'customerId', link.customer_id);
  end if;
  if link.lease_until > now() and link.lease_token is distinct from p_lease_token then
    raise exception 'asaas_customer_lease_lost' using errcode = '55P03';
  end if;
  update private.eva_asaas_customer_links
     set customer_id = p_customer_id, lease_token = null, lease_until = null, updated_at = now()
   where account_scope = p_account_scope and document_sha256 = p_document_sha256;
  return jsonb_build_object('status', 'MAPPED', 'customerId', p_customer_id);
end; $$;

revoke all on function public.eva_asaas_customer_claim(text, text, text) from public, anon, authenticated;
revoke all on function public.eva_asaas_customer_record(text, text, text, uuid) from public, anon, authenticated;
grant execute on function public.eva_asaas_customer_claim(text, text, text) to service_role;
grant execute on function public.eva_asaas_customer_record(text, text, text, uuid) to service_role;
