begin;

-- Production-only history brought into the repository on 2026-10-23. Production
-- (cuzhggjtfamlhdvbzafj) has this version recorded with these statements in
-- supabase_migrations.schema_migrations. Production already has this version, so
-- this file is never re-applied there; it exists only so a replay from zero
-- (CI db-local) matches production.
-- DML removed: none.

-- EVA.Final: forward-only correction of mojibake in active function definitions.
-- Historical migrations remain immutable. CREATE OR REPLACE retains existing function ownership and grants.
-- Each body below is extracted from the newest local definition, changing only lines that contain mojibake.

-- Source: supabase/migrations/20260718172839_legacy_tenant_defaults.sql:58; identity: private.crm_assign_campaign_empresa
create or replace function private.crm_assign_campaign_empresa()
returns trigger
language plpgsql
security definer
set search_path = public, private
as $$
declare
  v_empresas uuid[];
begin
  if new.empresa_id is not null then
    return new;
  end if;

  select array_agg(member.empresa_id order by member.empresa_id)
    into v_empresas
  from public.crm_empresa_members member
  where member.user_id = new.user_id
    and member.active;

  if cardinality(v_empresas) = 1 then
    new.empresa_id := v_empresas[1];
  elsif coalesce(cardinality(v_empresas), 0) = 0 then
    new.empresa_id := private.crm_default_empresa_id();
  else
    raise exception 'A empresa deve ser informada para usuários com mais de uma empresa';
  end if;

  if new.empresa_id is null then
    raise exception 'A empresa deve ser informada para a campanha';
  end if;

  return new;
end;
$$;

-- Source: supabase/migrations/20260722062326_crm_erp_webhook_transactional_contract.sql:19; identity: public.apply_erp_crm_webhook_event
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
    when 'trial_consumed' then 'Conversão / fechamento'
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

-- Source: supabase/migrations/20260720231233_crm_inbound_lead_queues.sql:84; identity: public.claim_crm_lead_from_queue
create or replace function public.claim_crm_lead_from_queue(p_lead_id uuid)
returns public.crm_leads
language plpgsql
security definer
set search_path = public, private
as $$
declare
  lead_row public.crm_leads;
begin
  select * into lead_row
  from public.crm_leads
  where id = p_lead_id
  for update;

  if lead_row.id is null then raise exception 'Lead não encontrado' using errcode = 'P0002'; end if;
  if not private.crm_has_empresa_access(lead_row.empresa_id) then
    raise exception 'Acesso à empresa não autorizado' using errcode = '42501';
  end if;
  if lead_row.assigned_seller_id is not null or lead_row.lead_queue_id is null then
    raise exception 'Lead não está disponível para retirada' using errcode = 'P0001';
  end if;
  if not exists (
    select 1
    from public.crm_lead_intake_queue_members member
    join public.crm_empresa_members empresa_member
      on empresa_member.empresa_id = lead_row.empresa_id
     and empresa_member.user_id = member.seller_user_id
     and empresa_member.active
    join public.pipeline_sellers seller
      on seller.pipeline_id = lead_row.pipeline_id
     and seller.seller_id = member.seller_user_id
    where member.queue_id = lead_row.lead_queue_id
      and member.seller_user_id = auth.uid()
      and member.active
  ) then
    raise exception 'Vendedor não faz parte desta fila' using errcode = '42501';
  end if;

  update public.crm_leads
  set assigned_seller_id = auth.uid(),
      claimed_from_queue_id = lead_queue_id,
      lead_queue_id = null,
      claimed_at = now(),
      updated_at = now()
  where id = lead_row.id
  returning * into lead_row;

  insert into public.crm_lead_audit_events (empresa_id, lead_id, actor_user_id, source, action, metadata)
  values (lead_row.empresa_id, lead_row.id, auth.uid(), 'crm_queue', 'lead_claimed',
    jsonb_build_object('queue_id', lead_row.claimed_from_queue_id));

  return lead_row;
end;
$$;

-- Source: supabase/migrations/20260714040022_create_report_presets_and_delivery_schedules.sql:138; identity: public.complete_report_delivery_schedule
CREATE OR REPLACE FUNCTION public.complete_report_delivery_schedule(
  p_schedule_id uuid,
  p_worker_id uuid,
  p_success boolean,
  p_error text DEFAULT NULL
)
RETURNS public.report_delivery_schedules
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  schedule_row public.report_delivery_schedules;
  local_now timestamp;
  local_candidate timestamp;
  days_to_add integer;
BEGIN
  SELECT * INTO schedule_row
  FROM public.report_delivery_schedules
  WHERE id = p_schedule_id
    AND claim_token = p_worker_id
  FOR UPDATE;

  IF schedule_row.id IS NULL THEN
    RAISE EXCEPTION 'report schedule claim lost' USING ERRCODE = 'P0002';
  END IF;

  IF NOT p_success THEN
    UPDATE public.report_delivery_schedules
    SET claimed_at = NULL,
        claim_token = NULL,
        failure_count = failure_count + 1,
        last_error = left(COALESCE(p_error, 'Falha ao preparar o relatório.'), 240),
        next_run_at = now() + interval '5 minutes'
    WHERE id = schedule_row.id
    RETURNING * INTO schedule_row;
    RETURN schedule_row;
  END IF;

  local_now := now() AT TIME ZONE schedule_row.timezone;
  local_candidate := date_trunc('day', local_now) + make_interval(hours => schedule_row.local_hour);
  IF schedule_row.cadence = 'daily' THEN
    IF local_candidate <= local_now THEN local_candidate := local_candidate + interval '1 day'; END IF;
  ELSE
    days_to_add := (schedule_row.weekday - extract(dow FROM local_now)::integer + 7) % 7;
    local_candidate := local_candidate + make_interval(days => days_to_add);
    IF local_candidate <= local_now THEN local_candidate := local_candidate + interval '7 days'; END IF;
  END IF;

  UPDATE public.report_delivery_schedules
  SET claimed_at = NULL,
      claim_token = NULL,
      failure_count = 0,
      last_error = NULL,
      last_enqueued_at = now(),
      next_run_at = local_candidate AT TIME ZONE schedule_row.timezone
  WHERE id = schedule_row.id
  RETURNING * INTO schedule_row;
  RETURN schedule_row;
END;
$$;

-- Source: supabase/migrations/20260713024521_create_inbound_routing_conflicts.sql:156; identity: public.control_blast_campaign
CREATE OR REPLACE FUNCTION public.control_blast_campaign(
  p_campaign_id uuid,
  p_action text
)
RETURNS public.blast_campaigns
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  campaign_row public.blast_campaigns;
BEGIN
  IF p_action NOT IN ('pause', 'cancel') THEN
    RAISE EXCEPTION 'Invalid campaign action';
  END IF;

  SELECT * INTO campaign_row
  FROM public.blast_campaigns
  WHERE id = p_campaign_id
  FOR UPDATE;

  IF campaign_row.id IS NULL
    OR campaign_row.user_id <> (select auth.uid()) THEN
    RAISE EXCEPTION 'Campaign not found';
  END IF;

  IF p_action = 'pause' THEN
    UPDATE public.blast_campaigns
    SET status = 'paused',
        error_message = NULL
    WHERE id = p_campaign_id
      AND status = 'running'
    RETURNING * INTO campaign_row;
  ELSE
    UPDATE public.blast_contacts
    SET status = 'cancelled',
        next_attempt_at = NULL,
        claimed_at = NULL,
        claim_token = NULL,
        error_message = 'Cancelado pelo usuário'
    WHERE campaign_id = p_campaign_id
      AND status = 'pending';

    UPDATE public.blast_contacts
    SET metadata = jsonb_set(
          COALESCE(metadata, '{}'::jsonb),
          '{cancel_requested}',
          'true'::jsonb,
          true
        )
    WHERE campaign_id = p_campaign_id
      AND status = 'processing';

    IF EXISTS (
      SELECT 1 FROM public.blast_contacts
      WHERE campaign_id = p_campaign_id
        AND status = 'processing'
    ) THEN
      UPDATE public.blast_campaigns
      SET status = 'paused',
          completed_at = NULL,
          error_message = 'Cancelamento em andamento; envios já iniciados podem ser concluídos.'
      WHERE id = p_campaign_id
        AND status IN ('pending', 'running', 'paused', 'error')
      RETURNING * INTO campaign_row;
    ELSE
      UPDATE public.blast_campaigns
      SET status = 'completed',
          completed_at = now(),
          error_message = 'Campanha cancelada pelo usuário.'
      WHERE id = p_campaign_id
        AND status IN ('pending', 'running', 'paused', 'error')
      RETURNING * INTO campaign_row;
    END IF;
  END IF;

  IF campaign_row.id IS NULL THEN
    RAISE EXCEPTION 'Campaign cannot transition from its current status';
  END IF;

  RETURN campaign_row;
END;
$$;

-- Source: supabase/migrations/20260714032141_create_email_delivery_foundation.sql:353; identity: public.control_email_campaign
CREATE OR REPLACE FUNCTION public.control_email_campaign(
  p_campaign_id uuid,
  p_action text
)
RETURNS public.email_campaigns
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  campaign_row public.email_campaigns;
BEGIN
  IF p_action NOT IN ('pause', 'cancel') THEN
    RAISE EXCEPTION 'invalid email campaign action' USING ERRCODE = '22023';
  END IF;
  SELECT * INTO campaign_row FROM public.email_campaigns WHERE id = p_campaign_id FOR UPDATE;
  IF campaign_row.id IS NULL OR campaign_row.user_id <> (SELECT auth.uid()) THEN
    RAISE EXCEPTION 'email campaign not found' USING ERRCODE = 'P0002';
  END IF;

  IF p_action = 'pause' THEN
    UPDATE public.email_campaigns
    SET status = 'paused', error_message = NULL
    WHERE id = p_campaign_id AND status IN ('scheduled', 'running')
    RETURNING * INTO campaign_row;
  ELSE
    UPDATE public.email_delivery_outbox
    SET status = 'cancelled', next_attempt_at = NULL, claimed_at = NULL, claim_token = NULL,
        last_error = 'Cancelado pelo usuário'
    WHERE campaign_id = p_campaign_id AND status = 'pending';
    UPDATE public.email_campaign_recipients
    SET status = 'cancelled'
    WHERE campaign_id = p_campaign_id AND status IN ('pending', 'queued');
    UPDATE public.email_campaigns
    SET status = 'cancelled', completed_at = now(), error_message = 'Campanha cancelada pelo usuário.'
    WHERE id = p_campaign_id
    RETURNING * INTO campaign_row;
  END IF;

  IF campaign_row.id IS NULL THEN
    RAISE EXCEPTION 'email campaign cannot transition from its current status' USING ERRCODE = '22023';
  END IF;
  RETURN campaign_row;
END;
$$;

-- Source: supabase/migrations/20260719055107_seller_workforce_presence_and_routing.sql:185; identity: public.crm_assign_lead_to_seller
create or replace function public.crm_assign_lead_to_seller(p_lead_id uuid, p_seller_id uuid)
returns uuid
language plpgsql
security definer
set search_path = public, private
as $$
declare v_lead public.crm_leads; v_before uuid;
begin
  if auth.uid() is null or not private.has_role(auth.uid(), 'admin'::public.app_role) then raise exception 'Apenas administradores podem distribuir leads.' using errcode='42501'; end if;
  select * into v_lead from public.crm_leads where id=p_lead_id for update;
  if not found then raise exception 'Lead não encontrado.' using errcode='P0002'; end if;
  if not exists (select 1 from public.pipeline_sellers ps join public.crm_empresa_members em on em.user_id=ps.seller_id and em.empresa_id=v_lead.empresa_id and em.active where ps.pipeline_id=v_lead.pipeline_id and ps.seller_id=p_seller_id and ps.empresa_id=v_lead.empresa_id) then raise exception 'Vendedor não habilitado neste pipeline.' using errcode='42501'; end if;
  v_before:=v_lead.assigned_seller_id;
  update public.crm_leads set assigned_seller_id=p_seller_id where id=p_lead_id;
  insert into public.crm_lead_audit_events (empresa_id,lead_id,actor_user_id,source,action,metadata) values (v_lead.empresa_id,p_lead_id,auth.uid(),'crm_master','seller_assigned',jsonb_build_object('previous_seller_id',v_before,'seller_id',p_seller_id));
  return p_seller_id;
end;
$$;

-- Source: supabase/migrations/20260802223000_eva_final_operation_rpc_scope.sql:5; identity: public.crm_register_manual_sale
create or replace function public.crm_register_manual_sale(
  p_empresa_id uuid,
  p_customer_name text,
  p_customer_phone text,
  p_product_name text,
  p_gross_amount numeric,
  p_notes text default '',
  p_lead_id uuid default null
)
returns uuid
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_sale_id uuid;
begin
  if auth.uid() is null then
    raise exception 'Sessao obrigatoria.' using errcode = '42501';
  end if;

  if not exists (
    select 1
    from public.crm_empresa_members member
    join public.crm_empresas empresa on empresa.id = member.empresa_id
    where member.empresa_id = p_empresa_id
      and member.user_id = auth.uid()
      and member.active
      and empresa.active
      and member.role::text = 'seller'
  ) then
    raise exception 'Vendedor nao autorizado nesta operacao.' using errcode = '42501';
  end if;

  if coalesce(length(trim(p_customer_name)), 0) < 2
    or coalesce(length(trim(p_product_name)), 0) < 2
    or coalesce(p_gross_amount, 0) <= 0
  then
    raise exception 'Informe cliente, produto e valor valido.' using errcode = '22023';
  end if;

  if p_lead_id is not null and not exists (
    select 1
    from public.crm_leads lead
    where lead.id = p_lead_id
      and lead.empresa_id = p_empresa_id
      and lead.assigned_seller_id = auth.uid()
  ) then
    raise exception 'Lead nao autorizado nesta operacao.' using errcode = '42501';
  end if;

  insert into public.crm_manual_sales (
    empresa_id,
    seller_id,
    lead_id,
    customer_name,
    customer_phone,
    product_name,
    gross_amount,
    notes
  )
  values (
    p_empresa_id,
    auth.uid(),
    p_lead_id,
    trim(p_customer_name),
    nullif(trim(coalesce(p_customer_phone, '')), ''),
    trim(p_product_name),
    p_gross_amount,
    trim(coalesce(p_notes, ''))
  )
  returning id into v_sale_id;

  insert into public.crm_lead_audit_events (
    empresa_id,
    lead_id,
    actor_user_id,
    source,
    action,
    metadata
  )
  values (
    p_empresa_id,
    p_lead_id,
    auth.uid(),
    'seller_workspace',
    'manual_sale_submitted',
    jsonb_build_object('manual_sale_id', v_sale_id)
  );

  return v_sale_id;
end;
$$;

-- Source: supabase/migrations/20260729170110_mobi_online_hybrid_sales_routing.sql:107; identity: public.crm_set_seller_presence
create or replace function public.crm_set_seller_presence(
  p_empresa_id uuid,
  p_status text default 'online'
)
returns void
language plpgsql
security definer
set search_path = public, private
as $$
begin
  if auth.uid() is null then
    raise exception 'Sessao obrigatoria.' using errcode = '42501';
  end if;
  if p_status not in ('online', 'away', 'offline') then
    raise exception 'Status de presenca invalido.' using errcode = '22023';
  end if;
  if not exists (
    select 1
    from public.crm_empresa_members member
    join public.pipeline_sellers seller
      on seller.empresa_id = member.empresa_id
     and seller.seller_id = member.user_id
    join public.pipelines pipeline
      on pipeline.id = seller.pipeline_id
     and pipeline.empresa_id = member.empresa_id
    where member.empresa_id = p_empresa_id
      and member.user_id = auth.uid()
      and member.active
  ) then
    raise exception 'Usuario nao habilitado para vender nesta operacao.' using errcode = '42501';
  end if;

  insert into public.seller_presence (empresa_id, seller_id, status, last_seen_at, updated_at)
  values (p_empresa_id, auth.uid(), p_status, now(), now())
  on conflict (empresa_id, seller_id) do update
    set status = excluded.status,
        last_seen_at = now(),
        updated_at = now();
end;
$$;

-- Source: supabase/migrations/20260714032141_create_email_delivery_foundation.sql:562; identity: public.get_email_operational_report
CREATE OR REPLACE FUNCTION public.get_email_operational_report(
  p_filters jsonb DEFAULT '{}'::jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_from timestamptz := COALESCE(NULLIF(p_filters ->> 'from', '')::timestamptz, date_trunc('month', now()));
  v_to timestamptz := COALESCE(NULLIF(p_filters ->> 'to', '')::timestamptz, now());
  v_campaign_id uuid := NULLIF(p_filters ->> 'campaign_id', '')::uuid;
  v_category text := NULLIF(lower(trim(COALESCE(p_filters ->> 'category', ''))), '');
  v_ddd text := NULLIF(regexp_replace(COALESCE(p_filters ->> 'ddd', ''), '\\D', '', 'g'), '');
  v_state text := NULLIF(upper(trim(COALESCE(p_filters ->> 'state', ''))), '');
  v_macro_region text := NULLIF(lower(trim(COALESCE(p_filters ->> 'macro_region', ''))), '');
  v_statuses jsonb := CASE WHEN jsonb_typeof(p_filters -> 'statuses') = 'array' THEN p_filters -> 'statuses' ELSE '[]'::jsonb END;
BEGIN
  IF (SELECT auth.uid()) IS NULL THEN
    RAISE EXCEPTION 'authentication required' USING ERRCODE = '42501';
  END IF;
  IF v_to < v_from THEN
    RAISE EXCEPTION 'report end must not precede report start' USING ERRCODE = '22007';
  END IF;
  IF v_category IS NOT NULL AND v_category NOT IN ('marketing', 'transactional') THEN
    RAISE EXCEPTION 'invalid email campaign category' USING ERRCODE = '22023';
  END IF;
  RETURN (
    WITH facts AS (
      SELECT
        outbox.id, outbox.campaign_id, campaign.name AS campaign_name, outbox.status,
        COALESCE(outbox.delivered_at, outbox.accepted_at, outbox.last_attempt_at, outbox.created_at) AS event_at,
        recipient.ddd, recipient.state, recipient.macro_region
      FROM public.email_delivery_outbox outbox
      JOIN public.email_campaigns campaign ON campaign.id = outbox.campaign_id
      LEFT JOIN public.email_campaign_recipients recipient ON recipient.id = outbox.recipient_id
      WHERE outbox.user_id = (SELECT auth.uid())
        AND COALESCE(outbox.delivered_at, outbox.accepted_at, outbox.last_attempt_at, outbox.created_at) BETWEEN v_from AND v_to
        AND (v_campaign_id IS NULL OR outbox.campaign_id = v_campaign_id)
        AND (v_category IS NULL OR campaign.category = v_category)
        AND (v_ddd IS NULL OR recipient.ddd = v_ddd)
        AND (v_state IS NULL OR recipient.state = v_state)
        AND (v_macro_region IS NULL OR recipient.macro_region = v_macro_region)
        AND (jsonb_array_length(v_statuses) = 0 OR EXISTS (
          SELECT 1 FROM jsonb_array_elements_text(v_statuses) selected(status)
          WHERE selected.status = outbox.status
        ))
    ), summary AS (
      SELECT
        count(*)::integer AS total_contacts,
        count(*) FILTER (WHERE status IN ('accepted', 'delivered'))::integer AS prospected,
        count(*) FILTER (WHERE status = 'delivered')::integer AS delivered,
        count(*) FILTER (WHERE status = 'bounced')::integer AS bounced,
        count(*) FILTER (WHERE status = 'complained')::integer AS complained,
        count(*) FILTER (WHERE status = 'suppressed')::integer AS suppressed,
        count(*) FILTER (WHERE status = 'delivery_unknown')::integer AS delivery_unknown
      FROM facts
    ), daily AS (
      SELECT day::date AS date,
        count(fact.id) FILTER (WHERE fact.status IN ('accepted', 'delivered'))::integer AS prospected,
        0::integer AS replies,
        0::integer AS clinic_accounts
      FROM generate_series(v_from::date, v_to::date, interval '1 day') day
      LEFT JOIN facts fact ON fact.event_at::date = day::date
      GROUP BY day
      ORDER BY day
    ), campaign_rows AS (
      SELECT campaign_id, max(campaign_name) AS campaign_name,
        count(*)::integer AS total_contacts,
        count(*) FILTER (WHERE status IN ('accepted', 'delivered'))::integer AS prospected,
        count(*) FILTER (WHERE status = 'bounced')::integer AS errors,
        count(*) FILTER (WHERE status = 'delivery_unknown')::integer AS delivery_unknown
      FROM facts GROUP BY campaign_id
    ), geography_rows AS (
      SELECT COALESCE(NULLIF(ddd, ''), 'Não identificado') AS ddd,
        COALESCE(state, 'Não identificado') AS state,
        COALESCE(macro_region, 'nao-identificado') AS macro_region,
        count(*)::integer AS total_contacts,
        count(*) FILTER (WHERE status IN ('accepted', 'delivered'))::integer AS prospected
      FROM facts GROUP BY ddd, state, macro_region
    )
    SELECT jsonb_build_object(
      'summary', (SELECT jsonb_build_object(
        'total_contacts', total_contacts, 'prospected', prospected,
        'delivered', delivered, 'bounced', bounced, 'complained', complained,
        'suppressed', suppressed, 'delivery_unknown', delivery_unknown,
        'replies', 0, 'clinic_accounts', 0, 'reply_rate', 0, 'conversion_rate', 0
      ) FROM summary),
      'daily', COALESCE((SELECT jsonb_agg(to_jsonb(daily) ORDER BY date) FROM daily), '[]'::jsonb),
      'by_agent', '[]'::jsonb,
      'by_campaign', COALESCE((SELECT jsonb_agg(jsonb_build_object(
        'campaign_id', campaign_id, 'campaign_name', campaign_name, 'total_contacts', total_contacts,
        'prospected', prospected, 'errors', errors, 'delivery_unknown', delivery_unknown,
        'replies', 0, 'clinic_accounts', 0, 'reply_rate', 0, 'conversion_rate', 0
      ) ORDER BY campaign_name) FROM campaign_rows), '[]'::jsonb),
      'by_geography', COALESCE((SELECT jsonb_agg(jsonb_build_object(
        'ddd', ddd, 'state', state, 'macro_region', macro_region, 'total_contacts', total_contacts,
        'prospected', prospected, 'replies', 0, 'clinic_accounts', 0,
        'reply_rate', 0, 'conversion_rate', 0
      ) ORDER BY macro_region, state, ddd) FROM geography_rows), '[]'::jsonb),
      'filtered_records', COALESCE((SELECT jsonb_agg(jsonb_build_object(
        'campaign_name', campaign_name, 'agent_name', 'E-mail', 'device_name', NULL,
        'status', status, 'event_at', event_at, 'ddd', COALESCE(NULLIF(ddd, ''), 'Não identificado'),
        'state', COALESCE(state, 'Não identificado'), 'macro_region', COALESCE(macro_region, 'Não identificado')
      ) ORDER BY event_at DESC) FROM (SELECT * FROM facts ORDER BY event_at DESC LIMIT 10000) records), '[]'::jsonb),
      'records_truncated', (SELECT count(*) > 10000 FROM facts),
      'filter_options', jsonb_build_object(
        'campaigns', COALESCE((SELECT jsonb_agg(jsonb_build_object('id', id, 'name', name) ORDER BY name)
          FROM public.email_campaigns WHERE user_id = (SELECT auth.uid())), '[]'::jsonb),
        'agents', '[]'::jsonb, 'devices', '[]'::jsonb,
        'statuses', jsonb_build_array('pending', 'sending', 'accepted', 'delivered', 'bounced', 'complained', 'suppressed', 'failed', 'delivery_unknown', 'cancelled'),
        'ddds', COALESCE((SELECT jsonb_agg(ddd ORDER BY ddd) FROM (SELECT DISTINCT ddd FROM facts WHERE ddd IS NOT NULL AND ddd <> '') opts), '[]'::jsonb),
        'states', COALESCE((SELECT jsonb_agg(state ORDER BY state) FROM (SELECT DISTINCT state FROM facts WHERE state IS NOT NULL) opts), '[]'::jsonb),
        'macro_regions', COALESCE((SELECT jsonb_agg(macro_region ORDER BY macro_region) FROM (SELECT DISTINCT macro_region FROM facts WHERE macro_region IS NOT NULL) opts), '[]'::jsonb)
      )
    )
  );
END;
$$;

-- Source: supabase/migrations/20260714040022_create_report_presets_and_delivery_schedules.sql:205; identity: public.get_scheduled_report_snapshot
CREATE OR REPLACE FUNCTION public.get_scheduled_report_snapshot(
  p_user_id uuid,
  p_channel text,
  p_filters jsonb DEFAULT '{}'::jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_from timestamptz := COALESCE(NULLIF(p_filters ->> 'from', '')::timestamptz, date_trunc('month', now()));
  v_to timestamptz := COALESCE(NULLIF(p_filters ->> 'to', '')::timestamptz, now());
  v_campaign_id uuid := NULLIF(p_filters ->> 'campaign_id', '')::uuid;
  v_agent_id uuid := NULLIF(p_filters ->> 'agent_id', '')::uuid;
  v_device_id uuid := NULLIF(p_filters ->> 'device_id', '')::uuid;
  v_category text := NULLIF(lower(trim(COALESCE(p_filters ->> 'category', ''))), '');
  v_ddd text := NULLIF(regexp_replace(COALESCE(p_filters ->> 'ddd', ''), '\D', '', 'g'), '');
  v_state text := NULLIF(upper(trim(COALESCE(p_filters ->> 'state', ''))), '');
  v_macro_region text := NULLIF(lower(trim(COALESCE(p_filters ->> 'macro_region', ''))), '');
  v_statuses jsonb := CASE WHEN jsonb_typeof(p_filters -> 'statuses') = 'array' THEN p_filters -> 'statuses' ELSE '[]'::jsonb END;
BEGIN
  IF (SELECT auth.role()) <> 'service_role' THEN
    RAISE EXCEPTION 'service role required' USING ERRCODE = '42501';
  END IF;
  IF p_channel NOT IN ('whatsapp', 'email') THEN
    RAISE EXCEPTION 'invalid report channel' USING ERRCODE = '22023';
  END IF;
  IF v_to < v_from THEN
    RAISE EXCEPTION 'report end must not precede report start' USING ERRCODE = '22007';
  END IF;

  -- Do not call the interactive report RPCs here. This function is executed
  -- with service_role and therefore applies ownership predicates explicitly
  -- in every source query rather than relying on the caller's RLS context.
  IF p_channel = 'email' THEN
    RETURN (
      WITH facts AS (
        SELECT
          outbox.id,
          outbox.status,
          outbox.campaign_id,
          campaign.name AS campaign_name,
          COALESCE(outbox.delivered_at, outbox.accepted_at, outbox.last_attempt_at, outbox.created_at) AS event_at,
          recipient.ddd,
          recipient.state,
          recipient.macro_region
        FROM public.email_delivery_outbox outbox
        JOIN public.email_campaigns campaign ON campaign.id = outbox.campaign_id
        LEFT JOIN public.email_campaign_recipients recipient ON recipient.id = outbox.recipient_id
        WHERE outbox.user_id = p_user_id
          AND campaign.user_id = p_user_id
          AND COALESCE(outbox.delivered_at, outbox.accepted_at, outbox.last_attempt_at, outbox.created_at) BETWEEN v_from AND v_to
          AND (v_campaign_id IS NULL OR outbox.campaign_id = v_campaign_id)
          AND (v_category IS NULL OR campaign.category = v_category)
          AND (v_ddd IS NULL OR recipient.ddd = v_ddd)
          AND (v_state IS NULL OR recipient.state = v_state)
          AND (v_macro_region IS NULL OR recipient.macro_region = v_macro_region)
          AND (jsonb_array_length(v_statuses) = 0 OR EXISTS (
            SELECT 1 FROM jsonb_array_elements_text(v_statuses) selected(status)
            WHERE selected.status = outbox.status
          ))
      ), summary AS (
        SELECT
          count(*)::integer AS total_contacts,
          count(*) FILTER (WHERE status IN ('accepted', 'delivered'))::integer AS prospected,
          count(*) FILTER (WHERE status = 'delivered')::integer AS delivered,
          count(*) FILTER (WHERE status = 'bounced')::integer AS bounced,
          count(*) FILTER (WHERE status = 'complained')::integer AS complained,
          count(*) FILTER (WHERE status = 'delivery_unknown')::integer AS delivery_unknown
        FROM facts
      ), daily AS (
        SELECT day::date AS date,
          count(fact.id) FILTER (WHERE fact.status IN ('accepted', 'delivered'))::integer AS prospected,
          0::integer AS replies,
          0::integer AS clinic_accounts
        FROM generate_series(v_from::date, v_to::date, interval '1 day') day
        LEFT JOIN facts fact ON fact.event_at::date = day::date
        GROUP BY day
      ), campaign_rows AS (
        SELECT campaign_id, max(campaign_name) AS campaign_name,
          count(*)::integer AS total_contacts,
          count(*) FILTER (WHERE status IN ('accepted', 'delivered'))::integer AS prospected,
          count(*) FILTER (WHERE status = 'bounced')::integer AS errors,
          count(*) FILTER (WHERE status = 'delivery_unknown')::integer AS delivery_unknown
        FROM facts GROUP BY campaign_id
      ), geography_rows AS (
        SELECT COALESCE(NULLIF(ddd, ''), 'Não identificado') AS ddd,
          COALESCE(state, 'Não identificado') AS state,
          COALESCE(macro_region, 'nao-identificado') AS macro_region,
          count(*)::integer AS total_contacts,
          count(*) FILTER (WHERE status IN ('accepted', 'delivered'))::integer AS prospected
        FROM facts GROUP BY ddd, state, macro_region
      )
      SELECT jsonb_build_object(
        'generated_at', now(), 'channel', 'email',
        'summary', (SELECT jsonb_build_object(
          'total_contacts', total_contacts, 'prospected', prospected, 'delivered', delivered,
          'bounced', bounced, 'complained', complained, 'delivery_unknown', delivery_unknown,
          'replies', 0, 'clinic_accounts', 0, 'reply_rate', 0, 'conversion_rate', 0
        ) FROM summary),
        'daily', COALESCE((SELECT jsonb_agg(to_jsonb(daily) ORDER BY date) FROM daily), '[]'::jsonb),
        'by_campaign', COALESCE((SELECT jsonb_agg(jsonb_build_object(
          'campaign_id', campaign_id, 'campaign_name', campaign_name, 'total_contacts', total_contacts,
          'prospected', prospected, 'errors', errors, 'delivery_unknown', delivery_unknown
        ) ORDER BY campaign_name) FROM campaign_rows), '[]'::jsonb),
        'by_geography', COALESCE((SELECT jsonb_agg(jsonb_build_object(
          'ddd', ddd, 'state', state, 'macro_region', macro_region,
          'total_contacts', total_contacts, 'prospected', prospected, 'replies', 0
        ) ORDER BY macro_region, state, ddd) FROM geography_rows), '[]'::jsonb)
      )
    );
  END IF;

  RETURN (
    WITH contacts AS (
      SELECT
        contact.id,
        contact.campaign_id,
        campaign.name AS campaign_name,
        contact.status::text AS status,
        COALESCE(contact.sent_at, contact.last_attempt_at, contact.created_at, campaign.created_at) AS event_at,
        regexp_replace(COALESCE(contact.phone, ''), '\D', '', 'g') AS phone_digits
      FROM public.blast_contacts contact
      JOIN public.blast_campaigns campaign ON campaign.id = contact.campaign_id
      WHERE campaign.user_id = p_user_id
        AND COALESCE(contact.sent_at, contact.last_attempt_at, contact.created_at, campaign.created_at) BETWEEN v_from AND v_to
        AND (v_agent_id IS NULL OR campaign.agent_id = v_agent_id)
        AND (v_device_id IS NULL OR contact.sent_device_id = v_device_id)
        AND (v_campaign_id IS NULL OR contact.campaign_id = v_campaign_id)
        AND (jsonb_array_length(v_statuses) = 0 OR EXISTS (
          SELECT 1 FROM jsonb_array_elements_text(v_statuses) selected(status)
          WHERE selected.status = contact.status::text
        ))
    ), normalized AS (
      SELECT contacts.*,
        CASE WHEN phone_digits LIKE '55%' AND length(phone_digits) >= 12 THEN substring(phone_digits FROM 3 FOR 2) ELSE substring(phone_digits FROM 1 FOR 2) END AS ddd
      FROM contacts
    ), geo AS (
      SELECT normalized.*,
        CASE ddd
          WHEN '11' THEN 'SP' WHEN '12' THEN 'SP' WHEN '13' THEN 'SP' WHEN '14' THEN 'SP' WHEN '15' THEN 'SP' WHEN '16' THEN 'SP' WHEN '17' THEN 'SP' WHEN '18' THEN 'SP' WHEN '19' THEN 'SP'
          WHEN '21' THEN 'RJ' WHEN '22' THEN 'RJ' WHEN '24' THEN 'RJ' WHEN '27' THEN 'ES' WHEN '28' THEN 'ES'
          WHEN '31' THEN 'MG' WHEN '32' THEN 'MG' WHEN '33' THEN 'MG' WHEN '34' THEN 'MG' WHEN '35' THEN 'MG' WHEN '37' THEN 'MG' WHEN '38' THEN 'MG'
          WHEN '41' THEN 'PR' WHEN '42' THEN 'PR' WHEN '43' THEN 'PR' WHEN '44' THEN 'PR' WHEN '45' THEN 'PR' WHEN '46' THEN 'PR'
          WHEN '47' THEN 'SC' WHEN '48' THEN 'SC' WHEN '49' THEN 'SC' WHEN '51' THEN 'RS' WHEN '53' THEN 'RS' WHEN '54' THEN 'RS' WHEN '55' THEN 'RS'
          WHEN '61' THEN 'DF/GO' WHEN '62' THEN 'GO' WHEN '63' THEN 'TO' WHEN '64' THEN 'GO' WHEN '65' THEN 'MT' WHEN '66' THEN 'MT' WHEN '67' THEN 'MS'
          WHEN '68' THEN 'AC' WHEN '69' THEN 'RO' WHEN '71' THEN 'BA' WHEN '73' THEN 'BA' WHEN '74' THEN 'BA' WHEN '75' THEN 'BA' WHEN '77' THEN 'BA' WHEN '79' THEN 'SE'
          WHEN '81' THEN 'PE' WHEN '82' THEN 'AL' WHEN '83' THEN 'PB' WHEN '84' THEN 'RN' WHEN '85' THEN 'CE' WHEN '86' THEN 'PI' WHEN '87' THEN 'PE' WHEN '88' THEN 'CE' WHEN '89' THEN 'PI'
          WHEN '91' THEN 'PA' WHEN '92' THEN 'AM' WHEN '93' THEN 'PA' WHEN '94' THEN 'PA' WHEN '95' THEN 'RR' WHEN '96' THEN 'AP' WHEN '97' THEN 'AM' WHEN '98' THEN 'MA' WHEN '99' THEN 'MA'
          ELSE NULL END AS state
      FROM normalized
    ), facts AS (
      SELECT geo.*,
        CASE WHEN state IN ('AC', 'AM', 'AP', 'PA', 'RO', 'RR', 'TO') THEN 'norte'
          WHEN state IN ('AL', 'BA', 'CE', 'MA', 'PB', 'PE', 'PI', 'RN', 'SE') THEN 'nordeste'
          WHEN state IN ('DF', 'DF/GO', 'GO', 'MS', 'MT') THEN 'centro-oeste'
          WHEN state IN ('ES', 'MG', 'RJ', 'SP') THEN 'sudeste'
          WHEN state IN ('PR', 'RS', 'SC') THEN 'sul'
          ELSE 'nao-identificado' END AS macro_region
      FROM geo
      WHERE (v_ddd IS NULL OR ddd = v_ddd)
        AND (v_state IS NULL OR state = v_state)
        AND (v_macro_region IS NULL OR (CASE WHEN state IN ('AC', 'AM', 'AP', 'PA', 'RO', 'RR', 'TO') THEN 'norte' WHEN state IN ('AL', 'BA', 'CE', 'MA', 'PB', 'PE', 'PI', 'RN', 'SE') THEN 'nordeste' WHEN state IN ('DF', 'DF/GO', 'GO', 'MS', 'MT') THEN 'centro-oeste' WHEN state IN ('ES', 'MG', 'RJ', 'SP') THEN 'sudeste' WHEN state IN ('PR', 'RS', 'SC') THEN 'sul' ELSE 'nao-identificado' END) = v_macro_region)
    ), summary AS (
      SELECT count(*)::integer AS total_contacts,
        count(*) FILTER (WHERE status IN ('sent', 'replied'))::integer AS prospected,
        count(*) FILTER (WHERE status = 'replied')::integer AS replies
      FROM facts
    ), daily AS (
      SELECT day::date AS date,
        count(fact.id) FILTER (WHERE fact.status IN ('sent', 'replied') AND fact.event_at::date = day::date)::integer AS prospected,
        count(fact.id) FILTER (WHERE fact.status = 'replied' AND fact.event_at::date = day::date)::integer AS replies,
        0::integer AS clinic_accounts
      FROM generate_series(v_from::date, v_to::date, interval '1 day') day LEFT JOIN facts fact ON true GROUP BY day
    ), campaign_rows AS (
      SELECT campaign_id, max(campaign_name) AS campaign_name, count(*)::integer AS total_contacts,
        count(*) FILTER (WHERE status IN ('sent', 'replied'))::integer AS prospected,
        count(*) FILTER (WHERE status = 'error')::integer AS errors,
        count(*) FILTER (WHERE status = 'delivery_unknown')::integer AS delivery_unknown,
        count(*) FILTER (WHERE status = 'replied')::integer AS replies
      FROM facts GROUP BY campaign_id
    ), geography_rows AS (
      SELECT COALESCE(NULLIF(ddd, ''), 'Não identificado') AS ddd, COALESCE(state, 'Não identificado') AS state, macro_region,
        count(*)::integer AS total_contacts, count(*) FILTER (WHERE status IN ('sent', 'replied'))::integer AS prospected,
        count(*) FILTER (WHERE status = 'replied')::integer AS replies
      FROM facts GROUP BY ddd, state, macro_region
    )
    SELECT jsonb_build_object(
      'generated_at', now(), 'channel', 'whatsapp',
      'summary', (SELECT jsonb_build_object('total_contacts', total_contacts, 'prospected', prospected, 'replies', replies, 'clinic_accounts', 0, 'reply_rate', CASE WHEN prospected > 0 THEN round((replies::numeric / prospected) * 100) ELSE 0 END, 'conversion_rate', 0) FROM summary),
      'daily', COALESCE((SELECT jsonb_agg(to_jsonb(daily) ORDER BY date) FROM daily), '[]'::jsonb),
      'by_campaign', COALESCE((SELECT jsonb_agg(jsonb_build_object('campaign_id', campaign_id, 'campaign_name', campaign_name, 'total_contacts', total_contacts, 'prospected', prospected, 'errors', errors, 'delivery_unknown', delivery_unknown, 'replies', replies) ORDER BY campaign_name) FROM campaign_rows), '[]'::jsonb),
      'by_geography', COALESCE((SELECT jsonb_agg(jsonb_build_object('ddd', ddd, 'state', state, 'macro_region', macro_region, 'total_contacts', total_contacts, 'prospected', prospected, 'replies', replies) ORDER BY macro_region, state, ddd) FROM geography_rows), '[]'::jsonb)
    )
  );
END;
$$;

-- Source: supabase/migrations/20260802224000_fix_privacy_redaction_text_encoding.sql:3; identity: public.redact_historical_clinic_credentials_for_service
CREATE OR REPLACE FUNCTION public.redact_historical_clinic_credentials_for_service()
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  redacted_count integer := 0;
BEGIN
  WITH redacted AS (
    UPDATE public.messages message
    SET content = '[Mensagem removida por conter credencial clínica insegura.]'
    WHERE message.content IS NOT NULL
      AND message.content ~* '(login|usu[aá]rio)[^\n]{0,80}cpf'
      AND message.content ~* '(senha|password)[^\n]{0,80}cpf'
    RETURNING message.id
  )
  SELECT count(*)::integer INTO redacted_count FROM redacted;

  INSERT INTO private.operational_audit_events (
    event_type,
    subject_type,
    detail
  ) VALUES (
    'clinic_credentials_redacted',
    'message',
    jsonb_build_object('redacted_count', redacted_count)
  );

  RETURN redacted_count;
END;
$function$;

-- Source: supabase/migrations/20260729163816_replace_mobi_draft_campaign_with_cnpj_queue.sql:3; identity: public.replace_draft_blast_campaign_with_cnpj_queue
create or replace function public.replace_draft_blast_campaign_with_cnpj_queue(
  p_campaign_id uuid,
  p_contacts jsonb,
  p_expected_count integer default 50
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_old public.blast_campaigns%rowtype;
  v_new_campaign_id uuid;
  v_new_segment_id uuid;
  v_filtered_contacts jsonb;
  v_result jsonb;
begin
  select * into v_old
  from public.blast_campaigns
  where id = p_campaign_id
  for update;

  if v_old.id is null
     or v_old.status <> 'pending'
     or v_old.approval_status <> 'draft'
     or coalesce(v_old.sent_count, 0) <> 0
     or v_old.started_at is not null then
    raise exception 'source campaign must be an untouched pending draft' using errcode = '55000';
  end if;
  if exists (
    select 1 from public.blast_contacts
    where campaign_id = p_campaign_id
      and (sent_at is not null or claimed_at is not null or attempt_count > 0 or status <> 'pending')
  ) then
    raise exception 'source campaign contacts are no longer safe to replace' using errcode = '55000';
  end if;

  select coalesce(jsonb_agg(candidate.item order by candidate.ordinality), '[]'::jsonb)
    into v_filtered_contacts
  from jsonb_array_elements(p_contacts) with ordinality as candidate(item, ordinality)
  where not exists (
    select 1
    from public.blast_contacts old_contact
    where old_contact.campaign_id = p_campaign_id
      and old_contact.destination_hash = encode(
        extensions.digest(
          case
            when length(regexp_replace(coalesce(candidate.item ->> 'phone_digits', ''), '\\D', '', 'g')) in (10, 11)
              then '55' || regexp_replace(coalesce(candidate.item ->> 'phone_digits', ''), '\\D', '', 'g')
            else regexp_replace(coalesce(candidate.item ->> 'phone_digits', ''), '\\D', '', 'g')
          end,
          'sha256'
        ),
        'hex'
      )
  );

  if jsonb_array_length(v_filtered_contacts) < p_expected_count then
    raise exception 'not enough new candidates after excluding the previous queue' using errcode = 'P0002';
  end if;

  insert into public.crm_campaign_segments (
    empresa_id, name, description, channel, filters, source_kind,
    product_key, created_by
  ) values (
    v_old.empresa_id,
    'Mobi Empresas - Curitiba - 50 CNPJs - ' || current_date::text || ' — público',
    'Público empresarial ativo, consentido e validado por CNPJ no Cofre.',
    'whatsapp',
    jsonb_build_object(
      'source', 'cofre_ifood_curitiba_cnpj', 'city', 'Curitiba', 'state', 'PR',
      'active_only', true, 'cnpj_required', true,
      'consent', 'owner_attestation', 'exclude_previously_contacted', true,
      'limit', p_expected_count
    ),
    'cofre',
    coalesce(v_old.product_key, 'mobi_telemedicina_empresarial'),
    v_old.user_id
  ) returning id into v_new_segment_id;

  insert into public.blast_campaigns (
    agent_id, user_id, empresa_id, name, status, total_contacts,
    sent_count, error_count, batch_size, interval_seconds, scheduled_at,
    device_id, channel, segment_id, approval_status, source_type,
    source_query, source_snapshot, offered_product, product_key,
    estimated_duration_seconds, estimated_response_rate, estimated_conversion_rate,
    attribution_stage_id
  ) values (
    v_old.agent_id,
    v_old.user_id,
    v_old.empresa_id,
    'Piloto Mobi Empresas - Curitiba - 50 CNPJs - ' || current_date::text,
    'pending',
    0,
    0,
    0,
    1,
    180,
    null,
    v_old.device_id,
    coalesce(v_old.channel, 'whatsapp'),
    v_new_segment_id,
    'draft',
    'eva_master_leads',
    jsonb_build_object(
      'source', 'cofre_ifood_curitiba_cnpj', 'city', 'Curitiba', 'state', 'PR',
      'active_only', true, 'cnpj_required', true, 'limit', p_expected_count
    ),
    '{}'::jsonb,
    v_old.offered_product,
    coalesce(v_old.product_key, 'mobi_telemedicina_empresarial'),
    greatest(p_expected_count - 1, 0) * 180,
    v_old.estimated_response_rate,
    v_old.estimated_conversion_rate,
    v_old.attribution_stage_id
  ) returning id into v_new_campaign_id;

  v_result := public.replace_draft_blast_audience_from_cofre(
    v_new_campaign_id,
    v_filtered_contacts,
    p_expected_count
  );

  delete from public.blast_contacts
  where campaign_id = p_campaign_id;

  update public.blast_campaigns
  set status = 'completed',
      total_contacts = 0,
      completed_at = now(),
      scheduled_at = null,
      error_message = 'Rascunho substituído com segurança pela campanha ' || v_new_campaign_id::text
  where id = p_campaign_id;

  return v_result || jsonb_build_object(
    'previous_campaign_id', p_campaign_id,
    'campaign_id', v_new_campaign_id,
    'previous_contacts_removed', true
  );
end;
$$;

-- Source: supabase/migrations/20260713024521_create_inbound_routing_conflicts.sql:243; identity: public.resolve_blast_contact
CREATE OR REPLACE FUNCTION public.resolve_blast_contact(
  p_contact_id uuid,
  p_resolution text
)
RETURNS public.blast_contacts
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  resolved public.blast_contacts;
  resolved_campaign_id uuid;
BEGIN
  IF (select auth.uid()) IS NULL THEN
    RAISE EXCEPTION 'Authentication required';
  END IF;
  IF p_resolution NOT IN ('mark_sent', 'retry', 'cancel') THEN
    RAISE EXCEPTION 'Invalid resolution';
  END IF;

  SELECT contact.campaign_id INTO resolved_campaign_id
  FROM public.blast_contacts contact
  JOIN public.blast_campaigns campaign ON campaign.id = contact.campaign_id
  WHERE contact.id = p_contact_id
    AND campaign.user_id = (select auth.uid());
  IF resolved_campaign_id IS NULL THEN
    RAISE EXCEPTION 'Contact not found';
  END IF;

  IF p_resolution = 'mark_sent' THEN
    UPDATE public.blast_contacts
    SET status = 'sent',
        sent_at = COALESCE(sent_at, now()),
        claimed_at = NULL,
        claim_token = NULL,
        next_attempt_at = NULL,
        error_message = NULL
    WHERE id = p_contact_id
      AND status = 'delivery_unknown'
    RETURNING * INTO resolved;
  ELSIF p_resolution = 'retry' THEN
    UPDATE public.blast_contacts
    SET status = 'pending',
        sent_at = NULL,
        claimed_at = NULL,
        claim_token = NULL,
        next_attempt_at = now(),
        error_message = NULL
    WHERE id = p_contact_id
      AND status = 'delivery_unknown'
      AND COALESCE(metadata ->> 'cancel_requested', 'false') <> 'true'
    RETURNING * INTO resolved;
  ELSE
    UPDATE public.blast_contacts
    SET status = 'cancelled',
        sent_at = NULL,
        claimed_at = NULL,
        claim_token = NULL,
        next_attempt_at = NULL,
        error_message = 'Cancelado pelo usuário'
    WHERE id = p_contact_id
      AND status IN ('pending', 'processing', 'delivery_unknown', 'error')
    RETURNING * INTO resolved;
  END IF;

  IF resolved.id IS NULL THEN
    RAISE EXCEPTION 'Contact cannot be resolved from its current status';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM public.blast_contacts
    WHERE campaign_id = resolved_campaign_id
      AND status IN ('pending', 'processing', 'delivery_unknown')
  ) THEN
    UPDATE public.blast_campaigns
    SET status = 'completed',
        completed_at = now(),
        error_message = NULL
    WHERE id = resolved_campaign_id;
  END IF;

  RETURN resolved;
END;
$$;

-- Source: supabase/migrations/20260714032141_create_email_delivery_foundation.sql:445; identity: public.resolve_email_delivery
CREATE OR REPLACE FUNCTION public.resolve_email_delivery(
  p_outbox_id uuid,
  p_resolution text
)
RETURNS public.email_delivery_outbox
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  result public.email_delivery_outbox;
BEGIN
  IF p_resolution NOT IN ('mark_accepted', 'retry', 'cancel') THEN
    RAISE EXCEPTION 'invalid email delivery resolution' USING ERRCODE = '22023';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM public.email_delivery_outbox outbox
    WHERE outbox.id = p_outbox_id AND outbox.user_id = (SELECT auth.uid())
  ) THEN
    RAISE EXCEPTION 'email delivery not found' USING ERRCODE = 'P0002';
  END IF;
  IF p_resolution = 'mark_accepted' THEN
    UPDATE public.email_delivery_outbox
    SET status = 'accepted', accepted_at = COALESCE(accepted_at, now()), claimed_at = NULL,
        claim_token = NULL, next_attempt_at = NULL, last_error = NULL
    WHERE id = p_outbox_id AND status = 'delivery_unknown'
    RETURNING * INTO result;
  ELSIF p_resolution = 'retry' THEN
    UPDATE public.email_delivery_outbox
    SET status = 'pending', claimed_at = NULL, claim_token = NULL, next_attempt_at = now(), last_error = NULL
    WHERE id = p_outbox_id AND status = 'delivery_unknown'
    RETURNING * INTO result;
  ELSE
    UPDATE public.email_delivery_outbox
    SET status = 'cancelled', claimed_at = NULL, claim_token = NULL, next_attempt_at = NULL,
        last_error = 'Cancelado pelo usuário'
    WHERE id = p_outbox_id AND status IN ('pending', 'sending', 'delivery_unknown', 'failed')
    RETURNING * INTO result;
  END IF;
  IF result.id IS NULL THEN
    RAISE EXCEPTION 'email delivery cannot be resolved from its current status' USING ERRCODE = '22023';
  END IF;
  RETURN result;
END;
$$;

-- Source: supabase/migrations/20260718172827_unified_campaign_manager.sql:172; identity: public.start_email_campaign
create or replace function public.start_email_campaign(p_campaign_id uuid) returns public.email_campaigns language plpgsql security definer set search_path = '' as $$
declare campaign_row public.email_campaigns;
begin
  select * into campaign_row from public.email_campaigns where id = p_campaign_id for update;
  if campaign_row.id is null or campaign_row.user_id <> (select auth.uid()) then raise exception 'email campaign not found' using errcode = 'P0002'; end if;
  if campaign_row.approval_status <> 'approved' then raise exception 'Campaign approval is required before sending' using errcode = '42501'; end if;
  if campaign_row.status in ('completed', 'cancelled') then raise exception 'email campaign cannot be restarted' using errcode = '22023'; end if;
  update public.email_campaign_recipients recipient set status = 'suppressed' where recipient.campaign_id = campaign_row.id and (exists (select 1 from public.crm_contact_suppressions suppression where suppression.empresa_id = campaign_row.empresa_id and suppression.active and suppression.channel in ('all', 'email') and (suppression.lead_id = recipient.lead_id or exists (select 1 from public.crm_lead_identities identity_row where identity_row.empresa_id = campaign_row.empresa_id and identity_row.lead_id = suppression.lead_id and identity_row.kind = 'email' and identity_row.canonical_value = recipient.email))) or (campaign_row.category = 'marketing' and (recipient.consented_at is null or recipient.consent_source is null or exists (select 1 from public.email_suppressions suppression where suppression.user_id = campaign_row.user_id and suppression.email = recipient.email) or not exists (select 1 from public.email_subscriptions subscription where subscription.user_id = campaign_row.user_id and subscription.email = recipient.email and subscription.topic = campaign_row.topic and subscription.status = 'subscribed' and subscription.consented_at is not null))));
  insert into public.email_delivery_outbox (user_id, campaign_id, recipient_id, category, recipient_email, idempotency_key, next_attempt_at)
  select campaign_row.user_id, campaign_row.id, recipient.id, campaign_row.category, recipient.email, 'email:' || campaign_row.id::text || ':' || recipient.id::text, greatest(now(), coalesce(campaign_row.scheduled_at, now())) from public.email_campaign_recipients recipient where recipient.campaign_id = campaign_row.id and recipient.status = 'pending' and not exists (select 1 from public.crm_contact_suppressions suppression where suppression.empresa_id = campaign_row.empresa_id and suppression.active and suppression.channel in ('all', 'email') and (suppression.lead_id = recipient.lead_id or exists (select 1 from public.crm_lead_identities identity_row where identity_row.empresa_id = campaign_row.empresa_id and identity_row.lead_id = suppression.lead_id and identity_row.kind = 'email' and identity_row.canonical_value = recipient.email))) and (campaign_row.category = 'transactional' or (recipient.consented_at is not null and recipient.consent_source is not null and not exists (select 1 from public.email_suppressions suppression where suppression.user_id = campaign_row.user_id and suppression.email = recipient.email) and exists (select 1 from public.email_subscriptions subscription where subscription.user_id = campaign_row.user_id and subscription.email = recipient.email and subscription.topic = campaign_row.topic and subscription.status = 'subscribed' and subscription.consented_at is not null))) on conflict (campaign_id, recipient_id) do nothing;
  with ordered as (select outbox.id, row_number() over (order by recipient.created_at, recipient.id) - 1 as position from public.email_delivery_outbox outbox join public.email_campaign_recipients recipient on recipient.id = outbox.recipient_id where outbox.campaign_id = campaign_row.id and outbox.status = 'pending') update public.email_delivery_outbox outbox set next_attempt_at = greatest(now(), coalesce(campaign_row.scheduled_at, now())) + ((ordered.position::numeric * 60) / campaign_row.rate_per_minute) * interval '1 second' from ordered where outbox.id = ordered.id;
  update public.email_campaign_recipients recipient set status = 'queued' where recipient.campaign_id = campaign_row.id and recipient.status = 'pending' and exists (select 1 from public.email_delivery_outbox outbox where outbox.recipient_id = recipient.id);
  update public.email_campaigns set status = 'running', started_at = coalesce(started_at, now()), completed_at = null, error_message = case when not exists (select 1 from public.email_delivery_outbox outbox where outbox.campaign_id = campaign_row.id and outbox.status in ('pending', 'sending')) then 'Nenhum destinatário elegível está disponível para esta campanha.' else null end where id = campaign_row.id returning * into campaign_row;
  if campaign_row.error_message is not null then update public.email_campaigns set status = 'paused' where id = campaign_row.id returning * into campaign_row; end if;
  return campaign_row;
end $$;

commit;
