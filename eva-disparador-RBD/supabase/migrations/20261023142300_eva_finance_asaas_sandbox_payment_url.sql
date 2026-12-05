-- Homologation runs Asaas in sandbox (EVA_ASAAS_ENVIRONMENT=sandbox). Sandbox
-- payment links live on https://sandbox.asaas.com/, which every payment-URL
-- rule rejected, so checkout and the Asaas worker could not run there.
--
-- A sandbox link is now valid only for an Asaas account_ref that the database
-- owner registered in private.eva_finance_asaas_sandbox_accounts. Production
-- registers none, so it keeps accepting only https://(www.)asaas.com/.
-- No API role can read or write the registry.
--
-- The four RPCs are patched by exact fragment (pattern of 20261011032236):
-- OID, owner, grants and security attributes stay the same, and an
-- unexpected deployed definition fails closed. The two table CHECKs become a
-- shape check plus a trigger that applies the same account rule.
begin;

create table private.eva_finance_asaas_sandbox_accounts (
  account_ref text primary key check (account_ref ~ '^[^[:space:][:cntrl:]]{1,255}$'),
  created_at timestamptz not null default now()
);
alter table private.eva_finance_asaas_sandbox_accounts enable row level security;
revoke all on table private.eva_finance_asaas_sandbox_accounts from public,anon,authenticated,service_role;

-- Invoker: callers are the SECURITY DEFINER finance RPCs and the guard below.
create function private.eva_finance_asaas_payment_url_valid(p_url text,p_account_ref text)
returns boolean language sql stable set search_path='' as $$
 select coalesce(p_url,'') ~ '^https://(www\.)?asaas\.com/[^[:space:][:cntrl:]#]*$'
  or (coalesce(p_url,'') ~ '^https://sandbox\.asaas\.com/[^[:space:][:cntrl:]#]*$'
   and exists(select 1 from private.eva_finance_asaas_sandbox_accounts s where s.account_ref=p_account_ref));
$$;
revoke all on function private.eva_finance_asaas_payment_url_valid(text,text) from public,anon,authenticated,service_role;

create function private.eva_finance_asaas_payment_url_guard()
returns trigger language plpgsql set search_path='' as $$
begin
 if new.payment_url is not null and not private.eva_finance_asaas_payment_url_valid(new.payment_url,new.account_ref) then
  raise exception 'asaas_payment_url_invalid' using errcode='23514'; end if;
 return new;
end; $$;
revoke all on function private.eva_finance_asaas_payment_url_guard() from public,anon,authenticated,service_role;

alter table private.eva_patient_plan_subscription_periods
 add constraint eva_patient_plan_subscription_periods_payment_url_shape check (payment_url is null
  or payment_url ~ '^https://((www\.)?|sandbox\.)asaas\.com/[^[:space:][:cntrl:]#]*$');
alter table private.eva_patient_plan_subscription_periods drop constraint eva_patient_plan_subscription_periods_payment_url_check;
create trigger eva_patient_plan_subscription_periods_payment_url_guard
 before insert or update of payment_url,account_ref on private.eva_patient_plan_subscription_periods
 for each row execute function private.eva_finance_asaas_payment_url_guard();

alter table private.eva_finance_contract_provider_charges
 add constraint eva_finance_contract_provider_charges_payment_url_shape check (payment_url is null
  or payment_url ~ '^https://((www\.)?|sandbox\.)asaas\.com/[^[:space:][:cntrl:]#]*$');
alter table private.eva_finance_contract_provider_charges drop constraint eva_finance_contract_provider_charges_payment_url_check;
create trigger eva_finance_contract_provider_charges_payment_url_guard
 before insert or update of payment_url,account_ref on private.eva_finance_contract_provider_charges
 for each row execute function private.eva_finance_asaas_payment_url_guard();

create function private.eva_finance_asaas_sandbox_patch(p_target regprocedure,p_old text,p_new text)
returns void language plpgsql set search_path='' as $$
declare b pg_catalog.pg_proc; a pg_catalog.pg_proc; d text;
begin
 select * into strict b from pg_catalog.pg_proc where oid=p_target;
 d:=pg_catalog.pg_get_functiondef(p_target);
 if length(p_old)=0 or (length(d)-length(replace(d,p_old,'')))/length(p_old)<>1 then
  raise exception 'asaas_sandbox_definition_mismatch: %',p_target; end if;
 execute replace(d,p_old,p_new);
 select * into strict a from pg_catalog.pg_proc where oid=p_target;
 if a.oid is distinct from b.oid or a.proowner is distinct from b.proowner
 or a.proacl is distinct from b.proacl or a.prosecdef is distinct from b.prosecdef
 or a.proconfig is distinct from b.proconfig or a.provolatile is distinct from b.provolatile then
  raise exception 'asaas_sandbox_security_changed: %',p_target; end if;
end; $$;
revoke all on function private.eva_finance_asaas_sandbox_patch(regprocedure,text,text) from public,anon,authenticated,service_role;

select private.eva_finance_asaas_sandbox_patch('public.eva_patient_plan_checkout_command(uuid,text,jsonb)',
 $old$or coalesce(p_input->>'paymentUrl','') !~ '^https://(www\.)?asaas\.com/[^[:space:][:cntrl:]#]*$'$old$,
 $new$or not private.eva_finance_asaas_payment_url_valid(p_input->>'paymentUrl',p_input->>'accountRef')$new$);
select private.eva_finance_asaas_sandbox_patch('public.eva_patient_plan_subscription_command(uuid,text,jsonb)',
 $old$coalesce(first_payment->>'invoiceUrl','') !~ '^https://(www\.)?asaas\.com/[^[:space:][:cntrl:]#]*$'$old$,
 $new$not private.eva_finance_asaas_payment_url_valid(first_payment->>'invoiceUrl',p_input->>'accountRef')$new$);
select private.eva_finance_asaas_sandbox_patch('public.eva_finance_asaas_event_receive(uuid,text,jsonb)',
 $old$or coalesce(p_event->>'paymentUrl','') !~ '^https://(www\.)?asaas\.com/[^[:space:][:cntrl:]#]*$'$old$,
 $new$or not private.eva_finance_asaas_payment_url_valid(p_event->>'paymentUrl',p_account_ref)$new$);
select private.eva_finance_asaas_sandbox_patch('public.eva_finance_contract_provider_charge_finish(uuid,uuid,text,jsonb,text)',
 $old$or coalesce(p_receipt->>'paymentUrl','') !~ '^https://(www\.)?asaas\.com/[^[:space:][:cntrl:]#]*$'$old$,
 $new$or not private.eva_finance_asaas_payment_url_valid(p_receipt->>'paymentUrl',g.account_ref)$new$);

drop function private.eva_finance_asaas_sandbox_patch(regprocedure,text,text);

commit;
