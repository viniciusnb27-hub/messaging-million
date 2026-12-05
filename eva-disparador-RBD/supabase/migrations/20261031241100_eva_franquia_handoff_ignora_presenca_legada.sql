-- F50-R: o trigger enforce_online_campaign_handoff devolvia para a fila o lead que o rodizio da
-- franquia (F8) acabou de atribuir, porque o vendedor nao estava "online" em seller_presence
-- (presenca legada). Com eva.distribuicao_franquia ligada para a empresa e o vendedor atribuido
-- sendo membro ativo e disponivel de uma unidade de franquia, o trigger nao mexe no lead: a
-- disponibilidade da franquia e a do rodizio da F8 (ativo + horario), nao a presenca legada.
-- As outras travas do caminho legado continuam: o vendedor tem de estar no funil do lead
-- (pipeline_sellers) e liberado pela Yatta Academy (academy.lead_release_allowed).
-- Fora desse caso o corpo e o de producao (20261023100300), sem mudanca.
-- SECURITY DEFINER e GRANT iguais aos da funcao existente (justificativa: le tabelas privadas
-- e grava seller_presence; so service_role executa, o trigger roda como dono). Trigger nao muda.
-- dono: Ederson. Aditiva e compensatoria; sem flag nova (usa eva.distribuicao_franquia, desligada).
-- padrao-eva: nome-livre redefine a funcao de trigger existente em producao; renomear quebraria o trigger.
begin;

CREATE OR REPLACE FUNCTION private.enforce_online_campaign_handoff()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'private'
AS $function$
declare
  v_seller_id uuid;
  v_queue_id uuid;
begin
  if new.routing_source is distinct from 'campaign_qualified_reply' then
    return new;
  end if;

  -- F50-R: vendedor da franquia atribuido pelo rodizio da F8 nao passa pela presenca legada.
  if new.assigned_seller_id is not null
     and private.eva_chips_flag(new.empresa_id, 'eva.distribuicao_franquia')
     and exists (
       select 1
       from private.eva_business_units u
       join public.commercial_team_members m
         on m.team_id = u.source_commercial_team_id and m.active
       join private.eva_franquia_membros f
         on f.business_unit_id = u.id and f.user_id = m.seller_user_id and f.disponivel
       join public.profiles p on p.id = m.seller_user_id and p.active
       where u.empresa_id = new.empresa_id and u.active and u.unit_type = 'franchise_external'
         and m.seller_user_id = new.assigned_seller_id
     )
     -- Mesmas travas do caminho legado: vendedor do funil do lead e liberado pela Academy.
     and exists (
       select 1 from public.pipeline_sellers seller
       where seller.pipeline_id = new.pipeline_id
         and seller.seller_id = new.assigned_seller_id
     )
     and academy.lead_release_allowed(new.empresa_id, new.assigned_seller_id) -- Yatta Academy
  then
    return new;
  end if;

  if new.assigned_seller_id is not null and exists (
    select 1
    from public.pipeline_sellers seller
    join public.crm_empresa_members member
      on member.empresa_id = new.empresa_id
     and member.user_id = seller.seller_id
     and member.active
    join public.commercial_team_members team_member
      on team_member.seller_user_id = seller.seller_id
     and team_member.active
    join public.commercial_teams team
      on team.id = team_member.team_id
     and team.empresa_id = new.empresa_id
     and team.active
    join public.seller_presence presence
      on presence.empresa_id = new.empresa_id
     and presence.seller_id = seller.seller_id
     and presence.status = 'online'
     and presence.last_seen_at >= now() - interval '2 minutes'
    where seller.pipeline_id = new.pipeline_id
      and seller.seller_id = new.assigned_seller_id
      and academy.lead_release_allowed(new.empresa_id, seller.seller_id) -- Yatta Academy
  ) then
    return new;
  end if;

  select seller.seller_id
  into v_seller_id
  from public.pipeline_sellers seller
  join public.crm_empresa_members member
    on member.empresa_id = new.empresa_id
   and member.user_id = seller.seller_id
   and member.active
  join public.commercial_team_members team_member
    on team_member.seller_user_id = seller.seller_id
   and team_member.active
  join public.commercial_teams team
    on team.id = team_member.team_id
   and team.empresa_id = new.empresa_id
   and team.active
  join public.seller_presence presence
    on presence.empresa_id = new.empresa_id
   and presence.seller_id = seller.seller_id
   and presence.status = 'online'
   and presence.last_seen_at >= now() - interval '2 minutes'
  join public.profiles profile
    on profile.id = seller.seller_id and profile.active
  where seller.pipeline_id = new.pipeline_id
    and academy.lead_release_allowed(new.empresa_id, seller.seller_id) -- Yatta Academy
  order by presence.last_assigned_at nulls first, seller.position, seller.seller_id
  limit 1;

  if v_seller_id is not null then
    new.assigned_seller_id := v_seller_id;
    new.lead_queue_id := null;
    new.routing_status := 'assigned';
    new.routing_due_at := null;
    update public.seller_presence
    set last_assigned_at = now(), updated_at = now()
    where empresa_id = new.empresa_id and seller_id = v_seller_id;
    return new;
  end if;

  select id into v_queue_id
  from public.crm_lead_intake_queues
  where empresa_id = new.empresa_id and is_default_inbound and active
  order by created_at
  limit 1;

  new.assigned_seller_id := null;
  new.lead_queue_id := coalesce(new.lead_queue_id, v_queue_id);
  new.routing_status := case when new.lead_queue_id is null then 'unrouted' else 'queued' end;
  new.routing_due_at := case when new.lead_queue_id is null then null else now() + interval '10 minutes' end;
  return new;
end;
$function$;

revoke all on function private.enforce_online_campaign_handoff() from public, anon, authenticated;
grant execute on function private.enforce_online_campaign_handoff() to service_role;

commit;
