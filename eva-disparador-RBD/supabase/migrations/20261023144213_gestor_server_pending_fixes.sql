-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/migrations/202610170022_server_pending_fixes.sql
-- Portabilidade: docs/eva-unification/gestorflow-portabilidade.md
set search_path = gestor, gestor_private, extensions;

begin;

-- Frente 28: pendências do servidor antes do PR. Nenhuma migration anterior é
-- editada (podem já estar aplicadas); tudo aqui é create or replace ou novo.
--
-- 1. Portal de segunda via: o diretório passa a trazer, para parcelas de venda
--    e locação de veículo, o bem (vehicle_asset_id, só para o servidor decifrar
--    a placa), o modelo (vehicle_model) e o total de parcelas do plano
--    (installment_count). A placa continua só cifrada no banco; a Edge
--    Function public-payment-portal decifra e devolve mascarada ("RTA-**21").
-- 2. Reservas de estoque vencidas: gestor_private.expire_vehicle_reservations (0012)
--    ganha versão por organização e passa a rodar pelo scheduled-jobs-worker no
--    job EXPIRE_VEHICLE_RESERVATIONS (de hora em hora), criado como o
--    RUN_COLLECTION_CADENCE da 0014.
-- 3. Caução cancelada no acerto final da locação (0018): quando uma parcela
--    SECURITY_DEPOSIT já emitida é cancelada, cada cobrança aberta dela vira um
--    evento CHARGE_CANCELLATION_REQUESTED no outbox (destino ASAAS). O
--    outbox-worker cancela no Asaas (cancelAsaasCharge, mesma regra da
--    reemissão: paga ou em análise não é cancelada e vai para dead letter) e
--    depois a cobrança local. Cobrança local nunca enviada só é cancelada no
--    Flow. Cobranço gateway manual com id externo não entra no outbox: segue o aviso do
--    acerto para cancelar no gateway.
-- 4. gestor_private.vehicle_rental_ensure_operations (0018) passa a escolher o plano da
--    locação quando o contrato também tem cobrança avulsa ligada (0011).

-- ---------------------------------------------------------------------------
-- 1. Diretório do portal de segunda via
-- ---------------------------------------------------------------------------

-- Mesmas colunas e filtros de 202610170019, mais três no fim. Veículo da
-- parcela: o da classificação da locação (troca de veículo) ou o do contrato.
-- Total de parcelas só quando o plano tem quantidade fixa e a parcela está
-- dentro dela (locação semanal sem fim e cobranças extras ficam sem total;
-- quitação antecipada também).
create or replace view gestor.app_public_receivable_directory
with (security_invoker = true)
as
select
  i.id as installment_id,
  i.organization_id,
  rp.counterparty_id,
  coalesce(ag.number, op.number, 'Cobrança avulsa')::text as agreement_number,
  case
    when rp.schedule_type = 'STANDALONE_CHARGE' then 'STANDALONE_CHARGE'
    else ag.agreement_type
  end::text as agreement_type,
  case
    when rp.schedule_type = 'STANDALONE_CHARGE' then
      concat_ws(' · ', nullif(btrim(rp.description), ''), a.name)
    else a.name
  end::text as asset_name,
  i.sequence,
  i.due_date,
  i.original_amount_cents,
  i.paid_amount_cents,
  i.status,
  calc.days_late,
  calc.days_until_due,
  calc.discount_cents,
  calc.late_fee_cents,
  calc.interest_cents,
  calc.correction_cents,
  calc.updated_amount_cents,
  veh.asset_id as vehicle_asset_id,
  nullif(concat_ws(' ', nullif(btrim(veh.make), ''), nullif(btrim(veh.model), ''),
    nullif(btrim(veh."trim"), '')), '')::text as vehicle_model,
  case
    when rp.schedule_type in ('VEHICLE_SALE', 'VEHICLE_RENT')
      and rp.installment_count is not null
      and i.sequence <= rp.installment_count
      and coalesce(i.installment_kind, 'REGULAR') = 'REGULAR'
    then rp.installment_count
  end::integer as installment_count
from gestor.receivable_installments i
join gestor.receivable_plans rp on rp.id = i.receivable_plan_id
left join gestor.asset_agreements ag
  on ag.id = rp.agreement_id and ag.organization_id = rp.organization_id
left join gestor.business_assets a
  on a.id = coalesce(rp.asset_id, ag.asset_id) and a.organization_id = rp.organization_id
left join gestor.receivable_operations op
  on op.id = i.operation_id and op.organization_id = i.organization_id
left join gestor.vehicle_rental_charges vrc
  on vrc.installment_id = i.id and vrc.organization_id = i.organization_id
left join gestor.vehicles veh
  on rp.schedule_type in ('VEHICLE_SALE', 'VEHICLE_RENT')
  and ag.agreement_type in ('VEHICLE_SALE', 'VEHICLE_RENTAL')
  and veh.asset_id = coalesce(vrc.asset_id, ag.asset_id)
  and veh.organization_id = i.organization_id
left join lateral gestor_private.calculate_receivable_amount(i.id, current_date) calc on true
where i.status in ('OPEN', 'PARTIALLY_PAID', 'OVERDUE')
  and rp.status = 'ACTIVE'
  and (
    (rp.schedule_type = 'STANDALONE_CHARGE'
      and (rp.agreement_id is null or ag.id is not null))
    or (rp.schedule_type <> 'STANDALONE_CHARGE'
      and ag.status in ('ACTIVE', 'OVERDUE')
      and a.id is not null)
  );

-- Mesma definição de 202609200039, com as três colunas novas no fim. Lado
-- universal: veículo quando o contrato de cobrança aponta para venda ou
-- locação de veículo; sem total de parcelas.
create or replace view gestor.app_public_payment_directory_v2
with (security_invoker = true)
as
with universal as (
  select
    'UNIVERSAL'::text as receivable_source,
    ro.id as receivable_id,
    null::uuid as legacy_installment_id,
    ro.id as receivable_obligation_id,
    ro.organization_id,
    ba.customer_account_id,
    ba.counterparty_id,
    ba.number as agreement_number,
    ba.agreement_kind as agreement_type,
    coalesce(a.name, p.name, pv.name, ba.terms_snapshot->>'displayName', 'Contrato') as asset_name,
    ro.sequence,
    ro.due_date,
    ro.original_amount_cents,
    ro.paid_amount_cents,
    ro.status,
    greatest(current_date - ro.due_date, 0) as days_late,
    greatest(ro.due_date - current_date, 0) as days_until_due,
    0::bigint as discount_cents,
    case
      when current_date > ro.due_date + ba.grace_days
      then round(greatest(ro.original_amount_cents - ro.paid_amount_cents, 0) * ba.late_fee_basis_points / 10000.0)::bigint
      else 0::bigint
    end as late_fee_cents,
    case
      when current_date > ro.due_date + ba.grace_days
      then round(greatest(ro.original_amount_cents - ro.paid_amount_cents, 0)
        * ba.daily_interest_basis_points
        * greatest(current_date - ro.due_date - ba.grace_days, 0) / 10000.0)::bigint
      else 0::bigint
    end as interest_cents,
    ro.correction_cents + coalesce(adj.adjustment_cents,0)::bigint as correction_cents,
    greatest(
      ro.original_amount_cents + ro.correction_cents + coalesce(adj.adjustment_cents,0)
      - ro.paid_amount_cents - ro.waived_amount_cents,
      0
    )::bigint
    + case when current_date > ro.due_date + ba.grace_days
      then round(greatest(ro.original_amount_cents - ro.paid_amount_cents,0) * ba.late_fee_basis_points / 10000.0)::bigint
      else 0::bigint end
    + case when current_date > ro.due_date + ba.grace_days
      then round(greatest(ro.original_amount_cents - ro.paid_amount_cents,0)
        * ba.daily_interest_basis_points
        * greatest(current_date - ro.due_date - ba.grace_days,0) / 10000.0)::bigint
      else 0::bigint end as updated_amount_cents,
    veh.asset_id as vehicle_asset_id,
    nullif(concat_ws(' ', nullif(btrim(veh.make), ''), nullif(btrim(veh.model), ''),
      nullif(btrim(veh."trim"), '')), '')::text as vehicle_model,
    null::integer as installment_count
  from gestor.receivable_obligations ro
  join gestor.billing_agreements ba on ba.id = ro.billing_agreement_id
  left join gestor.asset_agreements aa on aa.id = ba.asset_agreement_id
  left join gestor.business_assets a on a.id = aa.asset_id
  left join gestor.vehicles veh
    on aa.agreement_type in ('VEHICLE_SALE', 'VEHICLE_RENTAL')
    and veh.asset_id = aa.asset_id
    and veh.organization_id = aa.organization_id
  left join gestor.subscriptions s on s.id = ba.subscription_id
  left join gestor.products p on p.id = s.product_id
  left join gestor.product_versions pv on pv.id = s.product_version_id
  left join lateral (
    select sum(ra.amount_cents)::bigint as adjustment_cents
    from gestor.receivable_adjustments ra
    where ra.receivable_obligation_id = ro.id
  ) adj on true
  where ro.status in ('OPEN','PARTIALLY_PAID','OVERDUE')
    and ba.status in ('ACTIVE','SUSPENDED')
), legacy as (
  select
    'LEGACY_ASSET'::text as receivable_source,
    d.installment_id as receivable_id,
    d.installment_id as legacy_installment_id,
    null::uuid as receivable_obligation_id,
    d.organization_id,
    ca.id as customer_account_id,
    d.counterparty_id,
    d.agreement_number,
    d.agreement_type,
    d.asset_name,
    d.sequence,
    d.due_date,
    d.original_amount_cents,
    d.paid_amount_cents,
    d.status,
    d.days_late,
    d.days_until_due,
    d.discount_cents,
    d.late_fee_cents,
    d.interest_cents,
    d.correction_cents,
    d.updated_amount_cents,
    d.vehicle_asset_id,
    d.vehicle_model,
    d.installment_count
  from gestor.app_public_receivable_directory d
  join gestor.customer_accounts ca
    on ca.organization_id = d.organization_id and ca.counterparty_id = d.counterparty_id
)
select * from universal
union all
select * from legacy;

-- ---------------------------------------------------------------------------
-- 2. Reservas de estoque vencidas no job agendado
-- ---------------------------------------------------------------------------

-- Novo tipo de job, preservando os tipos que outras migrations adicionaram
-- (mesmo procedimento da 0014).
do $$
declare
  v_definition text;
  v_values text[];
begin
  select pg_get_constraintdef(c.oid)
    into v_definition
  from pg_constraint c
  where c.conrelid = 'gestor.scheduled_jobs'::regclass
    and c.conname = 'scheduled_jobs_job_type_check';

  if v_definition is null then
    raise exception 'scheduled_jobs_job_type_check not found';
  end if;
  if position('''EXPIRE_VEHICLE_RESERVATIONS''' in v_definition) > 0 then
    return;
  end if;

  -- Dois formatos possíveis: lista "job_type in ('A', 'B')" (0020) ou, depois
  -- da 0014, literal de array "job_type = any ('{A,B}'::text[])".
  if v_definition ~ '''\{[^}]*\}''' then
    select array_agg(distinct btrim(s.value, ' "') order by btrim(s.value, ' "'))
      into v_values
    from unnest(string_to_array(substring(v_definition from '''\{([^}]*)\}'''), ',')) as s(value)
    where btrim(s.value, ' "') <> '';
  else
    select array_agg(distinct s.value order by s.value)
      into v_values
    from (
      select (regexp_matches(v_definition, '''([A-Z0-9_]+)''', 'g'))[1] as value
    ) s;
  end if;

  if coalesce(array_length(v_values, 1), 0) < 2
     or not ('GENERATE_ASSET_RECEIVABLES' = any (v_values)) then
    raise exception 'could not read scheduled_jobs_job_type_check: %', v_definition;
  end if;

  v_values := v_values || array['EXPIRE_VEHICLE_RESERVATIONS'];

  alter table gestor.scheduled_jobs drop constraint scheduled_jobs_job_type_check;
  execute format(
    'alter table gestor.scheduled_jobs add constraint scheduled_jobs_job_type_check check (job_type = any (%L::text[]))',
    v_values
  );
end;
$$;

-- Mesma regra de 202610170012, restrita a uma organização e com o "hoje" no
-- fuso da organização.
create or replace function gestor_private.expire_vehicle_reservations_for_organization(
  target_organization_id uuid,
  as_of date default null
)
returns integer
language plpgsql
security definer
set search_path = pg_catalog, gestor, gestor_private, extensions
as $$
declare
  v_today date;
  v_count integer := 0;
  v_row record;
begin
  select coalesce(as_of, (timezone(coalesce(nullif(o.timezone, ''), 'America/Sao_Paulo'), now()))::date)
    into v_today
  from gestor.organizations o
  where o.id = target_organization_id;
  if v_today is null then
    return 0;
  end if;

  for v_row in
    select inv.asset_id, inv.organization_id, inv.reserved_counterparty_id, inv.reserved_until
    from gestor.vehicle_inventory inv
    join gestor.business_assets a on a.id = inv.asset_id
    where inv.organization_id = target_organization_id
      and inv.reserved_counterparty_id is not null
      and inv.reserved_until < v_today
      and a.status = 'RESERVED'
      and not exists (
        select 1 from gestor.asset_agreements ag
        where ag.asset_id = inv.asset_id
          and ag.status in ('DRAFT', 'AWAITING_SIGNATURE')
      )
    for update of inv, a
  loop
    update gestor.vehicle_inventory
    set reserved_counterparty_id = null,
        reserved_until = null,
        reserved_at = null,
        reserved_by = null,
        reservation_notes = null
    where asset_id = v_row.asset_id;

    update gestor.business_assets
    set status = 'AVAILABLE', updated_at = timezone('utc', now())
    where id = v_row.asset_id;

    insert into gestor.asset_events (
      organization_id, asset_id, event_type, occurred_at, description, metadata
    ) values (
      v_row.organization_id,
      v_row.asset_id,
      'OTHER',
      timezone('utc', now()),
      'Reserva vencida liberada automaticamente',
      jsonb_build_object(
        'kind', 'INVENTORY_RESERVATION_EXPIRED',
        'counterpartyId', v_row.reserved_counterparty_id,
        'reservedUntil', v_row.reserved_until
      )
    );
    v_count := v_count + 1;
  end loop;

  return v_count;
end;
$$;

-- Versão global da 0012 mantida (mesma assinatura), agora delegando.
create or replace function gestor_private.expire_vehicle_reservations(as_of date default null)
returns integer
language plpgsql
security definer
set search_path = pg_catalog, gestor, gestor_private, extensions
as $$
declare
  v_count integer := 0;
  v_org uuid;
begin
  for v_org in
    select distinct inv.organization_id
    from gestor.vehicle_inventory inv
    where inv.reserved_counterparty_id is not null
  loop
    v_count := v_count + gestor_private.expire_vehicle_reservations_for_organization(v_org, as_of);
  end loop;
  return v_count;
end;
$$;

-- Mesma definição de 202609200020, mais EXPIRE_VEHICLE_RESERVATIONS.
create or replace function gestor_private.run_safe_job_handler(
  target_job_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path = gestor, gestor_private, extensions
as $$
declare
  job_row gestor.scheduled_jobs%rowtype;
  result jsonb;
begin
  select * into job_row
  from gestor.scheduled_jobs
  where id = target_job_id;

  if job_row.id is null then
    raise exception 'Scheduled job not found: %', target_job_id;
  end if;

  result := case job_row.job_type
    when 'GENERATE_INVOICES' then gestor_private.generate_due_invoices(job_row.organization_id, current_date)
    when 'MARK_OVERDUE' then gestor_private.mark_overdue_invoices(job_row.organization_id, current_date)
    when 'EMIT_DELINQUENCY_EVENTS' then gestor_private.emit_delinquency_events(job_row.organization_id, current_date)
    when 'END_WAITING_PERIODS' then gestor_private.end_waiting_periods(job_row.organization_id, current_date)
    when 'MAKE_COMMISSIONS_ELIGIBLE' then gestor_private.make_commissions_eligible(job_row.organization_id, timezone('utc', now()))
    when 'GENERATE_ASSET_RECEIVABLES' then gestor_private.generate_due_asset_receivables(job_row.organization_id, current_date + 31)
    when 'MARK_ASSET_RECEIVABLES_OVERDUE' then gestor_private.mark_asset_receivables_overdue(job_row.organization_id, current_date)
    when 'EXPIRE_PUBLIC_PAYMENT_SESSIONS' then gestor_private.expire_public_payment_sessions(job_row.organization_id, timezone('utc', now()))
    when 'EXPIRE_VEHICLE_RESERVATIONS' then jsonb_build_object(
      'expired', gestor_private.expire_vehicle_reservations_for_organization(job_row.organization_id, null)
    )
    else jsonb_build_object(
      'status', 'DELEGATED',
      'jobType', job_row.job_type,
      'message', 'Requires provider-specific worker'
    )
  end;

  return result;
end;
$$;

-- Job de hora em hora para as organizações com recebíveis de ativos (as que
-- têm GENERATE_ASSET_RECEIVABLES), como a régua de cobrança da 0014.
create or replace function gestor_private.vehicle_reservations_seed_job()
returns trigger
language plpgsql
security definer
set search_path = gestor, gestor_private, extensions
as $$
begin
  insert into gestor.scheduled_jobs (
    organization_id, job_type, schedule_expression, timezone, enabled, configuration, next_run_at
  ) values (
    new.organization_id, 'EXPIRE_VEHICLE_RESERVATIONS', '0 * * * *', 'America/Sao_Paulo',
    true, '{"source":"vehicle_inventory"}'::jsonb, timezone('utc', now())
  )
  on conflict (organization_id, job_type) do nothing;
  return new;
end;
$$;

drop trigger if exists scheduled_jobs_vehicle_reservations_seed on gestor.scheduled_jobs;
create trigger scheduled_jobs_vehicle_reservations_seed
after insert on gestor.scheduled_jobs
for each row
when (new.job_type = 'GENERATE_ASSET_RECEIVABLES')
execute function gestor_private.vehicle_reservations_seed_job();

insert into gestor.scheduled_jobs (
  organization_id, job_type, schedule_expression, timezone, enabled, configuration, next_run_at
)
select distinct
  j.organization_id, 'EXPIRE_VEHICLE_RESERVATIONS', '0 * * * *', 'America/Sao_Paulo',
  true, '{"source":"vehicle_inventory"}'::jsonb, timezone('utc', now())
from gestor.scheduled_jobs j
where j.job_type = 'GENERATE_ASSET_RECEIVABLES'
on conflict (organization_id, job_type) do nothing;

-- ---------------------------------------------------------------------------
-- 3. Caução cancelada: cancelamento da cobrança no gateway pelo outbox
-- ---------------------------------------------------------------------------

create or replace function gestor_private.enqueue_deposit_charge_cancellation()
returns trigger
language plpgsql
security definer
set search_path = gestor, gestor_private, extensions
as $$
declare
  v_charge record;
begin
  if new.invoice_id is null then
    return new;
  end if;
  if not exists (
    select 1 from gestor.vehicle_rental_charges c
    where c.installment_id = new.id
      and c.charge_kind = 'SECURITY_DEPOSIT'
  ) then
    return new;
  end if;

  for v_charge in
    select ch.id
    from gestor.charges ch
    where ch.organization_id = new.organization_id
      and ch.invoice_id = new.invoice_id
      and ch.status in ('CREATED', 'REGISTERED', 'PENDING', 'EXPIRED')
      and (ch.external_id is null or ch.provider = 'ASAAS')
    order by ch.created_at, ch.id
  loop
    if exists (
      select 1 from gestor.integration_outbox o
      where o.destination = 'ASAAS'
        and o.event_type = 'CHARGE_CANCELLATION_REQUESTED'
        and o.aggregate_id = v_charge.id
        and o.status in ('PENDING', 'PROCESSING', 'RETRY')
    ) then
      continue;
    end if;
    insert into gestor.integration_outbox (
      organization_id, destination, event_type, aggregate_type, aggregate_id,
      correlation_id, payload
    ) values (
      new.organization_id, 'ASAAS', 'CHARGE_CANCELLATION_REQUESTED', 'charge', v_charge.id,
      new.id,
      jsonb_build_object(
        'chargeId', v_charge.id,
        'installmentId', new.id,
        'invoiceId', new.invoice_id,
        'reason', 'RENTAL_SECURITY_DEPOSIT_CANCELLED'
      )
    );
  end loop;
  return new;
end;
$$;

drop trigger if exists receivable_installments_deposit_gateway_cancel on gestor.receivable_installments;
create trigger receivable_installments_deposit_gateway_cancel
after update of status on gestor.receivable_installments
for each row
when (new.status = 'CANCELLED' and old.status is distinct from 'CANCELLED')
execute function gestor_private.enqueue_deposit_charge_cancellation();

-- ---------------------------------------------------------------------------
-- 4. Plano da locação quando o contrato tem mais de um plano
-- ---------------------------------------------------------------------------

-- Com a 0011 um contrato pode ter vários planos (cobrança avulsa ligada ao
-- contrato, plano renegociado). gestor_private.vehicle_rental_ensure_operations (0018)
-- lia "o" plano com select ... where agreement_id = ..., que pegava uma linha
-- qualquer: com uma avulsa ligada antes, a operação semanal não nascia (ou
-- apontava para o plano da avulsa). Agora usa o plano da locação
-- (schedule_type VEHICLE_RENT, fora o renegociado), preferindo o vigente
-- (mesmo critério de receivable_plans_current_agreement_unique) e, para
-- contrato já encerrado, o mais recente. Resto idêntico à 0018.
-- Demais leituras de plano por contrato nas migrations 0012 a 0021 já filtram
-- o plano (0011 resolve_receivable_plan_id) ou leem por id
-- (vehicle_rental_operations.receivable_plan_id, receivable_installments).
create or replace function gestor_private.vehicle_rental_ensure_operations(target_agreement_id uuid)
returns gestor.vehicle_rental_operations
language plpgsql
security definer
set search_path = gestor, gestor_private, extensions
as $$
#variable_conflict use_variable
declare
  v_ops gestor.vehicle_rental_operations%rowtype;
  v_ag gestor.asset_agreements%rowtype;
  v_vr gestor.vehicle_rentals%rowtype;
  v_plan gestor.receivable_plans%rowtype;
  v_settings gestor.vehicle_rental_settings%rowtype;
begin
  select * into v_ops
  from gestor.vehicle_rental_operations
  where agreement_id = target_agreement_id;
  if found then return v_ops; end if;

  select * into v_ag
  from gestor.asset_agreements
  where id = target_agreement_id
    and agreement_type = 'VEHICLE_RENTAL';
  if not found then return null; end if;

  select * into v_vr from gestor.vehicle_rentals where agreement_id = v_ag.id;
  select * into v_plan
  from gestor.receivable_plans p
  where p.agreement_id = v_ag.id
    and p.organization_id = v_ag.organization_id
    and p.schedule_type = 'VEHICLE_RENT'
    and p.status <> 'RENEGOTIATED'
  order by (p.status in ('DRAFT', 'ACTIVE', 'SUSPENDED')) desc, p.created_at desc, p.id
  limit 1;
  if v_vr.agreement_id is null
     or v_plan.id is null
     or v_vr.rental_frequency <> 'WEEKLY'
     or v_plan.frequency <> 'WEEKLY' then
    return null;
  end if;

  select * into v_settings
  from gestor.vehicle_rental_settings
  where organization_id = v_ag.organization_id;

  insert into gestor.vehicle_rental_operations (
    agreement_id, organization_id, receivable_plan_id, initial_asset_id,
    weekly_amount_cents, weeks_ahead, block_after_days_late,
    excess_mileage_mode, fuel_charge_per_eighth_cents, operational_status, closed_at
  ) values (
    v_ag.id,
    v_ag.organization_id,
    v_plan.id,
    v_ag.asset_id,
    v_vr.rental_amount_cents,
    coalesce(v_settings.weeks_ahead, 4),
    coalesce(v_settings.block_after_days_late, 3),
    coalesce(v_settings.excess_mileage_mode, 'ON_RETURN'),
    coalesce(v_settings.fuel_charge_per_eighth_cents, 0),
    case
      when v_ag.status in ('COMPLETED', 'TERMINATED', 'CANCELLED') then 'CLOSED'
      else 'AWAITING_DELIVERY'
    end,
    case
      when v_ag.status in ('COMPLETED', 'TERMINATED', 'CANCELLED')
        then coalesce(v_ag.terminated_at, timezone('utc', now()))
      else null
    end
  )
  on conflict (agreement_id) do nothing;

  insert into gestor.vehicle_rental_deposits (agreement_id, organization_id, amount_cents, status)
  values (
    v_ag.id,
    v_ag.organization_id,
    v_vr.security_deposit_cents,
    case when v_vr.security_deposit_cents > 0 then 'NOT_CHARGED' else 'NONE' end
  )
  on conflict (agreement_id) do nothing;

  select * into v_ops
  from gestor.vehicle_rental_operations
  where agreement_id = target_agreement_id;
  return v_ops;
end;
$$;

-- Locações semanais que ficaram sem operação por causa da leitura ambígua
-- (contrato com avulsa ligada antes do plano semanal) ganham a operação agora.
-- Idempotente: a função não faz nada quando a operação já existe.
select gestor_private.vehicle_rental_ensure_operations(ag.id)
from gestor.asset_agreements ag
join gestor.vehicle_rentals vr on vr.agreement_id = ag.id
where ag.agreement_type = 'VEHICLE_RENTAL'
  and vr.rental_frequency = 'WEEKLY'
  and not exists (
    select 1 from gestor.vehicle_rental_operations o where o.agreement_id = ag.id
  );

-- ---------------------------------------------------------------------------
-- 5. Permissões
-- ---------------------------------------------------------------------------

revoke all on function gestor_private.expire_vehicle_reservations_for_organization(uuid, date)
  from public, anon, authenticated;
revoke all on function gestor_private.expire_vehicle_reservations(date) from public, anon, authenticated;
revoke all on function gestor_private.vehicle_reservations_seed_job() from public, anon, authenticated;
revoke all on function gestor_private.enqueue_deposit_charge_cancellation() from public, anon, authenticated;
revoke all on function gestor_private.run_safe_job_handler(uuid) from public, anon, authenticated;

grant execute on function gestor_private.expire_vehicle_reservations_for_organization(uuid, date) to service_role;
grant execute on function gestor_private.expire_vehicle_reservations(date) to service_role;
grant execute on function gestor_private.run_safe_job_handler(uuid) to service_role;

commit;

reset search_path;
