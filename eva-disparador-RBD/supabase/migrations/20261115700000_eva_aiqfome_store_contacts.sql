begin;

-- Contatos publicos das lojas do Aiqfome (telefones que a propria loja exibe na pagina).
-- Aditivo: tabela privada nova e uma funcao nova; nao altera o ledger de status existente.
-- Sem efeito externo: nada aqui dispara mensagem. Importar para leads/campanha e outro passo.
create table if not exists private.aiqfome_catalog_store_contacts (
  store_id uuid primary key references private.aiqfome_catalog_stores(id) on delete restrict,
  phones jsonb not null default '[]'::jsonb
    check (jsonb_typeof(phones) = 'array' and jsonb_array_length(phones) <= 5),
  activity text check (char_length(activity) <= 180),
  address jsonb check (address is null or jsonb_typeof(address) = 'object'),
  observed_at timestamptz not null check (isfinite(observed_at)),
  updated_at timestamptz not null default now(),
  external_effects boolean not null default false check (not external_effects)
);
alter table private.aiqfome_catalog_store_contacts enable row level security;
revoke all on private.aiqfome_catalog_store_contacts from public, anon, authenticated, service_role;

-- SECURITY DEFINER (justificativa): a tabela vive no schema private, sem USAGE para anon/authenticated; a função só aceita service_role
-- (checado no corpo por auth.role()), GRANT apenas a service_role, search_path fixo e payload validado campo a campo.
create or replace function public.eva_aiqfome_catalog_contacts_write(p_payload jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_item jsonb;
  v_phone jsonb;
  v_store uuid;
  v_time timestamptz;
  v_count integer := 0;
begin
  if (select auth.role()) is distinct from 'service_role' then
    raise exception 'Aiqfome contacts write requires service role' using errcode = '42501';
  end if;
  if jsonb_typeof(p_payload) is distinct from 'object'
    or (p_payload - array['items']) <> '{}'::jsonb
    or jsonb_typeof(p_payload->'items') is distinct from 'array'
    or jsonb_array_length(p_payload->'items') not between 1 and 20 then
    raise exception 'Invalid Aiqfome contacts request' using errcode = '22023';
  end if;
  for v_item in select value from jsonb_array_elements(p_payload->'items') loop
    if jsonb_typeof(v_item) is distinct from 'object'
      or (v_item - array['source_url', 'source_store_id', 'observed_at', 'contacts']) <> '{}'::jsonb
      or jsonb_typeof(v_item->'contacts') is distinct from 'object'
      or ((v_item->'contacts') - array['phones', 'activity', 'address']) <> '{}'::jsonb
      or jsonb_typeof(v_item->'contacts'->'phones') is distinct from 'array'
      or jsonb_array_length(v_item->'contacts'->'phones') > 5
      or coalesce(v_item->>'source_url', '') !~ '^https://aiqfome[.]com/[A-Z]{2}/[a-z0-9-]+/[a-z0-9-]+$'
      or coalesce(v_item->>'source_store_id', '') !~ '^[1-9][0-9]{0,119}$'
      or coalesce(v_item->>'observed_at', '') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:.]+(Z|[+-][0-9]{2}:[0-9]{2})$'
      or (v_item->'contacts' ? 'activity' and jsonb_typeof(v_item->'contacts'->'activity') not in ('string', 'null'))
      or (v_item->'contacts' ? 'address' and jsonb_typeof(v_item->'contacts'->'address') not in ('object', 'null')) then
      raise exception 'Invalid Aiqfome contacts item' using errcode = '22023';
    end if;
    for v_phone in select value from jsonb_array_elements(v_item->'contacts'->'phones') loop
      if jsonb_typeof(v_phone) is distinct from 'object'
        or (v_phone - array['raw', 'e164', 'kind']) <> '{}'::jsonb
        or coalesce(v_phone->>'e164', '') !~ '^55[1-9][0-9]([2-5][0-9]{7}|9[0-9]{8})$'
        or coalesce(v_phone->>'kind', '') not in ('MOBILE', 'LANDLINE')
        or char_length(coalesce(v_phone->>'raw', '')) not between 1 and 40 then
        raise exception 'Invalid Aiqfome contacts phone' using errcode = '22023';
      end if;
    end loop;
    v_time := (v_item->>'observed_at')::timestamptz;
    if not isfinite(v_time) or v_time > clock_timestamp() + interval '5 minutes' then
      raise exception 'Invalid Aiqfome contacts time' using errcode = '22023';
    end if;
    -- A contact can only describe a store already accepted by the catalog ingest.
    select id into v_store from private.aiqfome_catalog_stores
      where source_url = v_item->>'source_url' and source_store_id = v_item->>'source_store_id';
    if v_store is null then
      raise exception 'Aiqfome contacts store not found' using errcode = 'P0002';
    end if;
    insert into private.aiqfome_catalog_store_contacts(store_id, phones, activity, address, observed_at)
      values (v_store, v_item->'contacts'->'phones', nullif(v_item->'contacts'->>'activity', ''),
        nullif(v_item->'contacts'->'address', 'null'::jsonb), v_time)
      on conflict (store_id) do update
        set phones = excluded.phones, activity = excluded.activity, address = excluded.address,
            observed_at = excluded.observed_at, updated_at = now()
        where excluded.observed_at >= private.aiqfome_catalog_store_contacts.observed_at;
    v_count := v_count + 1;
  end loop;
  return jsonb_build_object('accepted', true, 'upserted', v_count);
end;
$$;
revoke all on function public.eva_aiqfome_catalog_contacts_write(jsonb) from public, anon, authenticated;
grant execute on function public.eva_aiqfome_catalog_contacts_write(jsonb) to service_role;

commit;
