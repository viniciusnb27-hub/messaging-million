-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/migrations/202610200120_telemedicine_eva.sql
-- Portabilidade: docs/eva-unification/gestorflow-portabilidade.md
set search_path = gestor, gestor_private, extensions;

begin;

-- Frente G26 / L26 (Cruzeiro do Sul): vidas da telemedicina pela EVA.
--
-- A EVA ativa e inativa as vidas na LSX e fatura a Luto como empresa pós-paga
-- (contrato em C:/Users/user/ec/tools/super-gestor-eva-bridge.md, seção 4).
-- O super-gestor só avisa a EVA. Quem chama a EVA é o integration-worker
-- (parte de telemedicina, integration-worker/telemedicine-eva.ts); esta
-- migration guarda a fila e o lado do banco:
--
--   * gestor.telemedicine_life_jobs: fila "conferir as vidas desta assinatura".
--     Uma linha aberta (PENDING ou RETRY) por assinatura; avisos repetidos se
--     juntam nela. O worker confere o estado atual no banco (não confia no
--     corpo do evento), então repetir não muda nada.
--   * Gatilho em integration_outbox: os eventos da cobrança (frente G15) que
--     mudam a telemedicina abrem uma conferência:
--       telemedicine.subscription.provisioning.v1 (pagamento confirmado),
--       telemedicine.subscription.suspended.v1 (suspensão por atraso),
--       telemedicine.subscription.reactivated.v1 (pagou o atraso),
--       subscription.cancelled.v1 (cancelamento por atraso),
--     e os nomes que ainda não existem, mas que esperamos de quem cancelar ou
--     tirar um dependente pela tela: telemedicine.subscription.activated.v1,
--     telemedicine.subscription.cancelled.v1 e telemedicine.member.removed.v1.
--   * Gatilho em subscription_members: mudou a situação de um beneficiário
--     (um dependente saiu, entrou ou foi suspenso) também abre a conferência,
--     mesmo sem evento.
--   * gestor.claim_telemedicine_life_jobs: o worker pega a fila.
--   * gestor.telemedicine_life_snapshot: a assinatura e os beneficiários, só
--     da empresa do pedido.
--   * gestor.record_telemedicine_life_results: grava o resultado em
--     telemedicine_enrollments (status que a tela da L7 entende: PENDING,
--     PROVISIONING, ACTIVE, SUSPENDED, CANCELLED, ERROR) e o histórico em
--     telemedicine_provisioning_events. Nunca grava CPF.
--
-- Amarração da empresa: a fila só aceita assinatura de TELEMEDICINE da mesma
-- empresa do evento, e só de empresa com o módulo telemedicine. Todas as
-- leituras e escritas filtram pela empresa do pedido. Empresa de veículos
-- (Celomar) não tem esses eventos nem o módulo: nada muda para ela.
--
-- Tudo é só do servidor (service_role). anon e authenticated não leem a fila.

-- ---------------------------------------------------------------------------
-- 1. Fila
-- ---------------------------------------------------------------------------
create table if not exists gestor.telemedicine_life_jobs (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  subscription_id uuid not null references gestor.subscriptions(id),
  trigger_source text not null check (trigger_source in ('OUTBOX', 'MEMBER', 'MANUAL')),
  trigger_event_type text not null,
  trigger_ref text,
  status text not null default 'PENDING'
    check (status in ('PENDING', 'PROCESSING', 'RETRY', 'DONE', 'FAILED')),
  attempts integer not null default 0,
  next_attempt_at timestamptz not null default timezone('utc', now()),
  locked_at timestamptz,
  locked_by text,
  last_error text,
  result jsonb,
  created_at timestamptz not null default timezone('utc', now()),
  updated_at timestamptz not null default timezone('utc', now())
);

create unique index if not exists telemedicine_life_jobs_open_uidx
  on gestor.telemedicine_life_jobs (subscription_id)
  where status in ('PENDING', 'RETRY');
create index if not exists telemedicine_life_jobs_claim_idx
  on gestor.telemedicine_life_jobs (status, next_attempt_at);
create index if not exists telemedicine_life_jobs_org_idx
  on gestor.telemedicine_life_jobs (organization_id, created_at desc);

alter table gestor.telemedicine_life_jobs enable row level security;
revoke all on table gestor.telemedicine_life_jobs from public, anon, authenticated;
grant select, insert, update on table gestor.telemedicine_life_jobs to service_role;

drop trigger if exists telemedicine_life_jobs_touch_updated_at on gestor.telemedicine_life_jobs;
create trigger telemedicine_life_jobs_touch_updated_at
before update on gestor.telemedicine_life_jobs
for each row execute function gestor_private.touch_updated_at();

-- Abre (ou junta na aberta) a conferência de uma assinatura. Devolve o id da
-- fila, ou null quando a assinatura não é de telemedicina desta empresa.
create or replace function gestor_private.enqueue_telemedicine_life_job(
  target_organization_id uuid,
  target_subscription_id uuid,
  source text,
  event_type text,
  ref text default null
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_job_id uuid;
begin
  if target_organization_id is null or target_subscription_id is null then
    return null;
  end if;

  if not exists (
    select 1 from gestor.subscriptions s
    where s.id = target_subscription_id
      and s.organization_id = target_organization_id
      and s.product_code = 'TELEMEDICINE'
  ) then
    return null;
  end if;

  if not gestor_private.tenant_has_module(target_organization_id, 'telemedicine') then
    return null;
  end if;

  insert into gestor.telemedicine_life_jobs (
    organization_id, subscription_id, trigger_source, trigger_event_type, trigger_ref
  ) values (
    target_organization_id, target_subscription_id, source, event_type, ref
  )
  on conflict (subscription_id) where status in ('PENDING', 'RETRY') do nothing
  returning id into v_job_id;

  if v_job_id is null then
    select j.id into v_job_id
    from gestor.telemedicine_life_jobs j
    where j.subscription_id = target_subscription_id
      and j.status in ('PENDING', 'RETRY');
  end if;

  return v_job_id;
end;
$$;

revoke all on function gestor_private.enqueue_telemedicine_life_job(uuid, uuid, text, text, text) from public, anon, authenticated;
grant execute on function gestor_private.enqueue_telemedicine_life_job(uuid, uuid, text, text, text) to service_role;

-- ---------------------------------------------------------------------------
-- 2. Gatilhos
-- ---------------------------------------------------------------------------
create or replace function gestor_private.telemedicine_outbox_life_job()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_raw text := new.payload->>'subscriptionId';
  v_subscription_id uuid;
begin
  if v_raw ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
    v_subscription_id := v_raw::uuid;
  elsif new.aggregate_type = 'subscription' then
    v_subscription_id := new.aggregate_id;
  end if;

  -- A empresa é sempre a do evento: assinatura de outra empresa é ignorada.
  perform gestor_private.enqueue_telemedicine_life_job(
    new.organization_id, v_subscription_id, 'OUTBOX', new.event_type, new.event_id::text
  );
  return null;
end;
$$;

revoke all on function gestor_private.telemedicine_outbox_life_job() from public, anon, authenticated;

drop trigger if exists integration_outbox_telemedicine_life_job on gestor.integration_outbox;
create trigger integration_outbox_telemedicine_life_job
after insert on gestor.integration_outbox
for each row
-- Eventos que mudam a telemedicina (lista inteira). A lista fica no próprio
-- gatilho: quem grava no outbox não precisa de permissão em outra função.
when (new.event_type in (
  'telemedicine.subscription.provisioning.v1',
  'telemedicine.subscription.activated.v1',
  'telemedicine.subscription.suspended.v1',
  'telemedicine.subscription.reactivated.v1',
  'telemedicine.subscription.cancelled.v1',
  'telemedicine.member.removed.v1',
  'subscription.cancelled.v1'
))
execute function gestor_private.telemedicine_outbox_life_job();

create or replace function gestor_private.telemedicine_member_life_job()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform gestor_private.enqueue_telemedicine_life_job(
    new.organization_id, new.subscription_id, 'MEMBER',
    'subscription_member.' || lower(new.status), new.id::text
  );
  return null;
end;
$$;

revoke all on function gestor_private.telemedicine_member_life_job() from public, anon, authenticated;

drop trigger if exists subscription_members_telemedicine_life_job on gestor.subscription_members;
create trigger subscription_members_telemedicine_life_job
after update of status on gestor.subscription_members
for each row
when (old.status is distinct from new.status)
execute function gestor_private.telemedicine_member_life_job();

-- Dependente que entra numa assinatura já em andamento.
drop trigger if exists subscription_members_telemedicine_life_job_insert on gestor.subscription_members;
create trigger subscription_members_telemedicine_life_job_insert
after insert on gestor.subscription_members
for each row
when (new.status in ('ACTIVE', 'WAITING_CARENCY'))
execute function gestor_private.telemedicine_member_life_job();

-- ---------------------------------------------------------------------------
-- 3. O worker pega a fila
-- ---------------------------------------------------------------------------
-- Pega até batch_size conferências vencidas. Uma conferência presa em
-- PROCESSING há mais de 10 minutos (worker caiu) volta a ser pega.
create or replace function gestor.claim_telemedicine_life_jobs(
  worker_name text,
  batch_size integer default 10
)
returns setof gestor.telemedicine_life_jobs
language plpgsql
security definer
set search_path = ''
as $$
begin
  return query
  update gestor.telemedicine_life_jobs j
  set status = 'PROCESSING',
      attempts = j.attempts + 1,
      locked_at = timezone('utc', now()),
      locked_by = worker_name,
      updated_at = timezone('utc', now())
  where j.id in (
    select c.id
    from gestor.telemedicine_life_jobs c
    where (c.status in ('PENDING', 'RETRY') and c.next_attempt_at <= timezone('utc', now()))
       or (c.status = 'PROCESSING' and c.locked_at < timezone('utc', now()) - interval '10 minutes')
    order by c.next_attempt_at, c.created_at
    limit least(greatest(coalesce(batch_size, 10), 1), 50)
    for update skip locked
  )
  returning j.*;
end;
$$;

revoke all on function gestor.claim_telemedicine_life_jobs(text, integer) from public, anon, authenticated;
grant execute on function gestor.claim_telemedicine_life_jobs(text, integer) to service_role;

-- ---------------------------------------------------------------------------
-- 4. Retrato da assinatura (só da empresa do pedido)
-- ---------------------------------------------------------------------------
-- externalLifeId: "sg-member:<subscription_member_id>". Estável, sem CPF nem
-- nome, e o mesmo id da linha de telemedicine_enrollments.
-- hasCpf: a pessoa tem CPF guardado (resumo e cópia cifrada da L17). O CPF
-- em si é lido depois pelo worker em reveal_person_cpf_ciphertext.
-- activeElsewhere: a mesma pessoa já tem vida ativa (ou em ativação) em outra
-- assinatura da empresa. O worker não ativa de novo.
create or replace function gestor.telemedicine_life_snapshot(
  target_organization_id uuid,
  target_subscription_id uuid
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_sub gestor.subscriptions%rowtype;
  v_slug text;
  v_members jsonb;
begin
  select * into v_sub
  from gestor.subscriptions s
  where s.id = target_subscription_id
    and s.organization_id = target_organization_id;

  if v_sub.id is null then
    return null;
  end if;

  select pt.slug::text into v_slug
  from gestor.platform_tenants pt
  where pt.organization_id = target_organization_id;

  select coalesce(jsonb_agg(jsonb_build_object(
           'subscriptionMemberId', sm.id,
           'personId', sm.person_id,
           'role', sm.role,
           'status', sm.status,
           'waitingPeriodEndsAt', sm.waiting_period_ends_at,
           'hasCpf', (p.cpf_hash is not null and p.encrypted_private_data is not null),
           'externalLifeId', 'sg-member:' || sm.id::text,
           'enrollment', case when te.id is null then null else jsonb_build_object(
             'id', te.id,
             'provider', te.provider,
             'externalId', te.external_id,
             'status', te.status,
             'hasCpf', case when te.provider_payload ? 'hasCpf'
               then (te.provider_payload->>'hasCpf')::boolean end
           ) end,
           'activeElsewhere', exists (
             select 1
             from gestor.telemedicine_enrollments other_te
             join gestor.subscription_members other_sm on other_sm.id = other_te.subscription_member_id
             where other_te.organization_id = target_organization_id
               and other_sm.organization_id = target_organization_id
               and other_sm.person_id = sm.person_id
               and other_sm.id <> sm.id
               and other_te.status in ('ACTIVE', 'PROVISIONING')
           )
         ) order by case when sm.role = 'PRIMARY_HOLDER' then 0 else 1 end, sm.created_at, sm.id), '[]'::jsonb)
  into v_members
  from gestor.subscription_members sm
  join gestor.people p on p.id = sm.person_id and p.organization_id = target_organization_id
  left join gestor.telemedicine_enrollments te
    on te.subscription_member_id = sm.id and te.organization_id = target_organization_id
  where sm.subscription_id = v_sub.id
    and sm.organization_id = target_organization_id;

  return jsonb_build_object(
    'organizationId', target_organization_id,
    'tenantSlug', v_slug,
    'telemedicineEnabled', gestor_private.tenant_has_module(target_organization_id, 'telemedicine'),
    'today', gestor_private.organization_today(target_organization_id),
    'subscription', jsonb_build_object(
      'id', v_sub.id,
      'status', v_sub.status,
      'productCode', v_sub.product_code,
      'householdId', v_sub.household_id
    ),
    'members', v_members
  );
end;
$$;

revoke all on function gestor.telemedicine_life_snapshot(uuid, uuid) from public, anon, authenticated;
grant execute on function gestor.telemedicine_life_snapshot(uuid, uuid) to service_role;

-- ---------------------------------------------------------------------------
-- 5. Resultado
-- ---------------------------------------------------------------------------
-- results: lista de
--   { subscriptionMemberId, externalLifeId, action (ACTIVATE | INACTIVATE | LOCAL),
--     status (PROVISIONING | ACTIVE | SUSPENDED | CANCELLED | ERROR),
--     hasCpf, role, holderExternalLifeId, evaResult, errorCode, errorMessage,
--     firstAccessUrlCiphertext, eventId, requestId }
-- Beneficiário de outra empresa ou de outra assinatura: erro, nada é gravado.
-- Quando a assinatura de telemedicina estava em PROVISIONING e todos os
-- beneficiários ativos ficaram com a vida ativa, ela passa a ACTIVE (e o
-- pedido, como no pagamento da G15).
create or replace function gestor.record_telemedicine_life_results(
  target_organization_id uuid,
  target_subscription_id uuid,
  results jsonb,
  request_id text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_sub gestor.subscriptions%rowtype;
  v_item jsonb;
  v_member gestor.subscription_members%rowtype;
  v_status text;
  v_enrollment_id uuid;
  v_external_id text;
  v_updated integer := 0;
  v_order_id uuid;
  v_activated boolean := false;
begin
  if results is null or jsonb_typeof(results) <> 'array' then
    raise exception using errcode = '22023', message = 'Resultado das vidas inválido.';
  end if;

  select * into v_sub
  from gestor.subscriptions s
  where s.id = target_subscription_id
    and s.organization_id = target_organization_id
  for update;

  if v_sub.id is null then
    raise exception using errcode = '42501', message = 'Assinatura não pertence a esta empresa.';
  end if;

  for v_item in select value from jsonb_array_elements(results)
  loop
    select * into v_member
    from gestor.subscription_members sm
    where sm.id = nullif(v_item->>'subscriptionMemberId', '')::uuid
      and sm.subscription_id = v_sub.id
      and sm.organization_id = target_organization_id;

    if v_member.id is null then
      raise exception using errcode = '42501', message = 'Beneficiário não pertence a esta assinatura.';
    end if;

    v_status := v_item->>'status';
    if v_status is null or v_status not in ('PENDING', 'PROVISIONING', 'ACTIVE', 'SUSPENDED', 'CANCELLED', 'ERROR') then
      raise exception using errcode = '22023', message = 'Situação da vida inválida.';
    end if;

    v_external_id := coalesce(nullif(v_item->>'externalLifeId', ''), 'sg-member:' || v_member.id::text);

    insert into gestor.telemedicine_enrollments (
      organization_id, subscription_member_id, provider, external_id, idempotency_key, status,
      first_access_url_ciphertext, provisioned_at, last_synced_at, error_code, error_message,
      provider_payload
    ) values (
      target_organization_id, v_member.id, 'EVA', v_external_id, 'eva-life:' || v_member.id::text,
      v_status,
      nullif(v_item->>'firstAccessUrlCiphertext', ''),
      case when v_status = 'ACTIVE' then timezone('utc', now()) end,
      timezone('utc', now()),
      case when v_status = 'ERROR' then nullif(v_item->>'errorCode', '') end,
      case when v_status = 'ERROR' then nullif(v_item->>'errorMessage', '') end,
      jsonb_strip_nulls(jsonb_build_object(
        'provider', 'EVA',
        'action', v_item->>'action',
        'evaResult', v_item->>'evaResult',
        'hasCpf', case when v_item ? 'hasCpf' then (v_item->>'hasCpf')::boolean end,
        'role', v_item->>'role',
        'holderExternalLifeId', v_item->>'holderExternalLifeId',
        'requestId', coalesce(v_item->>'requestId', request_id)
      ))
    )
    on conflict (subscription_member_id) do update
    set provider = 'EVA',
        external_id = excluded.external_id,
        status = excluded.status,
        first_access_url_ciphertext = case
          when excluded.status = 'ACTIVE'
            then coalesce(excluded.first_access_url_ciphertext, gestor.telemedicine_enrollments.first_access_url_ciphertext)
          else gestor.telemedicine_enrollments.first_access_url_ciphertext
        end,
        provisioned_at = case
          when excluded.status = 'ACTIVE'
            then coalesce(gestor.telemedicine_enrollments.provisioned_at, excluded.provisioned_at)
          else gestor.telemedicine_enrollments.provisioned_at
        end,
        last_synced_at = excluded.last_synced_at,
        error_code = excluded.error_code,
        error_message = excluded.error_message,
        provider_payload = gestor.telemedicine_enrollments.provider_payload || excluded.provider_payload,
        updated_at = timezone('utc', now())
    where gestor.telemedicine_enrollments.organization_id = target_organization_id
    returning id into v_enrollment_id;

    if v_enrollment_id is null then
      raise exception using errcode = '42501', message = 'Cadastro de telemedicina de outra empresa.';
    end if;

    if nullif(v_item->>'eventId', '') is not null then
      insert into gestor.telemedicine_provisioning_events (
        organization_id, enrollment_id, provider_event_id, event_type, status,
        request_payload, response_payload, error_message
      ) values (
        target_organization_id, v_enrollment_id, v_item->>'eventId',
        'EVA_LIFE_' || coalesce(nullif(v_item->>'action', ''), 'LOCAL'), v_status,
        jsonb_strip_nulls(jsonb_build_object(
          'externalLifeId', v_external_id,
          'action', v_item->>'action',
          'role', v_item->>'role',
          'hasCpf', case when v_item ? 'hasCpf' then (v_item->>'hasCpf')::boolean end,
          'requestId', coalesce(v_item->>'requestId', request_id)
        )),
        jsonb_strip_nulls(jsonb_build_object(
          'result', v_item->>'evaResult',
          'code', v_item->>'errorCode'
        )),
        case when v_status = 'ERROR' then nullif(v_item->>'errorMessage', '') end
      )
      on conflict (provider_event_id) do nothing;
    end if;

    v_updated := v_updated + 1;
  end loop;

  -- Assinatura de telemedicina em ativação: todos os beneficiários ativos
  -- com vida ativa na EVA, então ela fica ACTIVE.
  if v_sub.status = 'PROVISIONING' and v_sub.product_code = 'TELEMEDICINE'
     and exists (
       select 1 from gestor.subscription_members sm
       join gestor.telemedicine_enrollments te
         on te.subscription_member_id = sm.id and te.organization_id = target_organization_id
       where sm.subscription_id = v_sub.id and te.status = 'ACTIVE'
     )
     and not exists (
       select 1 from gestor.subscription_members sm
       left join gestor.telemedicine_enrollments te
         on te.subscription_member_id = sm.id and te.organization_id = target_organization_id
       where sm.subscription_id = v_sub.id
         and sm.status = 'ACTIVE'
         and coalesce(te.status, '') <> 'ACTIVE'
     ) then
    update gestor.subscriptions
    set status = 'ACTIVE',
        active_at = coalesce(active_at, timezone('utc', now())),
        updated_at = timezone('utc', now())
    where id = v_sub.id;
    v_activated := true;

    select oi.order_id into v_order_id
    from gestor.order_items oi where oi.id = v_sub.order_item_id;

    update gestor.orders o
    set status = case
          when exists (
            select 1 from gestor.subscriptions s
            join gestor.order_items oi on oi.id = s.order_item_id
            where oi.order_id = o.id
              and s.status in ('PROVISIONING', 'WAITING_CARENCY', 'PENDING_PAYMENT', 'PENDING_SIGNATURE')
          ) then 'PARTIALLY_ACTIVE'
          else 'ACTIVE'
        end,
        updated_at = timezone('utc', now())
    where o.id = v_order_id
      and o.organization_id = target_organization_id
      and o.status in ('CONFIRMED', 'PARTIALLY_ACTIVE');

    insert into gestor.audit_logs (
      organization_id, request_id, source, table_name, record_id, operation, old_data, new_data, metadata
    ) values (
      target_organization_id, request_id, 'TELEMEDICINE_EVA', 'subscriptions', v_sub.id::text,
      'STATE_TRANSITION',
      jsonb_build_object('status', v_sub.status),
      jsonb_build_object('status', 'ACTIVE'),
      jsonb_build_object('reason', 'EVA_LIVES_ACTIVE')
    );
  end if;

  return jsonb_build_object(
    'updated', v_updated,
    'subscriptionStatus', case when v_activated then 'ACTIVE' else v_sub.status end
  );
end;
$$;

revoke all on function gestor.record_telemedicine_life_results(uuid, uuid, jsonb, text) from public, anon, authenticated;
grant execute on function gestor.record_telemedicine_life_results(uuid, uuid, jsonb, text) to service_role;

commit;

reset search_path;
