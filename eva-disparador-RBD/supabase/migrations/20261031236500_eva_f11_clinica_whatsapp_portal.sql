-- F11 (Trem 47): clínica pelo WhatsApp e histórico no portal. Tudo atrás de flag DESLIGADA.
--   * eva.whatsapp_dependente_chat: incluir dependente no plano pelo WhatsApp (vagas do plano pago).
--   * eva.portal_historico_consultas: histórico de consultas do paciente no portal.
--   * eva.clinic_retorno_lembrete: retorno agendado pela LSX vira evento + lembrete (motivo lembrete_consulta).
-- Nada aqui envia mensagem, cobra ou chama provedor. O envio do lembrete é da faixa transacional da F7.
-- dono: Ederson (Diretoria) liga cada flag por empresa depois de testar com a Juliana.
begin;

insert into private.eva_feature_flag_defaults(flag_key, enabled, config) values
  ('eva.whatsapp_dependente_chat', false, '{}'::jsonb),
  ('eva.portal_historico_consultas', false, '{}'::jsonb),
  ('eva.clinic_retorno_lembrete', false, '{"remind_hours_before":24}'::jsonb)
on conflict (flag_key) do nothing;

-- ── 1. Histórico de consultas no portal ──────────────────────────────────────────────────────
-- Núcleo (testável): itens do paciente e dos dependentes ATIVOS dele. Só o público por baixo entra aqui.
create function private.eva_patient_consultation_history_core(p_empresa uuid, p_product uuid, p_client uuid, p_limit integer)
returns jsonb language plpgsql stable security invoker set search_path = '' as $$
declare v_items jsonb;
begin
  select coalesce(jsonb_agg(row_to_json(t)::jsonb order by t."at" desc), '[]'::jsonb) into v_items from (
    select r.id as "requestId",
           case when r.beneficiary_client_id = p_client then 'self' else 'dependent' end as "who",
           case when r.beneficiary_client_id = p_client then null
                else nullif(split_part(btrim(coalesce(d.contact_name, '')), ' ', 1), '') end as "firstName",
           a.specialty_name as "specialty",
           coalesce(a.start_time,
             (r.requested_date + case when r.requested_time ~ '^([01][0-9]|2[0-3]):[0-5][0-9]' then left(r.requested_time, 5)::time else time '00:00' end)
               at time zone 'America/Sao_Paulo') as "at",
           case r.status when 'CONFIRMED' then 'CONFIRMED' when 'REJECTED' then 'REJECTED' else 'PENDING' end as "status"
      from public.eva_clinic_appointment_requests r
      left join public.appointments a on a.id = r.appointment_id
      left join public.crm_leads d on d.id = r.beneficiary_client_id and d.empresa_id = r.empresa_id
     where r.empresa_id = p_empresa and r.product_id = p_product
       and (r.beneficiary_client_id = p_client
            or exists (select 1 from public.eva_client_relationships rel
                        where rel.empresa_id = r.empresa_id and rel.product_id = r.product_id
                          and rel.responsible_client_id = p_client and rel.beneficiary_client_id = r.beneficiary_client_id
                          and rel.relationship_type = 'DEPENDENT' and rel.status = 'ACTIVE'
                          and (rel.valid_until is null or rel.valid_until > now())))
     order by 5 desc
     limit greatest(1, least(coalesce(p_limit, 50), 100))
  ) t;
  return v_items;
end $$;
revoke all on function private.eva_patient_consultation_history_core(uuid, uuid, uuid, integer) from public, anon, authenticated, service_role;

-- SECURITY DEFINER (justificativa): o paciente não lê as tabelas da clínica direto. O corpo exige a
-- sessão nativa do portal e devolve só o próprio paciente e os dependentes ATIVOS dele, sem CPF,
-- telefone, médico nem dado clínico (só especialidade, data e andamento).
create function public.eva_patient_consultation_history(p_limit integer default 50)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare uid uuid := auth.uid(); scope jsonb; v_empresa uuid; v_product uuid; v_client uuid; v_items jsonb; v_on boolean;
begin
  if not coalesce(private.eva_patient_auth_session_allowed(), false) then
    raise exception 'patient_history_access_denied' using errcode = '42501';
  end if;
  scope := private.eva_patient_plan_scope(uid, false);
  v_empresa := (scope->>'empresaId')::uuid; v_product := (scope->>'productId')::uuid; v_client := (scope->>'clientId')::uuid;
  v_on := v_client is not null and private.eva_patient_plan_flag(v_empresa, 'eva.portal_historico_consultas');
  if not v_on then
    return jsonb_build_object('enabled', false, 'items', '[]'::jsonb, 'externalEffects', false);
  end if;
  v_items := private.eva_patient_consultation_history_core(v_empresa, v_product, v_client, p_limit);
  return jsonb_build_object('enabled', true, 'items', v_items, 'externalEffects', false);
end $$;
revoke all on function public.eva_patient_consultation_history(integer) from public, anon;
grant execute on function public.eva_patient_consultation_history(integer) to authenticated;

-- ── 2. Dependente pós-compra pelo WhatsApp ───────────────────────────────────────────────────
-- Vagas do titular com plano PAGO ativo. Dependente não tem degustação: quem só tem degustação,
-- cortesia ou plano não pago recebe NO_PLAN. A gravação da vaga é a mesma RPC do portal
-- (eva_patient_plan_dependent_slot_assign), chamada com a sessão nativa do chat.
-- SECURITY DEFINER (justificativa): lê contrato e vagas em private; recusa tudo que não seja service_role.
create function public.eva_whatsapp_dependente_vagas(p_conversation_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_scope jsonb; v_empresa uuid; v_client uuid; c public.eva_finance_contracts; v_capacity integer; v_free integer[];
begin
  if auth.role() is distinct from 'service_role' then raise exception 'whatsapp_dependente_denied' using errcode = '42501'; end if;
  v_scope := public.eva_whatsapp_consulta_scope(p_conversation_id);
  if v_scope->>'outcome' is distinct from 'READY' then return jsonb_build_object('outcome', v_scope->>'outcome'); end if;
  v_empresa := (v_scope->>'empresaId')::uuid; v_client := (v_scope->>'clientId')::uuid;
  if not private.eva_patient_plan_flag(v_empresa, 'eva.whatsapp_dependente_chat') then
    return jsonb_build_object('outcome', 'DESLIGADO');
  end if;
  select * into c from public.eva_finance_contracts k
   where k.empresa_id = v_empresa and k.source_lead_id = v_client and k.commercial_snapshot ? 'patientPlan'
     and k.status = 'active' and k.cancelled_at is null and private.eva_patient_plan_contract_received(k.id)
   order by k.created_at desc limit 1;
  if c.id is null then return jsonb_build_object('outcome', 'NO_PLAN'); end if;
  v_capacity := coalesce((private.eva_patient_plan_effective(c.id)->>'totalLives')::integer, 1) - 1;
  select coalesce(array_agg(n order by n), '{}') into v_free
    from generate_series(1, greatest(v_capacity, 0)) n
   where not exists (select 1 from private.eva_patient_plan_slots s where s.contract_id = c.id and s.slot_no = n);
  if cardinality(v_free) = 0 then
    return jsonb_build_object('outcome', 'FULL', 'capacity', greatest(v_capacity, 0));
  end if;
  return jsonb_build_object('outcome', 'READY', 'contractId', c.id, 'slotNo', v_free[1],
    'freeSlots', cardinality(v_free), 'capacity', v_capacity);
end $$;
revoke all on function public.eva_whatsapp_dependente_vagas(uuid) from public, anon, authenticated;
grant execute on function public.eva_whatsapp_dependente_vagas(uuid) to service_role;

-- Evento do Flow/Supervisor, sem dado pessoal (nem CPF nem telefone).
-- SECURITY DEFINER (justificativa): grava no ledger a partir do chat; só service_role.
create function public.eva_whatsapp_dependente_event(p_conversation_id uuid, p_event text)
returns boolean language plpgsql security definer set search_path = '' as $$
declare v_empresa uuid; v_product uuid;
begin
  if auth.role() is distinct from 'service_role' then raise exception 'whatsapp_dependente_denied' using errcode = '42501'; end if;
  if p_event not in ('whatsapp.dependente.incluido', 'whatsapp.dependente.sem_vaga', 'whatsapp.dependente.sem_plano') then return false; end if;
  select c.empresa_id into v_empresa from public.conversations c where c.id = p_conversation_id;
  if v_empresa is null or not private.eva_patient_plan_flag(v_empresa, 'eva.whatsapp_dependente_chat') then return false; end if;
  select p.id into v_product from public.eva_products p where p.code = 'MOBIMEDICAL';
  insert into public.eva_event_ledger(empresa_id, product_id, aggregate_type, aggregate_id, event_type, reason_code, payload)
  values (v_empresa, v_product, 'conversation', p_conversation_id, p_event, 'CLINIC_OPERATION',
    jsonb_build_object('channel', 'whatsapp', 'externalEffects', false));
  return true;
end $$;
revoke all on function public.eva_whatsapp_dependente_event(uuid, text) from public, anon, authenticated;
grant execute on function public.eva_whatsapp_dependente_event(uuid, text) to service_role;

-- ── 3. Lembrete de retorno (a LSX agenda; a EVA só lembra) ───────────────────────────────────
create table private.eva_clinic_return_reminders (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  product_id uuid not null references public.eva_products(id) on delete restrict,
  client_id uuid not null,
  provider_reference text not null check (length(provider_reference) between 1 and 180),
  scheduled_at timestamptz not null,
  remind_at timestamptz not null,
  specialty_name text check (specialty_name is null or length(specialty_name) <= 160),
  handed_at timestamptz,
  created_at timestamptz not null default now(),
  unique (empresa_id, provider_reference)
);
create index eva_clinic_return_reminders_due on private.eva_clinic_return_reminders(remind_at) where handed_at is null;
alter table private.eva_clinic_return_reminders enable row level security;
create policy eva_clinic_return_reminders_no_direct_access on private.eva_clinic_return_reminders
  for all to public using (false) with check (false);
revoke all on private.eva_clinic_return_reminders from public, anon, authenticated, service_role;

-- Registra o retorno que a LSX agendou. Idempotente por referência da LSX; só registra futuro.
-- Grava o evento clinic.retorno.agendado com motivo lembrete_consulta no payload (motivo da faixa F7).
-- SECURITY DEFINER (justificativa): escreve em private; só service_role.
create function public.eva_clinic_return_reminder_register(
  p_empresa_id uuid, p_client_id uuid, p_provider_reference text, p_scheduled_at timestamptz, p_specialty_name text default null
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_product uuid; v_hours integer; v_id uuid; v_remind timestamptz;
begin
  if auth.role() is distinct from 'service_role' then raise exception 'clinic_return_denied' using errcode = '42501'; end if;
  if p_empresa_id is null or p_client_id is null or coalesce(btrim(p_provider_reference), '') = '' or p_scheduled_at is null then
    raise exception 'clinic_return_invalid' using errcode = '22023';
  end if;
  if not private.eva_patient_plan_flag(p_empresa_id, 'eva.clinic_retorno_lembrete') then
    return jsonb_build_object('registered', false, 'reason', 'DESLIGADO');
  end if;
  if not exists (select 1 from public.crm_leads l where l.id = p_client_id and l.empresa_id = p_empresa_id) then
    raise exception 'clinic_return_client_not_found' using errcode = '22023';
  end if;
  if p_scheduled_at <= now() then return jsonb_build_object('registered', false, 'reason', 'PASSADO'); end if;
  select p.id into v_product from public.eva_products p where p.code = 'MOBIMEDICAL';
  select coalesce((d.config->>'remind_hours_before')::integer, 24) into v_hours
    from private.eva_feature_flag_defaults d where d.flag_key = 'eva.clinic_retorno_lembrete';
  v_hours := greatest(1, least(coalesce(v_hours, 24), 168));
  v_remind := greatest(p_scheduled_at - make_interval(hours => v_hours), now());
  insert into private.eva_clinic_return_reminders(empresa_id, product_id, client_id, provider_reference, scheduled_at, remind_at, specialty_name)
  values (p_empresa_id, v_product, p_client_id, left(btrim(p_provider_reference), 180), p_scheduled_at, v_remind, left(p_specialty_name, 160))
  on conflict (empresa_id, provider_reference) do update
    set scheduled_at = excluded.scheduled_at, remind_at = excluded.remind_at,
        specialty_name = coalesce(excluded.specialty_name, private.eva_clinic_return_reminders.specialty_name),
        handed_at = case when excluded.scheduled_at is distinct from private.eva_clinic_return_reminders.scheduled_at then null
                         else private.eva_clinic_return_reminders.handed_at end
  returning id into v_id;
  insert into public.eva_event_ledger(empresa_id, product_id, aggregate_type, aggregate_id, event_type, reason_code, payload)
  values (p_empresa_id, v_product, 'client', p_client_id, 'clinic.retorno.agendado', 'CLINIC_OPERATION',
    jsonb_build_object('reminderId', v_id, 'motivo', 'lembrete_consulta', 'scheduledAt', p_scheduled_at,
      'remindAt', v_remind, 'scheduledBy', 'LSX', 'patientMessage', false, 'externalEffects', false));
  return jsonb_build_object('registered', true, 'reminderId', v_id, 'remindAt', v_remind);
end $$;
revoke all on function public.eva_clinic_return_reminder_register(uuid, uuid, text, timestamptz, text) from public, anon, authenticated;
grant execute on function public.eva_clinic_return_reminder_register(uuid, uuid, text, timestamptz, text) to service_role;

-- Entrega à faixa transacional (F7) os lembretes vencidos, uma vez cada. Só devolve; não envia nada.
-- SECURITY DEFINER (justificativa): lê e marca linhas em private; só service_role.
create function public.eva_clinic_return_reminder_claim_due(p_limit integer default 50)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_rows jsonb;
begin
  if auth.role() is distinct from 'service_role' then raise exception 'clinic_return_denied' using errcode = '42501'; end if;
  with due as (
    select r.id from private.eva_clinic_return_reminders r
     where r.handed_at is null and r.remind_at <= now() and r.scheduled_at > now()
       and private.eva_patient_plan_flag(r.empresa_id, 'eva.clinic_retorno_lembrete')
     order by r.remind_at limit greatest(1, least(coalesce(p_limit, 50), 200))
     for update skip locked
  ), upd as (
    update private.eva_clinic_return_reminders r set handed_at = clock_timestamp()
      from due where r.id = due.id
    returning r.id, r.empresa_id, r.client_id, r.scheduled_at, r.specialty_name
  )
  select coalesce(jsonb_agg(jsonb_build_object('reminderId', u.id, 'empresaId', u.empresa_id, 'clientId', u.client_id,
    'scheduledAt', u.scheduled_at, 'specialtyName', u.specialty_name, 'motivo', 'lembrete_consulta')), '[]'::jsonb)
    into v_rows from upd u;
  return v_rows;
end $$;
revoke all on function public.eva_clinic_return_reminder_claim_due(integer) from public, anon, authenticated;
grant execute on function public.eva_clinic_return_reminder_claim_due(integer) to service_role;

-- O chat só responde sobre retorno quando o lembrete está ligado na empresa da conversa.
-- SECURITY DEFINER (justificativa): lê flag em private; só service_role; devolve só um booleano.
create function public.eva_whatsapp_retorno_info(p_conversation_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_empresa uuid;
begin
  if auth.role() is distinct from 'service_role' then raise exception 'clinic_return_denied' using errcode = '42501'; end if;
  select c.empresa_id into v_empresa from public.conversations c where c.id = p_conversation_id;
  return jsonb_build_object('enabled', v_empresa is not null
    and private.eva_patient_plan_flag(v_empresa, 'eva.clinic_retorno_lembrete')
    and private.eva_patient_plan_flag(v_empresa, 'eva.whatsapp_cadastro_chat'));
end $$;
revoke all on function public.eva_whatsapp_retorno_info(uuid) from public, anon, authenticated;
grant execute on function public.eva_whatsapp_retorno_info(uuid) to service_role;

-- Devolve à fila o lembrete que a faixa transacional recusou (horário, limite, flag), com nova tentativa.
-- SECURITY DEFINER (justificativa): altera linha em private; só service_role; search_path vazio.
create function public.eva_clinic_return_reminder_release(p_reminder_id uuid, p_retry_minutes integer default 30)
returns boolean language plpgsql security definer set search_path = '' as $$
declare v_n integer;
begin
  if auth.role() is distinct from 'service_role' then raise exception 'clinic_return_denied' using errcode = '42501'; end if;
  update private.eva_clinic_return_reminders r
     set handed_at = null,
         remind_at = clock_timestamp() + make_interval(mins => greatest(1, least(coalesce(p_retry_minutes, 30), 1440)))
   where r.id = p_reminder_id and r.handed_at is not null and r.scheduled_at > clock_timestamp();
  get diagnostics v_n = row_count;
  return v_n > 0;
end $$;
revoke all on function public.eva_clinic_return_reminder_release(uuid, integer) from public, anon, authenticated;
grant execute on function public.eva_clinic_return_reminder_release(uuid, integer) to service_role;

commit;
