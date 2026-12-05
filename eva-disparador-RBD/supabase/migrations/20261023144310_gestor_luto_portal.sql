-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/migrations/202610190060_luto_portal.sql
-- Portabilidade: docs/eva-unification/gestorflow-portabilidade.md
set search_path = gestor, gestor_private, extensions;

begin;

-- Frente L32 (Cruzeiro do Sul): portal do cliente real, o lado da família.
--
-- O titular entra pelo mesmo caminho da segunda via: CPF + código (OTP) na
-- Edge Function public-payment-portal, que cria uma sessão curta em
-- gestor.public_payment_sessions (tokenMinutes do tenant, 15 minutos na Luto).
-- O navegador só guarda o token; o banco guarda só o hash.
--
-- O que esta migration cria (tudo só para service_role, chamado pela Edge
-- Function depois de calcular o hash do token):
--   * gestor_private.family_portal_session(token_hash): confere a sessão (ativa, dentro do
--     prazo, conta de família ativa da mesma empresa) e a regra do dono;
--   * gestor.family_portal_overview(token_hash, ...): plano, situação, carência
--     de cada benefício, dependentes, mensalidades pagas e em aberto e acesso
--     à telemedicina da família da sessão;
--   * gestor.family_portal_contract_document(token_hash, contract_id, ...):
--     caminho do PDF do termo assinado, só de contrato da família da sessão
--     (a Edge Function gera o link assinado curto);
--   * gestor.family_portal_telemedicine_access(token_hash, member_id, ...):
--     link cifrado de primeiro acesso da telemedicina, só de beneficiário da
--     família da sessão e com cadastro ativo no parceiro.
--
-- Nenhuma tabela ganha política nova: anon e authenticated continuam sem
-- acesso direto. Tudo é filtrado pela empresa e pela família da sessão.
--
-- Regra do dono: o portal da família vale só para empresas com
-- funeral_assistance ou telemedicine (gestor_private.tenant_has_plan_contracts, L13).
-- Sessão de empresa de veículos (Celomar) é recusada aqui; a segunda via dela
-- segue igual.
--
-- Registro de acesso: public_payment_access_logs ganha três ações do portal.
-- A lista inteira de ações é repetida.

-- ---------------------------------------------------------------------------
-- Ações do registro de acesso (lista completa)
-- ---------------------------------------------------------------------------
alter table gestor.public_payment_access_logs
  drop constraint if exists public_payment_access_logs_action_check;
alter table gestor.public_payment_access_logs
  add constraint public_payment_access_logs_action_check check (action in (
    'LOOKUP_REQUESTED',
    'OTP_SENT',
    'OTP_VERIFIED',
    'OTP_FAILED',
    'RECEIVABLES_VIEWED',
    'SECOND_COPY_REQUESTED',
    'SECOND_COPY_ISSUED',
    'SESSION_REVOKED',
    'PORTAL_VIEWED',
    'PORTAL_DOCUMENT_OPENED',
    'PORTAL_TELEMEDICINE_OPENED'
  ));

-- ---------------------------------------------------------------------------
-- Sessão do portal da família
-- ---------------------------------------------------------------------------
create or replace function gestor_private.family_portal_session(p_token_hash text)
returns table (
  session_id uuid,
  organization_id uuid,
  customer_account_id uuid,
  household_id uuid,
  counterparty_id uuid,
  payment_portal_subject_id uuid,
  expires_at timestamptz
)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_session gestor.public_payment_sessions%rowtype;
  v_account gestor.customer_accounts%rowtype;
begin
  if p_token_hash is null or p_token_hash !~ '^[0-9a-f]{64}$' then
    raise exception using errcode = '28000', message = 'Sessão expirada ou inválida.';
  end if;

  select * into v_session
  from gestor.public_payment_sessions s
  where s.token_hash = p_token_hash;

  if v_session.id is null
     or v_session.status <> 'ACTIVE'
     or v_session.expires_at <= now()
     or v_session.customer_account_id is null then
    raise exception using errcode = '28000', message = 'Sessão expirada ou inválida.';
  end if;

  if not gestor_private.tenant_has_plan_contracts(v_session.organization_id)
     or not exists (
       select 1 from gestor.platform_tenants t
       where t.organization_id = v_session.organization_id
         and t.status = 'ACTIVE'
     ) then
    raise exception using errcode = '42501', message = 'Portal da família indisponível para esta empresa.';
  end if;

  select * into v_account
  from gestor.customer_accounts ca
  where ca.id = v_session.customer_account_id
    and ca.organization_id = v_session.organization_id;

  if v_account.id is null
     or v_account.status <> 'ACTIVE'
     or v_account.household_id is null
     or not exists (
       select 1 from gestor.households h
       where h.id = v_account.household_id
         and h.organization_id = v_session.organization_id
         and h.status = 'ACTIVE'
     ) then
    raise exception using errcode = '42501', message = 'Cadastro da família não encontrado.';
  end if;

  return query select
    v_session.id,
    v_session.organization_id,
    v_account.id,
    v_account.household_id,
    v_session.counterparty_id,
    v_session.payment_portal_subject_id,
    v_session.expires_at;
end;
$$;

revoke all on function gestor_private.family_portal_session(text) from public, anon, authenticated;
grant execute on function gestor_private.family_portal_session(text) to service_role;

-- ---------------------------------------------------------------------------
-- Visão geral da família
-- ---------------------------------------------------------------------------
create or replace function gestor.family_portal_overview(
  p_token_hash text,
  p_request_ip_hash text default null,
  p_user_agent_hash text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_session record;
  v_today date;
  v_household gestor.households%rowtype;
  v_holder_name text;
  v_plans jsonb;
  v_people jsonb;
  v_installments jsonb;
  v_telemedicine jsonb;
begin
  select * into v_session from gestor_private.family_portal_session(p_token_hash);

  select (timezone(coalesce(o.timezone, 'America/Sao_Paulo'), now()))::date
  into v_today
  from gestor.organizations o
  where o.id = v_session.organization_id;

  select * into v_household
  from gestor.households h
  where h.id = v_session.household_id
    and h.organization_id = v_session.organization_id;

  select p.full_name into v_holder_name
  from gestor.people p
  where p.id = v_household.primary_person_id
    and p.organization_id = v_session.organization_id;

  -- Planos da família: situação, contrato e carência de cada benefício.
  select coalesce(jsonb_agg(jsonb_build_object(
      'subscriptionId', s.id,
      'productCode', s.product_code,
      'productName', p.name,
      'versionName', pv.name,
      'status', s.status,
      'startsAt', s.starts_at,
      'waitingPeriodEndsAt', s.waiting_period_ends_at,
      'inWaitingPeriod', s.waiting_period_ends_at is not null and s.waiting_period_ends_at > v_today,
      'recurringAmountCents', s.recurring_amount_cents,
      'billingDay', s.billing_day,
      'contract', jsonb_build_object(
        'id', c.id,
        'number', c.number,
        'status', c.status,
        'signedAt', c.signed_at,
        'hasDocument', exists (
          select 1 from gestor.contract_signature_evidences e
          where e.contract_id = c.id
            and e.organization_id = v_session.organization_id
        )
      ),
      'benefits', (
        select coalesce(jsonb_agg(jsonb_build_object(
            'code', b.code::text,
            'name', b.name,
            'included', fc.included,
            'status', fc.status,
            'waitingPeriodEndsAt', fc.waiting_period_ends_at,
            'inWaitingPeriod', fc.waiting_period_ends_at is not null and fc.waiting_period_ends_at > v_today
          ) order by b.name), '[]'::jsonb)
        from gestor.funeral_coverages fc
        join gestor.benefits b
          on b.id = fc.benefit_id and b.organization_id = v_session.organization_id
        where fc.subscription_id = s.id
          and fc.organization_id = v_session.organization_id
      )
    ) order by s.created_at, s.id), '[]'::jsonb)
  into v_plans
  from gestor.subscriptions s
  join gestor.products p
    on p.id = s.product_id and p.organization_id = v_session.organization_id
  left join gestor.product_versions pv
    on pv.id = s.product_version_id and pv.organization_id = v_session.organization_id
  left join gestor.contracts c
    on c.id = s.contract_id and c.organization_id = v_session.organization_id
  where s.household_id = v_session.household_id
    and s.organization_id = v_session.organization_id;

  -- Pessoas cobertas (titular e dependentes). Só nome, parentesco e situação:
  -- CPF, nascimento e contatos não saem do banco.
  with family_people as (
    select hm.person_id, hm.relationship, hm.is_primary
    from gestor.household_members hm
    where hm.household_id = v_session.household_id
      and hm.left_at is null
    union all
    select sm.person_id, sm.relationship, false
    from gestor.subscription_members sm
    join gestor.subscriptions s
      on s.id = sm.subscription_id
      and s.household_id = v_session.household_id
      and s.organization_id = v_session.organization_id
    where sm.organization_id = v_session.organization_id
  ), unique_people as (
    select
      fp.person_id,
      (array_agg(fp.relationship order by fp.is_primary desc, fp.relationship nulls last))[1] as relationship,
      bool_or(fp.is_primary) as is_primary
    from family_people fp
    group by fp.person_id
  )
  select coalesce(jsonb_agg(jsonb_build_object(
      'personId', pe.id,
      'name', pe.full_name,
      'relationship', up.relationship,
      'isHolder', pe.id is not distinct from v_household.primary_person_id or up.is_primary,
      'coverages', (
        select coalesce(jsonb_agg(jsonb_build_object(
            'subscriptionId', sm.subscription_id,
            'productCode', s.product_code,
            'status', sm.status,
            'waitingPeriodEndsAt', sm.waiting_period_ends_at,
            'inWaitingPeriod', sm.waiting_period_ends_at is not null and sm.waiting_period_ends_at > v_today
          ) order by s.product_code, s.id), '[]'::jsonb)
        from gestor.subscription_members sm
        join gestor.subscriptions s
          on s.id = sm.subscription_id
          and s.household_id = v_session.household_id
          and s.organization_id = v_session.organization_id
        where sm.person_id = pe.id
          and sm.organization_id = v_session.organization_id
      )
    ) order by (pe.id is not distinct from v_household.primary_person_id or up.is_primary) desc,
      pe.full_name, pe.id), '[]'::jsonb)
  into v_people
  from unique_people up
  join gestor.people pe
    on pe.id = up.person_id and pe.organization_id = v_session.organization_id
  where pe.status <> 'MERGED';

  -- Mensalidades: faturas da família (venda do plano) e parcelas do núcleo
  -- financeiro (billing_agreements → receivable_obligations) da mesma conta.
  select coalesce(jsonb_agg(item order by item->>'dueDate' desc, item->>'id'), '[]'::jsonb)
  into v_installments
  from (
    select item
    from (
      select jsonb_build_object(
        'id', i.id,
        'source', 'INVOICE',
        'description', 'Fatura ' || i.number,
        'dueDate', i.due_date,
        'amountCents', i.total_cents,
        'paidCents', i.paid_cents,
        'balanceCents', i.balance_cents,
        'status', case
          when i.status in ('OPEN', 'PARTIALLY_PAID') and i.due_date < v_today then 'OVERDUE'
          else i.status
        end
      ) as item, i.due_date
      from gestor.invoices i
      where i.household_id = v_session.household_id
        and i.organization_id = v_session.organization_id
        and i.status <> 'DRAFT'
      union all
      select jsonb_build_object(
        'id', ro.id,
        'source', 'OBLIGATION',
        'description', ro.description,
        'dueDate', ro.due_date,
        'amountCents', ro.original_amount_cents + ro.correction_cents,
        'paidCents', ro.paid_amount_cents,
        'balanceCents', greatest(
          ro.original_amount_cents + ro.correction_cents - ro.paid_amount_cents - ro.waived_amount_cents, 0),
        'status', case
          when ro.status in ('OPEN', 'PARTIALLY_PAID') and ro.due_date < v_today then 'OVERDUE'
          else ro.status
        end
      ), ro.due_date
      from gestor.receivable_obligations ro
      join gestor.billing_agreements ba
        on ba.id = ro.billing_agreement_id
        and ba.organization_id = v_session.organization_id
      where ro.organization_id = v_session.organization_id
        and (ba.customer_account_id = v_session.customer_account_id
          or ba.household_id = v_session.household_id)
        and ro.status <> 'PLANNED'
        and ro.invoice_id is null
    ) all_items
    order by due_date desc
    limit 60
  ) limited;

  -- Telemedicina: situação por beneficiário. O link fica cifrado no banco e
  -- só sai por family_portal_telemedicine_access.
  select coalesce(jsonb_agg(jsonb_build_object(
      'memberId', sm.id,
      'personName', pe.full_name,
      'status', te.status,
      'accessAvailable', te.status = 'ACTIVE' and te.first_access_url_ciphertext is not null
    ) order by pe.full_name), '[]'::jsonb)
  into v_telemedicine
  from gestor.subscription_members sm
  join gestor.subscriptions s
    on s.id = sm.subscription_id
    and s.household_id = v_session.household_id
    and s.organization_id = v_session.organization_id
  join gestor.people pe
    on pe.id = sm.person_id and pe.organization_id = v_session.organization_id
  join gestor.telemedicine_enrollments te
    on te.subscription_member_id = sm.id and te.organization_id = v_session.organization_id
  where sm.organization_id = v_session.organization_id
    and gestor_private.tenant_has_module(v_session.organization_id, 'telemedicine');

  insert into gestor.public_payment_access_logs (
    organization_id, customer_account_id, counterparty_id, payment_portal_subject_id,
    session_id, action, success, request_ip_hash, user_agent_hash
  ) values (
    v_session.organization_id, v_session.customer_account_id, v_session.counterparty_id,
    v_session.payment_portal_subject_id, v_session.session_id, 'PORTAL_VIEWED', true,
    p_request_ip_hash, p_user_agent_hash
  );

  update gestor.public_payment_sessions
  set last_used_at = timezone('utc', now())
  where id = v_session.session_id;

  return jsonb_build_object(
    'family', jsonb_build_object(
      'name', v_household.display_name,
      'holderName', v_holder_name
    ),
    'plans', v_plans,
    'people', v_people,
    'installments', v_installments,
    'telemedicine', v_telemedicine,
    'today', v_today,
    'sessionExpiresAt', v_session.expires_at
  );
end;
$$;

revoke all on function gestor.family_portal_overview(text, text, text) from public, anon, authenticated;
grant execute on function gestor.family_portal_overview(text, text, text) to service_role;

-- ---------------------------------------------------------------------------
-- PDF do contrato (termo assinado)
-- ---------------------------------------------------------------------------
create or replace function gestor.family_portal_contract_document(
  p_token_hash text,
  p_contract_id uuid,
  p_request_ip_hash text default null,
  p_user_agent_hash text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_session record;
  v_evidence gestor.contract_signature_evidences%rowtype;
begin
  select * into v_session from gestor_private.family_portal_session(p_token_hash);

  select e.* into v_evidence
  from gestor.contract_signature_evidences e
  join gestor.contracts c
    on c.id = e.contract_id
    and c.organization_id = v_session.organization_id
    and c.household_id = v_session.household_id
  where e.contract_id = p_contract_id
    and e.organization_id = v_session.organization_id;

  if v_evidence.id is null then
    raise exception using errcode = 'P0002', message = 'Documento não encontrado.';
  end if;

  insert into gestor.public_payment_access_logs (
    organization_id, customer_account_id, counterparty_id, payment_portal_subject_id,
    session_id, action, success, request_ip_hash, user_agent_hash, metadata
  ) values (
    v_session.organization_id, v_session.customer_account_id, v_session.counterparty_id,
    v_session.payment_portal_subject_id, v_session.session_id, 'PORTAL_DOCUMENT_OPENED', true,
    p_request_ip_hash, p_user_agent_hash, jsonb_build_object('contractId', p_contract_id)
  );

  return jsonb_build_object(
    'bucket', v_evidence.bucket,
    'objectPath', v_evidence.object_path,
    'fileName', v_evidence.file_name
  );
end;
$$;

revoke all on function gestor.family_portal_contract_document(text, uuid, text, text) from public, anon, authenticated;
grant execute on function gestor.family_portal_contract_document(text, uuid, text, text) to service_role;

-- ---------------------------------------------------------------------------
-- Acesso à telemedicina
-- ---------------------------------------------------------------------------
create or replace function gestor.family_portal_telemedicine_access(
  p_token_hash text,
  p_member_id uuid,
  p_request_ip_hash text default null,
  p_user_agent_hash text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_session record;
  v_status text;
  v_ciphertext text;
begin
  select * into v_session from gestor_private.family_portal_session(p_token_hash);

  if not gestor_private.tenant_has_module(v_session.organization_id, 'telemedicine') then
    raise exception using errcode = '42501', message = 'Telemedicina indisponível para esta empresa.';
  end if;

  select te.status, te.first_access_url_ciphertext
  into v_status, v_ciphertext
  from gestor.telemedicine_enrollments te
  join gestor.subscription_members sm
    on sm.id = te.subscription_member_id
    and sm.organization_id = v_session.organization_id
  join gestor.subscriptions s
    on s.id = sm.subscription_id
    and s.household_id = v_session.household_id
    and s.organization_id = v_session.organization_id
  where te.subscription_member_id = p_member_id
    and te.organization_id = v_session.organization_id;

  if v_status is null then
    raise exception using errcode = 'P0002', message = 'Beneficiário não encontrado.';
  end if;
  if v_status <> 'ACTIVE' or v_ciphertext is null then
    raise exception using errcode = '22023', message = 'Acesso à telemedicina indisponível: cadastro ainda não liberado.';
  end if;

  insert into gestor.public_payment_access_logs (
    organization_id, customer_account_id, counterparty_id, payment_portal_subject_id,
    session_id, action, success, request_ip_hash, user_agent_hash, metadata
  ) values (
    v_session.organization_id, v_session.customer_account_id, v_session.counterparty_id,
    v_session.payment_portal_subject_id, v_session.session_id, 'PORTAL_TELEMEDICINE_OPENED', true,
    p_request_ip_hash, p_user_agent_hash, jsonb_build_object('memberId', p_member_id)
  );

  return jsonb_build_object('status', v_status, 'accessCiphertext', v_ciphertext);
end;
$$;

revoke all on function gestor.family_portal_telemedicine_access(text, uuid, text, text) from public, anon, authenticated;
grant execute on function gestor.family_portal_telemedicine_access(text, uuid, text, text) to service_role;

commit;

reset search_path;
