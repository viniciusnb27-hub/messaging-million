-- Mensagem de contato que ja e cliente nao da mais 403 na projecao do CRM (26/10/2026).
--
-- Logs de producao (26/10, 13:27 UTC): POST /rpc/eva_crm_materialize_lead_for_new_message
-- devolveu 403 (42501) para um contato em CORTESIA. Causa: ensure_crm_lead_for_ai, ao achar o
-- lead ativo pelo telefone, o move para a etapa padrao do agente; a guarda nova do funil
-- (eva_funil_guarda_etapa) recusa mover a mao quem tem status de cliente. O papel do
-- chamador estava certo (service_role); quem recusou foi a guarda, e a mensagem ficava sem
-- registro no livro de eventos. Agora o lead segue na etapa dele e a projecao conclui.
-- A guarda nao foi alterada nem contornada (nenhum eva.funil_sync). So 42501 com hint funil_*
-- e tratado; qualquer outro erro sobe como antes.

-- padrao-eva: nome-livre funcao legada ensure_crm_lead_for_ai, chamada pela projecao de mensagens; renomear quebraria quem a chama.
-- SECURITY DEFINER (justificativa): mesma funcao do W1; escreve em crm_leads que o chamador (service_role) nao edita direto; search_path fixo, revoke para public/anon/authenticated e execute so para service_role.

begin;

create or replace function public.ensure_crm_lead_for_ai(_conversation_id uuid)
returns public.crm_leads
language plpgsql
security definer
set search_path = public, private
as $$
declare
  conversation_row public.conversations;
  agent_row public.agents;
  existing_lead public.crm_leads;
  v_stage_id uuid;
  position_value integer;
  phone_digits text;
  saved_lead public.crm_leads;
  v_guard_hint text;
begin
  select * into existing_lead
  from public.crm_leads
  where conversation_id = _conversation_id;
  if found then return existing_lead; end if;

  select * into conversation_row
  from public.conversations
  where id = _conversation_id;
  if not found then raise exception 'Conversation not found'; end if;

  select * into agent_row
  from public.agents
  where id = conversation_row.agent_id;
  if not found or not agent_row.crm_enabled or agent_row.crm_pipeline_id is null then
    return null;
  end if;

  if agent_row.crm_default_stage_id is not null and exists (
    select 1 from public.pipeline_stages
    where id = agent_row.crm_default_stage_id
      and pipeline_id = agent_row.crm_pipeline_id
  ) then
    v_stage_id := agent_row.crm_default_stage_id;
  else
    select id into v_stage_id
    from public.pipeline_stages
    where pipeline_id = agent_row.crm_pipeline_id
    order by position, id
    limit 1;
  end if;
  if v_stage_id is null then raise exception 'CRM pipeline has no stages'; end if;

  phone_digits := regexp_replace(coalesce(conversation_row.contact_number, ''), '\\D', '', 'g');
  select lead.*
  into existing_lead
  from public.crm_lead_identities identity_row
  join public.crm_leads lead on lead.id = identity_row.lead_id
  where identity_row.empresa_id = agent_row.empresa_id
    and identity_row.kind = 'phone'
    and identity_row.canonical_value = phone_digits
    and lead.lifecycle_status = 'active'
  order by lead.updated_at desc, lead.id
  limit 1
  for update of lead;

  if existing_lead.id is not null then
    -- A mensagem nova religa a conversa ao lead e o leva para a etapa padrao do agente.
    -- Se o lead ja faz parte do funil e a etapa segue o status do cliente (cortesia,
    -- pagante, opt-out...), a guarda do funil (eva_funil_guarda_etapa, 42501 com hint
    -- funil_*) recusa a troca. A guarda continua valendo: aqui so deixamos o lead na
    -- etapa atual e gravamos o resto, em vez de derrubar a projecao da mensagem.
    begin
      update public.crm_leads
      set conversation_id = coalesce(conversation_id, conversation_row.id),
          pipeline_id = agent_row.crm_pipeline_id,
          stage_id = v_stage_id,
          routing_status = case
            when assigned_seller_id is not null then 'assigned'
            when lead_queue_id is not null then 'queued'
            else 'unrouted'
          end,
          routing_source = case
            when assigned_seller_id is null and lead_queue_id is null then 'ai_outbound_active'
            else routing_source
          end,
          routing_due_at = case
            when assigned_seller_id is null and lead_queue_id is null then null
            else routing_due_at
          end,
          updated_at = now()
      where id = existing_lead.id
      returning * into saved_lead;
    exception when sqlstate '42501' then
      get stacked diagnostics v_guard_hint = pg_exception_hint;
      if v_guard_hint is null or v_guard_hint not like 'funil_%' then
        raise;
      end if;
      update public.crm_leads
      set conversation_id = coalesce(conversation_id, conversation_row.id),
          routing_status = case
            when assigned_seller_id is not null then 'assigned'
            when lead_queue_id is not null then 'queued'
            else 'unrouted'
          end,
          routing_source = case
            when assigned_seller_id is null and lead_queue_id is null then 'ai_outbound_active'
            else routing_source
          end,
          routing_due_at = case
            when assigned_seller_id is null and lead_queue_id is null then null
            else routing_due_at
          end,
          updated_at = now()
      where id = existing_lead.id
      returning * into saved_lead;
    end;
    return saved_lead;
  end if;

  select coalesce(max(position), -1) + 1
  into position_value
  from public.crm_leads
  where pipeline_id = agent_row.crm_pipeline_id
    and stage_id = v_stage_id;

  insert into public.crm_leads (
    empresa_id, pipeline_id, stage_id, conversation_id, contact_name, contact_number,
    position, routing_status, routing_source
  ) values (
    agent_row.empresa_id,
    agent_row.crm_pipeline_id,
    v_stage_id,
    conversation_row.id,
    coalesce(nullif(conversation_row.contact_name, ''), conversation_row.contact_number),
    conversation_row.contact_number,
    position_value,
    'unrouted',
    'ai_outbound_active'
  )
  on conflict (conversation_id)
  do update set updated_at = now()
  returning * into saved_lead;

  return saved_lead;
end;
$$;

revoke all on function public.ensure_crm_lead_for_ai(uuid) from public, anon, authenticated;
grant execute on function public.ensure_crm_lead_for_ai(uuid) to service_role;

notify pgrst, 'reload schema';
commit;
