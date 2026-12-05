-- Local commercial control only: no charge, checkout, contract or clinical effect.
begin;
insert into public.eva_command_catalog(command_type,domain,record_type,mutation_mode,required_capability,risk_class,requires_human_approval,external_effect)
values ('finance.mobimedical.offer.upsert','FINANCE','OFFER','CUSTOM','finance.management.manage','HIGH',true,false),
       ('finance.mobimedical.offer.pause','FINANCE','OFFER','CUSTOM','finance.management.manage','HIGH',true,false),
       ('finance.mobimedical.offer.activate','FINANCE','OFFER','CUSTOM','finance.management.manage','HIGH',true,false)
on conflict(command_type) do nothing;

create or replace function public.eva_finance_mobimedical_offer_upsert(p_empresa_id uuid,p_actor_user_id uuid,p_offer_id uuid,p_name text,p_amount_cents integer,p_interval text,p_idempotency_key text,p_reason text)
returns jsonb language plpgsql security definer set search_path=pg_catalog,public,private as $$
#variable_conflict use_variable
declare o public.eva_finance_offers; c public.eva_commands; command_id uuid:=gen_random_uuid(); payload jsonb; result jsonb;
begin
 p_actor_user_id:=private.eva_resolve_profile_user_id(p_actor_user_id);
 if auth.role() is distinct from 'service_role' or not private.eva_finance_sale_actor_allowed(p_empresa_id,p_actor_user_id,false) then raise exception 'mobimedical_offer_actor_required' using errcode='42501'; end if;
 if nullif(btrim(p_name),'') is null or length(p_name)>200 or p_amount_cents is null or p_amount_cents<=0 or p_interval not in ('monthly','annual','one_time') or nullif(btrim(p_idempotency_key),'') is null or length(p_idempotency_key)>255 or nullif(btrim(p_reason),'') is null or length(p_reason)>1000 then raise exception 'mobimedical_offer_invalid_input' using errcode='22023'; end if;
 payload:=jsonb_build_object('offerId',p_offer_id,'name',p_name,'amountCents',p_amount_cents,'billingInterval',p_interval,'reason',p_reason,'actorId',p_actor_user_id);
 perform pg_advisory_xact_lock(hashtextextended('finance.sale:'||p_empresa_id::text,0));
 select * into c from public.eva_commands where empresa_id=p_empresa_id and command_type='finance.mobimedical.offer.upsert' and idempotency_key=p_idempotency_key;
 if found then if c.payload is distinct from payload then raise exception 'mobimedical_offer_idempotency_conflict' using errcode='23505'; end if; return c.result||jsonb_build_object('replayed',true); end if;
 if p_offer_id is null then insert into public.eva_finance_offers(empresa_id,name,amount_cents,billing_interval,active,legacy_source,legacy_id) values(p_empresa_id,btrim(p_name),p_amount_cents,p_interval,false,'eva_mobimedical_plan_control',command_id::text) returning * into o;
 else select * into o from public.eva_finance_offers where id=p_offer_id and empresa_id=p_empresa_id and (legacy_source in ('gestor_clinica_catalog','eva_mobimedical_plan_control') or sale_product_id='60b8234a-cc43-4976-81ed-2919b3fde541'::uuid) for update; if not found then raise exception 'mobimedical_offer_not_found' using errcode='22023'; end if; update public.eva_finance_offers set name=btrim(p_name),amount_cents=p_amount_cents,billing_interval=p_interval,active=false,sale_product_id=null,sale_approval=null where id=o.id returning * into o; end if;
 result:=jsonb_build_object('offerId',o.id,'active',false,'externalEffects',false,'commandId',command_id);
 insert into public.eva_commands(id,empresa_id,command_type,aggregate_type,aggregate_id,idempotency_key,payload,status,required_capability,risk_class,external_effect,dry_run,reason_code,result,actor_user_id,approved_by,approved_at) values(command_id,p_empresa_id,'finance.mobimedical.offer.upsert','finance.offer',o.id,p_idempotency_key,payload,'EXECUTED','finance.management.manage','HIGH',false,false,'FINANCE_CONTROL',result,p_actor_user_id,p_actor_user_id,now());
 insert into public.eva_event_ledger(empresa_id,aggregate_type,aggregate_id,event_type,reason_code,payload,causation_id,actor_user_id) values(p_empresa_id,'finance.offer',o.id,'finance.mobimedical.offer.paused','FINANCE_CONTROL',payload,command_id,p_actor_user_id); return result;
end; $$;
revoke all on function public.eva_finance_mobimedical_offer_upsert(uuid,uuid,uuid,text,integer,text,text,text) from public,anon,authenticated; grant execute on function public.eva_finance_mobimedical_offer_upsert(uuid,uuid,uuid,text,integer,text,text,text) to service_role;

create or replace function public.eva_finance_mobimedical_offer_pause(p_empresa_id uuid,p_actor_user_id uuid,p_offer_id uuid,p_idempotency_key text,p_reason text)
returns jsonb language plpgsql security definer set search_path=pg_catalog,public,private as $$
#variable_conflict use_variable
declare o public.eva_finance_offers; c public.eva_commands; command_id uuid:=gen_random_uuid(); payload jsonb; result jsonb;
begin
 p_actor_user_id:=private.eva_resolve_profile_user_id(p_actor_user_id);
 if auth.role() is distinct from 'service_role' or not private.eva_finance_sale_actor_allowed(p_empresa_id,p_actor_user_id,false) then raise exception 'mobimedical_offer_actor_required' using errcode='42501'; end if;
 if p_offer_id is null or nullif(btrim(p_idempotency_key),'') is null or length(p_idempotency_key)>255 or nullif(btrim(p_reason),'') is null or length(p_reason)>1000 then raise exception 'mobimedical_offer_invalid_input' using errcode='22023'; end if;
 payload:=jsonb_build_object('offerId',p_offer_id,'reason',p_reason,'actorId',p_actor_user_id);
 perform pg_advisory_xact_lock(hashtextextended('finance.sale:'||p_empresa_id::text,0));
 select * into c from public.eva_commands where empresa_id=p_empresa_id and command_type='finance.mobimedical.offer.pause' and idempotency_key=p_idempotency_key; if found then if c.payload is distinct from payload then raise exception 'mobimedical_offer_idempotency_conflict' using errcode='23505'; end if; return c.result||jsonb_build_object('replayed',true); end if;
 select * into o from public.eva_finance_offers where id=p_offer_id and empresa_id=p_empresa_id and (legacy_source in ('gestor_clinica_catalog','eva_mobimedical_plan_control') or sale_product_id='60b8234a-cc43-4976-81ed-2919b3fde541'::uuid) for update; if not found then raise exception 'mobimedical_offer_not_found' using errcode='22023'; end if;
 update public.eva_finance_offers set active=false where id=o.id; result:=jsonb_build_object('offerId',o.id,'active',false,'externalEffects',false,'commandId',command_id);
 insert into public.eva_commands(id,empresa_id,command_type,aggregate_type,aggregate_id,idempotency_key,payload,status,required_capability,risk_class,external_effect,dry_run,reason_code,result,actor_user_id,approved_by,approved_at) values(command_id,p_empresa_id,'finance.mobimedical.offer.pause','finance.offer',o.id,p_idempotency_key,payload,'EXECUTED','finance.management.manage','HIGH',false,false,'FINANCE_CONTROL',result,p_actor_user_id,p_actor_user_id,now());
 insert into public.eva_event_ledger(empresa_id,aggregate_type,aggregate_id,event_type,reason_code,payload,causation_id,actor_user_id) values(p_empresa_id,'finance.offer',o.id,'finance.mobimedical.offer.paused','FINANCE_CONTROL',payload,command_id,p_actor_user_id); return result;
end; $$;
revoke all on function public.eva_finance_mobimedical_offer_pause(uuid,uuid,uuid,text,text) from public,anon,authenticated; grant execute on function public.eva_finance_mobimedical_offer_pause(uuid,uuid,uuid,text,text) to service_role;

-- A successful call returns the existing binding receipt; any binding error
-- aborts this transaction and rolls active=true back with it.
create or replace function public.eva_finance_mobimedical_offer_activate(p_empresa_id uuid,p_actor_user_id uuid,p_offer_id uuid,p_version text,p_idempotency_key text,p_reason text)
returns jsonb language plpgsql security definer set search_path=pg_catalog,public,private as $$
#variable_conflict use_variable
declare o public.eva_finance_offers; c public.eva_commands; result jsonb; payload jsonb; command_id uuid:=gen_random_uuid(); binding jsonb;
begin
 p_actor_user_id:=private.eva_resolve_profile_user_id(p_actor_user_id);
 if auth.role() is distinct from 'service_role' or not private.eva_finance_sale_actor_allowed(p_empresa_id,p_actor_user_id,true) then raise exception 'mobimedical_offer_owner_required' using errcode='42501'; end if;
 if p_offer_id is null or nullif(btrim(p_version),'') is null or length(p_version)>120 or nullif(btrim(p_idempotency_key),'') is null or length(p_idempotency_key)>255 or nullif(btrim(p_reason),'') is null or length(p_reason)>1000 then raise exception 'mobimedical_offer_invalid_input' using errcode='22023'; end if;
 payload:=jsonb_build_object('offerId',p_offer_id,'version',p_version,'reason',p_reason,'actorId',p_actor_user_id);
 perform pg_advisory_xact_lock(hashtextextended('finance.sale:'||p_empresa_id::text,0));
 select * into c from public.eva_commands where empresa_id=p_empresa_id and command_type='finance.mobimedical.offer.activate' and idempotency_key=p_idempotency_key;
 if found then if c.payload is distinct from payload then raise exception 'mobimedical_offer_idempotency_conflict' using errcode='23505'; end if; return c.result||jsonb_build_object('replayed',true); end if;
 select * into o from public.eva_finance_offers where id=p_offer_id and empresa_id=p_empresa_id and (legacy_source in ('gestor_clinica_catalog','eva_mobimedical_plan_control') or sale_product_id='60b8234a-cc43-4976-81ed-2919b3fde541'::uuid) for update; if not found then raise exception 'mobimedical_offer_not_found' using errcode='22023'; end if;
 update public.eva_finance_offers set active=true where id=o.id;
 binding:=public.eva_finance_approve_offer_sale_binding(p_empresa_id,p_actor_user_id,o.id,'60b8234a-cc43-4976-81ed-2919b3fde541'::uuid,'mobimedical_plan_control',p_version,now(),'infinity'::timestamptz,'mobimedical-binding:'||encode(extensions.digest(p_idempotency_key,'sha256'),'hex'),p_reason);
 result:=jsonb_build_object('offerId',o.id,'active',true,'bindingCommandId',binding->>'commandId','commandId',command_id,'externalEffects',false);
 insert into public.eva_commands(id,empresa_id,product_id,command_type,aggregate_type,aggregate_id,idempotency_key,payload,status,required_capability,risk_class,external_effect,dry_run,reason_code,result,actor_user_id,approved_by,approved_at) values(command_id,p_empresa_id,'60b8234a-cc43-4976-81ed-2919b3fde541'::uuid,'finance.mobimedical.offer.activate','finance.offer',o.id,p_idempotency_key,payload,'EXECUTED','finance.management.manage','HIGH',false,false,'CLEVEL_DECISION',result,p_actor_user_id,p_actor_user_id,now());
 insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,causation_id,actor_user_id) values(p_empresa_id,'60b8234a-cc43-4976-81ed-2919b3fde541'::uuid,'finance.offer',o.id,'finance.mobimedical.offer.activated','CLEVEL_DECISION',payload||result,command_id,p_actor_user_id);
 return result;
end; $$;
revoke all on function public.eva_finance_mobimedical_offer_activate(uuid,uuid,uuid,text,text,text) from public,anon,authenticated; grant execute on function public.eva_finance_mobimedical_offer_activate(uuid,uuid,uuid,text,text,text) to service_role;

create or replace function private.eva_finance_mobimedical_evidence_guard() returns trigger language plpgsql set search_path=pg_catalog,public as $$
begin
 if tg_table_name='eva_commands' and to_jsonb(old)->>'command_type' like 'finance.mobimedical.offer.%' then raise exception 'mobimedical_offer_evidence_immutable' using errcode='42501'; end if;
 if tg_table_name='eva_event_ledger' and to_jsonb(old)->>'event_type' like 'finance.mobimedical.offer.%' then raise exception 'mobimedical_offer_evidence_immutable' using errcode='42501'; end if;
 if tg_op='DELETE' then return old; end if; return new;
end; $$;
revoke all on function private.eva_finance_mobimedical_evidence_guard() from public,anon,authenticated,service_role;
create trigger eva_mobimedical_offer_command_evidence_guard before update or delete on public.eva_commands for each row execute function private.eva_finance_mobimedical_evidence_guard();
create trigger eva_mobimedical_offer_event_evidence_guard before update or delete on public.eva_event_ledger for each row execute function private.eva_finance_mobimedical_evidence_guard();

create or replace function private.eva_finance_mobimedical_prompt_context(p_agent_id uuid,p_conversation_id uuid)
returns jsonb language sql stable security definer set search_path=pg_catalog,public,private as $$
 select coalesce(jsonb_agg(jsonb_build_object('id',o.id,'name',o.name,'amountCents',o.amount_cents,'billingInterval',o.billing_interval) order by o.name),'[]'::jsonb)
 from public.eva_finance_offers o
 join public.agents a on a.id=p_agent_id and a.empresa_id=o.empresa_id
 join public.conversations c on c.id=p_conversation_id and c.empresa_id=o.empresa_id and c.agent_id=a.id
 join public.eva_commands cmd on cmd.id=(o.sale_approval->>'commandId')::uuid and cmd.empresa_id=o.empresa_id and cmd.product_id=o.sale_product_id and cmd.aggregate_id=o.id and cmd.command_type='finance.offer.sale-binding.approve' and cmd.status='EXECUTED'
 join public.eva_products p on p.id=o.sale_product_id and p.status='active' and p.sales_enabled
 join public.crm_empresas empresa on empresa.id=o.empresa_id and empresa.active
 where o.active and o.sale_product_id='60b8234a-cc43-4976-81ed-2919b3fde541'::uuid
   and o.sale_approval->>'offerHash'=private.eva_finance_offer_sale_hash(o)
   and (o.sale_approval->>'validFrom')::timestamptz<=now() and (o.sale_approval->>'validUntil')::timestamptz>now()
   and exists(select 1 from public.eva_event_ledger e where e.causation_id=cmd.id and e.event_type='finance.offer.sale-binding.approved' and e.payload=o.sale_approval)
   and exists(select 1 from public.eva_finance_tenant_legal_identities l where l.empresa_id=o.empresa_id and l.verified_at is not null and l.verified_by is not null and o.sale_approval->>'legalIdentityHash'=encode(extensions.digest(to_jsonb(l)::text,'sha256'),'hex'));
$$;
revoke all on function private.eva_finance_mobimedical_prompt_context(uuid,uuid) from public,anon,authenticated,service_role;

create or replace function public.eva_finance_mobimedical_prompt_context(p_agent_id uuid,p_conversation_id uuid)
returns jsonb language sql stable security definer set search_path=pg_catalog,private as $$ select private.eva_finance_mobimedical_prompt_context(p_agent_id,p_conversation_id); $$;
revoke all on function public.eva_finance_mobimedical_prompt_context(uuid,uuid) from public,anon,authenticated; grant execute on function public.eva_finance_mobimedical_prompt_context(uuid,uuid) to service_role;

create or replace function public.eva_finance_mobimedical_offer_snapshot(p_empresa_id uuid,p_actor_user_id uuid)
returns jsonb language plpgsql security definer set search_path=pg_catalog,public,private as $$
#variable_conflict use_variable
begin
 p_actor_user_id:=private.eva_resolve_profile_user_id(p_actor_user_id);
 if auth.role() is distinct from 'service_role' or not private.eva_finance_sale_actor_allowed(p_empresa_id,p_actor_user_id,false) then raise exception 'mobimedical_offer_actor_required' using errcode='42501'; end if;
 return jsonb_build_object(
   'plans', coalesce((select jsonb_agg(jsonb_build_object('id',o.id,'name',o.name,'amountCents',o.amount_cents,'billingInterval',o.billing_interval,'legacySource',o.legacy_source,'legacyId',o.legacy_id,'commercialState',case when not o.active then 'PAUSADO' when o.sale_product_id='60b8234a-cc43-4976-81ed-2919b3fde541'::uuid and o.sale_approval->>'offerHash'=private.eva_finance_offer_sale_hash(o) and (o.sale_approval->>'validFrom')::timestamptz<=now() and (o.sale_approval->>'validUntil')::timestamptz>now() and exists(select 1 from public.eva_commands cmd where cmd.id=(o.sale_approval->>'commandId')::uuid and cmd.empresa_id=o.empresa_id and cmd.product_id=o.sale_product_id and cmd.aggregate_id=o.id and cmd.command_type='finance.offer.sale-binding.approve' and cmd.status='EXECUTED') and exists(select 1 from public.eva_event_ledger e where e.causation_id=(o.sale_approval->>'commandId')::uuid and e.event_type='finance.offer.sale-binding.approved' and e.payload=o.sale_approval) and exists(select 1 from public.eva_finance_tenant_legal_identities l where l.empresa_id=o.empresa_id and l.verified_at is not null and l.verified_by is not null and o.sale_approval->>'legalIdentityHash'=encode(extensions.digest(to_jsonb(l)::text,'sha256'),'hex')) and exists(select 1 from public.eva_products p where p.id=o.sale_product_id and p.status='active' and p.sales_enabled) then 'ATIVO' else 'PENDENTE DE LIBERACAO' end) order by o.name) from public.eva_finance_offers o where o.empresa_id=p_empresa_id and (o.legacy_source in ('gestor_clinica_catalog','eva_mobimedical_plan_control') or o.sale_product_id='60b8234a-cc43-4976-81ed-2919b3fde541'::uuid)),'[]'::jsonb),
   'permissions', jsonb_build_object('canManage',true,'canActivate',private.eva_finance_sale_actor_allowed(p_empresa_id,p_actor_user_id,true))
 );
end; $$;
revoke all on function public.eva_finance_mobimedical_offer_snapshot(uuid,uuid) from public,anon,authenticated; grant execute on function public.eva_finance_mobimedical_offer_snapshot(uuid,uuid) to service_role;
commit;
