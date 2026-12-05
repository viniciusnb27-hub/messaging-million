-- Patient plan scope: reuse the WhatsApp lead instead of refusing the verified patient.
--
-- Production bug: a patient who registered on the portal (CPF validated, phone
-- confirmed by OTP) clicked "first free consultation" and received HTTP 403
-- (patient_plan_client_reconciliation_required). private.eva_patient_plan_scope
-- refused to materialize a CRM client whenever ANY public.crm_leads row of the
-- tenant carried the same phone digits. Almost every real patient already exists
-- as a lead created by the WhatsApp campaigns (ai_outbound_active), so the free
-- first consultation was blocked for practically everyone.
--
-- New rule (only the materialize branch changes, everything else is byte-for-byte):
--   * no lead with the same phone            -> create a new lead (unchanged path);
--   * exactly one lead with the same phone, not bound to any account
--     (no eva_client_auth_links row) and not someone else's dependent
--                                            -> reuse it: the OTP just proved the
--                                               patient owns that number, so binding
--                                               the account to the lead that chatted
--                                               from it is identity-consistent and
--                                               keeps seller/conversation attribution;
--   * two or more leads, or a lead already bound to another account, or a lead
--     that is another holder's dependent     -> keep refusing (42501).
-- Reuse never changes pipeline, stage, seller or lifecycle of the lead; it only
-- fills empty contact_name / primary_email / routed_product_id.
-- No deletes, no PII copied anywhere else, no provider call, no external effect.
-- Fragment patch (same technique as 20261011032236): the deployed definition is
-- the 2026-10-07 body plus later fragment patches, so a full create-or-replace
-- from an older source would silently revert them. Only the exact new-lead block
-- is replaced; OID, owner, grants, security definer and search_path are checked.
begin;

create function private.eva_patient_scope_patch_20261019(p_target regprocedure,p_old text,p_new text)
returns void language plpgsql set search_path='' as $$
declare b pg_catalog.pg_proc; a pg_catalog.pg_proc; d text;
begin
 select * into strict b from pg_catalog.pg_proc where oid=p_target;
 d:=pg_catalog.pg_get_functiondef(p_target);
 if length(p_old)=0 or (length(d)-length(replace(d,p_old,'')))/length(p_old)<>1 then
  raise exception 'patient_scope_definition_mismatch: %',p_target; end if;
 d:=replace(d,p_old,p_new);
 execute d;
 select * into strict a from pg_catalog.pg_proc where oid=p_target;
 if a.oid is distinct from b.oid or a.proowner is distinct from b.proowner
 or a.proacl is distinct from b.proacl or a.prosecdef is distinct from b.prosecdef
 or a.proconfig is distinct from b.proconfig or a.provolatile is distinct from b.provolatile then
  raise exception 'patient_scope_security_changed: %',p_target; end if;
end; $$;
revoke all on function private.eva_patient_scope_patch_20261019(regprocedure,text,text) from public,anon,authenticated,service_role;

select private.eva_patient_scope_patch_20261019('private.eva_patient_plan_scope(uuid,boolean)',
$old$   -- Do not reuse an unbound record selected by phone alone. That would silently
   -- take over a pre-existing customer whose identity has not been reconciled.
   if exists(select 1 from public.crm_leads where empresa_id=cfg.empresa_id
     and regexp_replace(coalesce(contact_number,''),'[^0-9]','','g')=regexp_replace(ip.phone,'[^0-9]','','g')) then
    raise exception 'patient_plan_client_reconciliation_required' using errcode='42501'; end if;
   insert into public.crm_leads(empresa_id,pipeline_id,stage_id,contact_name,contact_number,primary_email,routed_product_id)
    values(cfg.empresa_id,a.crm_pipeline_id,a.crm_default_stage_id,ip.display_name,ip.phone,ip.email,cfg.product_id) returning * into l;
   client_id:=l.id;
   insert into public.eva_client_auth_links(empresa_id,client_id,user_id,status,created_by) values(cfg.empresa_id,client_id,p_user,'ACTIVE',p_user);
   insert into public.eva_commands(id,empresa_id,product_id,command_type,aggregate_type,aggregate_id,idempotency_key,payload,status,required_capability,risk_class,external_effect,reason_code,actor_user_id)
    values(new_command,cfg.empresa_id,cfg.product_id,'patient.plan.dependent.claim','client',client_id,'patient-self-client:'||p_user,
     jsonb_build_object('userId',p_user,'clientId',client_id),'EXECUTED','patient.plan.self','HIGH',false,'CLINIC_OPERATION',p_user);
   insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,causation_id,actor_user_id)
    values(cfg.empresa_id,cfg.product_id,'client',client_id,'patient.plan.client.linked','CLINIC_OPERATION',jsonb_build_object('clientId',client_id),new_command,p_user);$old$,
$new$   -- Leads of this tenant that chatted from the phone the patient just confirmed by OTP.
   select count(*) into n from public.crm_leads where empresa_id=cfg.empresa_id
     and regexp_replace(coalesce(contact_number,''),'[^0-9]','','g')=regexp_replace(ip.phone,'[^0-9]','','g');
   if n=0 then
    insert into public.crm_leads(empresa_id,pipeline_id,stage_id,contact_name,contact_number,primary_email,routed_product_id)
     values(cfg.empresa_id,a.crm_pipeline_id,a.crm_default_stage_id,ip.display_name,ip.phone,ip.email,cfg.product_id) returning * into l;
    client_id:=l.id;
   else
    -- Exactly one unbound lead that is not another holder's dependent: the OTP
    -- proved the patient owns that number, so the verified account takes over
    -- that lead and keeps its seller/conversation attribution. Anything else
    -- stays refused: two or more leads, or a lead already bound to another
    -- account, must be reconciled by a human instead of silently taken over.
    if n=1 then
     select cl.* into l from public.crm_leads cl where cl.empresa_id=cfg.empresa_id
       and regexp_replace(coalesce(cl.contact_number,''),'[^0-9]','','g')=regexp_replace(ip.phone,'[^0-9]','','g')
       and not exists(select 1 from public.eva_client_auth_links al where al.client_id=cl.id)
       and not exists(select 1 from public.eva_client_relationships r where r.beneficiary_client_id=cl.id
         and r.responsible_client_id<>cl.id and r.status='ACTIVE'
         and r.relationship_type in ('DEPENDENT','BENEFICIARY','GUARDIAN'))
       for update;
    end if;
    if n<>1 or l.id is null then
     raise exception 'patient_plan_client_reconciliation_required' using errcode='42501'; end if;
    client_id:=l.id;
    update public.crm_leads set contact_name=coalesce(nullif(btrim(contact_name),''),ip.display_name),
      primary_email=coalesce(nullif(btrim(primary_email),''),ip.email),
      routed_product_id=coalesce(routed_product_id,cfg.product_id),updated_at=now()
     where id=client_id;
   end if;
   insert into public.eva_client_auth_links(empresa_id,client_id,user_id,status,created_by) values(cfg.empresa_id,client_id,p_user,'ACTIVE',p_user);
   insert into public.eva_commands(id,empresa_id,product_id,command_type,aggregate_type,aggregate_id,idempotency_key,payload,status,required_capability,risk_class,external_effect,reason_code,actor_user_id)
    values(new_command,cfg.empresa_id,cfg.product_id,'patient.plan.dependent.claim','client',client_id,'patient-self-client:'||p_user,
     jsonb_build_object('userId',p_user,'clientId',client_id,'reusedLead',n=1),'EXECUTED','patient.plan.self','HIGH',false,'CLINIC_OPERATION',p_user);
   insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,causation_id,actor_user_id)
    values(cfg.empresa_id,cfg.product_id,'client',client_id,'patient.plan.client.linked','CLINIC_OPERATION',jsonb_build_object('clientId',client_id,'reusedLead',n=1),new_command,p_user);$new$);

drop function private.eva_patient_scope_patch_20261019(regprocedure,text,text);

commit;
