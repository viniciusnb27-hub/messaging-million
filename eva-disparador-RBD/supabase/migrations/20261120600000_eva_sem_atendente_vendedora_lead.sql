-- Trem Vendas MVP / F3: "Sem atendente" para a vendedora do lead.
--
-- A mensagem que chega a um chip sem agente cai em public.inbound_routing_conflicts. A leitura
-- exigia acesso ao chip (private.user_can_access_device, que vem da empresa do chip). A vendedora
-- da franquia atende pelo lead atribuído a ela, não tem acesso ao chip e recebia 0 linhas: o lead
-- dela ficava sem resposta.
--
-- Regra nova, atrás da flag eva.sem_atendente_vendedora (desligada):
--   * além de quem tem acesso ao chip, vê e resolve a mensagem o vendedor do lead: um lead da
--     MESMA empresa do chip (atribuição ativa em device_empresa_assignments), com
--     assigned_seller_id = quem pergunta e o mesmo número pelo canônico completo
--     (private.eva_whatsapp_destination_variants, nunca pelo final);
--   * só com a flag ligada na empresa do chip;
--   * a policy RESTRICTIVE da franquia (20261031241000) continua valendo por cima: a vendedora da
--     franquia só vê o lead atribuído a ela;
--   * quem tem acesso ao chip continua exatamente igual.
-- A tabela não tem conversation_id, então o vendedor é casado pelo número do lead, não por
-- private.eva_conversation_lead_seller (que pede a conversa).
--
-- Só aditiva/compensatória: uma flag, uma função nova, a policy base recriada e o corpo de
-- eva_inbound_unrouted_resolve igual a 20261023110700, salvo a checagem de autorização e o
-- search_path vazio. Não lê nem grava dados ao aplicar.
begin;

-- dono: Ederson. Liga por empresa quando a vendedora da franquia puder atender o "Sem atendente".
insert into private.eva_feature_flag_defaults(flag_key, enabled, config)
values ('eva.sem_atendente_vendedora', false, '{}'::jsonb)
on conflict (flag_key) do nothing;

-- SECURITY DEFINER (justificativa): a vendedora não lê devices/device_empresa_assignments nem as
-- flags (é justamente o acesso ao chip que ela não tem). Search_path vazio, não escreve nada, só
-- devolve boolean; EXECUTE só para authenticated (a policy roda como o usuário).
create or replace function private.eva_inbound_unrouted_lead_seller(p_device_id uuid, p_contact_number text)
returns boolean language plpgsql stable security definer set search_path = '' as $fn$
declare
  v_uid uuid := auth.uid();
  v_actor uuid;
  v_variants text[];
begin
  if v_uid is null or p_device_id is null then
    return false;
  end if;
  v_actor := coalesce(private.eva_resolve_profile_user_id(v_uid), v_uid);
  if not coalesce(private.eva_profile_is_active(v_actor), false) then
    return false;
  end if;
  begin
    v_variants := private.eva_whatsapp_destination_variants(p_contact_number);
  exception when others then
    v_variants := null;
  end;
  if v_variants is null or cardinality(v_variants) = 0 then
    return false;
  end if;
  return exists (
    select 1
      from public.device_empresa_assignments a
      join private.eva_feature_flag_defaults d on d.flag_key = 'eva.sem_atendente_vendedora'
      left join private.eva_feature_flag_overrides o
        on o.flag_key = d.flag_key and o.empresa_id = a.empresa_id
      join public.crm_leads l on l.empresa_id = a.empresa_id
     where a.device_id = p_device_id
       and a.released_at is null
       and coalesce(o.enabled, d.enabled, false)
       and l.assigned_seller_id in (v_actor, v_uid)
       and l.contact_number = any(v_variants)
  );
end $fn$;
revoke all on function private.eva_inbound_unrouted_lead_seller(uuid, text) from public, anon;
grant execute on function private.eva_inbound_unrouted_lead_seller(uuid, text) to authenticated;

drop policy if exists "Users read routing conflicts for accessible devices" on public.inbound_routing_conflicts;
create policy "Users read routing conflicts for accessible devices"
  on public.inbound_routing_conflicts
  for select to authenticated
  using (
    private.user_can_access_device((select auth.uid()), device_id)
    or private.eva_inbound_unrouted_lead_seller(device_id, contact_number)
  );

-- Quem vê a mensagem marca como atendida ou descartada.
-- SECURITY DEFINER porque authenticated só tem SELECT na tabela (sem UPDATE direto). Passa quem
-- tem acesso ao chip (igual a antes) ou o vendedor do lead, este também dentro do escopo da
-- franquia (mesma regra da policy RESTRICTIVE). Só muda o estado da linha.
create or replace function public.eva_inbound_unrouted_resolve(p_id uuid, p_status text)
returns public.inbound_routing_conflicts
language plpgsql security definer set search_path = '' as $$
declare v_actor uuid := auth.uid(); v_row public.inbound_routing_conflicts;
begin
  if v_actor is null then
    raise exception 'authentication_required' using errcode = '42501';
  end if;
  if p_id is null or p_status not in ('resolved', 'discarded') then
    raise exception 'inbound_unrouted_invalid_request' using errcode = '22023';
  end if;
  select * into v_row from public.inbound_routing_conflicts where id = p_id for update;
  if not found or not (
    coalesce(private.user_can_access_device(v_actor, v_row.device_id), false)
    or (
      coalesce(private.eva_inbound_unrouted_lead_seller(v_row.device_id, v_row.contact_number), false)
      and coalesce(private.eva_inbound_unrouted_visible(v_row.device_id, v_row.contact_number), false)
    )
  ) then
    raise exception 'inbound_unrouted_not_found' using errcode = '42501';
  end if;
  if v_row.status <> 'unresolved' then
    return v_row;
  end if;
  update public.inbound_routing_conflicts
     set status = p_status, resolved_by = v_actor, resolved_at = pg_catalog.now(), updated_at = pg_catalog.now()
   where id = p_id
  returning * into v_row;
  return v_row;
end $$;
revoke all on function public.eva_inbound_unrouted_resolve(uuid, text) from public, anon;
grant execute on function public.eva_inbound_unrouted_resolve(uuid, text) to authenticated;

commit;
