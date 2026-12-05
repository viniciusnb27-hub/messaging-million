-- Atualização mensal da base da Receita no Cofre (mega_data). Aditivo e idempotente.
-- Usado só por receita-atualizar-job.mjs. NADA aqui altera public.receita_* até a função
-- receita_carga.trocar(), que o job chama depois de validar as contagens.
--
-- Fluxo: arquivo da Receita -> receita_carga.raw_* (texto, sem log) -> receita_carga.receita_*
-- (tabelas novas, tipadas) -> registrar_saidas (CNPJ que deixou de estar ativo) -> trocar (rename atômico).
-- Retomável: receita_carga.arquivo guarda cada arquivo já carregado; receita_carga.saida_lote cada lote de saída.

create schema if not exists receita_carga;
create schema if not exists eva_base;

-- Uma linha só: a carga em andamento. Mês diferente do pedido = carga abandonada, recomeça do zero.
create table if not exists receita_carga.execucao (
  id smallint primary key default 1 check (id = 1),
  mes text not null,
  estado text not null check (estado in ('carregando', 'indexando', 'validado', 'trocado', 'abortado')),
  detalhe jsonb not null default '{}'::jsonb,
  iniciado_em timestamptz not null default now(),
  atualizado_em timestamptz not null default now()
);

create table if not exists receita_carga.arquivo (
  mes text not null,
  arquivo text not null,
  tabela text not null,
  linhas bigint not null,
  concluido_em timestamptz not null default now(),
  primary key (mes, arquivo)
);

create table if not exists receita_carga.saida_lote (
  mes text not null,
  prefixo text not null,
  saidas bigint not null,
  concluido_em timestamptz not null default now(),
  primary key (mes, prefixo)
);

-- CNPJ que estava ativo (situação 02) e deixou de estar: sai da lista de prospecção.
create table if not exists eva_base.receita_saida (
  cnpj text not null,
  mes_ref text not null,
  saida_motivo text not null,
  situacao_anterior text not null,
  situacao_nova text,
  detectado_em timestamptz not null default now(),
  primary key (cnpj, mes_ref)
);
create index if not exists receita_saida_mes_idx on eva_base.receita_saida (mes_ref);

alter table receita_carga.execucao enable row level security;
alter table receita_carga.arquivo enable row level security;
alter table receita_carga.saida_lote enable row level security;
alter table eva_base.receita_saida enable row level security;

-- Áreas de passagem do COPY: texto puro, sem WAL, esvaziadas a cada arquivo.
create unlogged table if not exists receita_carga.raw_estabelecimentos (
  cnpj_basico text, cnpj_ordem text, cnpj_dv text, matriz_filial text, nome_fantasia text,
  situacao_cadastral text, data_situacao_cadastral text, motivo_situacao_cadastral text,
  nome_cidade_exterior text, pais text, data_inicio_atividade text, cnae_fiscal_principal text,
  cnae_fiscal_secundaria text, tipo_logradouro text, logradouro text, numero text, complemento text,
  bairro text, cep text, uf text, municipio text, ddd1 text, telefone1 text, ddd2 text,
  telefone2 text, ddd_fax text, fax text, email text, situacao_especial text,
  data_situacao_especial text
);
create unlogged table if not exists receita_carga.raw_empresas (
  cnpj_basico text, razao_social text, natureza_juridica text, qualificacao_responsavel text,
  capital_social text, porte_empresa text, ente_federativo_responsavel text
);
create unlogged table if not exists receita_carga.raw_simples (
  cnpj_basico text, opcao_simples text, data_opcao_simples text, data_exclusao_simples text,
  opcao_mei text, data_opcao_mei text, data_exclusao_mei text
);
create unlogged table if not exists receita_carga.raw_municipios (codigo text, descricao text);
alter table receita_carga.raw_estabelecimentos enable row level security;
alter table receita_carga.raw_empresas enable row level security;
alter table receita_carga.raw_simples enable row level security;
alter table receita_carga.raw_municipios enable row level security;

create or replace function receita_carga.data_yyyymmdd(value text)
returns date
language sql
immutable
as $$
  select case
    when value ~ '^(19|20)[0-9]{2}(0[1-9]|1[0-2])(0[1-9]|[12][0-9]|3[01])$'
      then to_date(value, 'YYYYMMDD')
  end;
$$;

create or replace function receita_carga.num_br(value text)
returns numeric
language sql
immutable
as $$
  select case
    when nullif(trim(value), '') is null then null
    else replace(trim(value), ',', '.')::numeric
  end;
$$;

-- Cria as tabelas novas com a mesma forma das atuais (colunas e defaults), só com a PK:
-- os demais índices nascem depois da carga (receita_carga.indexar), bem mais rápido.
create or replace function receita_carga.preparar()
returns void
language plpgsql
as $$
begin
  if to_regclass('receita_carga.receita_estabelecimentos') is null then
    create table receita_carga.receita_estabelecimentos
      (like public.receita_estabelecimentos including defaults,
       constraint receita_estabelecimentos_new_pkey primary key (cnpj_digits));
  end if;
  if to_regclass('receita_carga.receita_empresas') is null then
    create table receita_carga.receita_empresas
      (like public.receita_empresas including defaults,
       constraint receita_empresas_new_pkey primary key (cnpj_basico));
  end if;
  if to_regclass('receita_carga.receita_simples') is null then
    create table receita_carga.receita_simples
      (like public.receita_simples including defaults,
       constraint receita_simples_new_pkey primary key (cnpj_basico));
  end if;
  if to_regclass('receita_carga.receita_municipios') is null then
    create table receita_carga.receita_municipios
      (like public.receita_municipios including defaults,
       constraint receita_municipios_new_pkey primary key (codigo));
  end if;
  alter table receita_carga.receita_estabelecimentos enable row level security;
  alter table receita_carga.receita_empresas enable row level security;
  alter table receita_carga.receita_simples enable row level security;
  alter table receita_carga.receita_municipios enable row level security;
end;
$$;

-- Descarta uma carga abandonada (outro mês). Não toca em public.receita_*.
create or replace function receita_carga.limpar()
returns void
language plpgsql
as $$
begin
  drop table if exists receita_carga.receita_estabelecimentos, receita_carga.receita_empresas,
    receita_carga.receita_simples, receita_carga.receita_municipios;
  truncate receita_carga.raw_estabelecimentos, receita_carga.raw_empresas,
    receita_carga.raw_simples, receita_carga.raw_municipios,
    receita_carga.arquivo, receita_carga.saida_lote;
  delete from receita_carga.execucao;
end;
$$;

-- Passa o arquivo que o job acabou de copiar para raw_<tabela> para a tabela nova e registra no
-- ledger, tudo na mesma transação: ou o arquivo entra inteiro, ou nada.
create or replace function receita_carga.carregar_arquivo(p_tabela text, p_mes text, p_arquivo text)
returns bigint
language plpgsql
as $$
declare
  v_linhas bigint;
begin
  if p_tabela = 'estabelecimentos' then
    insert into receita_carga.receita_estabelecimentos (
      cnpj_digits, cnpj_basico, cnpj_ordem, cnpj_dv, matriz_filial, nome_fantasia, situacao_cadastral,
      data_situacao_cadastral, motivo_situacao_cadastral, nome_cidade_exterior, pais,
      data_inicio_atividade, cnae_fiscal_principal, cnae_fiscal_secundaria, tipo_logradouro,
      logradouro, numero, complemento, bairro, cep, uf, municipio, ddd1, telefone1, ddd2, telefone2,
      ddd_fax, fax, email, situacao_especial, data_situacao_especial)
    select
      lpad(regexp_replace(cnpj_basico, '\D', '', 'g'), 8, '0') ||
        lpad(regexp_replace(cnpj_ordem, '\D', '', 'g'), 4, '0') ||
        lpad(regexp_replace(cnpj_dv, '\D', '', 'g'), 2, '0'),
      lpad(regexp_replace(cnpj_basico, '\D', '', 'g'), 8, '0'),
      lpad(regexp_replace(cnpj_ordem, '\D', '', 'g'), 4, '0'),
      lpad(regexp_replace(cnpj_dv, '\D', '', 'g'), 2, '0'),
      nullif(trim(matriz_filial), ''), nullif(trim(nome_fantasia), ''),
      lpad(regexp_replace(situacao_cadastral, '\D', '', 'g'), 2, '0'),
      receita_carga.data_yyyymmdd(data_situacao_cadastral),
      nullif(trim(motivo_situacao_cadastral), ''), nullif(trim(nome_cidade_exterior), ''),
      nullif(trim(pais), ''), receita_carga.data_yyyymmdd(data_inicio_atividade),
      nullif(trim(cnae_fiscal_principal), ''), nullif(trim(cnae_fiscal_secundaria), ''),
      nullif(trim(tipo_logradouro), ''), nullif(trim(logradouro), ''), nullif(trim(numero), ''),
      nullif(trim(complemento), ''), nullif(trim(bairro), ''),
      regexp_replace(coalesce(cep, ''), '\D', '', 'g'), upper(nullif(trim(uf), '')),
      nullif(trim(municipio), ''), nullif(trim(ddd1), ''), nullif(trim(telefone1), ''),
      nullif(trim(ddd2), ''), nullif(trim(telefone2), ''), nullif(trim(ddd_fax), ''),
      nullif(trim(fax), ''), lower(nullif(trim(email), '')), nullif(trim(situacao_especial), ''),
      receita_carga.data_yyyymmdd(data_situacao_especial)
    from receita_carga.raw_estabelecimentos
    where length(regexp_replace(cnpj_basico, '\D', '', 'g')) <= 8
      and length(regexp_replace(cnpj_ordem, '\D', '', 'g')) <= 4
      and length(regexp_replace(cnpj_dv, '\D', '', 'g')) <= 2
    on conflict (cnpj_digits) do nothing;
    truncate receita_carga.raw_estabelecimentos;
  elsif p_tabela = 'empresas' then
    insert into receita_carga.receita_empresas (
      cnpj_basico, razao_social, natureza_juridica, qualificacao_responsavel, capital_social,
      porte_empresa, ente_federativo_responsavel)
    select lpad(regexp_replace(cnpj_basico, '\D', '', 'g'), 8, '0'), nullif(trim(razao_social), ''),
      nullif(trim(natureza_juridica), ''), nullif(trim(qualificacao_responsavel), ''),
      receita_carga.num_br(capital_social), nullif(trim(porte_empresa), ''),
      nullif(trim(ente_federativo_responsavel), '')
    from receita_carga.raw_empresas
    where length(regexp_replace(cnpj_basico, '\D', '', 'g')) <= 8
    on conflict (cnpj_basico) do nothing;
    truncate receita_carga.raw_empresas;
  elsif p_tabela = 'simples' then
    insert into receita_carga.receita_simples (
      cnpj_basico, opcao_simples, data_opcao_simples, data_exclusao_simples, opcao_mei,
      data_opcao_mei, data_exclusao_mei)
    select lpad(regexp_replace(cnpj_basico, '\D', '', 'g'), 8, '0'), nullif(trim(opcao_simples), ''),
      receita_carga.data_yyyymmdd(data_opcao_simples), receita_carga.data_yyyymmdd(data_exclusao_simples),
      nullif(trim(opcao_mei), ''), receita_carga.data_yyyymmdd(data_opcao_mei),
      receita_carga.data_yyyymmdd(data_exclusao_mei)
    from receita_carga.raw_simples
    where length(regexp_replace(cnpj_basico, '\D', '', 'g')) <= 8
    on conflict (cnpj_basico) do nothing;
    truncate receita_carga.raw_simples;
  elsif p_tabela = 'municipios' then
    insert into receita_carga.receita_municipios (codigo, descricao)
    select trim(codigo), nullif(trim(descricao), '') from receita_carga.raw_municipios
    where nullif(trim(codigo), '') is not null
    on conflict (codigo) do nothing;
    truncate receita_carga.raw_municipios;
  else
    raise exception 'tabela desconhecida: %', p_tabela;
  end if;
  get diagnostics v_linhas = row_count;
  insert into receita_carga.arquivo (mes, arquivo, tabela, linhas)
  values (p_mes, p_arquivo, p_tabela, v_linhas)
  on conflict (mes, arquivo) do update set linhas = excluded.linhas, concluido_em = now();
  return v_linhas;
end;
$$;

-- Índices secundários (os mesmos nomes dos atuais). Idempotente; o job roda com baixa prioridade.
create or replace function receita_carga.indexar()
returns void
language plpgsql
as $$
begin
  create index if not exists receita_estabelecimentos_new_basico_idx
    on receita_carga.receita_estabelecimentos (cnpj_basico);
  create index if not exists receita_estabelecimentos_new_cnae_idx
    on receita_carga.receita_estabelecimentos (cnae_fiscal_principal);
  create index if not exists receita_estabelecimentos_new_situacao_idx
    on receita_carga.receita_estabelecimentos (situacao_cadastral);
  create index if not exists receita_estabelecimentos_new_uf_municipio_idx
    on receita_carga.receita_estabelecimentos (uf, municipio);
end;
$$;

-- Um lote (prefixo de 2 dígitos do CNPJ): ativo (02) no atual que sumiu ou mudou de situação na
-- nova. Idempotente por (cnpj, mês). Rodar ANTES de trocar().
create or replace function receita_carga.registrar_saidas(p_mes text, p_prefixo text)
returns bigint
language plpgsql
as $$
declare
  v_saidas bigint;
begin
  if p_prefixo !~ '^[0-9]{2}$' then
    raise exception 'prefixo invalido: %', p_prefixo;
  end if;
  if exists (select 1 from receita_carga.saida_lote where mes = p_mes and prefixo = p_prefixo) then
    return 0;
  end if;
  insert into eva_base.receita_saida (cnpj, mes_ref, saida_motivo, situacao_anterior, situacao_nova)
  select o.cnpj_digits, p_mes,
    case
      when n.situacao_cadastral is null then 'removida_receita'
      when n.situacao_cadastral = '08' then 'baixa_receita'
      when n.situacao_cadastral = '04' then 'inapta_receita'
      when n.situacao_cadastral = '03' then 'suspensa_receita'
      when n.situacao_cadastral = '01' then 'nula_receita'
      else 'situacao_' || n.situacao_cadastral
    end,
    o.situacao_cadastral, n.situacao_cadastral
  from public.receita_estabelecimentos o
  left join receita_carga.receita_estabelecimentos n on n.cnpj_digits = o.cnpj_digits
  where o.cnpj_digits between p_prefixo || '000000000000' and p_prefixo || '999999999999'
    and o.situacao_cadastral = '02'
    and (n.cnpj_digits is null or n.situacao_cadastral is distinct from '02')
  on conflict (cnpj, mes_ref) do nothing;
  get diagnostics v_saidas = row_count;
  insert into receita_carga.saida_lote (mes, prefixo, saidas) values (p_mes, p_prefixo, v_saidas);
  return v_saidas;
end;
$$;

-- Troca atômica: uma transação, trava as 4 tabelas, renomeia as atuais para *_antigo (e seus
-- índices para *_antigo), copia grants e RLS e move as novas para public. Falha de lock = nada muda.
create or replace function receita_carga.trocar(p_mes text)
returns jsonb
language plpgsql
as $$
declare
  v_tabela text;
  v_nome text;
  v_antiga regclass;
  v_idx record;
  v_acl record;
  v_resumo jsonb := '{}'::jsonb;
begin
  perform set_config('lock_timeout', '20s', true);
  if not exists (select 1 from receita_carga.execucao where mes = p_mes and estado = 'validado') then
    raise exception 'carga % não está validada', p_mes;
  end if;
  foreach v_tabela in array array['estabelecimentos', 'empresas', 'simples', 'municipios'] loop
    v_nome := 'receita_' || v_tabela;
    if to_regclass('public.' || v_nome || '_antigo') is not null then
      raise exception 'public.%_antigo ainda existe; descarte antes de trocar', v_nome;
    end if;
    if to_regclass('receita_carga.' || v_nome) is null then
      raise exception 'receita_carga.% não existe', v_nome;
    end if;
    execute format('lock table public.%I in access exclusive mode', v_nome);
  end loop;
  foreach v_tabela in array array['estabelecimentos', 'empresas', 'simples', 'municipios'] loop
    v_nome := 'receita_' || v_tabela;
    v_antiga := ('public.' || v_nome)::regclass;
    for v_idx in
      select ic.relname from pg_index i join pg_class ic on ic.oid = i.indexrelid
      where i.indrelid = v_antiga
    loop
      execute format('alter index public.%I rename to %I', v_idx.relname, v_idx.relname || '_antigo');
    end loop;
    execute format('alter table public.%I rename to %I', v_nome, v_nome || '_antigo');
    execute format('alter table receita_carga.%I set schema public', v_nome);
    for v_acl in
      select a.privilege_type, a.grantee
      from pg_class c, aclexplode(c.relacl) a
      where c.oid = v_antiga and a.grantee <> c.relowner
    loop
      execute format('grant %s on public.%I to %s', v_acl.privilege_type, v_nome,
        case when v_acl.grantee = 0 then 'public' else quote_ident(pg_get_userbyid(v_acl.grantee)) end);
    end loop;
    execute format('alter table public.%I enable row level security', v_nome);
    v_resumo := v_resumo || jsonb_build_object(v_tabela, 'trocada');
  end loop;
  update receita_carga.execucao set estado = 'trocado', atualizado_em = now() where mes = p_mes;
  return v_resumo;
end;
$$;
