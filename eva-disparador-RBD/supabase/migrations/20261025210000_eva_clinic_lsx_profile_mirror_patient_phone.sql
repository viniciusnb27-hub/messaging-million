-- eva_clinic_lsx_cadastro_telefone_paciente_20261025: forward fix do espelho EVA → LSX (#782).
--
-- Caso real (cliente da MobiMedical com dois usuários): a identidade canônica do cliente
-- (eva_client_auth_links) não tem telefone confirmado; quem confirmou o telefone por OTP foi o
-- usuário do paciente da private.eva_patient_principal_bindings ACTIVE (phone_verified_at e
-- auth.users.phone_confirmed_at). O #782 só olhava a identidade canônica: espelhou nome e e-mail,
-- pulou o telefone, e o pedido aberto com o usuário do paciente foi pulado (auth_link_missing).
-- A adoção do pronto atendimento continuou em clinic_patient_adopt_phone_mismatch.
--
-- O que muda (o flag eva.clinic_lsx_phone_mirror continua decidindo tudo):
--   1. Telefone: o do usuário do paciente da principal binding ACTIVE com phone_verified_at, só
--      se confirmado por OTP no auth; sem essa binding, a regra do #782. Com a binding e sem
--      telefone confirmado, nenhum telefone sai (nunca o da identidade canônica).
--   2. Nome e e-mail: a identidade canônica, sem mudança.
--   3. Claim do worker: aceita o usuário do paciente vinculado por principal binding ACTIVE do
--      mesmo cliente; os dados continuam lidos da identidade canônica.
--   4. Gatilho AUTO: também enfileira o cliente quando o telefone muda no usuário do paciente.
-- Nenhuma tabela, GRANT ou flag novo.

begin;

-- Dados confirmados do titular. p_client escolhe a principal binding do cliente; sem ele, a da
-- identidade canônica (as duas colunas são únicas na tabela).
create function private.eva_clinic_lsx_profile_mirror_source(p_user uuid,p_client uuid)
returns jsonb language sql stable security invoker set search_path='' as $$
 select case when pb.id is null then s.src
  else (s.src-'phone')||jsonb_strip_nulls(jsonb_build_object('phone',
   case when pu.phone_confirmed_at is not null and pu.deleted_at is null and (pu.banned_until is null or pu.banned_until<=now())
    and length(regexp_replace(coalesce(pu.phone,''),'[^0-9]','','g')) between 10 and 13
    then regexp_replace(pu.phone,'[^0-9]','','g') end)) end
 from (select jsonb_strip_nulls(jsonb_build_object(
   'cpf',ip.cpf_digits,
   'name',case when length(v.meta_name)>=3 then v.meta_name when length(v.profile_name)>=3 then v.profile_name end,
   'email',case
    when ip.email is not null and u.email_confirmed_at is not null and lower(btrim(u.email))=lower(btrim(ip.email))
     and lower(btrim(ip.email)) ~ '^[^\s@]+@[^\s@]+\.[^\s@]+$' and lower(btrim(ip.email)) !~ '\.(invalid|local|test|example)$'
     then lower(btrim(ip.email))
    when v.contact_email ~ '^[^\s@]+@[^\s@]+\.[^\s@]+$' and v.contact_email !~ '\.(invalid|local|test|example)$' and length(v.contact_email)<=254
     then v.contact_email end,
   'phone',case when u.phone_confirmed_at is not null and length(v.profile_phone) between 10 and 13
    and regexp_replace(coalesce(u.phone,''),'[^0-9]','','g')=v.profile_phone then btrim(ip.phone) end)) src
  from public.eva_identity_profiles ip
  join auth.users u on u.id=ip.user_id
  cross join lateral (select
    left(btrim(regexp_replace(coalesce(u.raw_user_meta_data->>'full_name',''),'\s+',' ','g')),160) meta_name,
    left(btrim(regexp_replace(coalesce(ip.display_name,''),'\s+',' ','g')),160) profile_name,
    lower(btrim(coalesce(u.raw_user_meta_data->>'patient_contact_email',''))) contact_email,
    regexp_replace(coalesce(ip.phone,''),'[^0-9]','','g') profile_phone) v
  where ip.user_id=p_user and ip.status='active' and u.deleted_at is null
   and (u.banned_until is null or u.banned_until<=now())) s
 left join private.eva_patient_principal_bindings pb on pb.status='ACTIVE' and pb.phone_verified_at is not null
  and case when p_client is null then pb.canonical_identity_user_id=p_user else pb.client_id=p_client end
 left join auth.users pu on pu.id=pb.patient_auth_user_id;
$$;
revoke all on function private.eva_clinic_lsx_profile_mirror_source(uuid,uuid) from public,anon,authenticated,service_role;

-- A versão de um argumento (lote) passa a usar a mesma regra, pela binding da identidade canônica.
create or replace function private.eva_clinic_lsx_profile_mirror_source(p_user uuid)
returns jsonb language sql stable security invoker set search_path='' as $$
 select private.eva_clinic_lsx_profile_mirror_source(p_user,null);
$$;
revoke all on function private.eva_clinic_lsx_profile_mirror_source(uuid) from public,anon,authenticated,service_role;

-- Gatilho: também o usuário do paciente de uma principal binding ACTIVE. Nunca derruba a gravação.
create or replace function private.eva_clinic_lsx_profile_mirror_on_change()
returns trigger language plpgsql security definer set search_path='' as $$
declare v_user uuid; l record;
begin
 -- Campos lidos em comandos separados: NEW de auth.users não tem user_id.
 if tg_table_schema='auth' then v_user:=new.id; else v_user:=new.user_id; end if;
 begin
  for l in select al.empresa_id,al.client_id,cfg.product_id from public.eva_client_auth_links al
    join public.eva_clinic_product_config cfg on cfg.empresa_id=al.empresa_id and cfg.provider_key='MOBIMEDICAL' and cfg.enabled
    where al.user_id=v_user and al.status='ACTIVE'
   union
   select pb.empresa_id,pb.client_id,pb.product_id from private.eva_patient_principal_bindings pb
    join public.eva_clinic_product_config cfg on cfg.empresa_id=pb.empresa_id and cfg.product_id=pb.product_id
     and cfg.provider_key='MOBIMEDICAL' and cfg.enabled
    where pb.patient_auth_user_id=v_user and pb.status='ACTIVE' loop
   if private.eva_patient_plan_flag(l.empresa_id,'eva.clinic_lsx_phone_mirror') then
    perform private.eva_clinic_lsx_profile_mirror_enqueue(l.empresa_id,l.product_id,l.client_id,v_user,'AUTO',auth.uid());
   end if;
  end loop;
 exception when others then
  raise warning 'clinic_lsx_profile_mirror_enqueue_failed: %',sqlstate;
 end;
 return null;
end; $$;
revoke all on function private.eva_clinic_lsx_profile_mirror_on_change() from public,anon,authenticated,service_role;

-- Worker: o pedido pode ser da identidade canônica (auth link) ou do usuário do paciente da
-- principal binding ACTIVE do cliente; os dados vêm sempre da identidade canônica + telefone acima.
create or replace function public.eva_clinic_lsx_profile_mirror_claim(p_empresa_id uuid,p_product_id uuid,p_limit integer default 10)
returns jsonb language plpgsql security definer set search_path='' as $$
declare cfg public.eva_clinic_product_config; j private.eva_clinic_lsx_profile_mirror_jobs; v_src jsonb; v_tgt jsonb;
 v_code text; v_lease uuid; v_records jsonb:='[]'::jsonb; v_skipped integer:=0; v_canonical uuid;
begin
 if auth.role() is distinct from 'service_role' then raise exception 'Service role required' using errcode='42501'; end if;
 if p_empresa_id is null or p_product_id is null or p_limit is null or p_limit not between 1 and 25 then
  raise exception 'lsx_profile_mirror_scope_invalid' using errcode='22023'; end if;
 select config.* into cfg from public.eva_clinic_product_config config
  join public.eva_products product on product.id=config.product_id and product.code='MOBIMEDICAL' and product.status='active'
  join public.crm_empresas company on company.id=config.empresa_id and company.active
  where config.empresa_id=p_empresa_id and config.product_id=p_product_id and config.provider_key='MOBIMEDICAL' and config.enabled;
 if cfg.empresa_id is null then raise exception 'lsx_profile_mirror_scope_denied' using errcode='42501'; end if;
 if not private.eva_patient_plan_flag(p_empresa_id,'eva.clinic_lsx_phone_mirror') then
  return jsonb_build_object('enabled',false,'records','[]'::jsonb,'skipped',0,'externalEffects',false);
 end if;
 -- Lease vencido (worker morreu no meio): volta para a fila e conta como tentativa.
 for j in select * from private.eva_clinic_lsx_profile_mirror_jobs where empresa_id=p_empresa_id and product_id=p_product_id
   and status='RUNNING' and lease_until<now() for update skip locked loop
  perform private.eva_clinic_lsx_profile_mirror_close(j,'RETRY','lease_expired',null,j.fields);
 end loop;
 for j in select * from private.eva_clinic_lsx_profile_mirror_jobs where empresa_id=p_empresa_id and product_id=p_product_id
   and status='PENDING' and next_attempt_at<=now()
   order by (source='MANUAL') desc,next_attempt_at,id limit p_limit for update skip locked loop
  v_code:=null; v_tgt:=null; v_canonical:=null;
  select l.user_id into v_canonical from public.eva_client_auth_links l where l.empresa_id=j.empresa_id and l.client_id=j.client_id
   and l.user_id=j.user_id and l.status='ACTIVE';
  if v_canonical is null then
   select coalesce(l.user_id,pb.canonical_identity_user_id) into v_canonical from private.eva_patient_principal_bindings pb
    left join public.eva_client_auth_links l on l.empresa_id=pb.empresa_id and l.client_id=pb.client_id and l.status='ACTIVE'
    where pb.empresa_id=j.empresa_id and pb.product_id=j.product_id and pb.client_id=j.client_id
     and pb.patient_auth_user_id=j.user_id and pb.status='ACTIVE';
  end if;
  if v_canonical is null then v_code:='auth_link_missing'; end if;
  if v_code is null then
   v_src:=private.eva_clinic_lsx_profile_mirror_source(v_canonical,j.client_id);
   if v_src is null or not private.eva_clinic_valid_cpf(coalesce(v_src->>'cpf','')) then v_code:='cpf_missing_or_invalid';
   elsif not (v_src ?| array['name','email','phone']) then v_code:='no_confirmed_fields';
   end if;
  end if;
  if v_code is null then
   v_tgt:=private.eva_clinic_lsx_profile_mirror_target(j.empresa_id,j.product_id,j.client_id,v_src->>'cpf');
   v_code:=v_tgt->>'code';
  end if;
  if v_code is not null then
   perform private.eva_clinic_lsx_profile_mirror_close(j,'SKIPPED',v_code,null,'{}');
   v_skipped:=v_skipped+1;
   continue;
  end if;
  v_lease:=gen_random_uuid();
  update private.eva_clinic_lsx_profile_mirror_jobs set status='RUNNING',lease_id=v_lease,lease_until=now()+interval '3 minutes',
   updated_at=now() where id=j.id;
  v_records:=v_records||jsonb_build_array(jsonb_strip_nulls(jsonb_build_object('jobId',j.id,'leaseId',v_lease,'clientId',j.client_id,
   'dryRun',j.dry_run,'cpf',v_src->>'cpf','providerPatientId',v_tgt->>'providerPatientId','profile',v_src-'cpf')));
 end loop;
 return jsonb_build_object('enabled',true,'providerBaseUrl',cfg.base_url,'records',v_records,'skipped',v_skipped,'externalEffects',false);
end; $$;
revoke all on function public.eva_clinic_lsx_profile_mirror_claim(uuid,uuid,integer) from public,anon,authenticated;
grant execute on function public.eva_clinic_lsx_profile_mirror_claim(uuid,uuid,integer) to service_role;

notify pgrst,'reload schema';
commit;
