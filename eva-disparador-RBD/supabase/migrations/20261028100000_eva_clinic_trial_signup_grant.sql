-- Primeira consulta grátis liberada no fim do cadastro do portal (dono, 26/10:
-- "o paciente termina o cadastro já dentro do portal e com a primeira consulta
-- ativa, sem passar pela venda").
--
-- Hoje a degustação (20261026210000) só nasce pela venda: SPIN pelo service role,
-- vendedor do lead, revenda ou Diretoria. O paciente que se cadastra sozinho no
-- portal chega ao Início sem degustação e só tem o caminho antigo do trial 207
-- ("Fazer primeira consulta gratuita"). Esta migration acrescenta UMA porta nova,
-- chamada pelo próprio paciente, logo depois do PIN, pela sessão nativa
-- desbloqueada deste navegador (mesma prova x-eva-patient-proof do trial 207):
--
-- public.eva_patient_clinic_trial_signup_grant()
-- * Só com as duas flags da empresa ligadas: eva.clinic_trial (a degustação, já
--   existente) e eva.clinic_trial_signup (nova, nasce OFF). Flag desligada devolve
--   outcome DISABLED, sem erro e sem escrever nada.
-- * Só conta independente de paciente (eva_patient_plan_actor) nascida do
--   autocadastro concluído, com todas as travas de private.eva_clinic_trial_context_ok
--   (sessão viva e desbloqueada, prova do navegador, consentimento do cadastro,
--   CPF válido, clínica ativa, não é dependente de outro titular, nunca teve
--   contrato pago).
-- * Materializa o cliente com as regras de sempre (eva_patient_plan_scope(uid,true):
--   reaproveita o único lead sem conta do mesmo celular confirmado, ou cria um).
--   Quando isso exige conciliação humana, devolve SKIPPED, sem degustação.
-- * Uma por cliente, por celular e por CPF no produto, para sempre (as mesmas
--   regras e os mesmos índices únicos da concessão pela venda), e também:
--   CPF ou cliente que já usou o trial 207, cliente com consulta TRIAL, CPF que já
--   é paciente da clínica (importação ou vínculo com o provedor), cliente com
--   cobertura paga, cortesia, contrato vivo ou ex-cliente: nunca recebe.
-- * Repetir é replay (EXISTING); se a degustação ainda está CONCEDIDA (por
--   exemplo, nome em revisão), tenta ativar de novo.
-- * Concede com granted_via PORTAL (quem concedeu = o próprio paciente) e ativa na
--   hora pela ativação existente (prova de posse do celular e nome x CPF de
--   20261026490400). Ativada: o estado financeiro vira PAGANTE pela degustação e o
--   Início mostra "Iniciar pronto atendimento" pelo caminho pago existente.
-- * Devolve ao navegador só o resumo da própria degustação, sem CPF nem telefone.
--
-- Nenhuma chamada à clínica, cobrança, segredo ou envio de mensagem. Nada muda
-- para a concessão pela venda.
begin;

-- dono: Diretoria da MobiMedical liga e desliga por empresa (com eva.clinic_trial ligada).
insert into private.eva_feature_flag_defaults(flag_key,enabled)
values('eva.clinic_trial_signup',false)
on conflict(flag_key) do nothing;

alter table private.eva_clinic_degustacoes drop constraint eva_clinic_degustacoes_granted_via_check;
alter table private.eva_clinic_degustacoes add constraint eva_clinic_degustacoes_granted_via_check
  check (granted_via in ('SPIN','VENDEDOR','REVENDA','DIRETORIA','PORTAL'));

-- O que o paciente recebe: só a própria degustação, sem dado pessoal nem quem concedeu.
create function private.eva_clinic_trial_signup_view(d private.eva_clinic_degustacoes)
returns jsonb language sql stable security definer set search_path='' as $$
  select jsonb_build_object('status',d.status,
    'effectiveStatus',case when d.status='ATIVA' and not private.eva_clinic_degustacao_live(d) then 'ENCERRADA' else d.status end,
    'kind',d.kind,'consultations',d.consultations_granted,'endsAt',d.ends_at,
    'label',case when d.ends_at is not null or d.kind='CONSULTA' then private.eva_clinic_degustacao_label(d) end);
$$;
-- SECURITY DEFINER (justificativa): lê funções do schema private; sem EXECUTE para a API.
revoke all on function private.eva_clinic_trial_signup_view(private.eva_clinic_degustacoes) from public,anon,authenticated,service_role;

-- SECURITY DEFINER (justificativa): o paciente não tem acesso às tabelas private da
-- degustação, do trial 207 e da importação; a função confere a sessão nativa e a prova
-- do navegador do próprio paciente antes de qualquer leitura e só escreve a degustação
-- dele. GRANT só para authenticated.
create function public.eva_patient_clinic_trial_signup_grant()
returns jsonb language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid(); scope jsonb; v_empresa uuid; v_product uuid; v_client uuid;
  v_sid uuid; v_proof text; v_cpf text; v_cpf_hash text; v_phone text; v_phone_hash text;
  v_state jsonb; v_cfg jsonb; d private.eva_clinic_degustacoes; v_id uuid:=gen_random_uuid();
  v_ref text; v_reason text:='Primeira consulta grátis do cadastro no portal do paciente';
  v_command uuid; v_activation jsonb;
begin
  if uid is null or not private.eva_clinic_trial_native_session_ok(uid)
    or not coalesce(private.eva_patient_plan_actor(uid),false) then
    raise exception 'patient_clinic_trial_denied' using errcode='42501'; end if;
  scope:=private.eva_patient_plan_scope(uid,false);
  v_empresa:=(scope->>'empresaId')::uuid;
  v_product:=(scope->>'productId')::uuid;
  if not private.eva_patient_plan_flag(v_empresa,'eva.clinic_trial')
    or not private.eva_patient_plan_flag(v_empresa,'eva.clinic_trial_signup') then
    return jsonb_build_object('outcome','DISABLED','externalEffects',false); end if;
  v_sid:=(auth.jwt()->>'session_id')::uuid;
  v_proof:=encode(extensions.digest(nullif(current_setting('request.headers',true),'')::jsonb->>'x-eva-patient-proof','sha256'),'hex');
  select ip.cpf_digits into v_cpf from public.eva_identity_profiles ip where ip.user_id=uid and ip.status='active';
  v_cpf_hash:=private.eva_clinic_degustacao_sha(v_cpf);
  if not private.eva_clinic_trial_context_ok(uid,v_empresa,v_product,null,v_cpf_hash,v_sid,v_proof) then
    raise exception 'patient_clinic_trial_denied' using errcode='42501'; end if;

  -- Cliente do paciente (mesmas regras do plano). Conciliação pendente: sem degustação.
  begin
    scope:=private.eva_patient_plan_scope(uid,true);
  exception when insufficient_privilege then
    return jsonb_build_object('outcome','SKIPPED','skipReason','CLIENT_RECONCILIATION_REQUIRED','externalEffects',false);
  end;
  v_client:=(scope->>'clientId')::uuid;
  if v_client is null
    or not private.eva_clinic_trial_context_ok(uid,v_empresa,v_product,v_client,v_cpf_hash,v_sid,v_proof) then
    return jsonb_build_object('outcome','SKIPPED','skipReason','NOT_ELIGIBLE','externalEffects',false); end if;

  -- Mesmas travas (e na mesma ordem) da concessão pela venda.
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('clinic-degustacao:'||v_client::text,0));
  select * into d from private.eva_clinic_degustacoes where empresa_id=v_empresa and product_id=v_product and client_id=v_client;
  if d.id is not null then
    if d.status='CONCEDIDA' then
      v_activation:=private.eva_clinic_degustacao_activate(d.id,'patient:'||uid::text);
      select * into d from private.eva_clinic_degustacoes where id=d.id;
    end if;
    return private.eva_clinic_trial_signup_view(d)||jsonb_build_object('outcome','EXISTING','replayed',true,
      'activationOutcome',v_activation->>'outcome','externalEffects',false);
  end if;
  v_state:=private.eva_patient_plan_financial_state(v_empresa,v_product,v_client);
  if v_state->>'financialStatus' in ('PAGANTE','ATRASADO')
    or (v_state->>'contractId' is not null and v_state->>'financialStatus' is distinct from 'CANCELADO') then
    return jsonb_build_object('outcome','SKIPPED','skipReason','ALREADY_'||coalesce(v_state->>'financialStatus','CONTRACT'),'externalEffects',false);
  end if;
  if exists(select 1 from public.eva_finance_contracts fc where fc.empresa_id=v_empresa and fc.source_lead_id=v_client
      and (fc.status<>'draft' or fc.cancelled_at is not null)) then
    return jsonb_build_object('outcome','SKIPPED','skipReason','FORMER_CUSTOMER','externalEffects',false); end if;
  if exists(select 1 from private.eva_clinic_courtesies k where k.empresa_id=v_empresa and k.product_id=v_product and k.client_id=v_client) then
    return jsonb_build_object('outcome','SKIPPED','skipReason','COURTESY','externalEffects',false); end if;
  if exists(select 1 from private.eva_clinic_received_pa_entitlement_ids(v_empresa,v_product,v_client)) then
    return jsonb_build_object('outcome','SKIPPED','skipReason','ALREADY_COVERED','externalEffects',false); end if;
  -- Já é paciente da clínica (importado ou vinculado): a consulta grátis é só para quem chega agora.
  if exists(select 1 from public.eva_clinic_provider_bindings b where b.empresa_id=v_empresa and b.product_id=v_product
      and b.client_id=v_client and b.provider_key='MOBIMEDICAL')
    or exists(select 1 from private.eva_clinic_lsx_import_patients r where r.empresa_id=v_empresa and r.product_id=v_product
      and (r.client_id=v_client or r.cpf_sha256=v_cpf_hash)) then
    return jsonb_build_object('outcome','SKIPPED','skipReason','PROVIDER_PATIENT','externalEffects',false); end if;

  -- Celular confirmado pelo código do cadastro (o mesmo da prova da ativação).
  select private.eva_clinic_degustacao_phone_digits(u.phone) into v_phone
    from auth.users u where u.id=uid and u.phone_confirmed_at is not null;
  if v_phone is null or v_cpf_hash is null then
    return jsonb_build_object('outcome','SKIPPED','skipReason','IDENTITY_INCOMPLETE','externalEffects',false); end if;
  v_phone_hash:=private.eva_clinic_degustacao_sha(v_phone);
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('clinic-degustacao-phone:'||v_phone_hash,0));
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('clinic-degustacao-cpf:'||v_cpf_hash,0));
  if exists(select 1 from private.eva_clinic_degustacoes o where o.empresa_id=v_empresa and o.product_id=v_product
      and (o.phone_sha256=v_phone_hash or o.portal_phone_sha256=v_phone_hash)) then
    return jsonb_build_object('outcome','DENIED','denyReason','PHONE_ALREADY_USED','externalEffects',false); end if;
  if exists(select 1 from private.eva_clinic_degustacoes o where o.empresa_id=v_empresa and o.product_id=v_product and o.cpf_sha256=v_cpf_hash)
    or exists(select 1 from private.eva_clinic_trial_provisionings t where t.empresa_id=v_empresa and t.product_id=v_product and t.cpf_sha256=v_cpf_hash) then
    return jsonb_build_object('outcome','DENIED','denyReason','CPF_ALREADY_USED','externalEffects',false); end if;
  if exists(select 1 from private.eva_clinic_trial_provisionings t where t.empresa_id=v_empresa and t.product_id=v_product and t.client_id=v_client)
    or exists(select 1 from private.eva_clinic_emergency_sessions x where x.empresa_id=v_empresa and x.product_id=v_product
      and x.beneficiary_client_id=v_client and x.access_kind='TRIAL') then
    return jsonb_build_object('outcome','DENIED','denyReason','TRIAL_ALREADY_USED','externalEffects',false); end if;

  v_ref:='patient:'||uid::text;
  v_cfg:=private.eva_clinic_degustacao_config(v_empresa,v_product);
  v_command:=private.eva_clinic_degustacao_command(v_empresa,v_product,v_id,'grant','USER_REQUEST',
    jsonb_build_object('clientId',v_client,'kind',v_cfg->>'kind','grantedVia','PORTAL','grantedByRef',v_ref));
  insert into private.eva_clinic_degustacoes(id,empresa_id,product_id,client_id,kind,consultations_granted,days_granted,
    phone_sha256,cpf_sha256,granted_via,granted_by_user_id,granted_by_ref,reason,grant_command_id)
  values(v_id,v_empresa,v_product,v_client,v_cfg->>'kind',(v_cfg->>'consultations')::integer,
    case when v_cfg->>'kind'='DIAS' then (v_cfg->>'days')::integer else (v_cfg->>'consultaValidDays')::integer end,
    v_phone_hash,v_cpf_hash,'PORTAL',uid,v_ref,v_reason,v_command)
  returning * into d;
  perform private.eva_clinic_degustacao_log(null::private.eva_clinic_degustacoes,d,'GRANT',v_reason,v_command);
  -- O vínculo do portal já está ACTIVE (materializado acima): o prazo começa agora.
  v_activation:=private.eva_clinic_degustacao_activate(d.id,v_ref);
  select * into d from private.eva_clinic_degustacoes where id=d.id;
  return private.eva_clinic_trial_signup_view(d)||jsonb_build_object('outcome','GRANTED','replayed',false,
    'activationOutcome',v_activation->>'outcome','chargeCreated',false,'externalEffects',false);
end; $$;
revoke all on function public.eva_patient_clinic_trial_signup_grant() from public,anon,service_role;
grant execute on function public.eva_patient_clinic_trial_signup_grant() to authenticated;

notify pgrst,'reload schema';
commit;
