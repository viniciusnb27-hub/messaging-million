-- eva_clinic_lsx_cadastro_espelho_20261025: a EVA é a fonte do cadastro do paciente na LSX.
--
-- Decisão do dono (25/10): quando um dado cadastral confirmado muda na EVA, a EVA espelha a
-- mudança na LSX (update-patient). Caso real: o telefone da LSX diferente do telefone verificado
-- na EVA travava a adoção do paciente (clinic_patient_adopt_phone_mismatch) e o vídeo não abria.
--
-- Campos que o update-patient da LSX aceita (adapter _shared/mobmedical.ts e documentação da
-- LSX): name, email, phone, birth_date, gender, holder_cpf, plan_id e datas do plano,
-- card_number/beneficiary_plan_code, tags, address, extra_fields, document_country, nationality,
-- foreign_document. A EVA só guarda nome, e-mail e telefone do paciente; plano, tags,
-- holder_cpf e extra_fields já são da sincronização financeira; data de nascimento, sexo,
-- endereço e documento estrangeiro a EVA não tem. O CPF é a chave e nunca muda.
--
-- Só sai da EVA dado confirmado (private.eva_clinic_lsx_profile_mirror_source):
--   * telefone: o de eva_identity_profiles, igual ao telefone confirmado por OTP (auth.users);
--   * e-mail: o do perfil quando confirmado no auth; senão o e-mail de contato que o próprio
--     titular gravou na conta dele (patient_contact_email);
--   * nome: o que o titular gravou na conta (full_name) ou, sem ele, o nome do perfil.
--
-- O que esta migration cria (tudo desligado pelo flag eva.clinic_lsx_phone_mirror, padrão false):
--   1. private.eva_clinic_lsx_profile_mirror_jobs: outbox idempotente, um pedido aberto por
--      cliente. Não guarda CPF, telefone, e-mail nem nome: o worker lê os valores na hora.
--   2. Gatilhos em eva_identity_profiles e auth.users enfileiram o cliente quando um desses
--      dados muda (falha no enfileiramento nunca derruba a gravação do perfil).
--   3. RPCs só service_role para o worker: claim (resolve o alvo LSX e recusa paciente de outro
--      cliente EVA) e finish (retry com backoff 1 min → 6 h, 8 tentativas, ledger sem dado
--      pessoal).
--   4. C-Level com org.manage: request ("Reenviar cadastro para a LSX"), status, batch
--      (DRY_RUN, LIVE_DRY_RUN, APPLY) e batch_report. O pedido manual, quando corrige, libera
--      de forma auditada a sync UNKNOWN do paciente (patient.clinic.financial.manual-reset).
--
-- Alvo LSX: o vínculo provado do cliente (providerPatientId), ou exatamente 1 paciente LSX com o
-- CPF (o worker confere ao vivo) que não esteja marcado para outro cliente EVA. Um CPF com
-- vínculo ou recibo de importação de outro cliente é recusado aqui, antes de qualquer chamada.
--
-- SECURITY DEFINER nas RPCs: as tabelas são do schema private (RLS ligada, policy restritiva,
-- nenhum GRANT), como as demais RPCs da clínica. As do worker exigem service_role e só ele tem
-- EXECUTE; as de C-Level só authenticated (batch e report também service_role) e autorizam
-- dentro por private.eva_patient_principal_assert. Os helpers de leitura são INVOKER.

begin;

insert into private.eva_feature_flag_defaults(flag_key,enabled)
values('eva.clinic_lsx_phone_mirror',false)
on conflict(flag_key) do nothing;

insert into public.eva_reason_codes(code,domain,title,risk_class)
values('CLINIC_LSX_PROFILE_MIRROR','CLINIC','Cadastro do paciente espelhado da EVA para a LSX','HIGH')
on conflict(code) do nothing;

create table private.eva_clinic_lsx_profile_mirror_jobs (
 id uuid primary key default gen_random_uuid(),
 empresa_id uuid not null references public.crm_empresas(id),
 product_id uuid not null references public.eva_products(id),
 client_id uuid not null references public.crm_leads(id),
 user_id uuid not null references auth.users(id),
 source text not null check(source in ('AUTO','MANUAL','BATCH')),
 -- Só lê a LSX e registra quais campos divergem; nunca escreve.
 dry_run boolean not null default false,
 batch_id uuid,
 -- Pedido manual: ao corrigir, libera a sync UNKNOWN do paciente.
 release_sync boolean not null default false,
 status text not null default 'PENDING' check(status in ('PENDING','RUNNING','SUCCEEDED','SKIPPED','FAILED')),
 attempts integer not null default 0 check(attempts between 0 and 100),
 next_attempt_at timestamptz not null default now(),
 lease_id uuid,
 lease_until timestamptz,
 -- Um dado mudou enquanto o pedido rodava: ao terminar, abre outro.
 rerun boolean not null default false,
 last_code text check(last_code is null or last_code ~ '^[a-z0-9_]{1,80}$'),
 fields text[] not null default '{}' check(fields <@ array['name','email','phone']::text[]),
 provider_patient_id text check(provider_patient_id ~ '^[1-9][0-9]{0,14}$'),
 requested_by uuid references auth.users(id),
 created_at timestamptz not null default now(),
 updated_at timestamptz not null default now(),
 finished_at timestamptz,
 check((status='RUNNING')=(lease_id is not null and lease_until is not null)),
 check((status in ('SUCCEEDED','SKIPPED','FAILED'))=(finished_at is not null))
);
create unique index eva_clinic_lsx_profile_mirror_one_open on private.eva_clinic_lsx_profile_mirror_jobs(empresa_id,product_id,client_id)
 where status in ('PENDING','RUNNING');
create index eva_clinic_lsx_profile_mirror_queue on private.eva_clinic_lsx_profile_mirror_jobs(empresa_id,product_id,next_attempt_at)
 where status='PENDING';
create index eva_clinic_lsx_profile_mirror_client on private.eva_clinic_lsx_profile_mirror_jobs(client_id,created_at desc);
create index eva_clinic_lsx_profile_mirror_user on private.eva_clinic_lsx_profile_mirror_jobs(user_id);
create index eva_clinic_lsx_profile_mirror_batch on private.eva_clinic_lsx_profile_mirror_jobs(batch_id) where batch_id is not null;

alter table private.eva_clinic_lsx_profile_mirror_jobs enable row level security;
create policy eva_clinic_lsx_profile_mirror_jobs_deny on private.eva_clinic_lsx_profile_mirror_jobs
 as restrictive for all to public using (false) with check (false);
revoke all on private.eva_clinic_lsx_profile_mirror_jobs from public,anon,authenticated,service_role;

-- Dados confirmados do titular que podem ir para a LSX. Campo ausente = não confirmado.
create function private.eva_clinic_lsx_profile_mirror_source(p_user uuid)
returns jsonb language sql stable security invoker set search_path='' as $$
 select jsonb_strip_nulls(jsonb_build_object(
  'cpf',ip.cpf_digits,
  'name',case when length(v.meta_name)>=3 then v.meta_name when length(v.profile_name)>=3 then v.profile_name end,
  'email',case
   when ip.email is not null and u.email_confirmed_at is not null and lower(btrim(u.email))=lower(btrim(ip.email))
    and lower(btrim(ip.email)) ~ '^[^\s@]+@[^\s@]+\.[^\s@]+$' and lower(btrim(ip.email)) !~ '\.(invalid|local|test|example)$'
    then lower(btrim(ip.email))
   when v.contact_email ~ '^[^\s@]+@[^\s@]+\.[^\s@]+$' and v.contact_email !~ '\.(invalid|local|test|example)$' and length(v.contact_email)<=254
    then v.contact_email end,
  'phone',case when u.phone_confirmed_at is not null and length(v.profile_phone) between 10 and 13
   and regexp_replace(coalesce(u.phone,''),'[^0-9]','','g')=v.profile_phone then btrim(ip.phone) end))
 from public.eva_identity_profiles ip
 join auth.users u on u.id=ip.user_id
 cross join lateral (select
   left(btrim(regexp_replace(coalesce(u.raw_user_meta_data->>'full_name',''),'\s+',' ','g')),160) meta_name,
   left(btrim(regexp_replace(coalesce(ip.display_name,''),'\s+',' ','g')),160) profile_name,
   lower(btrim(coalesce(u.raw_user_meta_data->>'patient_contact_email',''))) contact_email,
   regexp_replace(coalesce(ip.phone,''),'[^0-9]','','g') profile_phone) v
 where ip.user_id=p_user and ip.status='active' and u.deleted_at is null
  and (u.banned_until is null or u.banned_until<=now());
$$;
revoke all on function private.eva_clinic_lsx_profile_mirror_source(uuid) from public,anon,authenticated,service_role;

-- Alvo LSX do cliente. Devolve {code} quando não pode espelhar, {mode,providerPatientId} quando pode.
create function private.eva_clinic_lsx_profile_mirror_target(p_empresa uuid,p_product uuid,p_client uuid,p_cpf text)
returns jsonb language plpgsql stable security invoker set search_path='' as $$
declare v_hash text:=encode(extensions.digest(p_cpf,'sha256'),'hex'); b public.eva_clinic_provider_bindings; n integer;
begin
 -- O CPF tem vínculo ou recibo de importação de outro cliente EVA: nunca espelhar.
 if exists(select 1 from public.eva_clinic_provider_bindings x where x.empresa_id=p_empresa and x.product_id=p_product
    and x.provider_key='MOBIMEDICAL' and x.provider_client_ref_hash=v_hash and x.client_id<>p_client)
  or exists(select 1 from private.eva_clinic_lsx_import_patients r where r.empresa_id=p_empresa and r.product_id=p_product
    and r.cpf_sha256=v_hash and r.client_id is not null and r.client_id<>p_client) then
  return jsonb_build_object('code','lsx_patient_bound_other_client');
 end if;
 -- A importação viu o CPF em dois pacientes LSX, ou o mesmo id com outro CPF.
 if exists(select 1 from private.eva_clinic_lsx_import_patients r where r.empresa_id=p_empresa and r.product_id=p_product
    and r.cpf_sha256=v_hash and r.status='CONFLICT' and r.conflict_code in ('cpf_on_two_provider_patients','provider_patient_cpf_changed')) then
  return jsonb_build_object('code','lsx_patient_ambiguous');
 end if;
 select count(*) into n from public.eva_clinic_provider_bindings x where x.empresa_id=p_empresa and x.product_id=p_product
  and x.client_id=p_client and x.provider_key='MOBIMEDICAL';
 if n>1 then return jsonb_build_object('code','binding_ambiguous'); end if;
 if n=1 then
  select * into b from public.eva_clinic_provider_bindings x where x.empresa_id=p_empresa and x.product_id=p_product
   and x.client_id=p_client and x.provider_key='MOBIMEDICAL';
  if b.provider_client_ref_hash is distinct from v_hash then return jsonb_build_object('code','binding_cpf_mismatch'); end if;
  -- Vínculo ativo e provado: o worker exige exatamente este paciente LSX.
  if b.status='ACTIVE' and coalesce(b.metadata->>'providerPatientId','') ~ '^[1-9][0-9]{0,14}$'
   and private.eva_clinic_financial_binding_owned(b) then
   return jsonb_build_object('mode','BOUND','providerPatientId',b.metadata->>'providerPatientId');
  end if;
 end if;
 return jsonb_build_object('mode','CPF_UNIQUE');
end; $$;
revoke all on function private.eva_clinic_lsx_profile_mirror_target(uuid,uuid,uuid,text) from public,anon,authenticated,service_role;

-- Abre (ou junta a um pedido aberto) o espelhamento do cliente. Idempotente por cliente.
create function private.eva_clinic_lsx_profile_mirror_enqueue(p_empresa uuid,p_product uuid,p_client uuid,p_user uuid,
 p_source text,p_actor uuid,p_dry_run boolean default false,p_batch uuid default null)
returns jsonb language plpgsql security definer set search_path='' as $$
declare j private.eva_clinic_lsx_profile_mirror_jobs; v_manual boolean:=p_source='MANUAL';
begin
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('lsx-profile-mirror:'||p_empresa::text||':'||p_client::text,0));
 select * into j from private.eva_clinic_lsx_profile_mirror_jobs where empresa_id=p_empresa and product_id=p_product
  and client_id=p_client and status in ('PENDING','RUNNING') for update;
 if j.id is not null then
  if j.status='RUNNING' then
   update private.eva_clinic_lsx_profile_mirror_jobs set rerun=rerun or not p_dry_run,release_sync=release_sync or v_manual,
    requested_by=case when v_manual then p_actor else requested_by end,updated_at=now() where id=j.id;
  else
   -- Um pedido real vence um dry run; o manual zera as tentativas e passa à frente.
   update private.eva_clinic_lsx_profile_mirror_jobs set user_id=p_user,dry_run=dry_run and p_dry_run,
    source=case when v_manual then 'MANUAL' else source end,release_sync=release_sync or v_manual,
    attempts=case when v_manual then 0 else attempts end,next_attempt_at=least(next_attempt_at,now()),
    requested_by=case when v_manual then p_actor else requested_by end,updated_at=now() where id=j.id;
  end if;
  return jsonb_build_object('jobId',j.id,'queued',false);
 end if;
 insert into private.eva_clinic_lsx_profile_mirror_jobs(empresa_id,product_id,client_id,user_id,source,dry_run,batch_id,release_sync,requested_by)
 values(p_empresa,p_product,p_client,p_user,p_source,p_dry_run,p_batch,v_manual,p_actor) returning * into j;
 return jsonb_build_object('jobId',j.id,'queued',true);
end; $$;
revoke all on function private.eva_clinic_lsx_profile_mirror_enqueue(uuid,uuid,uuid,uuid,text,uuid,boolean,uuid) from public,anon,authenticated,service_role;

-- Fecha uma tentativa: retry com backoff ou estado final, ledger e liberação da sync UNKNOWN.
create function private.eva_clinic_lsx_profile_mirror_close(p_job private.eva_clinic_lsx_profile_mirror_jobs,p_outcome text,
 p_code text,p_provider_patient_id text,p_fields text[])
returns jsonb language plpgsql security definer set search_path='' as $$
declare j private.eva_clinic_lsx_profile_mirror_jobs; v_status text; s private.eva_clinic_financial_syncs; v_released integer:=0;
 v_stamp text:=to_char(now() at time zone 'UTC','YYYYMMDD"T"HH24MISS');
begin
 v_status:=case when p_outcome<>'RETRY' then p_outcome when p_job.attempts+1>=8 then 'FAILED' else 'PENDING' end;
 update private.eva_clinic_lsx_profile_mirror_jobs set status=v_status,
  attempts=attempts+case when p_outcome='RETRY' then 1 else 0 end,
  next_attempt_at=case when v_status='PENDING' then now()+least(interval '1 minute'*power(2,least(p_job.attempts,10)),interval '6 hours') else next_attempt_at end,
  lease_id=null,lease_until=null,last_code=p_code,fields=coalesce(p_fields,'{}'),
  provider_patient_id=coalesce(p_provider_patient_id,provider_patient_id),
  rerun=case when v_status='PENDING' then false else rerun end,
  finished_at=case when v_status in ('SUCCEEDED','SKIPPED','FAILED') then now() end,updated_at=now()
  where id=p_job.id returning * into j;

 -- Pedido manual que deixou a LSX igual à EVA: a sync UNKNOWN sem paciente nem recibo é
 -- liberada para nova tentativa, como o reset manual documentado (ESTADO-ATUAL).
 if v_status='SUCCEEDED' and j.release_sync and not j.dry_run then
  for s in select * from private.eva_clinic_financial_syncs f where f.empresa_id=j.empresa_id and f.product_id=j.product_id
    and f.client_id=j.client_id and f.status='UNKNOWN' and f.provider_patient_id is null and f.receipt_hash is null for update loop
   update public.eva_commands set idempotency_key=idempotency_key||':reset-'||v_stamp where id=s.consent_command_id;
   delete from private.eva_clinic_financial_syncs where id=s.id;
   insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,causation_id,actor_user_id)
   values(j.empresa_id,j.product_id,'clinic.financial_sync',s.id,'patient.clinic.financial.manual-reset','CLINIC_LSX_PROFILE_MIRROR',
    jsonb_build_object('syncId',s.id,'clientId',s.client_id,'mirrorJobId',j.id,'consentCommandId',s.consent_command_id,'source','LSX_PROFILE_MIRROR'),
    j.id,j.requested_by);
   v_released:=v_released+1;
  end loop;
 end if;

 insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,actor_user_id)
 values(j.empresa_id,j.product_id,'clinic.lsx_profile_mirror',j.id,
  'clinic.lsx.patient.profile_mirror.'||case when p_outcome='RETRY' and v_status='PENDING' then 'retry' else lower(v_status) end,
  'CLINIC_LSX_PROFILE_MIRROR',
  jsonb_build_object('jobId',j.id,'clientId',j.client_id,'source',j.source,'dryRun',j.dry_run,'batchId',j.batch_id,'status',j.status,
   'code',p_code,'attempts',j.attempts,'fields',to_jsonb(j.fields),'providerPatientId',j.provider_patient_id,'releasedSyncs',v_released),
  j.requested_by);

 if j.status in ('SUCCEEDED','SKIPPED','FAILED') and j.rerun then
  perform private.eva_clinic_lsx_profile_mirror_enqueue(j.empresa_id,j.product_id,j.client_id,j.user_id,'AUTO',null);
 end if;
 return jsonb_build_object('jobId',j.id,'status',j.status,'attempts',j.attempts,'code',j.last_code,'fields',to_jsonb(j.fields),
  'nextAttemptAt',case when j.status='PENDING' then j.next_attempt_at end,'releasedSyncs',v_released,'externalEffects',false);
end; $$;
revoke all on function private.eva_clinic_lsx_profile_mirror_close(private.eva_clinic_lsx_profile_mirror_jobs,text,text,text,text[]) from public,anon,authenticated,service_role;

-- Gatilho: dado cadastral mudou. Nunca derruba a gravação do perfil.
create function private.eva_clinic_lsx_profile_mirror_on_change()
returns trigger language plpgsql security definer set search_path='' as $$
declare v_user uuid; l record;
begin
 -- Campos lidos em comandos separados: NEW de auth.users não tem user_id.
 if tg_table_schema='auth' then v_user:=new.id; else v_user:=new.user_id; end if;
 begin
  for l in select al.empresa_id,al.client_id,cfg.product_id from public.eva_client_auth_links al
    join public.eva_clinic_product_config cfg on cfg.empresa_id=al.empresa_id and cfg.provider_key='MOBIMEDICAL' and cfg.enabled
    where al.user_id=v_user and al.status='ACTIVE' loop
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

create trigger eva_clinic_lsx_profile_mirror_identity
 after update of phone,email,display_name,status on public.eva_identity_profiles
 for each row when ((old.phone,old.email,old.display_name,old.status) is distinct from (new.phone,new.email,new.display_name,new.status))
 execute function private.eva_clinic_lsx_profile_mirror_on_change();
create trigger eva_clinic_lsx_profile_mirror_auth
 after update of phone,phone_confirmed_at,email,email_confirmed_at,raw_user_meta_data on auth.users
 for each row when ((old.phone,old.phone_confirmed_at,old.email,old.email_confirmed_at,
   old.raw_user_meta_data->>'full_name',old.raw_user_meta_data->>'patient_contact_email')
  is distinct from (new.phone,new.phone_confirmed_at,new.email,new.email_confirmed_at,
   new.raw_user_meta_data->>'full_name',new.raw_user_meta_data->>'patient_contact_email'))
 execute function private.eva_clinic_lsx_profile_mirror_on_change();

-- Worker: pega até p_limit pedidos vencidos (manual primeiro) com os dados confirmados.
create function public.eva_clinic_lsx_profile_mirror_claim(p_empresa_id uuid,p_product_id uuid,p_limit integer default 10)
returns jsonb language plpgsql security definer set search_path='' as $$
declare cfg public.eva_clinic_product_config; j private.eva_clinic_lsx_profile_mirror_jobs; v_src jsonb; v_tgt jsonb;
 v_code text; v_lease uuid; v_records jsonb:='[]'::jsonb; v_skipped integer:=0;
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
  v_code:=null; v_tgt:=null;
  if not exists(select 1 from public.eva_client_auth_links l where l.empresa_id=j.empresa_id and l.client_id=j.client_id
    and l.user_id=j.user_id and l.status='ACTIVE') then v_code:='auth_link_missing'; end if;
  if v_code is null then
   v_src:=private.eva_clinic_lsx_profile_mirror_source(j.user_id);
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

create function public.eva_clinic_lsx_profile_mirror_finish(p_job_id uuid,p_lease_id uuid,p_outcome text,p_code text,
 p_provider_patient_id text default null,p_fields text[] default '{}')
returns jsonb language plpgsql security definer set search_path='' as $$
declare j private.eva_clinic_lsx_profile_mirror_jobs;
begin
 if auth.role() is distinct from 'service_role' then raise exception 'Service role required' using errcode='42501'; end if;
 if p_job_id is null or p_lease_id is null or p_outcome is null or p_outcome not in ('SUCCEEDED','SKIPPED','RETRY','FAILED')
  or coalesce(p_code,'') !~ '^[a-z0-9_]{1,80}$'
  or (p_provider_patient_id is not null and p_provider_patient_id !~ '^[1-9][0-9]{0,14}$')
  or not (coalesce(p_fields,'{}') <@ array['name','email','phone']::text[]) then
  raise exception 'lsx_profile_mirror_finish_invalid' using errcode='22023'; end if;
 select * into j from private.eva_clinic_lsx_profile_mirror_jobs where id=p_job_id for update;
 if j.id is null or j.status<>'RUNNING' or j.lease_id is distinct from p_lease_id then
  raise exception 'lsx_profile_mirror_lease_lost' using errcode='55000'; end if;
 return private.eva_clinic_lsx_profile_mirror_close(j,p_outcome,p_code,p_provider_patient_id,p_fields);
end; $$;
revoke all on function public.eva_clinic_lsx_profile_mirror_finish(uuid,uuid,text,text,text,text[]) from public,anon,authenticated;
grant execute on function public.eva_clinic_lsx_profile_mirror_finish(uuid,uuid,text,text,text,text[]) to service_role;

-- C-Level com org.manage: "Reenviar cadastro para a LSX" na ficha do paciente.
create function public.eva_clinic_lsx_profile_mirror_request(p_empresa uuid,p_client_id uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare v_product uuid; v_user uuid; v_result jsonb;
begin
 v_product:=private.eva_patient_principal_assert(p_empresa);
 if not private.eva_patient_plan_flag(p_empresa,'eva.clinic_lsx_phone_mirror') then
  raise exception 'lsx_profile_mirror_disabled' using errcode='42501'; end if;
 select l.user_id into v_user from public.eva_client_auth_links l
  where l.empresa_id=p_empresa and l.client_id=p_client_id and l.status='ACTIVE';
 if v_user is null then raise exception 'lsx_profile_mirror_client_unlinked' using errcode='22023'; end if;
 v_result:=private.eva_clinic_lsx_profile_mirror_enqueue(p_empresa,v_product,p_client_id,v_user,'MANUAL',auth.uid());
 insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,actor_user_id)
 values(p_empresa,v_product,'clinic.lsx_profile_mirror',(v_result->>'jobId')::uuid,'clinic.lsx.patient.profile_mirror.requested',
  'CLINIC_LSX_PROFILE_MIRROR',jsonb_build_object('jobId',v_result->>'jobId','clientId',p_client_id,'source','MANUAL'),auth.uid());
 return v_result||jsonb_build_object('externalEffects',false);
end; $$;
revoke all on function public.eva_clinic_lsx_profile_mirror_request(uuid,uuid) from public,anon,service_role;
grant execute on function public.eva_clinic_lsx_profile_mirror_request(uuid,uuid) to authenticated;

create function private.eva_clinic_lsx_profile_mirror_view(j private.eva_clinic_lsx_profile_mirror_jobs)
returns jsonb language sql stable security invoker set search_path='' as $$
 select jsonb_build_object('jobId',j.id,'status',j.status,'code',j.last_code,'source',j.source,'dryRun',j.dry_run,
  'attempts',j.attempts,'fields',to_jsonb(j.fields),'createdAt',j.created_at,'updatedAt',j.updated_at,'finishedAt',j.finished_at,
  'nextAttemptAt',case when j.status='PENDING' then j.next_attempt_at end);
$$;
revoke all on function private.eva_clinic_lsx_profile_mirror_view(private.eva_clinic_lsx_profile_mirror_jobs) from public,anon,authenticated,service_role;

-- C-Level: último pedido do cliente, para o cartão da ficha. Outros recebem allowed=false.
create function public.eva_clinic_lsx_profile_mirror_status(p_empresa uuid,p_client_id uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare v_product uuid; j private.eva_clinic_lsx_profile_mirror_jobs;
begin
 begin
  v_product:=private.eva_patient_principal_assert(p_empresa);
 exception when insufficient_privilege then
  return jsonb_build_object('allowed',false,'externalEffects',false);
 end;
 select * into j from private.eva_clinic_lsx_profile_mirror_jobs where empresa_id=p_empresa and product_id=v_product
  and client_id=p_client_id and not dry_run
  order by status in ('PENDING','RUNNING') desc,created_at desc,updated_at desc,id limit 1;
 return jsonb_build_object('allowed',true,'enabled',private.eva_patient_plan_flag(p_empresa,'eva.clinic_lsx_phone_mirror'),
  'linked',exists(select 1 from public.eva_client_auth_links l where l.empresa_id=p_empresa and l.client_id=p_client_id and l.status='ACTIVE'),
  'job',case when j.id is null then null else private.eva_clinic_lsx_profile_mirror_view(j) end,'externalEffects',false);
end; $$;
revoke all on function public.eva_clinic_lsx_profile_mirror_status(uuid,uuid) from public,anon,service_role;
grant execute on function public.eva_clinic_lsx_profile_mirror_status(uuid,uuid) to authenticated;

-- Correção em lote a partir dos recibos da importação LSX (só existem depois de uma importação
-- APPLY). DRY_RUN não grava nada e lista quem tem telefone divergente (hash dos 8 últimos dígitos
-- da LSX × telefone verificado na EVA). LIVE_DRY_RUN enfileira pedidos que só leem a LSX e
-- registram os campos divergentes. APPLY enfileira os pedidos reais; o worker compara cada campo
-- ao vivo e só altera o que diverge. p_scope PHONE_DIVERGENT (padrão) ou ALL.
create function public.eva_clinic_lsx_profile_mirror_batch(p_empresa_id uuid,p_product_id uuid,p_mode text,
 p_scope text default 'PHONE_DIVERGENT',p_limit integer default 500)
returns jsonb language plpgsql security definer set search_path='' as $$
declare v_product uuid; v_batch uuid:=gen_random_uuid(); c record; v_code text; v_phone_div boolean; v_src jsonb;
 v_counts jsonb:='{"candidates":0,"eligible":0,"phoneDivergent":0,"queued":0,"alreadyQueued":0,"skipCodes":{}}'::jsonb;
 v_items jsonb:='[]'::jsonb; v_r jsonb;
begin
 if auth.role() is distinct from 'service_role' then
  v_product:=private.eva_patient_principal_assert(p_empresa_id);
  if v_product is distinct from p_product_id then raise exception 'lsx_profile_mirror_scope_denied' using errcode='42501'; end if;
 end if;
 if p_empresa_id is null or p_product_id is null or p_mode is null or p_mode not in ('DRY_RUN','LIVE_DRY_RUN','APPLY')
  or p_scope is null or p_scope not in ('PHONE_DIVERGENT','ALL') or p_limit is null or p_limit not between 1 and 2000 then
  raise exception 'lsx_profile_mirror_scope_invalid' using errcode='22023'; end if;
 if not exists(select 1 from public.eva_clinic_product_config where empresa_id=p_empresa_id and product_id=p_product_id
   and provider_key='MOBIMEDICAL' and enabled) then raise exception 'lsx_profile_mirror_scope_denied' using errcode='42501'; end if;
 if p_mode<>'DRY_RUN' and not private.eva_patient_plan_flag(p_empresa_id,'eva.clinic_lsx_phone_mirror') then
  raise exception 'lsx_profile_mirror_disabled' using errcode='42501'; end if;

 for c in select r.id receipt_id,r.client_id receipt_client,r.status,r.conflict_code,r.phone_tail_sha256,
    ip.user_id,l.client_id
   from private.eva_clinic_lsx_import_patients r
   join public.eva_identity_profiles ip on ip.status='active' and ip.cpf_digits is not null
    and encode(extensions.digest(ip.cpf_digits,'sha256'),'hex')=r.cpf_sha256
   left join public.eva_client_auth_links l on l.user_id=ip.user_id and l.empresa_id=r.empresa_id and l.status='ACTIVE'
   where r.empresa_id=p_empresa_id and r.product_id=p_product_id
   order by r.id limit p_limit loop
  v_counts:=jsonb_set(v_counts,'{candidates}',to_jsonb((v_counts->>'candidates')::integer+1));
  v_code:=null; v_phone_div:=false;
  if c.client_id is null then v_code:='auth_link_missing';
  elsif c.receipt_client is not null and c.receipt_client<>c.client_id then v_code:='lsx_patient_bound_other_client';
  elsif c.status='CONFLICT' and c.conflict_code not in ('phone_mismatch','client_already_bound','import_pending') then v_code:='import_conflict_'||c.conflict_code;
  end if;
  if v_code is null then
   v_src:=private.eva_clinic_lsx_profile_mirror_source(c.user_id);
   v_phone_div:=coalesce(v_src ? 'phone' and c.phone_tail_sha256 is distinct from private.eva_clinic_lsx_phone_tail_hash(v_src->>'phone'),false);
   if not coalesce(v_src ?| array['name','email','phone'],false) then v_code:='no_confirmed_fields';
   elsif p_scope='PHONE_DIVERGENT' and not v_phone_div then v_code:='phone_already_equal';
   else
    v_code:=private.eva_clinic_lsx_profile_mirror_target(p_empresa_id,p_product_id,c.client_id,v_src->>'cpf')->>'code';
   end if;
  end if;
  if v_phone_div then v_counts:=jsonb_set(v_counts,'{phoneDivergent}',to_jsonb((v_counts->>'phoneDivergent')::integer+1)); end if;
  if v_code is not null then
   v_counts:=jsonb_set(v_counts,array['skipCodes',v_code],to_jsonb(coalesce((v_counts#>>array['skipCodes',v_code])::integer,0)+1));
   continue;
  end if;
  v_counts:=jsonb_set(v_counts,'{eligible}',to_jsonb((v_counts->>'eligible')::integer+1));
  if jsonb_array_length(v_items)<200 then
   v_items:=v_items||jsonb_build_array(jsonb_build_object('receiptId',c.receipt_id,'clientId',c.client_id,'phoneDivergent',v_phone_div));
  end if;
  if p_mode<>'DRY_RUN' then
   v_r:=private.eva_clinic_lsx_profile_mirror_enqueue(p_empresa_id,p_product_id,c.client_id,c.user_id,'BATCH',auth.uid(),
    p_mode='LIVE_DRY_RUN',v_batch);
   if (v_r->>'queued')::boolean then v_counts:=jsonb_set(v_counts,'{queued}',to_jsonb((v_counts->>'queued')::integer+1));
   else v_counts:=jsonb_set(v_counts,'{alreadyQueued}',to_jsonb((v_counts->>'alreadyQueued')::integer+1)); end if;
  end if;
 end loop;

 insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,actor_user_id)
 values(p_empresa_id,p_product_id,'clinic.lsx_profile_mirror',v_batch,'clinic.lsx.patient.profile_mirror.batch','CLINIC_LSX_PROFILE_MIRROR',
  jsonb_build_object('batchId',v_batch,'mode',p_mode,'scope',p_scope,'counters',v_counts),auth.uid());
 return jsonb_build_object('batchId',v_batch,'mode',p_mode,'scope',p_scope,'counters',v_counts,'items',v_items,'externalEffects',false);
end; $$;
revoke all on function public.eva_clinic_lsx_profile_mirror_batch(uuid,uuid,text,text,integer) from public,anon;
grant execute on function public.eva_clinic_lsx_profile_mirror_batch(uuid,uuid,text,text,integer) to authenticated,service_role;

-- Resultado de um lote: contagem por estado, código e campo divergente/corrigido.
create function public.eva_clinic_lsx_profile_mirror_batch_report(p_batch_id uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare v_empresa uuid; v_product uuid;
begin
 select empresa_id,product_id into v_empresa,v_product from private.eva_clinic_lsx_profile_mirror_jobs where batch_id=p_batch_id limit 1;
 if v_empresa is null then raise exception 'lsx_profile_mirror_batch_not_found' using errcode='22023'; end if;
 if auth.role() is distinct from 'service_role' and private.eva_patient_principal_assert(v_empresa) is distinct from v_product then
  raise exception 'lsx_profile_mirror_scope_denied' using errcode='42501'; end if;
 return jsonb_build_object('batchId',p_batch_id,
  'status',(select jsonb_object_agg(s,n) from (select status s,count(*) n from private.eva_clinic_lsx_profile_mirror_jobs where batch_id=p_batch_id group by status) x),
  'codes',coalesce((select jsonb_object_agg(s,n) from (select last_code s,count(*) n from private.eva_clinic_lsx_profile_mirror_jobs
    where batch_id=p_batch_id and last_code is not null group by last_code) x),'{}'::jsonb),
  'fields',coalesce((select jsonb_object_agg(s,n) from (select f s,count(*) n from private.eva_clinic_lsx_profile_mirror_jobs,unnest(fields) f
    where batch_id=p_batch_id group by f) x),'{}'::jsonb),
  'externalEffects',false);
end; $$;
revoke all on function public.eva_clinic_lsx_profile_mirror_batch_report(uuid) from public,anon;
grant execute on function public.eva_clinic_lsx_profile_mirror_batch_report(uuid) to authenticated,service_role;

notify pgrst,'reload schema';
commit;
