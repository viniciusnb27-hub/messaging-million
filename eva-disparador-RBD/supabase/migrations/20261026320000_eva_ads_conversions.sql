-- eva_ads_conversoes_20261026: conversões reais devolvidas à Meta (Conversions API) e ao Google Ads
-- (conversão offline por gclid), para os anúncios otimizarem por venda e não só por clique.
--
-- Marcos (eventos do eva_event_ledger, mapa editável em private.eva_ads_conversion_event_map):
--   Lead                 lead.created (canônico, contrato da coordenação 26/10)
--   CompleteRegistration clinic.patient.onboarding.registered (cadastro no portal) e registration.completed
--   StartTrial           trial.started (canônico) e patient.clinic.trial.207.receipt (degustação confirmada na LSX)
--   Purchase             payment.received (canônico) e finance.asaas_payment.received (PIX pago, com valor)
--
-- O que esta migration cria (tudo desligado pelo flag eva.ads_conversions, padrão false):
--   1. private.eva_ads_lead_attribution: fbc/fbp, gbraid/wbraid e o consentimento LGPD para anúncios
--      (e fbclid/gclid/UTMs quando a fonte não for a captação). Gravada por public.eva_ads_lead_attribution_record
--      (só service_role). Os cliques fbclid/gclid/UTMs vêm, por padrão, do último toque da captação em
--      public.crm_lead_acquisition_touches (20261026230000). Sem consentimento de anúncios registrado
--      aqui, nada é enviado: o consentimento do formulário é para contato, não para anúncios.
--   2. private.eva_ads_conversion_jobs: fila idempotente, um pedido por destino × marco × referência
--      (lead; no Purchase, o pagamento). Não guarda telefone, e-mail nem nome: o claim calcula os hashes
--      SHA-256 na hora, dentro do banco, e o worker só recebe hash.
--   3. Gatilho AFTER INSERT no eva_event_ledger: enfileira os marcos mapeados das empresas com o flag.
--      Falha no enfileiramento nunca derruba a gravação do evento.
--   4. RPCs só service_role para o worker eva-ads-conversions-worker: claim (só destinos configurados
--      no worker; sem consentimento ou sem identificador, SKIPPED) e finish (retry com backoff
--      1 min → 6 h, 8 tentativas; ledger sem dado pessoal).
--   5. public.eva_ads_conversion_summary: contagem por marco/destino/estado para a Diretoria/Aquisição.
--
-- SECURITY DEFINER nas RPCs e no gatilho: as tabelas são do schema private (RLS ligada, policy
-- restritiva, nenhum GRANT). As do worker e o registro de atribuição exigem service_role e só ele tem
-- EXECUTE; o resumo só authenticated e autoriza dentro por private.eva_patient_principal_assert.
-- Nenhum provedor é chamado aqui; nenhum segredo é lido.

begin;

-- dono: Diretoria (o dono liga por empresa, depois de conferir os tokens no Cofre).
insert into private.eva_feature_flag_defaults(flag_key,enabled)
values('eva.ads_conversions',false)
on conflict(flag_key) do nothing;

insert into public.eva_reason_codes(code,domain,title,risk_class)
values('ADS_CONVERSIONS','INTEGRATIONS','Conversões devolvidas à Meta e ao Google Ads','HIGH')
on conflict(code) do nothing;

-- Mapa evento do ledger → marco. Editável (enabled) sem nova migration de código.
create table private.eva_ads_conversion_event_map (
 event_type text primary key check(event_type ~ '^[a-z0-9_.-]{3,120}$'),
 conversion text not null check(conversion in ('Lead','CompleteRegistration','StartTrial','Purchase')),
 enabled boolean not null default true,
 note text not null default '',
 created_at timestamptz not null default now()
);
alter table private.eva_ads_conversion_event_map enable row level security;
create policy eva_ads_conversion_event_map_deny on private.eva_ads_conversion_event_map
 as restrictive for all to public using (false) with check (false);
revoke all on private.eva_ads_conversion_event_map from public,anon,authenticated,service_role;

insert into private.eva_ads_conversion_event_map(event_type,conversion,note) values
 ('lead.created','Lead','canônico: lead entrou'),
 ('registration.completed','CompleteRegistration','canônico futuro: cadastro no portal concluído'),
 ('clinic.patient.onboarding.registered','CompleteRegistration','cadastro nativo no portal (aggregate = onboarding)'),
 ('trial.started','StartTrial','canônico: degustação ativada'),
 ('patient.clinic.trial.207.receipt','StartTrial','degustação confirmada pela LSX'),
 ('payment.received','Purchase','canônico: pagamento recebido'),
 ('finance.asaas_payment.received','Purchase','PIX Asaas pago (grossAmountCents, contractId)')
on conflict(event_type) do nothing;

-- Sinais de anúncio do lead. Um registro por lead; a captação atualiza (último clique vence).
create table private.eva_ads_lead_attribution (
 lead_id uuid primary key references public.crm_leads(id) on delete cascade,
 empresa_id uuid not null references public.crm_empresas(id),
 -- Postgres limits a regex repetition to 255: the length bound goes in length().
 fbclid text check(fbclid ~ '^[A-Za-z0-9_-]+$' and length(fbclid) between 8 and 500),
 fbc text check(fbc ~ '^fb\.[0-9]\.[0-9]{10,16}\.[A-Za-z0-9_-]+$' and length(fbc) <= 540),
 fbp text check(fbp ~ '^fb\.[0-9]\.[0-9]{10,16}\.[0-9]{5,24}$'),
 gclid text check(gclid ~ '^[A-Za-z0-9_-]+$' and length(gclid) between 8 and 500),
 gbraid text check(gbraid ~ '^[A-Za-z0-9_-]+$' and length(gbraid) between 8 and 500),
 wbraid text check(wbraid ~ '^[A-Za-z0-9_-]+$' and length(wbraid) between 8 and 500),
 utm_source text check(length(utm_source)<=200),
 utm_medium text check(length(utm_medium)<=200),
 utm_campaign text check(length(utm_campaign)<=200),
 utm_content text check(length(utm_content)<=200),
 utm_term text check(length(utm_term)<=200),
 click_at timestamptz,
 -- LGPD: consentimento para uso dos dados em anúncios (versão do texto aceito e quando).
 ads_consent_at timestamptz,
 ads_consent_version text check(ads_consent_version ~ '^[A-Za-z0-9._:-]{1,80}$'),
 ads_consent_revoked_at timestamptz,
 source text not null default 'CAPTACAO' check(source ~ '^[A-Z0-9_]{2,40}$'),
 created_at timestamptz not null default now(),
 updated_at timestamptz not null default now(),
 check((ads_consent_at is null)=(ads_consent_version is null))
);
create index eva_ads_lead_attribution_empresa on private.eva_ads_lead_attribution(empresa_id,updated_at desc);
alter table private.eva_ads_lead_attribution enable row level security;
create policy eva_ads_lead_attribution_deny on private.eva_ads_lead_attribution
 as restrictive for all to public using (false) with check (false);
revoke all on private.eva_ads_lead_attribution from public,anon,authenticated,service_role;

create table private.eva_ads_conversion_jobs (
 id uuid primary key default gen_random_uuid(),
 empresa_id uuid not null references public.crm_empresas(id),
 lead_id uuid not null references public.crm_leads(id) on delete cascade,
 destination text not null check(destination in ('META','GOOGLE')),
 conversion text not null check(conversion in ('Lead','CompleteRegistration','StartTrial','Purchase')),
 -- Lead/CompleteRegistration/StartTrial: uma vez por lead. Purchase: uma vez por pagamento.
 dedupe_ref text not null check(dedupe_ref ~ '^[A-Za-z0-9:_.-]{1,160}$'),
 ledger_event_id uuid not null,
 source_event_type text not null,
 -- event_id enviado à Meta (dedup com o pixel) e order_id do Google.
 event_key text not null check(event_key ~ '^[a-z0-9:_.-]{1,200}$'),
 event_time timestamptz not null,
 value_cents bigint check(value_cents is null or value_cents between 0 and 100000000),
 currency text not null default 'BRL' check(currency ~ '^[A-Z]{3}$'),
 status text not null default 'PENDING' check(status in ('PENDING','RUNNING','SUCCEEDED','SKIPPED','FAILED')),
 attempts integer not null default 0 check(attempts between 0 and 100),
 next_attempt_at timestamptz not null default now(),
 lease_id uuid,
 lease_until timestamptz,
 last_code text check(last_code is null or last_code ~ '^[a-z0-9_]{1,80}$'),
 created_at timestamptz not null default now(),
 updated_at timestamptz not null default now(),
 finished_at timestamptz,
 unique(empresa_id,destination,conversion,dedupe_ref),
 check((status='RUNNING')=(lease_id is not null and lease_until is not null)),
 check((status in ('SUCCEEDED','SKIPPED','FAILED'))=(finished_at is not null))
);
create index eva_ads_conversion_jobs_queue on private.eva_ads_conversion_jobs(destination,next_attempt_at)
 where status='PENDING';
create index eva_ads_conversion_jobs_running on private.eva_ads_conversion_jobs(lease_until) where status='RUNNING';
create index eva_ads_conversion_jobs_lead on private.eva_ads_conversion_jobs(lead_id,created_at desc);
create index eva_ads_conversion_jobs_summary on private.eva_ads_conversion_jobs(empresa_id,created_at desc);
alter table private.eva_ads_conversion_jobs enable row level security;
create policy eva_ads_conversion_jobs_deny on private.eva_ads_conversion_jobs
 as restrictive for all to public using (false) with check (false);
revoke all on private.eva_ads_conversion_jobs from public,anon,authenticated,service_role;

-- Do evento ao lead, ao valor e à referência de deduplicação. Null quando não chega a um lead da empresa.
create function private.eva_ads_conversion_resolve(e public.eva_event_ledger,p_conversion text)
returns jsonb language plpgsql stable security invoker set search_path='' as $$
declare v_lead uuid; v_value bigint; v_ref text; v_text text; v_contract uuid;
begin
 v_text:=coalesce(e.payload->>'lead_id',e.payload->>'leadId',e.payload->>'client_id',e.payload->>'clientId');
 if v_text ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then v_lead:=v_text::uuid; end if;
 if v_lead is null and e.aggregate_type in ('crm.lead','lead','client') then v_lead:=e.aggregate_id; end if;
 if v_lead is null and e.event_type='clinic.patient.onboarding.registered' then
  select o.client_id into v_lead from private.eva_clinic_native_patient_onboardings o where o.id=e.aggregate_id;
 end if;
 if v_lead is null and p_conversion='Purchase' then
  v_text:=coalesce(e.payload->>'contractId',e.payload->>'contract_id');
  if v_text ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
   v_contract:=v_text::uuid;
   select coalesce(c.source_lead_id,cu.source_lead_id) into v_lead from public.eva_finance_contracts c
    left join public.eva_finance_customers cu on cu.id=c.customer_id and cu.empresa_id=c.empresa_id
    where c.id=v_contract and c.empresa_id=e.empresa_id;
  end if;
 end if;
 if v_lead is null or not exists(select 1 from public.crm_leads l where l.id=v_lead and l.empresa_id=e.empresa_id) then
  return null;
 end if;
 if p_conversion='Purchase' then
  v_text:=coalesce(e.payload->>'grossAmountCents',e.payload->>'amount_cents',e.payload->>'amountCents',e.payload->>'value_cents');
  if v_text ~ '^[0-9]{1,9}$' then v_value:=v_text::bigint; end if;
  -- Venda é dinheiro real de cliente PAGANTE: valor zero, cortesia, degustação e dependente nunca contam.
  if v_value is null or v_value<=0
   or upper(coalesce(e.payload->>'billingMode',e.payload->>'billing_mode',''))='COURTESY'
   or upper(coalesce(e.payload->>'clientStatus',e.payload->>'client_status',''))
    in ('CORTESIA','DEGUSTACAO','DEPENDENTE','CANCELADO') then
   return null;
  end if;
  v_ref:=coalesce(e.payload->>'paymentId',e.payload->>'payment_id',e.payload->>'providerPaymentId',e.payload->>'inboxId',e.id::text);
  v_ref:='payment:'||left(regexp_replace(v_ref,'[^A-Za-z0-9:_.-]','','g'),140);
 else
  v_ref:='lead:'||v_lead::text;
 end if;
 return jsonb_build_object('leadId',v_lead,'valueCents',v_value,'dedupeRef',v_ref);
end; $$;
revoke all on function private.eva_ads_conversion_resolve(public.eva_event_ledger,text) from public,anon,authenticated,service_role;

-- Gatilho: um evento mapeado entrou no ledger. Nunca derruba a gravação do evento.
-- SECURITY DEFINER (justificativa): gatilho do eva_event_ledger que enfileira em private; sem EXECUTE para a API.
create function private.eva_ads_conversion_on_ledger()
returns trigger language plpgsql security definer set search_path='' as $$
declare m private.eva_ads_conversion_event_map; r jsonb; d text; v_lead uuid;
begin
 begin
  select * into m from private.eva_ads_conversion_event_map where event_type=new.event_type and enabled;
  if m.event_type is null or not private.eva_patient_plan_flag(new.empresa_id,'eva.ads_conversions') then
   return null;
  end if;
  r:=private.eva_ads_conversion_resolve(new,m.conversion);
  if r is null then return null; end if;
  v_lead:=(r->>'leadId')::uuid;
  -- O mesmo PIX pode chegar pelo evento canônico e pelo do Asaas: um Purchase igual do mesmo lead
  -- em 15 minutos é o mesmo pagamento.
  if m.conversion='Purchase' and exists(select 1 from private.eva_ads_conversion_jobs j
    where j.empresa_id=new.empresa_id and j.lead_id=v_lead and j.conversion='Purchase'
     and j.value_cents is not distinct from (r->>'valueCents')::bigint
     and j.dedupe_ref<>r->>'dedupeRef'
     and j.event_time between new.occurred_at-interval '15 minutes' and new.occurred_at+interval '15 minutes') then
   return null;
  end if;
  foreach d in array array['META','GOOGLE'] loop
   insert into private.eva_ads_conversion_jobs(empresa_id,lead_id,destination,conversion,dedupe_ref,ledger_event_id,
    source_event_type,event_key,event_time,value_cents)
   values(new.empresa_id,v_lead,d,m.conversion,r->>'dedupeRef',new.id,new.event_type,
    lower(m.conversion)||':'||lower(r->>'dedupeRef'),new.occurred_at,(r->>'valueCents')::bigint)
   on conflict(empresa_id,destination,conversion,dedupe_ref) do nothing;
  end loop;
 exception when others then
  raise warning 'ads_conversion_enqueue_failed: %',sqlstate;
 end;
 return null;
end; $$;
revoke all on function private.eva_ads_conversion_on_ledger() from public,anon,authenticated,service_role;

create trigger eva_ads_conversion_on_ledger
 after insert on public.eva_event_ledger
 for each row execute function private.eva_ads_conversion_on_ledger();

-- SHA-256 hex de texto já normalizado.
create function private.eva_ads_sha256(p text)
returns text language sql immutable security invoker set search_path='' as $$
 select case when p is null or p='' then null else encode(extensions.digest(p,'sha256'),'hex') end;
$$;
revoke all on function private.eva_ads_sha256(text) from public,anon,authenticated,service_role;

-- Telefone em E.164 só com dígitos (Brasil: acrescenta 55 a DDD+número). Null se inválido.
create function private.eva_ads_phone_e164_digits(p text)
returns text language sql immutable security invoker set search_path='' as $$
 select case when length(d) in (10,11) then '55'||d
  when length(d) in (12,13) and d like '55%' then d end
 from (select regexp_replace(coalesce(p,''),'[^0-9]','','g') d) x;
$$;
revoke all on function private.eva_ads_phone_e164_digits(text) from public,anon,authenticated,service_role;

-- Contato do lead já normalizado e com hash. Prefere o cadastro confirmado do portal.
create function private.eva_ads_lead_hashed_contact(p_empresa uuid,p_lead uuid)
returns jsonb language sql stable security invoker set search_path='' as $$
 select jsonb_strip_nulls(jsonb_build_object(
  'phSha256',private.eva_ads_sha256(v.phone),
  'phE164Sha256',private.eva_ads_sha256(case when v.phone is not null then '+'||v.phone end),
  'emSha256',private.eva_ads_sha256(v.email),
  'externalIdSha256',private.eva_ads_sha256(p_lead::text)))
 from public.crm_leads l
 left join lateral (select ip.phone,ip.email from public.eva_client_auth_links al
   join public.eva_identity_profiles ip on ip.user_id=al.user_id and ip.status='active'
   where al.empresa_id=p_empresa and al.client_id=l.id and al.status='ACTIVE' limit 1) ident on true
 cross join lateral (select
   coalesce(private.eva_ads_phone_e164_digits(ident.phone),private.eva_ads_phone_e164_digits(l.contact_number)) phone,
   (select e from (values(lower(btrim(coalesce(ident.email,'')))),(lower(btrim(coalesce(l.primary_email,''))))) em(e)
     where e ~ '^[^\s@]+@[^\s@]+\.[^\s@]+$' and e !~ '\.(invalid|local|test|example)$' and length(e)<=254 limit 1) email) v
 where l.id=p_lead and l.empresa_id=p_empresa;
$$;
revoke all on function private.eva_ads_lead_hashed_contact(uuid,uuid) from public,anon,authenticated,service_role;

-- Fecha uma tentativa: retry com backoff ou estado final; ledger sem dado pessoal.
-- SECURITY DEFINER (justificativa): atualiza o job em private; chamada só pelas funções do worker, sem EXECUTE para a API.
create function private.eva_ads_conversion_close(p_job private.eva_ads_conversion_jobs,p_outcome text,p_code text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare j private.eva_ads_conversion_jobs; v_status text;
begin
 v_status:=case when p_outcome<>'RETRY' then p_outcome when p_job.attempts+1>=8 then 'FAILED' else 'PENDING' end;
 update private.eva_ads_conversion_jobs set status=v_status,
  attempts=attempts+case when p_outcome='RETRY' then 1 else 0 end,
  next_attempt_at=case when v_status='PENDING' then now()+least(interval '1 minute'*power(2,least(p_job.attempts,10)),interval '6 hours') else next_attempt_at end,
  lease_id=null,lease_until=null,last_code=p_code,
  finished_at=case when v_status in ('SUCCEEDED','SKIPPED','FAILED') then now() end,updated_at=now()
  where id=p_job.id returning * into j;
 insert into public.eva_event_ledger(empresa_id,aggregate_type,aggregate_id,event_type,reason_code,payload)
 values(j.empresa_id,'ads.conversion',j.id,
  'ads.conversion.'||case when p_outcome='RETRY' and v_status='PENDING' then 'retry' else lower(v_status) end,'ADS_CONVERSIONS',
  jsonb_build_object('jobId',j.id,'lead_id',j.lead_id,'destination',j.destination,'conversion',j.conversion,
   'status',j.status,'code',p_code,'attempts',j.attempts,'source','eva-ads-conversions-worker','externalEffects',p_outcome='SUCCEEDED'));
 return jsonb_build_object('jobId',j.id,'status',j.status,'attempts',j.attempts,'code',j.last_code,
  'nextAttemptAt',case when j.status='PENDING' then j.next_attempt_at end);
end; $$;
revoke all on function private.eva_ads_conversion_close(private.eva_ads_conversion_jobs,text,text) from public,anon,authenticated,service_role;

-- Worker: pega até p_limit pedidos vencidos dos destinos configurados no worker.
-- SECURITY DEFINER (justificativa): reserva jobs em private com lease; EXECUTE só para service_role (worker).
create function public.eva_ads_conversion_claim(p_destinations text[],p_limit integer default 25)
returns jsonb language plpgsql security definer set search_path='' as $$
declare j private.eva_ads_conversion_jobs; a private.eva_ads_lead_attribution; t record; v_contact jsonb; v_code text;
 v_lease uuid; v_records jsonb:='[]'::jsonb; v_skipped integer:=0; v_deferred integer:=0;
begin
 if auth.role() is distinct from 'service_role' then raise exception 'Service role required' using errcode='42501'; end if;
 if p_destinations is null or cardinality(p_destinations)=0 or not (p_destinations <@ array['META','GOOGLE']::text[])
  or p_limit is null or p_limit not between 1 and 100 then
  raise exception 'ads_conversion_scope_invalid' using errcode='22023'; end if;
 -- Lease vencido (worker morreu no meio): volta para a fila e conta como tentativa.
 for j in select * from private.eva_ads_conversion_jobs where status='RUNNING' and lease_until<now()
   and destination=any(p_destinations) for update skip locked loop
  perform private.eva_ads_conversion_close(j,'RETRY','lease_expired');
 end loop;
 for j in select * from private.eva_ads_conversion_jobs where status='PENDING' and next_attempt_at<=now()
   and destination=any(p_destinations) order by next_attempt_at,id limit p_limit for update skip locked loop
  v_code:=null;
  -- Flag desligado depois de enfileirar: o pedido espera, não é enviado.
  if not private.eva_patient_plan_flag(j.empresa_id,'eva.ads_conversions') then
   update private.eva_ads_conversion_jobs set next_attempt_at=now()+interval '1 hour',updated_at=now() where id=j.id;
   v_deferred:=v_deferred+1; continue;
  end if;
  select * into a from private.eva_ads_lead_attribution where lead_id=j.lead_id and empresa_id=j.empresa_id;
  -- Cliques gravados pela captação (crm_lead_acquisition_touches): último toque com fbclid ou gclid.
  select x.gclid,x.fbclid,x.utm_source,x.utm_medium,x.utm_campaign,x.utm_content,x.utm_term,x.received_at into t
   from public.crm_lead_acquisition_touches x where x.lead_id=j.lead_id and x.empresa_id=j.empresa_id
    and (x.gclid is not null or x.fbclid is not null) order by x.received_at desc limit 1;
  if a.lead_id is null or a.ads_consent_at is null or a.ads_consent_revoked_at is not null then
   -- A captação pode gravar o consentimento logo depois do lead: espera até 24 h.
   if (a.lead_id is null or a.ads_consent_revoked_at is null) and j.created_at>now()-interval '24 hours' then
    update private.eva_ads_conversion_jobs set next_attempt_at=now()+interval '15 minutes',updated_at=now() where id=j.id;
    v_deferred:=v_deferred+1; continue;
   end if;
   v_code:=case when a.ads_consent_revoked_at is not null then 'consent_revoked' else 'consent_missing' end;
  end if;
  if v_code is null then
   v_contact:=coalesce(private.eva_ads_lead_hashed_contact(j.empresa_id,j.lead_id),'{}'::jsonb);
   if j.destination='GOOGLE' and coalesce(a.gclid,t.gclid,a.gbraid,a.wbraid) is null then v_code:='google_click_id_missing';
   elsif j.destination='META' and coalesce(a.fbclid,t.fbclid) is null and a.fbc is null and not (v_contact ?| array['phSha256','emSha256']) then
    v_code:='meta_identifier_missing';
   elsif j.conversion='Purchase' and j.value_cents is null then v_code:='purchase_value_missing';
   end if;
  end if;
  if v_code is not null then
   perform private.eva_ads_conversion_close(j,'SKIPPED',v_code);
   v_skipped:=v_skipped+1; continue;
  end if;
  v_lease:=gen_random_uuid();
  update private.eva_ads_conversion_jobs set status='RUNNING',lease_id=v_lease,lease_until=now()+interval '3 minutes',
   updated_at=now() where id=j.id;
  v_records:=v_records||jsonb_build_array(jsonb_strip_nulls(jsonb_build_object(
   'jobId',j.id,'leaseId',v_lease,'destination',j.destination,'conversion',j.conversion,'eventKey',j.event_key,
   'eventTime',j.event_time,'valueCents',j.value_cents,'currency',j.currency,
   'user',v_contact,
   'click',jsonb_build_object('fbclid',coalesce(a.fbclid,t.fbclid),'fbc',a.fbc,'fbp',a.fbp,'gclid',coalesce(a.gclid,t.gclid),'gbraid',a.gbraid,'wbraid',a.wbraid,
     'clickAt',coalesce(a.click_at,t.received_at),'capturedAt',a.created_at),
   'utm',jsonb_build_object('source',coalesce(a.utm_source,t.utm_source),'medium',coalesce(a.utm_medium,t.utm_medium),
     'campaign',coalesce(a.utm_campaign,t.utm_campaign),'content',coalesce(a.utm_content,t.utm_content),'term',coalesce(a.utm_term,t.utm_term)))));
 end loop;
 return jsonb_build_object('records',v_records,'skipped',v_skipped,'deferred',v_deferred,'externalEffects',false);
end; $$;
revoke all on function public.eva_ads_conversion_claim(text[],integer) from public,anon,authenticated;
grant execute on function public.eva_ads_conversion_claim(text[],integer) to service_role;

-- SECURITY DEFINER (justificativa): fecha o job em private; EXECUTE só para service_role (worker).
create function public.eva_ads_conversion_finish(p_job_id uuid,p_lease_id uuid,p_outcome text,p_code text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare j private.eva_ads_conversion_jobs;
begin
 if auth.role() is distinct from 'service_role' then raise exception 'Service role required' using errcode='42501'; end if;
 if p_job_id is null or p_lease_id is null or p_outcome is null or p_outcome not in ('SUCCEEDED','SKIPPED','RETRY','FAILED')
  or coalesce(p_code,'') !~ '^[a-z0-9_]{1,80}$' then
  raise exception 'ads_conversion_finish_invalid' using errcode='22023'; end if;
 select * into j from private.eva_ads_conversion_jobs where id=p_job_id for update;
 if j.id is null or j.status<>'RUNNING' or j.lease_id is distinct from p_lease_id then
  raise exception 'ads_conversion_lease_lost' using errcode='55000'; end if;
 return private.eva_ads_conversion_close(j,p_outcome,p_code);
end; $$;
revoke all on function public.eva_ads_conversion_finish(uuid,uuid,text,text) from public,anon,authenticated;
grant execute on function public.eva_ads_conversion_finish(uuid,uuid,text,text) to service_role;

-- Captação: grava os sinais de anúncio e o consentimento do lead. Campo ausente mantém o valor atual;
-- p_consent {"granted":true,"version":"..."} registra, {"granted":false} revoga.
-- SECURITY DEFINER (justificativa): grava clique e consentimento em private; EXECUTE só para service_role (captação).
create function public.eva_ads_lead_attribution_record(p_empresa_id uuid,p_lead_id uuid,p_signals jsonb,
 p_consent jsonb default null,p_source text default 'CAPTACAO')
returns jsonb language plpgsql security definer set search_path='' as $$
declare s jsonb:=coalesce(p_signals,'{}'::jsonb); v_granted boolean; v_version text; v_click timestamptz;
begin
 if auth.role() is distinct from 'service_role' then raise exception 'Service role required' using errcode='42501'; end if;
 if p_empresa_id is null or p_lead_id is null or jsonb_typeof(s)<>'object'
  or (p_consent is not null and jsonb_typeof(p_consent)<>'object') then
  raise exception 'ads_attribution_invalid' using errcode='22023'; end if;
 if not exists(select 1 from public.crm_leads l where l.id=p_lead_id and l.empresa_id=p_empresa_id) then
  raise exception 'ads_attribution_lead_not_found' using errcode='22023'; end if;
 v_granted:=case when p_consent ? 'granted' then (p_consent->>'granted')::boolean end;
 v_version:=nullif(btrim(coalesce(p_consent->>'version','')),'');
 if v_granted and v_version is null then raise exception 'ads_attribution_consent_version_required' using errcode='22023'; end if;
 if s->>'clickAt' is not null then v_click:=(s->>'clickAt')::timestamptz; end if;
 insert into private.eva_ads_lead_attribution as t(lead_id,empresa_id,fbclid,fbc,fbp,gclid,gbraid,wbraid,
  utm_source,utm_medium,utm_campaign,utm_content,utm_term,click_at,ads_consent_at,ads_consent_version,source)
 values(p_lead_id,p_empresa_id,nullif(s->>'fbclid',''),nullif(s->>'fbc',''),nullif(s->>'fbp',''),nullif(s->>'gclid',''),
  nullif(s->>'gbraid',''),nullif(s->>'wbraid',''),nullif(s->>'utm_source',''),nullif(s->>'utm_medium',''),
  nullif(s->>'utm_campaign',''),nullif(s->>'utm_content',''),nullif(s->>'utm_term',''),v_click,
  case when v_granted then now() end,case when v_granted then v_version end,coalesce(p_source,'CAPTACAO'))
 on conflict(lead_id) do update set
  fbclid=coalesce(excluded.fbclid,t.fbclid),fbc=coalesce(excluded.fbc,t.fbc),fbp=coalesce(excluded.fbp,t.fbp),
  gclid=coalesce(excluded.gclid,t.gclid),gbraid=coalesce(excluded.gbraid,t.gbraid),wbraid=coalesce(excluded.wbraid,t.wbraid),
  utm_source=coalesce(excluded.utm_source,t.utm_source),utm_medium=coalesce(excluded.utm_medium,t.utm_medium),
  utm_campaign=coalesce(excluded.utm_campaign,t.utm_campaign),utm_content=coalesce(excluded.utm_content,t.utm_content),
  utm_term=coalesce(excluded.utm_term,t.utm_term),click_at=coalesce(excluded.click_at,t.click_at),
  ads_consent_at=case when v_granted then now() when v_granted is false then t.ads_consent_at else t.ads_consent_at end,
  ads_consent_version=case when v_granted then v_version else t.ads_consent_version end,
  ads_consent_revoked_at=case when v_granted then null when v_granted is false then now() else t.ads_consent_revoked_at end,
  updated_at=now();
 -- Revogação: o que ainda não saiu não sai mais.
 if v_granted is false then
  update private.eva_ads_conversion_jobs set status='SKIPPED',last_code='consent_revoked',finished_at=now(),updated_at=now()
   where lead_id=p_lead_id and empresa_id=p_empresa_id and status='PENDING';
 end if;
 return jsonb_build_object('leadId',p_lead_id,'recorded',true,'consent',case when v_granted then 'GRANTED'
  when v_granted is false then 'REVOKED' else 'UNCHANGED' end,'externalEffects',false);
end; $$;
revoke all on function public.eva_ads_lead_attribution_record(uuid,uuid,jsonb,jsonb,text) from public,anon,authenticated;
grant execute on function public.eva_ads_lead_attribution_record(uuid,uuid,jsonb,jsonb,text) to service_role;

-- Diretoria/Aquisição: quantas conversões saíram, por marco, destino e estado, no período.
-- SECURITY DEFINER (justificativa): lê as filas em private para o painel; só responde a membro da empresa.
create function public.eva_ads_conversion_summary(p_empresa uuid,p_from timestamptz default null,p_to timestamptz default null)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare v_from timestamptz:=coalesce(p_from,now()-interval '30 days'); v_to timestamptz:=coalesce(p_to,now());
begin
 begin
  perform private.eva_patient_principal_assert(p_empresa);
 exception when insufficient_privilege then
  return jsonb_build_object('allowed',false,'externalEffects',false);
 end;
 return jsonb_build_object('allowed',true,'enabled',private.eva_patient_plan_flag(p_empresa,'eva.ads_conversions'),
  'from',v_from,'to',v_to,
  'rows',coalesce((select jsonb_agg(jsonb_build_object('conversion',conversion,'destination',destination,'status',status,
     'count',n,'valueCents',v) order by conversion,destination,status)
   from (select conversion,destination,status,count(*) n,sum(value_cents) v from private.eva_ads_conversion_jobs
     where empresa_id=p_empresa and event_time>=v_from and event_time<v_to group by 1,2,3) x),'[]'::jsonb),
  'codes',coalesce((select jsonb_object_agg(last_code,n) from (select last_code,count(*) n from private.eva_ads_conversion_jobs
     where empresa_id=p_empresa and event_time>=v_from and event_time<v_to and last_code is not null group by 1) y),'{}'::jsonb),
  'externalEffects',false);
end; $$;
revoke all on function public.eva_ads_conversion_summary(uuid,timestamptz,timestamptz) from public,anon,service_role;
grant execute on function public.eva_ads_conversion_summary(uuid,timestamptz,timestamptz) to authenticated;

notify pgrst,'reload schema';
commit;
