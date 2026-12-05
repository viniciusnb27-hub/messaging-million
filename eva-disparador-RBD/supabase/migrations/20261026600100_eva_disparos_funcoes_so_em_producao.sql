-- Disparos: objetos que existiam só em produção passam para o repositório.
--
-- Achado da frente banco (produção cuzhggjtfamlhdvbzafj, 25/10): nenhuma migration do
-- repositório cria estes objetos do domínio de disparos, embora produção dependa deles.
-- Refazer o banco a partir do repositório (homologação nova, recuperação de desastre, Eva v2
-- na AWS) perderia a montagem da fila de campanha e os painéis operacionais em silêncio.
--
-- Definições copiadas de produção com pg_get_functiondef / pg_get_viewdef em 25/10/2026,
-- com os mesmos grants (proacl / relacl). create or replace: idempotente e sem efeito em
-- produção, onde o corpo já é este.
--
--   1. private.materialize_blast_campaign_queue(uuid, jsonb, jsonb): monta a fila de contatos
--      de uma campanha a partir do cofre (nono dígito, supressão por hash/CNPJ, quem já recebeu
--      na empresa, snapshot imutável). Só service_role.
--   2. public.materialize_blast_campaign_queue_from_cofre(uuid, jsonb, jsonb): wrapper
--      exposto ao PostgREST, só service_role.
--   3. public.campaign_operational_metrics e public.campaign_operational_alerts: visões de
--      acompanhamento da campanha (fila, enviados, falhas, sem confirmação, consultas, vendas da
--      IA) e alerta derivado.
--
-- Fora deste arquivo (só listados no relatório da frente, são de outros domínios ou têm corpo
-- divergente de propósito): private.inherit_crm_lead_campaign_source (crm),
-- private.track_campaign_ai_outcome (atendimento-ia), public.crm_my_companies (crm),
-- public.eva_resolve_cpf_auth_link / eva_upsert_cpf_auth_link (portal) e
-- public.record_cofre_campaign_state (repositório exige dono autenticado; produção só
-- service_role; decidir com crm/segurança).
--
-- SECURITY DEFINER (justificativa): as duas funções leem e gravam tabelas privadas de snapshot
-- e supressão; revogadas de public, anon e authenticated, concedidas só a service_role (igual a
-- produção).
-- padrao-eva: nome-livre os nomes são os de produção (materialize_blast_campaign_queue e
-- materialize_blast_campaign_queue_from_cofre); renomear quebraria quem já chama em produção.

begin;

CREATE OR REPLACE FUNCTION private.materialize_blast_campaign_queue(p_campaign_id uuid, p_contacts jsonb, p_source_snapshot jsonb DEFAULT '{}'::jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'public', 'private', 'extensions'
AS $function$
declare
  v_campaign public.blast_campaigns%rowtype;
  v_snapshot_id uuid;
  v_inserted integer := 0;
  v_contact jsonb;
  v_phone text;
  v_name text;
  v_cnpj text;
  v_source_id bigint;
  v_hash text;
begin
  if current_user not in ('service_role', 'postgres') then
    raise exception 'Queue materialization is service-only' using errcode = '42501';
  end if;
  if jsonb_typeof(p_contacts) <> 'array' or jsonb_array_length(p_contacts) > 5000 then
    raise exception 'Contacts must be an array up to 5000 records' using errcode = '22023';
  end if;

  perform pg_advisory_xact_lock(hashtextextended(p_campaign_id::text, 0));

  select * into v_campaign from public.blast_campaigns where id = p_campaign_id for update;
  if v_campaign.id is null then raise exception 'Campaign not found' using errcode = 'P0002'; end if;
  if v_campaign.approval_status <> 'approved' then
    raise exception 'Campaign approval is required before queue materialization' using errcode = '42501';
  end if;
  if exists (select 1 from public.blast_contacts where campaign_id = p_campaign_id) then
    return jsonb_build_object('campaign_id', p_campaign_id, 'inserted', 0, 'status', 'already_materialized');
  end if;

  insert into public.crm_campaign_snapshots (
    empresa_id, segment_id, campaign_kind, campaign_id, captured_by, filters, product_key, finalized_at
  ) values (
    v_campaign.empresa_id, v_campaign.segment_id, 'whatsapp', v_campaign.id, v_campaign.user_id,
    v_campaign.source_query || jsonb_build_object('materialized_from', 'cofre_server'),
    v_campaign.product_key, now()
  ) returning id into v_snapshot_id;

  for v_contact in select value from jsonb_array_elements(p_contacts)
  loop
    v_phone := regexp_replace(coalesce(v_contact ->> 'phone', ''), '\D', '', 'g');
    v_name := nullif(left(btrim(coalesce(v_contact ->> 'name', '')), 240), '');
    v_cnpj := nullif(regexp_replace(coalesce(v_contact ->> 'cnpj', ''), '\D', '', 'g'), '');
    v_source_id := case
      when coalesce(v_contact ->> 'source_lead_id', '') ~ '^[0-9]+$'
        then (v_contact ->> 'source_lead_id')::bigint
      else null
    end;
    if length(v_phone) = 12 and left(v_phone, 2) = '55' then
      v_phone := private.eva_br_mobile_ninth_digit(v_phone);
    end if;
    if length(v_phone) <> 13 or left(v_phone, 2) <> '55' then continue; end if;
    v_hash := encode(extensions.digest(v_phone, 'sha256'), 'hex');
    if exists (
      select 1 from public.crm_contact_suppressions s
      where s.empresa_id = v_campaign.empresa_id and s.active and s.channel in ('all', 'whatsapp')
        and (s.destination_hash = v_hash or (v_cnpj ~ '^[0-9]{14}$' and s.cnpj_digits = v_cnpj))
    ) then continue; end if;
    if exists (
      select 1 from public.blast_contacts old
      join public.blast_campaigns old_campaign on old_campaign.id = old.campaign_id
      where old_campaign.empresa_id = v_campaign.empresa_id
        and old.status in ('sent', 'replied', 'delivery_unknown')
        and regexp_replace(old.phone, '\D', '', 'g') = v_phone
    ) then continue; end if;

    insert into public.crm_campaign_snapshot_recipients (
      snapshot_id, empresa_id, channel, destination, destination_normalized, destination_hash,
      source_lead_ref, cnpj_digits, product_key, contact_key
    ) values (
      v_snapshot_id, v_campaign.empresa_id, 'whatsapp', v_phone || '@s.whatsapp.net', v_phone, v_hash,
      nullif(v_contact ->> 'source_lead_id', ''), v_cnpj, v_campaign.product_key, v_hash
    ) on conflict do nothing;

    insert into public.blast_contacts (
      campaign_id, phone, name, custom_vars, source_system, source_lead_id,
      source_cnpj_digits, source_person_type, cnpj_digits, destination_hash
    ) values (
      v_campaign.id, v_phone || '@s.whatsapp.net', v_name,
      jsonb_build_object('origin', coalesce(v_contact ->> 'origin', 'cofre_ifood')),
      coalesce(v_contact ->> 'source_system', 'cofre_ifood'), v_source_id,
      v_cnpj, 'pj', v_cnpj, v_hash
    ) on conflict do nothing;
    if found then v_inserted := v_inserted + 1; end if;
  end loop;

  update public.crm_campaign_snapshots s
  set recipient_count = v_inserted,
      filters = s.filters || jsonb_build_object('source_snapshot', coalesce(p_source_snapshot, '{}'::jsonb)),
      content_hash = (
        select encode(extensions.digest(coalesce(string_agg(destination_hash, '|' order by destination_hash), ''), 'sha256'), 'hex')
        from public.crm_campaign_snapshot_recipients r where r.snapshot_id = v_snapshot_id
      )
  where s.id = v_snapshot_id;

  update public.blast_campaigns
  set snapshot_id = v_snapshot_id,
      total_contacts = v_inserted,
      source_snapshot = coalesce(source_snapshot, '{}'::jsonb) || coalesce(p_source_snapshot, '{}'::jsonb)
        || jsonb_build_object('snapshot_id', v_snapshot_id, 'queue_contact_count', v_inserted,
          'queue_state', case when v_inserted > 0 then 'generated' else 'empty_after_eligibility' end,
          'materialized_at', now(), 'immutable', true),
      estimated_duration_seconds = greatest(v_inserted - 1, 0) * greatest(interval_seconds, 5)
  where id = v_campaign.id;

  return jsonb_build_object('campaign_id', v_campaign.id, 'snapshot_id', v_snapshot_id,
    'inserted', v_inserted, 'status', case when v_inserted > 0 then 'generated' else 'empty_after_eligibility' end);
end;
$function$;
revoke all on function private.materialize_blast_campaign_queue(uuid, jsonb, jsonb) from public, anon, authenticated;
grant execute on function private.materialize_blast_campaign_queue(uuid, jsonb, jsonb) to service_role;

CREATE OR REPLACE FUNCTION public.materialize_blast_campaign_queue_from_cofre(p_campaign_id uuid, p_contacts jsonb, p_source_snapshot jsonb DEFAULT '{}'::jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'public', 'private'
AS $function$
begin
  if current_user not in ('service_role', 'postgres') then
    raise exception 'Queue materialization is service-only' using errcode = '42501';
  end if;
  return private.materialize_blast_campaign_queue(p_campaign_id, p_contacts, p_source_snapshot);
end;
$function$;
revoke all on function public.materialize_blast_campaign_queue_from_cofre(uuid, jsonb, jsonb) from public, anon, authenticated;
grant execute on function public.materialize_blast_campaign_queue_from_cofre(uuid, jsonb, jsonb) to service_role;

-- Vínculo de campanha da conversa (campaign_id, blast_contact_id): existe em produção e não
-- no histórico do repositório (20261024260000 já lê essas colunas de forma dinâmica). As visões
-- abaixo dependem delas; definição igual à de produção (FK on delete set null, índices parciais).
alter table public.conversations
  add column if not exists campaign_id uuid references public.blast_campaigns(id) on delete set null,
  add column if not exists blast_contact_id uuid references public.blast_contacts(id) on delete set null;
create index if not exists conversations_campaign_id_idx
  on public.conversations (campaign_id, created_at desc) where campaign_id is not null;
create index if not exists conversations_blast_contact_id_idx
  on public.conversations (blast_contact_id) where blast_contact_id is not null;

create or replace view public.campaign_operational_metrics with (security_invoker = true) as
 SELECT c.empresa_id,
    c.id AS campaign_id,
    c.name AS campaign_name,
    c.status AS campaign_status,
    c.approval_status,
    count(bc.id)::integer AS queued,
    count(*) FILTER (WHERE bc.status = 'sent'::public.contact_status)::integer AS sent,
    count(*) FILTER (WHERE bc.status = 'replied'::public.contact_status)::integer AS replied,
    count(*) FILTER (WHERE bc.status = 'error'::public.contact_status)::integer AS failed,
    count(*) FILTER (WHERE bc.status = 'delivery_unknown'::public.contact_status)::integer AS delivery_unknown,
    count(DISTINCT conv.id) FILTER (WHERE conv.status = 'transferred'::public.conversation_status)::integer AS transferred,
    count(DISTINCT ap.id) FILTER (WHERE ap.status = ANY (ARRAY['scheduled'::public.appointment_status, 'confirmed'::public.appointment_status, 'completed'::public.appointment_status]))::integer AS consultations,
    count(DISTINCT ase.id) FILTER (WHERE ase.event_type = 'sale_won'::text)::integer AS ai_sales,
    COALESCE(sum(ase.amount) FILTER (WHERE ase.event_type = 'sale_won'::text), 0::numeric) AS ai_sales_amount
   FROM public.blast_campaigns c
     LEFT JOIN public.blast_contacts bc ON bc.campaign_id = c.id
     LEFT JOIN public.conversations conv ON conv.blast_contact_id = bc.id
     LEFT JOIN public.appointments ap ON ap.conversation_id = conv.id
     LEFT JOIN public.ai_sales_events ase ON ase.campaign_id = c.id
  GROUP BY c.empresa_id, c.id, c.name, c.status, c.approval_status;

create or replace view public.campaign_operational_alerts with (security_invoker = true) as
 SELECT empresa_id,
    campaign_id,
    campaign_name,
        CASE
            WHEN approval_status = 'approved'::text AND queued = 0 THEN 'queue_not_materialized'::text
            WHEN delivery_unknown > 0 THEN 'delivery_unknown'::text
            WHEN (sent + failed) >= 10 AND (failed::numeric / NULLIF(sent + failed, 0)::numeric) >= 0.10 THEN 'high_failure_rate'::text
            WHEN campaign_status = 'running'::public.campaign_status AND queued > 0 AND sent = 0 THEN 'running_without_progress'::text
            ELSE NULL::text
        END AS alert_code,
    queued,
    sent,
    failed,
    delivery_unknown
   FROM public.campaign_operational_metrics metrics;

-- Única diferença em relação a produção, de propósito: security_invoker = true. Em produção as
-- visões rodam como dono (postgres) e um usuário logado enxerga campanhas de todas as empresas;
-- com security_invoker a RLS de blast_campaigns/blast_contacts vale para quem consulta. O guarda
-- pgTAP eva_private_exposure_boundary exige isso de toda visão acessível ao navegador. Grants
-- como em produção (authenticated só leitura; a UI atual não consulta estas visões).
grant select on public.campaign_operational_metrics to authenticated, service_role;
grant select on public.campaign_operational_alerts to authenticated, service_role;

commit;
