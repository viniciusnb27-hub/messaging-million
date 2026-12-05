-- eva_blacklist_eva_20261031 (Trem 50): Blacklist da EVA por produto, para a tela da Diretoria.
--
-- Contrato da tela (src/lib/eva/blacklist-eva.ts, frente PF): eva_blacklist_list, _add, _remove e
-- _check. A lista é crm_contact_suppressions (a mesma que os guardas de envio já leem, por produto
-- desde 20261031241700): o que a Diretoria inclui à mão vira uma supressão com source
-- 'diretoria_blacklist' e o número guardado em private.eva_blacklist_eva_entries (só para a tela).
--   * add/remove/list recusam quem não é Diretoria/dono da empresa (private.eva_campaign_is_director),
--     no banco; check só lê e vale para membro ativo da empresa;
--   * registro sem produto vale para todos os produtos;
--   * remove só libera o que a Diretoria incluiu: o pedido do próprio contato (SAIR/LGPD) não sai
--     por aqui (blacklist_not_removable) e continua bloqueando sempre; cada remoção grava o motivo,
--     quem e quando, e um evento lgpd.blacklist.removed no eva_event_ledger.
-- Flag da tela eva.blacklist_eva nasce desligada. Nenhuma linha existente muda; nenhum envio.

begin;

-- dono: a Diretoria liga eva.blacklist_eva por empresa para mostrar a tela da Blacklist da EVA.
insert into private.eva_feature_flag_defaults (flag_key, enabled, config)
values ('eva.blacklist_eva', false, jsonb_build_object(
  'description', 'Tela da Blacklist da EVA (quem pediu para sair, por produto) na Diretoria.',
  'release', 'eva_trem_50'))
on conflict (flag_key) do nothing;

create table if not exists private.eva_blacklist_eva_entries (
  suppression_id uuid primary key references public.crm_contact_suppressions(id) on delete cascade,
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  phone text not null check (phone ~ '^[0-9]{10,15}$'),
  created_by uuid references auth.users(id) on delete set null,
  removed_at timestamptz,
  removed_by uuid references auth.users(id) on delete set null,
  remove_reason text check (remove_reason is null or char_length(remove_reason) between 4 and 160),
  created_at timestamptz not null default now()
);
alter table private.eva_blacklist_eva_entries enable row level security;
drop policy if exists eva_blacklist_eva_entries_deny on private.eva_blacklist_eva_entries;
create policy eva_blacklist_eva_entries_deny on private.eva_blacklist_eva_entries using (false);
revoke all on private.eva_blacklist_eva_entries from public, anon, authenticated;

-- Dígitos com 55 e nono dígito de celular, como o registro do opt-out (eva_record_inbound_optout_core).
create or replace function private.eva_blacklist_phone(p_phone text)
returns text
language sql
immutable
set search_path = ''
as $$
  select case
    when char_length(d) in (10, 11) then private.eva_br_mobile_ninth_digit('55' || d)
    when char_length(d) between 12 and 13 then private.eva_br_mobile_ninth_digit(d)
  end
  from (select regexp_replace(coalesce(p_phone, ''), '\D', '', 'g') as d) digits
$$;
revoke all on function private.eva_blacklist_phone(text) from public, anon, authenticated;

-- Produtos da empresa (pipelines e chips), com o nome do catálogo quando existe.
-- SECURITY DEFINER (justificativa): lê pipelines, chips e o catálogo de uma empresa só; sem GRANT.
create or replace function private.eva_blacklist_products(p_empresa uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('code', k.code,
           'name', coalesce((select p.name from public.eva_products p
                              where upper(p.code) = k.code limit 1), initcap(lower(k.code))))
           order by k.code), '[]'::jsonb)
    from (
      select distinct upper(btrim(pipeline.product_key)) as code
        from public.pipelines pipeline
       where pipeline.empresa_id = p_empresa and coalesce(btrim(pipeline.product_key), '') <> ''
      union
      select distinct upper(btrim(assignment.product_key))
        from public.device_empresa_assignments assignment
       where assignment.empresa_id = p_empresa and assignment.released_at is null
         and coalesce(btrim(assignment.product_key), '') <> ''
    ) k
$$;
revoke all on function private.eva_blacklist_products(uuid) from public, anon, authenticated, service_role;

create or replace function private.eva_blacklist_require_director(p_empresa uuid)
returns void
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if p_empresa is null
     or not private.eva_campaign_is_director(p_empresa, (select auth.uid())) then
    raise exception 'blacklist_denied' using errcode = '42501';
  end if;
end;
$$;
revoke all on function private.eva_blacklist_require_director(uuid) from public, anon, authenticated, service_role;

-- ── Lista ────────────────────────────────────────────────────────────────────────────────
-- SECURITY DEFINER (justificativa): lê supressões, o número da tela, conversas e leads da empresa
-- depois de conferir a Diretoria no banco; execute só para authenticated.
create or replace function public.eva_blacklist_list(
  p_empresa uuid, p_product text default null, p_search text default null, p_limit integer default 200
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_product text := nullif(upper(btrim(coalesce(p_product, ''))), '');
  v_search text := nullif(regexp_replace(coalesce(p_search, ''), '\D', '', 'g'), '');
  v_items jsonb;
begin
  perform private.eva_blacklist_require_director(p_empresa);
  if v_product = '__ALL__' then v_product := null; end if;
  select coalesce(jsonb_agg(item order by item ->> 'created_at' desc), '[]'::jsonb) into v_items
    from (
      select jsonb_build_object(
          'id', s.id,
          'phone', coalesce(entry.phone, conversation_phone.phone, lead_phone.phone,
                            'sem número (' || left(s.destination_hash, 8) || ')'),
          'product_code', s.product_key,
          'reason', s.reason,
          'source', s.source,
          'created_at', s.created_at,
          'created_by_name', creator.name,
          'removable', entry.suppression_id is not null and s.source = 'diretoria_blacklist') as item
        from public.crm_contact_suppressions s
        left join private.eva_blacklist_eva_entries entry on entry.suppression_id = s.id
        left join public.profiles creator on creator.id = entry.created_by
        left join lateral (
          select regexp_replace(conversation.contact_number, '\D', '', 'g') as phone
            from public.crm_contact_optout_audit audit
            join public.conversations conversation on conversation.id = audit.conversation_id
           where audit.empresa_id = s.empresa_id and audit.destination_hash = s.destination_hash
           order by audit.created_at desc limit 1) conversation_phone on true
        left join lateral (
          select regexp_replace(lead.contact_number, '\D', '', 'g') as phone
            from public.crm_leads lead
           where lead.id = s.lead_id and lead.empresa_id = s.empresa_id) lead_phone on true
       where s.empresa_id = p_empresa and s.active and s.channel in ('all', 'whatsapp')
         and (v_product is null or s.product_key is null or upper(s.product_key) = v_product)
         and (v_search is null
           or coalesce(entry.phone, conversation_phone.phone, lead_phone.phone, '') like '%' || v_search || '%')
       order by s.created_at desc
       limit greatest(1, least(coalesce(p_limit, 200), 500))
    ) rows;
  return jsonb_build_object('items', v_items, 'products', private.eva_blacklist_products(p_empresa));
end;
$$;
revoke all on function public.eva_blacklist_list(uuid, text, text, integer)
  from public, anon, authenticated, service_role;
grant execute on function public.eva_blacklist_list(uuid, text, text, integer) to authenticated;

-- ── Incluir ──────────────────────────────────────────────────────────────────────────────
-- SECURITY DEFINER (justificativa): grava a supressão e o número da tela depois de conferir a
-- Diretoria no banco; execute só para authenticated.
create or replace function public.eva_blacklist_add(
  p_empresa uuid, p_phone text, p_product text default null, p_reason text default null
)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_phone text := private.eva_blacklist_phone(p_phone);
  v_product text := nullif(upper(btrim(coalesce(p_product, ''))), '');
  v_reason text := btrim(coalesce(p_reason, ''));
  v_hash text;
  v_lead uuid;
  v_id uuid;
begin
  perform private.eva_blacklist_require_director(p_empresa);
  if v_product = '__ALL__' then v_product := null; end if;
  if v_phone is null or char_length(v_phone) not between 12 and 13 then
    raise exception 'blacklist_phone_invalid' using errcode = '22023';
  end if;
  if char_length(v_reason) not between 4 and 160 then
    raise exception 'blacklist_reason_invalid' using errcode = '22023';
  end if;
  if v_product is not null and not exists (
    select 1 from jsonb_array_elements(private.eva_blacklist_products(p_empresa)) product
     where product ->> 'code' = v_product) then
    raise exception 'blacklist_product_invalid' using errcode = '22023';
  end if;
  v_hash := encode(extensions.digest(v_phone, 'sha256'), 'hex');
  perform pg_advisory_xact_lock(hashtextextended(p_empresa::text || ':' || v_hash, 0));
  -- Já bloqueado para este produto (ou para todos): devolve o registro que já vale.
  select s.id into v_id from public.crm_contact_suppressions s
   where s.empresa_id = p_empresa and s.active and s.channel in ('all', 'whatsapp')
     and s.destination_hash = v_hash
     and (s.product_key is null or upper(s.product_key) is not distinct from v_product)
   order by (s.product_key is null) desc limit 1;
  if v_id is not null then
    return jsonb_build_object('id', v_id, 'created', false);
  end if;
  -- Incluído e liberado antes pela Diretoria: reativa o mesmo registro (os índices únicos de
  -- supressão não aceitam duas linhas inativas iguais).
  select s.id into v_id from public.crm_contact_suppressions s
    join private.eva_blacklist_eva_entries entry on entry.suppression_id = s.id
   where s.empresa_id = p_empresa and not s.active and s.source = 'diretoria_blacklist'
     and s.destination_hash = v_hash and upper(s.product_key) is not distinct from v_product
   order by s.created_at desc limit 1;
  if v_id is not null then
    update public.crm_contact_suppressions
       set active = true, lifted_at = null, reason = left(v_reason, 160)
     where id = v_id;
    update private.eva_blacklist_eva_entries
       set removed_at = null, removed_by = null, remove_reason = null, created_by = (select auth.uid())
     where suppression_id = v_id;
    return jsonb_build_object('id', v_id, 'created', true);
  end if;
  select identity.lead_id into v_lead from public.crm_lead_identities identity
   where identity.empresa_id = p_empresa and identity.kind in ('phone', 'phone_br')
     and identity.canonical_value = any (private.eva_phone_variants(v_phone))
   order by identity.last_seen_at desc nulls last limit 1;
  insert into public.crm_contact_suppressions
    (empresa_id, lead_id, channel, reason, source, active, destination_hash, product_key)
  values (p_empresa, v_lead, 'whatsapp', left(v_reason, 160), 'diretoria_blacklist', true, v_hash, v_product)
  returning id into v_id;
  insert into private.eva_blacklist_eva_entries (suppression_id, empresa_id, phone, created_by)
  values (v_id, p_empresa, v_phone, (select auth.uid()));
  return jsonb_build_object('id', v_id, 'created', true);
end;
$$;
revoke all on function public.eva_blacklist_add(uuid, text, text, text)
  from public, anon, authenticated, service_role;
grant execute on function public.eva_blacklist_add(uuid, text, text, text) to authenticated;

-- ── Liberar (só o que a Diretoria incluiu) ───────────────────────────────────────────────
-- SECURITY DEFINER (justificativa): desativa a supressão e grava o registro LGPD depois de
-- conferir a Diretoria no banco; execute só para authenticated.
create or replace function public.eva_blacklist_remove(p_empresa uuid, p_id uuid, p_reason text)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_reason text := btrim(coalesce(p_reason, ''));
  v_suppression public.crm_contact_suppressions;
begin
  perform private.eva_blacklist_require_director(p_empresa);
  if char_length(v_reason) not between 4 and 160 then
    raise exception 'blacklist_reason_invalid' using errcode = '22023';
  end if;
  select * into v_suppression from public.crm_contact_suppressions s
   where s.id = p_id and s.empresa_id = p_empresa
   for update;
  if not found then
    raise exception 'blacklist_not_found' using errcode = '22023';
  end if;
  -- O pedido do próprio contato (SAIR, API, e-mail) nunca sai por aqui.
  if v_suppression.source is distinct from 'diretoria_blacklist' or not exists (
    select 1 from private.eva_blacklist_eva_entries entry where entry.suppression_id = p_id) then
    raise exception 'blacklist_not_removable' using errcode = '42501';
  end if;
  if not v_suppression.active then
    return jsonb_build_object('id', p_id, 'removed', false);
  end if;
  update public.crm_contact_suppressions set active = false, lifted_at = now() where id = p_id;
  update private.eva_blacklist_eva_entries
     set removed_at = now(), removed_by = (select auth.uid()), remove_reason = left(v_reason, 160)
   where suppression_id = p_id;
  insert into public.eva_event_ledger (empresa_id, aggregate_type, aggregate_id, event_type, payload, actor_user_id)
  values (p_empresa, 'lgpd.blacklist', p_id, 'lgpd.blacklist.removed',
    jsonb_build_object('productKey', v_suppression.product_key, 'reason', left(v_reason, 160),
      'destinationHash', v_suppression.destination_hash, 'externalEffects', false),
    (select auth.uid()));
  return jsonb_build_object('id', p_id, 'removed', true);
end;
$$;
revoke all on function public.eva_blacklist_remove(uuid, uuid, text)
  from public, anon, authenticated, service_role;
grant execute on function public.eva_blacklist_remove(uuid, uuid, text) to authenticated;

-- ── Selo da ficha do contato ─────────────────────────────────────────────────────────────
-- SECURITY DEFINER (justificativa): lê supressões da empresa para quem é membro ativo dela;
-- devolve só se está bloqueado e em quais produtos; execute só para authenticated.
create or replace function public.eva_blacklist_check(p_empresa uuid, p_phone text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_phone text := private.eva_blacklist_phone(p_phone);
  v_products jsonb;
begin
  if p_empresa is null or not exists (
    select 1 from public.crm_empresa_members member
     where member.empresa_id = p_empresa and member.user_id = (select auth.uid()) and member.active) then
    raise exception 'blacklist_denied' using errcode = '42501';
  end if;
  if v_phone is null then
    return jsonb_build_object('blocked', false, 'products', '[]'::jsonb);
  end if;
  select coalesce(jsonb_agg(distinct coalesce(s.product_key, '__all__')), '[]'::jsonb) into v_products
    from public.crm_contact_suppressions s
   where s.empresa_id = p_empresa and s.active and s.channel in ('all', 'whatsapp')
     and s.destination_hash = encode(extensions.digest(v_phone, 'sha256'), 'hex');
  return jsonb_build_object('blocked', jsonb_array_length(v_products) > 0, 'products', v_products);
end;
$$;
revoke all on function public.eva_blacklist_check(uuid, text)
  from public, anon, authenticated, service_role;
grant execute on function public.eva_blacklist_check(uuid, text) to authenticated;

notify pgrst, 'reload schema';
commit;
