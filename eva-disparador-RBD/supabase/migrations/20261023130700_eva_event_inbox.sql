-- eva_event_inbox_20261021: caixa de eventos única, em lote, sem evento preso.
--
-- Unificação, fase 4 (desenho: docs/eva-unification/cobranca-bi-unificados-desenho.md §4.2).
-- ESCALA-60MIL-RELATORIO.md §4 item 5: hoje 25 eventos/min e evento que chega antes da
-- hora fica preso para sempre.
--
-- * private.eva_event_inbox: eventos de produto (MobiPedidos 'billable', LSX no futuro).
--   Estados RECEIVED -> PROCESSED | WAITING (chegou antes da hora, volta com espera
--   crescente) | IGNORED | DEAD (esgotou, aparece para o C-Level). Sem trava global: vários
--   workers trabalham juntos com FOR UPDATE SKIP LOCKED; cada evento em subtransação.
-- * private.eva_billing_usage_entries: consumo cobrável (pedido confirmado do MobiPedidos,
--   +1; estorno, -1). Valor do pedido é GMV do restaurante, nunca receita da Yatta.
-- * Asaas continua na caixa atual (private.eva_finance_asaas_event_inbox) com as regras
--   de baixa já testadas. Aqui entram funções NOVAS: devolver à fila o evento HELD por
--   falta de correlação quando a correlação já existe, e baixar recebíveis das contas de
--   cliente (Luto, Celomar) pela função de recebíveis de contrato que já existe. A
--   MobiMedical não muda: nada chama essas funções até o worker novo ser ligado por flag.
-- * Painel e reprocessamento do C-Level cobrem as duas caixas.
--
-- Por que SECURITY DEFINER: authenticated não tem USAGE em private. Entrada e
-- processamento são só service_role; painel e reprocessamento só do dono.
-- Não chama provedor, não liga worker, não muda a caixa Asaas atual.

begin;

-- Fontes de evento. Provedor de cobrança novo (eva_billing_providers) entra com uma fonte
-- própria aqui e o normalizador dele em eva_event_inbox_handle; o Asaas fica na caixa atual.
create table if not exists private.eva_event_sources (
  code text primary key check (code ~ '^[a-z][a-z0-9_]{1,30}$'),
  kind text not null check (kind in ('product', 'provider')),
  billing_provider text references private.eva_billing_providers(code) on delete restrict,
  created_at timestamptz not null default now(),
  check ((kind = 'provider') = (billing_provider is not null))
);
alter table private.eva_event_sources enable row level security;
revoke all on table private.eva_event_sources from public, anon, authenticated;
insert into private.eva_event_sources(code, kind) values ('mobipedidos', 'product'), ('lsx', 'product')
on conflict (code) do nothing;

create table if not exists private.eva_event_inbox (
  id uuid primary key default gen_random_uuid(),
  source text not null references private.eva_event_sources(code) on delete restrict,
  event_type text not null check (event_type ~ '^[a-z][a-z0-9_.]{2,120}$'),
  event_key text not null check (event_key ~ '^[^[:space:][:cntrl:]]{1,255}$'),
  product_id uuid references public.eva_products(id) on delete restrict,
  product_tenant_id uuid references private.eva_product_tenants(id) on delete restrict,
  empresa_id uuid references public.crm_empresas(id) on delete restrict,
  -- Conta de cobrança quando o evento vem de um provedor (carteiras não se misturam).
  billing_account_id uuid references private.eva_billing_accounts(id) on delete restrict,
  occurred_at timestamptz,
  payload jsonb not null check (jsonb_typeof(payload) = 'object' and octet_length(payload::text) <= 65536),
  status text not null default 'RECEIVED'
    check (status in ('RECEIVED', 'PROCESSED', 'WAITING', 'IGNORED', 'DEAD')),
  attempts integer not null default 0 check (attempts >= 0),
  next_attempt_at timestamptz not null default now(),
  last_error text check (last_error is null or char_length(last_error) <= 300),
  requeue_count integer not null default 0 check (requeue_count >= 0),
  received_at timestamptz not null default now(),
  processed_at timestamptz,
  updated_at timestamptz not null default now(),
  unique (source, event_type, event_key)
);

create index if not exists eva_event_inbox_due_idx
  on private.eva_event_inbox(next_attempt_at, received_at, id)
  where status in ('RECEIVED', 'WAITING');
create index if not exists eva_event_inbox_status_idx
  on private.eva_event_inbox(source, status, received_at);

create table if not exists private.eva_billing_usage_entries (
  id uuid primary key default gen_random_uuid(),
  source_event_id uuid not null unique references private.eva_event_inbox(id) on delete restrict,
  product_id uuid not null references public.eva_products(id) on delete restrict,
  product_tenant_id uuid not null references private.eva_product_tenants(id) on delete restrict,
  -- Quem cobra o consumo: a operadora da instância (conta da EVA).
  operator_empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  meter_key text not null check (meter_key ~ '^[A-Z][A-Z0-9_]{2,80}$'),
  external_ref text not null check (external_ref ~ '^[^[:space:][:cntrl:]]{1,255}$'),
  quantity integer not null check (quantity in (-1, 1)),
  reverses_entry_id uuid unique references private.eva_billing_usage_entries(id) on delete restrict,
  -- GMV do cliente (ex.: total do pedido). Informativo; não é receita da Yatta.
  customer_gmv_cents bigint check (customer_gmv_cents is null or customer_gmv_cents >= 0),
  occurred_at timestamptz not null,
  created_at timestamptz not null default now(),
  check ((quantity = -1) = (reverses_entry_id is not null))
);
-- Um consumo positivo por item cobrável (pedido), uma reversão por consumo.
create unique index if not exists eva_billing_usage_entries_positive_uidx
  on private.eva_billing_usage_entries(product_id, meter_key, external_ref)
  where quantity = 1;
create index if not exists eva_billing_usage_entries_tenant_idx
  on private.eva_billing_usage_entries(product_tenant_id, occurred_at);

alter table private.eva_event_inbox enable row level security;
alter table private.eva_billing_usage_entries enable row level security;
revoke all on table private.eva_event_inbox, private.eva_billing_usage_entries
  from public, anon, authenticated;

create or replace function private.eva_billing_usage_entries_append_only()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  raise exception 'eva_billing_usage_entries_append_only' using errcode = '55000';
end;
$$;

drop trigger if exists eva_billing_usage_entries_append_only on private.eva_billing_usage_entries;
create trigger eva_billing_usage_entries_append_only
  before update or delete on private.eva_billing_usage_entries
  for each row execute function private.eva_billing_usage_entries_append_only();

-- ---------------------------------------------------------------------------
-- Entrada.
-- ---------------------------------------------------------------------------
-- Para funções do banco (schema pedidos, na mesma transação do pedido) e para a RPC de
-- serviço abaixo. Idempotente: o mesmo (source, event_type, event_key) devolve o id já
-- gravado.
create or replace function private.eva_event_inbox_enqueue(
  p_source text,
  p_event_type text,
  p_event_key text,
  p_product_id uuid,
  p_product_tenant_id uuid,
  p_empresa_id uuid,
  p_occurred_at timestamptz,
  p_payload jsonb
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid;
begin
  insert into private.eva_event_inbox(source, event_type, event_key, product_id, product_tenant_id,
    empresa_id, occurred_at, payload)
  values (p_source, p_event_type, p_event_key, p_product_id, p_product_tenant_id, p_empresa_id,
    p_occurred_at, coalesce(p_payload, '{}'::jsonb))
  on conflict (source, event_type, event_key) do nothing
  returning id into v_id;
  if v_id is null then
    select id into v_id from private.eva_event_inbox
    where source = p_source and event_type = p_event_type and event_key = p_event_key;
  end if;
  return v_id;
end;
$$;

create or replace function public.eva_event_inbox_receive(
  p_source text,
  p_event_type text,
  p_event_key text,
  p_product_code text,
  p_product_tenant_id uuid,
  p_occurred_at timestamptz,
  p_payload jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_product_id uuid;
  v_id uuid;
  v_inserted boolean;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode = '42501';
  end if;
  if p_product_code is not null then
    v_product_id := (private.eva_product_canonical(p_product_code)).id;
  end if;
  v_inserted := not exists (select 1 from private.eva_event_inbox
    where source = p_source and event_type = p_event_type and event_key = p_event_key);
  v_id := private.eva_event_inbox_enqueue(p_source, p_event_type, p_event_key, v_product_id,
    p_product_tenant_id, null, p_occurred_at, p_payload);
  return jsonb_build_object('id', v_id, 'duplicate', not v_inserted, 'externalEffects', false);
end;
$$;

-- ---------------------------------------------------------------------------
-- Tratamento por tipo de evento. Devolve (status, motivo). WAITING = tentar de novo.
-- ---------------------------------------------------------------------------
create or replace function private.eva_event_inbox_handle_mobipedidos(p_event private.eva_event_inbox)
returns text[]
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant private.eva_product_tenants;
  v_product_id uuid;
  v_order text := p_event.payload->>'order_id';
  v_meter text := coalesce(p_event.payload->>'meter_key', 'MOBIPEDIDOS_CONFIRMED_ORDER_V1');
  v_positive private.eva_billing_usage_entries;
begin
  if p_event.event_type not in ('mobipedidos.order.billable.v1', 'mobipedidos.order.billable_reversed.v1') then
    return array['IGNORED', 'event_type_not_billable'];
  end if;
  if coalesce((p_event.payload->>'test')::boolean, false) then
    return array['IGNORED', 'test_order'];
  end if;
  if v_order is null or v_order !~ '^[^[:space:][:cntrl:]]{1,255}$' then
    return array['DEAD', 'order_id_invalid'];
  end if;

  v_product_id := coalesce(p_event.product_id, (private.eva_product_canonical('MOBIPEDIDOS')).id);
  if p_event.product_tenant_id is not null then
    select * into v_tenant from private.eva_product_tenants where id = p_event.product_tenant_id;
  else
    select * into v_tenant from private.eva_product_tenants
    where product_id = v_product_id
      and external_kind = 'pedidos_tenant'
      and external_ref = p_event.payload->>'tenant_id';
  end if;
  if v_tenant.id is null then
    -- O restaurante ainda não está no registro central: espera, não perde o pedido.
    return array['WAITING', 'product_tenant_unknown'];
  end if;
  if v_tenant.product_id <> v_product_id then
    return array['DEAD', 'product_tenant_mismatch'];
  end if;

  if p_event.event_type = 'mobipedidos.order.billable.v1' then
    insert into private.eva_billing_usage_entries(source_event_id, product_id, product_tenant_id,
      operator_empresa_id, meter_key, external_ref, quantity, customer_gmv_cents, occurred_at)
    values (p_event.id, v_product_id, v_tenant.id, v_tenant.operator_empresa_id, v_meter, v_order, 1,
      nullif(p_event.payload->>'order_total_cents', '')::bigint,
      coalesce(p_event.occurred_at, p_event.received_at))
    on conflict do nothing;
    return array['PROCESSED', null];
  end if;

  select * into v_positive from private.eva_billing_usage_entries
  where product_id = v_product_id and meter_key = v_meter and external_ref = v_order and quantity = 1;
  if v_positive.id is null then
    -- Estorno chegou antes do pedido: espera o positivo.
    return array['WAITING', 'positive_not_found'];
  end if;
  insert into private.eva_billing_usage_entries(source_event_id, product_id, product_tenant_id,
    operator_empresa_id, meter_key, external_ref, quantity, reverses_entry_id, occurred_at)
  values (p_event.id, v_product_id, v_positive.product_tenant_id, v_positive.operator_empresa_id,
    v_meter, v_order, -1, v_positive.id, coalesce(p_event.occurred_at, p_event.received_at))
  on conflict do nothing;
  return array['PROCESSED', null];
end;
$$;

create or replace function private.eva_event_inbox_handle(p_event private.eva_event_inbox)
returns text[]
language plpgsql
security definer
set search_path = ''
as $$
begin
  if p_event.source = 'mobipedidos' then
    return private.eva_event_inbox_handle_mobipedidos(p_event);
  end if;
  -- LSX segue na fila própria (eva_clinic_financial_syncs) até ganhar tratamento aqui.
  -- Provedor de cobrança novo: o normalizador dele entra aqui, por fonte.
  return array['IGNORED', 'no_handler'];
end;
$$;

-- ---------------------------------------------------------------------------
-- Processamento em lote. Sem trava global; cada evento em subtransação.
-- Espera crescente: 1, 2, 4, ... minutos, até 6 h. DEAD depois de 7 dias ou 40 tentativas.
-- ---------------------------------------------------------------------------
create or replace function public.eva_event_inbox_process(p_source text default null, p_limit integer default 100)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_event private.eva_event_inbox;
  v_result text[];
  v_claimed integer := 0;
  v_processed integer := 0;
  v_waiting integer := 0;
  v_ignored integer := 0;
  v_dead integer := 0;
  v_status text;
  v_error text;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode = '42501';
  end if;
  if p_limit is null or p_limit not between 1 and 500 then
    raise exception 'eva_event_inbox_invalid_limit' using errcode = '22023';
  end if;

  for v_event in
    select * from private.eva_event_inbox
    where status in ('RECEIVED', 'WAITING')
      and next_attempt_at <= now()
      and (p_source is null or source = p_source)
    order by next_attempt_at, received_at, id
    for update skip locked
    limit p_limit
  loop
    v_claimed := v_claimed + 1;
    begin
      v_result := private.eva_event_inbox_handle(v_event);
      v_status := v_result[1];
      v_error := v_result[2];
    exception when others then
      v_status := 'WAITING';
      v_error := left('error_' || sqlstate || ': ' || sqlerrm, 300);
    end;

    if v_status = 'WAITING' and (v_event.attempts + 1 >= 40 or v_event.received_at < now() - interval '7 days') then
      v_status := 'DEAD';
    end if;

    update private.eva_event_inbox set
      status = v_status,
      attempts = attempts + 1,
      last_error = v_error,
      next_attempt_at = case when v_status = 'WAITING'
        then now() + least(interval '6 hours', interval '1 minute' * power(2, least(v_event.attempts, 9)))
        else next_attempt_at end,
      processed_at = case when v_status in ('PROCESSED', 'IGNORED', 'DEAD') then now() else null end,
      updated_at = now()
    where id = v_event.id;

    case v_status
      when 'PROCESSED' then v_processed := v_processed + 1;
      when 'WAITING' then v_waiting := v_waiting + 1;
      when 'IGNORED' then v_ignored := v_ignored + 1;
      else v_dead := v_dead + 1;
    end case;
  end loop;

  return jsonb_build_object('claimed', v_claimed, 'processed', v_processed, 'waiting', v_waiting,
    'ignored', v_ignored, 'dead', v_dead, 'externalEffects', false);
end;
$$;

-- ---------------------------------------------------------------------------
-- Asaas (caixa atual): destrave e contas de cliente. Funções novas; nada antigo muda.
-- ---------------------------------------------------------------------------
-- Pagamento que chegou antes da correlação ficou HELD para sempre no caminho antigo.
-- Quando a correlação já existe, volta para a fila e o processador atual faz a baixa
-- com as mesmas regras de sempre.
create or replace function public.eva_finance_asaas_inbox_requeue_correlated(p_limit integer default 100)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_requeued integer;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode = '42501';
  end if;
  if p_limit is null or p_limit not between 1 and 500 then
    raise exception 'eva_event_inbox_invalid_limit' using errcode = '22023';
  end if;
  with candidates as (
    select inbox.id from private.eva_finance_asaas_event_inbox inbox
    where inbox.status = 'HELD'
      and inbox.hold_reason = 'canonical_correlation_missing_or_mismatched'
      and exists (
        select 1 from private.eva_finance_asaas_payment_correlations correlation
        where correlation.empresa_id = inbox.empresa_id
          and correlation.account_ref = inbox.account_ref
          and correlation.provider_payment_id = inbox.normalized_event->>'paymentId'
      )
    order by inbox.received_at, inbox.id
    for update of inbox skip locked
    limit p_limit
  )
  update private.eva_finance_asaas_event_inbox inbox
  set status = 'PENDING_PROCESSING', hold_reason = null
  from candidates
  where inbox.id = candidates.id;
  get diagnostics v_requeued = row_count;
  return jsonb_build_object('requeued', v_requeued, 'externalEffects', false);
end;
$$;

-- Contas de cliente ativas (Luto, Celomar): cada uma baixa os próprios recebíveis pela
-- função de recebíveis de contrato que já existe, na empresa dona da conta. A conta da
-- plataforma fica de fora (é o worker atual da MobiMedical que cuida dela).
create or replace function public.eva_billing_customer_accounts_inbox_process(p_limit integer default 100)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_account private.eva_billing_accounts;
  v_receipt jsonb;
  v_results jsonb := '[]'::jsonb;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode = '42501';
  end if;
  if p_limit is null or p_limit not between 1 and 100 then
    raise exception 'eva_event_inbox_invalid_limit' using errcode = '22023';
  end if;
  for v_account in
    select * from private.eva_billing_accounts
    where owner_kind = 'customer' and status = 'active' and gateway = 'asaas'
    order by created_at, id
  loop
    v_receipt := public.eva_finance_contract_receivables_inbox_process(v_account.empresa_id,
      v_account.account_ref, p_limit);
    v_results := v_results || jsonb_build_array(jsonb_build_object('billingAccountId', v_account.id,
      'receipt', v_receipt));
  end loop;
  return jsonb_build_object('accounts', v_results, 'externalEffects', false);
end;
$$;

-- ---------------------------------------------------------------------------
-- C-Level: painel e reprocessamento das duas caixas.
-- ---------------------------------------------------------------------------
create or replace function public.eva_event_inbox_summary()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  perform private.eva_billing_account_assert_owner();
  return jsonb_build_object(
    'productEvents', coalesce((
      select jsonb_agg(jsonb_build_object('source', s.source, 'status', s.status, 'count', s.total,
        'oldestReceivedAt', s.oldest) order by s.source, s.status)
      from (select source, status, count(*) as total, min(received_at) as oldest
            from private.eva_event_inbox group by source, status) s), '[]'::jsonb),
    'asaasEvents', coalesce((
      select jsonb_agg(jsonb_build_object('status', s.status, 'holdReason', s.hold_reason, 'count', s.total,
        'oldestReceivedAt', s.oldest) order by s.status, s.hold_reason)
      from (select status, hold_reason, count(*) as total, min(received_at) as oldest
            from private.eva_finance_asaas_event_inbox group by status, hold_reason) s), '[]'::jsonb),
    'recentDead', coalesce((
      select jsonb_agg(jsonb_build_object('id', d.id, 'source', d.source, 'eventType', d.event_type,
        'lastError', d.last_error, 'attempts', d.attempts, 'receivedAt', d.received_at) order by d.received_at desc)
      from (select * from private.eva_event_inbox where status = 'DEAD' order by received_at desc limit 20) d), '[]'::jsonb),
    'calculatedAt', now()
  );
end;
$$;

create or replace function public.eva_event_inbox_requeue(p_ids uuid[], p_reason text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_product integer;
  v_asaas integer;
begin
  perform private.eva_billing_account_assert_owner();
  if p_ids is null or cardinality(p_ids) not between 1 and 500
     or char_length(btrim(coalesce(p_reason, ''))) < 3 then
    raise exception 'eva_event_inbox_invalid_requeue' using errcode = '22023';
  end if;
  update private.eva_event_inbox set status = 'RECEIVED', attempts = 0, next_attempt_at = now(),
    requeue_count = requeue_count + 1, processed_at = null, updated_at = now(),
    last_error = left('requeued: ' || btrim(p_reason), 300)
  where id = any(p_ids) and status in ('WAITING', 'IGNORED', 'DEAD');
  get diagnostics v_product = row_count;
  -- Asaas: só o que está HELD volta; PROCESSED nunca é baixado duas vezes.
  update private.eva_finance_asaas_event_inbox set status = 'PENDING_PROCESSING', hold_reason = null
  where id = any(p_ids) and status = 'HELD';
  get diagnostics v_asaas = row_count;
  return jsonb_build_object('productEvents', v_product, 'asaasEvents', v_asaas, 'externalEffects', false);
end;
$$;

-- ---------------------------------------------------------------------------
-- Permissões.
-- ---------------------------------------------------------------------------
revoke all on function private.eva_billing_usage_entries_append_only() from public, anon, authenticated;
revoke all on function private.eva_event_inbox_enqueue(text, text, text, uuid, uuid, uuid, timestamptz, jsonb)
  from public, anon, authenticated, service_role;
revoke all on function private.eva_event_inbox_handle_mobipedidos(private.eva_event_inbox) from public, anon, authenticated, service_role;
revoke all on function private.eva_event_inbox_handle(private.eva_event_inbox) from public, anon, authenticated, service_role;

revoke all on function public.eva_event_inbox_receive(text, text, text, text, uuid, timestamptz, jsonb) from public, anon, authenticated;
revoke all on function public.eva_event_inbox_process(text, integer) from public, anon, authenticated;
revoke all on function public.eva_finance_asaas_inbox_requeue_correlated(integer) from public, anon, authenticated;
revoke all on function public.eva_billing_customer_accounts_inbox_process(integer) from public, anon, authenticated;
revoke all on function public.eva_event_inbox_summary() from public, anon;
revoke all on function public.eva_event_inbox_requeue(uuid[], text) from public, anon;

grant execute on function public.eva_event_inbox_receive(text, text, text, text, uuid, timestamptz, jsonb) to service_role;
grant execute on function public.eva_event_inbox_process(text, integer) to service_role;
grant execute on function public.eva_finance_asaas_inbox_requeue_correlated(integer) to service_role;
grant execute on function public.eva_billing_customer_accounts_inbox_process(integer) to service_role;
grant execute on function public.eva_event_inbox_summary() to authenticated;
grant execute on function public.eva_event_inbox_requeue(uuid[], text) to authenticated;

commit;
