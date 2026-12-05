-- Escala S4 (28/10): público de MEI da Base de Leads (Receita/CNPJ) para campanhas.
--
-- A Base fica no Cofre (fora do Supabase). O servidor da Eva busca os contatos no Cofre
-- e entrega em lotes a esta RPC, que é quem decide o que entra na campanha:
--   * só Diretoria ou dono (private.eva_campaign_is_director) e só campanha pendente, sem
--     envio feito, não arquivada;
--   * só celular válido (55 + DDD + 9 + 8 dígitos), sem número repetido e sem CNPJ repetido;
--   * fora: opt-out e supressão (crm_contact_suppressions, preferência opted_out, blacklist,
--     bloqueio global do Cofre), cliente (qualquer status do eva_client_status_resolve que
--     não seja OPORTUNIDADE, inclusive CANCELADO), quem já recebeu e quem está pendente em
--     outra campanha ativa;
--   * lote de até 200 linhas e até 5000 contatos por campanha;
--   * idempotente: o mesmo batch_key devolve o resultado gravado, sem inserir de novo;
--   * origem para o ROAS: blast_campaigns.source_type = 'eva_leads_receita', source_query com
--     os filtros, contatos com source_system 'cofre_receita_mei' e CNPJ.
-- Nenhum provedor é chamado e nenhuma flag é ligada. Iniciar continua sendo só
-- eva_campaign_launch.

begin;

insert into public.eva_reason_codes(code, domain, title, risk_class) values
  ('CAMPAIGN_AUDIENCE_IMPORT', 'INTEGRATIONS', 'Público de MEI da Base de Leads importado para campanha em rascunho', 'MEDIUM')
on conflict (code) do nothing;

create table if not exists private.eva_campaign_audience_imports (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  campaign_id uuid not null references public.blast_campaigns(id) on delete cascade,
  batch_key text not null check (char_length(batch_key) between 8 and 128),
  source text not null check (source = 'cofre_receita_mei'),
  filters jsonb not null default '{}'::jsonb,
  received integer not null check (received >= 0),
  inserted integer not null check (inserted >= 0),
  excluded jsonb not null default '{}'::jsonb,
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  unique (campaign_id, batch_key)
);
alter table private.eva_campaign_audience_imports enable row level security;
create policy eva_campaign_audience_imports_no_direct_access on private.eva_campaign_audience_imports
  for all to authenticated using (false) with check (false);
revoke all on private.eva_campaign_audience_imports from public, anon, authenticated;
grant select on private.eva_campaign_audience_imports to service_role;
comment on table private.eva_campaign_audience_imports is
  'Um lote de público importado da Base de Leads: só contagens por motivo, sem telefone. Só a RPC grava.';

create unique index if not exists blast_contacts_campaign_mei_phone_key
  on public.blast_contacts (campaign_id, phone) where source_system = 'cofre_receita_mei';
create index if not exists blast_contacts_mei_cnpj_idx
  on public.blast_contacts (campaign_id, source_cnpj_digits) where source_system = 'cofre_receita_mei';

-- Celular canônico ou nulo (nunca levanta erro): 11 dígitos com 9 após o DDD, ou 13 com 55.
create or replace function private.eva_import_mobile(p_phone text)
returns text language sql immutable set search_path = pg_catalog as $$
  select case
    when d ~ '^55[1-9][0-9]9[0-9]{8}$' and substr(d, 6) !~ '^(.)\1+$' then d
    else null end
  from (select case
      when length(regexp_replace(coalesce(p_phone, ''), '\D', '', 'g')) = 11
        then '55' || regexp_replace(p_phone, '\D', '', 'g')
      else regexp_replace(coalesce(p_phone, ''), '\D', '', 'g') end as d) x;
$$;
revoke all on function private.eva_import_mobile(text) from public, anon, authenticated;

-- Porta de entrada do servidor: confirma Diretoria e estado da campanha com o token da
-- pessoa e devolve a empresa (o servidor nunca confia na empresa vinda do navegador).
-- SECURITY DEFINER (justificativa): reusa private.eva_campaign_is_director, que lê papéis e
-- vínculos que o chamador não lê. Só devolve contagens e o id da empresa.
create or replace function public.eva_campaign_audience_import_guard(p_campaign_id uuid)
returns jsonb language plpgsql stable security definer set search_path = pg_catalog, public, private as $$
declare
  v_campaign public.blast_campaigns;
  v_total integer;
begin
  select * into v_campaign from public.blast_campaigns where id = p_campaign_id;
  if v_campaign.id is null then
    raise exception 'campaign_audience_not_found' using errcode = 'P0002';
  end if;
  if not private.eva_campaign_is_director(v_campaign.empresa_id, auth.uid()) then
    raise exception 'campaign_audience_director_required' using errcode = '42501';
  end if;
  if v_campaign.archived_at is not null or v_campaign.status::text <> 'pending' then
    raise exception 'campaign_audience_not_draft' using errcode = '55000';
  end if;
  select count(*)::integer into v_total from public.blast_contacts where campaign_id = p_campaign_id;
  return jsonb_build_object('campaignId', p_campaign_id, 'empresaId', v_campaign.empresa_id,
    'total', v_total, 'maxTotal', 5000, 'maxBatch', 200);
end $$;
revoke all on function public.eva_campaign_audience_import_guard(uuid) from public, anon;
grant execute on function public.eva_campaign_audience_import_guard(uuid) to authenticated;

-- Importa um lote. SECURITY DEFINER (justificativa): lê supressão, preferências, blacklist,
-- bloqueio global e identidades de lead, que o chamador não lê, e grava contatos, o registro
-- do lote e o ledger. A autorização (Diretoria) é feita aqui dentro; o gatilho
-- eva_guard_campaign_mutation continua exigindo campaigns:manage do usuário.
create or replace function public.eva_campaign_import_leads_batch(
  p_campaign_id uuid, p_batch_key text, p_filters jsonb, p_rows jsonb
) returns jsonb language plpgsql security definer set search_path = pg_catalog, public, private, extensions as $$
declare
  v_actor uuid := auth.uid();
  v_campaign public.blast_campaigns;
  v_key text := btrim(coalesce(p_batch_key, ''));
  v_prev private.eva_campaign_audience_imports;
  v_received integer;
  v_total integer;
  v_room integer;
  v_inserted integer := 0;
  v_ex jsonb;
  v_lead record;
  v_status text;
  v_filters jsonb := coalesce(p_filters, '{}'::jsonb);
begin
  if char_length(v_key) not between 8 and 128
     or p_rows is null or jsonb_typeof(p_rows) <> 'array'
     or jsonb_typeof(v_filters) <> 'object' or pg_column_size(v_filters) > 2000 then
    raise exception 'campaign_audience_invalid_request' using errcode = '22023';
  end if;
  v_received := jsonb_array_length(p_rows);
  if v_received > 200 then
    raise exception 'campaign_audience_batch_too_large' using errcode = '22023';
  end if;

  select * into v_campaign from public.blast_campaigns where id = p_campaign_id for update;
  if v_campaign.id is null then
    raise exception 'campaign_audience_not_found' using errcode = 'P0002';
  end if;
  if not private.eva_campaign_is_director(v_campaign.empresa_id, v_actor) then
    raise exception 'campaign_audience_director_required' using errcode = '42501';
  end if;
  if v_campaign.archived_at is not null or v_campaign.status::text <> 'pending' then
    raise exception 'campaign_audience_not_draft' using errcode = '55000';
  end if;
  if exists (select 1 from public.blast_contacts where campaign_id = p_campaign_id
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

  drop table if exists pg_temp.mei_in;
  create temporary table mei_in (
    ord integer, cnpj text, name text, phone text, city text, uf text, cnae text,
    hash text, reason text
  ) on commit drop;
  insert into mei_in (ord, cnpj, name, phone, city, uf, cnae)
  select e.ord::integer,
         regexp_replace(coalesce(e.v->>'cnpj', ''), '\D', '', 'g'),
         left(btrim(coalesce(e.v->>'name', '')), 120),
         private.eva_import_mobile(e.v->>'phone'),
         left(btrim(coalesce(e.v->>'city', '')), 80), upper(left(btrim(coalesce(e.v->>'uf', '')), 2)),
         left(regexp_replace(coalesce(e.v->>'cnae', ''), '\D', '', 'g'), 10)
    from jsonb_array_elements(p_rows) with ordinality as e(v, ord);
  update mei_in set hash = encode(digest(phone, 'sha256'), 'hex') where phone is not null;

  -- Motivos, do mais para o menos decisivo (cada linha recebe um só).
  update mei_in set reason = 'celular_invalido' where phone is null;
  update mei_in set reason = 'cnpj_invalido' where reason is null and cnpj !~ '^[0-9]{14}$';
  update mei_in m set reason = 'repetido_no_lote'
   where m.reason is null and exists (
     select 1 from mei_in o where o.ord < m.ord and o.reason is null
       and (o.phone = m.phone or o.cnpj = m.cnpj));
  update mei_in m set reason = 'ja_na_campanha'
   where m.reason is null and exists (
     select 1 from public.blast_contacts c where c.campaign_id = p_campaign_id
       and (c.phone = m.phone or (c.source_cnpj_digits is not null and c.source_cnpj_digits = m.cnpj)));
  update mei_in m set reason = 'opt_out'
   where m.reason is null and (
     exists (select 1 from public.crm_contact_suppressions s
              where s.empresa_id = v_campaign.empresa_id and s.active and s.channel in ('all', 'whatsapp')
                and (s.destination_hash = m.hash or s.cnpj_digits = m.cnpj
                     or exists (select 1 from public.crm_lead_identities i
                                 where i.empresa_id = v_campaign.empresa_id and i.lead_id = s.lead_id
                                   and i.kind = 'phone' and i.canonical_value in (m.phone, substr(m.phone, 3)))))
     or exists (select 1 from public.crm_lead_identities i
                  join public.crm_contact_preferences p on p.empresa_id = i.empresa_id and p.lead_id = i.lead_id
                 where i.empresa_id = v_campaign.empresa_id and i.kind = 'phone'
                   and i.canonical_value in (m.phone, substr(m.phone, 3))
                   and p.channel = 'whatsapp' and p.preference = 'opted_out')
     or exists (select 1 from public.blacklist b
                 where b.user_id = v_campaign.user_id
                   and regexp_replace(b.phone, '\D', '', 'g') in (
                     m.phone, substr(m.phone, 3), left(m.phone, 4) || substr(m.phone, 6),
                     substr(left(m.phone, 4) || substr(m.phone, 6), 3)))
     or exists (select 1 from private.crm_global_contact_blocks g
                 where g.active and g.channel = 'whatsapp' and g.contact_key = m.hash));
  update mei_in m set reason = 'ja_recebeu_ou_em_outra_campanha'
   where m.reason is null and exists (
     select 1 from public.blast_contacts c
       join public.blast_campaigns k on k.id = c.campaign_id
      where k.empresa_id = v_campaign.empresa_id and k.id <> p_campaign_id
        and regexp_replace(c.phone, '\D', '', 'g') = m.phone
        and (c.status::text in ('sent', 'replied', 'delivery_unknown')
             or (c.status::text in ('pending', 'processing') and k.archived_at is null
                 and k.status::text in ('pending', 'running', 'paused'))));

  -- Cliente (qualquer status que não seja OPORTUNIDADE) e cancelado: pelo telefone do lead.
  for v_lead in
    select distinct m.ord, i.lead_id
      from mei_in m
      join public.crm_lead_identities i on i.empresa_id = v_campaign.empresa_id and i.kind = 'phone'
       and i.canonical_value in (m.phone, substr(m.phone, 3))
     where m.reason is null
  loop
    v_status := public.eva_client_status_resolve(v_campaign.empresa_id, v_lead.lead_id) ->> 'status';
    if v_status = 'CANCELADO' then
      update mei_in set reason = 'cancelado' where ord = v_lead.ord and reason is null;
    elsif v_status is not null and v_status <> 'OPORTUNIDADE' then
      update mei_in set reason = 'cliente' where ord = v_lead.ord and reason is null;
    end if;
  end loop;

  -- Limite da campanha: o que passa do teto fica de fora (não é erro).
  update mei_in m set reason = 'limite_da_campanha'
   where m.reason is null and m.ord in (
     select q.ord from (select ord, row_number() over (order by ord) rn from mei_in where reason is null) q
      where q.rn > v_room);

  insert into public.blast_contacts (campaign_id, phone, name, custom_vars, source_system,
      source_cnpj_digits, cnpj_digits, source_person_type, destination_hash)
  select p_campaign_id, m.phone, nullif(m.name, ''),
         jsonb_strip_nulls(jsonb_build_object('origem', 'receita_mei', 'canal', 'DISPARO_RECEITA_MEI',
           'cidade', nullif(m.city, ''), 'uf', nullif(m.uf, ''), 'cnae', nullif(m.cnae, ''))),
         'cofre_receita_mei', m.cnpj, m.cnpj, 'pj', m.hash
    from mei_in m where m.reason is null
  on conflict do nothing;
  get diagnostics v_inserted = row_count;

  select coalesce(jsonb_object_agg(q.reason, q.n), '{}'::jsonb) into v_ex
    from (select reason, count(*) n from mei_in where reason is not null group by reason) q;

  insert into private.eva_campaign_audience_imports(empresa_id, campaign_id, batch_key, source,
      filters, received, inserted, excluded, created_by)
  values (v_campaign.empresa_id, p_campaign_id, v_key, 'cofre_receita_mei', v_filters,
      v_received, v_inserted, v_ex, v_actor);

  select count(*)::integer into v_total from public.blast_contacts where campaign_id = p_campaign_id;
  update public.blast_campaigns
     set total_contacts = v_total, source_type = 'eva_leads_receita',
         source_query = jsonb_build_object('source', 'cofre_receita_mei', 'filters', v_filters),
         source_snapshot = jsonb_build_object('source', 'cofre_receita_mei', 'updatedAt', now(),
           'imported', v_total)
   where id = p_campaign_id;

  insert into public.eva_event_ledger(empresa_id, aggregate_type, aggregate_id, event_type,
    reason_code, payload, actor_user_id)
  values (v_campaign.empresa_id, 'blast_campaign', p_campaign_id, 'CAMPAIGN_AUDIENCE_IMPORTED',
    'CAMPAIGN_AUDIENCE_IMPORT', jsonb_build_object('source', 'cofre_receita_mei', 'batchKey', v_key,
      'received', v_received, 'inserted', v_inserted, 'excluded', v_ex, 'filters', v_filters,
      'providerNetworkAttempted', false), v_actor);

  return jsonb_build_object('campaignId', p_campaign_id, 'batchKey', v_key, 'replayed', false,
    'received', v_received, 'inserted', v_inserted, 'excluded', v_ex, 'total', v_total);
end $$;
revoke all on function public.eva_campaign_import_leads_batch(uuid, text, jsonb, jsonb) from public, anon;
grant execute on function public.eva_campaign_import_leads_batch(uuid, text, jsonb, jsonb) to authenticated;

notify pgrst, 'reload schema';
commit;
