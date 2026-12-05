begin;

insert into public.eva_command_catalog(command_type,domain,record_type,mutation_mode,required_capability,risk_class,requires_human_approval,external_effect)
values('clinic.native_terms.configure','CLINIC','PROVIDER_CONFIG','UPSERT_RECORD','org.manage','HIGH',true,false)
on conflict(command_type) do nothing;

create function public.eva_clinic_native_terms_get(p_empresa_id uuid,p_product_id uuid) returns jsonb
language plpgsql stable security definer set search_path=pg_catalog,private
as $$
declare v_actor uuid:=private.eva_resolve_profile_user_id(auth.uid()); v_metadata jsonb;
begin
  if v_actor is null or not coalesce(private.eva_profile_is_active(v_actor),false)
    or not coalesce(private.eva_is_c_level_owner(v_actor),false)
    or not coalesce(private.eva_has_capability(p_empresa_id,'org.manage',v_actor),false) then
    raise exception 'clinic_native_terms_owner_required' using errcode='42501';
  end if;
  select c.metadata into v_metadata from public.eva_clinic_product_config c
    join public.eva_products p on p.id=c.product_id and p.code='MOBIMEDICAL' and p.status='active'
    where c.empresa_id=p_empresa_id and c.product_id=p_product_id and c.provider_key='MOBIMEDICAL';
  if not found then raise exception 'clinic_native_config_required' using errcode='22023'; end if;
  return jsonb_build_object('version',v_metadata->>'nativePatientConsentVersion',
    'documentUrl',v_metadata->>'nativePatientConsentDocumentUrl','externalEffects',false);
end; $$;

create function public.eva_clinic_native_terms_configure(p_empresa_id uuid,p_product_id uuid,
  p_version text,p_document_url text,p_reason text,p_idempotency_key text) returns jsonb
language plpgsql security definer set search_path=pg_catalog,private
as $$
declare v_actor uuid:=private.eva_resolve_profile_user_id(auth.uid());
  v_config public.eva_clinic_product_config; v_command public.eva_commands;
  v_id uuid:=gen_random_uuid(); v_payload jsonb; v_result jsonb;
begin
  perform public.eva_clinic_native_terms_get(p_empresa_id,p_product_id);
  if char_length(btrim(coalesce(p_version,''))) not between 1 and 120
    or char_length(btrim(coalesce(p_document_url,''))) not between 10 and 2048
    or btrim(p_document_url) !~ '^https://[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?(/[^[:space:]?#]*)?$'
    or char_length(btrim(coalesce(p_reason,''))) not between 5 and 500
    or char_length(btrim(coalesce(p_idempotency_key,''))) not between 8 and 200 then
    raise exception 'clinic_native_terms_invalid' using errcode='22023';
  end if;
  select * into v_config from public.eva_clinic_product_config where empresa_id=p_empresa_id
    and product_id=p_product_id and provider_key='MOBIMEDICAL' for update;
  v_payload:=jsonb_build_object('version',btrim(p_version),'documentUrl',btrim(p_document_url),'reason',btrim(p_reason));
  select * into v_command from public.eva_commands where empresa_id=p_empresa_id
    and idempotency_key=btrim(p_idempotency_key);
  if found then
    if v_command.command_type is distinct from 'clinic.native_terms.configure'
      or v_command.actor_user_id is distinct from v_actor or v_command.product_id is distinct from p_product_id
      or v_command.payload is distinct from v_payload then
      raise exception 'clinic_native_terms_idempotency_conflict' using errcode='22023';
    end if;
    return v_command.result;
  end if;
  -- A version identifies immutable terms. A replacement document requires a new version.
  if v_config.metadata->>'nativePatientConsentVersion'=btrim(p_version)
    and v_config.metadata->>'nativePatientConsentDocumentUrl' is distinct from btrim(p_document_url) then
    raise exception 'clinic_native_terms_new_version_required' using errcode='22023';
  end if;
  if exists(select 1 from public.eva_commands where empresa_id=p_empresa_id and product_id=p_product_id
    and command_type='clinic.native_terms.configure' and payload->>'version'=btrim(p_version)
    and payload->>'documentUrl' is distinct from btrim(p_document_url)) then
    raise exception 'clinic_native_terms_new_version_required' using errcode='22023';
  end if;
  v_result:=v_payload-'reason'||jsonb_build_object('externalEffects',false,'commandId',v_id);
  insert into public.eva_commands(id,empresa_id,product_id,command_type,aggregate_type,aggregate_id,
    idempotency_key,payload,status,required_capability,risk_class,external_effect,dry_run,reason_code,
    result,actor_user_id,approved_by,approved_at)
  values(v_id,p_empresa_id,p_product_id,'clinic.native_terms.configure','clinic.provider_config',v_config.id,
    btrim(p_idempotency_key),v_payload,'EXECUTED','org.manage','HIGH',false,false,'CLEVEL_DECISION',
    v_result,v_actor,v_actor,now());
  update public.eva_clinic_product_config set metadata=metadata||jsonb_build_object(
    'nativePatientConsentVersion',btrim(p_version),'nativePatientConsentDocumentUrl',btrim(p_document_url)),
    updated_by=v_actor,updated_at=now() where id=v_config.id;
  insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,
    reason_code,payload,causation_id,actor_user_id)
  values(p_empresa_id,p_product_id,'clinic.provider_config',v_config.id,'clinic.native_terms.configured',
    'CLEVEL_DECISION',v_payload||jsonb_build_object('externalEffects',false),v_id,v_actor);
  return v_result;
end; $$;
revoke all on function public.eva_clinic_native_terms_get(uuid,uuid) from public,anon,service_role;
revoke all on function public.eva_clinic_native_terms_configure(uuid,uuid,text,text,text,text) from public,anon,service_role;
grant execute on function public.eva_clinic_native_terms_get(uuid,uuid) to authenticated;
grant execute on function public.eva_clinic_native_terms_configure(uuid,uuid,text,text,text,text) to authenticated;
commit;
