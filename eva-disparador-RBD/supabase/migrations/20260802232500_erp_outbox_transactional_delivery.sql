begin;

-- Production-only history brought into the repository on 2026-10-23. Production
-- (cuzhggjtfamlhdvbzafj) has this version recorded with these statements in
-- supabase_migrations.schema_migrations. Production already has this version, so
-- this file is never re-applied there; it exists only so a replay from zero
-- (CI db-local) matches production.
-- DML removed: none.

-- EVA.Final: the command endpoint only enqueues.  Only the private worker calls
-- ERP, and these RPCs make every post-delivery local state transition atomic.
alter table public.crm_leads
  add column if not exists erp_delivery_metadata jsonb not null default '{}'::jsonb;

create or replace function public.complete_erp_integration_outbox_delivery(
  p_empresa_id uuid,
  p_outbox_id uuid,
  p_claim_token uuid,
  p_erp_customer_id text,
  p_erp_opportunity_id text,
  p_erp_subscription_id text,
  p_checkout_url text,
  p_payment_id text,
  p_payment_status text,
  p_response_metadata jsonb default '{}'::jsonb
)
returns boolean
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
declare
  v_outbox public.erp_integration_outbox%rowtype;
  v_status text;
  v_stage_name text;
  v_stage_id uuid;
  v_metadata jsonb;
begin
  if auth.role() <> 'service_role' then raise exception 'forbidden'; end if;
  if p_empresa_id is null or p_outbox_id is null or p_claim_token is null
     or p_response_metadata is null or jsonb_typeof(p_response_metadata) <> 'object' then
    raise exception 'invalid_erp_delivery_completion';
  end if;

  select * into v_outbox
  from public.erp_integration_outbox outbox
  where outbox.id = p_outbox_id and outbox.empresa_id = p_empresa_id
  for update;
  if not found then raise exception 'outbox_not_found'; end if;
  -- A timed-out worker response may be retried after a committed completion.
  if v_outbox.status = 'delivered' then return true; end if;
  if v_outbox.status <> 'processing' or v_outbox.claim_token is distinct from p_claim_token then
    raise exception 'outbox_claim_lost';
  end if;

  v_status := case when v_outbox.action = 'opportunity' then 'opportunity_created'
                   when v_outbox.action = 'start_trial' then 'trial_active'
                   else 'sold_pending_payment' end;
  v_stage_name := case when v_outbox.action = 'start_trial' then 'Trial ativo'
                       when v_outbox.action in ('close_sale', 'convert_trial') then 'Aguardando pagamento'
                       else null end;
  v_metadata := jsonb_strip_nulls(jsonb_build_object(
    'outbox_id', v_outbox.id,
    'idempotency_key', v_outbox.idempotency_key,
    'action', v_outbox.action,
    'delivered_at', clock_timestamp(),
    'erp_customer_id', p_erp_customer_id,
    'erp_opportunity_id', p_erp_opportunity_id,
    'erp_subscription_id', p_erp_subscription_id,
    'payment_id', p_payment_id,
    'payment_status', p_payment_status
  ));

  update public.erp_integration_outbox outbox
  set status = 'delivered', delivered_at = now(), dead_lettered_at = null,
      last_error = null, claimed_at = null, claim_token = null, updated_at = now()
  where outbox.id = v_outbox.id;

  update public.crm_erp_integrations integration
  set status = v_status,
      erp_customer_id = coalesce(p_erp_customer_id, integration.erp_customer_id),
      erp_opportunity_id = coalesce(p_erp_opportunity_id, integration.erp_opportunity_id),
      erp_subscription_id = coalesce(p_erp_subscription_id, integration.erp_subscription_id),
      checkout_url = coalesce(p_checkout_url, integration.checkout_url),
      payment_id = coalesce(p_payment_id, integration.payment_id),
      payment_status = coalesce(p_payment_status, integration.payment_status),
      payment_created_at = case when p_payment_id is not null or p_checkout_url is not null then now() else integration.payment_created_at end,
      last_synced_at = now(), last_error = null, updated_at = now()
  where integration.lead_id = v_outbox.lead_id and integration.empresa_id = v_outbox.empresa_id;
  if not found then raise exception 'integration_context_missing'; end if;

  if v_stage_name is not null then
    select stage.id into v_stage_id
    from public.crm_leads lead
    join public.pipeline_stages stage
      on stage.pipeline_id = lead.pipeline_id and stage.empresa_id = lead.empresa_id
    where lead.id = v_outbox.lead_id and lead.empresa_id = v_outbox.empresa_id
      and stage.name = v_stage_name
    limit 1;
  end if;
  update public.crm_leads lead
  set erp_sync_status = v_status, erp_last_error = null,
      stage_id = coalesce(v_stage_id, lead.stage_id),
      erp_delivery_metadata = coalesce(lead.erp_delivery_metadata, '{}'::jsonb) || v_metadata
  where lead.id = v_outbox.lead_id and lead.empresa_id = v_outbox.empresa_id;
  if not found then raise exception 'lead_not_found'; end if;
  return true;
end;
$$;

create or replace function public.fail_erp_integration_outbox_delivery(
  p_empresa_id uuid, p_outbox_id uuid, p_claim_token uuid, p_error text
)
returns text
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
declare
  v_outbox public.erp_integration_outbox%rowtype;
  v_status text;
  v_error text;
begin
  if auth.role() <> 'service_role' then raise exception 'forbidden'; end if;
  if p_empresa_id is null or p_outbox_id is null or p_claim_token is null then
    raise exception 'invalid_erp_delivery_failure';
  end if;
  v_error := left(regexp_replace(coalesce(p_error, 'erp_delivery_failed'), '[[:cntrl:]]+', ' ', 'g'), 500);
  select * into v_outbox from public.erp_integration_outbox outbox
  where outbox.id = p_outbox_id and outbox.empresa_id = p_empresa_id for update;
  if not found then raise exception 'outbox_not_found'; end if;
  if v_outbox.status = 'delivered' then return 'delivered'; end if;
  if v_outbox.status <> 'processing' or v_outbox.claim_token is distinct from p_claim_token then
    raise exception 'outbox_claim_lost';
  end if;

  v_status := case when v_outbox.attempts >= 10 then 'dead_letter' else 'failed' end;
  update public.erp_integration_outbox outbox
  set status = v_status, last_error = v_error,
      next_attempt_at = case when v_status = 'dead_letter' then outbox.next_attempt_at
        else now() + make_interval(secs => least(3600, 30 * (2 ^ least(greatest(outbox.attempts, 1), 7))::integer)) end,
      dead_lettered_at = case when v_status = 'dead_letter' then now() else null end,
      claimed_at = null, claim_token = null, updated_at = now()
  where outbox.id = v_outbox.id;
  update public.crm_erp_integrations integration
  set status = 'sync_error', last_error = v_error, updated_at = now()
  where integration.lead_id = v_outbox.lead_id and integration.empresa_id = v_outbox.empresa_id;
  if not found then raise exception 'integration_context_missing'; end if;
  update public.crm_leads lead
  set erp_sync_status = 'sync_error', erp_last_error = v_error,
      erp_delivery_metadata = coalesce(lead.erp_delivery_metadata, '{}'::jsonb) || jsonb_build_object(
        'outbox_id', v_outbox.id, 'idempotency_key', v_outbox.idempotency_key,
        'last_failure_at', clock_timestamp(), 'last_failure', v_error
      )
  where lead.id = v_outbox.lead_id and lead.empresa_id = v_outbox.empresa_id;
  if not found then raise exception 'lead_not_found'; end if;
  return v_status;
end;
$$;

revoke all on function public.complete_erp_integration_outbox_delivery(uuid, uuid, uuid, text, text, text, text, text, text, jsonb) from public, anon, authenticated;
grant execute on function public.complete_erp_integration_outbox_delivery(uuid, uuid, uuid, text, text, text, text, text, text, jsonb) to service_role;
revoke all on function public.fail_erp_integration_outbox_delivery(uuid, uuid, uuid, text) from public, anon, authenticated;
grant execute on function public.fail_erp_integration_outbox_delivery(uuid, uuid, uuid, text) to service_role;

create or replace function public.enqueue_erp_integration_outbox_for_service(
  p_empresa_id uuid, p_lead_id uuid, p_action text, p_idempotency_key text,
  p_payload jsonb, p_created_by uuid, p_product_code text, p_product_name text,
  p_amount numeric, p_quantity integer, p_contact_email text, p_document text,
  p_company_name text, p_force_retry boolean default false
)
returns table(outbox_id uuid, outbox_status text, attempts integer, queued boolean, idempotent boolean)
language plpgsql security definer set search_path = pg_catalog, public
as $$
declare v_outbox public.erp_integration_outbox%rowtype; v_existing boolean := false;
begin
  if auth.role() <> 'service_role' then raise exception 'forbidden'; end if;
  if p_empresa_id is null or p_lead_id is null or p_created_by is null
    or p_action not in ('opportunity','close_sale','start_trial','convert_trial')
    or nullif(btrim(p_idempotency_key),'') is null or p_payload is null
    or jsonb_typeof(p_payload) <> 'object' or nullif(btrim(p_product_code),'') is null
    or nullif(btrim(p_product_name),'') is null or p_amount is null or p_amount < 0
    or p_quantity is null or p_quantity < 1 then raise exception 'invalid_erp_enqueue_request'; end if;
  perform 1 from public.crm_leads lead where lead.id=p_lead_id and lead.empresa_id=p_empresa_id;
  if not found then raise exception 'lead_not_found'; end if;
  loop
    select * into v_outbox from public.erp_integration_outbox outbox
     where outbox.empresa_id=p_empresa_id and outbox.idempotency_key=p_idempotency_key for update;
    if found then v_existing := true; exit; end if;
    insert into public.erp_integration_outbox(empresa_id,lead_id,action,idempotency_key,payload,status,created_by)
    values(p_empresa_id,p_lead_id,p_action,p_idempotency_key,p_payload,'pending',p_created_by)
    on conflict(empresa_id,idempotency_key) do nothing returning * into v_outbox;
    exit when found;
  end loop;
  -- Existing commands retain the original payload and context while a worker
  -- may be delivering them. A freshly inserted row must continue below to
  -- initialize crm_erp_integrations and crm_leads atomically.
  if v_existing and (
    v_outbox.lead_id is distinct from p_lead_id
    or v_outbox.action is distinct from p_action
    or v_outbox.payload is distinct from p_payload
  ) then
    raise exception using
      errcode = '23505',
      message = 'erp_idempotency_conflict',
      detail = 'Existing idempotency key belongs to a different lead, action, or payload.';
  end if;
  if v_existing and v_outbox.status='delivered' then return query select v_outbox.id,v_outbox.status,v_outbox.attempts,false,true; return; end if;
  if v_existing and v_outbox.status in ('pending','processing','failed') then return query select v_outbox.id,v_outbox.status,v_outbox.attempts,true,true; return; end if;
  if v_existing and v_outbox.status='dead_letter' and not p_force_retry then return query select v_outbox.id,v_outbox.status,v_outbox.attempts,false,true; return; end if;
  if v_outbox.status='dead_letter' then
    update public.erp_integration_outbox outbox set status='pending',attempts=0,next_attempt_at=now(),last_error=null,
      claimed_at=null,claim_token=null,dead_lettered_at=null,replayed_at=now(),replayed_by=p_created_by,updated_at=now()
    where outbox.id=v_outbox.id returning * into v_outbox;
  end if;
  if not v_existing then
    insert into public.crm_erp_integrations(lead_id,empresa_id,last_action,status,product_code,product_name,amount,quantity,contact_email,document,company_name,last_error)
    values(p_lead_id,p_empresa_id,p_action,'syncing',p_product_code,p_product_name,p_amount,p_quantity,p_contact_email,p_document,p_company_name,null)
    on conflict(lead_id) do update set last_action=excluded.last_action,status='syncing',product_code=excluded.product_code,
      product_name=excluded.product_name,amount=excluded.amount,quantity=excluded.quantity,contact_email=excluded.contact_email,
      document=excluded.document,company_name=excluded.company_name,last_error=null,updated_at=now();
  else
    -- A forced dead-letter replay reuses the immutable original outbox payload
    -- and integration context. New request fields never partially replace it.
    update public.crm_erp_integrations integration
       set status='syncing', last_error=null, updated_at=now()
     where integration.lead_id=v_outbox.lead_id
       and integration.empresa_id=v_outbox.empresa_id;
    if not found then raise exception 'integration_context_missing'; end if;
  end if;
  update public.crm_leads lead set erp_sync_status='syncing',erp_last_error=null,
    erp_delivery_metadata=coalesce(lead.erp_delivery_metadata,'{}'::jsonb)||jsonb_build_object(
      'outbox_id',v_outbox.id,'idempotency_key',v_outbox.idempotency_key,'action',v_outbox.action,'last_enqueued_at',clock_timestamp())
  where lead.id=p_lead_id and lead.empresa_id=p_empresa_id;
  if not found then raise exception 'lead_not_found'; end if;
  return query select v_outbox.id,v_outbox.status,v_outbox.attempts,true,v_existing;
end;
$$;
revoke all on function public.enqueue_erp_integration_outbox_for_service(uuid,uuid,text,text,jsonb,uuid,text,text,numeric,integer,text,text,text,boolean) from public,anon,authenticated;
grant execute on function public.enqueue_erp_integration_outbox_for_service(uuid,uuid,text,text,jsonb,uuid,text,text,numeric,integer,text,text,text,boolean) to service_role;

-- A worker can die after its tenth claim and before it records failure. Recover
-- that expired lease to a visible dead letter before selecting new work; never
-- leave an attempts=10 row permanently invisible to both claim and requeue.
create or replace function public.claim_erp_integration_outbox(
  p_limit integer,
  p_worker_id uuid
)
returns setof public.erp_integration_outbox
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
begin
  if auth.role() <> 'service_role' then
    raise exception 'forbidden';
  end if;
  if p_limit is null or p_limit < 1 or p_limit > 100 or p_worker_id is null then
    raise exception 'invalid_claim_request';
  end if;

  with expired as (
    update public.erp_integration_outbox as outbox
       set status = 'dead_letter',
           dead_lettered_at = now(),
           claimed_at = null,
           claim_token = null,
           next_attempt_at = null,
           last_error = coalesce(outbox.last_error, 'worker_lease_expired_after_max_attempts'),
           updated_at = now()
     where outbox.status = 'processing'
       and outbox.attempts >= 10
       and (outbox.claimed_at is null or outbox.claimed_at < now() - interval '10 minutes')
     returning outbox.id, outbox.empresa_id, outbox.lead_id, outbox.idempotency_key
  ), integration_reconciled as (
    update public.crm_erp_integrations as integration
       set status = 'sync_error',
           last_error = 'worker_lease_expired_after_max_attempts',
           updated_at = now()
      from expired
     where integration.lead_id = expired.lead_id
       and integration.empresa_id = expired.empresa_id
     returning integration.lead_id
  )
  update public.crm_leads as lead
     set erp_sync_status = 'sync_error',
         erp_last_error = 'worker_lease_expired_after_max_attempts',
         erp_delivery_metadata = coalesce(lead.erp_delivery_metadata, '{}'::jsonb)
           || jsonb_build_object(
             'outbox_id', expired.id,
             'idempotency_key', expired.idempotency_key,
             'recovered_at', clock_timestamp(),
             'recovery', 'worker_lease_expired_after_max_attempts'
           )
    from expired
   where lead.id = expired.lead_id
     and lead.empresa_id = expired.empresa_id;

  return query
  with eligible as (
    select outbox.id
      from public.erp_integration_outbox as outbox
      join public.erp_company_adapters as adapter
        on adapter.empresa_id = outbox.empresa_id
       and adapter.enabled
       and adapter.status in ('ready', 'degraded')
     where outbox.attempts < 10
       and (
         (outbox.status in ('pending', 'failed') and outbox.next_attempt_at <= now())
         or (
           outbox.status = 'processing'
           and (outbox.claimed_at is null or outbox.claimed_at < now() - interval '10 minutes')
         )
       )
     order by outbox.created_at
     for update of outbox skip locked
     limit p_limit
  ), claimed as (
    update public.erp_integration_outbox as outbox
       set status = 'processing',
           attempts = outbox.attempts + 1,
           claimed_at = now(),
           claim_token = p_worker_id,
           updated_at = now(),
           last_error = case
             when outbox.status = 'processing'
               then coalesce(outbox.last_error, 'worker_claim_recovered')
             else outbox.last_error
           end
      from eligible
     where outbox.id = eligible.id
     returning outbox.*
  )
  select * from claimed;
end;
$$;
revoke all on function public.claim_erp_integration_outbox(integer, uuid) from public, anon, authenticated;
grant execute on function public.claim_erp_integration_outbox(integer, uuid) to service_role;

commit;
