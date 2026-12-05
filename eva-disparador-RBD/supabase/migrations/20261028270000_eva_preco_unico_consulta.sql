-- Preço único da consulta e 1ª consulta grátis na degustação (decisões do dono, 26/10).
--
-- Fonte única: private.eva_consultation_price_rules (20261027200000). Especialista R$149,90
-- (assinante R$99,90); psicologia e nutrição R$75,00 (assinante R$49,90). Esta migration não
-- muda a tabela: faz o resto do sistema seguir ela.
--
-- 1. Agentes: agent_clinic_config.pricing_rules (os 4 agentes estavam em 149/99 e 99/49,9)
--    passa a ter os valores da tabela única, pela própria regra de nome da tabela
--    (private.eva_consultation_price_rule). O padrão da coluna (agente novo) também.
-- 2. Ofertas financeiras: "Consulta medica", "Psicologo" e "Nutricionista" (catálogo da clínica)
--    estavam em 149,90 / 99,00 / 99,00 com cobrança mensal. Passam ao preço cheio da tabela
--    única com cobrança única (one_time), pela regra do modelo de oferta da MobiMedical
--    (eva_finance_mobimedical_offer_upsert): editar no lugar, pausar (active=false; volta a
--    vender só com nova liberação) e gravar comando + evento com o antes e o depois. Nada é
--    apagado; o histórico fica no comando e no evento.
-- 3. Assinante (preço com desconto) = PAGANTE ou DEPENDENTE de plano próprio. Cortesia,
--    degustação, inadimplente, sem plano etc. pagam cheio. O cálculo agora lê o estado
--    financeiro do próprio paciente (e não a função de status, que recusa o paciente e via a
--    degustação ativa como PAGANTE).
-- 4. 1ª consulta grátis na degustação (inclui o teste grátis do cadastro, que é uma degustação
--    com granted_via PORTAL): no portão da consulta paga (eva_clinic_paid_consultation_gate,
--    chamado pela Edge eva-clinic-appointment), quem tem degustação ATIVA com consulta ainda não
--    usada e horário dentro da validade não paga (required=false, free=true). A consulta fica
--    reservada para a degustação (private.eva_clinic_degustacao_consultas); a 2ª segue a regra.
--    * LSX: enquanto a degustação vive, a conciliação manda o paciente com a tag "Degustação"
--      (lsxTag TRIAL, plano Individual 203), o mesmo caminho de hoje. A consulta grátis conta
--      como usada só depois do horário marcado, para a degustação (e a tag) não acabar antes da
--      consulta. Até lá o pronto atendimento grátis da degustação fica bloqueado (sem uso duplo).
--    * Corrida: ao reservar a confirmação (COMMIT_PENDING) o banco confere de novo; se a
--      consulta grátis já foi usada por outro pedido, a confirmação para e o próximo portão
--      cobra.
--
-- Flags como estão: eva.clinic_paid_consultation continua OFF (com ela OFF o portão devolve
-- required=false e não grava nada, como antes). Sem chamada a provedor, cobrança ou segredo.
begin;

-- ── 1. Agentes ─────────────────────────────────────────────────────────────────────────────
create function private.eva_preco_unico_pricing_rules(p_rules jsonb)
returns jsonb language sql stable security invoker set search_path='' as $$
 select case when jsonb_typeof(p_rules) is distinct from 'array' then p_rules else coalesce((
  select jsonb_agg(case when jsonb_typeof(x.e)='object' then x.e||jsonb_build_object(
    'original_price',round(r.non_subscriber_cents/100.0,2),'promo_price',round(r.subscriber_cents/100.0,2))
   else x.e end order by x.ord)
  from jsonb_array_elements(p_rules) with ordinality x(e,ord)
  cross join lateral private.eva_consultation_price_rule(x.e->>'label') r),'[]'::jsonb) end;
$$;
revoke all on function private.eva_preco_unico_pricing_rules(jsonb) from public,anon,authenticated,service_role;

update public.agent_clinic_config
   set pricing_rules=private.eva_preco_unico_pricing_rules(pricing_rules)
 where jsonb_typeof(pricing_rules)='array'
   and pricing_rules is distinct from private.eva_preco_unico_pricing_rules(pricing_rules);

alter table public.agent_clinic_config alter column pricing_rules set default
 '[{"label":"Consultas com especialista","promo_price":99.90,"original_price":149.90,"specialty_ids":[]},{"label":"Psicólogo e Nutricionista","promo_price":49.90,"original_price":75.00,"specialty_ids":[]}]'::jsonb;

-- ── 2. Ofertas financeiras do catálogo da clínica ──────────────────────────────────────────
create function private.eva_preco_unico_ofertas(p_empresa uuid default null)
returns integer language plpgsql security invoker set search_path='' as $$
declare o public.eva_finance_offers; v_cents bigint; v_cmd uuid; v_payload jsonb; n integer:=0;
begin
 for o in select * from public.eva_finance_offers f
  where f.legacy_source='gestor_clinica_catalog' and f.legacy_id in ('consulta_medica','psicologo','nutricionista')
    and (p_empresa is null or f.empresa_id=p_empresa)
  order by f.id for update
 loop
  select r.non_subscriber_cents into strict v_cents from private.eva_consultation_price_rules r
   where r.rule_code=case when o.legacy_id='consulta_medica' then 'ESPECIALISTA' else 'PSICOLOGIA_NUTRICAO' end;
  if o.amount_cents=v_cents and o.billing_interval='one_time' then continue; end if;
  v_cmd:=gen_random_uuid();
  v_payload:=jsonb_build_object('offerId',o.id,'name',o.name,
   'before',jsonb_build_object('amountCents',o.amount_cents,'billingInterval',o.billing_interval,'active',o.active),
   'after',jsonb_build_object('amountCents',v_cents,'billingInterval','one_time','active',false),
   'reason','Preço único da consulta (decisão do dono 26/10): valor da tabela única e cobrança única');
  insert into public.eva_commands(id,empresa_id,command_type,aggregate_type,aggregate_id,idempotency_key,payload,status,
   required_capability,risk_class,external_effect,dry_run,reason_code,result)
  values(v_cmd,o.empresa_id,'finance.mobimedical.offer.upsert','finance.offer',o.id,
   'preco-unico-20261028:'||o.id::text||':'||o.amount_cents::text||':'||o.billing_interval,v_payload,'EXECUTED',
   'finance.management.manage','HIGH',false,false,'FINANCE_CONTROL',
   jsonb_build_object('offerId',o.id,'active',false,'externalEffects',false,'commandId',v_cmd));
  update public.eva_finance_offers set amount_cents=v_cents,billing_interval='one_time',active=false,updated_at=now()
   where id=o.id;
  insert into public.eva_event_ledger(empresa_id,aggregate_type,aggregate_id,event_type,reason_code,payload,causation_id)
  values(o.empresa_id,'finance.offer',o.id,'finance.mobimedical.offer.paused','FINANCE_CONTROL',v_payload,v_cmd);
  n:=n+1;
 end loop;
 return n;
end; $$;
revoke all on function private.eva_preco_unico_ofertas(uuid) from public,anon,authenticated,service_role;

select private.eva_preco_unico_ofertas(null);

-- ── 3. Preço: assinante = PAGANTE ou DEPENDENTE de plano próprio ───────────────────────────
-- SECURITY DEFINER (justificativa): lê o estado financeiro (schema private) do paciente que
-- vai ser atendido; sem EXECUTE para a API, chamada só pelas RPCs da consulta paga.
create function private.eva_clinic_consultation_subscriber(p_empresa_id uuid,p_product_id uuid,p_client_id uuid)
returns text language plpgsql stable security definer set search_path='' as $$
declare st jsonb;
begin
 if p_empresa_id is null or p_product_id is null or p_client_id is null then return null; end if;
 st:=private.eva_patient_plan_financial_state(p_empresa_id,p_product_id,p_client_id);
 -- Cortesia (COURTESY) e degustação (TRIAL) aparecem como PAGANTE no estado: pagam cheio.
 if st->>'financialStatus' is distinct from 'PAGANTE'
  or coalesce(st->>'billingMode','') in ('COURTESY','TRIAL')
  or st->>'clinicCourtesyId' is not null or st->>'degustacaoId' is not null then return null; end if;
 return case when st->>'role'='dependent' then 'DEPENDENTE' else 'PAGANTE' end;
end; $$;
revoke all on function private.eva_clinic_consultation_subscriber(uuid,uuid,uuid) from public,anon,authenticated,service_role;

create function private.eva_clinic_paid_consultation_price(p_empresa_id uuid,p_product_id uuid,p_beneficiary uuid,p_specialty_name text)
returns jsonb language plpgsql stable security invoker set search_path='' as $$
declare r private.eva_consultation_price_rules; v_status text;
begin
 r:=private.eva_consultation_price_rule(p_specialty_name);
 v_status:=private.eva_clinic_consultation_subscriber(p_empresa_id,p_product_id,p_beneficiary);
 return jsonb_build_object('rule',r.rule_code,'label',r.label,'subscriber',v_status is not null,'subscriberStatus',v_status,
  'amountCents',case when v_status is not null then r.subscriber_cents else r.non_subscriber_cents end,
  'nonSubscriberCents',r.non_subscriber_cents,'subscriberCents',r.subscriber_cents);
end; $$;
revoke all on function private.eva_clinic_paid_consultation_price(uuid,uuid,uuid,text) from public,anon,authenticated,service_role;

-- A versão antiga (sem produto) segue a nova com o produto da clínica da empresa.
create or replace function private.eva_clinic_paid_consultation_price(p_empresa_id uuid,p_beneficiary uuid,p_specialty_name text)
returns jsonb language sql stable security invoker set search_path='' as $$
 select private.eva_clinic_paid_consultation_price(p_empresa_id,
  (select cfg.product_id from public.eva_clinic_product_config cfg where cfg.empresa_id=p_empresa_id
    and cfg.provider_key='MOBIMEDICAL' order by cfg.product_id limit 1),p_beneficiary,p_specialty_name);
$$;
revoke all on function private.eva_clinic_paid_consultation_price(uuid,uuid,text) from public,anon,authenticated,service_role;

-- ── 4. 1ª consulta grátis na degustação ────────────────────────────────────────────────────
create table private.eva_clinic_degustacao_consultas (
 request_id uuid primary key references public.eva_clinic_appointment_requests(id) on delete restrict,
 empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
 product_id uuid not null references public.eva_products(id) on delete restrict,
 client_id uuid not null,
 degustacao_id uuid not null references private.eva_clinic_degustacoes(id) on delete restrict,
 scheduled_at timestamptz not null,
 released_at timestamptz,
 release_reason text check(release_reason is null or release_reason ~ '^[a-z0-9_]{1,80}$'),
 created_at timestamptz not null default now(),
 updated_at timestamptz not null default now()
);
create index eva_clinic_degustacao_consultas_live on private.eva_clinic_degustacao_consultas(degustacao_id) where released_at is null;
alter table private.eva_clinic_degustacao_consultas enable row level security;
create policy eva_clinic_degustacao_consultas_no_direct_access on private.eva_clinic_degustacao_consultas
 for all to public using (false) with check (false);
revoke all on private.eva_clinic_degustacao_consultas from public,anon,authenticated,service_role;
comment on table private.eva_clinic_degustacao_consultas is
 'Consulta agendada grátis pela degustação (1ª consulta). Conta como usada depois do horário marcado com o pedido CONFIRMED; liberada (released_at) quando o pedido é recusado ou deixa de ter direito.';

create function private.eva_clinic_request_scheduled_at(r public.eva_clinic_appointment_requests)
returns timestamptz language sql stable set search_path='' as $$
 select case when r.requested_time ~ '^([01][0-9]|2[0-3]):[0-5][0-9](:[0-5][0-9])?$'
  then (r.requested_date+r.requested_time::time) at time zone 'America/Sao_Paulo'
  else (r.requested_date+1)::timestamp at time zone 'America/Sao_Paulo' end;
$$;
revoke all on function private.eva_clinic_request_scheduled_at(public.eva_clinic_appointment_requests) from public,anon,authenticated,service_role;

-- Consultas grátis já feitas (pedido confirmado e horário passado).
create function private.eva_clinic_degustacao_agendadas_feitas(p_degustacao uuid)
returns integer language sql stable security definer set search_path='' as $$
 select count(*)::integer from private.eva_clinic_degustacao_consultas f
  join public.eva_clinic_appointment_requests r on r.id=f.request_id
 where f.degustacao_id=p_degustacao and f.released_at is null and r.status='CONFIRMED' and f.scheduled_at<=now();
$$;
revoke all on function private.eva_clinic_degustacao_agendadas_feitas(uuid) from public,anon,authenticated,service_role;

-- Consultas grátis comprometidas e ainda por acontecer (confirmando, confirmada no futuro ou
-- resultado incerto), fora o pedido p_except.
create function private.eva_clinic_degustacao_agendadas_pendentes(p_degustacao uuid,p_except uuid)
returns integer language sql stable security definer set search_path='' as $$
 select count(*)::integer from private.eva_clinic_degustacao_consultas f
  join public.eva_clinic_appointment_requests r on r.id=f.request_id
 where f.degustacao_id=p_degustacao and f.released_at is null and f.request_id is distinct from p_except
   and (r.status in ('COMMIT_PENDING','UNKNOWN') or (r.status='CONFIRMED' and f.scheduled_at>now()));
$$;
revoke all on function private.eva_clinic_degustacao_agendadas_pendentes(uuid,uuid) from public,anon,authenticated,service_role;

-- Consulta usada = pronto atendimento encerrado (como antes) + consulta grátis agendada já feita.
create or replace function private.eva_clinic_degustacao_used(d private.eva_clinic_degustacoes)
returns integer language sql stable security definer set search_path='' as $$
  select case when d.portal_activated_at is null then 0 else (
    select count(*)::integer from private.eva_clinic_consultation_terminal_receipts r
    where r.empresa_id=d.empresa_id and r.product_id=d.product_id and r.client_id=d.client_id
      and r.status='FINISHED' and r.ended_at>=d.portal_activated_at)
    +private.eva_clinic_degustacao_agendadas_feitas(d.id) end;
$$;
revoke all on function private.eva_clinic_degustacao_used(private.eva_clinic_degustacoes) from public,anon,authenticated,service_role;

-- Degustação que dá a consulta grátis para este pedido (ou null): ATIVA e viva, horário antes do
-- fim da validade e ainda há consulta (CONSULTA: as concedidas; DIAS: só a 1ª).
create function private.eva_clinic_degustacao_free_for(r public.eva_clinic_appointment_requests)
returns uuid language sql stable security definer set search_path='' as $$
 select d.id from private.eva_clinic_degustacoes d
 where d.empresa_id=r.empresa_id and d.product_id=r.product_id and d.client_id=r.beneficiary_client_id
   and d.status='ATIVA' and private.eva_clinic_degustacao_live(d)
   and private.eva_clinic_request_scheduled_at(r)<d.ends_at
   and case when d.kind='CONSULTA'
     then private.eva_clinic_degustacao_used(d)+private.eva_clinic_degustacao_agendadas_pendentes(d.id,r.id)<d.consultations_granted
     else private.eva_clinic_degustacao_agendadas_feitas(d.id)+private.eva_clinic_degustacao_agendadas_pendentes(d.id,r.id)<1 end
 order by d.created_at limit 1;
$$;
revoke all on function private.eva_clinic_degustacao_free_for(public.eva_clinic_appointment_requests) from public,anon,authenticated,service_role;

-- Pronto atendimento da degustação: bloqueado enquanto a consulta grátis agendada está marcada.
create or replace function private.eva_clinic_degustacao_pa_entitlement_ids(p_empresa_id uuid,p_product_id uuid,p_client_id uuid)
returns setof uuid language sql stable security definer set search_path='' as $$
  select ent.id from private.eva_clinic_degustacoes d
    join public.eva_clinic_entitlements ent on ent.empresa_id=d.empresa_id and ent.product_id=d.product_id
      and ent.client_id=d.client_id and ent.source_ref='clinic-degustacao:'||d.id::text
      and ent.entitlement_type='PA' and ent.status='ACTIVE' and ent.valid_from<=now() and ent.valid_until>now()
    cross join lateral (select private.eva_patient_plan_financial_state(p_empresa_id,p_product_id,p_client_id) s) st
    where d.empresa_id=p_empresa_id and d.product_id=p_product_id and d.client_id=p_client_id and d.status='ATIVA'
      and st.s->>'financialStatus'='PAGANTE' and st.s->>'degustacaoId'=d.id::text
      and (d.kind='DIAS' or private.eva_clinic_degustacao_used(d)
        +private.eva_clinic_degustacao_agendadas_pendentes(d.id,null)<d.consultations_granted);
$$;
revoke all on function private.eva_clinic_degustacao_pa_entitlement_ids(uuid,uuid,uuid) from public,anon,authenticated,service_role;

-- SECURITY DEFINER: disparado pela Edge (service role) ao reservar a confirmação e ao gravar a
-- recusa da LSX; grava a tabela privada da reserva.
create function private.eva_clinic_degustacao_consulta_guard()
returns trigger language plpgsql security definer set search_path='' as $$
begin
 if not exists(select 1 from private.eva_clinic_degustacao_consultas f where f.request_id=new.id and f.released_at is null) then
  return new; end if;
 if new.status='REJECTED' then
  update private.eva_clinic_degustacao_consultas set released_at=now(),release_reason='request_rejected',updated_at=now()
   where request_id=new.id and released_at is null;
  return new;
 end if;
 -- COMMIT_PENDING: a consulta grátis ainda é deste pedido? (outro pedido ou o pronto
 -- atendimento podem ter usado antes). Se não, a confirmação para; o próximo portão cobra.
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('clinic-degustacao:'||new.beneficiary_client_id::text,0));
 if private.eva_clinic_degustacao_free_for(new) is null then
  raise exception 'clinic_degustacao_consultation_unavailable' using errcode='40001'; end if;
 return new;
end; $$;
revoke all on function private.eva_clinic_degustacao_consulta_guard() from public,anon,authenticated,service_role;
create trigger eva_clinic_degustacao_consulta_guard before update of status on public.eva_clinic_appointment_requests
 for each row when (new.status in ('COMMIT_PENDING','REJECTED') and old.status is distinct from new.status)
 execute function private.eva_clinic_degustacao_consulta_guard();

-- Portão (mesma assinatura, ACL e SECURITY DEFINER de 20261027200000) com a consulta grátis.
create or replace function public.eva_clinic_paid_consultation_gate(p_request_id uuid,p_specialty_name text default null)
returns jsonb language plpgsql security definer set search_path='' as $$
declare r public.eva_clinic_appointment_requests; v_name text:=left(btrim(regexp_replace(coalesce(p_specialty_name,''),'\s+',' ','g')),160);
 v_paid boolean; v_quoted boolean; v_deg uuid;
begin
 if auth.role() is distinct from 'service_role' then
  raise exception 'service_role_required' using errcode='42501'; end if;
 select * into r from public.eva_clinic_appointment_requests where id=p_request_id;
 if r.id is null then raise exception 'clinic_request_not_found' using errcode='P0002'; end if;
 if not coalesce(private.eva_clinic_paid_consultation_enabled(r.empresa_id),false) then
  return jsonb_build_object('required',false,'paid',false,'externalEffects',false); end if;
 perform private.eva_clinic_paid_consultation_expire(r.empresa_id);
 if v_name<>'' then
  insert into private.eva_clinic_consultation_quotes(request_id,empresa_id,specialty_name)
  values(r.id,r.empresa_id,v_name) on conflict(request_id) do nothing;
 end if;
 v_paid:=exists(select 1 from private.eva_clinic_paid_consultations k where k.request_id=r.id and k.status='PAID');
 v_quoted:=exists(select 1 from private.eva_clinic_consultation_quotes q where q.request_id=r.id);
 -- 1ª consulta grátis da degustação: nunca para quem já pagou ou já tem PIX aberto.
 if not v_paid and not exists(select 1 from private.eva_clinic_paid_consultations k
   where k.request_id=r.id and k.status='AWAITING_PAYMENT') then
  if r.status in ('AWAITING_PROVIDER_RECHECK','AVAILABILITY_CONFIRMED') then
   perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('clinic-degustacao:'||r.beneficiary_client_id::text,0));
   v_deg:=private.eva_clinic_degustacao_free_for(r);
   if v_deg is not null then
    insert into private.eva_clinic_degustacao_consultas(request_id,empresa_id,product_id,client_id,degustacao_id,scheduled_at)
    values(r.id,r.empresa_id,r.product_id,r.beneficiary_client_id,v_deg,private.eva_clinic_request_scheduled_at(r))
    on conflict(request_id) do update set degustacao_id=excluded.degustacao_id,scheduled_at=excluded.scheduled_at,
     released_at=null,release_reason=null,updated_at=now();
   else
    update private.eva_clinic_degustacao_consultas set released_at=now(),release_reason='not_eligible',updated_at=now()
     where request_id=r.id and released_at is null;
   end if;
  end if;
  if exists(select 1 from private.eva_clinic_degustacao_consultas f where f.request_id=r.id and f.released_at is null) then
   return jsonb_build_object('required',false,'paid',false,'free',true,'freeReason','DEGUSTACAO','lsxTag','TRIAL',
    'quoted',v_quoted,'externalEffects',false);
  end if;
 end if;
 return jsonb_build_object('required',true,'paid',v_paid,'quoted',v_quoted,'externalEffects',false);
end; $$;
revoke all on function public.eva_clinic_paid_consultation_gate(uuid,text) from public,anon,authenticated;
grant execute on function public.eva_clinic_paid_consultation_gate(uuid,text) to service_role;

-- Contexto e pedido do paciente: preço pelo produto do pedido; consulta grátis não cobra.
create function private.eva_preco_unico_patch(p_target regprocedure,p_old text,p_new text)
returns void language plpgsql set search_path='' as $$
declare b pg_catalog.pg_proc; a pg_catalog.pg_proc; d text;
begin
 select * into strict b from pg_catalog.pg_proc where oid=p_target;
 d:=pg_catalog.pg_get_functiondef(p_target);
 if length(p_old)=0 or (length(d)-length(replace(d,p_old,'')))/length(p_old)<>1 then
  raise exception 'preco_unico_patch_mismatch: %',p_target; end if;
 execute replace(d,p_old,p_new);
 select * into strict a from pg_catalog.pg_proc where oid=p_target;
 if a.oid is distinct from b.oid or a.proowner is distinct from b.proowner
 or a.proacl is distinct from b.proacl or a.prosecdef is distinct from b.prosecdef
 or a.proconfig is distinct from b.proconfig or a.provolatile is distinct from b.provolatile then
  raise exception 'preco_unico_security_changed: %',p_target; end if;
end; $$;
revoke all on function private.eva_preco_unico_patch(regprocedure,text,text) from public,anon,authenticated,service_role;

select private.eva_preco_unico_patch('public.eva_clinic_paid_consultation_context(uuid)',
 $old$price:=private.eva_clinic_paid_consultation_price(r.empresa_id,r.beneficiary_client_id,q.specialty_name);$old$,
 $new$price:=private.eva_clinic_paid_consultation_price(r.empresa_id,r.product_id,r.beneficiary_client_id,q.specialty_name);$new$);
-- Consulta grátis da degustação: o portal não mostra cobrança (mesmo retorno da flag desligada).
select private.eva_preco_unico_patch('public.eva_clinic_paid_consultation_context(uuid)',
 $old$ perform private.eva_clinic_paid_consultation_expire(r.empresa_id);$old$,
 $new$ perform private.eva_clinic_paid_consultation_expire(r.empresa_id);
 if exists(select 1 from private.eva_clinic_degustacao_consultas f where f.request_id=r.id and f.released_at is null) then
  return jsonb_build_object('enabled',false,'free',true,'freeReason','DEGUSTACAO','externalEffects',false); end if;$new$);
select private.eva_preco_unico_patch('public.eva_clinic_paid_consultation_request(uuid,bigint,text)',
 $old$price:=private.eva_clinic_paid_consultation_price(r.empresa_id,r.beneficiary_client_id,q.specialty_name);$old$,
 $new$price:=private.eva_clinic_paid_consultation_price(r.empresa_id,r.product_id,r.beneficiary_client_id,q.specialty_name);$new$);
select private.eva_preco_unico_patch('public.eva_clinic_paid_consultation_request(uuid,bigint,text)',
 $old$ perform private.eva_clinic_paid_consultation_expire(r.empresa_id);$old$,
 $new$ perform private.eva_clinic_paid_consultation_expire(r.empresa_id);
 if exists(select 1 from private.eva_clinic_degustacao_consultas f where f.request_id=r.id and f.released_at is null) then
  raise exception 'patient_consultation_free' using errcode='42501'; end if;$new$);

drop function private.eva_preco_unico_patch(regprocedure,text,text);

notify pgrst,'reload schema';
commit;
