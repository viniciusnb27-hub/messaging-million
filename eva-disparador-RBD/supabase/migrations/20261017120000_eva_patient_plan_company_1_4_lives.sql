-- Empresa 1 a 4 vidas no portal do paciente (Éden v2, D2/D6; dono 2026-10-16).
-- R$39,90 por vida/mês, só pronto atendimento, cobrança no CNPJ da empresa.
-- Quem compra entra com o próprio CPF e é a vida 1; os outros CPFs usam as
-- vagas que já existem para dependentes. Na LSX cada vida é um Individual
-- (plano 203) sem titular. Documentos da empresa ficam pendentes no pedido de
-- empresa existente (private.eva_patient_company_requests) e não bloqueiam o PIX.
-- Forward-only: nenhuma oferta, contrato ou cobrança existente é alterada.
begin;

alter table private.eva_patient_plan_offer_terms
 drop constraint eva_patient_plan_offer_terms_plan_code_check,
 drop constraint eva_patient_plan_offer_terms_price_capacity_check,
 drop constraint eva_patient_plan_offer_terms_provider_catalog_check;
alter table private.eva_patient_plan_offer_terms
 add constraint eva_patient_plan_offer_terms_plan_code_check check(
  plan_code in ('INDIVIDUAL','DUAL','FAMILY','COMPANY_1','COMPANY_2','COMPANY_3','COMPANY_4')),
 add constraint eva_patient_plan_offer_terms_price_capacity_check check(
  (plan_code='INDIVIDUAL' and amount_cents=3990 and total_lives=1)
  or (plan_code='DUAL' and amount_cents=5990 and total_lives=2)
  or (plan_code='FAMILY' and amount_cents=9990 and total_lives=4)
  or (plan_code='FAMILY' and amount_cents=8990 and total_lives=3)
  or (plan_code='COMPANY_1' and amount_cents=3990 and total_lives=1)
  or (plan_code='COMPANY_2' and amount_cents=7980 and total_lives=2)
  or (plan_code='COMPANY_3' and amount_cents=11970 and total_lives=3)
  or (plan_code='COMPANY_4' and amount_cents=15960 and total_lives=4)),
 add constraint eva_patient_plan_offer_terms_provider_catalog_check check(
  (catalog_version is null and provider_plan_id is null and binding_command_id is null)
  or (catalog_version is not null and catalog_version='mobimedical-20261007-v2'
   and provider_plan_id is not null and binding_command_id is not null and
   ((plan_code='INDIVIDUAL' and amount_cents=3990 and total_lives=1 and provider_plan_id=203)
    or (plan_code='DUAL' and amount_cents=5990 and total_lives=2 and provider_plan_id=204)
    or (plan_code='FAMILY' and amount_cents=8990 and total_lives=3 and provider_plan_id=206)
    or (plan_code='COMPANY_1' and amount_cents=3990 and total_lives=1 and provider_plan_id=203)
    or (plan_code='COMPANY_2' and amount_cents=7980 and total_lives=2 and provider_plan_id=203)
    or (plan_code='COMPANY_3' and amount_cents=11970 and total_lives=3 and provider_plan_id=203)
    or (plan_code='COMPANY_4' and amount_cents=15960 and total_lives=4 and provider_plan_id=203))));

-- {"cnpj":"<14 digits>","name":"<razão social>"}; nothing else is accepted.
-- Alphanumeric CNPJ stays out until the Asaas customer match supports it.
create function private.eva_patient_plan_company_input_valid(p_company jsonb)
returns boolean language sql immutable set search_path='' as $$
 select coalesce(jsonb_typeof(p_company)='object'
  and (select count(*) from jsonb_object_keys(p_company))=2
  and p_company ?& array['cnpj','name']
  and jsonb_typeof(p_company->'cnpj')='string' and jsonb_typeof(p_company->'name')='string'
  and (p_company->>'cnpj') ~ '^[0-9]{14}$' and private.eva_patient_company_cnpj_valid(p_company->>'cnpj')
  and length(btrim(p_company->>'name')) between 3 and 180 and (p_company->>'name') !~ '[[:cntrl:]]',false);
$$;
revoke all on function private.eva_patient_plan_company_input_valid(jsonb) from public,anon,authenticated,service_role;

-- Part of the prepare idempotency payload: a new CNPJ or name is a new request.
create function private.eva_patient_plan_company_request(p_input jsonb)
returns jsonb language sql immutable set search_path='' as $$
 select case when p_input ? 'company' then jsonb_build_object('companyCnpj',p_input#>>'{company,cnpj}',
  'companyName',btrim(p_input#>>'{company,name}')) else '{}'::jsonb end;
$$;
revoke all on function private.eva_patient_plan_company_request(jsonb) from public,anon,authenticated,service_role;

-- Records the pending company documents on the existing company request and
-- returns the contract snapshot fields. Non-company plans get '{}'.
create function private.eva_patient_plan_company_register(p_user uuid,p_input jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare r private.eva_patient_company_requests; inserted boolean:=false;
begin
 if not(p_input ? 'company') then return '{}'::jsonb; end if;
 if not private.eva_patient_plan_company_input_valid(p_input->'company') then
  raise exception 'patient_plan_invalid_selection' using errcode='22023'; end if;
 select * into r from private.eva_patient_company_requests
  where user_id=p_user and cnpj_digits=p_input#>>'{company,cnpj}' for update;
 if r.id is null then
  insert into private.eva_patient_company_requests(user_id,cnpj_digits,declared_company)
   values(p_user,p_input#>>'{company,cnpj}',jsonb_build_object('companyName',btrim(p_input#>>'{company,name}'),
    'tradeName',null,'address',null,'municipality',null,'uf',null,'cep',null,'dataSource','USER_SUPPLIED_REFERENCE'))
   returning * into r;
  inserted:=true;
 end if;
 insert into private.eva_patient_company_request_events(request_id,actor_user_id,event_type)
  values(r.id,p_user,case when inserted then 'SUBMITTED' else 'SUBMISSION_REPLAYED' end);
 return jsonb_build_object('payerKind','company','companyCnpj',r.cnpj_digits,
  'companyName',btrim(p_input#>>'{company,name}'),'companyRequestId',r.id);
end; $$;
revoke all on function private.eva_patient_plan_company_register(uuid,jsonb) from public,anon,authenticated,service_role;

-- Migration-only exact-fragment patching (same contract as
-- 20261011032236): each fragment must occur exactly once in the deployed
-- definition and OID, owner, grants and security attributes must not change.
create function private.eva_patient_plan_company_patch(p_target regprocedure,p_old text,p_new text)
returns void language plpgsql set search_path='' as $$
declare b pg_catalog.pg_proc; a pg_catalog.pg_proc; d text;
begin
 select * into strict b from pg_catalog.pg_proc where oid=p_target;
 d:=pg_catalog.pg_get_functiondef(p_target);
 if length(p_old)=0 or (length(d)-length(replace(d,p_old,'')))/length(p_old)<>1 then
  raise exception 'patient_plan_company_definition_mismatch: %',p_target; end if;
 execute replace(d,p_old,p_new);
 select * into strict a from pg_catalog.pg_proc where oid=p_target;
 if a.oid is distinct from b.oid or a.proowner is distinct from b.proowner
 or a.proacl is distinct from b.proacl or a.prosecdef is distinct from b.prosecdef
 or a.proconfig is distinct from b.proconfig or a.provolatile is distinct from b.provolatile then
  raise exception 'patient_plan_company_security_changed: %',p_target; end if;
end; $$;
revoke all on function private.eva_patient_plan_company_patch(regprocedure,text,text) from public,anon,authenticated,service_role;

-- Catalog approval: the four company offers bind to LSX Individual 203.
select private.eva_patient_plan_company_patch('public.eva_finance_approve_patient_plan_offer(uuid,uuid,uuid,uuid,text,text,text,timestamptz,timestamptz,text,text)',
 $old$capacity:=case p_plan_code when 'INDIVIDUAL' then 1 when 'DUAL' then 2 when 'FAMILY' then 3 end;$old$,
 $new$capacity:=case p_plan_code when 'INDIVIDUAL' then 1 when 'DUAL' then 2 when 'FAMILY' then 3
  when 'COMPANY_1' then 1 when 'COMPANY_2' then 2 when 'COMPANY_3' then 3 when 'COMPANY_4' then 4 end;$new$);
select private.eva_patient_plan_company_patch('public.eva_finance_approve_patient_plan_offer(uuid,uuid,uuid,uuid,text,text,text,timestamptz,timestamptz,text,text)',
 $old$expected:=case p_plan_code when 'INDIVIDUAL' then 3990 when 'DUAL' then 5990 when 'FAMILY' then 8990 end;$old$,
 $new$expected:=case p_plan_code when 'INDIVIDUAL' then 3990 when 'DUAL' then 5990 when 'FAMILY' then 8990
  when 'COMPANY_1' then 3990 when 'COMPANY_2' then 7980 when 'COMPANY_3' then 11970 when 'COMPANY_4' then 15960 end;$new$);
select private.eva_patient_plan_company_patch('public.eva_finance_approve_patient_plan_offer(uuid,uuid,uuid,uuid,text,text,text,timestamptz,timestamptz,text,text)',
 $old$provider_id:=case p_plan_code when 'INDIVIDUAL' then 203 when 'DUAL' then 204 when 'FAMILY' then 206 end;$old$,
 $new$provider_id:=case p_plan_code when 'INDIVIDUAL' then 203 when 'DUAL' then 204 when 'FAMILY' then 206
  when 'COMPANY_1' then 203 when 'COMPANY_2' then 203 when 'COMPANY_3' then 203 when 'COMPANY_4' then 203 end;$new$);
select private.eva_patient_plan_company_patch('public.eva_finance_approve_patient_plan_offer(uuid,uuid,uuid,uuid,text,text,text,timestamptz,timestamptz,text,text)',
 $old$when 'FAMILY' then 'pa_familiar' end)$old$,
 $new$when 'FAMILY' then 'pa_familiar' when 'COMPANY_1' then 'pa_empresa_1' when 'COMPANY_2' then 'pa_empresa_2'
  when 'COMPANY_3' then 'pa_empresa_3' when 'COMPANY_4' then 'pa_empresa_4' end)$new$);

-- Prepare: company plans require {"company":{cnpj,name}}; other plans refuse it.
select private.eva_patient_plan_company_patch('public.eva_patient_plan_prepare(jsonb)',
 $old$p_input-array['plan_code','dependent_cpfs','idempotency_key']<>'{}'::jsonb
 or coalesce(p_input->>'plan_code','') not in ('INDIVIDUAL','DUAL','FAMILY')$old$,
 $new$p_input-array['plan_code','dependent_cpfs','idempotency_key','company']<>'{}'::jsonb
 or coalesce(p_input->>'plan_code','') not in ('INDIVIDUAL','DUAL','FAMILY','COMPANY_1','COMPANY_2','COMPANY_3','COMPANY_4')
 or (left(coalesce(p_input->>'plan_code',''),8)='COMPANY_') is distinct from (p_input ? 'company')
 or (p_input ? 'company' and not private.eva_patient_plan_company_input_valid(p_input->'company'))$new$);
select private.eva_patient_plan_company_patch('public.eva_patient_plan_prepare(jsonb)',
 $old$perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('patient-plan-purchase:'||uid::text,0));$old$,
 $new$request:=request||private.eva_patient_plan_company_request(p_input);
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('patient-plan-purchase:'||uid::text,0));$new$);
select private.eva_patient_plan_company_patch('public.eva_patient_plan_prepare(jsonb)',
 $old$or contract.commercial_snapshot#>'{patientPlan,dependentFingerprints}' is distinct from to_jsonb(fingerprints) then$old$,
 $new$or contract.commercial_snapshot#>'{patientPlan,dependentFingerprints}' is distinct from to_jsonb(fingerprints)
    or contract.commercial_snapshot#>>'{patientPlan,companyCnpj}' is distinct from p_input#>>'{company,cnpj}' then$new$);
select private.eva_patient_plan_company_patch('public.eva_patient_plan_prepare(jsonb)',
 $old$select * into customer from public.eva_finance_customers where empresa_id=t.empresa_id and document=ip.cpf_digits for update;
 if found and (customer.source_lead_id is distinct from (scope->>'clientId')::uuid or customer.status is distinct from 'active') then$old$,
 $new$select * into customer from public.eva_finance_customers where empresa_id=t.empresa_id
  and document=coalesce(p_input#>>'{company,cnpj}',ip.cpf_digits) for update;
 if found and (customer.source_lead_id is distinct from (scope->>'clientId')::uuid or customer.status is distinct from 'active'
  or (p_input ? 'company' and customer.person_kind is distinct from 'company')) then$new$);
select private.eva_patient_plan_company_patch('public.eva_patient_plan_prepare(jsonb)',
 $old$values(t.empresa_id,'person',ip.display_name,ip.cpf_digits,ip.email,ip.phone,(scope->>'clientId')::uuid,'eva_patient_plan',uid::text) returning * into customer;$old$,
 $new$values(t.empresa_id,case when p_input ? 'company' then 'company' else 'person' end,
    coalesce(btrim(p_input#>>'{company,name}'),ip.display_name),coalesce(p_input#>>'{company,cnpj}',ip.cpf_digits),
    ip.email,ip.phone,(scope->>'clientId')::uuid,'eva_patient_plan',
    case when p_input ? 'company' then 'company:'||(p_input#>>'{company,cnpj}') else uid::text end) returning * into customer;$new$);
select private.eva_patient_plan_company_patch('public.eva_patient_plan_prepare(jsonb)',
 $old$'consent','native-patient-portal-plan-v1'));$old$,
 $new$'consent','native-patient-portal-plan-v1')||private.eva_patient_plan_company_register(uid,p_input));$new$);

-- Checkout: a company contract is billed to its CNPJ customer, never to a CPF.
select private.eva_patient_plan_company_patch('public.eva_patient_plan_checkout_command(uuid,text,jsonb)',
 $old$or customer.document is distinct from private.eva_patient_identity_cpf(p_actor_user_id)$old$,
 $new$or customer.document is distinct from (case when coalesce(c.commercial_snapshot#>>'{patientPlan,payerKind}','person')='company'
   then c.commercial_snapshot#>>'{patientPlan,companyCnpj}' else private.eva_patient_identity_cpf(p_actor_user_id) end)
 or (coalesce(c.commercial_snapshot#>>'{patientPlan,payerKind}','person')='company') is distinct from (customer.person_kind='company')$new$);

-- LSX: every company life is its own Individual (203) holder, not a dependent.
select private.eva_patient_plan_company_patch('private.eva_patient_plan_financial_state(uuid,uuid,uuid)',
 $old$if c.source_lead_id<>p_client_id then role:='dependent'; end if;$old$,
 $new$if c.source_lead_id<>p_client_id and coalesce(c.commercial_snapshot#>>'{patientPlan,payerKind}','person')<>'company' then role:='dependent'; end if;$new$);

drop function private.eva_patient_plan_company_patch(regprocedure,text,text);

notify pgrst,'reload schema';
commit;
