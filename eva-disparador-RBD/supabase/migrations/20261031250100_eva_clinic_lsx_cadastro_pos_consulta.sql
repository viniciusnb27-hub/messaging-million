-- eva_clinic_lsx_cadastro_pos_consulta_20261031 (frente F51-L, Trem 51): depois da consulta de
-- degustação, a EVA puxa da LSX o cadastro confirmado do paciente.
--
-- Decisão do dono (29/10): SEMPRE que o cliente termina a consulta de teste (degustação, a primeira
-- consulta grátis), a EVA lê na LSX o cadastro que o paciente confirmou lá (endereço, telefone,
-- e-mail, data de nascimento e nome), para a venda seguir com os dados certos.
--
-- Gatilho: o agendador da degustação (public.eva_clinic_degustacao_tick, 20261026210000) grava a
-- consulta feita em private.eva_clinic_degustacoes.consultations_used e emite consultation.used.
-- Um gatilho AFTER UPDATE OF consultations_used enfileira um pedido por consulta feita
-- (degustacao_id, consultation_seq): repetir a mesma consulta não abre outro pedido.
--
-- O worker eva-clinic-lsx-cadastro-pull-worker (agendador, mesmo adaptador LSX da EVA:
-- _shared/mobmedical.ts filterPatients por CPF; normalização de _shared/clinic-lsx-patient-import.ts)
-- só LÊ a LSX. Nunca escreve nela. O que muda na EVA (private.eva_clinic_lsx_cadastro_apply):
--   * e-mail, data de nascimento e endereço: o valor confirmado na LSX SUBSTITUI o da EVA
--     (crm_leads.primary_email, public.eva_customer_profiles). E-mail que já é de outro cliente
--     não é gravado e vira item de qualidade;
--   * nome: só substitui se o da EVA estiver vazio ou for um pushName do WhatsApp (igual ao nome
--     da conversa, ou nome de empresa como "Freemobi - Intermediação"); nome real diferente vira
--     divergência registrada (auditoria + item de qualidade), sem trocar;
--   * TELEFONE: o da EVA é o login e o WhatsApp do paciente e NÃO muda. O número da LSX fica em
--     eva_customer_profiles.lsx_confirmed_phone ("telefone confirmado na LSX"); a ficha e o card
--     mostram o selo "diferente do WhatsApp" quando diverge. A troca do telefone de login segue
--     pelo fluxo de OTP duplo que já existe (F3);
--   * o card do lead lê conversations.lead_data.cadastro_lsx (ao lado do perfil_vivo da conversa).
-- Cada mudança grava private.eva_clinic_lsx_cadastro_audit (campo, antes, depois, origem
-- 'lsx_pos_consulta', data). O ledger e os logs só levam códigos e nomes de campo, nunca o dado.
-- LGPD: só os campos acima. Nada de prontuário, consulta, médico ou dado clínico.
--
-- SECURITY DEFINER (justificativa): a fila e a auditoria ficam no schema private (RLS ligada,
-- policy restritiva, nenhum GRANT) e a gravação toca lead, identidade, ficha e conversa, que o
-- service_role não grava direto. claim e finish exigem service_role no corpo e só ele tem EXECUTE;
-- o gatilho é DEFINER para enfileirar na tabela privada e nunca derrubar o agendador. A leitura do
-- telefone confirmado para a tela (eva_clinic_lsx_cadastro_phone) é SECURITY INVOKER: vale a RLS
-- de eva_customer_profiles (quem enxerga o lead).
-- Área sensível (tenant/franquia, portal do paciente): revisão humana.
-- dono: Diretoria da MobiMedical liga eva.lsx_cadastro_pos_consulta por empresa depois do deploy;
-- desligar = flag em false (o gatilho para de enfileirar e o claim devolve vazio).
begin;

insert into private.eva_feature_flag_defaults(flag_key,enabled)
values('eva.lsx_cadastro_pos_consulta',false)
on conflict(flag_key) do nothing;

insert into public.eva_reason_codes(code,domain,title,risk_class)
values('CLINIC_LSX_CADASTRO_PULL','CLINIC','Cadastro do paciente lido da LSX depois da consulta de degustação','HIGH')
on conflict(code) do nothing;

-- ── Telefone confirmado na LSX (campo separado; o login não muda) ─────────────────────────
alter table public.eva_customer_profiles
 add column if not exists lsx_confirmed_phone text check(lsx_confirmed_phone is null or lsx_confirmed_phone ~ '^[0-9]{10,13}$'),
 add column if not exists lsx_confirmed_at timestamptz;

-- ── Fila ─────────────────────────────────────────────────────────────────────────────────
create table private.eva_clinic_lsx_cadastro_jobs (
 id uuid primary key default gen_random_uuid(),
 empresa_id uuid not null references public.crm_empresas(id),
 product_id uuid not null references public.eva_products(id),
 client_id uuid not null references public.crm_leads(id),
 degustacao_id uuid not null references private.eva_clinic_degustacoes(id),
 consultation_seq integer not null check(consultation_seq between 1 and 100),
 status text not null default 'PENDING' check(status in ('PENDING','RUNNING','SUCCEEDED','SKIPPED','FAILED')),
 attempts integer not null default 0 check(attempts between 0 and 100),
 next_attempt_at timestamptz not null default now(),
 lease_id uuid,
 lease_until timestamptz,
 last_code text check(last_code is null or last_code ~ '^[a-z0-9_]{1,80}$'),
 fields text[] not null default '{}' check(fields <@ array['name','email','birth_date','address','lsx_confirmed_phone']::text[]),
 provider_patient_id text check(provider_patient_id ~ '^[1-9][0-9]{0,14}$'),
 created_at timestamptz not null default now(),
 updated_at timestamptz not null default now(),
 finished_at timestamptz,
 unique(degustacao_id,consultation_seq),
 check((status='RUNNING')=(lease_id is not null and lease_until is not null)),
 check((status in ('SUCCEEDED','SKIPPED','FAILED'))=(finished_at is not null))
);
create index eva_clinic_lsx_cadastro_jobs_queue on private.eva_clinic_lsx_cadastro_jobs(empresa_id,product_id,next_attempt_at)
 where status='PENDING';
create index eva_clinic_lsx_cadastro_jobs_client on private.eva_clinic_lsx_cadastro_jobs(client_id,created_at desc);
alter table private.eva_clinic_lsx_cadastro_jobs enable row level security;
create policy eva_clinic_lsx_cadastro_jobs_deny on private.eva_clinic_lsx_cadastro_jobs
 as restrictive for all to public using (false) with check (false);
revoke all on private.eva_clinic_lsx_cadastro_jobs from public,anon,authenticated,service_role;

-- ── Auditoria de cada campo (guarda o dado; fica fora de log e ledger) ─────────────────────
create table private.eva_clinic_lsx_cadastro_audit (
 id uuid primary key default gen_random_uuid(),
 empresa_id uuid not null references public.crm_empresas(id),
 lead_id uuid not null references public.crm_leads(id) on delete cascade,
 job_id uuid not null references private.eva_clinic_lsx_cadastro_jobs(id),
 field text not null check(field in ('name','email','birth_date','address','lsx_confirmed_phone')),
 action text not null check(action in ('UPDATED','DIVERGENCE','CONFLICT')),
 before_value text check(before_value is null or char_length(before_value)<=2048),
 after_value text check(after_value is null or char_length(after_value)<=2048),
 source text not null default 'lsx_pos_consulta' check(source='lsx_pos_consulta'),
 created_at timestamptz not null default now()
);
create index eva_clinic_lsx_cadastro_audit_lead on private.eva_clinic_lsx_cadastro_audit(lead_id,created_at desc);
create index eva_clinic_lsx_cadastro_audit_job on private.eva_clinic_lsx_cadastro_audit(job_id);
alter table private.eva_clinic_lsx_cadastro_audit enable row level security;
create policy eva_clinic_lsx_cadastro_audit_deny on private.eva_clinic_lsx_cadastro_audit
 as restrictive for all to public using (false) with check (false);
revoke all on private.eva_clinic_lsx_cadastro_audit from public,anon,authenticated,service_role;

-- ── Gatilho: consulta da degustação feita → um pedido por consulta ─────────────────────────
create function private.eva_clinic_lsx_cadastro_on_consultation()
returns trigger language plpgsql security definer set search_path='' as $$
declare v_id uuid;
begin
 begin
  if private.eva_patient_plan_flag(new.empresa_id,'eva.lsx_cadastro_pos_consulta') then
   insert into private.eva_clinic_lsx_cadastro_jobs(empresa_id,product_id,client_id,degustacao_id,consultation_seq)
   values(new.empresa_id,new.product_id,new.client_id,new.id,new.consultations_used)
   on conflict(degustacao_id,consultation_seq) do nothing
   returning id into v_id;
   if v_id is not null then
    insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload)
    values(new.empresa_id,new.product_id,'clinic.lsx_cadastro_pull',v_id,'clinic.lsx.patient.cadastro_pull.queued','CLINIC_LSX_CADASTRO_PULL',
     jsonb_build_object('jobId',v_id,'clientId',new.client_id,'degustacaoId',new.id,'consultationSeq',new.consultations_used,
      'externalEffects',false));
   end if;
  end if;
 exception when others then
  -- Nunca derruba o agendador da degustação.
  raise warning 'clinic_lsx_cadastro_enqueue_failed: %',sqlstate;
 end;
 return null;
end; $$;
revoke all on function private.eva_clinic_lsx_cadastro_on_consultation() from public,anon,authenticated,service_role;

create trigger eva_clinic_lsx_cadastro_after_consultation
 after update of consultations_used on private.eva_clinic_degustacoes
 for each row when (new.consultations_used>old.consultations_used)
 execute function private.eva_clinic_lsx_cadastro_on_consultation();

-- ── Nome da EVA que pode ser trocado: vazio ou pushName ───────────────────────────────────
create function private.eva_clinic_lsx_cadastro_name_placeholder(p_name text,p_push_name text)
returns boolean language sql immutable security invoker set search_path='' as $$
 select v.n is null or char_length(v.n)<3
  or v.n !~ '[[:alpha:]]'
  or v.n ~ '\s[-|/–]\s|[|@_#]|https?:|www\.'
  or lower(v.n) ~ '(^|[^[:alpha:]])(ltda|eireli|intermedia[[:alpha:]]*|loja|store|oficial|comercio|comércio|servicos|serviços|vendas|delivery|empresa|corretora|seguros|atendimento|suporte)([^[:alpha:]]|$)'
  or (v.p is not null and lower(v.n)=lower(v.p))
 from (select nullif(btrim(regexp_replace(coalesce(p_name,''),'\s+',' ','g')),'') n,
   nullif(btrim(regexp_replace(coalesce(p_push_name,''),'\s+',' ','g')),'') p) v;
$$;
revoke all on function private.eva_clinic_lsx_cadastro_name_placeholder(text,text) from public,anon,authenticated,service_role;

-- National number (sem 55) para comparar com o WhatsApp da EVA.
create function private.eva_clinic_lsx_cadastro_national_phone(p_phone text)
returns text language sql immutable security invoker set search_path='' as $$
 select case when length(d)>=12 and left(d,2)='55' then substr(d,3) else nullif(d,'') end
 from (select regexp_replace(coalesce(p_phone,''),'[^0-9]','','g') d) x;
$$;
revoke all on function private.eva_clinic_lsx_cadastro_national_phone(text) from public,anon,authenticated,service_role;

-- ── Aplicação de um cadastro lido da LSX ────────────────────────────────────────────────
create function private.eva_clinic_lsx_cadastro_apply(j private.eva_clinic_lsx_cadastro_jobs,p_data jsonb)
returns jsonb language plpgsql security invoker set search_path='' as $$
declare
 d jsonb:=case when jsonb_typeof(p_data)='object' then p_data else '{}'::jsonb end;
 lead public.crm_leads; prof public.eva_customer_profiles; v_push text; v_conv uuid;
 v_name text:=nullif(left(btrim(regexp_replace(coalesce(d->>'name',''),'\s+',' ','g')),160),'');
 v_email_raw text:=lower(btrim(coalesce(d->>'email','')));
 v_email text; v_birth date; v_addr jsonb; v_phone text; v_today date:=(now() at time zone 'America/Sao_Paulo')::date;
 v_fields text[]:='{}'; v_div text[]:='{}'; v_issues integer:=0; v_other uuid; v_had_em boolean;
 v_final_email text; v_final_name text; v_differs boolean;
begin
 select * into lead from public.crm_leads where id=j.client_id and empresa_id=j.empresa_id for update;
 if lead.id is null then return jsonb_build_object('code','lead_missing','fields','[]'::jsonb); end if;
 select * into prof from public.eva_customer_profiles where lead_id=lead.id for update;
 select c.id,c.contact_name into v_conv,v_push from public.conversations c where c.id=lead.conversation_id;

 -- Normalização (a Edge já limpou; o banco não confia).
 v_email:=case when v_email_raw ~ '^[^\s@]+@[^\s@]+\.[^\s@]+$' and length(v_email_raw)<=254
  and v_email_raw !~ '\.(invalid|local|test|example)$' then v_email_raw end;
 if coalesce(d->>'birthDate','') ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then
  begin v_birth:=(d->>'birthDate')::date; exception when others then v_birth:=null; end;
  if v_birth<date '1900-01-01' or v_birth>v_today then v_birth:=null; end if;
 end if;
 if jsonb_typeof(d->'address')='object' then
  select jsonb_object_agg(e.key,left(btrim(e.value),160)) into v_addr
   from jsonb_each_text(d->'address') e
   where e.key in ('street','number','complement','neighborhood','city','state','zipCode') and btrim(e.value)<>'';
 end if;
 v_phone:=private.eva_phone_br_canonical(d->>'phone');

 -- E-mail: o confirmado na LSX substitui o da EVA, se não for de outro cliente.
 v_final_email:=lead.primary_email;
 if v_email is not null and v_email is distinct from lower(btrim(coalesce(lead.primary_email,''))) then
  select i.lead_id into v_other from public.crm_lead_identities i
   where i.empresa_id=lead.empresa_id and i.lead_id<>lead.id and i.kind='email' and i.canonical_value=v_email limit 1;
  if v_other is not null then
   insert into private.eva_clinic_lsx_cadastro_audit(empresa_id,lead_id,job_id,field,action,before_value,after_value)
   values(lead.empresa_id,lead.id,j.id,'email','CONFLICT',lead.primary_email,v_email);
   insert into public.eva_data_quality_issues(empresa_id,product_id,entity_type,entity_id,issue_code,severity,evidence)
   values(lead.empresa_id,j.product_id,'crm_lead',lead.id,'lsx_email_used_by_other_client','WARNING',
    jsonb_build_object('jobId',j.id,'otherLeadId',v_other,'source','lsx_pos_consulta'))
   on conflict(empresa_id,entity_type,entity_id,issue_code,status) do nothing;
   v_issues:=v_issues+1;
  else
   v_had_em:=exists(select 1 from public.crm_contact_preferences where lead_id=lead.id and channel='email');
   update public.crm_leads set primary_email=v_email,updated_at=now() where id=lead.id;
   insert into public.crm_lead_identities(empresa_id,lead_id,kind,canonical_value,display_value)
    values(lead.empresa_id,lead.id,'email',v_email,v_email) on conflict(empresa_id,kind,canonical_value) do nothing;
   -- Ler o cadastro não é aceite de campanha: desfaz só a preferência que o gatilho de ingresso criou agora.
   if not v_had_em then
    delete from public.crm_contact_preferences where lead_id=lead.id and channel='email'
     and source='operator_attestation_eva_ingress_20260907';
   end if;
   insert into private.eva_clinic_lsx_cadastro_audit(empresa_id,lead_id,job_id,field,action,before_value,after_value)
   values(lead.empresa_id,lead.id,j.id,'email','UPDATED',lead.primary_email,v_email);
   v_fields:=v_fields||'email'::text; v_final_email:=v_email;
  end if;
 end if;

 -- Nome: só troca vazio ou pushName; nome real diferente é divergência.
 v_final_name:=lead.contact_name;
 if v_name is not null and char_length(v_name)>=3
  and lower(v_name) is distinct from lower(btrim(regexp_replace(coalesce(lead.contact_name,''),'\s+',' ','g'))) then
  if private.eva_clinic_lsx_cadastro_name_placeholder(lead.contact_name,v_push) then
   update public.crm_leads set contact_name=v_name,updated_at=now() where id=lead.id;
   insert into private.eva_clinic_lsx_cadastro_audit(empresa_id,lead_id,job_id,field,action,before_value,after_value)
   values(lead.empresa_id,lead.id,j.id,'name','UPDATED',lead.contact_name,v_name);
   v_fields:=v_fields||'name'::text; v_final_name:=v_name;
  else
   insert into private.eva_clinic_lsx_cadastro_audit(empresa_id,lead_id,job_id,field,action,before_value,after_value)
   values(lead.empresa_id,lead.id,j.id,'name','DIVERGENCE',lead.contact_name,v_name);
   insert into public.eva_data_quality_issues(empresa_id,product_id,entity_type,entity_id,issue_code,severity,evidence)
   values(lead.empresa_id,j.product_id,'crm_lead',lead.id,'lsx_name_divergent','WARNING',
    jsonb_build_object('jobId',j.id,'source','lsx_pos_consulta'))
   on conflict(empresa_id,entity_type,entity_id,issue_code,status) do nothing;
   v_div:=v_div||'name'::text; v_issues:=v_issues+1;
  end if;
 end if;

 -- Nascimento e endereço: o da LSX substitui.
 if v_birth is not null and v_birth is distinct from prof.birth_date then
  insert into private.eva_clinic_lsx_cadastro_audit(empresa_id,lead_id,job_id,field,action,before_value,after_value)
  values(lead.empresa_id,lead.id,j.id,'birth_date','UPDATED',prof.birth_date::text,v_birth::text);
  v_fields:=v_fields||'birth_date'::text;
 end if;
 if v_addr is not null and v_addr is distinct from prof.address then
  insert into private.eva_clinic_lsx_cadastro_audit(empresa_id,lead_id,job_id,field,action,before_value,after_value)
  values(lead.empresa_id,lead.id,j.id,'address','UPDATED',prof.address::text,v_addr::text);
  v_fields:=v_fields||'address'::text;
 end if;

 -- Telefone: só o campo separado. Login, WhatsApp e identidades não mudam.
 if v_phone is not null and v_phone is distinct from prof.lsx_confirmed_phone then
  insert into private.eva_clinic_lsx_cadastro_audit(empresa_id,lead_id,job_id,field,action,before_value,after_value)
  values(lead.empresa_id,lead.id,j.id,'lsx_confirmed_phone','UPDATED',prof.lsx_confirmed_phone,v_phone);
  v_fields:=v_fields||'lsx_confirmed_phone'::text;
 end if;
 v_differs:=v_phone is not null and private.eva_clinic_lsx_cadastro_national_phone(v_phone)
  is distinct from private.eva_clinic_lsx_cadastro_national_phone(lead.contact_number);

 insert into public.eva_customer_profiles as p(lead_id,empresa_id,birth_date,address,lsx_confirmed_phone,lsx_confirmed_at,source)
 values(lead.id,lead.empresa_id,v_birth,v_addr,v_phone,now(),'LSX_POS_CONSULTA')
 on conflict(lead_id) do update set
  birth_date=coalesce(excluded.birth_date,p.birth_date),
  address=coalesce(excluded.address,p.address),
  lsx_confirmed_phone=coalesce(excluded.lsx_confirmed_phone,p.lsx_confirmed_phone),
  lsx_confirmed_at=now(),updated_at=now();

 -- Card do lead: o que a vendedora vê na conversa, ao lado do perfil vivo.
 if v_conv is not null then
  update public.conversations c set lead_data=coalesce(c.lead_data,'{}'::jsonb)||jsonb_build_object('cadastro_lsx',
   jsonb_strip_nulls(jsonb_build_object('name',v_final_name,'email',v_final_email,
    'birthDate',coalesce(v_birth,prof.birth_date),'address',coalesce(v_addr,prof.address),
    'lsxPhone',coalesce(v_phone,prof.lsx_confirmed_phone),'phoneDiffersFromWhatsapp',v_differs,
    'confirmedAt',now(),'source','lsx_pos_consulta')))
   where c.id=v_conv;
 end if;
 return jsonb_build_object('fields',to_jsonb(v_fields),'divergences',to_jsonb(v_div),'issues',v_issues,
  'phoneDiffersFromWhatsapp',v_differs);
end; $$;
revoke all on function private.eva_clinic_lsx_cadastro_apply(private.eva_clinic_lsx_cadastro_jobs,jsonb) from public,anon,authenticated,service_role;

-- ── Fecha uma tentativa: retry com backoff (1 min → 6 h, 8 tentativas) e ledger sem dado ──
create function private.eva_clinic_lsx_cadastro_close(p_job private.eva_clinic_lsx_cadastro_jobs,p_outcome text,
 p_code text,p_provider_patient_id text,p_fields text[],p_extra jsonb default '{}'::jsonb)
returns jsonb language plpgsql security invoker set search_path='' as $$
declare j private.eva_clinic_lsx_cadastro_jobs; v_status text;
begin
 v_status:=case when p_outcome<>'RETRY' then p_outcome when p_job.attempts+1>=8 then 'FAILED' else 'PENDING' end;
 update private.eva_clinic_lsx_cadastro_jobs set status=v_status,
  attempts=attempts+case when p_outcome='RETRY' then 1 else 0 end,
  next_attempt_at=case when v_status='PENDING' then now()+least(interval '1 minute'*power(2,least(p_job.attempts,10)),interval '6 hours') else next_attempt_at end,
  lease_id=null,lease_until=null,last_code=p_code,fields=coalesce(p_fields,'{}'),
  provider_patient_id=coalesce(p_provider_patient_id,provider_patient_id),
  finished_at=case when v_status in ('SUCCEEDED','SKIPPED','FAILED') then now() end,updated_at=now()
  where id=p_job.id returning * into j;
 insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload)
 values(j.empresa_id,j.product_id,'clinic.lsx_cadastro_pull',j.id,
  'clinic.lsx.patient.cadastro_pull.'||case when p_outcome='RETRY' and v_status='PENDING' then 'retry' else lower(v_status) end,
  'CLINIC_LSX_CADASTRO_PULL',
  jsonb_build_object('jobId',j.id,'clientId',j.client_id,'degustacaoId',j.degustacao_id,'consultationSeq',j.consultation_seq,
   'status',j.status,'code',p_code,'attempts',j.attempts,'fields',to_jsonb(j.fields),'providerPatientId',j.provider_patient_id,
   'source','lsx_pos_consulta','externalEffects',false)||coalesce(p_extra,'{}'::jsonb));
 return jsonb_build_object('jobId',j.id,'status',j.status,'attempts',j.attempts,'code',j.last_code,'fields',to_jsonb(j.fields),
  'nextAttemptAt',case when j.status='PENDING' then j.next_attempt_at end,'externalEffects',false)||coalesce(p_extra,'{}'::jsonb);
end; $$;
revoke all on function private.eva_clinic_lsx_cadastro_close(private.eva_clinic_lsx_cadastro_jobs,text,text,text,text[],jsonb) from public,anon,authenticated,service_role;

-- ── Worker: pega os pedidos vencidos com a chave (CPF) e o alvo LSX ───────────────────────
-- SECURITY DEFINER (justificativa): lê a fila privada e o CPF do paciente; só service_role.
create function public.eva_clinic_lsx_cadastro_claim(p_empresa_id uuid,p_product_id uuid,p_limit integer default 10)
returns jsonb language plpgsql security definer set search_path='' as $$
declare cfg public.eva_clinic_product_config; j private.eva_clinic_lsx_cadastro_jobs; v_cpf text; v_tgt jsonb;
 v_code text; v_lease uuid; v_records jsonb:='[]'::jsonb; v_skipped integer:=0;
begin
 if auth.role() is distinct from 'service_role' then raise exception 'Service role required' using errcode='42501'; end if;
 if p_empresa_id is null or p_product_id is null or p_limit is null or p_limit not between 1 and 25 then
  raise exception 'lsx_cadastro_scope_invalid' using errcode='22023'; end if;
 select config.* into cfg from public.eva_clinic_product_config config
  join public.eva_products product on product.id=config.product_id and product.code='MOBIMEDICAL' and product.status='active'
  join public.crm_empresas company on company.id=config.empresa_id and company.active
  where config.empresa_id=p_empresa_id and config.product_id=p_product_id and config.provider_key='MOBIMEDICAL' and config.enabled;
 if cfg.empresa_id is null then raise exception 'lsx_cadastro_scope_denied' using errcode='42501'; end if;
 if not private.eva_patient_plan_flag(p_empresa_id,'eva.lsx_cadastro_pos_consulta') then
  return jsonb_build_object('enabled',false,'records','[]'::jsonb,'skipped',0,'externalEffects',false);
 end if;
 -- Lease vencido (worker morreu no meio): volta para a fila e conta como tentativa.
 for j in select * from private.eva_clinic_lsx_cadastro_jobs where empresa_id=p_empresa_id and product_id=p_product_id
   and status='RUNNING' and lease_until<now() for update skip locked loop
  perform private.eva_clinic_lsx_cadastro_close(j,'RETRY','lease_expired',null,j.fields);
 end loop;
 for j in select * from private.eva_clinic_lsx_cadastro_jobs where empresa_id=p_empresa_id and product_id=p_product_id
   and status='PENDING' and next_attempt_at<=now()
   order by next_attempt_at,id limit p_limit for update skip locked loop
  v_code:=null; v_tgt:=null; v_cpf:=null;
  if not exists(select 1 from public.crm_leads l where l.id=j.client_id and l.empresa_id=j.empresa_id) then v_code:='lead_missing'; end if;
  if v_code is null then
   select ip.cpf_digits into v_cpf from public.eva_client_auth_links al
    join public.eva_identity_profiles ip on ip.user_id=al.user_id and ip.status='active'
    where al.empresa_id=j.empresa_id and al.client_id=j.client_id and al.status='ACTIVE' limit 1;
   if not private.eva_clinic_valid_cpf(coalesce(v_cpf,'')) then
    select d.document into v_cpf from private.eva_customer_documents d
     where d.empresa_id=j.empresa_id and d.lead_id=j.client_id and d.kind='cpf' order by d.last_seen_at desc limit 1;
   end if;
   if not private.eva_clinic_valid_cpf(coalesce(v_cpf,'')) then v_code:='cpf_missing_or_invalid'; end if;
  end if;
  if v_code is null then
   -- Mesmo alvo do espelho EVA -> LSX: CPF de outro cliente EVA ou ambíguo nunca é lido.
   v_tgt:=private.eva_clinic_lsx_profile_mirror_target(j.empresa_id,j.product_id,j.client_id,v_cpf);
   v_code:=v_tgt->>'code';
  end if;
  if v_code is not null then
   perform private.eva_clinic_lsx_cadastro_close(j,'SKIPPED',v_code,null,'{}');
   v_skipped:=v_skipped+1;
   continue;
  end if;
  v_lease:=gen_random_uuid();
  update private.eva_clinic_lsx_cadastro_jobs set status='RUNNING',lease_id=v_lease,lease_until=now()+interval '3 minutes',
   updated_at=now() where id=j.id;
  v_records:=v_records||jsonb_build_array(jsonb_strip_nulls(jsonb_build_object('jobId',j.id,'leaseId',v_lease,
   'clientId',j.client_id,'cpf',v_cpf,'providerPatientId',v_tgt->>'providerPatientId')));
 end loop;
 return jsonb_build_object('enabled',true,'providerBaseUrl',cfg.base_url,'records',v_records,'skipped',v_skipped,'externalEffects',false);
end; $$;
revoke all on function public.eva_clinic_lsx_cadastro_claim(uuid,uuid,integer) from public,anon,authenticated;
grant execute on function public.eva_clinic_lsx_cadastro_claim(uuid,uuid,integer) to service_role;

-- SECURITY DEFINER (justificativa): grava lead, ficha, conversa, auditoria e fila; só service_role.
create function public.eva_clinic_lsx_cadastro_finish(p_job_id uuid,p_lease_id uuid,p_outcome text,p_code text,
 p_provider_patient_id text default null,p_data jsonb default null)
returns jsonb language plpgsql security definer set search_path='' as $$
declare j private.eva_clinic_lsx_cadastro_jobs; v_applied jsonb; v_fields text[];
begin
 if auth.role() is distinct from 'service_role' then raise exception 'Service role required' using errcode='42501'; end if;
 if p_job_id is null or p_lease_id is null or p_outcome is null or p_outcome not in ('SUCCEEDED','SKIPPED','RETRY','FAILED')
  or coalesce(p_code,'') !~ '^[a-z0-9_]{1,80}$'
  or (p_provider_patient_id is not null and p_provider_patient_id !~ '^[1-9][0-9]{0,14}$')
  or (p_data is not null and (jsonb_typeof(p_data)<>'object' or pg_column_size(p_data)>4096
   or exists(select 1 from jsonb_object_keys(p_data) k where k not in ('name','email','phone','birthDate','address')))) then
  raise exception 'lsx_cadastro_finish_invalid' using errcode='22023'; end if;
 select * into j from private.eva_clinic_lsx_cadastro_jobs where id=p_job_id for update;
 if j.id is null or j.status<>'RUNNING' or j.lease_id is distinct from p_lease_id then
  raise exception 'lsx_cadastro_lease_lost' using errcode='55000'; end if;
 if p_outcome<>'SUCCEEDED' then
  return private.eva_clinic_lsx_cadastro_close(j,p_outcome,p_code,p_provider_patient_id,'{}');
 end if;
 -- A flag pode ter sido desligada entre o claim e a resposta da LSX: nada é gravado.
 if not private.eva_patient_plan_flag(j.empresa_id,'eva.lsx_cadastro_pos_consulta') then
  return private.eva_clinic_lsx_cadastro_close(j,'SKIPPED','flag_disabled',p_provider_patient_id,'{}');
 end if;
 if p_data is null then raise exception 'lsx_cadastro_finish_invalid' using errcode='22023'; end if;
 v_applied:=private.eva_clinic_lsx_cadastro_apply(j,p_data);
 if v_applied ? 'code' then
  return private.eva_clinic_lsx_cadastro_close(j,'SKIPPED',v_applied->>'code',p_provider_patient_id,'{}');
 end if;
 select coalesce(array_agg(value),'{}') into v_fields from jsonb_array_elements_text(v_applied->'fields');
 return private.eva_clinic_lsx_cadastro_close(j,'SUCCEEDED',case when cardinality(v_fields)=0 then 'already_in_sync' else 'applied' end,
  p_provider_patient_id,v_fields,
  jsonb_build_object('divergences',v_applied->'divergences','issues',v_applied->'issues',
   'phoneDiffersFromWhatsapp',v_applied->'phoneDiffersFromWhatsapp'));
end; $$;
revoke all on function public.eva_clinic_lsx_cadastro_finish(uuid,uuid,text,text,text,jsonb) from public,anon,authenticated;
grant execute on function public.eva_clinic_lsx_cadastro_finish(uuid,uuid,text,text,text,jsonb) to service_role;

-- ── Tela: "telefone confirmado na LSX" (ficha e card). INVOKER: vale a RLS da ficha ─────────
create function public.eva_clinic_lsx_cadastro_phone(p_lead_id uuid)
returns jsonb language sql stable security invoker set search_path='' as $$
 select jsonb_build_object('lsxPhone',p.lsx_confirmed_phone,'confirmedAt',p.lsx_confirmed_at,
  'differsFromWhatsapp',
   case when d.lsx is null then false when d.wa is null then true else d.lsx<>d.wa end)
 from public.eva_customer_profiles p
 join public.crm_leads l on l.id=p.lead_id and l.empresa_id=p.empresa_id
 cross join lateral (select
   case when length(x.a)>=12 and left(x.a,2)='55' then substr(x.a,3) else nullif(x.a,'') end lsx,
   case when length(x.b)>=12 and left(x.b,2)='55' then substr(x.b,3) else nullif(x.b,'') end wa
  from (select regexp_replace(coalesce(p.lsx_confirmed_phone,''),'[^0-9]','','g') a,
   regexp_replace(coalesce(l.contact_number,''),'[^0-9]','','g') b) x) d
 where p.lead_id=p_lead_id and p.lsx_confirmed_phone is not null;
$$;
revoke all on function public.eva_clinic_lsx_cadastro_phone(uuid) from public,anon;
grant execute on function public.eva_clinic_lsx_cadastro_phone(uuid) to authenticated;

notify pgrst,'reload schema';
commit;
