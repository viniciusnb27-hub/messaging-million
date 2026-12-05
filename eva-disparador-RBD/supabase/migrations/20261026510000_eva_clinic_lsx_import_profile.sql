-- LSX -> EVA: dados completos do paciente importado (celular, e-mail, nascimento, sexo,
-- endereço, nacionalidade, plano) para a ficha do cliente.
--
-- Problema: a importação (20261024270300) criou o cliente só com nome e hashes. A LSX devolve
-- mais coisa em filter-patients, mas nada disso foi gravado. Na EVA o WhatsApp é o canal
-- principal: um cliente sem celular não tem como ser atendido.
--
-- O que muda (aditivo; nenhuma função existente é redefinida, a ficha 360 recebe uma chave nova):
--   1. public.eva_customer_profiles: nascimento, sexo, endereço, nacionalidade e o estado do
--      plano na LSX. RLS pelo lead (quem enxerga o cliente enxerga a ficha).
--   2. public.eva_clinic_lsx_import_profile_apply_page: grava, por paciente já importado, o
--      celular (crm_leads.contact_number + identidades phone/phone_br via eva_phone_br_canonical),
--      o e-mail (primary_email + identidade email), o CPF (documento privado) e a ficha.
--      A EVA é a dona do dado: só PREENCHE o que está vazio, nunca sobrescreve. Telefone/e-mail
--      já usado por outro cliente, CPF divergente, número inválido ou fixo viram item em
--      public.eva_data_quality_issues (sem dado pessoal na evidência) e não são gravados.
--   3. public.eva_clinic_lsx_import_profile_backfill_start: abre UMA rodada completa por chave
--      que força a releitura da LSX e o reprocessamento dos já importados. Idempotente: a mesma
--      chave não roda duas vezes; uma chave nova reprocessa de novo.
--   4. eva_customer_ficha360 passa a devolver 'profile'.
--
-- Não cria conta de portal nem PIN, não chama a LSX para escrever e não manda mensagem. O
-- gatilho antigo que dá "aceite" de campanha a todo lead com telefone/e-mail é desfeito aqui
-- para o lead importado: a importação é só dado (mesma regra da importação original).
-- Desligado por padrão: flag eva.clinic_lsx_profile_import (e a importação em APPLY).
-- dono: Diretoria (o dono liga por empresa depois do deploy; desligar = a flag em false).
begin;

insert into private.eva_feature_flag_defaults(flag_key,enabled)
values('eva.clinic_lsx_profile_import',false) on conflict(flag_key) do nothing;

alter table private.eva_clinic_lsx_import_runs
 add column profile_backfill_key text check(profile_backfill_key is null or profile_backfill_key ~ '^[a-z0-9][a-z0-9_.-]{0,39}$'),
 add column profile_counters jsonb not null default '{}'::jsonb check(jsonb_typeof(profile_counters)='object');
create unique index eva_clinic_lsx_import_runs_backfill_key on private.eva_clinic_lsx_import_runs(empresa_id,product_id,profile_backfill_key)
 where profile_backfill_key is not null and status<>'FAILED';

alter table private.eva_clinic_lsx_import_patients
 add column profile_sha256 text check(profile_sha256 is null or profile_sha256 ~ '^[0-9a-f]{64}$'),
 add column profile_applied_at timestamptz;

-- ── Ficha: dados cadastrais do cliente ───────────────────────────────────────────────────
create table public.eva_customer_profiles (
 lead_id uuid primary key references public.crm_leads(id) on delete cascade,
 empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
 birth_date date check(birth_date is null or birth_date>=date '1900-01-01'),
 gender text check(gender is null or gender in ('M','F','O')),
 nationality text check(nationality is null or char_length(nationality)<=60),
 address jsonb check(address is null or (jsonb_typeof(address)='object' and pg_column_size(address)<=2048)),
 is_holder boolean,
 provider_status text check(provider_status is null or provider_status in ('ACTIVE','INACTIVE')),
 provider_plan_id integer check(provider_plan_id is null or provider_plan_id>=0),
 provider_plan_expiry date,
 source text not null default 'LSX_IMPORT_V1' check(source ~ '^[A-Z0-9_]{1,40}$'),
 created_at timestamptz not null default now(),
 updated_at timestamptz not null default now()
);
create index eva_customer_profiles_empresa_idx on public.eva_customer_profiles(empresa_id);
alter table public.eva_customer_profiles enable row level security;
revoke all on public.eva_customer_profiles from public,anon,authenticated;
grant select on public.eva_customer_profiles to authenticated;
-- A ficha só aparece para quem já enxerga o lead (o RLS de crm_leads vale dentro da subconsulta).
create policy eva_customer_profiles_read on public.eva_customer_profiles for select to authenticated
 using(exists(select 1 from public.crm_leads l where l.id=eva_customer_profiles.lead_id and l.empresa_id=eva_customer_profiles.empresa_id));
-- Sessão de paciente bloqueada (PIN/lock) não lê a ficha: mesma trava restritiva das demais tabelas.
create policy eva_patient_auth_lock on public.eva_customer_profiles
  as restrictive for all to authenticated
  using ((select public.eva_patient_auth_session_gate()))
  with check ((select public.eva_patient_auth_session_gate()));

-- ── Item de qualidade (sem dado pessoal na evidência) ────────────────────────────────────
-- SECURITY DEFINER (justificativa): grava o item de qualidade (tabela com escrita só de serviço); sem EXECUTE para nenhum papel de aplicação.
create function private.eva_clinic_lsx_profile_issue(p_empresa uuid,p_product uuid,p_lead uuid,p_code text,p_evidence jsonb)
returns void language sql security definer set search_path='' as $$
 insert into public.eva_data_quality_issues(empresa_id,product_id,entity_type,entity_id,issue_code,severity,evidence)
 values(p_empresa,p_product,'crm_lead',p_lead,p_code,'WARNING',coalesce(p_evidence,'{}'::jsonb)||jsonb_build_object('source','LSX_IMPORT_V1'))
 on conflict(empresa_id,entity_type,entity_id,issue_code,status) do nothing;
$$;
revoke all on function private.eva_clinic_lsx_profile_issue(uuid,uuid,uuid,text,jsonb) from public,anon,authenticated,service_role;

-- ── Um paciente ──────────────────────────────────────────────────────────────────────────
-- SECURITY DEFINER (justificativa): escreve lead, identidades, documento privado e ficha, que o chamador (service_role) não grava direto; sem EXECUTE para nenhum papel de aplicação.
create function private.eva_clinic_lsx_profile_import_one(r private.eva_clinic_lsx_import_runs,p_patient jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
 pr jsonb:=case when jsonb_typeof(p_patient->'profile')='object' then p_patient->'profile' else '{}'::jsonb end;
 v_pid text:=btrim(coalesce(p_patient->>'providerPatientId',''));
 v_cpf text:=regexp_replace(coalesce(p_patient->>'cpf',''),'[^0-9]','','g');
 v_phone_raw text:=btrim(coalesce(p_patient->>'phone',''));
 v_email_raw text:=lower(btrim(coalesce(pr->>'email','')));
 v_phone text; v_email text; v_birth date; v_gender text; v_nat text; v_addr jsonb;
 v_new_phone text; v_new_email text; v_ph text:='none'; v_em text:='none'; v_cp text:='none'; v_pf text:='none';
 v_status text; v_plan integer; v_expiry date; v_holder boolean;
 rec private.eva_clinic_lsx_import_patients; lead public.crm_leads;
 v_hash text; v_other uuid; v_att jsonb; v_issues integer:=0; v_had_wa boolean; v_had_em boolean; k text;
begin
 select * into rec from private.eva_clinic_lsx_import_patients
  where empresa_id=r.empresa_id and product_id=r.product_id and provider_patient_id=v_pid and status='IMPORTED' and client_id is not null for update;
 if rec.id is null then return jsonb_build_object('outcome','SKIPPED','code','not_imported'); end if;

 -- Normalização (a Edge já limpou; o banco não confia).
 v_phone:=private.eva_phone_br_canonical(v_phone_raw);
 v_email:=case when v_email_raw ~ '^[^\s@]+@[^\s@]+\.[^\s@]+$' and length(v_email_raw)<=254 and v_email_raw !~ '\.(invalid|local|test|example)$' then v_email_raw end;
 v_birth:=null;
 if coalesce(pr->>'birthDate','') ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then
  begin v_birth:=(pr->>'birthDate')::date; exception when others then v_birth:=null; end;
  if v_birth<date '1900-01-01' or v_birth>current_date then v_birth:=null; end if;
 end if;
 v_gender:=case when pr->>'gender' in ('M','F','O') then pr->>'gender' end;
 v_nat:=nullif(left(btrim(coalesce(pr->>'nationality','')),60),'');
 v_addr:=null;
 if jsonb_typeof(pr->'address')='object' then
  select jsonb_object_agg(e.key,left(btrim(e.value),160)) into v_addr
   from jsonb_each_text(pr->'address') e
   where e.key in ('street','number','complement','neighborhood','city','state','zipCode') and btrim(e.value)<>'';
 end if;
 v_status:=case when p_patient->>'providerStatus' in ('ACTIVE','INACTIVE') then p_patient->>'providerStatus' end;
 v_plan:=case when coalesce(p_patient->>'planId','') ~ '^[0-9]{1,9}$' then (p_patient->>'planId')::integer end;
 v_expiry:=case when coalesce(p_patient->>'planExpiry','') ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then (p_patient->>'planExpiry')::date end;
 v_holder:=coalesce(p_patient->>'isHolder','true')<>'false';

 v_hash:=encode(extensions.digest(jsonb_build_object('phone',v_phone,'email',v_email,'birth',v_birth,'gender',v_gender,
  'nat',v_nat,'addr',v_addr,'status',v_status,'plan',v_plan,'expiry',v_expiry,'holder',v_holder,'cpf',v_cpf)::text,'sha256'),'hex');
 -- Só a chave de reprocessamento força uma releitura de quem já foi aplicado igual.
 if rec.profile_sha256=v_hash and r.profile_backfill_key is null then return jsonb_build_object('outcome','UNCHANGED'); end if;

 select * into lead from public.crm_leads where id=rec.client_id and empresa_id=r.empresa_id for update;
 if lead.id is null then return jsonb_build_object('outcome','SKIPPED','code','lead_missing'); end if;

 -- Celular: a EVA manda; a LSX só preenche o vazio. Só celular entra (WhatsApp).
 if v_phone_raw='' then v_ph:='absent';
 elsif v_phone is null then v_ph:='invalid';
  perform private.eva_clinic_lsx_profile_issue(r.empresa_id,r.product_id,lead.id,'lsx_phone_invalid',jsonb_build_object('receiptId',rec.id));
  v_issues:=v_issues+1;
 elsif length(v_phone)<>13 then v_ph:='not_mobile';
  perform private.eva_clinic_lsx_profile_issue(r.empresa_id,r.product_id,lead.id,'lsx_phone_not_mobile',jsonb_build_object('receiptId',rec.id));
  v_issues:=v_issues+1;
 elsif regexp_replace(coalesce(lead.contact_number,''),'[^0-9]','','g')<>'' then
  v_ph:=case when private.eva_phone_br_canonical(lead.contact_number)=v_phone then 'same' else 'kept_eva' end;
 else
  select i.lead_id into v_other from public.crm_lead_identities i
   where i.empresa_id=r.empresa_id and i.lead_id<>lead.id
    and ((i.kind='phone_br' and i.canonical_value=v_phone) or (i.kind='phone' and i.canonical_value in (v_phone,substr(v_phone,3)))) limit 1;
  if v_other is not null then v_ph:='conflict';
   perform private.eva_clinic_lsx_profile_issue(r.empresa_id,r.product_id,lead.id,'lsx_phone_used_by_other_client',
    jsonb_build_object('receiptId',rec.id,'otherLeadId',v_other));
   v_issues:=v_issues+1;
  else v_new_phone:=v_phone; v_ph:='filled'; end if;
 end if;

 -- E-mail: mesma regra.
 v_other:=null;
 if v_email_raw='' then v_em:='absent';
 elsif v_email is null then v_em:='invalid';
  perform private.eva_clinic_lsx_profile_issue(r.empresa_id,r.product_id,lead.id,'lsx_email_invalid',jsonb_build_object('receiptId',rec.id));
  v_issues:=v_issues+1;
 elsif btrim(coalesce(lead.primary_email,''))<>'' then
  v_em:=case when lower(btrim(lead.primary_email))=v_email then 'same' else 'kept_eva' end;
 else
  select i.lead_id into v_other from public.crm_lead_identities i
   where i.empresa_id=r.empresa_id and i.lead_id<>lead.id and i.kind='email' and i.canonical_value=v_email limit 1;
  if v_other is not null then v_em:='conflict';
   perform private.eva_clinic_lsx_profile_issue(r.empresa_id,r.product_id,lead.id,'lsx_email_used_by_other_client',
    jsonb_build_object('receiptId',rec.id,'otherLeadId',v_other));
   v_issues:=v_issues+1;
  else v_new_email:=v_email; v_em:='filled'; end if;
 end if;

 if v_new_phone is not null or v_new_email is not null then
  v_had_wa:=exists(select 1 from public.crm_contact_preferences where lead_id=lead.id and channel='whatsapp');
  v_had_em:=exists(select 1 from public.crm_contact_preferences where lead_id=lead.id and channel='email');
  update public.crm_leads set contact_number=coalesce(v_new_phone,contact_number),primary_email=coalesce(v_new_email,primary_email),updated_at=now()
   where id=lead.id;
  -- Explícito além dos gatilhos (idempotente): identidade legada, canônica e e-mail.
  if v_new_phone is not null then
   insert into public.crm_lead_identities(empresa_id,lead_id,kind,canonical_value,display_value)
    values(r.empresa_id,lead.id,'phone',v_new_phone,v_new_phone) on conflict(empresa_id,kind,canonical_value) do nothing;
   perform private.eva_customer_identity_attach(r.empresa_id,lead.id,'phone_br',v_new_phone,'lsx_import');
  end if;
  if v_new_email is not null then
   insert into public.crm_lead_identities(empresa_id,lead_id,kind,canonical_value,display_value)
    values(r.empresa_id,lead.id,'email',v_new_email,v_new_email) on conflict(empresa_id,kind,canonical_value) do nothing;
  end if;
  -- O gatilho de ingresso dá "aceite" de campanha a todo lead com telefone/e-mail. Importar dado
  -- não é aceite: desfaz só o que ele acabou de criar (preferência que não existia antes).
  if v_new_phone is not null and not v_had_wa then
   delete from public.crm_contact_preferences where lead_id=lead.id and channel='whatsapp' and source='operator_attestation_eva_ingress_20260907';
  end if;
  if v_new_email is not null and not v_had_em then
   delete from public.crm_contact_preferences where lead_id=lead.id and channel='email' and source='operator_attestation_eva_ingress_20260907';
  end if;
 end if;

 -- CPF: documento privado do cliente; divergente ou de outro cliente vira item.
 if private.eva_clinic_valid_cpf(v_cpf) then
  if exists(select 1 from private.eva_customer_documents d where d.empresa_id=r.empresa_id and d.lead_id=lead.id and d.kind='cpf' and d.document<>v_cpf) then
   v_cp:='divergent';
   perform private.eva_clinic_lsx_profile_issue(r.empresa_id,r.product_id,lead.id,'lsx_cpf_divergent',jsonb_build_object('receiptId',rec.id));
   v_issues:=v_issues+1;
  else
   v_att:=private.eva_customer_identity_attach(r.empresa_id,lead.id,'cpf',v_cpf,'lsx_import');
   v_cp:=coalesce(v_att->>'status','none');
   if v_cp='duplicate' then
    perform private.eva_clinic_lsx_profile_issue(r.empresa_id,r.product_id,lead.id,'lsx_cpf_used_by_other_client',
     jsonb_build_object('receiptId',rec.id,'otherLeadId',v_att->>'canonicalLeadId'));
    v_issues:=v_issues+1;
   end if;
  end if;
 end if;

 -- Ficha: preenche o vazio; o estado do plano na LSX é da LSX e acompanha.
 insert into public.eva_customer_profiles as p(lead_id,empresa_id,birth_date,gender,nationality,address,is_holder,provider_status,provider_plan_id,provider_plan_expiry)
 values(lead.id,r.empresa_id,v_birth,v_gender,v_nat,v_addr,v_holder,v_status,v_plan,v_expiry)
 on conflict(lead_id) do update set
  birth_date=coalesce(p.birth_date,excluded.birth_date),
  gender=coalesce(p.gender,excluded.gender),
  nationality=coalesce(p.nationality,excluded.nationality),
  address=case when p.address is null or p.address='{}'::jsonb then excluded.address else p.address end,
  is_holder=excluded.is_holder,provider_status=excluded.provider_status,
  provider_plan_id=excluded.provider_plan_id,provider_plan_expiry=excluded.provider_plan_expiry,updated_at=now();
 v_pf:='upserted';

 update private.eva_clinic_lsx_import_patients set profile_sha256=v_hash,profile_applied_at=now(),updated_at=now() where id=rec.id;
 insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,causation_id)
 values(r.empresa_id,r.product_id,'clinic.lsx_import',rec.id,'clinic.lsx.patient.profile.imported','SYSTEM_RECONCILIATION',
  jsonb_build_object('receiptId',rec.id,'runId',r.id,'phone',v_ph,'email',v_em,'cpf',v_cp,'issues',v_issues,'externalEffects',false),rec.import_command_id);
 return jsonb_build_object('outcome','APPLIED','phone',v_ph,'email',v_em,'cpf',v_cp,'profile',v_pf,'issues',v_issues);
end; $$;
revoke all on function private.eva_clinic_lsx_profile_import_one(private.eva_clinic_lsx_import_runs,jsonb) from public,anon,authenticated,service_role;

-- ── Uma página (chamada pela Edge depois de apply_page) ──────────────────────────────────
-- SECURITY DEFINER (justificativa): aplica uma página de dados da LSX nas tabelas privadas da importação; EXECUTE só para service_role (worker).
create function public.eva_clinic_lsx_import_profile_apply_page(p_run_id uuid,p_patients jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare r private.eva_clinic_lsx_import_runs; item jsonb; result jsonb; c jsonb; k text;
begin
 if auth.role() is distinct from 'service_role' then raise exception 'Service role required' using errcode='42501'; end if;
 if p_run_id is null or jsonb_typeof(p_patients) is distinct from 'array' or jsonb_array_length(p_patients)>50 then
  raise exception 'lsx_import_profile_page_invalid' using errcode='22023'; end if;
 select * into r from private.eva_clinic_lsx_import_runs where id=p_run_id for update;
 -- A última página fecha a rodada em apply_page; a ficha dela ainda é aplicada.
 if r.id is null or r.status not in ('RUNNING','COMPLETED') then raise exception 'lsx_import_run_closed' using errcode='55000'; end if;
 if r.mode<>'APPLY' or not private.eva_patient_plan_flag(r.empresa_id,'eva.clinic_lsx_import')
  or not private.eva_patient_plan_flag(r.empresa_id,'eva.clinic_lsx_profile_import') then
  return jsonb_build_object('skipped',true,'code','lsx_profile_import_disabled','externalEffects',false);
 end if;
 c:=r.profile_counters;
 for item in select value from jsonb_array_elements(p_patients) loop
  begin
   result:=private.eva_clinic_lsx_profile_import_one(r,item);
  exception when others then
   result:=jsonb_build_object('outcome','ERROR','code','sqlstate_'||lower(sqlstate));
  end;
  c:=jsonb_set(c,array[result->>'outcome'],to_jsonb(coalesce((c->>(result->>'outcome'))::integer,0)+1));
  if result->>'outcome'='APPLIED' then
   foreach k in array array['phone','email','cpf'] loop
    c:=jsonb_set(c,array[k||'_'||(result->>k)],to_jsonb(coalesce((c->>(k||'_'||(result->>k)))::integer,0)+1));
   end loop;
   c:=jsonb_set(c,array['issues'],to_jsonb(coalesce((c->>'issues')::integer,0)+(result->>'issues')::integer));
  elsif result->>'outcome' in ('SKIPPED','ERROR') then
   c:=jsonb_set(c,array['skip_'||(result->>'code')],to_jsonb(coalesce((c->>('skip_'||(result->>'code')))::integer,0)+1));
  end if;
 end loop;
 update private.eva_clinic_lsx_import_runs set profile_counters=c,updated_at=now() where id=r.id;
 return jsonb_build_object('runId',r.id,'counters',c,'externalEffects',false);
end; $$;
revoke all on function public.eva_clinic_lsx_import_profile_apply_page(uuid,jsonb) from public,anon,authenticated;
grant execute on function public.eva_clinic_lsx_import_profile_apply_page(uuid,jsonb) to service_role;

-- ── Reprocessamento: uma rodada completa por chave ───────────────────────────────────────
-- SECURITY DEFINER (justificativa): abre a rodada de reprocessamento nas tabelas privadas da importação; EXECUTE só para service_role (worker).
create function public.eva_clinic_lsx_import_profile_backfill_start(p_empresa_id uuid,p_product_id uuid,p_key text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare started jsonb; r private.eva_clinic_lsx_import_runs;
begin
 if auth.role() is distinct from 'service_role' then raise exception 'Service role required' using errcode='42501'; end if;
 if p_empresa_id is null or p_product_id is null or coalesce(p_key,'') !~ '^[a-z0-9][a-z0-9_.-]{0,39}$' then
  raise exception 'lsx_import_scope_invalid' using errcode='22023'; end if;
 if not private.eva_patient_plan_flag(p_empresa_id,'eva.clinic_lsx_profile_import') then
  return jsonb_build_object('idle',true,'code','lsx_profile_import_disabled','externalEffects',false); end if;
 if exists(select 1 from private.eva_clinic_lsx_import_runs where empresa_id=p_empresa_id and product_id=p_product_id
   and profile_backfill_key=p_key and status='COMPLETED') then
  return jsonb_build_object('idle',true,'code','lsx_profile_backfill_done','externalEffects',false); end if;
 -- Reaproveita as guardas da rodada normal (escopo, flag APPLY, rota do CRM) e a retomada.
 started:=public.eva_clinic_lsx_import_run_start(p_empresa_id,p_product_id,'APPLY',0);
 select * into r from private.eva_clinic_lsx_import_runs where id=(started->>'runId')::uuid for update;
 if r.profile_backfill_key is distinct from p_key then
  -- Uma rodada comum já andou: ela termina primeiro, para o reprocessamento ler tudo desde a página 1.
  if r.pages_read>0 or r.profile_backfill_key is not null then
   return jsonb_build_object('idle',true,'code','lsx_profile_backfill_waiting','externalEffects',false); end if;
  update private.eva_clinic_lsx_import_runs set profile_backfill_key=p_key,updated_at=now() where id=r.id;
 end if;
 return started;
end; $$;
revoke all on function public.eva_clinic_lsx_import_profile_backfill_start(uuid,uuid,text) from public,anon,authenticated;
grant execute on function public.eva_clinic_lsx_import_profile_backfill_start(uuid,uuid,text) to service_role;

-- ── Ficha 360 devolve 'profile' (patch por fragmento; falha se a definição mudou) ────────
do $patch$
declare def text:=pg_get_functiondef('public.eva_customer_ficha360(uuid,uuid,integer)'::regprocedure);
 frag text:='''identities'', v_identities,';
 newdef text;
begin
 if position(frag in def)=0 or position('''profile''' in def)>0 then raise exception 'ficha360_unexpected_definition'; end if;
 newdef:=replace(def,frag,frag||E'\n    ''profile'', (select jsonb_strip_nulls(jsonb_build_object(
      ''birthDate'', p.birth_date, ''gender'', p.gender, ''nationality'', p.nationality, ''address'', p.address,
      ''isHolder'', p.is_holder, ''providerStatus'', p.provider_status, ''providerPlanId'', p.provider_plan_id,
      ''providerPlanExpiry'', p.provider_plan_expiry, ''source'', p.source))
      from public.eva_customer_profiles p where p.lead_id = p_lead_id and p.empresa_id = p_empresa_id),');
 execute newdef;
end $patch$;

commit;
