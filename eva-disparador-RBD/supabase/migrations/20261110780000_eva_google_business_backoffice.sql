-- MobiPedidos x Google Business Profile: portal C-Level (Integrações). Depende de 20261110760000/770000.
-- A Diretoria (admin ou c_level, a mesma trava de toda a gestão MobiPedidos) vê e opera qualquer loja:
-- conexão, horário e feriado, avaliações e respostas. Cada função aqui só confere a trava e delega à função
-- do lojista em pedidos.*, que já isola por loja e respeita a flag mobipedidos.google_business (desligada).
-- A Diretoria só LÊ (stores, overview, avaliações). Escrever (conectar, ajustes, feriados, responder) exige ser dono
-- ou admin da loja: as funções de escrita abaixo não têm a trava de backoffice e delegam à função da loja, que confere o papel.
-- Nenhuma função devolve token. Nenhum agendamento.
--
-- Rollback: drop das funções public.eva_mobipedidos_google_*.
-- SECURITY DEFINER (justificativa): confere a trava do C-Level e chama as funções privadas do módulo; EXECUTE só para authenticated, com a trava dentro.
begin;

create or replace function public.eva_mobipedidos_google_stores(p_limit integer default 100)
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
begin
  perform pedidos_private.mobipedidos_backoffice_require();
  return jsonb_build_object(
    'flag_enabled', pedidos_private.mobipedidos_google_flag_enabled(),
    'stores', coalesce((
      select jsonb_agg(row_to_json(t)::jsonb order by t.name)
      from (
        select r.id as restaurant_id, r.name, r.slug,
               coalesce(c.status, 'disconnected') as status,
               coalesce(c.enabled, false) as enabled,
               c.last_sync_at, c.last_sync_status, c.last_error_code,
               (select count(*) from pedidos.store_reviews rv
                 where rv.restaurant_id = r.id and rv.source = 'google'
                   and rv.reply_status in ('none', 'failed')) as unanswered_reviews
        from pedidos.restaurants r
        left join pedidos.google_business_connections c on c.restaurant_id = r.id
        where r.is_active
        order by r.name
        limit greatest(1, least(coalesce(p_limit, 100), 500))
      ) t), '[]'::jsonb));
end;
$$;

create or replace function public.eva_mobipedidos_google_overview(p_restaurant_id uuid)
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
begin
  perform pedidos_private.mobipedidos_backoffice_require();
  return pedidos.mobipedidos_google_overview(p_restaurant_id);
end;
$$;

create or replace function public.eva_mobipedidos_google_update_settings(p_restaurant_id uuid, p_settings jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
begin
  return pedidos.mobipedidos_google_update_settings(p_restaurant_id, p_settings);
end;
$$;

create or replace function public.eva_mobipedidos_google_connect_begin(p_restaurant_id uuid, p_state_hash text)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
begin
  return pedidos.mobipedidos_google_connect_begin(p_restaurant_id, p_state_hash);
end;
$$;

create or replace function public.eva_mobipedidos_google_disconnect(p_restaurant_id uuid)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
begin
  return pedidos.mobipedidos_google_disconnect(p_restaurant_id);
end;
$$;

create or replace function public.eva_mobipedidos_google_set_special_day(
  p_restaurant_id uuid, p_day date, p_closed boolean, p_opens time, p_closes time, p_label text
) returns jsonb
language plpgsql security definer set search_path = ''
as $$
begin
  return pedidos.mobipedidos_google_set_special_day(p_restaurant_id, p_day, p_closed, p_opens, p_closes, p_label);
end;
$$;

create or replace function public.eva_mobipedidos_google_delete_special_day(p_restaurant_id uuid, p_day date)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
begin
  return pedidos.mobipedidos_google_delete_special_day(p_restaurant_id, p_day);
end;
$$;

create or replace function public.eva_mobipedidos_google_list_reviews(
  p_restaurant_id uuid, p_filter text default 'all', p_limit integer default 50, p_source text default null
) returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
begin
  perform pedidos_private.mobipedidos_backoffice_require();
  return pedidos.mobipedidos_google_list_reviews(p_restaurant_id, p_filter, p_limit, p_source);
end;
$$;

create or replace function public.eva_mobipedidos_google_queue_reply(p_review_id uuid, p_text text)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
begin
  return pedidos.mobipedidos_google_queue_reply(p_review_id, p_text);
end;
$$;

revoke all on function public.eva_mobipedidos_google_stores(integer) from public, anon, authenticated, service_role;
revoke all on function public.eva_mobipedidos_google_overview(uuid) from public, anon, authenticated, service_role;
revoke all on function public.eva_mobipedidos_google_update_settings(uuid, jsonb) from public, anon, authenticated, service_role;
revoke all on function public.eva_mobipedidos_google_connect_begin(uuid, text) from public, anon, authenticated, service_role;
revoke all on function public.eva_mobipedidos_google_disconnect(uuid) from public, anon, authenticated, service_role;
revoke all on function public.eva_mobipedidos_google_set_special_day(uuid, date, boolean, time, time, text) from public, anon, authenticated, service_role;
revoke all on function public.eva_mobipedidos_google_delete_special_day(uuid, date) from public, anon, authenticated, service_role;
revoke all on function public.eva_mobipedidos_google_list_reviews(uuid, text, integer, text) from public, anon, authenticated, service_role;
revoke all on function public.eva_mobipedidos_google_queue_reply(uuid, text) from public, anon, authenticated, service_role;
grant execute on function public.eva_mobipedidos_google_stores(integer) to authenticated;
grant execute on function public.eva_mobipedidos_google_overview(uuid) to authenticated;
grant execute on function public.eva_mobipedidos_google_update_settings(uuid, jsonb) to authenticated;
grant execute on function public.eva_mobipedidos_google_connect_begin(uuid, text) to authenticated;
grant execute on function public.eva_mobipedidos_google_disconnect(uuid) to authenticated;
grant execute on function public.eva_mobipedidos_google_set_special_day(uuid, date, boolean, time, time, text) to authenticated;
grant execute on function public.eva_mobipedidos_google_delete_special_day(uuid, date) to authenticated;
grant execute on function public.eva_mobipedidos_google_list_reviews(uuid, text, integer, text) to authenticated;
grant execute on function public.eva_mobipedidos_google_queue_reply(uuid, text) to authenticated;

commit;
