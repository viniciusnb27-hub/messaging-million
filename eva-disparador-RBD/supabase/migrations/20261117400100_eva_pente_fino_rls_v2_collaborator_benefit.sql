-- Pente fino 09/11 (lote RLS v2): cortesia de colaborador concedida só pelo dono da EVA.
--
-- Decisão do dono (09/11): a cortesia vale para toda a equipe da EVA e das franquias, então a
-- elegibilidade continua global (private.eva_collaborator_eligible, sem exigir vínculo com a empresa
-- que concede). O que muda é QUEM concede. Em 20261019210000, eva_collaborator_benefit_grant e
-- eva_collaborator_benefit_grant_all aceitavam qualquer Diretoria de qualquer empresa com MobiMedical
-- configurada (private.eva_patient_principal_assert). Agora, além disso, exigem o dono singleton da
-- EVA (private.eva_c_level_owner via private.eva_is_active_single_owner); como eva_patient_principal_assert
-- já exige que ele seja Diretoria (membro ativo) da empresa, só a empresa da EVA em que o dono está
-- concede. Fora disso: collaborator_benefit_owner_required (42501). A liberação prévia por hash do CPF
-- (public.eva_collaborator_benefit_set, 20261027210000) passa a exigir o mesmo dono.
-- Também: private.eva_collaborator_benefit_grant_one não grava mais eva_identity_profiles.phone (global)
-- a partir de p_phone, e private.eva_collaborator_benefit_target passa a usar só o telefone da
-- identidade: sem ele, PHONE_MISSING (o portal exige phone(auth.users)=phone(identidade), 20261011032235,
-- e p_phone ligaria a conta a qualquer lead da empresa com aquele número). p_phone só confere
-- (PHONE_DIFFERS). Revoke e overview ficam como estão (próximo lote).
-- Mesmas assinaturas, GRANTs e search_path; sem efeito externo.

begin;

-- SECURITY DEFINER (justificativa): lê identidade, vínculos e leads sem GRANT para a API; sem acesso pela
-- API (revoke de todos), chamada só pelas RPCs da cortesia.
create or replace function private.eva_collaborator_benefit_target(p_empresa uuid,p_user uuid,p_phone text)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare ip public.eva_identity_profiles; v_phone text; v_given text; v_link public.eva_client_auth_links; v_lead uuid;
  v_leads integer; blockers text[]:=array[]::text[];
begin
  select * into ip from public.eva_identity_profiles where user_id=p_user;
  if ip.user_id is null or ip.eva_role='client' then
    return jsonb_build_object('blockers',jsonb_build_array('NOT_A_COLLABORATOR'));
  end if;
  if not private.eva_collaborator_eligible(p_user) then blockers:=array_append(blockers,'NOT_ELIGIBLE'); end if;
  if not coalesce(private.eva_clinic_valid_cpf(ip.cpf_digits),false) then blockers:=array_append(blockers,'CPF_MISSING'); end if;
  -- 20261117400100: só o telefone da identidade conta; p_phone nunca substitui o telefone ausente.
  v_phone:=private.eva_patient_principal_phone(ip.phone);
  v_given:=private.eva_patient_principal_phone(p_phone);
  if v_phone is null then blockers:=array_append(blockers,'PHONE_MISSING');
  elsif v_given is not null and v_given<>v_phone then
    blockers:=array_append(blockers,'PHONE_DIFFERS');
  elsif exists(select 1 from public.eva_identity_profiles o where o.user_id<>p_user
      and private.eva_patient_principal_phone(o.phone)=v_phone) then
    blockers:=array_append(blockers,'PHONE_IN_USE');
  end if;
  select * into v_link from public.eva_client_auth_links where empresa_id=p_empresa and user_id=p_user;
  if v_link.id is not null then
    if v_link.status<>'ACTIVE' then blockers:=array_append(blockers,'LEAD_LINK_INACTIVE'); else v_lead:=v_link.client_id; end if;
  elsif v_phone is not null then
    select count(*),(array_agg(l.id order by l.id))[1] into v_leads,v_lead from public.crm_leads l
      where l.empresa_id=p_empresa and l.lifecycle_status<>'archived'
        and private.eva_patient_principal_phone(l.contact_number)=v_phone;
    if v_leads=0 then blockers:=array_append(blockers,'LEAD_MISSING'); v_lead:=null;
    elsif v_leads>1 then blockers:=array_append(blockers,'LEAD_AMBIGUOUS'); v_lead:=null;
    elsif exists(select 1 from public.eva_client_auth_links a where a.empresa_id=p_empresa and a.client_id=v_lead) then
      blockers:=array_append(blockers,'LEAD_LINKED_TO_ANOTHER_ACCOUNT'); v_lead:=null;
    end if;
  end if;
  return jsonb_build_object('blockers',to_jsonb(blockers),'phone',v_phone,'clientId',v_lead,
    'linkExists',v_link.id is not null,'cpfSha256',case when coalesce(private.eva_clinic_valid_cpf(ip.cpf_digits),false)
      then encode(extensions.digest(ip.cpf_digits,'sha256'),'hex') end);
end; $$;
revoke all on function private.eva_collaborator_benefit_target(uuid,uuid,text) from public,anon,authenticated,service_role;

-- SECURITY DEFINER (justificativa): grava benefício, vínculo e direito em private sem GRANT; sem acesso
-- pela API (revoke de todos), chamada só pelas RPCs do dono.
create or replace function private.eva_collaborator_benefit_grant_one(p_empresa uuid,p_product uuid,p_user uuid,p_phone text,p_reason text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare t jsonb; b private.eva_collaborator_benefits; v_command uuid; v_id uuid:=gen_random_uuid();
begin
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('collaborator-benefit:'||p_user,0));
  select * into b from private.eva_collaborator_benefits
    where empresa_id=p_empresa and product_id=p_product and collaborator_user_id=p_user and revoked_at is null;
  if b.id is not null then
    return jsonb_build_object('userId',p_user,'status','GRANTED','benefitId',b.id,'replayed',true);
  end if;
  t:=private.eva_collaborator_benefit_target(p_empresa,p_user,p_phone);
  if jsonb_array_length(t->'blockers')>0 then
    return jsonb_build_object('userId',p_user,'status','BLOCKED','blockers',t->'blockers');
  end if;
  if exists(select 1 from private.eva_collaborator_benefits where empresa_id=p_empresa and product_id=p_product
      and beneficiary_client_id=(t->>'clientId')::uuid and revoked_at is null) then
    return jsonb_build_object('userId',p_user,'status','BLOCKED','blockers',jsonb_build_array('LEAD_ALREADY_COVERED'));
  end if;
  v_command:=private.eva_collaborator_benefit_command(p_empresa,p_product,'grant',p_user,p_reason,
    jsonb_build_object('benefitId',v_id,'clientId',t->>'clientId','phoneSet',false,
      'linkCreated',not (t->>'linkExists')::boolean));
  -- 20261117400100: o lead vem do telefone da identidade; p_phone só confere e o telefone global não muda aqui.
  if not (t->>'linkExists')::boolean then
    insert into public.eva_client_auth_links(empresa_id,client_id,user_id,status,created_by)
    values(p_empresa,(t->>'clientId')::uuid,p_user,'ACTIVE',auth.uid());
  end if;
  insert into private.eva_collaborator_benefits(id,empresa_id,product_id,collaborator_user_id,beneficiary_client_id,cpf_sha256,
    granted_by_user_id,grant_command_id)
  values(v_id,p_empresa,p_product,p_user,(t->>'clientId')::uuid,t->>'cpfSha256',auth.uid(),v_command);
  insert into public.eva_clinic_entitlements(empresa_id,product_id,client_id,entitlement_type,status,remaining_uses,
    valid_from,valid_until,source_ref,metadata)
  values(p_empresa,p_product,(t->>'clientId')::uuid,'PA','ACTIVE',null,now(),null,'collaborator-benefit:'||v_id::text,
    jsonb_build_object('collaboratorBenefitId',v_id))
  on conflict do nothing;
  return jsonb_build_object('userId',p_user,'status','GRANTED','benefitId',v_id,'replayed',false);
end; $$;
revoke all on function private.eva_collaborator_benefit_grant_one(uuid,uuid,uuid,text,text) from public,anon,authenticated,service_role;

-- SECURITY DEFINER (justificativa): concede a cortesia a um colaborador; exige a Diretoria da empresa
-- (eva_patient_principal_assert) E o dono singleton da EVA. authenticated executa, anon e service_role não.
create or replace function public.eva_collaborator_benefit_grant(p_empresa uuid,p_user_id uuid,p_reason text,p_phone text default null)
returns jsonb language plpgsql security definer set search_path='' as $$
declare v_product uuid:=private.eva_patient_principal_assert(p_empresa);
begin
  if not coalesce(private.eva_is_active_single_owner(auth.uid()),false) then
    raise exception 'collaborator_benefit_owner_required' using errcode='42501';
  end if;
  perform private.eva_collaborator_benefit_reason(p_reason);
  if p_user_id is null then raise exception 'collaborator_benefit_user_required' using errcode='22023'; end if;
  return private.eva_collaborator_benefit_grant_one(p_empresa,v_product,p_user_id,p_phone,p_reason)||jsonb_build_object('externalEffects',false);
end; $$;
revoke all on function public.eva_collaborator_benefit_grant(uuid,uuid,text,text) from public,anon,service_role;
grant execute on function public.eva_collaborator_benefit_grant(uuid,uuid,text,text) to authenticated;

-- SECURITY DEFINER (justificativa): concede em lote a toda a equipe elegível (EVA e franquias, regra
-- global); exige a Diretoria da empresa E o dono singleton da EVA. authenticated executa, anon e
-- service_role não.
create or replace function public.eva_collaborator_benefit_grant_all(p_empresa uuid,p_reason text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare v_product uuid:=private.eva_patient_principal_assert(p_empresa); r record; results jsonb:='[]'::jsonb;
begin
  if not coalesce(private.eva_is_active_single_owner(auth.uid()),false) then
    raise exception 'collaborator_benefit_owner_required' using errcode='42501';
  end if;
  perform private.eva_collaborator_benefit_reason(p_reason);
  for r in select i.user_id from public.eva_identity_profiles i
    where i.eva_role<>'client' and i.status='active' order by i.user_id loop
    results:=results||jsonb_build_array(private.eva_collaborator_benefit_grant_one(p_empresa,v_product,r.user_id,null,p_reason));
  end loop;
  return jsonb_build_object('results',results,
    'granted',(select count(*) from jsonb_array_elements(results) x where x->>'status'='GRANTED' and x->>'replayed'='false'),
    'blocked',(select count(*) from jsonb_array_elements(results) x where x->>'status'='BLOCKED'),
    'externalEffects',false);
end; $$;
revoke all on function public.eva_collaborator_benefit_grant_all(uuid,text) from public,anon,service_role;
grant execute on function public.eva_collaborator_benefit_grant_all(uuid,text) to authenticated;

-- SECURITY DEFINER (justificativa): a tabela private.eva_collaborator_benefit_grants não tem GRANT para a
-- API; exige a Diretoria da empresa (eva_patient_principal_assert) E o dono singleton da EVA, como o grant.
-- authenticated executa, anon e service_role não. Corpo igual a 20261027210000 fora a checagem do dono.
create or replace function public.eva_collaborator_benefit_set(p_empresa uuid, p_label text, p_cpf_key_hash text, p_enabled boolean)
returns jsonb language plpgsql security definer set search_path='' as $$
declare v_product uuid:=private.eva_patient_principal_assert(p_empresa); g private.eva_collaborator_benefit_grants;
begin
  if not coalesce(private.eva_is_active_single_owner(auth.uid()),false) then
    raise exception 'collaborator_benefit_owner_required' using errcode='42501';
  end if;
  if p_enabled is null or p_label is null or char_length(btrim(p_label)) not between 2 and 40
     or p_cpf_key_hash is null or p_cpf_key_hash !~ '^[0-9a-f]{64}$' then
    raise exception 'collaborator_benefit_invalid' using errcode='22023'; end if;
  select * into g from private.eva_collaborator_benefit_grants
    where empresa_id=p_empresa and cpf_key_hash=p_cpf_key_hash for update;
  if p_enabled then
    if not private.eva_patient_plan_flag(p_empresa,'eva.collaborator_benefit') then
      raise exception 'collaborator_benefit_disabled' using errcode='42501'; end if;
    if g.id is null then
      insert into private.eva_collaborator_benefit_grants(empresa_id,label,cpf_key_hash,created_by)
        values (p_empresa,btrim(p_label),p_cpf_key_hash,auth.uid()) returning * into g;
      return jsonb_build_object('outcome','CREATED','status',g.status);
    end if;
    if g.status='REVOGADO' then
      update private.eva_collaborator_benefit_grants set status=case when client_id is null then 'AGUARDANDO_CONTA' else 'LIBERADO' end,
        revoked_at=null where id=g.id returning * into g;
      return jsonb_build_object('outcome','REOPENED','status',g.status);
    end if;
    return jsonb_build_object('outcome','EXISTING','status',g.status);
  end if;
  if g.id is null then return jsonb_build_object('outcome','NOT_FOUND'); end if;
  if g.status='REVOGADO' then return jsonb_build_object('outcome','ALREADY_OFF','status',g.status); end if;
  update private.eva_collaborator_benefit_grants set status='REVOGADO', revoked_at=now() where id=g.id;
  return jsonb_build_object('outcome','REVOKED','status','REVOGADO');
end $$;
comment on function public.eva_collaborator_benefit_set(uuid,text,text,boolean) is
  'Registra ou revoga a liberação do benefício colaborador (por hash do CPF). Nunca cria conta nem PIN. DEFINER: tabela privada; autoriza a Diretoria e o dono singleton da EVA dentro.';
revoke all on function public.eva_collaborator_benefit_set(uuid,text,text,boolean) from public,anon,service_role;
grant execute on function public.eva_collaborator_benefit_set(uuid,text,text,boolean) to authenticated;

notify pgrst, 'reload schema';
commit;
