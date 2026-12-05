-- Chips compartilhados entre os agentes de venda (decisão do dono, 10/11/2026).
--
-- Hoje um chip só aceita UM agente de prospecção ativo por empresa (trigger
-- private.eva_enforce_active_agent_device_type_scope e save_agent_device_pool, em
-- 20260828035954). Isso impede disparar MEI, B2B e Restaurante no mesmo dia pelo mesmo chip.
--
-- Com a flag 'eva.chips_venda_compartilhados' LIGADA para a empresa (nasce DESLIGADA):
--   1. o trigger e save_agent_device_pool aceitam N agentes 'prospecting' ativos no mesmo chip
--      da mesma empresa. Receptivo continua ÚNICO por chip: o fallback de entrada de
--      resolve_inbound_route conta só receptivos e devolve 'conflict' com mais de um;
--   2. o teto diário NÃO muda aqui: os agentes já somam no mesmo contador por chip
--      (public.device_daily_usage); o teto comum do chip entra em 20261118100200 (ver seção 2).
--
-- Com a flag desligada nada muda: as duas funções fazem exatamente o que faziam.
--
-- Roteamento da resposta (verificado, sem mudança): resolve_inbound_route mantém a conversa
-- (conversations.agent_id) e, sem conversa, usa o contato da campanha enviado POR ESTE chip
-- (blast_contacts.sent_device_id) -> campaign.agent_id, com o escopo campaign_reply do agente e
-- da campanha (eva_campaign_reply_route_eligible). Vários agentes de prospecção no chip não
-- entram no fallback receptivo, então não geram 'conflict' nem "Sem atendente".
--
-- dono: Ederson (Diretoria) liga e desliga eva.chips_venda_compartilhados por empresa.
-- padrao-eva: nome-livre save_agent_device_pool é a função existente (20260828035954) chamada pelo front; só o corpo muda.
-- Não toca provedor, WhatsApp, fila, financeiro, segredo nem Edge Function.

begin;

-- ── 1. Flag ──────────────────────────────────────────────────────────────────────────────
insert into private.eva_feature_flag_defaults (flag_key, enabled, config)
values (
  'eva.chips_venda_compartilhados',
  false,
  jsonb_build_object(
    'description', 'Chips compartilhados entre os agentes de venda: N agentes de prospecção por chip, teto diário por chip.',
    'release', 'eva_chips_venda_compartilhados_20261118'
  )
)
on conflict (flag_key) do nothing;

-- ── 2. Teto diário por chip: SEM mudança aqui ───────────────────────────────────────────
-- public.device_daily_usage é um contador por (chip, dia): dois agentes no mesmo chip somam no
-- mesmo contador. O limite, porém, ainda vem do vínculo de quem reserva (b.daily_limit em
-- eva_reserve_authorized_whatsapp_device_dispatch -> eva_reserve_device_send_capacity), então a
-- soma dos agentes fica limitada pelo MAIOR daily_limit entre eles, não por um teto do chip.
-- O teto comum do chip (menor daily_limit dos vínculos de prospecção, combinado com a rampa por
-- chip de 20261117500000) entra em 20261118100200_eva_chips_venda_teto_por_chip.

-- ── 3. Trigger: N agentes de prospecção no chip com a flag ligada ─────────────────────────
-- Mesmo corpo de 20260828035954; a checagem de conflito ignora prospecção x prospecção da mesma
-- empresa quando a flag está ligada. Receptivo x receptivo continua recusado.
-- SECURITY DEFINER (justificativa): trigger lê agentes e atribuições de chip de toda a empresa
-- para travar conflito de vínculo; não tem GRANT (só roda como trigger).
create or replace function private.eva_enforce_active_agent_device_type_scope()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
declare
  v_agent_type public.agent_type;
  v_empresa_id uuid;
  v_shared boolean := false;
begin
  if new.lifecycle <> 'active' then
    return new;
  end if;

  -- The device row serializes concurrent direct writes and pool-command calls.
  perform 1
    from public.devices device
   where device.id = new.device_id
   for update;

  select agent.type, agent.empresa_id
    into v_agent_type, v_empresa_id
    from public.agents agent
   where agent.id = new.agent_id;

  if v_agent_type is null then
    raise exception using
      errcode = '22023',
      message = 'agent_device_empresa_mismatch';
  end if;

  -- Preserve legacy bindings created before device-company assignment existed.
  if not exists (
    select 1
      from public.device_empresa_assignments assignment
     where assignment.device_id = new.device_id
       and assignment.released_at is null
  ) then
    return new;
  end if;

  if v_empresa_id is null
    or not exists (
      select 1
        from public.device_empresa_assignments assignment
       where assignment.device_id = new.device_id
         and assignment.empresa_id = v_empresa_id
         and assignment.released_at is null
    ) then
    raise exception using
      errcode = '22023',
      message = 'agent_device_empresa_mismatch';
  end if;

  v_shared := v_agent_type = 'prospecting'
    and private.eva_chips_flag(v_empresa_id, 'eva.chips_venda_compartilhados');

  if not v_shared and exists (
    select 1
      from public.agent_devices binding
      join public.agents other_agent on other_agent.id = binding.agent_id
     where binding.device_id = new.device_id
       and binding.id <> new.id
       and binding.lifecycle = 'active'
       and other_agent.status = 'active'
       and other_agent.empresa_id is not distinct from v_empresa_id
       and other_agent.type = v_agent_type
  ) then
    raise exception using
      errcode = '23505',
      message = 'active_agent_device_type_binding_conflict';
  end if;

  return new;
end;
$$;

revoke all on function private.eva_enforce_active_agent_device_type_scope()
  from public, anon, authenticated, service_role;

-- ── 4. save_agent_device_pool ────────────────────────────────────────────────────────────
-- Mesmo corpo de 20260828035954; com a flag ligada, outro agente de prospecção ativo da mesma
-- empresa no chip não bloqueia o vínculo de prospecção.
-- SECURITY DEFINER (justificativa): confere vínculos de outros agentes no mesmo chip (que o dono
-- do agente não lê pela RLS); exige auth.uid() dono do agente e do chip; GRANT só authenticated.
create or replace function public.save_agent_device_pool(
  p_agent_id uuid,
  p_devices jsonb
)
returns void
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
declare
  v_agent public.agents;
  v_shared boolean := false;
begin
  if jsonb_typeof(coalesce(p_devices, '[]'::jsonb)) <> 'array' then
    raise exception 'Devices must be an array';
  end if;

  select agent.*
    into v_agent
    from public.agents agent
   where agent.id = p_agent_id
   for update;

  if v_agent.id is null or v_agent.user_id <> (select auth.uid()) then
    raise exception 'Agent not found';
  end if;

  v_shared := v_agent.type = 'prospecting'
    and v_agent.empresa_id is not null
    and private.eva_chips_flag(v_agent.empresa_id, 'eva.chips_venda_compartilhados');

  if exists (
    select 1
      from jsonb_to_recordset(coalesce(p_devices, '[]'::jsonb))
        as requested(device_id uuid, weight numeric, daily_limit integer)
      left join public.devices device on device.id = requested.device_id
     where requested.device_id is null
       or device.id is null
       or device.user_id <> v_agent.user_id
       or coalesce(requested.weight, 1) <= 0
       or coalesce(requested.daily_limit, 200) < 1
  ) then
    raise exception 'Invalid device pool';
  end if;

  -- Serialise edits that target the same device before examining active peers.
  perform device.id
    from public.devices device
    join jsonb_to_recordset(coalesce(p_devices, '[]'::jsonb))
      as requested(device_id uuid, weight numeric, daily_limit integer)
      on requested.device_id = device.id
   order by device.id
   for update of device;

  if exists (
    select 1
      from jsonb_to_recordset(coalesce(p_devices, '[]'::jsonb))
        as requested(device_id uuid, weight numeric, daily_limit integer)
      join public.agent_devices binding on binding.device_id = requested.device_id
      join public.agents other_agent on other_agent.id = binding.agent_id
     where binding.agent_id <> p_agent_id
       and binding.lifecycle = 'active'
       and other_agent.status = 'active'
       and not (
         other_agent.empresa_id is not distinct from v_agent.empresa_id
         and (
           other_agent.type <> v_agent.type
           or (v_shared and other_agent.type = 'prospecting')
         )
       )
  ) then
    raise exception 'Device already belongs to another active agent';
  end if;

  update public.agent_devices binding
     set lifecycle = 'draining',
         updated_at = now()
   where binding.agent_id = p_agent_id
     and binding.lifecycle = 'active'
     and not exists (
       select 1
         from jsonb_to_recordset(coalesce(p_devices, '[]'::jsonb))
           as requested(device_id uuid, weight numeric, daily_limit integer)
        where requested.device_id = binding.device_id
     )
     and (
       exists (
         select 1
           from public.conversations conversation
          where conversation.agent_id = p_agent_id
            and conversation.device_id = binding.device_id
            and conversation.status in ('active', 'paused', 'transferred')
       )
       or exists (
         select 1
           from public.blast_contacts contact
           join public.blast_campaigns campaign on campaign.id = contact.campaign_id
          where campaign.agent_id = p_agent_id
            and contact.sent_device_id = binding.device_id
            and contact.status in ('sent', 'replied', 'delivery_unknown')
       )
     );

  delete from public.agent_devices binding
   where binding.agent_id = p_agent_id
     and not exists (
       select 1
         from jsonb_to_recordset(coalesce(p_devices, '[]'::jsonb))
           as requested(device_id uuid, weight numeric, daily_limit integer)
        where requested.device_id = binding.device_id
     )
     and binding.lifecycle = 'active';

  insert into public.agent_devices (
    agent_id, device_id, weight, daily_limit, lifecycle, updated_at
  )
  select
    p_agent_id,
    requested.device_id,
    coalesce(requested.weight, 1),
    coalesce(requested.daily_limit, 200),
    'active',
    now()
  from jsonb_to_recordset(coalesce(p_devices, '[]'::jsonb))
    as requested(device_id uuid, weight numeric, daily_limit integer)
  on conflict (agent_id, device_id) do update
    set weight = excluded.weight,
        daily_limit = excluded.daily_limit,
        lifecycle = 'active',
        updated_at = now();

  update public.agents agent
     set status = case
       when exists (
         select 1
           from public.agent_devices binding
          where binding.agent_id = p_agent_id
            and binding.lifecycle in ('active', 'draining')
       ) then 'active'::public.agent_status
       else 'paused'::public.agent_status
     end
   where agent.id = p_agent_id;
end;
$$;

revoke all on function public.save_agent_device_pool(uuid, jsonb)
  from public, anon;
grant execute on function public.save_agent_device_pool(uuid, jsonb)
  to authenticated;

notify pgrst, 'reload schema';
commit;
