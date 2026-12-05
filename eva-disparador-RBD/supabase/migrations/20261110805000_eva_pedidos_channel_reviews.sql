-- MobiPedidos: avaliações dos canais externos (iFood Review API).
--
-- Tabela pedidos.channel_reviews (RLS por loja), resumo por conexão, sync idempotente
-- (chave = connection_id + id da avaliação) e resposta pelo outbox, com evento próprio
-- 'mobipedidos.channel.review_reply.v1' para não mexer no consumidor de pedidos.
-- Nota baixa (<= 2) só grava registro em audit_log: nenhuma mensagem externa sai daqui.
--
-- Serviço (service_role, edge pedidos-channels):
--   mobipedidos_channel_reviews_connections, mobipedidos_channel_reviews_upsert,
--   mobipedidos_channel_reviews_claim_replies, mobipedidos_channel_reviews_finish_reply
-- Lojista (authenticated): mobipedidos_channel_reviews_list, mobipedidos_channel_review_reply
--
-- Flag V11 eva.integration_mobipedidos_ifood_reviews, desligada. Exige também channels_ingest_enabled.
-- Não aplicar em produção sem o dono pedir.
--
-- Rollback: drop das funções acima, das tabelas channel_reviews e channel_review_summaries
-- e da chave de flag.
-- padrao-eva: nome-livre as funções do schema pedidos seguem o prefixo mobipedidos_ do produto.
-- SECURITY DEFINER (justificativa): escrita só por estas funções, com EXECUTE restrito e papel checado.
begin;

create table pedidos.channel_reviews (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references pedidos.tenants(id),
  restaurant_id uuid not null references pedidos.restaurants(id),
  connection_id uuid not null references pedidos.channel_connections(id),
  channel_code text not null check (channel_code in ('ifood', '99food')),
  external_review_id text not null check (length(external_review_id) between 1 and 200),
  external_order_id text check (external_order_id is null or length(external_order_id) between 1 and 200),
  rating smallint not null check (rating between 1 and 5),
  comment text check (comment is null or length(comment) <= 4000),
  reviewer_name text check (reviewer_name is null or length(reviewer_name) <= 120),
  reviewed_at timestamptz,
  reply_text text check (reply_text is null or length(reply_text) between 1 and 1000),
  reply_state text not null default 'none' check (reply_state in ('none', 'queued', 'sent', 'failed')),
  replied_at timestamptz,
  low_rating boolean generated always as (rating <= 2) stored,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (connection_id, external_review_id)
);
create index channel_reviews_restaurant_idx on pedidos.channel_reviews (restaurant_id, reviewed_at desc, id);
create index channel_reviews_tenant_idx on pedidos.channel_reviews (tenant_id);

create table pedidos.channel_review_summaries (
  connection_id uuid primary key references pedidos.channel_connections(id),
  tenant_id uuid not null references pedidos.tenants(id),
  restaurant_id uuid not null references pedidos.restaurants(id),
  average_rating numeric(3, 2) check (average_rating is null or average_rating between 0 and 5),
  total_reviews integer not null default 0 check (total_reviews >= 0),
  fetched_at timestamptz not null default now()
);
create index channel_review_summaries_restaurant_idx on pedidos.channel_review_summaries (restaurant_id);
create index channel_review_summaries_tenant_idx on pedidos.channel_review_summaries (tenant_id);

alter table pedidos.channel_reviews enable row level security;
alter table pedidos.channel_reviews force row level security;
alter table pedidos.channel_review_summaries enable row level security;
alter table pedidos.channel_review_summaries force row level security;

create policy channel_reviews_member_select on pedidos.channel_reviews for select to authenticated
  using (pedidos_private.has_restaurant_role(restaurant_id,
    array['merchant_owner','merchant_admin','manager','operator','viewer']::pedidos.membership_role[]));
create policy channel_review_summaries_member_select on pedidos.channel_review_summaries for select to authenticated
  using (pedidos_private.has_restaurant_role(restaurant_id,
    array['merchant_owner','merchant_admin','manager','operator','viewer']::pedidos.membership_role[]));

revoke all on pedidos.channel_reviews from public, anon, authenticated, service_role;
revoke all on pedidos.channel_review_summaries from public, anon, authenticated, service_role;
grant select on pedidos.channel_reviews to authenticated;
grant select on pedidos.channel_review_summaries to authenticated;

-- Flag V11 por empresa (liga e desliga pelo painel Avaliações iFood). O motor liga se alguma empresa ligar.
-- dono: Ederson (dono do MobiPedidos) liga e desliga eva.integration_mobipedidos_ifood_reviews.
insert into private.eva_feature_flag_defaults (flag_key, enabled)
values ('eva.integration_mobipedidos_ifood_reviews', false)
on conflict (flag_key) do nothing;

create or replace function pedidos_private.mobipedidos_reviews_flag_on()
returns boolean
language sql stable security definer set search_path = ''
as $$
  select coalesce(
    (select bool_or(o.enabled) from private.eva_feature_flag_overrides o
      where o.flag_key = 'eva.integration_mobipedidos_ifood_reviews'),
    (select d.enabled from private.eva_feature_flag_defaults d
      where d.flag_key = 'eva.integration_mobipedidos_ifood_reviews'),
    false);
$$;
revoke all on function pedidos_private.mobipedidos_reviews_flag_on() from public, anon, authenticated, service_role;

create index outbox_review_reply_claim_idx
  on pedidos_private.outbox_events (available_at, created_at)
  where event_type = 'mobipedidos.channel.review_reply.v1' and status in ('pending', 'retry', 'processing');

create or replace function pedidos_private.mobipedidos_channel_reviews_require_enabled()
returns void
language plpgsql stable security definer set search_path = ''
as $$
begin
  perform pedidos_private.mobipedidos_channel_require_enabled();
  if not pedidos_private.mobipedidos_reviews_flag_on() then
    raise exception 'MP-CHANNEL-503-REVIEWS_DISABLED' using errcode = 'P0001';
  end if;
end;
$$;

-- Conexões em operação para o sync de avaliações.
create or replace function pedidos.mobipedidos_channel_reviews_connections(p_channel_code text)
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
begin
  perform pedidos_private.mobipedidos_channel_reviews_require_enabled();
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'connection_id', c.id,
      'restaurant_id', c.restaurant_id,
      'channel_code', c.channel_code,
      'external_merchant_id', c.external_merchant_id,
      'status', c.status
    ) order by c.id)
    from pedidos.channel_connections c
    where c.channel_code = p_channel_code
      and c.status in ('sandbox', 'active')
      and c.external_merchant_id is not null
  ), '[]'::jsonb);
end;
$$;

-- p_reviews: [{external_review_id, external_order_id?, rating, comment?, reviewer_name?,
--              reviewed_at?, reply_text?, replied_at?}] na forma canônica.
-- p_summary: {average_rating?, total_reviews} ou null.
-- Idempotente: repetir a página não duplica nem reabre resposta já enviada.
create or replace function pedidos.mobipedidos_channel_reviews_upsert(
  p_connection_id uuid,
  p_reviews jsonb,
  p_summary jsonb default null
) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_conn pedidos.channel_connections%rowtype;
  v_item jsonb;
  v_id uuid;
  v_rating integer;
  v_replied boolean;
  v_inserted integer := 0;
  v_updated integer := 0;
  v_low integer := 0;
begin
  perform pedidos_private.mobipedidos_channel_reviews_require_enabled();
  select c.* into v_conn from pedidos.channel_connections c
  where c.id = p_connection_id and c.status in ('sandbox', 'active');
  if not found then
    raise exception 'MP-CHANNEL-404-CONNECTION' using errcode = 'P0001';
  end if;
  if p_reviews is null or jsonb_typeof(p_reviews) <> 'array' or jsonb_array_length(p_reviews) > 200 then
    raise exception 'MP-CHANNEL-400-REVIEWS' using errcode = 'P0001';
  end if;

  for v_item in select value from jsonb_array_elements(p_reviews) loop
    v_rating := (v_item ->> 'rating')::integer;
    if v_rating is null or v_rating not between 1 and 5 or coalesce(v_item ->> 'external_review_id', '') = '' then
      raise exception 'MP-CHANNEL-400-REVIEWS' using errcode = 'P0001';
    end if;
    v_replied := coalesce(v_item ->> 'reply_text', '') <> '';

    insert into pedidos.channel_reviews (
      tenant_id, restaurant_id, connection_id, channel_code, external_review_id, external_order_id,
      rating, comment, reviewer_name, reviewed_at, reply_text, reply_state, replied_at
    ) values (
      v_conn.tenant_id, v_conn.restaurant_id, v_conn.id, v_conn.channel_code,
      v_item ->> 'external_review_id', v_item ->> 'external_order_id', v_rating,
      left(v_item ->> 'comment', 4000), left(v_item ->> 'reviewer_name', 120),
      (v_item ->> 'reviewed_at')::timestamptz,
      nullif(left(v_item ->> 'reply_text', 1000), ''),
      case when v_replied then 'sent' else 'none' end,
      (v_item ->> 'replied_at')::timestamptz
    )
    on conflict (connection_id, external_review_id) do nothing
    returning id into v_id;

    if v_id is not null then
      v_inserted := v_inserted + 1;
      if v_rating <= 2 then
        v_low := v_low + 1;
        insert into pedidos_private.audit_log (
          tenant_id, restaurant_id, action, entity_type, entity_id, after_data
        ) values (
          v_conn.tenant_id, v_conn.restaurant_id, 'review.low_rating', 'channel_review', v_id,
          jsonb_build_object('rating', v_rating, 'channel', v_conn.channel_code)
        );
      end if;
    else
      -- Já existe: o canal manda nota, comentário e resposta. Resposta nossa em fila fica.
      update pedidos.channel_reviews r
      set rating = v_rating,
          comment = left(v_item ->> 'comment', 4000),
          reply_text = case when v_replied then left(v_item ->> 'reply_text', 1000) else r.reply_text end,
          reply_state = case when v_replied then 'sent' else r.reply_state end,
          replied_at = case when v_replied
            then coalesce((v_item ->> 'replied_at')::timestamptz, r.replied_at, now()) else r.replied_at end,
          updated_at = now()
      where r.connection_id = v_conn.id and r.external_review_id = v_item ->> 'external_review_id'
        and (r.rating, r.comment, r.reply_state) is distinct from
            (v_rating, left(v_item ->> 'comment', 4000),
             case when v_replied then 'sent' else r.reply_state end);
      if found then v_updated := v_updated + 1; end if;
    end if;
  end loop;

  if p_summary is not null and jsonb_typeof(p_summary) = 'object' then
    insert into pedidos.channel_review_summaries (
      connection_id, tenant_id, restaurant_id, average_rating, total_reviews, fetched_at
    ) values (
      v_conn.id, v_conn.tenant_id, v_conn.restaurant_id,
      (p_summary ->> 'average_rating')::numeric, coalesce((p_summary ->> 'total_reviews')::integer, 0), now()
    )
    on conflict (connection_id) do update
    set average_rating = excluded.average_rating, total_reviews = excluded.total_reviews, fetched_at = now();
  end if;

  return jsonb_build_object('inserted', v_inserted, 'updated', v_updated, 'low_rating', v_low);
end;
$$;

-- Lojista: lista por loja, mais recentes primeiro.
create or replace function pedidos.mobipedidos_channel_reviews_list(
  p_restaurant_id uuid,
  p_only_unanswered boolean default false,
  p_limit integer default 30
) returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
begin
  perform pedidos_private.mobipedidos_channel_member(
    p_restaurant_id, array['merchant_owner', 'merchant_admin', 'manager', 'operator', 'viewer']::pedidos.membership_role[]);
  return jsonb_build_object(
    'enabled', pedidos_private.mobipedidos_reviews_flag_on(),
    'summaries', coalesce((
      select jsonb_agg(jsonb_build_object(
        'connection_id', s.connection_id, 'average_rating', s.average_rating,
        'total_reviews', s.total_reviews, 'fetched_at', s.fetched_at))
      from pedidos.channel_review_summaries s where s.restaurant_id = p_restaurant_id
    ), '[]'::jsonb),
    'reviews', coalesce((
      select jsonb_agg(to_jsonb(x) order by x.reviewed_at desc nulls last, x.id)
      from (
        select r.id, r.channel_code, r.external_order_id, r.rating, r.comment, r.reviewer_name,
               r.reviewed_at, r.reply_text, r.reply_state, r.replied_at, r.low_rating
        from pedidos.channel_reviews r
        where r.restaurant_id = p_restaurant_id
          and (not coalesce(p_only_unanswered, false) or r.reply_state in ('none', 'failed'))
        order by r.reviewed_at desc nulls last, r.id
        limit least(greatest(coalesce(p_limit, 30), 1), 100)
      ) x
    ), '[]'::jsonb)
  );
end;
$$;

-- Lojista: responde. Vira comando no outbox; nunca chama o canal aqui.
create or replace function pedidos.mobipedidos_channel_review_reply(
  p_review_id uuid,
  p_text text
) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_review pedidos.channel_reviews%rowtype;
  v_text text := btrim(coalesce(p_text, ''));
  v_payload jsonb;
  v_merchant text;
begin
  select r.* into v_review from pedidos.channel_reviews r where r.id = p_review_id for update;
  if not found then
    raise exception 'MP-CHANNEL-403-FORBIDDEN' using errcode = 'P0001';
  end if;
  perform pedidos_private.mobipedidos_channel_member(
    v_review.restaurant_id, array['merchant_owner', 'merchant_admin', 'manager', 'operator']::pedidos.membership_role[]);
  perform pedidos_private.mobipedidos_channel_reviews_require_enabled();

  if length(v_text) not between 1 and 1000 then
    raise exception 'MP-CHANNEL-400-REPLY_TEXT' using errcode = 'P0001';
  end if;
  if v_review.reply_state in ('queued', 'sent') then
    return jsonb_build_object('review_id', v_review.id, 'reply_state', v_review.reply_state, 'duplicate', true);
  end if;

  select c.external_merchant_id into v_merchant from pedidos.channel_connections c
  where c.id = v_review.connection_id;

  update pedidos.channel_reviews
  set reply_text = v_text, reply_state = 'queued', updated_at = now()
  where id = v_review.id;

  v_payload := jsonb_build_object(
    'channel', v_review.channel_code,
    'connection_id', v_review.connection_id,
    'external_merchant_id', v_merchant,
    'review_id', v_review.id,
    'external_review_id', v_review.external_review_id,
    'text', v_text,
    'event_version', 1
  );
  insert into pedidos_private.outbox_events (
    tenant_id, restaurant_id, event_type, aggregate_type, aggregate_id, payload, payload_hash
  ) values (
    v_review.tenant_id, v_review.restaurant_id, 'mobipedidos.channel.review_reply.v1',
    'channel_review', v_review.id, v_payload, pedidos_private.mobipedidos_sha256(v_payload::text)
  );

  insert into pedidos_private.audit_log (
    tenant_id, restaurant_id, actor_user_id, action, entity_type, entity_id, after_data
  ) values (
    v_review.tenant_id, v_review.restaurant_id, pedidos_private.current_user_id(),
    'review.reply.request', 'channel_review', v_review.id, jsonb_build_object('length', length(v_text))
  );
  return jsonb_build_object('review_id', v_review.id, 'reply_state', 'queued', 'duplicate', false);
end;
$$;

create or replace function pedidos.mobipedidos_channel_reviews_claim_replies(
  p_limit integer default 20,
  p_lease_seconds integer default 60
) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_rows jsonb;
begin
  perform pedidos_private.mobipedidos_channel_reviews_require_enabled();
  with picked as (
    select e.id
    from pedidos_private.outbox_events e
    where e.event_type = 'mobipedidos.channel.review_reply.v1'
      and e.status in ('pending', 'retry', 'processing')
      and e.available_at <= now()
    order by e.created_at, e.id
    limit least(greatest(coalesce(p_limit, 20), 1), 100)
    for update skip locked
  ), claimed as (
    update pedidos_private.outbox_events e
    set status = 'processing', attempts = e.attempts + 1,
        available_at = now() + make_interval(secs => greatest(coalesce(p_lease_seconds, 60), 5))
    from picked where e.id = picked.id
    returning e.*
  )
  select coalesce(jsonb_agg(jsonb_build_object(
    'outbox_id', c.id, 'attempts', c.attempts, 'payload', c.payload
  ) order by c.created_at, c.id), '[]'::jsonb) into v_rows
  from claimed c;
  return v_rows;
end;
$$;

create or replace function pedidos.mobipedidos_channel_reviews_finish_reply(
  p_outbox_id uuid,
  p_ok boolean,
  p_retryable boolean default true,
  p_error text default null
) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_row pedidos_private.outbox_events%rowtype;
  v_status pedidos.outbox_status;
begin
  select e.* into v_row from pedidos_private.outbox_events e
  where e.id = p_outbox_id and e.event_type = 'mobipedidos.channel.review_reply.v1'
  for update;
  if not found then
    raise exception 'MP-CHANNEL-404-OUTBOX' using errcode = 'P0001';
  end if;
  v_status := case
    when p_ok then 'delivered'
    when p_retryable and v_row.attempts < 8 then 'retry'
    else 'dead_letter'
  end;
  update pedidos_private.outbox_events
  set status = v_status, last_error = left(p_error, 500),
      delivered_at = case when p_ok then now() end,
      available_at = case when v_status = 'retry'
        then now() + make_interval(secs => pedidos_private.mobipedidos_channel_backoff(v_row.attempts))
        else available_at end
  where id = p_outbox_id;

  if p_ok then
    update pedidos.channel_reviews set reply_state = 'sent', replied_at = now(), updated_at = now()
    where id = v_row.aggregate_id;
  elsif v_status = 'dead_letter' then
    update pedidos.channel_reviews set reply_state = 'failed', updated_at = now()
    where id = v_row.aggregate_id;
  end if;
  return jsonb_build_object('status', v_status);
end;
$$;

revoke all on function pedidos_private.mobipedidos_channel_reviews_require_enabled() from public, anon, authenticated, service_role;
revoke all on function pedidos.mobipedidos_channel_reviews_connections(text) from public, anon, authenticated, service_role;
revoke all on function pedidos.mobipedidos_channel_reviews_upsert(uuid, jsonb, jsonb) from public, anon, authenticated, service_role;
revoke all on function pedidos.mobipedidos_channel_reviews_claim_replies(integer, integer) from public, anon, authenticated, service_role;
revoke all on function pedidos.mobipedidos_channel_reviews_finish_reply(uuid, boolean, boolean, text) from public, anon, authenticated, service_role;
revoke all on function pedidos.mobipedidos_channel_reviews_list(uuid, boolean, integer) from public, anon, authenticated, service_role;
revoke all on function pedidos.mobipedidos_channel_review_reply(uuid, text) from public, anon, authenticated, service_role;

grant execute on function pedidos.mobipedidos_channel_reviews_connections(text) to service_role;
grant execute on function pedidos.mobipedidos_channel_reviews_upsert(uuid, jsonb, jsonb) to service_role;
grant execute on function pedidos.mobipedidos_channel_reviews_claim_replies(integer, integer) to service_role;
grant execute on function pedidos.mobipedidos_channel_reviews_finish_reply(uuid, boolean, boolean, text) to service_role;
grant execute on function pedidos.mobipedidos_channel_reviews_list(uuid, boolean, integer) to authenticated;
grant execute on function pedidos.mobipedidos_channel_review_reply(uuid, text) to authenticated;

commit;
