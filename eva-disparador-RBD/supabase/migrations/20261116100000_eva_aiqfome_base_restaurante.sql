-- Ponte Aiqfome -> público de campanha, segmento Restaurante (pedido do dono, 09/11/2026).
-- Leva os celulares públicos das lojas do Aiqfome (private.aiqfome_catalog_store_contacts, só kind
-- MOBILE) para os contatos de uma campanha em rascunho, com segmento 'restaurante', por UF e cidade.
-- Mesmas regras do importador da Base (20261028300000): sem repetir telefone nem CNPJ, sem descadastrado,
-- sem cliente, sem quem já recebeu ou está em outra campanha. A origem 'aiqfome' fica em custom_vars
-- (origem, fonte_base) e no registro do lote, para a LGPD. Não marca "ofertado" (nenhum evento de
-- jornada é criado), não envia mensagem, não chama provedor.
-- Atrás da flag eva.aiqfome_base_restaurante, DESLIGADA por padrão (o dono liga depois da revisão).
-- dono: C-Level (dono da Eva) liga e desliga a flag eva.aiqfome_base_restaurante.
begin;

insert into private.eva_feature_flag_defaults(flag_key, enabled, config)
values ('eva.aiqfome_base_restaurante', false, '{}'::jsonb)
on conflict (flag_key) do nothing;

-- O registro do lote passa a aceitar a nova origem (sem telefone, só contagens por motivo).
alter table private.eva_campaign_audience_imports
  drop constraint if exists eva_campaign_audience_imports_source_check;
alter table private.eva_campaign_audience_imports
  add constraint eva_campaign_audience_imports_source_check
  check (source in ('cofre_receita_mei', 'aiqfome_catalog'));

create index if not exists blast_contacts_aiqfome_phone_idx
  on public.blast_contacts (campaign_id, phone) where source_system = 'aiqfome';

-- SECURITY DEFINER (justificativa): lê private.aiqfome_catalog_store_contacts (sem USAGE para o
-- chamador) e grava contatos da campanha. Só a Diretoria da empresa da campanha (42501), flag ligada
-- (55000), search_path vazio com tudo qualificado, GRANT apenas a authenticated, até 200 contatos por chamada.
-- p_filters: {"uf":"PR","cidade":"Maringá","limit":200}; sem uf nem cidade o lote recusa (22023).
create or replace function public.eva_aiqfome_base_restaurante_import(
  p_campaign_id uuid, p_batch_key text, p_filters jsonb
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_actor uuid := auth.uid();
  v_campaign public.blast_campaigns;
  v_key text := btrim(coalesce(p_batch_key, ''));
  v_filters jsonb := coalesce(p_filters, '{}'::jsonb);
  v_uf text;
  v_city text;
  v_limit integer;
  v_prev private.eva_campaign_audience_imports;
  v_enabled boolean := false;
  v_segment_open boolean;
  v_total integer;
  v_room integer;
  v_received integer;
  v_inserted integer := 0;
  v_ex jsonb;
  v_lead record;
  v_status text;
begin
  if char_length(v_key) not between 8 and 128
     or jsonb_typeof(v_filters) <> 'object' or pg_column_size(v_filters) > 2000 then
    raise exception 'campaign_audience_invalid_request' using errcode = '22023';
  end if;
  v_uf := nullif(upper(btrim(coalesce(v_filters ->> 'uf', ''))), '');
  v_city := nullif(lower(btrim(coalesce(v_filters ->> 'cidade', ''))), '');
  v_limit := least(greatest(coalesce(nullif(v_filters ->> 'limit', '')::integer, 200), 1), 200);
  if (v_uf is null and v_city is null) or (v_uf is not null and v_uf !~ '^[A-Z]{2}$')
     or (v_city is not null and char_length(v_city) > 120) then
    raise exception 'campaign_audience_invalid_request' using errcode = '22023';
  end if;

  select * into v_campaign from public.blast_campaigns where id = p_campaign_id for update;
  if v_campaign.id is null then
    raise exception 'campaign_audience_not_found' using errcode = 'P0002';
  end if;
  if not private.eva_campaign_is_director(v_campaign.empresa_id, v_actor) then
    raise exception 'campaign_audience_director_required' using errcode = '42501';
  end if;

  select coalesce(o.enabled, d.enabled, false) into v_enabled
    from private.eva_feature_flag_defaults d
    left join private.eva_feature_flag_overrides o
      on o.flag_key = d.flag_key and o.empresa_id = v_campaign.empresa_id
   where d.flag_key = 'eva.aiqfome_base_restaurante';
  if not coalesce(v_enabled, false) then
    raise exception 'aiqfome_base_restaurante_flag_off' using errcode = '55000';
  end if;

  -- Rascunho (pending), ou campanha por segmentos com o segmento Restaurante parado (idle). Campanha
  -- running/paused sem esse segmento, ou com ele em execução, recusa: o contato sairia no disparo em andamento.
  v_segment_open := coalesce((
      select s.status = 'idle' from public.blast_campaign_segments s
       where s.campaign_id = p_campaign_id and s.segmento = 'restaurante'), false);
  if v_campaign.archived_at is not null
     or (v_campaign.status::text <> 'pending' and not v_segment_open) then
    raise exception 'campaign_audience_not_draft' using errcode = '55000';
  end if;
  if not v_segment_open and exists (select 1 from public.blast_contacts where campaign_id = p_campaign_id
              and status::text <> 'pending') then
    raise exception 'campaign_audience_already_sent' using errcode = '55000';
  end if;

  select * into v_prev from private.eva_campaign_audience_imports
   where campaign_id = p_campaign_id and batch_key = v_key;
  if v_prev.id is not null then
    return jsonb_build_object('campaignId', p_campaign_id, 'batchKey', v_key, 'replayed', true,
      'received', v_prev.received, 'inserted', v_prev.inserted, 'excluded', v_prev.excluded,
      'total', (select count(*)::integer from public.blast_contacts where campaign_id = p_campaign_id));
  end if;

  select count(*)::integer into v_total from public.blast_contacts where campaign_id = p_campaign_id;
  v_room := greatest(5000 - v_total, 0);

  drop table if exists pg_temp.aiq_in;
  create temporary table pg_temp.aiq_in (
    ord integer, store_id uuid, name text, phone text, city text, uf text, cnpj text,
    hash text, reason text
  ) on commit drop;

  -- Um celular por loja (o primeiro MOBILE), da loja com contato observado há mais tempo para a mais recente.
  insert into pg_temp.aiq_in (ord, store_id, name, phone, city, uf, cnpj)
  select row_number() over (order by s.last_observed_at desc, s.id)::integer,
         s.id, left(btrim(s.display_name), 120),
         private.eva_import_mobile(first_phone.e164),
         left(btrim(c.display_name), 80),
         substring(s.source_url from 'aiqfome[.]com/([A-Z]{2})/'),
         case when regexp_replace(coalesce(ref.provenance ->> 'cnpj', ''), '\D', '', 'g') ~ '^[0-9]{14}$'
              then regexp_replace(ref.provenance ->> 'cnpj', '\D', '', 'g') end
    from private.aiqfome_catalog_store_contacts k
    join private.aiqfome_catalog_stores s on s.id = k.store_id
    join private.aiqfome_catalog_cities c on c.id = s.city_id
    cross join lateral (
      select p.value ->> 'e164' as e164
        from jsonb_array_elements(k.phones) with ordinality p(value, n)
       where p.value ->> 'kind' = 'MOBILE'
       order by p.n limit 1) first_phone
    left join private.aiqfome_base_references ref
      on ref.status = 'CONFIRMED' and ref.source_url = s.source_url
   where (v_uf is null or substring(s.source_url from 'aiqfome[.]com/([A-Z]{2})/') = v_uf)
     and (v_city is null or lower(c.display_name) = v_city or c.source_key = v_city)
   limit 5000;
  update pg_temp.aiq_in set hash = encode(extensions.digest(phone, 'sha256'), 'hex') where phone is not null;
  select count(*)::integer into v_received from pg_temp.aiq_in;

  -- Motivos, do mais para o menos decisivo (cada linha recebe um só).
  update pg_temp.aiq_in set reason = 'celular_invalido' where phone is null;
  update pg_temp.aiq_in m set reason = 'repetido_no_lote'
   where m.reason is null and exists (
     select 1 from pg_temp.aiq_in o where o.ord < m.ord and o.reason is null
       and (o.phone = m.phone or (o.cnpj is not null and o.cnpj = m.cnpj)));
  -- Já na base: telefone ou CNPJ já é contato desta campanha (as outras campanhas vêm abaixo).
  update pg_temp.aiq_in m set reason = 'ja_na_campanha'
   where m.reason is null and exists (
     select 1 from public.blast_contacts c where c.campaign_id = p_campaign_id
       and (regexp_replace(c.phone, '\D', '', 'g') = m.phone
            or (m.cnpj is not null and c.source_cnpj_digits = m.cnpj)));
  update pg_temp.aiq_in m set reason = 'opt_out'
   where m.reason is null and (
     exists (select 1 from public.crm_contact_suppressions s
              where s.empresa_id = v_campaign.empresa_id and s.active and s.channel in ('all', 'whatsapp')
                and (s.destination_hash = m.hash or (m.cnpj is not null and s.cnpj_digits = m.cnpj)
                     or exists (select 1 from public.crm_lead_identities i
                                 where i.empresa_id = v_campaign.empresa_id and i.lead_id = s.lead_id
                                   and i.kind = 'phone' and i.canonical_value in (m.phone, substr(m.phone, 3)))))
     or exists (select 1 from public.crm_lead_identities i
                  join public.crm_contact_preferences p on p.empresa_id = i.empresa_id and p.lead_id = i.lead_id
                 where i.empresa_id = v_campaign.empresa_id and i.kind = 'phone'
                   and i.canonical_value in (m.phone, substr(m.phone, 3))
                   and p.channel = 'whatsapp' and p.preference = 'opted_out')
     or (m.cnpj is not null and exists (select 1 from private.eva_customer_documents d
                  join public.crm_contact_preferences p on p.empresa_id = d.empresa_id and p.lead_id = d.lead_id
                 where d.empresa_id = v_campaign.empresa_id and d.kind = 'cnpj' and d.document = m.cnpj
                   and p.channel = 'whatsapp' and p.preference = 'opted_out'))
     or exists (select 1 from public.blacklist b
                 where b.user_id = v_campaign.user_id
                   and regexp_replace(b.phone, '\D', '', 'g') in (
                     m.phone, substr(m.phone, 3), left(m.phone, 4) || substr(m.phone, 6),
                     substr(left(m.phone, 4) || substr(m.phone, 6), 3)))
     or exists (select 1 from private.crm_global_contact_blocks g
                 where g.active and g.channel = 'whatsapp' and g.contact_key = m.hash));
  update pg_temp.aiq_in m set reason = 'ja_recebeu_ou_em_outra_campanha'
   where m.reason is null and exists (
     select 1 from public.blast_contacts c
       join public.blast_campaigns k on k.id = c.campaign_id
      where k.empresa_id = v_campaign.empresa_id and k.id <> p_campaign_id
        and (regexp_replace(c.phone, '\D', '', 'g') = m.phone
             or (m.cnpj is not null and c.source_cnpj_digits = m.cnpj))
        and (c.status::text in ('sent', 'replied', 'delivery_unknown')
             or (c.status::text in ('pending', 'processing') and k.archived_at is null
                 and k.status::text in ('pending', 'running', 'paused'))));

  -- Cliente (qualquer status que não seja OPORTUNIDADE) e cancelado: pelo telefone ou CNPJ do lead.
  for v_lead in
    -- O lead acha-se pelo telefone ou pelo CNPJ (documento do cliente em private.eva_customer_documents).
    select distinct f.ord, f.lead_id from (
      select m.ord, i.lead_id
        from pg_temp.aiq_in m
        join public.crm_lead_identities i on i.empresa_id = v_campaign.empresa_id and i.kind = 'phone'
         and i.canonical_value in (m.phone, substr(m.phone, 3))
       where m.reason is null
      union
      select m.ord, d.lead_id
        from pg_temp.aiq_in m
        join private.eva_customer_documents d on d.empresa_id = v_campaign.empresa_id
         and d.kind = 'cnpj' and d.document = m.cnpj
       where m.reason is null and m.cnpj is not null) f
  loop
    v_status := public.eva_client_status_resolve(v_campaign.empresa_id, v_lead.lead_id) ->> 'status';
    if v_status = 'CANCELADO' then
      update pg_temp.aiq_in set reason = 'cancelado' where ord = v_lead.ord and reason is null;
    elsif v_status is not null and v_status <> 'OPORTUNIDADE' then
      update pg_temp.aiq_in set reason = 'cliente' where ord = v_lead.ord and reason is null;
    end if;
  end loop;

  -- Quem passa do teto do lote ou da campanha fica de fora sem erro; entra num próximo lote.
  update pg_temp.aiq_in m set reason = 'limite_da_campanha'
   where m.reason is null and m.ord in (
     select q.ord from (select ord, row_number() over (order by ord) rn from pg_temp.aiq_in where reason is null) q
      where q.rn > least(v_limit, v_room));

  insert into public.blast_contacts (campaign_id, phone, name, custom_vars, source_system,
      source_cnpj_digits, cnpj_digits, source_person_type, destination_hash, segmento)
  select p_campaign_id, m.phone, nullif(m.name, ''),
         jsonb_strip_nulls(jsonb_build_object('origem', 'aiqfome', 'fonte_base', 'aiqfome',
           'canal', 'DISPARO_AIQFOME', 'segmento', 'restaurante',
           'cidade', nullif(m.city, ''), 'uf', nullif(m.uf, ''))),
         'aiqfome', m.cnpj, m.cnpj, 'pj', m.hash, 'restaurante'
    from pg_temp.aiq_in m where m.reason is null
  on conflict do nothing;
  get diagnostics v_inserted = row_count;

  insert into public.blast_campaign_segments (campaign_id, empresa_id, segmento, updated_by)
  values (p_campaign_id, v_campaign.empresa_id, 'restaurante', v_actor)
  on conflict (campaign_id, segmento) do nothing;

  select coalesce(jsonb_object_agg(q.reason, q.n), '{}'::jsonb) into v_ex
    from (select reason, count(*) n from pg_temp.aiq_in where reason is not null group by reason) q;

  insert into private.eva_campaign_audience_imports(empresa_id, campaign_id, batch_key, source,
      filters, received, inserted, excluded, created_by)
  values (v_campaign.empresa_id, p_campaign_id, v_key, 'aiqfome_catalog', v_filters,
      v_received, v_inserted, v_ex, v_actor);

  select count(*)::integer into v_total from public.blast_contacts where campaign_id = p_campaign_id;
  update public.blast_campaigns set total_contacts = v_total where id = p_campaign_id;

  insert into public.eva_event_ledger(empresa_id, aggregate_type, aggregate_id, event_type,
    reason_code, payload, actor_user_id)
  values (v_campaign.empresa_id, 'blast_campaign', p_campaign_id, 'CAMPAIGN_AUDIENCE_IMPORTED',
    'CAMPAIGN_AUDIENCE_IMPORT', jsonb_build_object('source', 'aiqfome_catalog',
      'batchKey', v_key, 'received', v_received, 'inserted', v_inserted, 'excluded', v_ex,
      'filters', v_filters, 'providerNetworkAttempted', false), v_actor);

  return jsonb_build_object('campaignId', p_campaign_id, 'batchKey', v_key, 'replayed', false,
    'received', v_received, 'inserted', v_inserted, 'excluded', v_ex, 'total', v_total);
end $$;
revoke all on function public.eva_aiqfome_base_restaurante_import(uuid, text, jsonb) from public, anon;
grant execute on function public.eva_aiqfome_base_restaurante_import(uuid, text, jsonb) to authenticated;

notify pgrst, 'reload schema';
commit;
