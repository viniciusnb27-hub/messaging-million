-- Resposta de campanha só dentro da janela do envio (G5, 26/10/2026; achado P0 do #719).
--
-- 20261024260000 já exige campanha válida, vínculo ativo do agente com o chip e escopo
-- campaign_reply ativo e na validade. Faltava a data do envio: quem recebeu a campanha há
-- meses ainda voltava para o Agente 1 enquanto houvesse um escopo vivo da mesma campanha.
--
--   1. private.eva_campaign_reply_route_eligible: o contato precisa ter recebido a campanha
--      nos últimos 7 dias (o mesmo teto da renovação de campaign_reply) e antes do fim do
--      escopo. Fora disso a mensagem segue o caminho espontâneo (agente receptivo do chip).
--   2. public.eva_whatsapp_reply_scope_renew: escopo campaign_reply vencido não é mais
--      renovado (antes ganhava +7 dias e reabria a rota para envios antigos). Para uma
--      campanha nova, autorize de novo pela tela.
--   3. Escopos campaign_reply já vencidos e ainda marcados como ativos passam a inativos.
--      Nenhum responde hoje (todas as leituras exigem a validade); a marca só libera a
--      autorização nova da mesma campanha e tira o escopo da lista de renováveis.
--
-- Não toca provedor, segredo, flag nem Edge Function.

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
       and contact.sent_at is not null
       and contact.sent_at > now() - interval '7 days'
       and contact.sent_at < scope.expires_at
       and private.eva_chip_router_same_pool(campaign.empresa_id, contact.sent_device_id, p_device_id)
  );
$$;
revoke all on function private.eva_campaign_reply_route_eligible(uuid, uuid, uuid, uuid)
  from public, anon, authenticated;
grant execute on function private.eva_campaign_reply_route_eligible(uuid, uuid, uuid, uuid)
  to service_role;

-- Renovação: patch de um trecho exato (o resto da função não muda).
do $$
declare
  v_def text;
  v_old constant text := $frag$    if v_scope.used_attempts >= v_scope.max_attempts then
      raise exception 'whatsapp_reply_scope_exhausted' using errcode = '55000';
    end if;$frag$;
  v_new constant text := $frag$    if v_scope.used_attempts >= v_scope.max_attempts then
      raise exception 'whatsapp_reply_scope_exhausted' using errcode = '55000';
    end if;
    if v_scope.expires_at <= now() then
      raise exception 'whatsapp_reply_scope_campaign_reply_expired' using errcode = '55000';
    end if;$frag$;
begin
  v_def := pg_get_functiondef(
    'public.eva_whatsapp_reply_scope_renew(uuid,uuid,timestamptz,text,text)'::regprocedure);
  if position('whatsapp_reply_scope_campaign_reply_expired' in v_def) > 0 then
    return;
  end if;
  if (length(v_def) - length(replace(v_def, v_old, ''))) / length(v_old) <> 1 then
    raise exception 'eva_campaign_reply_window: corpo de eva_whatsapp_reply_scope_renew mudou; revisar antes do patch';
  end if;
  execute replace(v_def, v_old, v_new);
end $$;
revoke all on function public.eva_whatsapp_reply_scope_renew(uuid, uuid, timestamptz, text, text)
  from public, anon;
grant execute on function public.eva_whatsapp_reply_scope_renew(uuid, uuid, timestamptz, text, text)
  to authenticated;

update private.eva_whatsapp_agent_reply_scopes
   set active = false
 where route_kind = 'campaign_reply'
   and active
   and expires_at <= now();

notify pgrst, 'reload schema';
commit;
