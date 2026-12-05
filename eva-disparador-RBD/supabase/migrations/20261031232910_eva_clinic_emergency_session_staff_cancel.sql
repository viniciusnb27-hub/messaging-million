-- Equipe encerra pelo CRM o pronto atendimento de um paciente que ainda espera na fila (29/10).
--
-- Usa o mesmo encerramento do paciente (20261031232900, PR #999): a mesma chamada à clínica
-- parceira (cancel-emergency-consultation), o mesmo recibo terminal e as mesmas regras de
-- crédito. O caminho do paciente não muda: a equipe tem RPCs próprias, flag própria e um
-- evento de auditoria próprio.
--
-- Permissão (desenho):
-- * Capacidade nova e estreita clinic.pa.cancel. O catálogo não tinha capacidade de clínica
--   que servisse: org.manage é administração da empresa inteira (só o dono a tem) e as
--   leituras da Diretoria não autorizam efeito externo.
-- * Concedida por padrão, em private.eva_effective_capabilities, a quem tem papel global
--   c_level, admin ou supervisor E é membro ativo da empresa. Vendedor, gerente de vendas,
--   franqueado e cliente não recebem. O dono (C-Level único) já tem tudo pelo curinga. Um
--   override "grant" de eva_user_capability_overrides dá a capacidade a outra pessoa, e um
--   "deny" a tira de quem a recebeu pelo papel.
-- * private.eva_clinic_emergency_staff_cancel_authority confere tudo sem o atalho do
--   service_role de eva_has_capability: perfil ativo, sem ser login de paciente separado,
--   empresa ativa, membro ativo (ou o dono) e a capacidade. Na sessão de paciente de um
--   usuário da equipe (alias, 20261029460000) eva_is_member e eva_is_c_level_owner respondem
--   false e a função também confere eva_clevel_patient_staff_authority: nenhuma autoridade.
--   Esse estado da sessão só existe sob o JWT do usuário, por isso a Edge primeiro chama
--   public.eva_clinic_emergency_staff_cancel_authorize com o JWT dele.
-- * Isolamento: o cliente tem de ser um lead da mesma empresa; a sessão encerrada tem de ser
--   da empresa em que a capacidade vale.
-- * Alcance (private.eva_clinic_emergency_staff_cancel_scope): o dono, a Diretoria (C_LEVEL)
--   e o ADMIN valem para todo cliente da empresa. O SUPERVISOR e quem recebeu a capacidade
--   por override (GRANT) só para o cliente que já leem na Visão 360
--   (private.eva_can_read_customer360: o lead deles ou o de um vendedor da equipe que
--   supervisionam). Ninguém encerra o PA de um paciente que não enxerga.
--
-- Esta migration acrescenta:
-- 0. A flag por empresa eva.clinic_staff_cancel_pa, desligada. Desligada, não há alvo (motivo
--    feature_disabled): a Edge não chama a clínica e o CRM não mostra a ação. Independe da
--    flag do paciente.
-- 1. A capacidade clinic.pa.cancel em private.eva_effective_capabilities, por remendo de
--    trecho exato (mesmo OID, dono, ACL e atributos; corpo inesperado aborta a migration).
-- 2. private.eva_clinic_emergency_staff_cancel_reasons: o motivo digitado (10 a 300
--    caracteres), um por sessão encerrada pela equipe. Tabela private, RLS ligada com policy
--    que nega tudo e nenhum GRANT: o texto livre pode ter dado pessoal e não vai para o
--    eva_event_ledger (que a Diretoria lê); o evento leva só o tamanho.
-- 3. public.eva_clinic_emergency_staff_cancel_authorize (authenticated): confere a autoridade
--    sob o JWT e devolve o escopo (o produto MobiMedical configurado na empresa, resolvido no
--    servidor) e o estado do provedor, como eva_clinic_emergency_session_authorize.
-- 4. public.eva_clinic_emergency_session_staff_cancel_target e _staff_cancel_close
--    (service_role): os mesmos alvo e fechamento do paciente, com a autoridade da equipe no
--    lugar de SELF/GUARDIAN. A consulta grátis 207 antiga (TRIAL) continua sem encerramento.
--    O fechamento grava clinic.emergency_session.cancelled_by_staff (CLINIC_OPERATION) com
--    actorAuthority, capability e reasonLength, sem CPF, telefone, link, código da consulta
--    nem o texto do motivo.
--
-- Sem chamada à clínica pelo SQL, segredo, cobrança ou mensagem.
begin;

-- dono: Diretoria da MobiMedical liga e desliga por empresa, depois de um teste real acompanhado.
insert into private.eva_feature_flag_defaults(flag_key,enabled)
values('eva.clinic_staff_cancel_pa',false)
on conflict(flag_key) do nothing;

-- Remendo de trecho exato, só nesta migration (corpo inesperado em produção aborta).
create function private.eva_clinic_staff_cancel_patch(p_target regprocedure,p_old text,p_new text)
returns void language plpgsql set search_path='' as $$
declare b pg_catalog.pg_proc; a pg_catalog.pg_proc; d text;
begin
  select * into strict b from pg_catalog.pg_proc where oid=p_target;
  d:=pg_catalog.pg_get_functiondef(p_target);
  if length(p_old)=0 or (length(d)-length(replace(d,p_old,'')))/length(p_old)<>1 then
    raise exception 'clinic_staff_cancel_patch_mismatch: %',p_target; end if;
  execute replace(d,p_old,p_new);
  select * into strict a from pg_catalog.pg_proc where oid=p_target;
  if a.oid is distinct from b.oid or a.proowner is distinct from b.proowner
  or a.proacl is distinct from b.proacl or a.prosecdef is distinct from b.prosecdef
  or a.proconfig is distinct from b.proconfig or a.provolatile is distinct from b.provolatile then
    raise exception 'clinic_staff_cancel_patch_security_changed: %',p_target; end if;
end; $$;
revoke all on function private.eva_clinic_staff_cancel_patch(regprocedure,text,text) from public,anon,authenticated,service_role;

select private.eva_clinic_staff_cancel_patch('private.eva_effective_capabilities(uuid,uuid)',
 $old$), template_caps(capability) as ($old$,
 $new$  -- 20261031232910: encerrar pelo CRM o pronto atendimento na fila (c_level, admin ou
  -- supervisor globais, membro ativo da empresa). Vendedor só por override do dono.
  union all select 'clinic.pa.cancel'
    where exists(select 1 from public.user_roles where user_id=p_user_id and role::text in ('c_level','admin','supervisor'))
      and private.eva_is_member(p_empresa_id, p_user_id)
), template_caps(capability) as ($new$);

drop function private.eva_clinic_staff_cancel_patch(regprocedure,text,text);

create table private.eva_clinic_emergency_staff_cancel_reasons (
  attempt_id uuid primary key references private.eva_clinic_emergency_sessions(id),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  actor_user_id uuid references auth.users(id) on delete set null,
  reason text not null check (reason=btrim(reason) and length(reason) between 10 and 300),
  created_at timestamptz not null default clock_timestamp()
);
alter table private.eva_clinic_emergency_staff_cancel_reasons enable row level security;
create policy eva_clinic_emergency_staff_cancel_reasons_no_direct_access
  on private.eva_clinic_emergency_staff_cancel_reasons for all using (false) with check (false);
revoke all on private.eva_clinic_emergency_staff_cancel_reasons from public,anon,authenticated,service_role;

-- SECURITY DEFINER (justificativa): lê perfis, papéis, vínculos de empresa, overrides e o
-- estado da sessão de paciente do ator, que ninguém da API lê direto; sem EXECUTE para
-- nenhum papel da API, só as RPCs DEFINER abaixo chamam.
-- Devolve OWNER, C_LEVEL, ADMIN, SUPERVISOR, GRANT (override ou cargo) ou null (sem autoridade).
create function private.eva_clinic_emergency_staff_cancel_authority(p_empresa_id uuid,p_actor_user_id uuid)
returns text language plpgsql security definer set search_path='' as $$
declare v_caps text[]; v_role text;
begin
  if p_empresa_id is null or p_actor_user_id is null then return null; end if;
  if not coalesce(private.eva_profile_is_active(p_actor_user_id),false) then return null; end if;
  -- Sessão de paciente (ou de código) de um usuário da equipe: nenhuma autoridade de equipe.
  if not coalesce(private.eva_clevel_patient_staff_authority(p_actor_user_id),false) then return null; end if;
  -- Um login de paciente separado nunca é equipe.
  if coalesce(private.eva_patient_principal_classified(p_actor_user_id),false) then return null; end if;
  if not exists(select 1 from public.crm_empresas e where e.id=p_empresa_id and e.active) then return null; end if;
  if coalesce(private.eva_is_active_single_owner(p_actor_user_id),false) then return 'OWNER'; end if;
  if not coalesce(private.eva_is_member(p_empresa_id,p_actor_user_id),false) then return null; end if;
  v_caps:=coalesce(private.eva_effective_capabilities(p_empresa_id,p_actor_user_id),'{}'::text[]);
  if not ('clinic.pa.cancel'=any(v_caps) or '*'=any(v_caps)) then return null; end if;
  select upper(r.role::text) into v_role from public.user_roles r
    where r.user_id=p_actor_user_id and r.role::text in ('c_level','admin','supervisor')
    order by case r.role::text when 'c_level' then 1 when 'admin' then 2 else 3 end limit 1;
  return coalesce(v_role,'GRANT');
end; $$;
revoke all on function private.eva_clinic_emergency_staff_cancel_authority(uuid,uuid) from public,anon,authenticated,service_role;

-- SECURITY DEFINER (justificativa): lê o lead e a carteira/equipe do ator (crm_leads,
-- commercial_teams) por private.eva_can_read_customer360; sem EXECUTE para nenhum papel da
-- API, só as RPCs DEFINER abaixo chamam.
-- A autoridade do ator para ESTE cliente: OWNER, C_LEVEL e ADMIN em todo lead da empresa;
-- SUPERVISOR e GRANT só no lead que já leem na Visão 360. Null quando não pode.
create function private.eva_clinic_emergency_staff_cancel_scope(p_empresa_id uuid,p_client_id uuid,p_actor_user_id uuid)
returns text language plpgsql security definer set search_path='' as $$
declare v_authority text;
begin
  if p_empresa_id is null or p_client_id is null
    or not exists(select 1 from public.crm_leads l where l.empresa_id=p_empresa_id and l.id=p_client_id) then
    return null; end if;
  v_authority:=private.eva_clinic_emergency_staff_cancel_authority(p_empresa_id,p_actor_user_id);
  if v_authority is null then return null; end if;
  if v_authority in ('OWNER','C_LEVEL','ADMIN') then return v_authority; end if;
  if coalesce(private.eva_can_read_customer360(p_empresa_id,p_client_id,p_actor_user_id),false) then
    return v_authority; end if;
  return null;
end; $$;
revoke all on function private.eva_clinic_emergency_staff_cancel_scope(uuid,uuid,uuid) from public,anon,authenticated,service_role;

-- SECURITY DEFINER (justificativa): confere a autoridade da equipe sob o JWT do usuário (o único
-- lugar onde a sessão de paciente de um alias é visível) e lê a configuração clínica da empresa;
-- EXECUTE só para authenticated. Não devolve dado do paciente.
create function public.eva_clinic_emergency_staff_cancel_authorize(p_empresa_id uuid,p_beneficiary_client_id uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare v_actor uuid:=auth.uid(); c public.eva_clinic_product_config; v_count integer;
begin
  if auth.role() is distinct from 'authenticated' or v_actor is null
    or private.eva_clinic_emergency_staff_cancel_scope(p_empresa_id,p_beneficiary_client_id,v_actor) is null then
    raise exception 'Clinical access denied' using errcode='42501'; end if;
  select count(*) into v_count from public.eva_clinic_product_config x
    join public.eva_products p on p.id=x.product_id and p.code='MOBIMEDICAL' and p.status='active'
    where x.empresa_id=p_empresa_id and x.provider_key='MOBIMEDICAL';
  if v_count<>1 then
    raise exception 'clinic_product_unresolved' using errcode='55000'; end if;
  select x.* into c from public.eva_clinic_product_config x
    join public.eva_products p on p.id=x.product_id and p.code='MOBIMEDICAL' and p.status='active'
    where x.empresa_id=p_empresa_id and x.provider_key='MOBIMEDICAL';
  return jsonb_build_object('scope',jsonb_build_object('empresaId',p_empresa_id,
    'productId',c.product_id,'beneficiaryClientId',p_beneficiary_client_id),
    'provider',jsonb_build_object('enabled',coalesce(c.enabled,false),
      'configured',c.default_agent_id is not null and c.base_url is not null,
      'effectMode',coalesce(c.effect_mode,'OFF'),'defaultAgentId',c.default_agent_id),
    'externalEffects',false);
end; $$;
revoke all on function public.eva_clinic_emergency_staff_cancel_authorize(uuid,uuid) from public,anon;
grant execute on function public.eva_clinic_emergency_staff_cancel_authorize(uuid,uuid) to authenticated;

-- SECURITY DEFINER (justificativa): lê private.eva_clinic_emergency_sessions e o CPF do
-- beneficiário (private.eva_clinic_document_for_scope) para a Edge; EXECUTE só para
-- service_role, e a autoridade da equipe é conferida no corpo.
create function public.eva_clinic_emergency_session_staff_cancel_target(
  p_actor_user_id uuid,p_empresa_id uuid,p_product_id uuid,p_beneficiary_client_id uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare s private.eva_clinic_emergency_sessions; cfg public.eva_clinic_product_config; cpf text;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode='42501'; end if;
  if p_product_id is null
    or private.eva_clinic_emergency_staff_cancel_scope(p_empresa_id,p_beneficiary_client_id,p_actor_user_id) is null
    or not exists(select 1 from public.eva_products p where p.id=p_product_id and p.code='MOBIMEDICAL' and p.status='active') then
    raise exception 'Clinical access denied' using errcode='42501'; end if;
  if not private.eva_patient_plan_flag(p_empresa_id,'eva.clinic_staff_cancel_pa') then
    return jsonb_build_object('target',null,'reason','feature_disabled','externalEffects',false); end if;
  -- Há no máximo uma sessão aberta por escopo (índice eva_clinic_emergency_one_open).
  select * into s from private.eva_clinic_emergency_sessions x
    where x.empresa_id=p_empresa_id and x.product_id=p_product_id and x.beneficiary_client_id=p_beneficiary_client_id
      and x.status in ('COMMIT_PENDING','ACTIVE','UNKNOWN')
    order by x.created_at desc limit 1;
  if s.id is null then
    return jsonb_build_object('target',null,'reason','no_open_session','externalEffects',false); end if;
  if s.status<>'ACTIVE' or s.consultation_code is null then
    return jsonb_build_object('target',null,'reason','session_not_active','externalEffects',false); end if;
  if s.access_kind<>'PAID' then
    return jsonb_build_object('target',null,'reason','trial_not_cancelable','externalEffects',false); end if;
  if not coalesce(private.eva_clinic_terminal_scope_ok(s),false) then
    return jsonb_build_object('target',null,'reason','terminal_scope_not_ok','externalEffects',false); end if;
  select config.* into cfg from public.eva_clinic_product_config config
    where config.empresa_id=s.empresa_id and config.product_id=s.product_id and config.provider_key='MOBIMEDICAL'
      and config.enabled and config.effect_mode='ACTIVE';
  if cfg.empresa_id is null then
    return jsonb_build_object('target',null,'reason','provider_config_missing','externalEffects',false); end if;
  cpf:=private.eva_clinic_document_for_scope(s.empresa_id,s.product_id,s.beneficiary_client_id);
  if cpf is null then
    return jsonb_build_object('target',null,'reason','identity_document_missing','externalEffects',false); end if;
  return jsonb_build_object('target',jsonb_build_object('attemptId',s.id,'consultationCode',s.consultation_code,
    'createdAt',s.created_at,'empresaId',s.empresa_id,'productId',s.product_id,'clientId',s.beneficiary_client_id,
    'cpf',cpf,'providerBaseUrl',cfg.base_url,'accessKind',s.access_kind),'externalEffects',false);
end; $$;
revoke all on function public.eva_clinic_emergency_session_staff_cancel_target(uuid,uuid,uuid,uuid) from public,anon,authenticated;
grant execute on function public.eva_clinic_emergency_session_staff_cancel_target(uuid,uuid,uuid,uuid) to service_role;

-- SECURITY DEFINER (justificativa): fecha a sessão em private pelo recibo terminal existente
-- (eva_clinic_consultation_terminal_record, que só o service_role executa), grava o motivo em
-- private e o evento de auditoria; EXECUTE só para service_role, com a autoridade da equipe
-- conferida no corpo na empresa da própria sessão.
create function public.eva_clinic_emergency_session_staff_cancel_close(
  p_actor_user_id uuid,p_attempt_id uuid,p_code text,p_provider_status text,p_provider_canceled boolean,
  p_receipt_hash text,p_reason text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare s private.eva_clinic_emergency_sessions; e public.eva_clinic_entitlements; r jsonb; v_command uuid;
  v_restored boolean; v_authority text; v_new_visit boolean; v_reason text:=btrim(coalesce(p_reason,''));
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode='42501'; end if;
  if p_actor_user_id is null or p_attempt_id is null or p_provider_canceled is null
    or p_provider_status is null or p_provider_status not in ('ABANDONED','CANCELED')
    or coalesce(p_receipt_hash,'') !~ '^[0-9a-f]{64}$'
    or length(v_reason) not between 10 and 300 then
    raise exception 'clinic_emergency_cancel_invalid' using errcode='22023'; end if;
  select * into s from private.eva_clinic_emergency_sessions where id=p_attempt_id for update;
  v_authority:=case when s.id is null then null else
    private.eva_clinic_emergency_staff_cancel_scope(s.empresa_id,s.beneficiary_client_id,p_actor_user_id) end;
  if v_authority is null then
    raise exception 'Clinical access denied' using errcode='42501'; end if;
  if s.consultation_code is distinct from p_code then
    raise exception 'clinical_terminal_code_conflict' using errcode='23505'; end if;
  -- Clique duplo, outra aba, o paciente ou a conferência no histórico chegou antes: nada a fazer.
  if s.status<>'ACTIVE' then
    return jsonb_build_object('attemptId',s.id,'status',s.status,'alreadyClosed',true,
      'usageRestored',false,'newVisitAvailable',false,'externalEffects',false);
  end if;
  -- A consulta grátis 207 antiga nunca é encerrada por aqui (o alvo já a recusa).
  if s.access_kind<>'PAID' then
    raise exception 'clinic_emergency_cancel_trial_refused' using errcode='22023'; end if;
  r:=public.eva_clinic_consultation_terminal_record(s.id,p_code,'CANCELED',null,p_receipt_hash,null,null);
  if r->>'status' is distinct from 'CANCELED' then
    raise exception 'clinic_emergency_cancel_unconfirmed' using errcode='55000'; end if;
  v_restored:=coalesce((r->>'usageRestored')::boolean,false);
  select * into e from public.eva_clinic_entitlements where id=s.entitlement_id;
  v_new_visit:=e.id is not null and coalesce(private.eva_clinic_emergency_session_right_ok(s),false)
    and (e.remaining_uses is null or e.remaining_uses>0);
  insert into private.eva_clinic_emergency_staff_cancel_reasons(attempt_id,empresa_id,actor_user_id,reason)
  values(s.id,s.empresa_id,p_actor_user_id,v_reason);
  select t.command_id into v_command from private.eva_clinic_consultation_terminal_receipts t where t.attempt_id=s.id;
  insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,causation_id,actor_user_id)
  values(s.empresa_id,s.product_id,'clinic.emergency_session',s.id,'clinic.emergency_session.cancelled_by_staff','CLINIC_OPERATION',
    jsonb_build_object('attemptId',s.id,'accessKind',s.access_kind,'actorKind','STAFF','actorAuthority',v_authority,
      'capability','clinic.pa.cancel','reasonLength',length(v_reason),
      'providerStatus',p_provider_status,'providerCanceled',p_provider_canceled,'usageRestored',v_restored,
      'newVisitAvailable',v_new_visit,'replayed',coalesce((r->>'replayed')::boolean,false)),
    v_command,p_actor_user_id);
  return jsonb_build_object('attemptId',s.id,'status','CANCELED','alreadyClosed',false,
    'usageRestored',v_restored,'newVisitAvailable',v_new_visit,'externalEffects',false);
end; $$;
revoke all on function public.eva_clinic_emergency_session_staff_cancel_close(uuid,uuid,text,text,boolean,text,text) from public,anon,authenticated;
grant execute on function public.eva_clinic_emergency_session_staff_cancel_close(uuid,uuid,text,text,boolean,text,text) to service_role;

notify pgrst,'reload schema';
commit;
