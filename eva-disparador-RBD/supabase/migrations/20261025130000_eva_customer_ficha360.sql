-- Ficha 360 do cliente (Frente 4): lead -> contrato/plano -> cobranças -> consultas
-- -> conversas de qualquer chip -> eventos, numa linha do tempo só.
--
-- Aditivo. Duas RPCs SECURITY INVOKER: quem chama só enxerga o que o RLS de cada
-- tabela já deixa (crm_leads, finance, clinic, conversations, ledger). Sem acesso ao
-- lead a resposta é 42501; sem acesso ao financeiro/clínica a seção vem vazia.
-- Não devolve texto de mensagem, token, CPF, telefone de chip, id de cobrança do
-- provedor nem payload: só estado, datas e valores que a tela já mostra.
-- Identidade: telefone/e-mail/documento de crm_lead_identities (e o contact_number
-- do lead) ligam o cliente às conversas, aos clientes financeiros e às consultas.
begin;

create index if not exists conversations_empresa_contact_idx
  on public.conversations (empresa_id, contact_number);
create index if not exists appointments_contact_start_idx
  on public.appointments (contact_number, start_time desc);
create index if not exists eva_event_ledger_empresa_aggregate_idx
  on public.eva_event_ledger (empresa_id, aggregate_id, occurred_at desc)
  where aggregate_id is not null;

create or replace function public.eva_customer_ficha360(
  p_empresa_id uuid,
  p_lead_id uuid,
  p_limit integer default 120
) returns jsonb
language plpgsql
stable
security invoker
set search_path = pg_catalog, public
as $$
declare
  v_limit integer := least(greatest(coalesce(p_limit, 120), 1), 300);
  v_lead record;
  v_phones text[];
  v_docs text[];
  v_identities jsonb;
  v_contract_ids uuid[];
  v_timeline jsonb;
  v_summary jsonb;
begin
  if auth.uid() is null and auth.role() is distinct from 'service_role' then
    raise exception 'Ficha 360 access denied' using errcode = '42501';
  end if;

  select lead.id, lead.contact_name, lead.contact_number, lead.primary_email,
         lead.lifecycle_status, lead.conversation_id, lead.created_at, lead.updated_at,
         lead.assigned_seller_id, lead.stage_id, lead.next_action_at
    into v_lead
  from public.crm_leads lead
  where lead.id = p_lead_id and lead.empresa_id = p_empresa_id;
  if not found then
    raise exception 'Ficha 360 access denied' using errcode = '42501';
  end if;

  select coalesce(array_agg(distinct d) filter (where d <> ''), '{}'::text[])
    into v_phones
  from (
    select regexp_replace(i.canonical_value, '\D', '', 'g') as d
    from public.crm_lead_identities i
    where i.empresa_id = p_empresa_id and i.lead_id = p_lead_id and i.kind = 'phone'
    union all
    select regexp_replace(coalesce(v_lead.contact_number, ''), '\D', '', 'g')
  ) x;

  select coalesce(array_agg(distinct d) filter (where d <> ''), '{}'::text[])
    into v_docs
  from (
    select regexp_replace(i.canonical_value, '\D', '', 'g') as d
    from public.crm_lead_identities i
    where i.empresa_id = p_empresa_id and i.lead_id = p_lead_id and i.kind in ('cnpj', 'external')
  ) x
  where length(d) in (11, 14);

  select coalesce(jsonb_agg(jsonb_build_object(
      'kind', i.kind,
      'value', coalesce(i.display_value, i.canonical_value),
      'verified', i.verified_at is not null,
      'lastSeenAt', i.last_seen_at
    ) order by i.kind, i.last_seen_at desc), '[]'::jsonb)
    into v_identities
  from public.crm_lead_identities i
  where i.empresa_id = p_empresa_id and i.lead_id = p_lead_id and i.kind in ('phone', 'email');

  select coalesce(array_agg(c.id), '{}'::uuid[])
    into v_contract_ids
  from public.eva_finance_contracts c
  where c.empresa_id = p_empresa_id
    and (
      c.source_lead_id = p_lead_id
      or c.customer_id in (
        select fc.id
        from public.eva_finance_customers fc
        where fc.empresa_id = p_empresa_id
          and (
            fc.source_lead_id = p_lead_id
            or (fc.document is not null and regexp_replace(fc.document, '\D', '', 'g') = any (v_docs))
          )
      )
    );

  with ev as (
    select v_lead.created_at as occ, 'lead'::text as kind, 'Lead criado'::text as title,
           v_lead.lifecycle_status as status, null::bigint as amount_cents,
           v_lead.id as ref_id, null::text as source
    union all
    select c.created_at, 'contract', coalesce(o.name, 'Contrato'), c.status, c.gross_amount_cents,
           c.id, null
    from public.eva_finance_contracts c
    left join public.eva_finance_offers o on o.id = c.offer_id
    where c.id = any (v_contract_ids)
    union all
    select (i.due_date::timestamp at time zone 'America/Sao_Paulo'), 'installment',
           'Parcela ' || i.installment_number || ' (vencimento)', i.status, i.amount_cents,
           i.id, case when i.external_charge_id is null then 'sem cobrança' else 'Asaas' end
    from public.eva_finance_installments i
    where i.contract_id = any (v_contract_ids)
    union all
    select p.paid_at, 'payment', 'Pagamento', p.status, p.amount_cents, p.id, p.provider
    from public.eva_finance_payments p
    join public.eva_finance_installments i on i.id = p.installment_id
    where i.contract_id = any (v_contract_ids) and p.paid_at is not null
    union all
    select e.valid_from, 'entitlement', 'Direito ' || e.entitlement_type, e.status, null, e.id, null
    from public.eva_clinic_entitlements e
    where e.empresa_id = p_empresa_id and e.client_id = p_lead_id
    union all
    select r.created_at, 'appointment_request',
           'Pedido de consulta ' || r.requested_specialty, r.status, null, r.id, null
    from public.eva_clinic_appointment_requests r
    where r.empresa_id = p_empresa_id and r.beneficiary_client_id = p_lead_id
    union all
    select a.start_time, 'appointment', coalesce('Consulta ' || a.specialty_name, 'Consulta'),
           a.status::text, null, a.id, null
    from public.appointments a
    where a.contact_number = any (v_phones)
    union all
    select coalesce(cv.last_message_at, cv.created_at), 'conversation',
           'Conversa' || coalesce(' pelo chip ' || dv.name, ''),
           cv.status::text, null, cv.id,
           (select count(*)::text || ' mensagens' from public.messages m where m.conversation_id = cv.id)
    from public.conversations cv
    left join public.devices dv on dv.id = cv.device_id
    where cv.empresa_id = p_empresa_id
      and (cv.id = v_lead.conversation_id or cv.contact_number = any (v_phones))
    union all
    select l.occurred_at, 'event', l.event_type, coalesce(l.reason_code, 'registrado'), null, l.id, null
    from public.eva_event_ledger l
    where l.empresa_id = p_empresa_id and l.aggregate_id = p_lead_id
  ), ranked as (
    select * from ev where occ is not null order by occ desc, ref_id desc limit v_limit
  )
  select coalesce(jsonb_agg(jsonb_build_object(
      'at', r.occ, 'kind', r.kind, 'title', r.title, 'status', r.status,
      'amountCents', r.amount_cents, 'refId', r.ref_id, 'detail', r.source
    ) order by r.occ desc, r.ref_id desc), '[]'::jsonb)
    into v_timeline
  from ranked r;

  select jsonb_build_object(
    'contracts', (select count(*) from public.eva_finance_contracts c where c.id = any (v_contract_ids)),
    'activeContracts', (select count(*) from public.eva_finance_contracts c
                         where c.id = any (v_contract_ids) and c.status = 'active'),
    'openInstallments', (select count(*) from public.eva_finance_installments i
                          where i.contract_id = any (v_contract_ids) and i.status in ('pending', 'overdue')),
    'overdueInstallments', (select count(*) from public.eva_finance_installments i
                             where i.contract_id = any (v_contract_ids)
                               and (i.status = 'overdue'
                                    or (i.status = 'pending' and i.due_date < (now() at time zone 'America/Sao_Paulo')::date))),
    'nextDueDate', (select min(i.due_date) from public.eva_finance_installments i
                     where i.contract_id = any (v_contract_ids) and i.status in ('pending', 'overdue')),
    'paidCents', (select coalesce(sum(p.amount_cents), 0) from public.eva_finance_payments p
                   join public.eva_finance_installments i on i.id = p.installment_id
                   where i.contract_id = any (v_contract_ids) and p.status = 'confirmed'),
    'lastPaymentAt', (select max(p.paid_at) from public.eva_finance_payments p
                       join public.eva_finance_installments i on i.id = p.installment_id
                       where i.contract_id = any (v_contract_ids) and p.status = 'confirmed'),
    'activeEntitlements', (select count(*) from public.eva_clinic_entitlements e
                            where e.empresa_id = p_empresa_id and e.client_id = p_lead_id
                              and e.status = 'ACTIVE' and (e.valid_until is null or e.valid_until > now())),
    'conversations', (select count(*) from public.conversations cv
                       where cv.empresa_id = p_empresa_id
                         and (cv.id = v_lead.conversation_id or cv.contact_number = any (v_phones))),
    'chips', (select count(distinct cv.device_id) from public.conversations cv
               where cv.empresa_id = p_empresa_id
                 and (cv.id = v_lead.conversation_id or cv.contact_number = any (v_phones))),
    'lastMessageAt', (select max(cv.last_message_at) from public.conversations cv
                       where cv.empresa_id = p_empresa_id
                         and (cv.id = v_lead.conversation_id or cv.contact_number = any (v_phones))),
    'lastAppointmentAt', (select max(a.start_time) from public.appointments a
                           where a.contact_number = any (v_phones) and a.start_time <= now())
  ) into v_summary;

  return jsonb_build_object(
    'customer', jsonb_build_object(
      'id', v_lead.id,
      'name', coalesce(v_lead.contact_name, 'Cliente'),
      'lifecycleStatus', v_lead.lifecycle_status,
      'sellerUserId', v_lead.assigned_seller_id,
      'nextActionAt', v_lead.next_action_at,
      'createdAt', v_lead.created_at,
      'updatedAt', v_lead.updated_at
    ),
    'identities', v_identities,
    'summary', v_summary,
    'timeline', v_timeline,
    'externalEffects', false
  );
end;
$$;

-- Versão curta para o prompt dos agentes: só campos úteis, sem lista de eventos
-- longa, sem valores além do necessário. Mesma regra de acesso (INVOKER).
create or replace function public.eva_customer_ficha360_compact(
  p_empresa_id uuid,
  p_lead_id uuid
) returns jsonb
language plpgsql
stable
security invoker
set search_path = pg_catalog, public
as $$
declare
  v_full jsonb := public.eva_customer_ficha360(p_empresa_id, p_lead_id, 8);
  v_s jsonb := v_full -> 'summary';
begin
  return jsonb_strip_nulls(jsonb_build_object(
    'nome', v_full #>> '{customer,name}',
    'etapa', v_full #>> '{customer,lifecycleStatus}',
    'cliente_desde', to_char((v_full #>> '{customer,createdAt}')::timestamptz at time zone 'America/Sao_Paulo', 'YYYY-MM-DD'),
    'contratos_ativos', (v_s ->> 'activeContracts')::int,
    'parcelas_em_aberto', (v_s ->> 'openInstallments')::int,
    'parcelas_atrasadas', (v_s ->> 'overdueInstallments')::int,
    'proximo_vencimento', v_s ->> 'nextDueDate',
    'ultimo_pagamento', to_char((v_s ->> 'lastPaymentAt')::timestamptz at time zone 'America/Sao_Paulo', 'YYYY-MM-DD'),
    'direitos_ativos', (v_s ->> 'activeEntitlements')::int,
    'ultima_consulta', to_char((v_s ->> 'lastAppointmentAt')::timestamptz at time zone 'America/Sao_Paulo', 'YYYY-MM-DD'),
    'conversas', (v_s ->> 'conversations')::int,
    'chips_usados', (v_s ->> 'chips')::int,
    'ultima_mensagem', to_char((v_s ->> 'lastMessageAt')::timestamptz at time zone 'America/Sao_Paulo', 'YYYY-MM-DD"T"HH24:MI'),
    'ultimos_fatos', (
      select coalesce(jsonb_agg(
        to_char((t ->> 'at')::timestamptz at time zone 'America/Sao_Paulo', 'YYYY-MM-DD') || ' ' ||
        (t ->> 'title') || ' [' || coalesce(t ->> 'status', '-') || ']'), '[]'::jsonb)
      from jsonb_array_elements(v_full -> 'timeline') t
      where t ->> 'kind' <> 'lead'
    )
  ));
end;
$$;

revoke all on function public.eva_customer_ficha360(uuid, uuid, integer) from public, anon;
revoke all on function public.eva_customer_ficha360_compact(uuid, uuid) from public, anon;
grant execute on function public.eva_customer_ficha360(uuid, uuid, integer) to authenticated, service_role;
grant execute on function public.eva_customer_ficha360_compact(uuid, uuid) to authenticated, service_role;

commit;
