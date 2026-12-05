-- Resposta de campanha só quando ela ainda pode ser atendida.
--
-- Antes, qualquer contato que já recebeu uma campanha (mesmo antiga, concluída,
-- com o agente da campanha em `draining` no chip e com o escopo de resposta
-- vencido) voltava para o agente de prospecção como `campaign_reply`. O job
-- ficava `pending` para sempre, porque nenhum escopo permitia a resposta, e o
-- agente receptivo do chip (SPIN) nunca via a mensagem.
--
-- Agora a entrada só é tratada como resposta de campanha quando:
--   * a campanha não está em rascunho/cancelada nem com aprovação recusada/revogada
--     (concluída continua valendo: a resposta chega depois do último envio);
--   * o agente da campanha está ativo, é de prospecção e tem vínculo `active` com o chip;
--   * existe escopo `campaign_reply` (bounded) ativo, dentro da janela e com tentativas.
-- Caso contrário a mensagem segue o caminho espontâneo (agente receptivo do chip,
-- agente por tipo ou roteador). Uma conversa aberta ainda presa a uma campanha
-- vencida passa para esse agente na mesma conversa: o histórico fica onde está e
-- só o vínculo com a campanha é limpo (o worker exige conversa sem campanha para
-- `spontaneous_inbound`).
--
-- `private.eva_reroute_stale_campaign_reply_job` corrige um job já preso, pelo
-- mesmo resolvedor; só service_role, uma chamada por job.

begin;

create or replace function private.eva_campaign_reply_route_eligible(
  p_device_id uuid,
  p_agent_id uuid,
  p_campaign_id uuid,
  p_blast_contact_id uuid
)
returns boolean
language sql
stable
security invoker
set search_path = ''
as $$
  select exists (
    select 1
      from public.blast_campaigns campaign
      join public.agents agent
        on agent.id = campaign.agent_id
       and agent.empresa_id = campaign.empresa_id
      join public.blast_contacts contact
        on contact.id = p_blast_contact_id
       and contact.campaign_id = campaign.id
      join public.agent_devices binding
        on binding.agent_id = agent.id
       and binding.device_id = p_device_id
       and binding.lifecycle = 'active'
      join private.eva_whatsapp_agent_reply_scopes scope
        on scope.agent_id = agent.id
       and scope.campaign_id = campaign.id
       and scope.empresa_id = campaign.empresa_id
       and scope.route_kind = 'campaign_reply'
       and scope.scope_policy = 'bounded'
       and scope.active
       and scope.starts_at <= now()
       and scope.expires_at > now()
       and scope.used_attempts < scope.max_attempts
       and private.eva_chip_router_same_pool(scope.empresa_id, scope.device_id, p_device_id)
     where campaign.id = p_campaign_id
       and campaign.agent_id = p_agent_id
       and coalesce(campaign.status::text, '') not in ('draft', 'cancelled')
       and coalesce(campaign.approval_status, '') not in ('rejected', 'revoked')
       and agent.status = 'active'
       and agent.type = 'prospecting'
       and contact.status in ('sent', 'replied', 'delivery_unknown')
       and private.eva_chip_router_same_pool(campaign.empresa_id, contact.sent_device_id, p_device_id)
  );
$$;
revoke all on function private.eva_campaign_reply_route_eligible(uuid, uuid, uuid, uuid)
  from public, anon, authenticated;
grant execute on function private.eva_campaign_reply_route_eligible(uuid, uuid, uuid, uuid)
  to service_role;

-- O vínculo de campanha da conversa (campaign_id, blast_contact_id) existe em produção e
-- não no histórico do repositório. pg_attribute não depende de privilégio do chamador.
create or replace function private.eva_conversations_have_campaign_link()
returns boolean
language sql
stable
security invoker
set search_path = ''
as $$
  select count(*) = 2
    from pg_catalog.pg_attribute attribute
   where attribute.attrelid = 'public.conversations'::pg_catalog.regclass
     and attribute.attname in ('campaign_id', 'blast_contact_id')
     and attribute.attnum > 0
     and not attribute.attisdropped;
$$;
revoke all on function private.eva_conversations_have_campaign_link() from public, anon, authenticated;
grant execute on function private.eva_conversations_have_campaign_link() to service_role;

-- Conversa aberta, com a IA atendendo, ainda ligada a uma campanha que não pode
-- mais responder. Conversa de prospecção sem campanha não muda (comportamento antigo).
create or replace function private.eva_inbound_conversation_campaign_stale(
  p_conversation_id uuid,
  p_agent_id uuid,
  p_device_id uuid
)
returns boolean
-- conversations.campaign_id/blast_contact_id existem em produção mas não no histórico do
-- repositório (deriva repo × prod). Sem as colunas não há vínculo de campanha: devolve false.
-- Com elas, a leitura é dinâmica, para a migration e o resolvedor funcionarem nos dois.
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_campaign_id uuid;
  v_blast_contact_id uuid;
begin
  if not private.eva_conversations_have_campaign_link() then
    return false;
  end if;
  execute
    'select conversation.campaign_id, conversation.blast_contact_id
       from public.conversations conversation
       join public.agents agent on agent.id = $2
      where conversation.id = $1
        and conversation.agent_id = $2
        and conversation.status = ''active''
        and not conversation.agent_paused
        and conversation.archived_at is null
        and conversation.merged_into_conversation_id is null
        and conversation.campaign_id is not null
        and conversation.blast_contact_id is not null
        and agent.type = ''prospecting'''
    into v_campaign_id, v_blast_contact_id
    using p_conversation_id, p_agent_id;
  if v_campaign_id is null then
    return false;
  end if;
  return not private.eva_campaign_reply_route_eligible(
    p_device_id, p_agent_id, v_campaign_id, v_blast_contact_id);
end;
$$;
revoke all on function private.eva_inbound_conversation_campaign_stale(uuid, uuid, uuid)
  from public, anon, authenticated;
grant execute on function private.eva_inbound_conversation_campaign_stale(uuid, uuid, uuid)
  to service_role;

-- Passa a conversa para o novo agente sem mexer nas mensagens. Se o novo agente
-- já tem outra conversa aberta com o cliente neste chip, devolve null e a entrada
-- segue para aquela (índice conversations_agent_device_empresa_contact_root_key).
create or replace function private.eva_inbound_rehome_stale_campaign_conversation(
  p_conversation_id uuid,
  p_agent_id uuid
)
returns uuid
language plpgsql
volatile
security invoker
set search_path = ''
as $$
declare
  v_rows integer;
begin
  if private.eva_conversations_have_campaign_link() then
    execute
      'update public.conversations
          set agent_id = $2, campaign_id = null, blast_contact_id = null
        where id = $1 and archived_at is null and merged_into_conversation_id is null'
      using p_conversation_id, p_agent_id;
  else
    update public.conversations
       set agent_id = p_agent_id
     where id = p_conversation_id
       and archived_at is null
       and merged_into_conversation_id is null;
  end if;
  get diagnostics v_rows = row_count;
  if v_rows = 0 then
    return null;
  end if;
  return p_conversation_id;
exception when unique_violation then
  return null;
end;
$$;
revoke all on function private.eva_inbound_rehome_stale_campaign_conversation(uuid, uuid)
  from public, anon, authenticated;
grant execute on function private.eva_inbound_rehome_stale_campaign_conversation(uuid, uuid)
  to service_role;

-- Mesmo corpo de 20261023130400, com três mudanças:
--   * conversa (raiz ou do chip) presa a campanha vencida não retorna; segue adiante
--     guardada em v_stale;
--   * a rota `blast` só aceita campanha elegível (eva_campaign_reply_route_eligible);
--   * quando há v_stale e um agente foi escolhido, a conversa passa para ele
--     (route_reason 'stale_campaign_reply_rehomed').
create or replace function public.resolve_inbound_route(p_device_id uuid, p_phone text)
returns table(conversation_id uuid, agent_id uuid, route_reason text, routing_conflict boolean)
language plpgsql
volatile
security definer
set search_path = pg_catalog, public, private
as $$
declare
  canonical_phone text;
  fallback_count integer;
  fallback_agent_id uuid;
  v_empresa_id uuid;
  v_key text;
  v_root uuid;
  v_root_agent uuid;
  v_root_device uuid;
  v_by_type boolean := false;
  v_type_agent uuid;
  v_stale uuid;
  v_target uuid;
  v_reason text;
  v_conflict boolean := false;
begin
 canonical_phone:=regexp_replace(coalesce(p_phone,''),'\D','','g');
 if canonical_phone !~ '^55[1-9][0-9]9[0-9]{8}$' then return query select null::uuid,null::uuid,'invalid_inbound_phone'::text,false; return; end if;

 select assignment.empresa_id into v_empresa_id
   from public.device_empresa_assignments assignment
  where assignment.device_id = p_device_id and assignment.released_at is null
  order by assignment.assigned_at desc nulls last
  limit 1;
 if v_empresa_id is not null and private.eva_chips_flag(v_empresa_id, 'eva.chips_agente_por_tipo') then
   v_by_type := true;
   v_type_agent := private.eva_customer_type_agent_for(v_empresa_id, canonical_phone);
 end if;

 if v_empresa_id is not null and private.eva_chips_flag(v_empresa_id, 'eva.chips_conversa_cliente') then
   v_key := private.eva_customer_conversation_key(canonical_phone);
   v_root := private.eva_customer_conversation_adopt(v_empresa_id, v_key, null, 'inbound');
   if v_root is not null then
     select c.agent_id, c.device_id into v_root_agent, v_root_device
       from public.conversations c
       join public.agents a on a.id = c.agent_id and a.status = 'active'
      where c.id = v_root and c.archived_at is null
        and c.status in ('active','paused','transferred');
     if found then
       if v_by_type then
         v_root_agent := private.eva_customer_type_switch_agent(v_root, v_type_agent);
       end if;
       if v_root_device is distinct from p_device_id then
         update public.conversations c
            set device_id = p_device_id,
                instance_name = coalesce(d.instance_name, c.instance_name)
           from public.devices d
          where c.id = v_root and d.id = p_device_id;
       end if;
       if private.eva_inbound_conversation_campaign_stale(v_root, v_root_agent, p_device_id) then
         v_stale := v_root;
       else
         return query select v_root, v_root_agent, 'customer_conversation'::text, false;
         return;
       end if;
     end if;
   end if;
 end if;

 if v_stale is null then
   select c.id, c.agent_id into v_root, v_root_agent from public.conversations c join public.agents a on a.id=c.agent_id and a.status='active' where c.device_id=p_device_id and c.archived_at is null and c.merged_into_conversation_id is null and regexp_replace(c.contact_number,'\D','','g')=canonical_phone and c.status in ('active','paused','transferred') order by c.is_waiting_reply desc,c.last_message_at desc nulls last limit 1;
   if found then
     if v_by_type then
       v_root_agent := private.eva_customer_type_switch_agent(v_root, v_type_agent);
     end if;
     if private.eva_inbound_conversation_campaign_stale(v_root, v_root_agent, p_device_id) then
       v_stale := v_root;
     else
       return query select v_root, v_root_agent, 'conversation'::text, false;
       return;
     end if;
   end if;
 end if;

 select campaign.agent_id into v_target from public.blast_contacts contact join public.blast_campaigns campaign on campaign.id=contact.campaign_id join public.agents agent on agent.id=campaign.agent_id and agent.status='active' where contact.sent_device_id=p_device_id and contact.status in ('sent','replied','delivery_unknown') and regexp_replace(contact.phone,'\D','','g')=canonical_phone and not exists(select 1 from public.eva_commands reset_command where reset_command.empresa_id=campaign.empresa_id and reset_command.command_type='conversation.history.reset' and reset_command.status='EXECUTED' and coalesce(contact.sent_at,contact.last_attempt_at,'-infinity'::timestamptz)<=reset_command.created_at) and private.eva_campaign_reply_route_eligible(p_device_id, campaign.agent_id, campaign.id, contact.id) order by contact.sent_at desc nulls last,contact.last_attempt_at desc nulls last limit 1;
 if found then
   v_reason := 'blast';
 elsif v_by_type then
   v_target := coalesce(v_type_agent, private.eva_chip_router_pick_agent(v_empresa_id, canonical_phone));
   v_reason := case when v_target is not null then 'customer_type_agent' else 'customer_type_without_agent' end;
 else
   select count(*),(array_agg(binding.agent_id order by binding.created_at))[1] into fallback_count,fallback_agent_id from public.agent_devices binding join public.agents agent on agent.id=binding.agent_id join public.device_empresa_assignments assignment on assignment.device_id=binding.device_id and assignment.empresa_id=agent.empresa_id and assignment.released_at is null join public.pipelines pipeline on pipeline.id=agent.crm_pipeline_id and pipeline.empresa_id=agent.empresa_id and pipeline.archived_at is null where binding.device_id=p_device_id and binding.lifecycle='active' and agent.status='active' and agent.type='receptive' and assignment.product_key is not null and assignment.product_key=pipeline.product_key;
   if fallback_count<>1 and v_empresa_id is not null and private.eva_chips_flag(v_empresa_id, 'eva.chips_roteador') then
     v_target := private.eva_chip_router_pick_agent(v_empresa_id, canonical_phone);
     if v_target is not null then v_reason := 'chip_pool_router'; end if;
   end if;
   if v_reason is null then
     if fallback_count=1 then v_target := fallback_agent_id; v_reason := 'spontaneous_receptive_product_fallback';
     elsif fallback_count>1 then v_target := null; v_reason := 'conflict'; v_conflict := true;
     else v_target := null; v_reason := 'inactive_conversation_no_product_agent'; end if;
   end if;
 end if;

 if v_stale is not null and v_target is not null then
   return query select private.eva_inbound_rehome_stale_campaign_conversation(v_stale, v_target),
     v_target, 'stale_campaign_reply_rehomed'::text, false;
   return;
 end if;
 return query select null::uuid, v_target, v_reason, v_conflict;
end $$;
revoke all on function public.resolve_inbound_route(uuid, text) from public, anon, authenticated;
grant execute on function public.resolve_inbound_route(uuid, text) to service_role;

-- Job `campaign_reply` preso numa conversa cuja campanha não responde mais: passa
-- pelo resolvedor acima (que muda a conversa de agente) e o job vira
-- `spontaneous_inbound` do novo agente receptivo, pronto para o worker. Recusa se a
-- campanha ainda vale, se o job não está esperando ou se o destino não é receptivo
-- na mesma conversa.
create or replace function private.eva_reroute_stale_campaign_reply_job(p_job_id uuid)
returns jsonb
language plpgsql
volatile
security invoker
set search_path = ''
as $$
declare
  v_job public.agent_message_jobs%rowtype;
  v_contact text;
  v_route record;
  v_agent_type text;
begin
  select job.* into v_job from public.agent_message_jobs job where job.id = p_job_id for update;
  if not found then
    raise exception 'agent_message_job_not_found' using errcode = 'P0002';
  end if;
  if v_job.status not in ('pending', 'failed') or v_job.route_kind is distinct from 'campaign_reply' then
    raise exception 'agent_message_job_not_reroutable' using errcode = '55000';
  end if;

  select conversation.contact_number into v_contact
    from public.conversations conversation
   where conversation.id = v_job.conversation_id
   for update;
  if not private.eva_inbound_conversation_campaign_stale(v_job.conversation_id, v_job.agent_id, v_job.device_id) then
    raise exception 'campaign_reply_still_eligible' using errcode = '55000';
  end if;

  select route.* into v_route from public.resolve_inbound_route(v_job.device_id, v_contact) route;
  select agent.type into v_agent_type from public.agents agent where agent.id = v_route.agent_id;
  if v_route.conversation_id is distinct from v_job.conversation_id
     or v_route.agent_id is null
     or v_agent_type is distinct from 'receptive' then
    raise exception 'agent_message_job_reroute_requires_review' using errcode = '55000';
  end if;

  update public.agent_message_jobs job
     set agent_id = v_route.agent_id,
         route_kind = 'spontaneous_inbound',
         campaign_id = null,
         status = 'pending',
         next_attempt_at = now(),
         claimed_at = null,
         claim_token = null,
         error_category = null,
         safe_error = null,
         updated_at = now()
   where job.id = v_job.id;

  return jsonb_build_object(
    'jobId', v_job.id,
    'conversationId', v_job.conversation_id,
    'fromAgentId', v_job.agent_id,
    'toAgentId', v_route.agent_id,
    'routeReason', v_route.route_reason
  );
end;
$$;
revoke all on function private.eva_reroute_stale_campaign_reply_job(uuid) from public, anon, authenticated;
grant execute on function private.eva_reroute_stale_campaign_reply_job(uuid) to service_role;

commit;
