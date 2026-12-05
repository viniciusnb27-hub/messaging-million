-- eva_clinic_lsx_patient_import_20261024: importa para a EVA os pacientes que já existem
-- na LSX (MobiMedical) e mantém EVA e LSX reconciliados, sem nunca escrever na LSX.
--
-- Problema (teste real do dono, 24/10): paciente cadastrado na LSX por fora da EVA travava o
-- pronto atendimento pago (provider_binding_denied / clinic_patient_unbound_denied), porque o
-- vínculo public.eva_clinic_provider_bindings só é aceito com proveniência
-- (private.eva_clinic_financial_binding_owned) e a LSX era a única que conhecia o paciente.
--
-- O que esta migration cria (tudo desligado pelo flag eva.clinic_lsx_import, padrão false):
--   1. private.eva_clinic_lsx_import_runs: uma rodada de importação (DRY_RUN só conta; APPLY
--      grava), paginada em vários ticks do agendador, com contadores e relatório.
--   2. private.eva_clinic_lsx_import_patients: recibo por paciente LSX. CPF só como SHA-256
--      dos dígitos (mesmo esquema sha256-cpf-digits-v1 dos vínculos) e telefone só como
--      SHA-256 dos últimos 8 dígitos. Nada de CPF, telefone ou e-mail em claro.
--   3. Comando clinic.lsx.patient.import em public.eva_commands + evento no ledger: é a
--      proveniência auditável do vínculo importado. eva_clinic_financial_binding_owned passa
--      a aceitar um vínculo cujo recibo IMPORTED tenha esse comando executado e o evento igual.
--   4. RPCs só para service_role: run_start, apply_page, run_fail, courtesy_claim e
--      courtesy_mark (a cortesia de 30 dias chama a RPC da Frente B pelo worker, atrás de flag).
--   5. Portal: private.eva_patient_plan_scope, ao materializar o cliente de quem se cadastra,
--      usa o cliente importado com o mesmo CPF somente quando o telefone verificado por OTP
--      bate com o da LSX (últimos 8 dígitos) ou a LSX não tinha telefone, e o cliente ainda
--      não tem conta ligada. Um CPF digitado sem esse telefone não toma a conta de ninguém.
--   6. eva_clinic_financial_sync_command (claim) informa importedBinding=true enquanto o
--      vínculo importado ainda não tem recibo nativo; a Edge do pronto atendimento então
--      carimba os marcadores EVA na LSX (update-patient) no clique do paciente, como no #741.
--   7. eva_clinic_financial_sync_claim_batch pula vínculos importados ainda não carimbados:
--      a reconciliação automática não escreve na LSX por eles antes do clique do paciente.
--
-- Não chama provedor, não cria paciente na LSX, não manda mensagem: o lead importado é criado
-- sem telefone e sem e-mail, então o gatilho de consentimento de campanha não o alcança.
-- Fragment patches com asserção (mesma técnica de 20261019230050): OID, dono, GRANTs,
-- SECURITY DEFINER e search_path das funções alteradas são conferidos.
--
-- SECURITY DEFINER nas RPCs novas: as tabelas ficam no schema private (sem GRANT a nenhum
-- papel, padrão do repo) e as RPCs gravam eva_commands/ledger/vínculos como as demais RPCs
-- de serviço da clínica. Cada uma exige auth.role()='service_role' e só service_role tem
-- EXECUTE. O helper de telefone é SECURITY INVOKER.

begin;

insert into private.eva_feature_flag_defaults(flag_key,enabled)
values('eva.clinic_lsx_import',false)
on conflict(flag_key) do nothing;

insert into public.eva_command_catalog(command_type,domain,record_type,mutation_mode,required_capability,risk_class,requires_human_approval,external_effect)
values('clinic.lsx.patient.import','CLINIC','PATIENT','CUSTOM','org.manage','HIGH',false,false)
on conflict(command_type) do nothing;

-- Últimos 8 dígitos (sem DDI, DDD e nono dígito), com prefixo de domínio.
create function private.eva_clinic_lsx_phone_tail_hash(p_phone text)
returns text language sql immutable security invoker set search_path='' as $$
 select case when length(d)>=8 then encode(extensions.digest('lsx-phone8:'||right(d,8),'sha256'),'hex') end
 from (select regexp_replace(coalesce(p_phone,''),'[^0-9]','','g') d) v;
$$;
revoke all on function private.eva_clinic_lsx_phone_tail_hash(text) from public,anon,authenticated,service_role;

create table private.eva_clinic_lsx_import_runs (
 id uuid primary key default gen_random_uuid(),
 empresa_id uuid not null references public.crm_empresas(id),
 product_id uuid not null references public.eva_products(id),
 mode text not null check(mode in ('DRY_RUN','APPLY')),
 status text not null default 'RUNNING' check(status in ('RUNNING','COMPLETED','FAILED')),
 next_page integer check(next_page is null or next_page between 1 and 100000),
 pages_read integer not null default 0 check(pages_read>=0),
 provider_count integer check(provider_count is null or provider_count>=0),
 missing_count integer check(missing_count is null or missing_count>=0),
 counters jsonb not null default '{"conflictCodes":{},"skipCodes":{}}'::jsonb,
 error_code text check(error_code is null or error_code ~ '^[a-z0-9_]{1,80}$'),
 started_at timestamptz not null default now(),
 updated_at timestamptz not null default now(),
 finished_at timestamptz,
 check((status='RUNNING')=(finished_at is null)),
 check(status<>'RUNNING' or next_page is not null)
);
create unique index eva_clinic_lsx_import_one_running on private.eva_clinic_lsx_import_runs(empresa_id,product_id)
 where status='RUNNING';
create index eva_clinic_lsx_import_runs_recent on private.eva_clinic_lsx_import_runs(empresa_id,product_id,finished_at desc);

create table private.eva_clinic_lsx_import_patients (
 id uuid primary key default gen_random_uuid(),
 empresa_id uuid not null references public.crm_empresas(id),
 product_id uuid not null references public.eva_products(id),
 provider_patient_id text not null check(provider_patient_id ~ '^[1-9][0-9]{0,14}$'),
 cpf_sha256 text not null check(cpf_sha256 ~ '^[0-9a-f]{64}$'),
 -- null = a LSX não tinha telefone no cadastro.
 phone_tail_sha256 text check(phone_tail_sha256 ~ '^[0-9a-f]{64}$'),
 client_id uuid references public.crm_leads(id),
 binding_id uuid references public.eva_clinic_provider_bindings(id) on delete restrict,
 status text not null check(status in ('IMPORTED','CONFLICT')),
 conflict_code text check(conflict_code is null or conflict_code ~ '^[a-z0-9_]{1,80}$'),
 provider_status text check(provider_status in ('ACTIVE','INACTIVE')),
 provider_plan_id integer check(provider_plan_id is null or provider_plan_id>=0),
 provider_plan_expiry date,
 snapshot_sha256 text not null check(snapshot_sha256 ~ '^[0-9a-f]{64}$'),
 import_command_id uuid references public.eva_commands(id),
 first_run_id uuid not null references private.eva_clinic_lsx_import_runs(id),
 last_run_id uuid not null references private.eva_clinic_lsx_import_runs(id),
 first_imported_at timestamptz,
 last_seen_at timestamptz not null default now(),
 claimed_user_id uuid references auth.users(id),
 claimed_at timestamptz,
 courtesy_status text not null default 'NOT_REQUIRED' check(courtesy_status in ('NOT_REQUIRED','PENDING','GRANTED')),
 courtesy_attempts integer not null default 0 check(courtesy_attempts>=0),
 courtesy_next_attempt_at timestamptz,
 courtesy_last_code text check(courtesy_last_code is null or courtesy_last_code ~ '^[a-z0-9_]{1,80}$'),
 courtesy_granted_at timestamptz,
 created_at timestamptz not null default now(),
 updated_at timestamptz not null default now(),
 unique(empresa_id,product_id,provider_patient_id),
 check(status<>'IMPORTED' or (client_id is not null and binding_id is not null and import_command_id is not null and first_imported_at is not null)),
 check(status<>'CONFLICT' or conflict_code is not null),
 check(courtesy_status<>'GRANTED' or courtesy_granted_at is not null)
);
create unique index eva_clinic_lsx_import_one_imported_cpf on private.eva_clinic_lsx_import_patients(empresa_id,product_id,cpf_sha256)
 where status='IMPORTED';
create index eva_clinic_lsx_import_courtesy_queue on private.eva_clinic_lsx_import_patients(empresa_id,product_id,courtesy_next_attempt_at)
 where status='IMPORTED' and courtesy_status='PENDING';

alter table private.eva_clinic_lsx_import_runs enable row level security;
alter table private.eva_clinic_lsx_import_patients enable row level security;
-- Nenhum papel de aplicação lê ou grava direto: só as RPCs abaixo.
create policy eva_clinic_lsx_import_runs_deny on private.eva_clinic_lsx_import_runs
 as restrictive for all to public using (false) with check (false);
create policy eva_clinic_lsx_import_patients_deny on private.eva_clinic_lsx_import_patients
 as restrictive for all to public using (false) with check (false);
revoke all on private.eva_clinic_lsx_import_runs,private.eva_clinic_lsx_import_patients from public,anon,authenticated,service_role;

-- Abre (ou retoma) a rodada. p_min_interval_minutes evita reler a LSX a cada tick.
create function public.eva_clinic_lsx_import_run_start(p_empresa_id uuid,p_product_id uuid,p_mode text,p_min_interval_minutes integer default 360)
returns jsonb language plpgsql security definer set search_path='' as $$
declare cfg public.eva_clinic_product_config; a public.agents; r private.eva_clinic_lsx_import_runs;
begin
 if auth.role() is distinct from 'service_role' then raise exception 'Service role required' using errcode='42501'; end if;
 if p_empresa_id is null or p_product_id is null or p_mode is null or p_mode not in ('DRY_RUN','APPLY')
  or p_min_interval_minutes is null or p_min_interval_minutes not between 0 and 10080 then
  raise exception 'lsx_import_scope_invalid' using errcode='22023'; end if;
 select config.* into cfg from public.eva_clinic_product_config config
  join public.eva_products product on product.id=config.product_id and product.code='MOBIMEDICAL' and product.status='active'
  join public.crm_empresas company on company.id=config.empresa_id and company.active
  where config.empresa_id=p_empresa_id and config.product_id=p_product_id and config.provider_key='MOBIMEDICAL' and config.enabled;
 if cfg.empresa_id is null then raise exception 'lsx_import_scope_denied' using errcode='42501'; end if;
 if p_mode='APPLY' then
  if not private.eva_patient_plan_flag(p_empresa_id,'eva.clinic_lsx_import') then
   raise exception 'lsx_import_apply_disabled' using errcode='42501'; end if;
  select * into a from public.agents where id=cfg.default_agent_id and empresa_id=cfg.empresa_id and crm_enabled;
  if a.id is null or a.crm_pipeline_id is null or a.crm_default_stage_id is null
   or not exists(select 1 from public.pipeline_stages s join public.pipelines p on p.id=s.pipeline_id
    where s.id=a.crm_default_stage_id and s.pipeline_id=a.crm_pipeline_id and p.empresa_id=cfg.empresa_id) then
   raise exception 'lsx_import_crm_route_required' using errcode='42501'; end if;
 end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('lsx-import-run:'||p_empresa_id::text||':'||p_product_id::text,0));
 -- Uma rodada sem progresso por 2 horas é encerrada; a próxima recomeça da página 1.
 update private.eva_clinic_lsx_import_runs set status='FAILED',error_code='lsx_import_run_abandoned',finished_at=now(),updated_at=now()
  where empresa_id=p_empresa_id and product_id=p_product_id and status='RUNNING' and updated_at<now()-interval '2 hours';
 select * into r from private.eva_clinic_lsx_import_runs where empresa_id=p_empresa_id and product_id=p_product_id and status='RUNNING' for update;
 if r.id is not null then
  -- Uma rodada APPLY retomada com o flag desligado depois é encerrada, não continuada.
  if r.mode='APPLY' and not private.eva_patient_plan_flag(p_empresa_id,'eva.clinic_lsx_import') then
   update private.eva_clinic_lsx_import_runs set status='FAILED',error_code='lsx_import_apply_disabled',finished_at=now(),updated_at=now() where id=r.id;
   raise exception 'lsx_import_apply_disabled' using errcode='42501';
  end if;
  return jsonb_build_object('runId',r.id,'mode',r.mode,'nextPage',r.next_page,'resumed',true,'idle',false,
   'providerBaseUrl',cfg.base_url,'externalEffects',false);
 end if;
 if exists(select 1 from private.eva_clinic_lsx_import_runs where empresa_id=p_empresa_id and product_id=p_product_id
   and mode=p_mode and status='COMPLETED' and finished_at>now()-make_interval(mins=>p_min_interval_minutes)) then
  return jsonb_build_object('idle',true,'mode',p_mode,'externalEffects',false);
 end if;
 insert into private.eva_clinic_lsx_import_runs(empresa_id,product_id,mode,next_page) values(p_empresa_id,p_product_id,p_mode,1) returning * into r;
 return jsonb_build_object('runId',r.id,'mode',r.mode,'nextPage',r.next_page,'resumed',false,'idle',false,
  'providerBaseUrl',cfg.base_url,'externalEffects',false);
end; $$;
revoke all on function public.eva_clinic_lsx_import_run_start(uuid,uuid,text,integer) from public,anon,authenticated;
grant execute on function public.eva_clinic_lsx_import_run_start(uuid,uuid,text,integer) to service_role;

-- Um paciente LSX. Devolve o desfecho; grava só em APPLY. Chamado por apply_page.
create function private.eva_clinic_lsx_import_one(r private.eva_clinic_lsx_import_runs,p_patient jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare cfg public.eva_clinic_product_config; a public.agents; rec private.eva_clinic_lsx_import_patients;
 b public.eva_clinic_provider_bindings; idn public.eva_identity_profiles; lead public.crm_leads;
 v_pid text:=btrim(coalesce(p_patient->>'providerPatientId',''));
 v_cpf text:=regexp_replace(coalesce(p_patient->>'cpf',''),'[^0-9]','','g');
 v_name text:=left(btrim(regexp_replace(coalesce(p_patient->>'name',''),'\s+',' ','g')),160);
 v_status text:=case when p_patient->>'providerStatus' in ('ACTIVE','INACTIVE') then p_patient->>'providerStatus' end;
 v_plan integer:=case when coalesce(p_patient->>'planId','') ~ '^[0-9]{1,9}$' then (p_patient->>'planId')::integer end;
 v_expiry date:=case when coalesce(p_patient->>'planExpiry','') ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then (p_patient->>'planExpiry')::date end;
 v_holder boolean:=coalesce(p_patient->>'isHolder','true')<>'false';
 v_hash text; v_phone_hash text; v_snapshot text; v_client uuid; n integer; cmd uuid; payload jsonb;
 v_dry boolean:=r.mode='DRY_RUN'; v_conflict text;
begin
 if v_pid !~ '^[1-9][0-9]{0,14}$' or length(v_name)<1 then return jsonb_build_object('outcome','SKIPPED','code','invalid_record'); end if;
 -- Dependente e estrangeiro sem CPF não são importados: aparecem só como contagem.
 if not private.eva_clinic_valid_cpf(v_cpf) then return jsonb_build_object('outcome','SKIPPED','code','cpf_missing_or_invalid'); end if;
 if not v_holder then return jsonb_build_object('outcome','SKIPPED','code','dependent_not_imported'); end if;
 v_hash:=encode(extensions.digest(v_cpf,'sha256'),'hex');
 v_phone_hash:=private.eva_clinic_lsx_phone_tail_hash(p_patient->>'phone');
 v_snapshot:=encode(extensions.digest(jsonb_build_object('status',v_status,'planId',v_plan,'expiry',v_expiry,
  'phone',v_phone_hash,'name',md5(v_name))::text,'sha256'),'hex');
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('lsx-import:'||r.empresa_id::text||':'||v_hash,0));
 select * into rec from private.eva_clinic_lsx_import_patients where empresa_id=r.empresa_id and product_id=r.product_id
  and provider_patient_id=v_pid for update;

 -- Identidade LSX instável: o mesmo id com outro CPF, ou o CPF em dois ids.
 if rec.id is not null and rec.cpf_sha256<>v_hash then v_conflict:='provider_patient_cpf_changed';
 elsif exists(select 1 from private.eva_clinic_lsx_import_patients o where o.empresa_id=r.empresa_id and o.product_id=r.product_id
   and o.cpf_sha256=v_hash and o.provider_patient_id<>v_pid) then v_conflict:='cpf_on_two_provider_patients';
 end if;

 if v_conflict is null and rec.status='IMPORTED' then
  if rec.snapshot_sha256=v_snapshot then
   if not v_dry then update private.eva_clinic_lsx_import_patients set last_run_id=r.id,last_seen_at=now() where id=rec.id; end if;
   return jsonb_build_object('outcome','UNCHANGED');
  end if;
  if not v_dry then
   update private.eva_clinic_lsx_import_patients set provider_status=v_status,provider_plan_id=v_plan,provider_plan_expiry=v_expiry,
    phone_tail_sha256=v_phone_hash,snapshot_sha256=v_snapshot,last_run_id=r.id,last_seen_at=now(),updated_at=now() where id=rec.id;
   insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,causation_id)
   values(r.empresa_id,r.product_id,'clinic.lsx_import',rec.id,'clinic.lsx.patient.import.refreshed','SYSTEM_RECONCILIATION',
    jsonb_build_object('receiptId',rec.id,'runId',r.id,'providerStatus',v_status,'providerPlanId',v_plan,'providerPlanExpiry',v_expiry),rec.import_command_id);
  end if;
  return jsonb_build_object('outcome','UPDATED');
 end if;

 if v_conflict is null then
  select count(*) into n from public.eva_clinic_provider_bindings x where x.empresa_id=r.empresa_id and x.product_id=r.product_id
   and x.provider_key='MOBIMEDICAL' and x.provider_client_ref_hash=v_hash;
  if n>1 then v_conflict:='binding_ambiguous';
  elsif n=1 then
   select * into b from public.eva_clinic_provider_bindings x where x.empresa_id=r.empresa_id and x.product_id=r.product_id
    and x.provider_key='MOBIMEDICAL' and x.provider_client_ref_hash=v_hash;
   if b.metadata->>'providerPatientId'=v_pid then
    -- Recibo importado que voltou a ser consistente (ex.: a LSX removeu o CPF duplicado).
    if rec.id is not null and rec.status='CONFLICT' and rec.binding_id=b.id and rec.import_command_id is not null
     and rec.client_id=b.client_id and b.metadata->>'importReceiptId'=rec.id::text then
     if not v_dry then
      update private.eva_clinic_lsx_import_patients set status='IMPORTED',conflict_code=null,provider_status=v_status,provider_plan_id=v_plan,
       provider_plan_expiry=v_expiry,phone_tail_sha256=v_phone_hash,snapshot_sha256=v_snapshot,last_run_id=r.id,last_seen_at=now(),updated_at=now()
       where id=rec.id;
      insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,causation_id)
      values(r.empresa_id,r.product_id,'clinic.lsx_import',rec.id,'clinic.lsx.patient.import.restored','SYSTEM_RECONCILIATION',
       jsonb_build_object('receiptId',rec.id,'runId',r.id),rec.import_command_id);
     end if;
     return jsonb_build_object('outcome','UPDATED');
    end if;
    -- Já é paciente da EVA com este id LSX: nada a importar.
    return jsonb_build_object('outcome','ALREADY_BOUND');
   end if;
   v_conflict:=case when b.metadata->>'providerPatientId' is null then 'binding_without_provider_id' else 'binding_provider_mismatch' end;
  end if;
 end if;

 if v_conflict is null then
  -- Quem já tem conta na EVA com este CPF: liga ao cliente dela, com a guarda de telefone.
  select count(*) into n from public.eva_identity_profiles where cpf_digits=v_cpf and status='active';
  if n>1 then v_conflict:='identity_ambiguous';
  elsif n=1 then
   select * into idn from public.eva_identity_profiles where cpf_digits=v_cpf and status='active';
   select count(*) into n from public.eva_client_auth_links l where l.user_id=idn.user_id and l.empresa_id=r.empresa_id and l.status='ACTIVE';
   if n>1 then v_conflict:='identity_ambiguous';
   elsif n=1 then
    if v_phone_hash is not null and v_phone_hash is distinct from private.eva_clinic_lsx_phone_tail_hash(idn.phone) then
     v_conflict:='phone_mismatch';
    else
     select l.client_id into v_client from public.eva_client_auth_links l where l.user_id=idn.user_id and l.empresa_id=r.empresa_id and l.status='ACTIVE';
     if exists(select 1 from public.eva_clinic_provider_bindings x where x.empresa_id=r.empresa_id and x.product_id=r.product_id
       and x.client_id=v_client and x.provider_key='MOBIMEDICAL') then v_conflict:='client_already_bound'; end if;
    end if;
   end if;
  end if;
 end if;

 if v_conflict is not null then
  if not v_dry then
   if rec.id is null then
    insert into private.eva_clinic_lsx_import_patients(empresa_id,product_id,provider_patient_id,cpf_sha256,phone_tail_sha256,status,conflict_code,
     provider_status,provider_plan_id,provider_plan_expiry,snapshot_sha256,first_run_id,last_run_id)
    values(r.empresa_id,r.product_id,v_pid,v_hash,v_phone_hash,'CONFLICT',v_conflict,v_status,v_plan,v_expiry,v_snapshot,r.id,r.id);
   else
    -- Um recibo IMPORTED que entra em conflito deixa de provar o vínculo (owned=false).
    update private.eva_clinic_lsx_import_patients set status='CONFLICT',conflict_code=v_conflict,last_run_id=r.id,last_seen_at=now(),updated_at=now()
     where id=rec.id;
    if rec.status='IMPORTED' then
     insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,causation_id)
     values(r.empresa_id,r.product_id,'clinic.lsx_import',rec.id,'clinic.lsx.patient.import.conflict','SYSTEM_RECONCILIATION',
      jsonb_build_object('receiptId',rec.id,'runId',r.id,'conflictCode',v_conflict),rec.import_command_id);
    end if;
   end if;
  end if;
  return jsonb_build_object('outcome','CONFLICT','code',v_conflict);
 end if;

 if v_dry then return jsonb_build_object('outcome','NEW'); end if;

 if v_client is null then
  select * into cfg from public.eva_clinic_product_config where empresa_id=r.empresa_id and product_id=r.product_id and provider_key='MOBIMEDICAL';
  select * into a from public.agents where id=cfg.default_agent_id and empresa_id=cfg.empresa_id and crm_enabled;
  if a.id is null or a.crm_pipeline_id is null or a.crm_default_stage_id is null then
   raise exception 'lsx_import_crm_route_required' using errcode='42501'; end if;
  -- Sem telefone e sem e-mail: o lead importado não entra em campanha nem em conversa.
  insert into public.crm_leads(empresa_id,pipeline_id,stage_id,contact_name,routed_product_id)
  values(r.empresa_id,a.crm_pipeline_id,a.crm_default_stage_id,v_name,r.product_id) returning * into lead;
  v_client:=lead.id;
 end if;

 if rec.id is null then
  insert into private.eva_clinic_lsx_import_patients(empresa_id,product_id,provider_patient_id,cpf_sha256,phone_tail_sha256,status,conflict_code,
   provider_status,provider_plan_id,provider_plan_expiry,snapshot_sha256,first_run_id,last_run_id)
  values(r.empresa_id,r.product_id,v_pid,v_hash,v_phone_hash,'CONFLICT','import_pending',v_status,v_plan,v_expiry,v_snapshot,r.id,r.id)
  returning * into rec;
 end if;
 cmd:=gen_random_uuid();
 payload:=jsonb_build_object('receiptId',rec.id,'runId',r.id,'providerPatientId',v_pid,'cpfSha256',v_hash,'clientId',v_client,
  'source','LSX_IMPORT_V1','externalEffects',false);
 insert into public.eva_commands(id,empresa_id,product_id,command_type,aggregate_type,aggregate_id,idempotency_key,payload,status,required_capability,risk_class,external_effect,reason_code)
 values(cmd,r.empresa_id,r.product_id,'clinic.lsx.patient.import','clinic.lsx_import',rec.id,'clinic-lsx-import:'||rec.id::text||':'||r.id::text,
  payload,'EXECUTED','org.manage','HIGH',false,'SYSTEM_RECONCILIATION');
 insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,causation_id)
 values(r.empresa_id,r.product_id,'clinic.lsx_import',rec.id,'clinic.lsx.patient.import','SYSTEM_RECONCILIATION',payload,cmd);
 insert into public.eva_clinic_provider_bindings(empresa_id,product_id,client_id,provider_key,provider_client_ref_hash,status,last_verified_at,metadata)
 values(r.empresa_id,r.product_id,v_client,'MOBIMEDICAL',v_hash,case when v_status='INACTIVE' then 'STALE' else 'ACTIVE' end,now(),
  jsonb_build_object('identityHashScheme','sha256-cpf-digits-v1','providerPatientId',v_pid,'financialClientMarker',v_client::text,
   'importReceiptId',rec.id::text,'importSource','LSX_IMPORT_V1'))
 returning * into b;
 update private.eva_clinic_lsx_import_patients set status='IMPORTED',conflict_code=null,client_id=v_client,binding_id=b.id,import_command_id=cmd,
  provider_status=v_status,provider_plan_id=v_plan,provider_plan_expiry=v_expiry,phone_tail_sha256=v_phone_hash,snapshot_sha256=v_snapshot,
  first_imported_at=now(),last_run_id=r.id,last_seen_at=now(),courtesy_status='PENDING',courtesy_next_attempt_at=now(),updated_at=now()
  where id=rec.id;
 return jsonb_build_object('outcome','NEW','linkedExistingClient',lead.id is null);
end; $$;
revoke all on function private.eva_clinic_lsx_import_one(private.eva_clinic_lsx_import_runs,jsonb) from public,anon,authenticated,service_role;

-- Uma página da LSX (até 50). p_next_page null encerra a rodada.
create function public.eva_clinic_lsx_import_apply_page(p_run_id uuid,p_page integer,p_patients jsonb,p_next_page integer,p_provider_count integer)
returns jsonb language plpgsql security definer set search_path='' as $$
declare r private.eva_clinic_lsx_import_runs; item jsonb; result jsonb; outcome text; code text;
 page jsonb:='{}'::jsonb; c jsonb;
begin
 if auth.role() is distinct from 'service_role' then raise exception 'Service role required' using errcode='42501'; end if;
 if p_run_id is null or p_page is null or jsonb_typeof(p_patients) is distinct from 'array' or jsonb_array_length(p_patients)>50
  or (p_next_page is not null and p_next_page<>p_page+1) or (p_provider_count is not null and p_provider_count<0) then
  raise exception 'lsx_import_page_invalid' using errcode='22023'; end if;
 select * into r from private.eva_clinic_lsx_import_runs where id=p_run_id for update;
 if r.id is null or r.status<>'RUNNING' then raise exception 'lsx_import_run_closed' using errcode='55000'; end if;
 if r.next_page is distinct from p_page then raise exception 'lsx_import_page_out_of_order' using errcode='55000'; end if;
 if r.mode='APPLY' and not private.eva_patient_plan_flag(r.empresa_id,'eva.clinic_lsx_import') then
  update private.eva_clinic_lsx_import_runs set status='FAILED',error_code='lsx_import_apply_disabled',finished_at=now(),updated_at=now() where id=r.id;
  return jsonb_build_object('runId',r.id,'status','FAILED','errorCode','lsx_import_apply_disabled','externalEffects',false);
 end if;
 c:=r.counters;
 for item in select value from jsonb_array_elements(p_patients) loop
  begin
   result:=private.eva_clinic_lsx_import_one(r,item);
  exception when others then
   -- Um cadastro ruim não derruba a página; a subtransação desfaz só ele.
   result:=jsonb_build_object('outcome','ERROR','code','sqlstate_'||lower(sqlstate));
  end;
  outcome:=result->>'outcome'; code:=result->>'code';
  page:=jsonb_set(page,array[outcome],to_jsonb(coalesce((page->>outcome)::integer,0)+1));
  c:=jsonb_set(c,array[outcome],to_jsonb(coalesce((c->>outcome)::integer,0)+1));
  if outcome='CONFLICT' then
   c:=jsonb_set(c,array['conflictCodes',code],to_jsonb(coalesce((c#>>array['conflictCodes',code])::integer,0)+1));
  elsif outcome in ('SKIPPED','ERROR') then
   c:=jsonb_set(c,array['skipCodes',code],to_jsonb(coalesce((c#>>array['skipCodes',code])::integer,0)+1));
  end if;
  if (result->>'linkedExistingClient')='true' then
   c:=jsonb_set(c,array['linkedExistingClient'],to_jsonb(coalesce((c->>'linkedExistingClient')::integer,0)+1));
  end if;
 end loop;
 update private.eva_clinic_lsx_import_runs set counters=c,pages_read=pages_read+1,next_page=p_next_page,
  provider_count=coalesce(p_provider_count,provider_count),updated_at=now(),
  status=case when p_next_page is null then 'COMPLETED' else 'RUNNING' end,
  finished_at=case when p_next_page is null then now() end,
  -- Só uma leitura completa em APPLY sabe quem sumiu da LSX (relatório; nada é apagado).
  missing_count=case when p_next_page is null and r.mode='APPLY' then (select count(*)::integer from private.eva_clinic_lsx_import_patients x
   where x.empresa_id=r.empresa_id and x.product_id=r.product_id and x.status='IMPORTED' and x.last_run_id<>r.id) end
  where id=r.id returning * into r;
 return jsonb_build_object('runId',r.id,'mode',r.mode,'status',r.status,'page',p_page,'nextPage',r.next_page,'pageCounters',page,
  'counters',r.counters,'pagesRead',r.pages_read,'providerCount',r.provider_count,'missingCount',r.missing_count,'externalEffects',false);
end; $$;
revoke all on function public.eva_clinic_lsx_import_apply_page(uuid,integer,jsonb,integer,integer) from public,anon,authenticated;
grant execute on function public.eva_clinic_lsx_import_apply_page(uuid,integer,jsonb,integer,integer) to service_role;

create function public.eva_clinic_lsx_import_run_fail(p_run_id uuid,p_error_code text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare r private.eva_clinic_lsx_import_runs;
begin
 if auth.role() is distinct from 'service_role' then raise exception 'Service role required' using errcode='42501'; end if;
 if coalesce(p_error_code,'') !~ '^[a-z0-9_]{1,80}$' then raise exception 'lsx_import_error_code_invalid' using errcode='22023'; end if;
 update private.eva_clinic_lsx_import_runs set status='FAILED',error_code=p_error_code,finished_at=now(),updated_at=now()
  where id=p_run_id and status='RUNNING' returning * into r;
 if r.id is null then raise exception 'lsx_import_run_closed' using errcode='55000'; end if;
 return jsonb_build_object('runId',r.id,'status',r.status,'errorCode',r.error_code,'counters',r.counters,'externalEffects',false);
end; $$;
revoke all on function public.eva_clinic_lsx_import_run_fail(uuid,text) from public,anon,authenticated;
grant execute on function public.eva_clinic_lsx_import_run_fail(uuid,text) to service_role;

-- Fila da cortesia de 30 dias. O worker chama public.eva_clinic_courtesy_grant (Frente B).
create function public.eva_clinic_lsx_import_courtesy_claim(p_empresa_id uuid,p_product_id uuid,p_limit integer default 25)
returns jsonb language plpgsql security definer set search_path='' as $$
begin
 if auth.role() is distinct from 'service_role' then raise exception 'Service role required' using errcode='42501'; end if;
 if p_empresa_id is null or p_product_id is null or p_limit is null or p_limit not between 1 and 50 then
  raise exception 'lsx_import_scope_invalid' using errcode='22023'; end if;
 if not private.eva_patient_plan_flag(p_empresa_id,'eva.clinic_lsx_import') then
  return jsonb_build_object('records','[]'::jsonb,'externalEffects',false); end if;
 return jsonb_build_object('records',coalesce((select jsonb_agg(jsonb_build_object('receiptId',x.id,'clientId',x.client_id) order by x.first_imported_at,x.id)
  from (select p.id,p.client_id,p.first_imported_at from private.eva_clinic_lsx_import_patients p
   where p.empresa_id=p_empresa_id and p.product_id=p_product_id and p.status='IMPORTED' and p.courtesy_status='PENDING'
    and (p.courtesy_next_attempt_at is null or p.courtesy_next_attempt_at<=now())
   order by p.first_imported_at,p.id limit p_limit) x),'[]'::jsonb),'externalEffects',false);
end; $$;
revoke all on function public.eva_clinic_lsx_import_courtesy_claim(uuid,uuid,integer) from public,anon,authenticated;
grant execute on function public.eva_clinic_lsx_import_courtesy_claim(uuid,uuid,integer) to service_role;

create function public.eva_clinic_lsx_import_courtesy_mark(p_receipt_id uuid,p_granted boolean,p_code text default null)
returns jsonb language plpgsql security definer set search_path='' as $$
declare rec private.eva_clinic_lsx_import_patients;
begin
 if auth.role() is distinct from 'service_role' then raise exception 'Service role required' using errcode='42501'; end if;
 if p_granted is null or (p_code is not null and p_code !~ '^[a-z0-9_]{1,80}$') then raise exception 'lsx_import_courtesy_invalid' using errcode='22023'; end if;
 select * into rec from private.eva_clinic_lsx_import_patients where id=p_receipt_id for update;
 if rec.id is null or rec.status<>'IMPORTED' then raise exception 'lsx_import_courtesy_denied' using errcode='42501'; end if;
 if rec.courtesy_status='GRANTED' then return jsonb_build_object('receiptId',rec.id,'courtesyStatus','GRANTED','replayed',true,'externalEffects',false); end if;
 if rec.courtesy_status<>'PENDING' then raise exception 'lsx_import_courtesy_denied' using errcode='42501'; end if;
 if p_granted then
  update private.eva_clinic_lsx_import_patients set courtesy_status='GRANTED',courtesy_granted_at=now(),courtesy_last_code=null,
   courtesy_next_attempt_at=null,updated_at=now() where id=rec.id returning * into rec;
  insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,causation_id)
  values(rec.empresa_id,rec.product_id,'clinic.lsx_import',rec.id,'clinic.lsx.patient.import.courtesy','SYSTEM_RECONCILIATION',
   jsonb_build_object('receiptId',rec.id,'clientId',rec.client_id,'days',30),rec.import_command_id);
 else
  update private.eva_clinic_lsx_import_patients set courtesy_attempts=courtesy_attempts+1,courtesy_last_code=p_code,
   courtesy_next_attempt_at=now()+least(interval '5 minutes'*power(2,least(courtesy_attempts,10)),interval '24 hours'),updated_at=now()
   where id=rec.id returning * into rec;
 end if;
 return jsonb_build_object('receiptId',rec.id,'courtesyStatus',rec.courtesy_status,'attempts',rec.courtesy_attempts,'externalEffects',false);
end; $$;
revoke all on function public.eva_clinic_lsx_import_courtesy_mark(uuid,boolean,text) from public,anon,authenticated;
grant execute on function public.eva_clinic_lsx_import_courtesy_mark(uuid,boolean,text) to service_role;

-- ── Patches com asserção ─────────────────────────────────────────────────────────────────
create function private.eva_clinic_lsx_import_patch(p_target regprocedure,p_old text,p_new text)
returns void language plpgsql set search_path='' as $$
declare b pg_catalog.pg_proc; a pg_catalog.pg_proc; d text;
begin
 select * into strict b from pg_catalog.pg_proc where oid=p_target;
 d:=pg_catalog.pg_get_functiondef(p_target);
 if length(p_old)=0 or (length(d)-length(replace(d,p_old,'')))/length(p_old)<>1 then
  raise exception 'clinic_lsx_import_definition_mismatch: %',p_target; end if;
 execute replace(d,p_old,p_new);
 select * into strict a from pg_catalog.pg_proc where oid=p_target;
 if a.oid is distinct from b.oid or a.proowner is distinct from b.proowner
 or a.proacl is distinct from b.proacl or a.prosecdef is distinct from b.prosecdef
 or a.proconfig is distinct from b.proconfig or a.provolatile is distinct from b.provolatile then
  raise exception 'clinic_lsx_import_security_changed: %',p_target; end if;
end; $$;
revoke all on function private.eva_clinic_lsx_import_patch(regprocedure,text,text) from public,anon,authenticated,service_role;

-- 1. Proveniência: um recibo de importação IMPORTED, com comando executado e evento igual.
select private.eva_clinic_lsx_import_patch('private.eva_clinic_financial_binding_owned(public.eva_clinic_provider_bindings)',
 $old$and c.payload->>'status'='VERIFIED' and c.payload->>'receiptHash'=t.receipt_hash)$old$,
 $new$and c.payload->>'status'='VERIFIED' and c.payload->>'receiptHash'=t.receipt_hash)
  or exists(select 1 from private.eva_clinic_lsx_import_patients r
   join public.eva_commands c on c.id=r.import_command_id and c.empresa_id=r.empresa_id and c.product_id=r.product_id
    and c.aggregate_id=r.id and c.command_type='clinic.lsx.patient.import' and c.status='EXECUTED'
   join public.eva_event_ledger e on e.causation_id=c.id and e.empresa_id=c.empresa_id and e.product_id=c.product_id
    and e.aggregate_id=c.aggregate_id and e.event_type=c.command_type and e.payload=c.payload
   where r.id::text=b.metadata->>'importReceiptId' and r.empresa_id=b.empresa_id and r.product_id=b.product_id
    and r.client_id=b.client_id and r.binding_id=b.id and r.cpf_sha256=b.provider_client_ref_hash and r.status='IMPORTED'
    and r.provider_patient_id=b.metadata->>'providerPatientId' and b.metadata->>'financialClientMarker'=b.client_id::text
    and c.payload->>'providerPatientId'=r.provider_patient_id and c.payload->>'cpfSha256'=r.cpf_sha256
    and c.payload->>'clientId'=r.client_id::text and c.payload->>'receiptId'=r.id::text)$new$);

-- 2. O pronto atendimento pago sabe que precisa carimbar o paciente importado na LSX.
select private.eva_clinic_lsx_import_patch('public.eva_clinic_financial_sync_command(uuid,uuid,text,jsonb)',
 $old$'extraLife',coalesce(t.financial_state->>'extraLife','false')='true');$old$,
 $new$'extraLife',coalesce(t.financial_state->>'extraLife','false')='true',
   'importedBinding',coalesce(b.metadata ? 'importReceiptId' and not (b.metadata ? 'receiptHash'),false));$new$);

-- 3. A reconciliação automática não escreve na LSX por um importado ainda não carimbado.
select private.eva_clinic_lsx_import_patch('public.eva_clinic_financial_sync_claim_batch(uuid,uuid,integer)',
 $old$if actor is null or not private.eva_patient_principal_mutation_allowed(actor) then continue; end if;$old$,
 $new$if actor is null or not private.eva_patient_principal_mutation_allowed(actor) then continue; end if;
  -- LSX import (20261024270300): stamped on the patient's first paid P.A. click only.
  if b.metadata ? 'importReceiptId' and not (b.metadata ? 'receiptHash') then continue; end if;$new$);

-- 4. Portal: quem se cadastra com o CPF de um importado fica com o cliente importado, só
--    com o telefone verificado igual ao da LSX (ou LSX sem telefone).
select private.eva_clinic_lsx_import_patch('private.eva_patient_plan_scope(uuid,boolean)',
 $old$   -- Leads of this tenant that chatted from the phone the patient just confirmed by OTP.
   select count(*) into n from public.crm_leads where empresa_id=cfg.empresa_id
     and regexp_replace(coalesce(contact_number,''),'[^0-9]','','g')=regexp_replace(ip.phone,'[^0-9]','','g');
   if n=0 then$old$,
 $new$   -- LSX import (20261024270300): the client imported from LSX with this CPF, only when
   -- the OTP-verified phone matches the LSX phone (last 8 digits) or LSX had no phone,
   -- and no account is bound to it yet. A CPF alone never takes over an account.
   declare lsx_receipt uuid; lsx_client uuid; begin
    if private.eva_patient_plan_flag(cfg.empresa_id,'eva.clinic_lsx_import') then
     select r.id,r.client_id into lsx_receipt,lsx_client from private.eva_clinic_lsx_import_patients r
      where r.empresa_id=cfg.empresa_id and r.product_id=cfg.product_id and r.status='IMPORTED'
       and r.cpf_sha256=encode(extensions.digest(ip.cpf_digits,'sha256'),'hex')
       and (r.phone_tail_sha256 is null or r.phone_tail_sha256=private.eva_clinic_lsx_phone_tail_hash(ip.phone))
       and not exists(select 1 from public.eva_client_auth_links al where al.client_id=r.client_id)
      for update of r;
    end if;
    if lsx_receipt is not null then
     update private.eva_clinic_lsx_import_patients x set claimed_user_id=p_user,claimed_at=now(),updated_at=now() where x.id=lsx_receipt;
     client_id:=lsx_client;
    end if;
   end;
   -- Leads of this tenant that chatted from the phone the patient just confirmed by OTP.
   select count(*) into n from public.crm_leads where empresa_id=cfg.empresa_id
     and regexp_replace(coalesce(contact_number,''),'[^0-9]','','g')=regexp_replace(ip.phone,'[^0-9]','','g');
   if client_id is not null then
    n:=0;
   elsif n=0 then$new$);

drop function private.eva_clinic_lsx_import_patch(regprocedure,text,text);

notify pgrst,'reload schema';
commit;
