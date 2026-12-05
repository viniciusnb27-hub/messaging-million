-- Consulta com especialista (e 2ª consulta) paga no portal do paciente: tabela única de preço
-- no banco e PIX avulso antes de confirmar na LSX. Rodada da noite, item 17.
--
-- Tudo DESLIGADO: flag eva.clinic_paid_consultation nasce OFF. Com a flag OFF nada muda: o
-- portal não mostra preço a pagar, a confirmação na LSX segue como hoje e as RPCs do paciente
-- recusam. O PIX só sai com a permissão de efeitos do checkout que já existe
-- (EVA_ASAAS_CHECKOUT_*). Nenhuma chamada a provedor, segredo ou cobrança nesta migration.
--
-- * private.eva_consultation_price_rules: a tabela única de preço (antes só no código, em
--   supabase/functions/_shared/clinic-catalog.ts, CONSULTATION_PRICE_RULES; ficha aprovada
--   eden/09-consultas.md, D5/D7/D8). Especialista R$149,90 (assinante R$99,90); psicologia e
--   nutrição R$75,00 (assinante R$49,90). O teste tests/unit/clinic-consulta-paga.test.ts
--   compara as duas. Leitura pública: eva_consultation_price_table().
-- * O nome da especialidade nunca vem do navegador: a Edge eva-clinic-appointment confere a
--   vaga na LSX, lê o nome na lista ao vivo e o grava pelo portão
--   (eva_clinic_paid_consultation_gate). O preço sai desse nome e do status de quem vai ser
--   atendido (assinante = PAGANTE ou DEPENDENTE).
-- * O PIX é uma parcela avulsa do contrato do plano do titular (legacy_source
--   eva_clinic_paid_consultation, número 300000+n) cobrada pela fila que já existe para
--   multa, fatura pós-paga, upgrade e anual (eva_finance_contract_provider_charges, tipo
--   CLINIC_CONSULTATION). O pagamento cai no recebível do contrato, gera NFS-e pela fila que
--   já existe (eva_nfse_sweep) e marca a consulta como PAGA (gatilho).
-- * A Edge só confirma na LSX com a consulta PAGA (portão). Vaga recusada depois de pago e
--   pagamento depois do prazo vão para REVISÃO com pendência de estorno manual.
-- * A parcela avulsa não é mensalidade: fica fora do status do cliente (INADIMPLENTE), da régua
--   de cobrança, da data de suspensão, do estado financeiro do portal e do painel da
--   Diretoria, como o PIX do upgrade e do anual (remendos por fragmento exato, um por função).
--
-- Escopo desta versão: paga quem tem plano ativo com assinatura no Asaas (o PIX vai para o
-- cliente que já existe lá). Sem plano, o portal manda falar com a equipe (pendência do dono).
-- Só aditiva; os remendos mantêm dono, ACL, SECURITY DEFINER, volatilidade e search_path.
begin;

-- dono: Ederson (Diretoria) liga depois de conferir preço, LSX e a homologação.
insert into private.eva_feature_flag_defaults(flag_key,enabled)
values('eva.clinic_paid_consultation',false)
on conflict(flag_key) do nothing;

insert into public.eva_command_catalog(command_type,domain,record_type,mutation_mode,required_capability,risk_class,requires_human_approval,external_effect)
values('patient.clinic.consultation.pay','FINANCE','CONTRACT','CUSTOM','patient.plan.self','HIGH',false,false)
on conflict(command_type) do nothing;

-- ── Tabela única de preço ───────────────────────────────────────────────────────────────────
create table private.eva_consultation_price_rules (
 rule_code text primary key check(rule_code in ('ESPECIALISTA','PSICOLOGIA_NUTRICAO')),
 label text not null check(length(btrim(label)) between 3 and 80),
 non_subscriber_cents bigint not null check(non_subscriber_cents>0),
 subscriber_cents bigint not null check(subscriber_cents>0 and subscriber_cents<=non_subscriber_cents),
 -- Expressão sobre o nome sem acento e em minúsculas; null = regra padrão.
 name_pattern text,
 updated_at timestamptz not null default now()
);
create unique index eva_consultation_price_rules_one_default
 on private.eva_consultation_price_rules((name_pattern is null)) where name_pattern is null;
alter table private.eva_consultation_price_rules enable row level security;
create policy eva_consultation_price_rules_no_direct_access on private.eva_consultation_price_rules
 for all to public using (false) with check (false);
revoke all on private.eva_consultation_price_rules from public,anon,authenticated,service_role;

insert into private.eva_consultation_price_rules(rule_code,label,non_subscriber_cents,subscriber_cents,name_pattern) values
 ('ESPECIALISTA','Consulta com especialista',14990,9990,null),
 ('PSICOLOGIA_NUTRICAO','Psicologia e Nutrição',7500,4990,'psico|nutri');

create function private.eva_consultation_price_rule(p_specialty_name text)
returns private.eva_consultation_price_rules language sql stable security invoker set search_path='' as $$
 select r.* from private.eva_consultation_price_rules r
  order by (r.name_pattern is not null
   and lower(translate(coalesce(p_specialty_name,''),'ÁÀÂÃÄáàâãäÉÈÊËéèêëÍÌÎÏíìîïÓÒÔÕÖóòôõöÚÙÛÜúùûüÇç',
    'AAAAAaaaaaEEEEeeeeIIIIiiiiOOOOOoooooUUUUuuuuCc')) ~ r.name_pattern) desc,
   (r.name_pattern is null) desc, r.rule_code
  limit 1;
$$;
revoke all on function private.eva_consultation_price_rule(text) from public,anon,authenticated,service_role;

-- SECURITY DEFINER (justificativa): a tabela fica no schema private, sem acesso da API; a função
-- só devolve os preços públicos (o mesmo que o portal e o site mostram).
create function public.eva_consultation_price_table()
returns jsonb language sql stable security definer set search_path='' as $$
 select coalesce(jsonb_agg(jsonb_build_object('rule',r.rule_code,'label',r.label,
  'nonSubscriberCents',r.non_subscriber_cents,'subscriberCents',r.subscriber_cents) order by r.rule_code),'[]'::jsonb)
 from private.eva_consultation_price_rules r;
$$;
revoke all on function public.eva_consultation_price_table() from public,anon;
grant execute on function public.eva_consultation_price_table() to authenticated,service_role;

-- ── Consulta paga ───────────────────────────────────────────────────────────────────────────
-- Nome da especialidade conferido na LSX pela Edge (nunca pelo navegador), um por pedido.
create table private.eva_clinic_consultation_quotes (
 request_id uuid primary key references public.eva_clinic_appointment_requests(id) on delete restrict,
 empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
 specialty_name text not null check(length(btrim(specialty_name)) between 1 and 160),
 created_at timestamptz not null default now()
);
alter table private.eva_clinic_consultation_quotes enable row level security;
create policy eva_clinic_consultation_quotes_no_direct_access on private.eva_clinic_consultation_quotes
 for all to public using (false) with check (false);
revoke all on private.eva_clinic_consultation_quotes from public,anon,authenticated,service_role;

create table private.eva_clinic_paid_consultations (
 id uuid primary key default gen_random_uuid(),
 empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
 product_id uuid,
 request_id uuid not null references public.eva_clinic_appointment_requests(id) on delete restrict,
 contract_id uuid not null references public.eva_finance_contracts(id) on delete restrict,
 installment_id uuid not null unique references public.eva_finance_installments(id) on delete restrict,
 beneficiary_client_id uuid not null,
 specialty_name text not null,
 price_rule text not null references private.eva_consultation_price_rules(rule_code) on delete restrict,
 subscriber boolean not null,
 amount_cents bigint not null check(amount_cents>0),
 status text not null default 'AWAITING_PAYMENT' check(status in ('AWAITING_PAYMENT','PAID','EXPIRED','REVIEW')),
 review_reason text check(review_reason is null or review_reason ~ '^[a-z0-9_]{1,80}$'),
 due_date date not null,
 expires_on date not null,
 requested_by uuid not null,
 request_command_id uuid,
 paid_at timestamptz,
 closed_at timestamptz,
 created_at timestamptz not null default now(),
 updated_at timestamptz not null default now()
);
-- Um PIX aberto ou pago por pedido: nunca dois ao mesmo tempo.
create unique index eva_clinic_paid_consultations_one_live
 on private.eva_clinic_paid_consultations(request_id) where status in ('AWAITING_PAYMENT','PAID');
create index eva_clinic_paid_consultations_open
 on private.eva_clinic_paid_consultations(empresa_id,expires_on) where status='AWAITING_PAYMENT';
alter table private.eva_clinic_paid_consultations enable row level security;
create policy eva_clinic_paid_consultations_no_direct_access on private.eva_clinic_paid_consultations
 for all to public using (false) with check (false);
revoke all on private.eva_clinic_paid_consultations from public,anon,authenticated,service_role;

alter table private.eva_finance_contract_provider_charges drop constraint eva_finance_contract_provider_charges_kind_check;
alter table private.eva_finance_contract_provider_charges add constraint eva_finance_contract_provider_charges_kind_check
 check(kind in ('CONTRACT_FINE','POSTPAID_INVOICE','PLAN_UPGRADE','PLAN_ANNUAL','CLINIC_CONSULTATION'));

create function private.eva_clinic_paid_consultation_enabled(p_empresa_id uuid)
returns boolean language sql stable security invoker set search_path='' as $$
 select private.eva_patient_plan_flag(p_empresa_id,'eva.clinic_paid_consultation');
$$;
revoke all on function private.eva_clinic_paid_consultation_enabled(uuid) from public,anon,authenticated,service_role;

-- Preço de assinante para quem vai ser atendido com plano em dia (titular ou dependente).
create function private.eva_clinic_paid_consultation_price(p_empresa_id uuid,p_beneficiary uuid,p_specialty_name text)
returns jsonb language plpgsql stable security invoker set search_path='' as $$
declare r private.eva_consultation_price_rules; v_status text; v_sub boolean;
begin
 r:=private.eva_consultation_price_rule(p_specialty_name);
 v_status:=coalesce(public.eva_client_status_resolve(p_empresa_id,p_beneficiary)->>'status','');
 v_sub:=v_status in ('PAGANTE','DEPENDENTE');
 return jsonb_build_object('rule',r.rule_code,'label',r.label,'subscriber',v_sub,
  'amountCents',case when v_sub then r.subscriber_cents else r.non_subscriber_cents end,
  'nonSubscriberCents',r.non_subscriber_cents,'subscriberCents',r.subscriber_cents);
end; $$;
revoke all on function private.eva_clinic_paid_consultation_price(uuid,uuid,text) from public,anon,authenticated,service_role;

-- Contrato do plano ativo do titular, com assinatura no Asaas (é para esse cliente que o PIX vai).
create function private.eva_clinic_paid_consultation_contract(p_empresa_id uuid,p_client_id uuid)
returns uuid language sql stable security invoker set search_path='' as $$
 select c.id from public.eva_finance_contracts c
  join private.eva_patient_plan_subscriptions s on s.contract_id=c.id
 where c.empresa_id=p_empresa_id and c.source_lead_id=p_client_id
   and c.status='active' and c.cancelled_at is null and c.commercial_snapshot ? 'patientPlan'
   and nullif(btrim(s.account_ref),'') is not null
 order by c.created_at desc limit 1;
$$;
revoke all on function private.eva_clinic_paid_consultation_contract(uuid,uuid) from public,anon,authenticated,service_role;

-- O PIX vence no dia do pedido; sem pagamento até o dia seguinte, a parcela é cancelada
-- (nunca vira atraso) e um pagamento tardio vai para revisão e estorno manual.
create function private.eva_clinic_paid_consultation_expire(p_empresa_id uuid)
returns integer language plpgsql security invoker set search_path='' as $$
declare k private.eva_clinic_paid_consultations; today date:=(pg_catalog.now() at time zone 'America/Sao_Paulo')::date; n integer:=0;
begin
 for k in select * from private.eva_clinic_paid_consultations
  where empresa_id=p_empresa_id and status='AWAITING_PAYMENT' and expires_on<today
  order by id for update skip locked
 loop
  update public.eva_finance_installments set status='cancelled',updated_at=now()
   where id=k.installment_id and status in ('pending','overdue');
  if not found then continue; end if;
  update private.eva_finance_contract_provider_charges set status='REVIEW',mode=null,lease_id=null,lease_until=null,
   last_error_code='clinic_consultation_expired',updated_at=now() where installment_id=k.installment_id and status='PENDING';
  update private.eva_clinic_paid_consultations set status='EXPIRED',closed_at=now(),updated_at=now() where id=k.id;
  insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload)
  values(k.empresa_id,k.product_id,'finance.contract',k.contract_id,'patient.clinic.consultation.expired','FINANCE_CONTROL',
   jsonb_build_object('consultationId',k.id,'requestId',k.request_id,'installmentId',k.installment_id,'amountCents',k.amount_cents));
  n:=n+1;
 end loop;
 return n;
end; $$;
revoke all on function private.eva_clinic_paid_consultation_expire(uuid) from public,anon,authenticated,service_role;

create function private.eva_clinic_paid_consultation_view(p_request_id uuid)
returns jsonb language sql stable security invoker set search_path='' as $$
 select jsonb_build_object('consultationId',k.id,'status',k.status,'amountCents',k.amount_cents,'priceRule',k.price_rule,
  'subscriber',k.subscriber,'dueDate',k.due_date,'chargeStatus',g.status,
  'paymentUrl',case when k.status='AWAITING_PAYMENT' and g.status='CREATED' then g.payment_url end)
 from private.eva_clinic_paid_consultations k
 left join private.eva_finance_contract_provider_charges g on g.installment_id=k.installment_id
 where k.request_id=p_request_id and k.status in ('AWAITING_PAYMENT','PAID');
$$;
revoke all on function private.eva_clinic_paid_consultation_view(uuid) from public,anon,authenticated,service_role;

-- SECURITY DEFINER (justificativa, as quatro RPCs abaixo): pedidos, contratos, assinaturas, a
-- fila de cobrança e a tabela de preço são privados. As do paciente agem só para quem criou o
-- pedido, dono do contrato, com a prova do BFF (private.eva_patient_contract_holder); o portão
-- e o claim só para service_role (a Edge).

-- Portão da Edge eva-clinic-appointment: grava o nome conferido na LSX e diz se a confirmação
-- precisa de pagamento. Flag OFF: required=false e nada é gravado (comportamento de hoje).
create function public.eva_clinic_paid_consultation_gate(p_request_id uuid,p_specialty_name text default null)
returns jsonb language plpgsql security definer set search_path='' as $$
declare r public.eva_clinic_appointment_requests; v_name text:=left(btrim(regexp_replace(coalesce(p_specialty_name,''),'\s+',' ','g')),160);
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
 return jsonb_build_object('required',true,
  'paid',exists(select 1 from private.eva_clinic_paid_consultations k where k.request_id=r.id and k.status='PAID'),
  'quoted',exists(select 1 from private.eva_clinic_consultation_quotes q where q.request_id=r.id),
  'externalEffects',false);
end; $$;
revoke all on function public.eva_clinic_paid_consultation_gate(uuid,text) from public,anon,authenticated;
grant execute on function public.eva_clinic_paid_consultation_gate(uuid,text) to service_role;

create function public.eva_clinic_paid_consultation_context(p_request_id uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid(); r public.eva_clinic_appointment_requests; q private.eva_clinic_consultation_quotes;
 scope jsonb; contract_id uuid; price jsonb;
begin
 if not coalesce(private.eva_patient_auth_session_allowed(),false) then
  raise exception 'patient_consultation_access_denied' using errcode='42501'; end if;
 select * into r from public.eva_clinic_appointment_requests where id=p_request_id;
 if r.id is null or r.created_by is distinct from uid then
  raise exception 'patient_consultation_access_denied' using errcode='42501'; end if;
 if not coalesce(private.eva_clinic_paid_consultation_enabled(r.empresa_id),false) then
  return jsonb_build_object('enabled',false,'externalEffects',false); end if;
 perform private.eva_clinic_paid_consultation_expire(r.empresa_id);
 select * into q from private.eva_clinic_consultation_quotes where request_id=r.id;
 if q.request_id is null then
  return jsonb_build_object('enabled',true,'quoted',false,'externalEffects',false); end if;
 price:=private.eva_clinic_paid_consultation_price(r.empresa_id,r.beneficiary_client_id,q.specialty_name);
 scope:=private.eva_patient_plan_scope(uid,false);
 contract_id:=private.eva_clinic_paid_consultation_contract((scope->>'empresaId')::uuid,(scope->>'clientId')::uuid);
 return jsonb_build_object('enabled',true,'quoted',true,'specialtyName',q.specialty_name,'priceRule',price->>'rule',
  'label',price->>'label','subscriber',(price->>'subscriber')::boolean,'amountCents',(price->>'amountCents')::bigint,
  'payable',contract_id is not null,'reason',case when contract_id is null then 'REQUIRES_PLAN' end,
  'requestStatus',r.status,'consultation',private.eva_clinic_paid_consultation_view(r.id),'externalEffects',false);
end; $$;
revoke all on function public.eva_clinic_paid_consultation_context(uuid) from public,anon,service_role;
grant execute on function public.eva_clinic_paid_consultation_context(uuid) to authenticated;

create function public.eva_clinic_paid_consultation_request(p_request_id uuid,p_expected_cents bigint,p_idempotency_key text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid(); r public.eva_clinic_appointment_requests; q private.eva_clinic_consultation_quotes;
 c public.eva_finance_contracts; s private.eva_patient_plan_subscriptions; prior public.eva_commands; k private.eva_clinic_paid_consultations;
 scope jsonb; payload jsonb; result jsonb; price jsonb; v_contract uuid; product uuid; command_id uuid:=gen_random_uuid();
 consultation_id uuid:=gen_random_uuid(); installment_id uuid; installment_no integer;
 today date:=(pg_catalog.now() at time zone 'America/Sao_Paulo')::date;
begin
 if not coalesce(private.eva_patient_auth_session_allowed(),false) then
  raise exception 'patient_consultation_access_denied' using errcode='42501'; end if;
 scope:=private.eva_patient_plan_scope(uid,false);
 select * into r from public.eva_clinic_appointment_requests where id=p_request_id for update;
 if r.id is null or r.created_by is distinct from uid or r.empresa_id is distinct from (scope->>'empresaId')::uuid then
  raise exception 'patient_consultation_access_denied' using errcode='42501'; end if;
 if not coalesce(private.eva_clinic_paid_consultation_enabled(r.empresa_id),false) then
  raise exception 'patient_consultation_disabled' using errcode='42501'; end if;
 if p_expected_cents is null or p_expected_cents<=0 or coalesce(p_idempotency_key,'') !~ '^[A-Za-z0-9_-]{16,100}$' then
  raise exception 'patient_consultation_invalid' using errcode='22023'; end if;
 v_contract:=private.eva_clinic_paid_consultation_contract(r.empresa_id,(scope->>'clientId')::uuid);
 if v_contract is null then raise exception 'patient_consultation_requires_plan' using errcode='42501'; end if;
 -- Prova do BFF e dono do contrato (mesma guarda do upgrade).
 c:=private.eva_patient_contract_holder(v_contract);
 if not coalesce(private.eva_patient_principal_mutation_allowed(uid),false) then
  raise exception 'patient_consultation_access_denied' using errcode='42501'; end if;
 select * into c from public.eva_finance_contracts where id=c.id for update;
 product:=(c.commercial_snapshot#>>'{offer,sale_product_id}')::uuid;
 payload:=jsonb_build_object('requestId',r.id,'expectedCents',p_expected_cents);
 select * into prior from public.eva_commands where empresa_id=c.empresa_id and command_type='patient.clinic.consultation.pay' and idempotency_key=p_idempotency_key;
 if prior.id is not null then
  if prior.payload is distinct from payload or prior.actor_user_id is distinct from uid then
   raise exception 'patient_consultation_idempotency_conflict' using errcode='23505'; end if;
  return prior.result||jsonb_build_object('consultation',private.eva_clinic_paid_consultation_view(r.id),'replayed',true);
 end if;
 perform private.eva_clinic_paid_consultation_expire(r.empresa_id);
 select * into k from private.eva_clinic_paid_consultations where request_id=r.id and status in ('AWAITING_PAYMENT','PAID');
 if k.id is not null then
  -- O mesmo pedido de novo (outra aba, resposta perdida): o mesmo PIX, nunca um segundo.
  if k.status='AWAITING_PAYMENT' and k.amount_cents=p_expected_cents then
   return jsonb_build_object('requested',true,'consultationId',k.id,'empresaId',k.empresa_id,'amountCents',k.amount_cents,
    'consultation',private.eva_clinic_paid_consultation_view(r.id),'externalEffects',false,'replayed',true);
  end if;
  raise exception 'patient_consultation_pending' using errcode='42501';
 end if;
 if r.status not in ('AWAITING_PROVIDER_RECHECK','AVAILABILITY_CONFIRMED') then
  raise exception 'patient_consultation_unavailable' using errcode='42501'; end if;
 select * into q from private.eva_clinic_consultation_quotes where request_id=r.id;
 if q.request_id is null then raise exception 'patient_consultation_quote_missing' using errcode='42501'; end if;
 price:=private.eva_clinic_paid_consultation_price(r.empresa_id,r.beneficiary_client_id,q.specialty_name);
 if (price->>'amountCents')::bigint<>p_expected_cents then
  raise exception 'patient_consultation_quote_changed' using errcode='40001'; end if;
 select * into strict s from private.eva_patient_plan_subscriptions where contract_id=c.id for update;
 select 300000+count(*)::integer+1 into installment_no from private.eva_clinic_paid_consultations where contract_id=c.id;
 insert into public.eva_finance_installments(empresa_id,contract_id,installment_number,due_date,amount_cents,status,legacy_source,legacy_id)
 values(c.empresa_id,c.id,installment_no,today,p_expected_cents,'pending','eva_clinic_paid_consultation',consultation_id::text)
 returning id into installment_id;
 result:=jsonb_build_object('requested',true,'consultationId',consultation_id,'empresaId',c.empresa_id,
  'amountCents',p_expected_cents,'priceRule',price->>'rule','subscriber',(price->>'subscriber')::boolean,'externalEffects',false);
 insert into public.eva_commands(id,empresa_id,product_id,command_type,aggregate_type,aggregate_id,idempotency_key,payload,status,required_capability,risk_class,external_effect,reason_code,result,actor_user_id)
 values(command_id,c.empresa_id,product,'patient.clinic.consultation.pay','finance.contract',c.id,p_idempotency_key,payload,
  'EXECUTED','patient.plan.self','HIGH',false,'FINANCE_CONTROL',result,uid);
 insert into private.eva_clinic_paid_consultations(id,empresa_id,product_id,request_id,contract_id,installment_id,beneficiary_client_id,
  specialty_name,price_rule,subscriber,amount_cents,due_date,expires_on,requested_by,request_command_id)
 values(consultation_id,c.empresa_id,product,r.id,c.id,installment_id,r.beneficiary_client_id,q.specialty_name,price->>'rule',
  (price->>'subscriber')::boolean,p_expected_cents,today,today+1,uid,command_id);
 insert into private.eva_finance_contract_provider_charges(empresa_id,contract_id,installment_id,kind,account_ref,external_reference,amount_cents,due_date)
 values(c.empresa_id,c.id,installment_id,'CLINIC_CONSULTATION',s.account_ref,'eva-contract-charge:'||installment_id::text,p_expected_cents,today);
 insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,causation_id,actor_user_id)
 values(c.empresa_id,product,'finance.contract',c.id,'patient.clinic.consultation.requested','FINANCE_CONTROL',
  jsonb_build_object('consultationId',consultation_id,'requestId',r.id,'priceRule',price->>'rule',
   'subscriber',(price->>'subscriber')::boolean,'amountCents',p_expected_cents),command_id,uid);
 return result||jsonb_build_object('consultation',private.eva_clinic_paid_consultation_view(r.id));
end; $$;
revoke all on function public.eva_clinic_paid_consultation_request(uuid,bigint,text) from public,anon,service_role;
grant execute on function public.eva_clinic_paid_consultation_request(uuid,bigint,text) to authenticated;

-- O checkout Edge gera o PIX na hora para quem pediu (service role + prova do BFF). Mesmas
-- regras de lease do upgrade: PENDING faz um POST; UNKNOWN ou lease vencido só consulta (GET).
create function public.eva_clinic_paid_consultation_charge_claim(p_actor_user_id uuid,p_input jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare k private.eva_clinic_paid_consultations; g private.eva_finance_contract_provider_charges; c public.eva_finance_contracts;
 cu public.eva_finance_customers; v_doc text; v_phone text; v_mode text; v_lease uuid:=gen_random_uuid();
begin
 if auth.role() is distinct from 'service_role' or jsonb_typeof(p_input) is distinct from 'object'
  or not coalesce(private.eva_patient_plan_native_actor(p_actor_user_id,p_input),false)
  or coalesce(p_input->>'consultationId','') !~ '^[0-9a-f-]{36}$' or coalesce(p_input->>'accountRef','') !~ '^[^[:space:][:cntrl:]]{1,255}$' then
  raise exception 'patient_consultation_access_denied' using errcode='42501'; end if;
 select * into k from private.eva_clinic_paid_consultations where id=(p_input->>'consultationId')::uuid for update;
 select * into c from public.eva_finance_contracts where id=k.contract_id;
 if k.id is null or k.requested_by is distinct from p_actor_user_id
  or not exists(select 1 from public.eva_client_auth_links l where l.empresa_id=c.empresa_id and l.client_id=c.source_lead_id
   and l.user_id=p_actor_user_id and l.status='ACTIVE') then
  raise exception 'patient_consultation_access_denied' using errcode='42501'; end if;
 select * into g from private.eva_finance_contract_provider_charges where installment_id=k.installment_id for update;
 if g.id is null or g.account_ref is distinct from p_input->>'accountRef' then
  raise exception 'patient_consultation_access_denied' using errcode='42501'; end if;
 if g.status='CREATED' then
  return jsonb_build_object('status','CREATED','consultationId',k.id,'paymentUrl',g.payment_url,'paymentId',g.provider_payment_id,'externalEffects',false); end if;
 if k.status<>'AWAITING_PAYMENT' then
  return jsonb_build_object('status',k.status,'consultationId',k.id,'externalEffects',false); end if;
 if p_input->>'readOnly'='true' then
  return jsonb_build_object('status',case g.status when 'DISPATCHING' then 'IN_PROGRESS' when 'PENDING' then 'IN_PROGRESS' else g.status end,
   'consultationId',k.id,'externalEffects',false); end if;
 if g.status='REVIEW' or g.attempts>=10 then
  return jsonb_build_object('status','REVIEW','consultationId',k.id,'externalEffects',false); end if;
 if g.status='DISPATCHING' and g.lease_until>=now() then
  return jsonb_build_object('status','IN_PROGRESS','consultationId',k.id,'externalEffects',false); end if;
 select * into cu from public.eva_finance_customers where id=c.customer_id and empresa_id=c.empresa_id;
 v_doc:=regexp_replace(coalesce(cu.document,''),'[^0-9]','','g');
 v_phone:=private.eva_patient_plan_holder_phone(c.id);
 if cu.id is null or nullif(btrim(cu.legal_name),'') is null or v_doc !~ '^([0-9]{11}|[0-9]{14})$' or v_phone is null then
  update private.eva_finance_contract_provider_charges set status='REVIEW',mode=null,lease_id=null,lease_until=null,
   last_error_code='customer_identity_incomplete',updated_at=now() where id=g.id;
  return jsonb_build_object('status','REVIEW','consultationId',k.id,'externalEffects',false);
 end if;
 v_mode:=case when g.status='PENDING' then 'DISPATCH' else 'RECONCILE' end;
 update private.eva_finance_contract_provider_charges set status='DISPATCHING',mode=v_mode,lease_id=v_lease,
  lease_until=now()+interval '5 minutes',attempts=attempts+1,updated_at=now() where id=g.id;
 return jsonb_build_object('status',v_mode,'consultationId',k.id,'externalEffects',false,'task',jsonb_build_object('taskId',g.id,'leaseId',v_lease,
  'mode',v_mode,'kind',g.kind,'installmentId',g.installment_id,'externalReference',g.external_reference,'amountCents',g.amount_cents,
  'dueDate',g.due_date,'customer',jsonb_build_object('legalName',btrim(cu.legal_name),'document',v_doc,'phone',v_phone)));
end; $$;
revoke all on function public.eva_clinic_paid_consultation_charge_claim(uuid,jsonb) from public,anon,authenticated;
grant execute on function public.eva_clinic_paid_consultation_charge_claim(uuid,jsonb) to service_role;

-- ── Pago e recusado ─────────────────────────────────────────────────────────────────────────
create function private.eva_clinic_paid_consultation_review(p_id uuid,p_reason text,p_issue text)
returns void language plpgsql security invoker set search_path='' as $$
declare k private.eva_clinic_paid_consultations;
begin
 update private.eva_clinic_paid_consultations set status='REVIEW',review_reason=p_reason,closed_at=coalesce(closed_at,now()),updated_at=now()
  where id=p_id returning * into k;
 if k.id is null then return; end if;
 insert into public.eva_data_quality_issues(empresa_id,product_id,entity_type,entity_id,issue_code,severity,evidence)
 values(k.empresa_id,k.product_id,'patient.clinic.consultation',k.id,p_issue,'ERROR',
  jsonb_build_object('requestId',k.request_id,'contractId',k.contract_id,'installmentId',k.installment_id,'amountCents',k.amount_cents,'reason',p_reason))
 on conflict(empresa_id,entity_type,entity_id,issue_code,status) do nothing;
end; $$;
revoke all on function private.eva_clinic_paid_consultation_review(uuid,text,text) from public,anon,authenticated,service_role;

-- SECURITY DEFINER: disparado pelo lançamento do recebível (service role) e precisa gravar
-- registros privados que nenhum papel da API alcança. Erro aqui nunca desfaz o recebível.
create function private.eva_clinic_paid_consultation_paid()
returns trigger language plpgsql security definer set search_path='' as $$
declare k private.eva_clinic_paid_consultations;
begin
 select * into k from private.eva_clinic_paid_consultations where installment_id=new.id for update;
 if k.id is null or k.status='PAID' then return new; end if;
 if k.status='AWAITING_PAYMENT' and exists(select 1 from public.eva_clinic_appointment_requests r
   where r.id=k.request_id and r.status not in ('REJECTED')) then
  update private.eva_clinic_paid_consultations set status='PAID',paid_at=now(),updated_at=now() where id=k.id;
  insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload)
  values(k.empresa_id,k.product_id,'finance.contract',k.contract_id,'patient.clinic.consultation.paid','FINANCE_CONTROL',
   jsonb_build_object('consultationId',k.id,'requestId',k.request_id,'amountCents',k.amount_cents));
 else
  perform private.eva_clinic_paid_consultation_review(k.id,
   case when k.status='AWAITING_PAYMENT' then 'paid_request_rejected' else 'paid_after_close' end,
   'clinic_paid_consultation_refund_required');
 end if;
 return new;
exception when others then
 if left(sqlstate,2) in ('40','53','54','55','57','58','XX') then raise; end if;
 return new;
end; $$;
revoke all on function private.eva_clinic_paid_consultation_paid() from public,anon,authenticated,service_role;
create trigger eva_clinic_paid_consultation_paid after update of status on public.eva_finance_installments
 for each row when (new.legacy_source='eva_clinic_paid_consultation' and new.status='paid' and old.status is distinct from 'paid')
 execute function private.eva_clinic_paid_consultation_paid();

-- SECURITY DEFINER: disparado pela Edge (service role) ao gravar o resultado da LSX.
create function private.eva_clinic_paid_consultation_rejected()
returns trigger language plpgsql security definer set search_path='' as $$
declare k private.eva_clinic_paid_consultations;
begin
 for k in select * from private.eva_clinic_paid_consultations where request_id=new.id and status in ('PAID','AWAITING_PAYMENT') for update loop
  if k.status='PAID' then
   perform private.eva_clinic_paid_consultation_review(k.id,'paid_request_rejected','clinic_paid_consultation_refund_required');
  else
   update public.eva_finance_installments set status='cancelled',updated_at=now() where id=k.installment_id and status in ('pending','overdue');
   update private.eva_finance_contract_provider_charges set status='REVIEW',mode=null,lease_id=null,lease_until=null,
    last_error_code='clinic_consultation_rejected',updated_at=now() where installment_id=k.installment_id and status='PENDING';
   update private.eva_clinic_paid_consultations set status='EXPIRED',closed_at=now(),updated_at=now() where id=k.id;
  end if;
 end loop;
 return new;
end; $$;
revoke all on function private.eva_clinic_paid_consultation_rejected() from public,anon,authenticated,service_role;
create trigger eva_clinic_paid_consultation_rejected after update of status on public.eva_clinic_appointment_requests
 for each row when (new.status='REJECTED' and old.status is distinct from 'REJECTED')
 execute function private.eva_clinic_paid_consultation_rejected();

-- ── A parcela avulsa da consulta não é mensalidade ─────────────────────────────────────────
create function private.eva_clinic_consulta_paga_patch(p_target regprocedure,p_old text,p_new text)
returns void language plpgsql set search_path='' as $$
declare b pg_catalog.pg_proc; a pg_catalog.pg_proc; d text;
begin
 select * into strict b from pg_catalog.pg_proc where oid=p_target;
 d:=pg_catalog.pg_get_functiondef(p_target);
 if length(p_old)=0 or (length(d)-length(replace(d,p_old,'')))/length(p_old)<>1 then
  raise exception 'clinic_consulta_paga_patch_mismatch: %',p_target; end if;
 execute replace(d,p_old,p_new);
 select * into strict a from pg_catalog.pg_proc where oid=p_target;
 if a.oid is distinct from b.oid or a.proowner is distinct from b.proowner
 or a.proacl is distinct from b.proacl or a.prosecdef is distinct from b.prosecdef
 or a.proconfig is distinct from b.proconfig or a.provolatile is distinct from b.provolatile then
  raise exception 'clinic_consulta_paga_security_changed: %',p_target; end if;
end; $$;
revoke all on function private.eva_clinic_consulta_paga_patch(regprocedure,text,text) from public,anon,authenticated,service_role;

select private.eva_clinic_consulta_paga_patch('public.eva_client_status_resolve(uuid,uuid)',
 $old$i.legacy_source is distinct from 'eva_patient_plan_upgrade'$old$,
 $new$i.legacy_source is distinct from 'eva_patient_plan_upgrade' and i.legacy_source is distinct from 'eva_clinic_paid_consultation'$new$);
select private.eva_clinic_consulta_paga_patch('public.eva_billing_dunning_plan(uuid,timestamp with time zone)',
 $old$i.legacy_source is distinct from 'eva_patient_plan_upgrade'$old$,
 $new$i.legacy_source is distinct from 'eva_patient_plan_upgrade' and i.legacy_source is distinct from 'eva_clinic_paid_consultation'$new$);
select private.eva_clinic_consulta_paga_patch('private.eva_billing_suspension_date(uuid,date,private.eva_billing_dunning_settings)',
 $old$o.legacy_source is distinct from 'eva_patient_plan_upgrade'$old$,
 $new$o.legacy_source is distinct from 'eva_patient_plan_upgrade' and o.legacy_source is distinct from 'eva_clinic_paid_consultation'$new$);
select private.eva_clinic_consulta_paga_patch('public.eva_diretoria_atencao(uuid)',
 $old$i.legacy_source is distinct from 'eva_patient_plan_upgrade'$old$,
 $new$i.legacy_source is distinct from 'eva_patient_plan_upgrade' and i.legacy_source is distinct from 'eva_clinic_paid_consultation'$new$);
select private.eva_clinic_consulta_paga_patch('private.eva_patient_plan_financial_state_base(uuid,uuid,uuid)',
 $old$n.legacy_source is distinct from 'eva_patient_plan_upgrade'$old$,
 $new$n.legacy_source is distinct from 'eva_patient_plan_upgrade' and n.legacy_source is distinct from 'eva_clinic_paid_consultation'$new$);
select private.eva_clinic_consulta_paga_patch('public.eva_patient_plan_financial_context()',
 $old$n.legacy_source is distinct from 'eva_patient_plan_upgrade'$old$,
 $new$n.legacy_source is distinct from 'eva_patient_plan_upgrade' and n.legacy_source is distinct from 'eva_clinic_paid_consultation'$new$);
-- O PIX da consulta vai para o telefone do titular, como o do upgrade.
select private.eva_clinic_consulta_paga_patch('public.eva_finance_contract_provider_claim(uuid,uuid,text,integer)',
 $old$g.kind='PLAN_UPGRADE'$old$,
 $new$g.kind in ('PLAN_UPGRADE','CLINIC_CONSULTATION')$new$);

drop function private.eva_clinic_consulta_paga_patch(regprocedure,text,text);

commit;
