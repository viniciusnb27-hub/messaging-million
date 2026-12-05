begin;

-- Production-only history brought into the repository on 2026-10-23. Production
-- (cuzhggjtfamlhdvbzafj) has this version recorded with these statements in
-- supabase_migrations.schema_migrations. Production already has this version, so
-- this file is never re-applied there; it exists only so a replay from zero
-- (CI db-local) matches production.
-- DML removed: none.
-- Note: the stage label 'ConversÃ£o / fechamento' is kept byte-for-byte as
-- recorded in production (double-encoded UTF-8). A later version redefines
-- this function.

alter table public.crm_erp_integrations
  add column if not exists erp_tenant_id uuid,
  add column if not exists currency text not null default 'BRL'
    check (currency = 'BRL'),
  add column if not exists last_event_occurred_at timestamptz,
  add column if not exists last_event_id text;

alter table public.erp_webhook_events
  add column if not exists payload_hash text,
  add column if not exists schema_version integer not null default 1,
  add column if not exists occurred_at timestamptz,
  add column if not exists processed_at timestamptz;

create index if not exists erp_webhook_events_empresa_occurred_idx
  on public.erp_webhook_events (empresa_id, occurred_at desc);

create or replace function public.apply_erp_crm_webhook_event(
  p_event jsonb,
  p_payload_hash text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_event_id text := nullif(btrim(p_event->>'eventId'), '');
  v_lead_id uuid := nullif(p_event->>'externalLeadId', '')::uuid;
  v_empresa_id uuid := nullif(p_event->>'crmEmpresaId', '')::uuid;
  v_erp_tenant_id uuid := nullif(p_event->>'tenantId', '')::uuid;
  v_status text := nullif(btrim(p_event->>'status'), '');
  v_normalized_status text;
  v_occurred_at timestamptz := nullif(p_event->>'occurredAt', '')::timestamptz;
  v_amount_cents bigint := nullif(p_event->>'amountCents', '')::bigint;
  v_currency text := upper(coalesce(nullif(p_event->>'currency', ''), 'BRL'));
  v_existing_hash text;
  v_current_status text;
  v_last_occurred_at timestamptz;
  v_existing_erp_tenant_id uuid;
  v_expected_amount_cents bigint;
  v_pipeline_id uuid;
  v_stage_id uuid;
  v_stage_name text;
begin
  if v_event_id is null
     or length(v_event_id) < 8
     or p_payload_hash !~ '^[0-9a-f]{64}$'
     or v_lead_id is null
     or v_empresa_id is null
     or v_erp_tenant_id is null
     or v_occurred_at is null
     or v_status not in (
       'sale_pending_approval', 'sold_pending_payment', 'trial_active',
       'trial_consumed', 'won', 'lost', 'cancelled'
     )
     or coalesce(nullif(p_event->>'schemaVersion', '')::integer, 2) <> 2 then
    raise exception 'ERP_EVENT_INVALIDO' using errcode = '22023';
  end if;

  -- Serialize equal event IDs before checking idempotency. Without this lock,
  -- two concurrent deliveries can both miss the first SELECT and race on the
  -- unique constraint instead of returning the intended idempotent response.
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_event_id, 0));

  select payload_hash into v_existing_hash
    from public.erp_webhook_events
   where event_id = v_event_id;
  if found then
    if v_existing_hash is distinct from p_payload_hash then
      raise exception 'ERP_EVENT_ID_REUTILIZADO' using errcode = '23505';
    end if;
    return jsonb_build_object('accepted', true, 'eventId', v_event_id, 'idempotent', true);
  end if;

  select lead.pipeline_id, integration.status, integration.last_event_occurred_at, integration.erp_tenant_id,
         round(coalesce(integration.amount, 0) * 100)::bigint
    into v_pipeline_id, v_current_status, v_last_occurred_at, v_existing_erp_tenant_id, v_expected_amount_cents
    from public.crm_leads lead
    join public.crm_erp_integrations integration
      on integration.lead_id = lead.id and integration.empresa_id = lead.empresa_id
   where lead.id = v_lead_id
     and lead.empresa_id = v_empresa_id
   for update of integration;
  if not found then
    raise exception 'ERP_LEAD_TENANT_NAO_ENCONTRADO' using errcode = 'P0002';
  end if;
  if v_existing_erp_tenant_id is not null and v_existing_erp_tenant_id <> v_erp_tenant_id then
    raise exception 'ERP_TENANT_DIVERGENTE' using errcode = '22023';
  end if;

  if v_last_occurred_at is not null and v_occurred_at <= v_last_occurred_at then
    insert into public.erp_webhook_events
      (event_id, lead_id, empresa_id, event_status, payload_hash, schema_version, occurred_at, processed_at)
    values
      (v_event_id, v_lead_id, v_empresa_id, v_status, p_payload_hash,
       coalesce(nullif(p_event->>'schemaVersion', '')::integer, 2), v_occurred_at, now());
    return jsonb_build_object('accepted', true, 'eventId', v_event_id, 'idempotent', false, 'ignored', 'stale_event');
  end if;

  if v_status = 'won' then
    if nullif(btrim(p_event->>'paymentConfirmedAt'), '') is null
       or v_amount_cents is null or v_amount_cents <= 0 then
      raise exception 'ERP_PAYMENT_CONFIRMATION_INCOMPLETA' using errcode = '22023';
    end if;
    if v_currency <> 'BRL' or v_expected_amount_cents <> v_amount_cents then
      raise exception 'ERP_PAYMENT_VALUE_DIVERGENTE' using errcode = '22023';
    end if;
  end if;

  if v_current_status = 'won' and v_status not in ('won', 'cancelled') then
    raise exception 'ERP_STATUS_REGRESSION' using errcode = '22023';
  end if;
  if v_current_status in ('lost', 'cancelled') and v_status not in ('lost', 'cancelled') then
    raise exception 'ERP_STATUS_TERMINAL' using errcode = '22023';
  end if;

  v_normalized_status := case when v_status = 'trial_consumed' then 'conversion_pending' else v_status end;
  v_stage_name := case v_status
    when 'sale_pending_approval' then 'Aguardando ERP'
    when 'sold_pending_payment' then 'Aguardando pagamento'
    when 'trial_active' then 'Trial ativo'
    when 'trial_consumed' then 'ConversÃ£o / fechamento'
    when 'won' then 'Ativo / ganho'
    when 'lost' then 'Perdido / cancelado'
    when 'cancelled' then 'Perdido / cancelado'
  end;

  insert into public.erp_webhook_events
    (event_id, lead_id, empresa_id, event_status, payload_hash, schema_version, occurred_at, processed_at)
  values
    (v_event_id, v_lead_id, v_empresa_id, v_status, p_payload_hash,
     coalesce(nullif(p_event->>'schemaVersion', '')::integer, 2), v_occurred_at, now());

  update public.crm_erp_integrations
     set status = v_normalized_status,
         erp_tenant_id = coalesce(erp_tenant_id, v_erp_tenant_id),
         currency = v_currency,
         erp_customer_id = coalesce(p_event->>'customerId', erp_customer_id),
         erp_opportunity_id = coalesce(p_event->>'opportunityId', erp_opportunity_id),
         erp_subscription_id = coalesce(p_event->>'subscriptionId', erp_subscription_id),
         payment_confirmed_at = coalesce(nullif(p_event->>'paymentConfirmedAt', '')::timestamptz, payment_confirmed_at),
         payment_id = coalesce(p_event->>'paymentId', payment_id),
         payment_status = coalesce(p_event->>'paymentStatus', case when v_status='won' then 'confirmed' else payment_status end),
         checkout_url = coalesce(p_event->>'checkoutUrl', checkout_url),
         payment_created_at = coalesce(nullif(p_event->>'paymentCreatedAt', '')::timestamptz, payment_created_at),
         last_event_occurred_at = greatest(coalesce(last_event_occurred_at, '-infinity'::timestamptz), v_occurred_at),
         last_event_id = v_event_id,
         last_error = null,
         last_synced_at = now()
   where lead_id = v_lead_id and empresa_id = v_empresa_id;

  update public.crm_leads
     set erp_sync_status = v_normalized_status, erp_last_error = null
   where id = v_lead_id and empresa_id = v_empresa_id;

  select stage.id into v_stage_id
    from public.pipeline_stages stage
   where stage.pipeline_id = v_pipeline_id
     and stage.empresa_id = v_empresa_id
     and stage.name = v_stage_name
   limit 1;
  if v_stage_id is not null then
    update public.crm_leads
       set stage_id = v_stage_id
     where id = v_lead_id and empresa_id = v_empresa_id;
  end if;

  return jsonb_build_object('accepted', true, 'eventId', v_event_id, 'idempotent', false);
end;
$$;

revoke all on function public.apply_erp_crm_webhook_event(jsonb, text)
  from public, anon, authenticated;
grant execute on function public.apply_erp_crm_webhook_event(jsonb, text) to service_role;

commit;
