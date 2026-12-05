-- Database audit 2026-10-18 (docs/empresa/bancos-de-dados.md), advisor
-- duplicate_index: indexes with exactly the same definition as another index
-- on the same table. Postgres keeps every copy up to date on each write and
-- the planner only ever uses one, so the extra copy is pure write and disk
-- cost. Production holds eight such pairs (catalog read on 2026-10-18):
--   * seven plain indexes that repeat a UNIQUE index of the same table;
--   * fruto_knowledge_sources, where two plain indexes are identical.
-- The UNIQUE index (or, for fruto_knowledge_sources, the one this repository
-- creates) is kept; only the redundant plain copy is dropped, and only when
-- the catalog proves both are identical (same columns, operator classes,
-- sort order, expressions and predicate) and the dropped one backs no
-- constraint. Anything else is left alone, so a database where a pair differs
-- (prod and the repository have diverged) is a no-op for that pair.
--
-- Three of the dropped names are also used by PR #527
-- (crm_contact_preferences_lead_idx) and by older migrations for indexes that
-- start with empresa_id. That means the foreign keys on lead_id/contract_id
-- of these four tables have no index that starts with the key column, so a
-- delete of a lead or contract scans them. The second block creates that
-- index only when no index starts with the key column (a later or earlier
-- run of PR #528's catalog-driven FK indexes therefore never duplicates it).
--
-- Compensating, reversible schema change: no data, function, policy or grant
-- changes. To undo a drop, recreate the index with the definition logged by
-- the NOTICE. The tables are tiny today (largest index 456 kB), so plain
-- DROP/CREATE INDEX hold their lock for milliseconds.
begin;

do $duplicates$
declare
  v_index record;
  v_def text;
begin
  -- Catalog-driven, not name-driven: the unique keys have different
  -- generated names in production and in the repository's history. On each
  -- audited table, indexes are grouped by their full definition; in a group
  -- of two or more, the one kept is the constraint-backed or unique index,
  -- then the name this repository creates, then the oldest. Every other
  -- member of the group is a plain, constraint-free copy and is dropped.
  for v_index in
    with audited(table_name, preferred_name) as (
      values
        ('public.crm_leads', null),
        ('public.email_suppressions', null),
        ('public.crm_contact_preferences', null),
        ('public.crm_campaign_snapshots', null),
        ('public.crm_company_refs', null),
        ('public.fruto_knowledge_chunks', null),
        ('public.eva_finance_gateway_configs', null),
        ('public.fruto_knowledge_sources', 'fruto_knowledge_sources_empresa_idx')
    ),
    candidates as (
      select
        i.indexrelid,
        c.relname,
        a.preferred_name,
        i.indisunique or i.indisprimary or i.indisexclusion
          or exists (select 1 from pg_catalog.pg_constraint con where con.conindid = i.indexrelid) as protected,
        concat_ws('|', i.indrelid, i.indkey::text, i.indclass::text, i.indcollation::text, i.indoption::text, c.relam,
          coalesce(pg_catalog.pg_get_expr(i.indexprs, i.indrelid), ''),
          coalesce(pg_catalog.pg_get_expr(i.indpred, i.indrelid), '')) as definition
      from audited a
      join pg_catalog.pg_index i on i.indrelid = to_regclass(a.table_name)
      join pg_catalog.pg_class c on c.oid = i.indexrelid
      where to_regclass(a.table_name) is not null and i.indisvalid
    ),
    ranked as (
      select *,
        row_number() over (
          partition by definition
          order by protected desc, (relname = preferred_name) desc nulls last, indexrelid
        ) as position
      from candidates
    )
    select r.indexrelid, r.relname, k.relname as kept_name
    from ranked r
    join ranked k on k.definition = r.definition and k.position = 1
    where r.position > 1 and not r.protected
  loop
    v_def := pg_catalog.pg_get_indexdef(v_index.indexrelid);
    execute format('drop index %s', v_index.indexrelid::regclass);
    raise notice 'eva_bancos: dropped duplicate % (same as %). Undo: %', v_index.relname, v_index.kept_name, v_def;
  end loop;
end;
$duplicates$;

do $fk_cover$
declare
  v_fk record;
begin
  for v_fk in
    select *
    from (values
      ('public.crm_contact_preferences', 'lead_id', 'crm_contact_preferences_lead_id_fk_idx'),
      ('public.crm_lead_identities', 'lead_id', 'crm_lead_identities_lead_id_fk_idx'),
      ('public.crm_lead_origins', 'lead_id', 'crm_lead_origins_lead_id_fk_idx'),
      ('public.eva_finance_contract_items', 'contract_id', 'eva_finance_contract_items_contract_id_fk_idx')
    ) as f(table_name, column_name, index_name)
  loop
    if to_regclass(v_fk.table_name) is null
      or not exists (
        select 1 from pg_catalog.pg_attribute a
        where a.attrelid = to_regclass(v_fk.table_name)
          and a.attname = v_fk.column_name and a.attnum > 0 and not a.attisdropped
      ) then
      continue;
    end if;

    -- Covered when some valid index already starts with the key column.
    if exists (
      select 1
      from pg_catalog.pg_index i
      join pg_catalog.pg_attribute a
        on a.attrelid = i.indrelid and a.attnum = i.indkey[0]
      where i.indrelid = to_regclass(v_fk.table_name)
        and i.indisvalid
        and i.indpred is null
        and a.attname = v_fk.column_name
    ) then
      raise notice 'eva_bancos: % already has an index on %', v_fk.table_name, v_fk.column_name;
      continue;
    end if;

    execute format('create index if not exists %I on %s (%I)', v_fk.index_name, to_regclass(v_fk.table_name), v_fk.column_name);
    raise notice 'eva_bancos: created % on %(%)', v_fk.index_name, v_fk.table_name, v_fk.column_name;
  end loop;
end;
$fk_cover$;

commit;
