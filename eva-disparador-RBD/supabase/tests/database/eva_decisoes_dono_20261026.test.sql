-- Synthetic database contract only: no patient, provider, or production data.
-- Decisões do dono de 26/10 que já estavam no código e ficam travadas aqui.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

-- Item 2: CANCELADO perde o acesso na hora.
select is((select lsx_active from private.eva_client_status_lsx_map where status='CANCELADO'),false,
  'CANCELADO is inactive in LSX');
select is((select lsx_active from private.eva_client_status_lsx_map where status='SUSPENSO'),false,
  'SUSPENSO is inactive in LSX');
select ok(position('c.cancelled_at is not null' in pg_get_functiondef(
    'private.eva_patient_plan_financial_state_base(uuid,uuid,uuid)'::regprocedure))>0
  and position('access_until' in pg_get_functiondef(
    'private.eva_patient_plan_financial_state_base(uuid,uuid,uuid)'::regprocedure))=0,
  'a cancelled individual contract is CANCELADO at once, not at the end of the paid cycle');

-- Item 3: cortesia de 30 dias, só conferida e mantida.
select ok(pg_get_function_arguments('public.eva_clinic_courtesy_set(uuid,uuid[],boolean,text,integer)'::regprocedure)
  like '%p_days integer DEFAULT 30%','the Diretoria courtesy defaults to 30 days');

-- Item 4: nota fiscal na entrada do dinheiro (#865). Só CORTESIA, DEGUSTACAO e DEPENDENTE ficam
-- de fora; INADIMPLENTE, SUSPENSO e CANCELADO recebem a nota do que pagaram.
select ok(pg_get_functiondef('private.eva_nfse_payer_eligible(uuid,uuid)'::regprocedure)
  like '%not in (''CORTESIA'', ''DEGUSTACAO'', ''DEPENDENTE'')%'
  and pg_get_functiondef('private.eva_nfse_payer_eligible(uuid,uuid)'::regprocedure) not like '%INADIMPLENTE%'
  and pg_get_functiondef('private.eva_nfse_payer_eligible(uuid,uuid)'::regprocedure) not like '%SUSPENSO%',
  'NFS-e eligibility excludes only the non-paying statuses');
select ok(position('eva_nfse_payer_eligible' in pg_get_functiondef('public.eva_nfse_sweep(integer)'::regprocedure))>0,
  'the NFS-e sweep uses that eligibility');

-- Carência do inadimplente: 10 dias (confirmado pelo dono em 26/10, sem mudança de código).
select is((select column_default from information_schema.columns where table_schema='private'
  and table_name='eva_client_status_settings' and column_name='suspension_grace_days'),'10','the grace period defaults to 10 days');

select is(private.eva_client_status_grace_days(gen_random_uuid()),10,'a company without settings uses 10 days');

select * from finish();
rollback;
