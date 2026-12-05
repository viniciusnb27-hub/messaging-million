-- WhatsApp: mensagem que chega sem agente não some em silêncio.
--
-- Quando o webhook não acha agente para a mensagem (chip sem agente receptivo
-- ativo, agente apagado ou inativo), ele respondia "No active agent" e descartava
-- a mensagem: nada no Inbox, ninguém sabia. Agora ela vai para a fila que já
-- existe para mensagens sem rota (public.inbound_routing_conflicts), com o motivo,
-- e o Inbox mostra "Sem atendente" para uma pessoa resolver.
--
-- Não cria conversa nem mexe em conversations ou no roteamento dos chips.
-- Colunas novas são aditivas; aplicar não lê nem grava dados.
begin;

alter table public.inbound_routing_conflicts
  add column if not exists reason text not null default 'routing_conflict',
  add column if not exists resolved_by uuid references auth.users(id) on delete set null,
  add column if not exists resolved_at timestamptz;

do $$
begin
  if not exists (select 1 from pg_constraint
    where conname = 'inbound_routing_conflicts_reason_check'
      and conrelid = 'public.inbound_routing_conflicts'::regclass) then
    alter table public.inbound_routing_conflicts
      add constraint inbound_routing_conflicts_reason_check
      check (reason in ('routing_conflict', 'no_route_agent', 'missing_agent', 'inactive_agent'));
  end if;
end $$;

create index if not exists inbound_routing_conflicts_device_unresolved_idx
  on public.inbound_routing_conflicts (device_id, created_at desc)
  where status = 'unresolved';

-- Gravação pelo webhook (service_role). Reenvio do mesmo evento não duplica.
create or replace function public.eva_inbound_unrouted_record(
  p_device_id uuid, p_external_message_id text, p_instance_name text,
  p_contact_number text, p_contact_name text, p_content text,
  p_media_url text, p_media_type public.media_type, p_reason text
) returns uuid language plpgsql security definer set search_path = pg_catalog, public as $$
declare v_id uuid;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'service_role_required' using errcode = '42501';
  end if;
  if p_device_id is null or nullif(btrim(coalesce(p_external_message_id, '')), '') is null
    or nullif(btrim(coalesce(p_contact_number, '')), '') is null
    or p_reason not in ('no_route_agent', 'missing_agent', 'inactive_agent') then
    raise exception 'inbound_unrouted_invalid_request' using errcode = '22023';
  end if;
  insert into public.inbound_routing_conflicts(device_id, external_message_id, instance_name,
    contact_number, contact_name, content, media_url, media_type, reason)
  values (p_device_id, p_external_message_id, p_instance_name, p_contact_number,
    p_contact_name, p_content, p_media_url, p_media_type, p_reason)
  on conflict (device_id, external_message_id) do update set updated_at = now()
  returning id into v_id;
  return v_id;
end $$;
revoke all on function public.eva_inbound_unrouted_record(uuid, text, text, text, text, text, text, public.media_type, text)
  from public, anon, authenticated;
grant execute on function public.eva_inbound_unrouted_record(uuid, text, text, text, text, text, text, public.media_type, text)
  to service_role;

-- Quem vê o chip no Inbox marca a mensagem como atendida ou descartada.
-- SECURITY DEFINER porque authenticated só tem SELECT na tabela (sem UPDATE
-- direto). A função confere o acesso ao chip com a mesma regra da policy de
-- leitura (private.user_can_access_device) e só muda o estado da linha.
create or replace function public.eva_inbound_unrouted_resolve(p_id uuid, p_status text)
returns public.inbound_routing_conflicts
language plpgsql security definer set search_path = pg_catalog, public, private as $$
declare v_actor uuid := auth.uid(); v_row public.inbound_routing_conflicts;
begin
  if v_actor is null then
    raise exception 'authentication_required' using errcode = '42501';
  end if;
  if p_id is null or p_status not in ('resolved', 'discarded') then
    raise exception 'inbound_unrouted_invalid_request' using errcode = '22023';
  end if;
  select * into v_row from public.inbound_routing_conflicts where id = p_id for update;
  if not found or not coalesce(private.user_can_access_device(v_actor, v_row.device_id), false) then
    raise exception 'inbound_unrouted_not_found' using errcode = '42501';
  end if;
  if v_row.status <> 'unresolved' then
    return v_row;
  end if;
  update public.inbound_routing_conflicts
     set status = p_status, resolved_by = v_actor, resolved_at = now(), updated_at = now()
   where id = p_id
  returning * into v_row;
  return v_row;
end $$;
revoke all on function public.eva_inbound_unrouted_resolve(uuid, text) from public, anon;
grant execute on function public.eva_inbound_unrouted_resolve(uuid, text) to authenticated;

commit;
