-- Frente 6: régua de cobrança pelo WhatsApp, oferta de retenção e risco.
--
-- Régua (por parcela em aberto de contrato ativo, a partir do que o Asaas e a
-- conciliação 20261024270100 já baixam em eva_finance_installments):
--   D_MINUS_3      lembrete 3 dias antes do vencimento;
--   D0             2ª via / PIX no dia (link da cobrança Asaas quando houver);
--   D_PLUS_1/3     atraso, com negociação dentro das regras de desconto;
--   PRE_SUSPENSION aviso antes de a cobertura acabar (suspensão na LSX).
-- Mensagens por template, sem LLM. Antes de cada envio: flag, horário, parcela
-- ainda em aberto, opt-out (crm_contact_suppressions/crm_contact_preferences),
-- chip conectado e cota do chip (private.eva_chip_pool_capacity + teto diário
-- da régua). Cada envio/pulo vira evento em eva_event_ledger e, havendo lead,
-- em crm_lead_audit_events (histórico).
--
-- Retenção: pedido de cancelamento grava o motivo no CRM; com a flag ligada,
-- devolve a oferta (desconto configurável). Aceite/recusa também vão para o
-- histórico. Nada aqui altera valor de cobrança no Asaas: o aceite fica
-- registrado para o financeiro aplicar.
--
-- Risco: pontuação simples (0–100) de inadimplência/cancelamento por contrato,
-- só leitura.
--
-- Flags eva.billing_dunning e eva.retention_offer nascem desligadas. O passo do
-- asaas-payment-inbox-worker que chama estas RPCs também fica desligado
-- (EVA_BILLING_DUNNING_MODE=off) e o envio ainda passa pelo portão global de
-- WhatsApp do messageDelivery. Migration só aditiva: tabelas e funções novas.
--
-- SECURITY DEFINER: as funções leem o schema private (sem grant para nenhum
-- papel) e o GRANT fica só em service_role, igual à conciliação Asaas.
begin;

insert into private.eva_feature_flag_defaults(flag_key, enabled, config)
values ('eva.billing_dunning', false, '{}'::jsonb),
       ('eva.retention_offer', false, '{}'::jsonb)
on conflict (flag_key) do nothing;

-- Regras por empresa. Sem linha = valores padrão abaixo.
create table private.eva_billing_dunning_settings (
  empresa_id uuid primary key references public.crm_empresas(id) on delete cascade,
  send_start_hour integer not null default 9 check (send_start_hour between 0 and 23),
  send_end_hour integer not null default 20 check (send_end_hour between 1 and 24),
  max_per_chip_day integer not null default 30 check (max_per_chip_day between 0 and 1000),
  suspend_after_days integer not null default 5 check (suspend_after_days between 1 and 60),
  warn_days_before integer not null default 1 check (warn_days_before between 0 and 10),
  d_plus_1_discount_bps integer not null default 0 check (d_plus_1_discount_bps between 0 and 5000),
  d_plus_3_discount_bps integer not null default 500 check (d_plus_3_discount_bps between 0 and 5000),
  max_discount_bps integer not null default 1000 check (max_discount_bps between 0 and 5000),
  retention_discount_bps integer not null default 2000 check (retention_discount_bps between 0 and 5000),
  retention_months integer not null default 1 check (retention_months between 1 and 12),
  updated_at timestamptz not null default now(),
  check (send_start_hour < send_end_hour),
  check (d_plus_1_discount_bps <= max_discount_bps and d_plus_3_discount_bps <= max_discount_bps)
);
alter table private.eva_billing_dunning_settings enable row level security;
revoke all on private.eva_billing_dunning_settings from public, anon, authenticated, service_role;

-- Templates: empresa_id nulo = padrão; uma linha da empresa substitui o padrão.
create table private.eva_billing_message_templates (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid references public.crm_empresas(id) on delete cascade,
  template_key text not null check (template_key in (
    'dunning.D_MINUS_3','dunning.D0','dunning.D_PLUS_1','dunning.D_PLUS_3',
    'dunning.PRE_SUSPENSION','retention.offer')),
  body text not null check (char_length(btrim(body)) between 10 and 1000),
  updated_at timestamptz not null default now(),
  unique nulls not distinct (empresa_id, template_key)
);
alter table private.eva_billing_message_templates enable row level security;
revoke all on private.eva_billing_message_templates from public, anon, authenticated, service_role;

insert into private.eva_billing_message_templates(empresa_id, template_key, body) values
  (null,'dunning.D_MINUS_3','Oi, {{nome}}! Aqui é a Eva da MobiMedical. Sua mensalidade de {{valor}} vence em {{vencimento}}. Para pagar com PIX: {{link}}. Se já pagou, desconsidere.'),
  (null,'dunning.D0','Oi, {{nome}}! Sua mensalidade MobiMedical de {{valor}} vence hoje. Segue a 2ª via com PIX: {{link}}. Assim seu pronto atendimento continua liberado.'),
  (null,'dunning.D_PLUS_1','Oi, {{nome}}. Não identificamos o pagamento da mensalidade de {{valor}} (venceu em {{vencimento}}). Para regularizar: {{link}}. Precisa de ajuda? É só responder aqui.'),
  (null,'dunning.D_PLUS_3','Oi, {{nome}}. Sua mensalidade de {{valor}} está em aberto desde {{vencimento}}. Pagando até {{data_suspensao}}, fica {{valor_com_desconto}} ({{desconto}} de desconto). Link: {{link}}. Responda se quiser negociar.'),
  (null,'dunning.PRE_SUSPENSION','{{nome}}, seu acesso ao pronto atendimento MobiMedical será suspenso em {{data_suspensao}} por falta de pagamento ({{valor}}). Para manter tudo ativo, pague por aqui: {{link}}.'),
  (null,'retention.offer','Entendi, {{nome}}. Antes de cancelar: podemos te dar {{desconto}} de desconto por {{meses}} mês(es), ficando {{valor_com_desconto}}. Quer continuar com a MobiMedical? Responda SIM ou NÃO.');

-- Uma linha por parcela e passo: o plano é idempotente.
create table private.eva_billing_dunning_messages (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  installment_id uuid not null references public.eva_finance_installments(id) on delete restrict,
  contract_id uuid not null references public.eva_finance_contracts(id) on delete restrict,
  step text not null check (step in ('D_MINUS_3','D0','D_PLUS_1','D_PLUS_3','PRE_SUSPENSION')),
  scheduled_for date not null,
  status text not null default 'PLANNED'
    check (status in ('PLANNED','CLAIMED','SENT','SKIPPED','FAILED','CANCELLED')),
  skip_reason text check (skip_reason is null or skip_reason ~ '^[a-z0-9_]{1,80}$'),
  destination_hash text check (destination_hash is null or destination_hash ~ '^[0-9a-f]{64}$'),
  device_id uuid,
  conversation_id uuid,
  discount_bps integer not null default 0 check (discount_bps between 0 and 5000),
  amount_cents bigint check (amount_cents is null or amount_cents >= 0),
  body text,
  claim_token uuid,
  claimed_at timestamptz,
  attempts integer not null default 0 check (attempts >= 0),
  sent_at timestamptz,
  error_code text check (error_code is null or error_code ~ '^[a-z0-9_]{1,80}$'),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (installment_id, step)
);
create index eva_billing_dunning_messages_due_idx
  on private.eva_billing_dunning_messages(empresa_id, scheduled_for) where status in ('PLANNED','CLAIMED');
create index eva_billing_dunning_messages_device_day_idx
  on private.eva_billing_dunning_messages(device_id, sent_at) where status = 'SENT';
alter table private.eva_billing_dunning_messages enable row level security;
revoke all on private.eva_billing_dunning_messages from public, anon, authenticated, service_role;

create table private.eva_retention_requests (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  contract_id uuid not null references public.eva_finance_contracts(id) on delete restrict,
  lead_id uuid references public.crm_leads(id) on delete set null,
  reason_code text not null check (reason_code in
    ('PRICE','NOT_USING','FINANCIAL','SERVICE_QUALITY','OTHER_PLAN','MOVED','OTHER')),
  reason_text text check (reason_text is null or char_length(reason_text) <= 500),
  channel text not null check (channel in ('WHATSAPP','PORTAL','HUMAN')),
  status text not null check (status in ('RECORDED','OFFERED','ACCEPTED','DECLINED')),
  offer_discount_bps integer check (offer_discount_bps is null or offer_discount_bps between 0 and 5000),
  offer_months integer check (offer_months is null or offer_months between 1 and 12),
  decided_at timestamptz,
  created_at timestamptz not null default now()
);
create index eva_retention_requests_contract_idx
  on private.eva_retention_requests(empresa_id, contract_id, created_at desc);
alter table private.eva_retention_requests enable row level security;
revoke all on private.eva_retention_requests from public, anon, authenticated, service_role;

-- ── Funções internas ────────────────────────────────────────────────────────

create function private.eva_billing_settings_for(p_empresa_id uuid)
returns private.eva_billing_dunning_settings
language sql stable security definer set search_path='' as $$
  select coalesce(
    (select s from private.eva_billing_dunning_settings s where s.empresa_id=p_empresa_id),
    row(p_empresa_id,9,20,30,5,1,0,500,1000,2000,1,pg_catalog.now())::private.eva_billing_dunning_settings);
$$;
revoke all on function private.eva_billing_settings_for(uuid) from public, anon, authenticated, service_role;

-- Telefone canônico: 55 + DDD; o 9 só entra em celular antigo (fixo continua
-- fixo, regra de 20261024260300).
create function private.eva_billing_canonical_phone(p_phone text)
returns text language plpgsql immutable set search_path='' as $$
declare v text := pg_catalog.regexp_replace(coalesce(p_phone,''),'\D','','g');
begin
  if pg_catalog.char_length(v) in (10,11) then v := '55'||v; end if;
  v := private.eva_br_mobile_ninth_digit(v);
  if pg_catalog.char_length(v) not between 12 and 15 then return null; end if;
  return v;
end; $$;
revoke all on function private.eva_billing_canonical_phone(text) from public, anon, authenticated, service_role;

create function private.eva_billing_money(p_cents bigint)
returns text language sql immutable set search_path='' as $$
  select 'R$ '||pg_catalog.replace(pg_catalog.to_char(coalesce(p_cents,0)/100.0,'FM999999990.00'),'.',',');
$$;
revoke all on function private.eva_billing_money(bigint) from public, anon, authenticated, service_role;

-- Troca {{chave}} pelo valor; chave sem valor vira vazio (nunca sobra "{{").
create function private.eva_billing_render(p_body text, p_vars jsonb)
returns text language plpgsql immutable set search_path='' as $$
declare v text := p_body; k text; val text;
begin
  for k, val in select key, value from jsonb_each_text(coalesce(p_vars,'{}'::jsonb)) loop
    v := pg_catalog.replace(v, '{{'||k||'}}', coalesce(val,''));
  end loop;
  return pg_catalog.regexp_replace(v, '\{\{[a-z_]+\}\}', '', 'g');
end; $$;
revoke all on function private.eva_billing_render(text, jsonb) from public, anon, authenticated, service_role;

create function private.eva_billing_template(p_empresa_id uuid, p_key text)
returns text language sql stable security definer set search_path='' as $$
  select t.body from private.eva_billing_message_templates t
   where t.template_key=p_key and (t.empresa_id=p_empresa_id or t.empresa_id is null)
   order by t.empresa_id is null limit 1;
$$;
revoke all on function private.eva_billing_template(uuid, text) from public, anon, authenticated, service_role;

-- Desconto permitido para a parcela pelo atraso: D+3 em diante usa a regra de
-- D+3, D+1/D+2 a de D+1; nunca acima do teto.
create function private.eva_billing_discount_bps(p_settings private.eva_billing_dunning_settings, p_days_overdue integer)
returns integer language sql immutable set search_path='' as $$
  select least(p_settings.max_discount_bps, case
    when p_days_overdue >= 3 then p_settings.d_plus_3_discount_bps
    when p_days_overdue >= 1 then p_settings.d_plus_1_discount_bps
    else 0 end);
$$;
revoke all on function private.eva_billing_discount_bps(private.eva_billing_dunning_settings, integer)
  from public, anon, authenticated, service_role;

-- Último dia coberto: coverage_until do período do plano do paciente, senão
-- vencimento + suspend_after_days.
create function private.eva_billing_suspension_date(p_installment_id uuid, p_due date, p_settings private.eva_billing_dunning_settings)
returns date language sql stable security definer set search_path='' as $$
  select coalesce(
    (select (p.coverage_until at time zone 'America/Sao_Paulo')::date
       from private.eva_patient_plan_subscription_periods p where p.installment_id=p_installment_id),
    p_due + p_settings.suspend_after_days);
$$;
revoke all on function private.eva_billing_suspension_date(uuid, date, private.eva_billing_dunning_settings)
  from public, anon, authenticated, service_role;

create function private.eva_billing_history(
  p_empresa_id uuid, p_lead_id uuid, p_aggregate_type text, p_aggregate_id uuid,
  p_event_type text, p_payload jsonb
) returns void language plpgsql security definer set search_path='' as $$
begin
  insert into public.eva_event_ledger(empresa_id, aggregate_type, aggregate_id, event_type, payload)
  values (p_empresa_id, p_aggregate_type, p_aggregate_id, p_event_type,
          p_payload || jsonb_build_object('externalEffects', false));
  if p_lead_id is not null then
    insert into public.crm_lead_audit_events(empresa_id, lead_id, source, action, metadata)
    values (p_empresa_id, p_lead_id, 'eva_billing', p_event_type, p_payload);
  end if;
end; $$;
revoke all on function private.eva_billing_history(uuid, uuid, text, uuid, text, jsonb)
  from public, anon, authenticated, service_role;

-- ── Régua ───────────────────────────────────────────────────────────────────

-- Cria os passos que vencem hoje (ou ontem, se o worker ficou parado) para
-- as parcelas em aberto; cancela passos de parcelas já pagas.
create function public.eva_billing_dunning_plan(p_empresa_id uuid, p_at timestamptz default now())
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  v_today date := (p_at at time zone 'America/Sao_Paulo')::date;
  v_settings private.eva_billing_dunning_settings;
  v_planned integer := 0;
  v_cancelled integer := 0;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode='42501';
  end if;
  if p_empresa_id is null or p_at is null then
    raise exception 'billing_dunning_invalid_input' using errcode='22023';
  end if;
  if not private.eva_chips_flag(p_empresa_id, 'eva.billing_dunning') then
    return jsonb_build_object('planned',0,'cancelled',0,'reason','flag_off','externalEffects',false);
  end if;
  v_settings := private.eva_billing_settings_for(p_empresa_id);

  update private.eva_billing_dunning_messages m
     set status='CANCELLED', skip_reason='installment_closed', updated_at=pg_catalog.now()
    from public.eva_finance_installments i
   where m.installment_id=i.id and m.empresa_id=p_empresa_id
     and m.status='PLANNED' and i.status not in ('pending','overdue');
  get diagnostics v_cancelled = row_count;

  with open_installments as (
    select i.id, i.contract_id, i.due_date,
           private.eva_billing_suspension_date(i.id, i.due_date, v_settings) as suspend_on
      from public.eva_finance_installments i
      join public.eva_finance_contracts c on c.id=i.contract_id and c.empresa_id=p_empresa_id
     where i.empresa_id=p_empresa_id and i.status in ('pending','overdue')
       and c.status='active' and c.cancelled_at is null
       and i.due_date between v_today - 70 and v_today + 3
  ), steps as (
    select o.id, o.contract_id, s.step, s.on_date
      from open_installments o
      cross join lateral (values
        ('D_MINUS_3', o.due_date - 3),
        ('D0', o.due_date),
        ('D_PLUS_1', o.due_date + 1),
        ('D_PLUS_3', o.due_date + 3),
        ('PRE_SUSPENSION', o.suspend_on - v_settings.warn_days_before)
      ) as s(step, on_date)
     where s.on_date between v_today - 1 and v_today
       and (s.step = 'PRE_SUSPENSION' or s.on_date < o.suspend_on)
  )
  insert into private.eva_billing_dunning_messages(empresa_id, installment_id, contract_id, step, scheduled_for)
  select p_empresa_id, s.id, s.contract_id, s.step, s.on_date from steps s
  on conflict (installment_id, step) do nothing;
  get diagnostics v_planned = row_count;

  return jsonb_build_object('planned',v_planned,'cancelled',v_cancelled,'externalEffects',false);
end; $$;
revoke all on function public.eva_billing_dunning_plan(uuid, timestamptz) from public, anon, authenticated;
grant execute on function public.eva_billing_dunning_plan(uuid, timestamptz) to service_role;

-- Separa até p_limit mensagens prontas para envio, já renderizadas. Só o
-- passo mais recente de cada parcela sai; os anteriores ficam SKIPPED.
create function public.eva_billing_dunning_claim(p_empresa_id uuid, p_limit integer, p_at timestamptz default now())
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  v_today date := (p_at at time zone 'America/Sao_Paulo')::date;
  v_hour integer := extract(hour from (p_at at time zone 'America/Sao_Paulo'))::integer;
  v_day_start timestamptz := v_today::timestamp at time zone 'America/Sao_Paulo';
  v_settings private.eva_billing_dunning_settings;
  m record;
  v_phone text; v_hash text; v_lead uuid;
  v_conv record;
  v_capacity jsonb;
  v_sent_today integer;
  v_days_overdue integer; v_discount integer; v_final bigint; v_suspend date;
  v_link text; v_body text; v_token uuid;
  v_items jsonb := '[]'::jsonb;
  v_skipped integer := 0; v_deferred integer := 0;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode='42501';
  end if;
  if p_empresa_id is null or p_at is null or p_limit is null or p_limit not between 1 and 200 then
    raise exception 'billing_dunning_invalid_input' using errcode='22023';
  end if;
  if not private.eva_chips_flag(p_empresa_id, 'eva.billing_dunning') then
    return jsonb_build_object('items','[]'::jsonb,'reason','flag_off','externalEffects',false);
  end if;
  v_settings := private.eva_billing_settings_for(p_empresa_id);
  if v_hour < v_settings.send_start_hour or v_hour >= v_settings.send_end_hour then
    return jsonb_build_object('items','[]'::jsonb,'reason','outside_send_hours','externalEffects',false);
  end if;

  -- Um envio que não confirmou em 30 min volta para a fila; o outbox usa a
  -- mesma chave de idempotência, então não há segunda mensagem.
  update private.eva_billing_dunning_messages set status='PLANNED', claim_token=null, updated_at=pg_catalog.now()
   where empresa_id=p_empresa_id and status='CLAIMED' and claimed_at < p_at - interval '30 minutes';

  update private.eva_billing_dunning_messages older
     set status='SKIPPED', skip_reason='superseded', updated_at=pg_catalog.now()
   where older.empresa_id=p_empresa_id and older.status='PLANNED'
     and exists (select 1 from private.eva_billing_dunning_messages newer
                  where newer.installment_id=older.installment_id and newer.id<>older.id
                    and newer.status in ('PLANNED','CLAIMED','SENT')
                    and (newer.scheduled_for, array_position(array['D_MINUS_3','D0','D_PLUS_1','D_PLUS_3','PRE_SUSPENSION'], newer.step))
                      > (older.scheduled_for, array_position(array['D_MINUS_3','D0','D_PLUS_1','D_PLUS_3','PRE_SUSPENSION'], older.step)));

  for m in
    select msg.*, i.status as installment_status, i.due_date, i.amount_cents as installment_cents,
           c.status as contract_status, c.cancelled_at, cu.legal_name, cu.phone,
           coalesce(c.source_lead_id, cu.source_lead_id) as lead_id
      from private.eva_billing_dunning_messages msg
      join public.eva_finance_installments i on i.id=msg.installment_id
      join public.eva_finance_contracts c on c.id=msg.contract_id
      join public.eva_finance_customers cu on cu.id=c.customer_id
     where msg.empresa_id=p_empresa_id and msg.status='PLANNED' and msg.scheduled_for <= v_today
     order by msg.scheduled_for, msg.created_at
     for update of msg skip locked
  loop
    exit when jsonb_array_length(v_items) >= p_limit;
    v_lead := m.lead_id;

    if m.installment_status not in ('pending','overdue') or m.contract_status <> 'active' or m.cancelled_at is not null then
      update private.eva_billing_dunning_messages set status='CANCELLED', skip_reason='installment_closed', updated_at=pg_catalog.now() where id=m.id;
      continue;
    end if;
    if m.scheduled_for < v_today - 1 then
      update private.eva_billing_dunning_messages set status='SKIPPED', skip_reason='expired', updated_at=pg_catalog.now() where id=m.id;
      v_skipped := v_skipped + 1;
      continue;
    end if;

    v_phone := private.eva_billing_canonical_phone(m.phone);
    if v_phone is null then
      update private.eva_billing_dunning_messages set status='SKIPPED', skip_reason='no_phone', updated_at=pg_catalog.now() where id=m.id;
      perform private.eva_billing_history(p_empresa_id, v_lead, 'finance.installment', m.installment_id,
        'billing.dunning.skipped', jsonb_build_object('messageId',m.id,'step',m.step,'reason','no_phone'));
      v_skipped := v_skipped + 1;
      continue;
    end if;
    v_hash := pg_catalog.encode(extensions.digest(v_phone,'sha256'),'hex');
    if v_lead is null then
      select ident.lead_id into v_lead from public.crm_lead_identities ident
       where ident.empresa_id=p_empresa_id and ident.kind='phone' and ident.canonical_value=v_phone limit 1;
    end if;

    if exists (select 1 from public.crm_contact_suppressions s
                where s.empresa_id=p_empresa_id and s.active and s.channel in ('all','whatsapp')
                  and (s.destination_hash=v_hash or (v_lead is not null and s.lead_id=v_lead)))
       or exists (select 1 from public.crm_contact_preferences pr
                   where pr.empresa_id=p_empresa_id and pr.lead_id=v_lead
                     and pr.channel='whatsapp' and pr.preference='opted_out') then
      update private.eva_billing_dunning_messages set status='SKIPPED', skip_reason='opted_out',
        destination_hash=v_hash, updated_at=pg_catalog.now() where id=m.id;
      perform private.eva_billing_history(p_empresa_id, v_lead, 'finance.installment', m.installment_id,
        'billing.dunning.skipped', jsonb_build_object('messageId',m.id,'step',m.step,'reason','opted_out'));
      v_skipped := v_skipped + 1;
      continue;
    end if;

    -- Chip: o da conversa mais recente com o cliente nesta empresa.
    select conv.id, conv.device_id into v_conv
      from public.conversations conv
      join public.devices d on d.id=conv.device_id
     where conv.empresa_id=p_empresa_id
       and private.eva_billing_canonical_phone(conv.contact_number)=v_phone
       and d.status='connected' and (d.circuit_open_until is null or d.circuit_open_until <= p_at)
     order by conv.last_message_at desc nulls last, conv.created_at desc
     limit 1;
    if v_conv.device_id is null then
      -- Sem chip conectado agora: tenta de novo no próximo ciclo (o passo
      -- expira depois de um dia).
      v_deferred := v_deferred + 1;
      continue;
    end if;
    select count(*) into v_sent_today from private.eva_billing_dunning_messages x
     where x.device_id=v_conv.device_id and x.status in ('SENT','CLAIMED')
       and coalesce(x.sent_at, x.claimed_at) >= v_day_start;
    v_capacity := private.eva_chip_pool_capacity(v_conv.device_id, p_at);
    if v_sent_today >= v_settings.max_per_chip_day
       or (coalesce((v_capacity->>'inPool')::boolean,false)
           and coalesce((v_capacity#>>'{remaining,reply}')::integer,0) <= 0) then
      v_deferred := v_deferred + 1;
      continue;
    end if;

    v_days_overdue := greatest(v_today - m.due_date, 0);
    v_discount := case when m.step in ('D_PLUS_1','D_PLUS_3') then private.eva_billing_discount_bps(v_settings, v_days_overdue) else 0 end;
    v_final := m.installment_cents - (m.installment_cents * v_discount / 10000);
    v_suspend := private.eva_billing_suspension_date(m.installment_id, m.due_date, v_settings);
    select p.payment_url into v_link from private.eva_patient_plan_subscription_periods p where p.installment_id=m.installment_id;
    v_body := private.eva_billing_render(private.eva_billing_template(p_empresa_id, 'dunning.'||m.step), jsonb_build_object(
      'nome', pg_catalog.split_part(btrim(m.legal_name),' ',1),
      'valor', private.eva_billing_money(m.installment_cents),
      'valor_com_desconto', private.eva_billing_money(v_final),
      'desconto', pg_catalog.replace(pg_catalog.to_char(v_discount/100.0,'FM990.##'),'.',',')||'%',
      'vencimento', pg_catalog.to_char(m.due_date,'DD/MM'),
      'data_suspensao', pg_catalog.to_char(v_suspend,'DD/MM'),
      'link', coalesce(v_link,'o portal do paciente')));
    if v_body is null then
      update private.eva_billing_dunning_messages set status='SKIPPED', skip_reason='template_missing', updated_at=pg_catalog.now() where id=m.id;
      v_skipped := v_skipped + 1;
      continue;
    end if;

    v_token := gen_random_uuid();
    update private.eva_billing_dunning_messages set status='CLAIMED', claim_token=v_token, claimed_at=p_at,
      attempts=attempts+1, destination_hash=v_hash, device_id=v_conv.device_id, conversation_id=v_conv.id,
      discount_bps=v_discount, amount_cents=v_final, body=v_body, updated_at=pg_catalog.now()
     where id=m.id;
    v_items := v_items || jsonb_build_array(jsonb_build_object(
      'id', m.id, 'claimToken', v_token, 'step', m.step, 'deviceId', v_conv.device_id,
      'conversationId', v_conv.id, 'destination', v_phone, 'body', v_body,
      'idempotencyKey', 'billing-dunning:'||m.id));
  end loop;

  return jsonb_build_object('items',v_items,'skipped',v_skipped,'deferred',v_deferred,'externalEffects',false);
end; $$;
revoke all on function public.eva_billing_dunning_claim(uuid, integer, timestamptz) from public, anon, authenticated;
grant execute on function public.eva_billing_dunning_claim(uuid, integer, timestamptz) to service_role;

create function public.eva_billing_dunning_complete(
  p_message_id uuid, p_claim_token uuid, p_outcome text, p_error_code text default null
) returns jsonb language plpgsql security definer set search_path='' as $$
declare
  m private.eva_billing_dunning_messages;
  v_lead uuid;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode='42501';
  end if;
  if p_message_id is null or p_claim_token is null or p_outcome is null or p_outcome not in ('SENT','FAILED')
     or (p_error_code is not null and p_error_code !~ '^[a-z0-9_]{1,80}$') then
    raise exception 'billing_dunning_invalid_input' using errcode='22023';
  end if;
  select * into m from private.eva_billing_dunning_messages where id=p_message_id for update;
  if m.id is null or m.status <> 'CLAIMED' or m.claim_token is distinct from p_claim_token then
    return jsonb_build_object('completed',false,'reason','not_claimed','externalEffects',false);
  end if;
  update private.eva_billing_dunning_messages set
    status=p_outcome, sent_at=case when p_outcome='SENT' then pg_catalog.now() end,
    error_code=p_error_code, claim_token=null, updated_at=pg_catalog.now()
   where id=m.id;
  select coalesce(c.source_lead_id, cu.source_lead_id) into v_lead
    from public.eva_finance_contracts c join public.eva_finance_customers cu on cu.id=c.customer_id
   where c.id=m.contract_id;
  perform private.eva_billing_history(m.empresa_id, v_lead, 'finance.installment', m.installment_id,
    case when p_outcome='SENT' then 'billing.dunning.sent' else 'billing.dunning.failed' end,
    jsonb_build_object('messageId',m.id,'step',m.step,'deviceId',m.device_id,'conversationId',m.conversation_id,
      'discountBps',m.discount_bps,'amountCents',m.amount_cents,'errorCode',p_error_code));
  return jsonb_build_object('completed',true,'status',p_outcome,'externalEffects',false);
end; $$;
revoke all on function public.eva_billing_dunning_complete(uuid, uuid, text, text) from public, anon, authenticated;
grant execute on function public.eva_billing_dunning_complete(uuid, uuid, text, text) to service_role;

-- Proposta de negociação para uma parcela em atraso, dentro das regras.
-- Só calcula; não cria nem altera cobrança no Asaas.
create function public.eva_billing_negotiation_offer(p_installment_id uuid, p_at timestamptz default now())
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare
  i public.eva_finance_installments;
  v_settings private.eva_billing_dunning_settings;
  v_days integer; v_bps integer;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode='42501';
  end if;
  select * into i from public.eva_finance_installments where id=p_installment_id;
  if i.id is null then
    raise exception 'billing_installment_not_found' using errcode='22023';
  end if;
  if i.status not in ('pending','overdue') then
    return jsonb_build_object('eligible',false,'reason','installment_closed','externalEffects',false);
  end if;
  v_settings := private.eva_billing_settings_for(i.empresa_id);
  v_days := greatest((p_at at time zone 'America/Sao_Paulo')::date - i.due_date, 0);
  v_bps := private.eva_billing_discount_bps(v_settings, v_days);
  return jsonb_build_object('eligible', v_days >= 1, 'daysOverdue', v_days, 'discountBps', v_bps,
    'amountCents', i.amount_cents, 'finalAmountCents', i.amount_cents - (i.amount_cents * v_bps / 10000),
    'payUntil', pg_catalog.to_char(private.eva_billing_suspension_date(i.id, i.due_date, v_settings),'YYYY-MM-DD'),
    'externalEffects', false);
end; $$;
revoke all on function public.eva_billing_negotiation_offer(uuid, timestamptz) from public, anon, authenticated;
grant execute on function public.eva_billing_negotiation_offer(uuid, timestamptz) to service_role;

-- ── Retenção ────────────────────────────────────────────────────────────────

-- O motivo sempre fica no CRM; a oferta só sai com eva.retention_offer ligada.
create function public.eva_retention_request_record(
  p_empresa_id uuid, p_contract_id uuid, p_reason_code text, p_reason_text text, p_channel text
) returns jsonb language plpgsql security definer set search_path='' as $$
declare
  c record;
  v_settings private.eva_billing_dunning_settings;
  v_offer boolean;
  v_monthly bigint;
  v_id uuid;
  v_body text;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode='42501';
  end if;
  if p_empresa_id is null or p_contract_id is null or p_reason_code is null or p_channel is null
     or (p_reason_text is not null and pg_catalog.char_length(p_reason_text) > 500) then
    raise exception 'retention_invalid_input' using errcode='22023';
  end if;
  select ct.id, ct.status, ct.cancelled_at, cu.legal_name,
         coalesce(ct.source_lead_id, cu.source_lead_id) as lead_id
    into c
    from public.eva_finance_contracts ct join public.eva_finance_customers cu on cu.id=ct.customer_id
   where ct.id=p_contract_id and ct.empresa_id=p_empresa_id;
  if c.id is null then
    raise exception 'retention_contract_outside_tenant' using errcode='42501';
  end if;
  v_settings := private.eva_billing_settings_for(p_empresa_id);
  v_offer := private.eva_chips_flag(p_empresa_id, 'eva.retention_offer')
             and c.status='active' and c.cancelled_at is null
             and not exists (select 1 from private.eva_retention_requests r
                              where r.contract_id=p_contract_id and r.status in ('OFFERED','ACCEPTED')
                                and r.created_at > pg_catalog.now() - interval '180 days');
  insert into private.eva_retention_requests(empresa_id, contract_id, lead_id, reason_code, reason_text, channel,
    status, offer_discount_bps, offer_months)
  values (p_empresa_id, p_contract_id, c.lead_id, p_reason_code, nullif(btrim(p_reason_text),''), p_channel,
    case when v_offer then 'OFFERED' else 'RECORDED' end,
    case when v_offer then v_settings.retention_discount_bps end,
    case when v_offer then v_settings.retention_months end)
  returning id into v_id;

  if v_offer then
    select i.amount_cents into v_monthly from public.eva_finance_installments i
     where i.contract_id=p_contract_id order by i.due_date desc limit 1;
    v_body := private.eva_billing_render(private.eva_billing_template(p_empresa_id,'retention.offer'), jsonb_build_object(
      'nome', pg_catalog.split_part(btrim(c.legal_name),' ',1),
      'desconto', pg_catalog.replace(pg_catalog.to_char(v_settings.retention_discount_bps/100.0,'FM990.##'),'.',',')||'%',
      'meses', v_settings.retention_months::text,
      'valor_com_desconto', private.eva_billing_money(coalesce(v_monthly,0) - (coalesce(v_monthly,0) * v_settings.retention_discount_bps / 10000))));
  end if;

  perform private.eva_billing_history(p_empresa_id, c.lead_id, 'finance.contract', p_contract_id,
    'retention.cancellation_requested', jsonb_build_object('requestId',v_id,'reasonCode',p_reason_code,
      'channel',p_channel,'offered',v_offer));
  return jsonb_build_object('requestId',v_id,'offered',v_offer,'message',v_body,
    'discountBps',case when v_offer then v_settings.retention_discount_bps end,
    'months',case when v_offer then v_settings.retention_months end,'externalEffects',false);
end; $$;
revoke all on function public.eva_retention_request_record(uuid, uuid, text, text, text) from public, anon, authenticated;
grant execute on function public.eva_retention_request_record(uuid, uuid, text, text, text) to service_role;

create function public.eva_retention_decide(p_request_id uuid, p_accepted boolean)
returns jsonb language plpgsql security definer set search_path='' as $$
declare r private.eva_retention_requests;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode='42501';
  end if;
  if p_request_id is null or p_accepted is null then
    raise exception 'retention_invalid_input' using errcode='22023';
  end if;
  select * into r from private.eva_retention_requests where id=p_request_id for update;
  if r.id is null or r.status <> 'OFFERED' then
    return jsonb_build_object('decided',false,'reason','no_open_offer','externalEffects',false);
  end if;
  update private.eva_retention_requests
     set status=case when p_accepted then 'ACCEPTED' else 'DECLINED' end, decided_at=pg_catalog.now()
   where id=r.id;
  perform private.eva_billing_history(r.empresa_id, r.lead_id, 'finance.contract', r.contract_id,
    case when p_accepted then 'retention.offer_accepted' else 'retention.offer_declined' end,
    jsonb_build_object('requestId',r.id,'reasonCode',r.reason_code,'discountBps',r.offer_discount_bps,
      'months',r.offer_months,'financeActionRequired',p_accepted));
  return jsonb_build_object('decided',true,'accepted',p_accepted,'externalEffects',false);
end; $$;
revoke all on function public.eva_retention_decide(uuid, boolean) from public, anon, authenticated;
grant execute on function public.eva_retention_decide(uuid, boolean) to service_role;

-- ── Risco ───────────────────────────────────────────────────────────────────

-- Pontuação 0–100 por contrato ativo, somando fatores simples:
--   parcela em atraso agora: 30 + 1 por dia (até +20);
--   pagamentos atrasados nos últimos 180 dias: 8 cada (até 24);
--   pedido de cancelamento nos últimos 90 dias: 20;
--   opt-out de WhatsApp: 6.
create function public.eva_billing_risk_scores(p_empresa_id uuid, p_limit integer default 100, p_at timestamptz default now())
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare v_today date := (p_at at time zone 'America/Sao_Paulo')::date;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode='42501';
  end if;
  if p_empresa_id is null or p_limit is null or p_limit not between 1 and 1000 then
    raise exception 'billing_risk_invalid_input' using errcode='22023';
  end if;
  return coalesce((
    select jsonb_agg(row_to_json(x)::jsonb order by x.score desc, x."contractId")
    from (
      select f."contractId", f."leadId",
             least(100, f.overdue_pts + f.late_pts + f.retention_pts + f.optout_pts) as score,
             case when f.overdue_pts + f.late_pts + f.retention_pts + f.optout_pts >= 60 then 'ALTO'
                  when f.overdue_pts + f.late_pts + f.retention_pts + f.optout_pts >= 30 then 'MEDIO'
                  else 'BAIXO' end as band,
             jsonb_build_object('daysOverdue', f.days_overdue, 'latePayments180d', f.late_count,
               'cancellationRequested', f.retention_pts > 0, 'optedOut', f.optout_pts > 0) as factors
      from (
        select c.id as "contractId", coalesce(c.source_lead_id, cu.source_lead_id) as "leadId",
               od.days_overdue,
               case when od.days_overdue is null then 0 else 30 + least(od.days_overdue, 20) end as overdue_pts,
               lp.late_count,
               least(lp.late_count * 8, 24) as late_pts,
               case when exists (select 1 from private.eva_retention_requests r
                                  where r.contract_id=c.id and r.created_at > p_at - interval '90 days')
                    then 20 else 0 end as retention_pts,
               case when exists (select 1 from public.crm_contact_preferences pr
                                  where pr.empresa_id=p_empresa_id and pr.lead_id=coalesce(c.source_lead_id, cu.source_lead_id)
                                    and pr.channel='whatsapp' and pr.preference='opted_out')
                    then 6 else 0 end as optout_pts
          from public.eva_finance_contracts c
          join public.eva_finance_customers cu on cu.id=c.customer_id
          left join lateral (
            select max(v_today - i.due_date) as days_overdue from public.eva_finance_installments i
             where i.contract_id=c.id and i.status in ('pending','overdue') and i.due_date < v_today
          ) od on true
          left join lateral (
            select count(*)::integer as late_count
              from public.eva_finance_installments i
              join public.eva_finance_payments pay on pay.installment_id=i.id and pay.status='confirmed'
             where i.contract_id=c.id and pay.paid_at > p_at - interval '180 days'
               and (pay.paid_at at time zone 'America/Sao_Paulo')::date > i.due_date
          ) lp on true
         where c.empresa_id=p_empresa_id and c.status='active' and c.cancelled_at is null
      ) f
      order by score desc, f."contractId"
      limit p_limit
    ) x), '[]'::jsonb);
end; $$;
revoke all on function public.eva_billing_risk_scores(uuid, integer, timestamptz) from public, anon, authenticated;
grant execute on function public.eva_billing_risk_scores(uuid, integer, timestamptz) to service_role;

notify pgrst, 'reload schema';
commit;
