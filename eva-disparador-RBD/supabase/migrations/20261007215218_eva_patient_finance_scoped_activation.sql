-- Restrict the opt-in MobiMedical worker before it claims or locks any inbox row.
-- Keep Finance V11's existing public function/OID, posting body and legacy call.
-- The Edge resolves accountRef from the singleton production server connection;
-- neither an HTTP body nor a webhook payload establishes tenant/product scope.
-- This migration does not activate billing, providers, credentials or a timer.
begin;

create function private.eva_finance_asaas_worker_scope()
returns jsonb language plpgsql stable set search_path='' as $$
declare raw_scope text:=current_setting('eva.asaas_inbox_scope',true); scope jsonb;
begin
 -- PostgreSQL represents a previously unset custom GUC as '' after SET LOCAL
 -- is restored. Only missing/empty means the explicit legacy unscoped path.
 if raw_scope is null or raw_scope='' then return null; end if;
 if octet_length(raw_scope)>2048 then
  raise exception 'asaas_inbox_scope_denied' using errcode='42501'; end if;
 begin scope:=raw_scope::jsonb;
 exception when invalid_text_representation then
  raise exception 'asaas_inbox_scope_denied' using errcode='42501'; end;
 if jsonb_typeof(scope) is distinct from 'object' then
  raise exception 'asaas_inbox_scope_denied' using errcode='42501'; end if;
 if (select count(*) from jsonb_object_keys(scope))<>3
  or jsonb_typeof(scope->'empresaId') is distinct from 'string'
  or jsonb_typeof(scope->'productId') is distinct from 'string'
  or jsonb_typeof(scope->'accountRef') is distinct from 'string'
  or scope->>'empresaId' is distinct from '8669ed16-61bf-41e1-a95a-35d27ea2972e'
  or scope->>'productId' is distinct from '60b8234a-cc43-4976-81ed-2919b3fde541'
  or coalesce(scope->>'accountRef','') !~ '^[^[:space:][:cntrl:]]{1,255}$' then
  raise exception 'asaas_inbox_scope_denied' using errcode='42501'; end if;
 return scope;
end; $$;
revoke all on function private.eva_finance_asaas_worker_scope() from public,anon,authenticated,service_role;

create function private.eva_finance_asaas_inbox_scope_matches(
 p_inbox private.eva_finance_asaas_event_inbox,p_scope jsonb
) returns boolean language sql stable set search_path='' as $$
 select p_inbox.empresa_id=(p_scope->>'empresaId')::uuid
  and p_inbox.account_ref=p_scope->>'accountRef'
  and coalesce((select bool_and(coalesce(candidate.empresa_id=(p_scope->>'empresaId')::uuid
    and candidate.product_id=(p_scope->>'productId')::uuid
    and candidate.account_ref=p_scope->>'accountRef',false))
   from (
    -- A received existing payment takes its product from its canonical sale.
    select c.empresa_id,c.product_id,c.account_ref from private.eva_finance_asaas_payment_correlations c
     where c.account_ref=p_inbox.account_ref and c.provider_payment_id=p_inbox.normalized_event->>'paymentId'
    union all
    -- Renewal payments have no per-payment correlation before the monthly hook.
    -- Their scope comes only from the already verified subscription mapping.
    select s.empresa_id,s.product_id,s.account_ref from private.eva_patient_plan_subscriptions s
     where s.account_ref=p_inbox.account_ref and s.provider_subscription_id=p_inbox.normalized_event->>'subscriptionId'
    union all
    -- Match every subscription candidate considered by the existing hook. A
    -- poisoned cross-product/account correlation must not lock another product.
    select s.empresa_id,s.product_id,s.account_ref from private.eva_patient_plan_subscriptions s
     join private.eva_finance_asaas_payment_correlations c on c.source_contract_id=s.contract_id
     where c.account_ref=p_inbox.account_ref and c.provider_payment_id=p_inbox.normalized_event->>'paymentId'
   ) candidate),false);
$$;
revoke all on function private.eva_finance_asaas_inbox_scope_matches(private.eva_finance_asaas_event_inbox,jsonb)
 from public,anon,authenticated,service_role;

create index eva_finance_asaas_inbox_scoped_pending_idx
 on private.eva_finance_asaas_event_inbox(empresa_id,account_ref,received_at,id)
 where status='PENDING_PROCESSING';

-- In-place, asserted edit of the single Finance V11 implementation. It still
-- owns all amount/receipt/refund/entitlement rules and the nonblocking global
-- transaction lock. A malformed nonempty context fails before lock or claim.
do $patch$
declare definition text; original_oid oid; original_owner oid; original_acl aclitem[];
 declaration_marker text:='v_claimed integer:=0; v_processed integer:=0; v_held integer:=0;';
 limit_marker text:='if p_limit is null or p_limit not between 1 and 100 then raise exception ''Invalid inbox worker limit'' using errcode=''22023''; end if;';
 loop_marker text:='for i in select * from private.eva_finance_asaas_event_inbox where status=''PENDING_PROCESSING'' order by received_at,id for update skip locked limit p_limit loop';
 marker text;
begin
 select p.oid,p.proowner,p.proacl,pg_get_functiondef(p.oid)
 into strict original_oid,original_owner,original_acl,definition
 from pg_proc p where p.oid='public.eva_finance_asaas_payment_inbox_process(integer)'::regprocedure;
 foreach marker in array array[declaration_marker,limit_marker,loop_marker,
  'if auth.role() is distinct from ''service_role'' then raise exception ''Service role required'' using errcode=''42501''; end if;',
  'pg_try_advisory_xact_lock(pg_catalog.hashtextextended(''finance:asaas_payment_inbox_process'',0))',
  'perform private.eva_patient_plan_subscription_inbox(i.id);',
  'perform private.eva_patient_plan_subscription_project_receipts(v_monthly_inbox_ids);'] loop
  if strpos(definition,marker)=0 or strpos(substr(definition,strpos(definition,marker)+length(marker)),marker)>0 then
   raise exception 'Canonical Finance V11 scoped worker must be reconciled'; end if;
 end loop;
 if strpos(definition,'eva.asaas_inbox_scope')>0 or strpos(definition,'eva_finance_asaas_worker_scope')>0 then
  raise exception 'Canonical Finance V11 scoped worker already patched'; end if;
 definition:=replace(definition,declaration_marker,'v_asaas_scope jsonb;'||E'\n  '||declaration_marker);
 definition:=replace(definition,limit_marker,limit_marker||E'\n  v_asaas_scope:=private.eva_finance_asaas_worker_scope();');
 definition:=replace(definition,loop_marker,
  'for i in select inbox.* from private.eva_finance_asaas_event_inbox inbox '||
  'where inbox.status=''PENDING_PROCESSING'' and (v_asaas_scope is null or ('||
  'inbox.empresa_id=(v_asaas_scope->>''empresaId'')::uuid and inbox.account_ref=v_asaas_scope->>''accountRef'' '||
  'and private.eva_finance_asaas_inbox_scope_matches(inbox,v_asaas_scope))) '||
  'order by inbox.received_at,inbox.id for update skip locked limit p_limit loop');
 execute definition;
 if not exists(select 1 from pg_proc p where p.oid=original_oid
  and p.oid='public.eva_finance_asaas_payment_inbox_process(integer)'::regprocedure
  and p.proowner=original_owner and p.proacl is not distinct from original_acl) then
  raise exception 'Canonical Finance V11 identity or grants changed'; end if;
end;
$patch$;

create function public.eva_finance_asaas_payment_inbox_process_scoped(
 p_empresa_id uuid,p_product_id uuid,p_account_ref text,p_limit integer default 25
) returns jsonb language plpgsql security definer set search_path='' as $$
declare previous_scope text:=current_setting('eva.asaas_inbox_scope',true); result jsonb;
begin
 if auth.role() is distinct from 'service_role' then
  raise exception 'Service role required' using errcode='42501'; end if;
 if p_empresa_id is distinct from '8669ed16-61bf-41e1-a95a-35d27ea2972e'::uuid
  or p_product_id is distinct from '60b8234a-cc43-4976-81ed-2919b3fde541'::uuid
  or coalesce(p_account_ref,'') !~ '^[^[:space:][:cntrl:]]{1,255}$' then
  raise exception 'asaas_inbox_scope_denied' using errcode='42501'; end if;
 if p_limit is null or p_limit not between 1 and 100 then
  raise exception 'Invalid inbox worker limit' using errcode='22023'; end if;
 -- Do not erase an invalid preexisting context and silently fall back to the
 -- legacy authority. accountRef itself is resolved/attested by the Edge/runner.
 perform private.eva_finance_asaas_worker_scope();
 perform set_config('eva.asaas_inbox_scope',jsonb_build_object(
  'empresaId',p_empresa_id,'productId',p_product_id,'accountRef',p_account_ref)::text,true);
 begin
  result:=public.eva_finance_asaas_payment_inbox_process(p_limit);
 exception when others then
  perform set_config('eva.asaas_inbox_scope',coalesce(previous_scope,''),true);
  raise;
 end;
 perform set_config('eva.asaas_inbox_scope',coalesce(previous_scope,''),true);
 return result;
end; $$;
revoke all on function public.eva_finance_asaas_payment_inbox_process_scoped(uuid,uuid,text,integer)
 from public,anon,authenticated;
grant execute on function public.eva_finance_asaas_payment_inbox_process_scoped(uuid,uuid,text,integer) to service_role;
comment on function public.eva_finance_asaas_payment_inbox_process_scoped(uuid,uuid,text,integer) is
 'Server-only MobiMedical scope selector over the existing Finance V11 inbox worker. accountRef comes from the verified singleton production connection, never caller or event payload. No provider call or activation.';

-- Read-only operational facts, not another approval or a provider-account
-- authority. The runner must independently reconcile the live Asaas account's
-- legal identity; an input accountRef is never proof of that association.
create function public.eva_mobimedical_finance_activation_preflight(
 p_empresa_id uuid,p_product_id uuid,p_account_ref text
) returns jsonb language plpgsql stable security definer set search_path='' as $$
declare blockers text[]:=array[]::text[]; catalog jsonb:='[]'::jsonb;
 product public.eva_products; settings public.eva_finance_settings;
 legal public.eva_finance_tenant_legal_identities; billing public.eva_commands;
 cfg public.eva_clinic_product_config; terms private.eva_patient_plan_offer_terms;
 item record; selected_offer_id uuid; billing_id uuid; legal_hash text; config_hash text;
 scoped_ready boolean:=false; billing_valid boolean:=false;
begin
 if auth.role() is distinct from 'service_role' then
  raise exception 'Service role required' using errcode='42501'; end if;
 if p_empresa_id is distinct from '8669ed16-61bf-41e1-a95a-35d27ea2972e'::uuid
  or p_product_id is distinct from '60b8234a-cc43-4976-81ed-2919b3fde541'::uuid
  or coalesce(p_account_ref,'') !~ '^[^[:space:][:cntrl:]]{1,255}$' then
  raise exception 'finance_activation_scope_denied' using errcode='42501'; end if;
 if not exists(select 1 from public.crm_empresas e where e.id=p_empresa_id and e.active) then
  blockers:=array_append(blockers,'company_inactive'); end if;
 select * into product from public.eva_products where id=p_product_id;
 if product.id is null or product.code is distinct from 'MOBIMEDICAL' or product.status is distinct from 'active'
  or product.sales_enabled is distinct from true then blockers:=array_append(blockers,'product_not_sellable'); end if;
 select * into settings from public.eva_finance_settings where empresa_id=p_empresa_id;
 if settings.empresa_id is null or settings.gateway_provider is distinct from 'asaas' or settings.gateway_mode is distinct from 'live'
  or settings.tax_rate_bps is null then blockers:=array_append(blockers,'finance_live_settings_unverified'); end if;
 select * into legal from public.eva_finance_tenant_legal_identities where empresa_id=p_empresa_id;
 if legal.empresa_id is null or legal.verified_at is null or legal.verified_by is null
  or coalesce(legal.cnpj,'') !~ '^[0-9]{14}$' then
  blockers:=array_append(blockers,'legal_identity_unverified');
 else legal_hash:=encode(extensions.digest(to_jsonb(legal)::text,'sha256'),'hex'); end if;

 for item in select * from (values ('INDIVIDUAL',3990,1,203),('DUAL',5990,2,204),('FAMILY',8990,3,206))
  as expected(plan_code,amount_cents,total_lives,provider_plan_id) loop
  selected_offer_id:=private.eva_patient_plan_current_offer_id(p_empresa_id,p_product_id,item.plan_code);
  select * into terms from private.eva_patient_plan_offer_terms t where t.offer_id=selected_offer_id;
  if terms.offer_id is null or terms.amount_cents is distinct from item.amount_cents::bigint
   or terms.total_lives is distinct from item.total_lives or terms.provider_plan_id is distinct from item.provider_plan_id
   or not coalesce(private.eva_patient_plan_catalog_binding_approved(terms.offer_id),false) then
   blockers:=array_append(blockers,'catalog_'||lower(item.plan_code)||'_unverified');
  else
   catalog:=catalog||jsonb_build_array(jsonb_build_object('planCode',terms.plan_code,'amountCents',terms.amount_cents,
    'totalLives',terms.total_lives,'providerPlanId',terms.provider_plan_id,'offerId',terms.offer_id,
    'approvalCommandId',terms.approval_command_id,'bindingCommandId',terms.binding_command_id,
    'catalogVersion',terms.catalog_version));
  end if;
 end loop;

 -- billing_enabled is globally modeled: require the latest canonical change
 -- for this product to belong to the sole allowed company and current owner.
 select * into billing from public.eva_commands c
 where c.command_type='product.mobimedical.billing.set' and c.aggregate_id=p_product_id and c.status='EXECUTED'
 order by c.created_at desc,c.id desc limit 1;
 billing_valid:=product.billing_enabled is true and billing.id is not null and billing.empresa_id=p_empresa_id
  and billing.product_id=p_product_id and billing.payload->'enabled'='true'::jsonb
  and billing.payload->'acknowledgeLiveSales'='true'::jsonb
  and billing.approved_by=billing.actor_user_id and billing.approved_at is not null
  and coalesce(private.eva_profile_is_active(billing.actor_user_id),false)
  and coalesce(private.eva_is_c_level_owner(billing.actor_user_id),false)
  and coalesce(private.eva_has_capability(p_empresa_id,'finance.management.manage',billing.actor_user_id),false)
  and exists(select 1 from public.eva_event_ledger e where e.causation_id=billing.id
   and e.empresa_id=p_empresa_id and e.product_id=p_product_id and e.aggregate_id=p_product_id
   and e.event_type='product.mobimedical.billing.changed' and e.actor_user_id=billing.actor_user_id
   and e.payload=jsonb_build_object('billingEnabled',true,'externalEffects',false));
 if coalesce(billing_valid,false) then billing_id:=billing.id;
 else blockers:=array_append(blockers,'billing_acknowledgement_unverified'); end if;

 -- EVA_CLINIC_REAL_EFFECTS is global, so the operational preflight must reject
 -- any other already-active clinical configuration before that gate is enabled.
 if exists(select 1 from public.eva_clinic_product_config other_config
  where other_config.enabled and other_config.effect_mode='ACTIVE'
   and (other_config.empresa_id<>p_empresa_id or other_config.product_id<>p_product_id
    or other_config.provider_key<>'MOBIMEDICAL')) then
  blockers:=array_append(blockers,'clinic_scope_ambiguous'); end if;
 select config.* into cfg from public.eva_clinic_product_config config
 join public.agents a on a.id=config.default_agent_id and a.empresa_id=config.empresa_id and a.status='active'
 where config.empresa_id=p_empresa_id and config.product_id=p_product_id and config.provider_key='MOBIMEDICAL'
  and config.enabled and config.effect_mode='ACTIVE' and nullif(btrim(config.base_url),'') is not null;
 if cfg.id is null then blockers:=array_append(blockers,'clinic_configuration_unverified');
 else config_hash:=private.eva_clinic_trial_config_hash(p_empresa_id,p_product_id); end if;

 scoped_ready:=to_regprocedure('public.eva_finance_asaas_payment_inbox_process_scoped(uuid,uuid,text,integer)') is not null
  and has_function_privilege('service_role','public.eva_finance_asaas_payment_inbox_process_scoped(uuid,uuid,text,integer)','EXECUTE')
  and not has_function_privilege('anon','public.eva_finance_asaas_payment_inbox_process_scoped(uuid,uuid,text,integer)','EXECUTE')
  and not has_function_privilege('authenticated','public.eva_finance_asaas_payment_inbox_process_scoped(uuid,uuid,text,integer)','EXECUTE')
  and strpos(pg_get_functiondef('public.eva_finance_asaas_payment_inbox_process(integer)'::regprocedure),
   'private.eva_finance_asaas_inbox_scope_matches(inbox,v_asaas_scope)')>0;
 if not scoped_ready then blockers:=array_append(blockers,'scoped_worker_unverified'); end if;
 return jsonb_build_object('databaseReady',cardinality(blockers)=0,'blockers',to_jsonb(blockers),
  'empresaId',p_empresa_id,'productId',p_product_id,'accountRef',p_account_ref,
  'billingAcknowledgementCommandId',billing_id,'catalog',catalog,'legalIdentityHash',legal_hash,
  'cnpj',case when legal_hash is not null then legal.cnpj else null end,'clinicConfigHash',config_hash,
  'clinicProviderBaseUrl',cfg.base_url,
  'scopedWorkerReady',scoped_ready,'providerAccountVerified',false,'requiredExternally',true,
  'externalEffects',false);
end; $$;
revoke all on function public.eva_mobimedical_finance_activation_preflight(uuid,uuid,text) from public,anon,authenticated;
grant execute on function public.eva_mobimedical_finance_activation_preflight(uuid,uuid,text) to service_role;
comment on function public.eva_mobimedical_finance_activation_preflight(uuid,uuid,text) is
 'Read-only database facts from canonical Finance/Clinic commands and guards. databaseReady is not provider account verification, activation authorization, payment or clinical evidence.';

notify pgrst,'reload schema';
commit;
