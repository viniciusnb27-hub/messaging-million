-- Explicit C-Level identity reconciliation. Never grants clinical entitlement,
-- changes a titular, calls a provider, or creates a second CRM person.
begin;

insert into public.eva_command_catalog(
 command_type,domain,record_type,mutation_mode,required_capability,
 risk_class,requires_human_approval,external_effect
) values ('clinic.auth-link.reconcile','CLINIC','AUTH_LINK','CUSTOM','org.manage','HIGH',true,false)
on conflict(command_type) do update set
 domain=excluded.domain,record_type=excluded.record_type,mutation_mode=excluded.mutation_mode,
 required_capability=excluded.required_capability,risk_class=excluded.risk_class,
 requires_human_approval=true,external_effect=false,active=true;

create function private.eva_clinic_auth_reconcile_assert(p_empresa_id uuid)
returns uuid language plpgsql stable security definer set search_path='' as $$
declare v_actor uuid:=auth.uid(); v_product uuid; v_n integer;
begin
 if v_actor is null
 or not exists(select 1 from public.profiles where id=v_actor and active)
 or not exists(select 1 from auth.users where id=v_actor
   and coalesce(banned_until,now()-interval '1 second')<now() and not coalesce(is_anonymous,false))
 or not coalesce(private.eva_is_member(p_empresa_id,v_actor),false)
 or not coalesce(private.eva_has_capability(p_empresa_id,'org.manage',v_actor),false)
 or not coalesce(private.eva_command_actor_is_clevel(v_actor),false) then
  raise exception 'clinic_reconcile_access_denied' using errcode='42501';
 end if;
 select count(*),(array_agg(c.product_id))[1] into v_n,v_product
 from public.eva_clinic_product_config c
 join public.crm_empresas e on e.id=c.empresa_id and e.active
 join public.eva_products p on p.id=c.product_id and p.code='MOBIMEDICAL' and p.status='active'
 where c.empresa_id=p_empresa_id and c.provider_key='MOBIMEDICAL';
 if v_n<>1 then raise exception 'clinic_reconcile_scope_unavailable' using errcode='42501'; end if;
 if not exists(select 1 from public.eva_command_catalog where
 command_type='clinic.auth-link.reconcile' and domain='CLINIC' and record_type='AUTH_LINK'
 and mutation_mode='CUSTOM' and required_capability='org.manage' and risk_class='HIGH'
 and requires_human_approval and not external_effect and active) then
  raise exception 'clinic_reconcile_catalog_unavailable' using errcode='42501';
 end if;
 return v_product;
end; $$;
revoke all on function private.eva_clinic_auth_reconcile_assert(uuid) from public,anon,authenticated,service_role;

create function private.eva_clinic_auth_reconcile_snapshot(p_empresa_id uuid,p_cpf text)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare v_product uuid; ip public.eva_identity_profiles; v_candidates jsonb; v_facts jsonb;
 v_phone text; v_n integer; v_cpf text:=regexp_replace(coalesce(p_cpf,''),'[^0-9]','','g');
begin
 v_product:=private.eva_clinic_auth_reconcile_assert(p_empresa_id);
 if not coalesce(private.eva_clinic_valid_cpf(v_cpf),false) then
  raise exception 'clinic_reconcile_identity_required' using errcode='22023';
 end if;
 select * into ip from public.eva_identity_profiles where cpf_digits=v_cpf;
 if not found or not coalesce(private.eva_patient_plan_actor(ip.user_id),false) then
  raise exception 'clinic_reconcile_identity_unavailable' using errcode='42501';
 end if;
 v_phone:=regexp_replace(coalesce(ip.phone,''),'[^0-9]','','g');
 if length(v_phone)<10 then raise exception 'clinic_reconcile_identity_unavailable' using errcode='42501'; end if;
 select count(*) into v_n from public.crm_leads l where l.empresa_id=p_empresa_id
 and regexp_replace(coalesce(l.contact_number,''),'[^0-9]','','g')=v_phone;
 if v_n>20 then raise exception 'clinic_reconcile_manual_review_required' using errcode='42501'; end if;
 select coalesce(jsonb_agg(jsonb_build_object(
  'clientId',l.id,'name',coalesce(l.contact_name,'Paciente'),
  'phoneMasked','***'||right(v_phone,4),'status',l.lifecycle_status,
  'blocked',l.lifecycle_status='archived'
   or (l.routed_product_id is not null and l.routed_product_id<>v_product)
   or exists(select 1 from public.eva_client_auth_links al where
    (al.empresa_id=p_empresa_id and al.client_id=l.id and (al.user_id<>ip.user_id or al.status<>'ACTIVE'))
    or (al.user_id=ip.user_id and (al.empresa_id<>p_empresa_id or al.client_id<>l.id or al.status<>'ACTIVE')))
   or exists(select 1 from public.eva_clinic_provider_bindings b where b.empresa_id=p_empresa_id
    and b.client_id=l.id and b.provider_key='MOBIMEDICAL'
    and (b.product_id<>v_product or b.status<>'ACTIVE' or b.last_verified_at is null
     or b.metadata->>'identityHashScheme' is distinct from 'sha256-cpf-digits-v1'
     or b.provider_client_ref_hash is distinct from encode(sha256(convert_to(ip.cpf_digits,'UTF8')),'hex')))
   or exists(select 1 from public.eva_finance_contracts fc join public.eva_finance_customers f on f.id=fc.customer_id
    where fc.empresa_id=p_empresa_id and fc.source_lead_id=l.id
     and (f.empresa_id<>p_empresa_id or f.person_kind<>'person'
      or regexp_replace(coalesce(f.document,''),'[^0-9]','','g')<>v_cpf))
   or exists(select 1 from public.eva_finance_customers f where f.empresa_id=p_empresa_id
    and f.source_lead_id=l.id and (f.person_kind<>'person'
     or regexp_replace(coalesce(f.document,''),'[^0-9]','','g')<>v_cpf))
 ) order by l.id),'[]'::jsonb) into v_candidates
 from public.crm_leads l where l.empresa_id=p_empresa_id
 and regexp_replace(coalesce(l.contact_number,''),'[^0-9]','','g')=v_phone;
 -- Hash complete operational rows; never return raw CPF, phone, or auth data.
 v_facts:=jsonb_build_object('identity',to_jsonb(ip),'productId',v_product,'candidates',v_candidates,
 'leads',(select coalesce(jsonb_agg(to_jsonb(l) order by l.id),'[]'::jsonb) from public.crm_leads l
  where l.empresa_id=p_empresa_id and regexp_replace(coalesce(l.contact_number,''),'[^0-9]','','g')=v_phone),
 'links',(select coalesce(jsonb_agg(to_jsonb(al) order by al.id),'[]'::jsonb) from public.eva_client_auth_links al
  where al.user_id=ip.user_id or (al.empresa_id=p_empresa_id and al.client_id in
   (select l.id from public.crm_leads l where l.empresa_id=p_empresa_id
    and regexp_replace(coalesce(l.contact_number,''),'[^0-9]','','g')=v_phone))));
 return jsonb_build_object('empresaId',p_empresa_id,'userId',ip.user_id,
 'displayName',coalesce(ip.display_name,'Paciente'),'cpfMasked','***.***.***-'||right(v_cpf,2),
 'phoneMasked','***'||right(v_phone,4),'candidates',v_candidates,
 'fingerprint',encode(sha256(convert_to(v_facts::text,'UTF8')),'hex'),'externalEffects',false);
end; $$;
revoke all on function private.eva_clinic_auth_reconcile_snapshot(uuid,text) from public,anon,authenticated,service_role;

create function public.eva_clinic_auth_reconcile_preview(p_empresa_id uuid,p_cpf text)
returns jsonb language sql stable security invoker set search_path='' as $$
 select private.eva_clinic_auth_reconcile_snapshot(p_empresa_id,p_cpf);
$$;
revoke all on function public.eva_clinic_auth_reconcile_preview(uuid,text) from public,anon,service_role;
grant execute on function public.eva_clinic_auth_reconcile_preview(uuid,text) to authenticated;
grant execute on function private.eva_clinic_auth_reconcile_snapshot(uuid,text) to authenticated;

create function private.eva_clinic_auth_reconcile_confirm(
 p_empresa_id uuid,p_user_id uuid,p_client_id uuid,p_expected_fingerprint text,
 p_reason text,p_idempotency_key uuid
) returns jsonb language plpgsql security definer set search_path='' as $$
declare v_product uuid; v_actor uuid:=auth.uid(); ip public.eva_identity_profiles;
 l public.crm_leads; al public.eva_client_auth_links; c public.eva_commands;
 v_snapshot jsonb; v_receipt jsonb; v_payload jsonb; v_id uuid:=gen_random_uuid();
 v_key text:='clinic-reconcile:'||p_idempotency_key::text;
begin
 v_product:=private.eva_clinic_auth_reconcile_assert(p_empresa_id);
 if p_user_id is null or p_client_id is null or p_idempotency_key is null
 or p_expected_fingerprint is null or p_expected_fingerprint!~'^[0-9a-f]{64}$'
 or length(btrim(coalesce(p_reason,''))) not between 15 and 500 then
  raise exception 'clinic_reconcile_confirmation_required' using errcode='22023';
 end if;
 perform pg_advisory_xact_lock(hashtextextended('clinic-reconcile-key:'||p_empresa_id||':'||v_key,0));
 -- Share the patient self-materialization lock; serialize customer link decisions.
 perform pg_advisory_xact_lock(hashtextextended('patient-plan-client:'||p_user_id::text,0));
 perform pg_advisory_xact_lock(hashtextextended('clinic-reconcile-client:'||p_empresa_id||':'||p_client_id,0));
 select * into ip from public.eva_identity_profiles where user_id=p_user_id for update;
 if not found then
  raise exception 'clinic_reconcile_identity_unavailable' using errcode='42501';
 end if;
 -- Prevent identity/phone changes during the decision.
 perform 1 from auth.users where id=p_user_id for share;
 perform 1 from public.profiles where id=p_user_id for share;
 if not coalesce(private.eva_patient_plan_actor(p_user_id),false) then
  raise exception 'clinic_reconcile_identity_unavailable' using errcode='42501';
 end if;
 select * into l from public.crm_leads where id=p_client_id and empresa_id=p_empresa_id for update;
 if not found or l.lifecycle_status='archived'
 or (l.routed_product_id is not null and l.routed_product_id<>v_product)
 or regexp_replace(coalesce(l.contact_number,''),'[^0-9]','','g')
  is distinct from regexp_replace(coalesce(ip.phone,''),'[^0-9]','','g') then
  raise exception 'clinic_reconcile_target_denied' using errcode='42501';
 end if;
 v_payload:=jsonb_build_object('userId',p_user_id,'clientId',p_client_id,
 'fingerprint',p_expected_fingerprint,'reason',btrim(p_reason),'samePersonConfirmed',true);
 perform 1 from public.eva_client_auth_links where user_id=p_user_id
  or (empresa_id=p_empresa_id and client_id=p_client_id) for share;
 perform 1 from public.eva_clinic_provider_bindings where empresa_id=p_empresa_id
  and client_id=p_client_id for share;
 perform 1 from public.eva_finance_contracts where empresa_id=p_empresa_id
  and source_lead_id=p_client_id for share;
 perform 1 from public.eva_finance_customers where (empresa_id=p_empresa_id and source_lead_id=p_client_id) or id in
  (select customer_id from public.eva_finance_contracts where empresa_id=p_empresa_id
   and source_lead_id=p_client_id) for share;
 v_snapshot:=private.eva_clinic_auth_reconcile_snapshot(p_empresa_id,ip.cpf_digits);
 if not exists(select 1 from jsonb_array_elements(v_snapshot->'candidates') x
  where x->>'clientId'=p_client_id::text and x->>'blocked'='false') then
  raise exception 'clinic_reconcile_target_denied' using errcode='42501';
 end if;
 select * into c from public.eva_commands where empresa_id=p_empresa_id
 and command_type='clinic.auth-link.reconcile' and idempotency_key=v_key for update;
 if found then
  if c.actor_user_id is distinct from v_actor or c.payload is distinct from v_payload
   or c.status<>'EXECUTED' or not exists(select 1 from public.eva_client_auth_links
    where id=(c.result->>'authLinkId')::uuid and empresa_id=p_empresa_id
     and client_id=p_client_id and user_id=p_user_id and status='ACTIVE') then
   raise exception 'clinic_reconcile_replay_denied' using errcode='42501';
  end if;
  return c.result;
 end if;
 if v_snapshot->>'fingerprint' is distinct from p_expected_fingerprint then
  raise exception 'clinic_reconcile_preview_stale' using errcode='40001';
 end if;
 insert into public.eva_client_auth_links(empresa_id,client_id,user_id,status,created_by)
 values(p_empresa_id,p_client_id,p_user_id,'ACTIVE',v_actor)
 on conflict do nothing returning * into al;
 if al.id is null then
  select * into al from public.eva_client_auth_links where empresa_id=p_empresa_id
   and client_id=p_client_id and user_id=p_user_id and status='ACTIVE';
  if not found then raise exception 'clinic_reconcile_link_conflict' using errcode='42501'; end if;
 end if;
 v_receipt:=jsonb_build_object('status','COMPLETED','clientId',p_client_id,'userId',p_user_id,
 'authLinkId',al.id,'commandId',v_id,'externalEffects',false);
 insert into public.eva_commands(
 id,empresa_id,product_id,command_type,aggregate_type,aggregate_id,idempotency_key,payload,
 status,required_capability,risk_class,external_effect,reason_code,actor_user_id,result
 ) values(v_id,p_empresa_id,v_product,'clinic.auth-link.reconcile','clinic.auth_link',al.id,
 v_key,v_payload,'EXECUTED','org.manage','HIGH',false,'CLEVEL_DECISION',v_actor,v_receipt);
 insert into public.eva_event_ledger(
 empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,causation_id,actor_user_id
 ) values(p_empresa_id,v_product,'clinic.auth_link',al.id,'clinic.auth_link.reconciled','CLEVEL_DECISION',
 jsonb_build_object('clientId',p_client_id,'userId',p_user_id,'externalEffects',false),v_id,v_actor);
 return v_receipt;
end; $$;
revoke all on function private.eva_clinic_auth_reconcile_confirm(uuid,uuid,uuid,text,text,uuid)
 from public,anon,authenticated,service_role;
grant execute on function private.eva_clinic_auth_reconcile_confirm(uuid,uuid,uuid,text,text,uuid) to authenticated;

create function public.eva_clinic_auth_reconcile_confirm(
 p_empresa_id uuid,p_user_id uuid,p_client_id uuid,p_expected_fingerprint text,
 p_reason text,p_idempotency_key uuid
) returns jsonb language sql security invoker set search_path='' as $$
 select private.eva_clinic_auth_reconcile_confirm(
 p_empresa_id,p_user_id,p_client_id,p_expected_fingerprint,p_reason,p_idempotency_key);
$$;
revoke all on function public.eva_clinic_auth_reconcile_confirm(uuid,uuid,uuid,text,text,uuid) from public,anon,service_role;
grant execute on function public.eva_clinic_auth_reconcile_confirm(uuid,uuid,uuid,text,text,uuid) to authenticated;
commit;
