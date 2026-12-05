-- eva_limpar_empresas_extras_20261023: a EVA é uma plataforma só, na visão da MobiMedical.
--
-- Decisão do dono (2026-10-23): "a visão que temos hoje da MobiMedical, que tem os dados
-- reais, é a visão que deve ser a da EVA". A Mondri não existe mais, a Freemobi virou um
-- produto (public.eva_products FREEMOBI, que fica) e a Yatta Tecnologia e a Yatta Comercial
-- só guardam cópia e teste. Esta migration APAGA essas quatro empresas e tudo que é delas:
--
--   * Yatta Tecnologia (0b708594): cópia de 21/08 do Éden (as mesmas 622 regras e 221
--     documentos estão na MobiMedical, que sincronizou depois) e financeiro sintético
--     ("Clinica Piloto Yatta Saude", legacy_erp_v1).
--   * Freemobi (c6f8e25e): financeiro sintético ("Clinica Piloto Freemobi"), plano de
--     contas, permissões e flags.
--   * Mondri (cf84e603): teste do Precifica Km de 12/07 (agente, 2 campanhas, 5 conversas
--     de 1 mensagem), plano de contas e membros.
--   * Yatta Comercial (3145418d): já inativa.
--
-- O chip ac36cd00 ("recepção - 5678"), hoje só da Mondri, passa para a MobiMedical.
-- Usuários (auth.users) não são apagados: perdem só o vínculo com essas empresas.
--
-- Como apaga: a partir de cada empresa, segue as chaves estrangeiras e apaga primeiro os
-- filhos (ON DELETE CASCADE/RESTRICT/NO ACTION; SET NULL fica com o Postgres). As travas
-- de usuário das tabelas tocadas (período fechado, evidência de venda, campanha, chip)
-- ficam desligadas só durante esta transação e voltam como estavam.
--
-- Fail-closed ("PARE: ..."; nada é gravado):
--   * a MobiMedical tem de existir com id, nome e slug esperados;
--   * cada empresa-alvo presente tem de bater id + nome + slug;
--   * nenhuma linha a apagar pode ser da MobiMedical (qualquer coluna que aponte para
--     crm_empresas, ou empresa_id sem chave estrangeira);
--   * profundidade de filhos acima de 12 aborta.
-- Banco sem nenhuma das quatro (CI, efêmero) é no-op.
--
-- Não tem desfazer: as linhas saem do banco. O inventário de 2026-10-23 está no PR.

begin;

create or replace function private.eva_purge_rel_20261023(
  p_rel regclass,
  p_where text,
  p_depth integer,
  p_keep uuid,
  p_apply boolean,
  p_report jsonb
)
returns jsonb
language plpgsql
set search_path = ''
as $$
declare
  v_n bigint;
  v_bad bigint;
  v_col record;
  v_fk record;
  v_child_where text;
  v_trigger record;
  v_key text := p_rel::text;
begin
  if p_depth > 12 then
    raise exception 'PARE: filhos demais em cadeia a partir de % (profundidade %).', p_rel, p_depth
      using errcode = '55000';
  end if;

  execute format('select count(*) from %s where %s', p_rel, p_where) into v_n;
  if v_n = 0 then
    return p_report;
  end if;

  -- Nada da MobiMedical sai: colunas com chave estrangeira para crm_empresas e
  -- empresa_id sem chave estrangeira.
  for v_col in
    select distinct a.attname
    from pg_catalog.pg_attribute a
    where a.attrelid = p_rel
      and a.attnum > 0
      and not a.attisdropped
      and (
        exists (
          select 1 from pg_catalog.pg_constraint k
          where k.conrelid = p_rel and k.contype = 'f'
            and k.confrelid = 'public.crm_empresas'::regclass
            and a.attnum = any (k.conkey)
        )
        or (a.attname = 'empresa_id' and pg_catalog.format_type(a.atttypid, a.atttypmod) in ('uuid', 'text'))
      )
  loop
    execute format('select count(*) from %s where (%s) and %I::text = %L', p_rel, p_where, v_col.attname, p_keep)
      into v_bad;
    if v_bad > 0 then
      raise exception 'PARE: % linha(s) da MobiMedical em %.% estariam entre as apagadas.',
        v_bad, p_rel, v_col.attname using errcode = '55000';
    end if;
  end loop;

  -- Linha de fora do conjunto que aponta para dentro pela mesma tabela (ex.: conversa
  -- mesclada) aborta em vez de ficar órfã.
  for v_fk in
    select (select string_agg(pg_catalog.quote_ident(a.attname), ', ' order by u.ord)
              from unnest(k.conkey) with ordinality u(attnum, ord)
              join pg_catalog.pg_attribute a on a.attrelid = k.conrelid and a.attnum = u.attnum) as child_cols,
           (select string_agg(pg_catalog.quote_ident(a.attname), ', ' order by u.ord)
              from unnest(k.confkey) with ordinality u(attnum, ord)
              join pg_catalog.pg_attribute a on a.attrelid = k.confrelid and a.attnum = u.attnum) as parent_cols
    from pg_catalog.pg_constraint k
    where k.contype = 'f' and k.conrelid = p_rel and k.confrelid = p_rel
  loop
    execute format('select count(*) from %s where not (%s) and (%s) in (select %s from %s where %s)',
      p_rel, p_where, v_fk.child_cols, v_fk.parent_cols, p_rel, p_where) into v_bad;
    if v_bad > 0 then
      raise exception 'PARE: % linha(s) de % fora da limpeza apontam para linhas apagadas.', v_bad, p_rel
        using errcode = '55000';
    end if;
  end loop;

  -- Filhos primeiro.
  for v_fk in
    select k.conrelid::regclass as child,
           (select string_agg(pg_catalog.quote_ident(a.attname), ', ' order by u.ord)
              from unnest(k.conkey) with ordinality u(attnum, ord)
              join pg_catalog.pg_attribute a on a.attrelid = k.conrelid and a.attnum = u.attnum) as child_cols,
           (select string_agg(pg_catalog.quote_ident(a.attname), ', ' order by u.ord)
              from unnest(k.confkey) with ordinality u(attnum, ord)
              join pg_catalog.pg_attribute a on a.attrelid = k.confrelid and a.attnum = u.attnum) as parent_cols
    from pg_catalog.pg_constraint k
    where k.contype = 'f'
      and k.confrelid = p_rel
      and k.conrelid <> p_rel
      and k.confdeltype in ('a', 'r', 'c')
  loop
    v_child_where := format('(%s) in (select %s from %s where %s)', v_fk.child_cols, v_fk.parent_cols, p_rel, p_where);
    p_report := private.eva_purge_rel_20261023(v_fk.child, v_child_where, p_depth + 1, p_keep, p_apply, p_report);
  end loop;

  p_report := jsonb_set(p_report, array[v_key], to_jsonb(coalesce((p_report ->> v_key)::bigint, 0) + v_n));

  if p_apply then
    for v_trigger in
      select t.tgname from pg_catalog.pg_trigger t
      where t.tgrelid = p_rel and not t.tgisinternal and t.tgenabled <> 'D'
    loop
      execute format('alter table %s disable trigger %I', p_rel, v_trigger.tgname);
      insert into pg_temp.eva_purge_disabled_triggers_20261023(rel, tgname)
      values (p_rel, v_trigger.tgname) on conflict do nothing;
    end loop;
    execute format('delete from %s where %s', p_rel, p_where);
  end if;

  return p_report;
end;
$$;

revoke all on function private.eva_purge_rel_20261023(regclass, text, integer, uuid, boolean, jsonb)
  from public, anon, authenticated, service_role;

do $$
declare
  c_keep constant uuid := '8669ed16-61bf-41e1-a95a-35d27ea2972e';
  c_chip constant uuid := 'ac36cd00-75de-4bb8-85d5-a2478d7bb9e3';
  v_targets constant jsonb := '[
    {"id": "0b708594-82dd-45e2-a962-a385d45acea6", "name": "Yatta Tecnologia", "slug": "yatta-tecnologia-holding-44398548000107"},
    {"id": "c6f8e25e-a706-40a4-9fab-323fc857b067", "name": "Freemobi", "slug": "freemobi"},
    {"id": "cf84e603-32d0-4fd1-b36a-3d3d2ed422b9", "name": "Mondri", "slug": "mondri"},
    {"id": "3145418d-d39f-4b2c-ac37-fce75d3fc7fa", "name": "Yatta Comercial", "slug": "yatta-comercial"}
  ]'::jsonb;
  v_ids uuid[];
  v_in text;
  v_t jsonb;
  v_report jsonb := '{}'::jsonb;
  v_trigger record;
  v_extra record;
begin
  select array_agg((t ->> 'id')::uuid) into v_ids from jsonb_array_elements(v_targets) t;

  if not exists (select 1 from public.crm_empresas where id = any (v_ids)) then
    raise notice 'eva_limpar_empresas_extras_20261023: nenhuma empresa-alvo; nada a fazer.';
    return;
  end if;

  perform 1 from public.crm_empresas
   where id = c_keep and name = 'MobiMedical' and slug = 'mobimedical-67043320000108';
  if not found then
    raise exception 'PARE: empresa MobiMedical não confere (id/nome/slug).' using errcode = '55000';
  end if;

  for v_t in select * from jsonb_array_elements(v_targets) loop
    if exists (select 1 from public.crm_empresas where id = (v_t ->> 'id')::uuid)
       and not exists (
         select 1 from public.crm_empresas
         where id = (v_t ->> 'id')::uuid and name = v_t ->> 'name' and slug = v_t ->> 'slug'
       ) then
      raise exception 'PARE: empresa % não confere (nome/slug).', v_t ->> 'id' using errcode = '55000';
    end if;
  end loop;

  create temporary table if not exists eva_purge_disabled_triggers_20261023 (
    rel regclass not null,
    tgname name not null,
    primary key (rel, tgname)
  ) on commit drop;

  select string_agg(pg_catalog.quote_literal(i::text), ', ') into v_in from unnest(v_ids) i;

  -- Tabelas com empresa_id e sem chave estrangeira para crm_empresas (Éden em
  -- fruto_knowledge_*, auditoria de gateway).
  for v_extra in
    select a.attrelid::regclass as rel
    from pg_catalog.pg_attribute a
    join pg_catalog.pg_class c on c.oid = a.attrelid and c.relkind = 'r'
    join pg_catalog.pg_namespace n on n.oid = c.relnamespace
    where a.attname = 'empresa_id' and a.attnum > 0 and not a.attisdropped
      and n.nspname in ('public', 'private')
      and pg_catalog.format_type(a.atttypid, a.atttypmod) in ('uuid', 'text')
      and not exists (
        select 1 from pg_catalog.pg_constraint k
        where k.conrelid = a.attrelid and k.contype = 'f'
          and k.confrelid = 'public.crm_empresas'::regclass and a.attnum = any (k.conkey)
      )
    order by 1
  loop
    v_report := private.eva_purge_rel_20261023(
      v_extra.rel, format('empresa_id::text in (%s)', v_in), 1, c_keep, true, v_report);
  end loop;

  v_report := private.eva_purge_rel_20261023(
    'public.crm_empresas'::regclass, format('id::text in (%s)', v_in), 0, c_keep, true, v_report);

  for v_trigger in select rel, tgname from pg_temp.eva_purge_disabled_triggers_20261023 loop
    execute format('alter table %s enable trigger %I', v_trigger.rel, v_trigger.tgname);
  end loop;

  -- O chip da Mondri passa para a MobiMedical.
  if exists (select 1 from public.devices where id = c_chip)
     and not exists (
       select 1 from public.device_empresa_assignments
       where device_id = c_chip and released_at is null
     ) then
    insert into public.device_empresa_assignments(device_id, empresa_id, assigned_at)
    values (c_chip, c_keep, now());
  end if;

  raise notice 'eva_limpar_empresas_extras_20261023: %', v_report;
end;
$$;

drop function private.eva_purge_rel_20261023(regclass, text, integer, uuid, boolean, jsonb);

commit;
