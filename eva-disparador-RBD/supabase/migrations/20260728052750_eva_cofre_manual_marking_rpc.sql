begin;

-- Production-only history brought into the repository on 2026-10-23. Production
-- (cuzhggjtfamlhdvbzafj) has this version recorded with these statements in
-- supabase_migrations.schema_migrations. Production already has this version, so
-- this file is never re-applied there; it exists only so a replay from zero
-- (CI db-local) matches production.
-- DML removed: none.

create or replace function public.record_cofre_manual_marking(
  p_empresa_id uuid,p_cnpj text,p_product_key text,p_channel text,p_contact_key text,p_event_type text,p_metadata jsonb default '{}'::jsonb,p_create_global_block boolean default false,p_block_reason text default null
) returns public.crm_company_product_contacts language plpgsql security definer set search_path='' as $$
declare
 v_cnpj text:=regexp_replace(coalesce(p_cnpj,''),'[^0-9]','','g'); v_product_key text:=lower(btrim(coalesce(p_product_key,''))); v_contact_key text:=lower(btrim(coalesce(p_contact_key,'')));
 v_company_ref_id uuid; v_state text; v_result public.crm_company_product_contacts;
begin
 if auth.uid() is null or not private.crm_can_manage_empresa(p_empresa_id) then raise exception 'tenant management access denied' using errcode='42501'; end if;
 if v_cnpj !~ '^[0-9]{14}$' or v_product_key !~ '^[a-z0-9][a-z0-9._-]{0,63}$' or p_channel not in ('whatsapp','email','other') or v_contact_key !~ '^[a-f0-9]{64}$' or p_event_type not in ('offered','contacted','sent','delivered','responded','qualified','proposal','sold','paid','returned','lost','blocked','opt_out') or jsonb_typeof(coalesce(p_metadata,'{}'::jsonb))<>'object' or octet_length(coalesce(p_metadata,'{}'::jsonb)::text)>8192 then raise exception 'invalid cofre marking payload' using errcode='22023'; end if;
 if not exists(select 1 from public.eva_product_catalog product where product.product_key=v_product_key and product.active) then raise exception 'active EVA product not found' using errcode='P0002'; end if;
 if p_create_global_block and coalesce(p_block_reason,'') not in ('opt_out','legal','procon','suppressed') then raise exception 'invalid global block reason' using errcode='22023'; end if;
 if p_create_global_block and p_event_type not in ('blocked','opt_out') then raise exception 'global block requires blocked or opt_out event' using errcode='22023'; end if;
 insert into public.crm_company_refs(empresa_id,cnpj_digits,source_key,last_seen_at) values(p_empresa_id,v_cnpj,'cofre',now()) on conflict(empresa_id,cnpj_digits) do update set last_seen_at=excluded.last_seen_at returning id into v_company_ref_id;
 v_state:=case p_event_type when 'offered' then 'contacted' when 'sent' then 'contacted' when 'delivered' then 'contacted' when 'proposal' then 'qualified' when 'opt_out' then 'blocked' else p_event_type end;
 if v_state not in ('contacted','responded','qualified','sold','paid','returned','lost','blocked') then v_state:='new'; end if;
 insert into public.crm_company_product_contacts(empresa_id,company_ref_id,cnpj_digits,product_key,channel,contact_key,lifecycle_state,last_actor_user_id,first_contacted_at,last_state_at,metadata)
 values(p_empresa_id,v_company_ref_id,v_cnpj,v_product_key,p_channel,v_contact_key,v_state,auth.uid(),case when v_state<>'new' then now() else null end,now(),coalesce(p_metadata,'{}'::jsonb))
 on conflict(empresa_id,product_key,cnpj_digits,channel,contact_key) do update set lifecycle_state=excluded.lifecycle_state,last_actor_user_id=excluded.last_actor_user_id,first_contacted_at=coalesce(public.crm_company_product_contacts.first_contacted_at,excluded.first_contacted_at),last_state_at=now(),metadata=public.crm_company_product_contacts.metadata||excluded.metadata,updated_at=now() returning * into v_result;
 insert into public.crm_company_product_events(empresa_id,company_ref_id,cnpj_digits,product_key,channel,contact_key,event_type,actor_user_id,metadata) values(p_empresa_id,v_company_ref_id,v_cnpj,v_product_key,p_channel,v_contact_key,p_event_type,auth.uid(),coalesce(p_metadata,'{}'::jsonb));
 if p_create_global_block then insert into private.crm_global_contact_blocks(channel,contact_key,reason_code,created_by) values(p_channel,v_contact_key,p_block_reason,auth.uid()) on conflict(channel,contact_key) do update set active=true,reason_code=excluded.reason_code,revoked_at=null; end if;
 return v_result;
end $$;
revoke all on function public.record_cofre_manual_marking(uuid,text,text,text,text,text,jsonb,boolean,text) from public,anon;
grant execute on function public.record_cofre_manual_marking(uuid,text,text,text,text,text,jsonb,boolean,text) to authenticated,service_role;

commit;
