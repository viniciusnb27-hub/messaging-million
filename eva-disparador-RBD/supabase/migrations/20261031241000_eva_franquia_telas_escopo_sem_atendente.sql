-- Trem 50 / F50-J: telas da franquia (Juliana) e funil por papel.
--  1) Duas flags novas, desligadas: eva.franquia_telas_unificadas e eva.crm_funil_por_papel.
--  2) "Sem atendente" (public.inbound_routing_conflicts) no escopo da franquia: quem é SÓ da
--     franquia (supervisora/vendedor, sem papel da Yatta e sem ser C-level) só enxerga a mensagem
--     cujo número é de um lead que a EVA colocou na fila da franquia dela (fila da unidade). O que
--     é da EVA e não foi passado para a franquia não aparece, nem na lista nem na contagem.
--     O vendedor da franquia (sem supervisão) só vê o número de lead atribuído a ele. Quem não
--     tem unidade de franquia (inclui o vendedor interno da Yatta) não é restringido.
--     O número é casado pelo canônico completo (eva_whatsapp_destination_variants), nunca pelo
--     final: dois números com o mesmo final e DDD diferente não se cruzam.
-- Só aditiva: uma função e uma policy RESTRICTIVE de leitura; quem não é de franquia continua
-- vendo exatamente o que via (a policy devolve true). service_role não passa por RLS.
--
-- SECURITY DEFINER (justificativa): precisa ler private.eva_business_units, as filas e os leads
-- sem depender das policies de quem pergunta. Search_path vazio, não escreve nada, só devolve
-- boolean; EXECUTE só para authenticated (a policy roda como o usuário).
begin;

-- dono: a Diretoria liga por empresa depois de validar com a Juliana.
insert into private.eva_feature_flag_defaults(flag_key, enabled, config)
values ('eva.franquia_telas_unificadas', false, '{}'::jsonb),
  -- dono: liga quando supervisora e vendedor puderem testar o funil por papel.
  ('eva.crm_funil_por_papel', false, '{}'::jsonb)
on conflict (flag_key) do nothing;

create or replace function private.eva_inbound_unrouted_visible(p_device_id uuid, p_contact_number text)
returns boolean language plpgsql stable security definer set search_path = '' as $fn$
declare
  v_actor uuid;
  v_variants text[];
  v_unidades uuid[];
  v_supervisor boolean;
begin
  if auth.uid() is null then
    return false;
  end if;
  v_actor := private.eva_resolve_profile_user_id(auth.uid());
  -- Papel da Yatta ou C-level: não é restringido.
  if v_actor is null
    or coalesce(private.eva_is_c_level_owner(v_actor), false)
    or exists(select 1 from public.user_roles r where r.user_id = v_actor
      and r.role::text in ('admin', 'c_level', 'sales_manager')) then
    return true;
  end if;
  select coalesce(array_agg(u.id), '{}'::uuid[]),
         coalesce(bool_or(private.eva_franquia_papel(u, v_actor) = 'supervisor'), false)
    into v_unidades, v_supervisor
    from private.eva_business_units u
   where u.active and u.unit_type = 'franchise_external'
     and u.commercial_model = 'mobimedical_revenda_20261004'
     and private.eva_franquia_papel(u, v_actor) is not null;
  -- Quem não é de franquia (inclui o vendedor interno da Yatta): fica exatamente como antes;
  -- a regra de acesso ao chip (policy permissiva) basta.
  if cardinality(v_unidades) = 0 then
    return true;
  end if;
  v_supervisor := v_supervisor
    or exists(select 1 from public.user_roles r where r.user_id = v_actor
      and r.role::text in ('franchise_manager', 'supervisor'));
  -- Formas gravadas do mesmo número pelo normalizador oficial (canônico completo, com DDD).
  begin
    v_variants := private.eva_whatsapp_destination_variants(p_contact_number);
  exception when others then
    v_variants := null;
  end;
  if v_variants is null then
    return false;
  end if;
  -- Vendedor da franquia (sem papel de supervisão): só o número de lead atribuído a ele.
  if not v_supervisor then
    return exists (
      select 1 from public.crm_leads l
       where l.assigned_seller_id = v_actor
         and l.contact_number = any(v_variants)
    );
  end if;
  -- Supervisor/gestor da franquia: só número de lead da fila da unidade dele.
  return exists (
    select 1
      from private.eva_business_units u
      join public.crm_lead_intake_queues q
        on q.empresa_id = u.empresa_id and q.commercial_team_id = u.source_commercial_team_id
      join public.crm_leads l
        on l.empresa_id = q.empresa_id and coalesce(l.lead_queue_id, l.claimed_from_queue_id) = q.id
     where u.id = any(v_unidades)
       and l.contact_number = any(v_variants)
  );
end $fn$;
revoke all on function private.eva_inbound_unrouted_visible(uuid, text) from public, anon;
grant execute on function private.eva_inbound_unrouted_visible(uuid, text) to authenticated;

drop policy if exists "Franquia só vê sem atendente do próprio escopo" on public.inbound_routing_conflicts;
create policy "Franquia só vê sem atendente do próprio escopo"
  on public.inbound_routing_conflicts
  as restrictive
  for select to authenticated
  using (private.eva_inbound_unrouted_visible(device_id, contact_number));

commit;
