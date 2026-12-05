-- Preparation only. This migration binds no live offer and creates no payment.
begin;

alter table public.eva_finance_offers
  add column if not exists sale_product_id uuid references public.eva_products(id) on delete restrict,
  add column if not exists sale_approval jsonb;
alter table public.eva_finance_contracts add column if not exists commercial_snapshot jsonb not null default '{}'::jsonb;

insert into public.eva_command_catalog(command_type,domain,record_type,mutation_mode,required_capability,risk_class,requires_human_approval,external_effect)
values
 ('finance.offer.sale-binding.approve','FINANCE','OFFER','CUSTOM','finance.management.manage','HIGH',true,false),
 ('finance.accepted-sale.prepare','FINANCE','CONTRACT','CUSTOM','finance.management.manage','HIGH',true,false)
on conflict(command_type) do nothing;

-- Evaluate the named actor, not the service-role transport's capability bypass.
create or replace function private.eva_finance_sale_actor_allowed(p_empresa_id uuid,p_actor uuid,p_owner_only boolean default false)
returns boolean language sql stable security definer set search_path=pg_catalog,public,private
as $$
 select p_actor is not null
   and exists(select 1 from public.profiles where id=p_actor and active)
   and exists(select 1 from public.crm_empresas where id=p_empresa_id and active)
   and (
     private.eva_is_active_single_owner(p_actor)
     or (not p_owner_only
       and exists(select 1 from public.crm_empresa_members where empresa_id=p_empresa_id and user_id=p_actor and active)
       and ('finance.management.manage'=any(private.eva_effective_capabilities(p_empresa_id,p_actor))
         or '*'=any(private.eva_effective_capabilities(p_empresa_id,p_actor))))
   );
$$;
revoke all on function private.eva_finance_sale_actor_allowed(uuid,uuid,boolean) from public,anon,authenticated,service_role;

create or replace function private.eva_finance_offer_sale_hash(p_offer public.eva_finance_offers)
returns text language sql immutable set search_path=pg_catalog
as $$
 select encode(extensions.digest(jsonb_build_object('id',p_offer.id,'empresaId',p_offer.empresa_id,
   'name',p_offer.name,'productKey',p_offer.product_key,'amountCents',p_offer.amount_cents,
   'billingInterval',p_offer.billing_interval,'taxRateBps',p_offer.tax_rate_bps,'active',p_offer.active)::text,'sha256'),'hex');
$$;
revoke all on function private.eva_finance_offer_sale_hash(public.eva_finance_offers) from public,anon,authenticated,service_role;

create or replace function private.eva_finance_sale_evidence_guard()
returns trigger language plpgsql set search_path=pg_catalog
as $$
begin
 if tg_table_name='eva_finance_offers' then
   if (new.sale_product_id is distinct from old.sale_product_id or new.sale_approval is distinct from old.sale_approval)
     and auth.role() is distinct from 'service_role' then
     raise exception 'sale_binding_command_required' using errcode='42501';
   end if;
   return new;
 end if;
 if tg_table_name='eva_finance_contracts' then
   if old.commercial_snapshot ? 'preparationCommandId' and
     (tg_op='DELETE' or new.commercial_snapshot is distinct from old.commercial_snapshot) then
     raise exception 'sale_evidence_immutable' using errcode='42501';
   end if;
   return new;
 end if;
 if tg_table_name='eva_commands' then
   if old.command_type in ('finance.offer.sale-binding.approve','finance.accepted-sale.prepare') then
     raise exception 'sale_evidence_immutable' using errcode='42501';
   end if;
 elsif old.event_type in ('finance.offer.sale-binding.approved','finance.accepted-sale.prepared') then
   raise exception 'sale_evidence_immutable' using errcode='42501';
 end if;
 if tg_op='DELETE' then return old; end if;
 return new;
end;
$$;
revoke all on function private.eva_finance_sale_evidence_guard() from public,anon,authenticated,service_role;
create trigger eva_offer_sale_binding_guard before update on public.eva_finance_offers
for each row execute function private.eva_finance_sale_evidence_guard();
create trigger eva_sale_command_evidence_guard before update or delete on public.eva_commands
for each row execute function private.eva_finance_sale_evidence_guard();
create trigger eva_sale_event_evidence_guard before update or delete on public.eva_event_ledger
for each row execute function private.eva_finance_sale_evidence_guard();
create trigger eva_sale_contract_snapshot_guard after update or delete on public.eva_finance_contracts
for each row execute function private.eva_finance_sale_evidence_guard();

create or replace function public.eva_finance_approve_offer_sale_binding(
 p_empresa_id uuid,p_actor_user_id uuid,p_offer_id uuid,p_product_id uuid,
 p_source text,p_version text,p_valid_from timestamptz,p_valid_until timestamptz,
 p_idempotency_key text,p_reason text
) returns jsonb language plpgsql security definer set search_path=pg_catalog,public,private
as $$
#variable_conflict use_variable
declare o public.eva_finance_offers; l public.eva_finance_tenant_legal_identities;
 c public.eva_commands; payload jsonb; approval jsonb; result jsonb; command_id uuid:=gen_random_uuid();
begin
 p_actor_user_id:=private.eva_resolve_profile_user_id(p_actor_user_id);
 if auth.role() is distinct from 'service_role' or not private.eva_finance_sale_actor_allowed(p_empresa_id,p_actor_user_id,true) then
   raise exception 'sale_binding_owner_required' using errcode='42501'; end if;
 if nullif(btrim(p_source),'') is null or nullif(btrim(p_version),'') is null or nullif(btrim(p_reason),'') is null
   or nullif(btrim(p_idempotency_key),'') is null or length(p_source)>512 or length(p_version)>120 or length(p_reason)>1000
   or length(p_idempotency_key)>255 or p_valid_from is null or p_valid_until is null or p_valid_until<=p_valid_from then
   raise exception 'sale_binding_invalid_input' using errcode='22023'; end if;
 payload:=jsonb_build_object('actorId',p_actor_user_id,'offerId',p_offer_id,'productId',p_product_id,
   'source',p_source,'version',p_version,'validFrom',p_valid_from,'validUntil',p_valid_until,'reason',p_reason);
 perform pg_advisory_xact_lock(hashtextextended('finance.sale:'||p_empresa_id::text,0));
 select * into c from public.eva_commands where empresa_id=p_empresa_id and command_type='finance.offer.sale-binding.approve' and idempotency_key=p_idempotency_key;
 if found then
   if c.payload is distinct from payload then raise exception 'sale_idempotency_conflict' using errcode='23505'; end if;
   return c.result||jsonb_build_object('replayed',true);
 end if;
 select * into o from public.eva_finance_offers where id=p_offer_id and empresa_id=p_empresa_id for update;
 if not found or not o.active or o.amount_cents<=0 then raise exception 'sale_offer_unavailable' using errcode='22023'; end if;
 if not exists(select 1 from public.eva_products where id=p_product_id and status='active' and sales_enabled) then
   raise exception 'sale_product_unavailable' using errcode='22023'; end if;
 select * into l from public.eva_finance_tenant_legal_identities where empresa_id=p_empresa_id for share;
 if not found or l.verified_at is null or l.verified_by is null or nullif(btrim(l.legal_name),'') is null then
   raise exception 'sale_legal_identity_unverified' using errcode='22023'; end if;
 if exists(select 1 from public.eva_commands prior where prior.empresa_id=p_empresa_id and prior.command_type='finance.offer.sale-binding.approve'
   and prior.payload->>'offerId'=p_offer_id::text and prior.payload->>'version'=p_version) then
   raise exception 'sale_binding_version_reused' using errcode='23505'; end if;
 approval:=payload||jsonb_build_object('approvedAt',now(),'commandId',command_id,'offerHash',private.eva_finance_offer_sale_hash(o),
   'legalIdentityHash',encode(extensions.digest(to_jsonb(l)::text,'sha256'),'hex'));
 update public.eva_finance_offers set sale_product_id=p_product_id,sale_approval=approval where id=p_offer_id;
 result:=jsonb_build_object('offerId',p_offer_id,'productId',p_product_id,'approvalVersion',p_version,'commandId',command_id,'externalEffects',false);
 insert into public.eva_commands(id,empresa_id,product_id,command_type,aggregate_type,aggregate_id,idempotency_key,payload,status,required_capability,risk_class,external_effect,dry_run,reason_code,result,actor_user_id,approved_by,approved_at)
 values(command_id,p_empresa_id,p_product_id,'finance.offer.sale-binding.approve','finance.offer',p_offer_id,p_idempotency_key,payload,'EXECUTED','finance.management.manage','HIGH',false,false,'CLEVEL_DECISION',result,p_actor_user_id,p_actor_user_id,now());
 insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,causation_id,actor_user_id)
 values(p_empresa_id,p_product_id,'finance.offer',p_offer_id,'finance.offer.sale-binding.approved','CLEVEL_DECISION',approval,command_id,p_actor_user_id);
 return result;
end;
$$;

-- p_input holds explicit reviewed message references and customer identity.
-- The agent transport cannot treat an unreviewed 'yes' as a financial instruction.
create or replace function public.eva_finance_prepare_accepted_sale(p_empresa_id uuid,p_actor_user_id uuid,p_input jsonb)
returns jsonb language plpgsql security definer set search_path=pg_catalog,public,private
as $$
#variable_conflict use_variable
declare o public.eva_finance_offers; l public.eva_finance_tenant_legal_identities; lead public.crm_leads;
 customer public.eva_finance_customers; c public.eva_commands; offered public.messages; accepted public.messages; identity_message public.messages;
 customer_input jsonb; request_payload jsonb; snapshot jsonb; result jsonb; approval_command public.eva_commands;
 contract_id uuid:=gen_random_uuid(); installment_id uuid:=gen_random_uuid(); command_id uuid:=gen_random_uuid();
 lead_id uuid; conversation_id uuid; offer_id uuid; key text; due_date date; doc text; evidence_hash text;
begin
 p_actor_user_id:=private.eva_resolve_profile_user_id(p_actor_user_id);
 if auth.role() is distinct from 'service_role' or not private.eva_finance_sale_actor_allowed(p_empresa_id,p_actor_user_id,false) then
   raise exception 'sale_preparation_actor_required' using errcode='42501'; end if;
 if jsonb_typeof(p_input) is distinct from 'object' or p_input->'acceptanceVerified' is distinct from 'true'::jsonb
   or p_input->'identityVerified' is distinct from 'true'::jsonb or nullif(btrim(p_input->>'reason'),'') is null
   or length(p_input->>'reason')>1000 then
   raise exception 'sale_explicit_review_required' using errcode='22023'; end if;
 if p_input-array['leadId','conversationId','offerId','expectedApprovalVersion','offerMessageId','acceptanceMessageId',
   'identityMessageId','dueDate','idempotencyKey','reason','acceptanceVerified','identityVerified','customer']<>'{}'::jsonb then
   raise exception 'sale_unknown_input_fields' using errcode='22023'; end if;
 lead_id:=(p_input->>'leadId')::uuid; conversation_id:=(p_input->>'conversationId')::uuid;
 offer_id:=(p_input->>'offerId')::uuid; key:=nullif(btrim(p_input->>'idempotencyKey'),''); due_date:=(p_input->>'dueDate')::date;
 if lead_id is null or conversation_id is null or offer_id is null or key is null or length(key)>255 or due_date is null then
   raise exception 'sale_preparation_invalid_input' using errcode='22023'; end if;
 if jsonb_typeof(p_input->'customer') is distinct from 'object' or
   (p_input->'customer')-array['personKind','legalName','document','email','phone']<>'{}'::jsonb then
   raise exception 'sale_customer_identity_invalid' using errcode='22023'; end if;
 customer_input:=jsonb_build_object('personKind',p_input#>>'{customer,personKind}','legalName',btrim(p_input#>>'{customer,legalName}'),
   'document',btrim(p_input#>>'{customer,document}'),'email',lower(btrim(p_input#>>'{customer,email}')),'phone',btrim(p_input#>>'{customer,phone}'));
 -- Commands may have a wider read audience than Finance. Retain only the
 -- normalized identity fingerprint; personal data stays in finance_customers.
 request_payload:=jsonb_build_object('actorId',p_actor_user_id,'input',(p_input-'customer')||jsonb_build_object(
   'customerFingerprint',encode(extensions.digest(customer_input::text,'sha256'),'hex')));
 perform pg_advisory_xact_lock(hashtextextended('finance.sale:'||p_empresa_id::text,0));
 select * into c from public.eva_commands where empresa_id=p_empresa_id and command_type='finance.accepted-sale.prepare' and idempotency_key=key;
 if found then
   if c.payload is distinct from request_payload then raise exception 'sale_idempotency_conflict' using errcode='23505'; end if;
   return c.result||jsonb_build_object('replayed',true);
 end if;
 if due_date<current_date or due_date>current_date+366 then raise exception 'sale_due_date_invalid' using errcode='22023'; end if;
 select * into lead from public.crm_leads where id=lead_id and empresa_id=p_empresa_id and crm_leads.conversation_id=conversation_id for update;
 if not found or not exists(select 1 from public.conversations cv where cv.id=conversation_id and cv.empresa_id=p_empresa_id) then
   raise exception 'sale_conversation_scope_mismatch' using errcode='42501'; end if;
 select * into o from public.eva_finance_offers where id=offer_id and empresa_id=p_empresa_id for share;
 if not found or not o.active or o.amount_cents<=0 or o.sale_product_id is null or o.sale_approval is null
   or o.sale_approval->>'version' is distinct from p_input->>'expectedApprovalVersion'
   or o.sale_approval->>'offerHash' is distinct from private.eva_finance_offer_sale_hash(o)
   or (o.sale_approval->>'validFrom')::timestamptz>now() or (o.sale_approval->>'validUntil')::timestamptz<=now() then
   raise exception 'sale_offer_approval_invalid' using errcode='22023'; end if;
 select * into approval_command from public.eva_commands where id=(o.sale_approval->>'commandId')::uuid
   and empresa_id=p_empresa_id and command_type='finance.offer.sale-binding.approve' and status='EXECUTED'
   and product_id=o.sale_product_id and aggregate_id=o.id;
 if not found or not exists(select 1 from public.eva_event_ledger e where e.causation_id=approval_command.id
   and e.event_type='finance.offer.sale-binding.approved' and e.payload=o.sale_approval) then
   raise exception 'sale_offer_approval_receipt_missing' using errcode='22023'; end if;
 if not exists(select 1 from public.eva_products where id=o.sale_product_id and status='active' and sales_enabled) then
   raise exception 'sale_product_unavailable' using errcode='22023'; end if;
 select * into l from public.eva_finance_tenant_legal_identities where empresa_id=p_empresa_id for share;
 if not found or l.verified_at is null or l.verified_by is null
   or o.sale_approval->>'legalIdentityHash' is distinct from encode(extensions.digest(to_jsonb(l)::text,'sha256'),'hex') then
   raise exception 'sale_legal_identity_changed' using errcode='22023'; end if;
 select * into offered from public.messages where id=(p_input->>'offerMessageId')::uuid and messages.conversation_id=conversation_id and role='assistant' for share;
 select * into accepted from public.messages where id=(p_input->>'acceptanceMessageId')::uuid and messages.conversation_id=conversation_id and role='user' for share;
 select * into identity_message from public.messages where id=(p_input->>'identityMessageId')::uuid and messages.conversation_id=conversation_id and role='user' for share;
 if offered.id is null or accepted.id is null or identity_message.id is null or accepted.created_at<=offered.created_at
   or accepted.created_at>now() or identity_message.created_at>now() or nullif(btrim(offered.content),'') is null
   or nullif(btrim(accepted.content),'') is null or nullif(btrim(identity_message.content),'') is null then
   raise exception 'sale_message_evidence_invalid' using errcode='22023'; end if;
 -- One accepted message cannot produce a second contract under another idempotency key.
 if exists(select 1 from public.eva_commands where empresa_id=p_empresa_id and command_type='finance.accepted-sale.prepare'
   and (payload#>>'{input,acceptanceMessageId}')::uuid=accepted.id) then
   raise exception 'sale_acceptance_already_consumed' using errcode='23505'; end if;
 doc:=customer_input->>'document';
 if jsonb_typeof(customer_input) is distinct from 'object' or customer_input->>'personKind' not in ('person','company')
   or nullif(btrim(customer_input->>'legalName'),'') is null or length(customer_input->>'legalName')>200 or doc is null
   or not(doc ~ '^[0-9]{11}$' and customer_input->>'personKind'='person' or doc ~ '^[0-9]{14}$' and customer_input->>'personKind'='company')
   or length(customer_input->>'email')>320 or coalesce(customer_input->>'email','') !~ '^[^[:space:]@]+@[^[:space:]@]+\.[^[:space:]@]+$'
   or coalesce(customer_input->>'phone','') !~ '^[0-9]{10,15}$' then
   raise exception 'sale_customer_identity_invalid' using errcode='22023'; end if;
 if regexp_replace(coalesce(lead.contact_number,''),'[^0-9]','','g')<>customer_input->>'phone' then
   raise exception 'sale_customer_phone_mismatch' using errcode='22023'; end if;
 select * into customer from public.eva_finance_customers where empresa_id=p_empresa_id and document=doc for update;
 if found then
   if customer.source_lead_id is distinct from lead_id or customer.status<>'active' or customer.person_kind<>customer_input->>'personKind'
     or customer.legal_name<>btrim(customer_input->>'legalName') or customer.email is distinct from customer_input->>'email'
     or customer.phone is distinct from customer_input->>'phone' then
     raise exception 'sale_customer_identity_conflict' using errcode='23505'; end if;
 else
   insert into public.eva_finance_customers(empresa_id,person_kind,legal_name,document,email,phone,source_lead_id,legacy_source,legacy_id)
   values(p_empresa_id,customer_input->>'personKind',btrim(customer_input->>'legalName'),doc,customer_input->>'email',customer_input->>'phone',lead_id,'eva_accepted_sale',lead_id::text)
   returning * into customer;
 end if;
 evidence_hash:=encode(extensions.digest(jsonb_build_object('offer',offered.content,'acceptance',accepted.content,'identity',identity_message.content)::text,'sha256'),'hex');
 snapshot:=jsonb_build_object('preparationCommandId',command_id,'offer',to_jsonb(o),'legalIdentity',jsonb_build_object('empresaId',l.empresa_id,'cnpj',l.cnpj,'legalName',l.legal_name,'verifiedAt',l.verified_at),
   'leadId',lead_id,'conversationId',conversation_id,'customerId',customer.id,'offerMessageId',offered.id,'acceptanceMessageId',accepted.id,
   'identityMessageId',identity_message.id,'evidenceHash',evidence_hash,'reviewedBy',p_actor_user_id,'reviewedAt',now(),'quantity',1);
 insert into public.eva_finance_contracts(id,empresa_id,customer_id,offer_id,source_lead_id,contract_number,status,gross_amount_cents,billing_interval,payment_terms,legacy_source,legacy_id,commercial_snapshot)
 values(contract_id,p_empresa_id,customer.id,o.id,lead_id,'EVA-DRAFT-'||contract_id::text,'draft',o.amount_cents,o.billing_interval,
   case when o.billing_interval='one_time' then 'upfront' else 'recurring' end,'eva_accepted_sale',command_id::text,snapshot);
 insert into public.eva_finance_installments(id,empresa_id,contract_id,installment_number,due_date,amount_cents,status,legacy_source,legacy_id)
 values(installment_id,p_empresa_id,contract_id,1,due_date,o.amount_cents,'pending','eva_accepted_sale',command_id::text||':1');
 result:=jsonb_build_object('commandId',command_id,'customerId',customer.id,'contractId',contract_id,'installmentId',installment_id,
   'status','DRAFT_PREPARED','externalEffects',false,'paymentCreated',false,'benefitActivated',false,'checkoutUrl',null);
 insert into public.eva_commands(id,empresa_id,product_id,command_type,aggregate_type,aggregate_id,idempotency_key,payload,status,required_capability,risk_class,external_effect,dry_run,reason_code,result,actor_user_id,approved_by,approved_at)
 values(command_id,p_empresa_id,o.sale_product_id,'finance.accepted-sale.prepare','finance.contract',contract_id,key,request_payload,'EXECUTED','finance.management.manage','HIGH',false,false,'FINANCE_CONTROL',result,p_actor_user_id,p_actor_user_id,now());
 insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,causation_id,actor_user_id)
 values(p_empresa_id,o.sale_product_id,'finance.contract',contract_id,'finance.accepted-sale.prepared','FINANCE_CONTROL',snapshot||result,command_id,p_actor_user_id);
 return result;
end;
$$;

revoke all on function public.eva_finance_approve_offer_sale_binding(uuid,uuid,uuid,uuid,text,text,timestamptz,timestamptz,text,text) from public,anon,authenticated;
grant execute on function public.eva_finance_approve_offer_sale_binding(uuid,uuid,uuid,uuid,text,text,timestamptz,timestamptz,text,text) to service_role;
revoke all on function public.eva_finance_prepare_accepted_sale(uuid,uuid,jsonb) from public,anon,authenticated;
grant execute on function public.eva_finance_prepare_accepted_sale(uuid,uuid,jsonb) to service_role;
commit;
