-- Base de Leads organizada (Cofre, banco mega_data): cadastro multi-fonte, ficha única, validação de
-- WhatsApp e faixas.
-- NÃO foi aplicado. A TI roda uma vez, como superusuário, no container yatta-cofre-postgres-1:
--   docker exec -i yatta-cofre-postgres-1 psql -U postgres -d mega_data -v ON_ERROR_STOP=1 \
--     < create-base-schema.sql
-- Depois cria os usuários com create-readonly-role.sql e create-base-role.sql, nessa ordem.
-- Pode rodar de novo: só cria o que falta, sem tocar nos dados nem em create-email-tags.sql.
--
-- O que vive aqui (nada disso vai para o Supabase; o CRM só recebe quem responde):
--   eva_base.empresa      uma linha por CNPJ; dados da Receita, junção de todas as fontes
--   eva_base.empresa_email, empresa_telefone  contatos por CNPJ, com fonte e coletado_em
--   eva_base.fonte_registro  origem e coletado_em de cada chave (cnpj, email ou telefone)
--   eva_base.carga_receita_fila  municípios da carga inicial (eva-base-carga-job.sh)
--   eva_base.ficha        uma linha por telefone/CNPJ, com as marcas da base
--   eva_base.cidade_ordem contador para alternar cidades na fila diária
--   eva_base.chip_estado  saúde e ritmo de cada chip de checagem
--   eva_base.estado       cursores de leitura das fontes e batimento do job
-- Regra do dono: a Receita é a fonte mais recente; a base do iFood tem cerca de 2 anos. Situação
-- cadastral, nome, endereço e atividade vêm da Receita; o iFood é só uma marca ("teve iFood" e a data
-- da base). iFood sem correspondência ATIVA na Receita não é checado e cai para P3.
-- Faixas: P1 = iFood com CNPJ ativo na Receita e WhatsApp validado; P2 = MEI ou empresa ativa com
-- WhatsApp; P3 = demais (inclui quem ainda não foi validado). Só P1 e P2 entram na fila de disparo, e só com WhatsApp
-- confirmado há até 90 dias.

begin;

-- calcular_nota usa eva_base.piloto, criada mais abaixo: o corpo das funções é conferido ao executar.
set local check_function_bodies = off;

create schema if not exists eva_base;

create table if not exists eva_base.ficha (
  id bigint generated always as identity primary key,
  telefone text not null check (telefone ~ '^55[1-9][0-9]9[0-9]{8}$'),
  cnpj text check (cnpj ~ '^[0-9]{14}$'),
  nome text,
  -- Personalização (17/11): nome fantasia da Receita e primeiro nome do 1º sócio-administrador
  -- (só não-MEI, só letras; nulo se não confiável). Nunca o nome completo do sócio.
  nome_fantasia text,
  razao_social text,
  primeiro_nome text,
  -- Guarda apenas a presença de um e-mail sintaticamente válido; nunca o endereço.
  email_valido boolean not null default false,
  cidade text,
  uf text check (uf ~ '^[A-Z]{2}$'),
  cnae text,
  fonte text not null check (fonte ~ '^[a-z0-9_]{2,30}$'),
  fontes text[] not null default '{}',
  lote text,
  tem_ifood boolean not null default false,
  ifood_base_em date,
  is_mei boolean not null default false,
  situacao_ativa boolean,
  dados_da_receita boolean not null default false,
  porte text check (porte in ('mei', 'me', 'epp', 'demais')),
  abertura_em date,
  socios smallint,
  receita_revisada_em timestamptz,
  funil text check (funil in ('publico_licitacao')),
  piloto text,
  ddd text generated always as (substr(telefone, 3, 2)) stored,
  whatsapp_ativo boolean,
  whatsapp_checado_em timestamptz,
  falhas smallint not null default 0,
  reservado_ate timestamptz,
  ultimo_contato_em timestamptz,
  ultimo_disparo_em timestamptz,
  disparos integer not null default 0,
  opt_out boolean not null default false,
  opt_out_em timestamptz,
  ordem integer,
  -- Como o contato entra e sai da nossa lista: opt-out, baixa na Receita ou número sem WhatsApp.
  saida_motivo text generated always as (
    case
      when opt_out then 'opt_out'
      when situacao_ativa is false then 'baixa_receita'
      when whatsapp_ativo is false then 'numero_invalido'
    end) stored,
  faixa smallint generated always as (
    case
      when opt_out then 3
      when whatsapp_ativo is true and tem_ifood and situacao_ativa is true then 1
      when whatsapp_ativo is true and situacao_ativa is not false
           and (is_mei or situacao_ativa is true) then 2
      else 3
    end) stored,
  criado_em timestamptz not null default now(),
  atualizado_em timestamptz not null default now()
);

create unique index if not exists ficha_telefone_key on eva_base.ficha (telefone);
create unique index if not exists ficha_cnpj_key on eva_base.ficha (cnpj) where cnpj is not null;
-- Ainda não checados: iFood primeiro, depois a ordem de chegada.
create index if not exists ficha_checar_idx on eva_base.ficha (tem_ifood desc, id)
  where whatsapp_checado_em is null and not opt_out and situacao_ativa is not false;
create index if not exists ficha_checado_idx on eva_base.ficha (whatsapp_checado_em)
  where whatsapp_checado_em is not null;
-- Fila diária: P1 antes de P2, uma cidade por rodada.
create index if not exists ficha_fila_idx on eva_base.ficha (faixa, ordem, id)
  where whatsapp_ativo is true and not opt_out;
create index if not exists ficha_painel_idx on eva_base.ficha (fonte, faixa);
create index if not exists ficha_regiao_idx on eva_base.ficha (ddd, uf, cidade);
create index if not exists ficha_piloto_idx on eva_base.ficha (piloto, id) where piloto is not null;
create index if not exists ficha_revisar_idx on eva_base.ficha (receita_revisada_em nulls first, id)
  where cnpj is not null;

create table if not exists eva_base.cidade_ordem (
  faixa smallint not null,
  uf text not null,
  cidade text not null,
  n integer not null default 0,
  primary key (faixa, uf, cidade)
);

create table if not exists eva_base.chip_estado (
  chip_id text primary key check (chip_id ~ '^[A-Za-z0-9_-]{1,40}$'),
  rotulo text not null default '',
  estado text not null default 'parado'
    check (estado in ('ativo', 'pausado', 'desconectado', 'parado')),
  ritmo_por_min integer not null default 0,
  teto_por_min integer not null default 0,
  ok_seguidas integer not null default 0,
  pausado_ate timestamptz,
  ultimo_erro text,
  ultimo_erro_em timestamptz,
  checados_hoje integer not null default 0,
  dia date not null default current_date,
  total_checados bigint not null default 0,
  atualizado_em timestamptz not null default now()
);

create table if not exists eva_base.estado (
  chave text primary key check (chave ~ '^[a-z0-9_]{1,60}$'),
  valor jsonb not null default '{}'::jsonb,
  atualizado_em timestamptz not null default now()
);

-- Cria ou junta a ficha. Devolve 'inserida', 'unida' ou 'invalida'. A mesma pessoa pode vir por
-- telefone ou por CNPJ: uma ficha só, as marcas se somam (iFood e MEI nunca se perdem).
-- Quem está na lista de supressão do Cofre entra já com opt-out.
create or replace function eva_base.upsert_ficha(
  p_telefone text, p_cnpj text, p_nome text, p_cidade text, p_uf text, p_cnae text,
  p_fonte text, p_tem_ifood boolean, p_is_mei boolean, p_opt_out boolean, p_lote text,
  p_situacao_ativa boolean default null, p_dados_receita boolean default false,
  p_ifood_base_em date default null, p_email_valido boolean default false
) returns text language plpgsql set search_path = pg_catalog, eva_base, public as $$
declare
  v_id bigint;
  v_cnpj text := nullif(regexp_replace(coalesce(p_cnpj, ''), '\D', '', 'g'), '');
  v_opt boolean := coalesce(p_opt_out, false);
  v_fonte text := coalesce(nullif(p_fonte, ''), 'planilha');
  v_uf text := nullif(upper(left(btrim(coalesce(p_uf, '')), 2)), '');
  v_rec boolean := coalesce(p_dados_receita, false);
  v_nome text := nullif(left(btrim(coalesce(p_nome, '')), 120), '');
  v_cidade text := nullif(left(btrim(coalesce(p_cidade, '')), 80), '');
  v_cnae text := nullif(left(regexp_replace(coalesce(p_cnae, ''), '\D', '', 'g'), 7), '');
begin
  if p_telefone is null or p_telefone !~ '^55[1-9][0-9]9[0-9]{8}$' then
    return 'invalida';
  end if;
  if v_cnpj is not null and v_cnpj !~ '^[0-9]{14}$' then v_cnpj := null; end if;
  if v_uf is not null and v_uf !~ '^[A-Z]{2}$' then v_uf := null; end if;
  if v_fonte !~ '^[a-z0-9_]{2,30}$' then v_fonte := 'planilha'; end if;

  if not v_opt and exists (
    select 1 from public.lead_suppression_list s
     where s.deleted_at is null
       and (s.phone_digits in (p_telefone, substr(p_telefone, 3))
            or (v_cnpj is not null and s.cnpj_digits = v_cnpj))) then
    v_opt := true;
  end if;

  select f.id into v_id from eva_base.ficha f
   where f.telefone = p_telefone or (v_cnpj is not null and f.cnpj = v_cnpj)
   order by (f.telefone = p_telefone) desc limit 1;

  if v_id is not null then
    update eva_base.ficha f set
      cnpj = coalesce(f.cnpj, v_cnpj),
      -- A Receita vence: dado vindo dela substitui o que veio do iFood ou da planilha.
      nome = case when v_rec and v_nome is not null then v_nome
                  else coalesce(nullif(f.nome, ''), v_nome) end,
      cidade = case when v_rec and v_cidade is not null then v_cidade
                    else coalesce(f.cidade, v_cidade) end,
      uf = case when v_rec and v_uf is not null then v_uf else coalesce(f.uf, v_uf) end,
      cnae = case when v_rec and v_cnae is not null then v_cnae else coalesce(f.cnae, v_cnae) end,
      email_valido = case when v_rec then coalesce(p_email_valido, false) else f.email_valido end,
      situacao_ativa = case when v_rec then p_situacao_ativa
                            else coalesce(f.situacao_ativa, p_situacao_ativa) end,
      dados_da_receita = f.dados_da_receita or v_rec,
      ifood_base_em = coalesce(p_ifood_base_em, f.ifood_base_em),
      tem_ifood = f.tem_ifood or coalesce(p_tem_ifood, false),
      is_mei = f.is_mei or coalesce(p_is_mei, false),
      fonte = case when f.tem_ifood or coalesce(p_tem_ifood, false) then 'ifood'
                   when f.fonte = 'receita' or v_fonte = 'receita' then 'receita'
                   else f.fonte end,
      fontes = (select coalesce(array_agg(distinct x order by x), '{}')
                  from unnest(f.fontes || array[v_fonte]) as x),
      opt_out = f.opt_out or v_opt,
      opt_out_em = case when not f.opt_out and v_opt then now() else f.opt_out_em end,
      atualizado_em = now()
     where f.id = v_id;
    if (select whatsapp_ativo from eva_base.ficha where id = v_id) is true then
      perform eva_base.atribuir_ordem(v_id);
    end if;
    return 'unida';
  end if;

  insert into eva_base.ficha (telefone, cnpj, nome, email_valido, cidade, uf, cnae, fonte, fontes, lote,
      tem_ifood, ifood_base_em, is_mei, opt_out, opt_out_em, situacao_ativa, dados_da_receita)
  values (p_telefone, v_cnpj, v_nome, v_rec and coalesce(p_email_valido, false), v_cidade, v_uf, v_cnae,
      v_fonte, array[v_fonte], left(p_lote, 80),
      coalesce(p_tem_ifood, false), p_ifood_base_em, coalesce(p_is_mei, false), v_opt,
      case when v_opt then now() end, p_situacao_ativa, v_rec)
  on conflict do nothing;
  if not found then return 'unida'; end if;  -- corrida com outra gravação: já existe
  return 'inserida';
end $$;

-- Dá à ficha a vez dela na rodada da sua cidade (P1 e P2): a fila alterna cidades porque cada
-- cidade tem uma ficha por "ordem".
create or replace function eva_base.atribuir_ordem(p_id bigint)
returns void language plpgsql set search_path = pg_catalog, eva_base as $$
declare
  v_f eva_base.ficha;
  v_n integer;
begin
  select * into v_f from eva_base.ficha where id = p_id;
  if v_f.id is null or v_f.faixa not in (1, 2) then return; end if;
  if v_f.ordem is not null then return; end if;
  insert into eva_base.cidade_ordem (faixa, uf, cidade, n)
  values (v_f.faixa, coalesce(v_f.uf, '--'), coalesce(v_f.cidade, '-'), 1)
  on conflict (faixa, uf, cidade) do update set n = eva_base.cidade_ordem.n + 1
  returning n into v_n;
  update eva_base.ficha set ordem = v_n where id = p_id;
end $$;

-- Reserva por 10 minutos quem vai ser checado: nunca quem já foi checado há menos de 90 dias,
-- nunca opt-out, nunca quem falhou 3 vezes. iFood primeiro, depois quem nunca foi checado e,
-- por último, quem passou dos 90 dias.
create or replace function eva_base.reservar_para_checar(p_limite integer)
returns table (id bigint, telefone text) language sql set search_path = pg_catalog, eva_base as $$
  with alvo as (
    select f.id from eva_base.ficha f
     where not f.opt_out and f.falhas < 3 and f.situacao_ativa is not false
       and (f.reservado_ate is null or f.reservado_ate < now())
       and (f.whatsapp_checado_em is null or f.whatsapp_checado_em < now() - interval '90 days')
     order by (f.whatsapp_checado_em is not null), (f.piloto is null),
              not exists (select 1 from eva_base.fila_alvo a
                           where (a.tipo = 'ddd' and a.chave = f.ddd)
                              or (a.tipo = 'cidade' and a.uf = f.uf and a.chave = upper(f.cidade))),
              f.tem_ifood desc, f.id
     limit greatest(1, least(coalesce(p_limite, 1), 50))
     for update skip locked)
  update eva_base.ficha f set reservado_ate = now() + interval '10 minutes'
    from alvo where f.id = alvo.id
  returning f.id, f.telefone;
$$;

-- Grava o resultado. Só vale se o número ainda não tem checagem dos últimos 90 dias.
create or replace function eva_base.registrar_checagem(p_id bigint, p_ativo boolean)
returns boolean language plpgsql set search_path = pg_catalog, eva_base as $$
declare v_n integer;
begin
  if p_ativo is null then return false; end if;
  update eva_base.ficha set whatsapp_ativo = p_ativo, whatsapp_checado_em = now(),
         falhas = 0, reservado_ate = null, atualizado_em = now()
   where id = p_id
     and (whatsapp_checado_em is null or whatsapp_checado_em < now() - interval '90 days');
  get diagnostics v_n = row_count;
  if v_n = 1 and p_ativo then
    update eva_base.ficha set ordem = null where id = p_id;  -- nova rodada se refez a checagem
    perform eva_base.atribuir_ordem(p_id);
  end if;
  return v_n = 1;
end $$;

create or replace function eva_base.registrar_falha(p_id bigint)
returns void language sql set search_path = pg_catalog, eva_base as $$
  update eva_base.ficha set falhas = least(falhas + 1, 100), reservado_ate = null,
         atualizado_em = now() where id = p_id;
$$;

create or replace function eva_base.liberar_reserva(p_ids bigint[])
returns void language sql set search_path = pg_catalog, eva_base as $$
  update eva_base.ficha set reservado_ate = null where id = any(p_ids);
$$;

-- Marca quem foi entregue a uma campanha (não repete o mesmo contato em 90 dias).
create or replace function eva_base.marcar_oferecidos(p_telefones text[])
returns integer language plpgsql set search_path = pg_catalog, eva_base as $$
declare v_n integer;
begin
  update eva_base.ficha set ultimo_disparo_em = now(), ultimo_contato_em = now(),
         disparos = disparos + 1, atualizado_em = now()
   where telefone = any(p_telefones);
  get diagnostics v_n = row_count;
  return v_n;
end $$;


-- ---------------------------------------------------------------- afinidade por produto
-- Nota de 0 a 100 por contato e produto, calculada por regras com pesos editáveis (cartão Base de
-- Leads). MobiMedical primeiro; os outros produtos já têm lugar, desligados. Canal de venda por
-- produto: 'distancia' (WhatsApp) é o único que a fila serve hoje; 'pap' (porta a porta) vem depois.
create table if not exists eva_base.produto (
  chave text primary key check (chave ~ '^[a-z0-9_]{2,30}$'),
  nome text not null,
  canal text not null default 'distancia' check (canal in ('distancia', 'pap')),
  ativo boolean not null default false,
  versao integer not null default 1
);
insert into eva_base.produto (chave, nome, canal, ativo) values
  ('mobimedical', 'MobiMedical', 'distancia', true),
  ('freemobi', 'FreeMobi', 'distancia', false),
  ('mobipedidos', 'Cardápio Digital', 'distancia', false),
  ('cruzeiro_do_sul', 'Cruzeiro do Sul', 'distancia', false)
on conflict (chave) do nothing;

create table if not exists eva_base.afinidade_regra (
  produto text not null references eva_base.produto (chave),
  tipo text not null check (tipo in ('base', 'email', 'cnae', 'cnae_b2b', 'porte', 'abertura', 'abertura_b2b', 'socios', 'ifood', 'ifood_b2b', 'regiao', 'regiao_b2b')),
  chave text not null,
  peso integer not null check (peso between -100 and 100),
  primary key (produto, tipo, chave),
  check (
    (tipo = 'base' and chave = 'base')
    or (tipo = 'email' and chave in ('mei', 'b2b'))
    or (tipo = 'cnae' and chave ~ '^[0-9]{2,7}$')
    or (tipo = 'cnae_b2b' and chave ~ '^[0-9]{2,7}$')
    or (tipo = 'porte' and chave in ('mei', 'me', 'epp', 'demais'))
    or (tipo = 'abertura' and chave in ('ate_1', '1_3', '3_5', '5_10', 'mais_10'))
    or (tipo = 'abertura_b2b' and chave in ('ate_1', '1_3', '3_5', '5_10', 'mais_10'))
    or (tipo = 'socios' and chave in ('1', '2', '3_mais'))
    or (tipo = 'ifood' and chave = 'sim')
    or (tipo = 'ifood_b2b' and chave = 'sim')
    or (tipo in ('regiao', 'regiao_b2b') and chave ~ '^([A-Z]{2}|[0-9]{2})$'))
);

-- Pesos iniciais conforme afinidade-mobimedical.md, seção 3. O endereço de e-mail não é guardado;
-- somente o booleano email_valido. A base 5 corresponde ao formato celular. MEI e B2B usam regras
-- separadas para CNAE, tempo, iFood e região; porte/sócios só pontuam B2B.
-- PONTO DE PARTIDA: a Diretoria ajusta no cartão Base de Leads e o resultado real recalibra.
insert into eva_base.afinidade_regra (produto, tipo, chave, peso) values
  ('mobimedical', 'base', 'base', 5),
  ('mobimedical', 'email', 'mei', 5),
  ('mobimedical', 'email', 'b2b', 10),
  ('mobimedical', 'cnae', '960', 45),
  ('mobimedical', 'cnae', '478', 45),
  ('mobimedical', 'cnae', '561', 45),
  ('mobimedical', 'cnae', '493', 45),
  ('mobimedical', 'cnae', '731', 45),
  ('mobimedical', 'cnae', '859', 45),
  ('mobimedical', 'cnae', '439', 45),
  ('mobimedical', 'cnae', '532', 45),
  ('mobimedical', 'cnae', '472', 45),
  ('mobimedical', 'cnae', '492', 45),
  ('mobimedical', 'cnae', '452', 45),
  ('mobimedical', 'cnae', '562', 45),
  ('mobimedical', 'cnae', '432', 45),
  ('mobimedical', 'cnae', '970', 45),
  ('mobimedical', 'cnae', '433', 45),
  ('mobimedical', 'cnae', '109', 45),
  ('mobimedical', 'cnae', '471', 45),
  ('mobimedical', 'cnae', '141', 45),
  ('mobimedical', 'cnae', '951', 45),
  ('mobimedical', 'cnae', '474', 45),
  ('mobimedical', 'cnae', '900', 45),
  ('mobimedical', 'cnae', '742', 45),
  ('mobimedical', 'cnae', '476', 45),
  ('mobimedical', 'cnae', '454', 45),
  ('mobimedical', 'cnae', '310', 45),
  ('mobimedical', 'cnae', '453', 45),
  ('mobimedical', 'cnae', '952', 45),
  ('mobimedical', 'cnae', '813', 45),
  ('mobimedical', 'cnae', '412', 45),
  ('mobimedical', 'cnae', '749', 45),
  ('mobimedical', 'cnae', '821', 25),
  ('mobimedical', 'cnae', '475', 25),
  ('mobimedical', 'cnae', '477', 25),
  ('mobimedical', 'cnae', '823', 25),
  ('mobimedical', 'cnae', '581', 25),
  ('mobimedical', 'cnae', '591', 25),
  ('mobimedical', 'cnae', '331', 25),
  ('mobimedical', 'cnae', '254', 25),
  ('mobimedical', 'cnae', '329', 25),
  ('mobimedical', 'cnae', '332', 25),
  ('mobimedical', 'cnae', '016', 25),
  ('mobimedical', 'cnae', '253', 25),
  ('mobimedical', 'cnae', '791', 25),
  ('mobimedical', 'cnae', '829', 25),
  ('mobimedical', 'cnae', '015', 25),
  ('mobimedical', 'cnae', '011', 25),
  ('mobimedical', 'cnae', '620', 25),
  ('mobimedical', 'cnae', '711', 25),
  ('mobimedical', 'cnae', '461', 25),
  ('mobimedical', 'cnae', '691', 25),
  ('mobimedical', 'cnae', '682', 25),
  ('mobimedical', 'cnae', '702', 25),
  ('mobimedical', 'cnae', '931', 25),
  ('mobimedical', 'cnae', '811', 25),
  ('mobimedical', 'cnae', '871', 9),
  ('mobimedical', 'cnae', '863', -100),
  ('mobimedical', 'cnae', '865', -100),
  ('mobimedical', 'cnae', '646', -100),
  ('mobimedical', 'abertura', 'ate_1', 9),
  ('mobimedical', 'abertura', '1_3', 15),
  ('mobimedical', 'abertura', '3_5', 14),
  ('mobimedical', 'abertura', '5_10', 11),
  ('mobimedical', 'abertura', 'mais_10', 6),
  ('mobimedical', 'ifood', 'sim', 10),
  ('mobimedical', 'regiao', '41', 20),
  ('mobimedical', 'regiao', '51', 20),
  ('mobimedical', 'cnae_b2b', '960', 30),
  ('mobimedical', 'cnae_b2b', '478', 30),
  ('mobimedical', 'cnae_b2b', '561', 30),
  ('mobimedical', 'cnae_b2b', '493', 30),
  ('mobimedical', 'cnae_b2b', '731', 17),
  ('mobimedical', 'cnae_b2b', '859', 30),
  ('mobimedical', 'cnae_b2b', '439', 30),
  ('mobimedical', 'cnae_b2b', '532', 30),
  ('mobimedical', 'cnae_b2b', '472', 30),
  ('mobimedical', 'cnae_b2b', '492', 30),
  ('mobimedical', 'cnae_b2b', '452', 30),
  ('mobimedical', 'cnae_b2b', '562', 30),
  ('mobimedical', 'cnae_b2b', '432', 30),
  ('mobimedical', 'cnae_b2b', '433', 30),
  ('mobimedical', 'cnae_b2b', '109', 30),
  ('mobimedical', 'cnae_b2b', '471', 30),
  ('mobimedical', 'cnae_b2b', '141', 30),
  ('mobimedical', 'cnae_b2b', '951', 30),
  ('mobimedical', 'cnae_b2b', '474', 30),
  ('mobimedical', 'cnae_b2b', '900', 30),
  ('mobimedical', 'cnae_b2b', '742', 30),
  ('mobimedical', 'cnae_b2b', '476', 30),
  ('mobimedical', 'cnae_b2b', '454', 30),
  ('mobimedical', 'cnae_b2b', '310', 30),
  ('mobimedical', 'cnae_b2b', '453', 30),
  ('mobimedical', 'cnae_b2b', '952', 30),
  ('mobimedical', 'cnae_b2b', '813', 30),
  ('mobimedical', 'cnae_b2b', '412', 30),
  ('mobimedical', 'cnae_b2b', '749', 30),
  ('mobimedical', 'cnae_b2b', '821', 17),
  ('mobimedical', 'cnae_b2b', '475', 17),
  ('mobimedical', 'cnae_b2b', '477', 17),
  ('mobimedical', 'cnae_b2b', '823', 17),
  ('mobimedical', 'cnae_b2b', '581', 17),
  ('mobimedical', 'cnae_b2b', '591', 17),
  ('mobimedical', 'cnae_b2b', '331', 17),
  ('mobimedical', 'cnae_b2b', '254', 17),
  ('mobimedical', 'cnae_b2b', '329', 17),
  ('mobimedical', 'cnae_b2b', '332', 17),
  ('mobimedical', 'cnae_b2b', '016', 17),
  ('mobimedical', 'cnae_b2b', '253', 17),
  ('mobimedical', 'cnae_b2b', '791', 17),
  ('mobimedical', 'cnae_b2b', '829', 17),
  ('mobimedical', 'cnae_b2b', '015', 17),
  ('mobimedical', 'cnae_b2b', '011', 17),
  ('mobimedical', 'cnae_b2b', '620', 17),
  ('mobimedical', 'cnae_b2b', '711', 17),
  ('mobimedical', 'cnae_b2b', '461', 17),
  ('mobimedical', 'cnae_b2b', '691', 17),
  ('mobimedical', 'cnae_b2b', '682', 17),
  ('mobimedical', 'cnae_b2b', '702', 17),
  ('mobimedical', 'cnae_b2b', '931', 17),
  ('mobimedical', 'cnae_b2b', '811', 17),
  ('mobimedical', 'cnae_b2b', '871', 6),
  ('mobimedical', 'cnae_b2b', '863', -100),
  ('mobimedical', 'cnae_b2b', '865', -100),
  ('mobimedical', 'cnae_b2b', '646', -100),
  ('mobimedical', 'abertura_b2b', 'ate_1', 6),
  ('mobimedical', 'abertura_b2b', '1_3', 10),
  ('mobimedical', 'abertura_b2b', '3_5', 9),
  ('mobimedical', 'abertura_b2b', '5_10', 7),
  ('mobimedical', 'abertura_b2b', 'mais_10', 4),
  ('mobimedical', 'porte', 'me', 10),
  ('mobimedical', 'porte', 'epp', 5),
  ('mobimedical', 'porte', 'demais', 2),
  ('mobimedical', 'socios', '1', 8),
  ('mobimedical', 'socios', '2', 15),
  ('mobimedical', 'socios', '3_mais', 15),
  ('mobimedical', 'ifood_b2b', 'sim', 5),
  ('mobimedical', 'regiao_b2b', '41', 15),
  ('mobimedical', 'regiao_b2b', '51', 15)
on conflict (produto, tipo, chave) do nothing;

create table if not exists eva_base.afinidade (
  ficha_id bigint not null references eva_base.ficha (id) on delete cascade,
  produto text not null references eva_base.produto (chave),
  nota smallint not null check (nota between 0 and 100),
  segmento text,
  prioridade smallint not null default 0 check (prioridade between 0 and 200),
  versao integer not null,
  calculado_em timestamptz not null default now(),
  primary key (ficha_id, produto)
);

-- DDD e cidades alvo da fila diária por produto (casam com os anúncios da mesma região).
create table if not exists eva_base.fila_alvo (
  produto text not null references eva_base.produto (chave),
  tipo text not null check (tipo in ('ddd', 'cidade')),
  uf text not null default '',
  chave text not null,
  primary key (produto, tipo, uf, chave),
  check ((tipo = 'ddd' and uf = '' and chave ~ '^[0-9]{2}$')
      or (tipo = 'cidade' and uf ~ '^[A-Z]{2}$' and chave ~ '^[A-Z0-9'' -]{2,80}$'))
);

create or replace function eva_base.calcular_nota(p_produto text, f eva_base.ficha)
returns smallint language sql stable set search_path = pg_catalog, eva_base as $$
  select greatest(0, least(100,
      coalesce((select sum(peso) from eva_base.afinidade_regra r
                 where r.produto = p_produto and r.tipo = 'base'), 0)
    + coalesce((select r.peso from eva_base.afinidade_regra r
                 where r.produto = p_produto and r.tipo = case when f.is_mei then 'cnae' else 'cnae_b2b' end
                   and f.cnae like r.chave || '%'
                 order by length(r.chave) desc limit 1), 0)
    + coalesce((select r.peso from eva_base.afinidade_regra r
                 where r.produto = p_produto and r.tipo = 'email'
                   and r.chave = case when f.is_mei then 'mei' else 'b2b' end
                   and f.email_valido), 0)
    + coalesce((select r.peso from eva_base.afinidade_regra r
                 where r.produto = p_produto and r.tipo = 'porte'
                   and r.chave = case when f.is_mei then 'mei' else coalesce(f.porte, '') end), 0)
    + coalesce((select r.peso from eva_base.afinidade_regra r
                 where r.produto = p_produto and r.tipo = case when f.is_mei then 'abertura' else 'abertura_b2b' end
                   and r.chave = case
                     when f.abertura_em is null then ''
                     when f.abertura_em > current_date - interval '1 year' then 'ate_1'
                     when f.abertura_em > current_date - interval '3 years' then '1_3'
                     when f.abertura_em > current_date - interval '5 years' then '3_5'
                     when f.abertura_em > current_date - interval '10 years' then '5_10'
                     else 'mais_10' end), 0)
    + coalesce((select r.peso from eva_base.afinidade_regra r
                 where r.produto = p_produto and r.tipo = 'socios'
                   and not f.is_mei
                   and r.chave = case when f.socios is null then ''
                     when f.socios >= 3 then '3_mais' else f.socios::text end), 0)
    + coalesce((select r.peso from eva_base.afinidade_regra r
                 where r.produto = p_produto and r.tipo = case when f.is_mei then 'ifood' else 'ifood_b2b' end and f.tem_ifood
                   and f.situacao_ativa is true), 0)
    + coalesce((select case
          when exists (
            select 1 from eva_base.fila_alvo a
             where a.produto = p_produto
               and ((a.tipo = 'ddd' and a.chave = f.ddd)
                 or (a.tipo = 'cidade' and a.uf = coalesce(f.uf, '')
                     and a.chave = upper(coalesce(f.cidade, '')))))
            then coalesce((select r.peso from eva_base.afinidade_regra r
                            where r.produto = p_produto
                              and r.tipo = case when f.is_mei then 'regiao' else 'regiao_b2b' end
                              and r.chave in (coalesce(f.uf, ''), f.ddd)
                            order by (r.chave = f.ddd) desc limit 1), m.peso_maximo)
          when exists (
            select 1 from eva_base.piloto p
            join eva_base.piloto_praca pp on pp.piloto = p.chave
             where p.ativo and p.produto = p_produto
               and f.ddd = any(pp.ddds) and f.cidade = any(pp.cidades) and f.uf = pp.uf)
            then round(m.peso_maximo * 0.60)
          else round(m.peso_maximo * 0.25)
        end
        from (select greatest(0, coalesce(max(r.peso), case when f.is_mei then 20 else 15 end)) as peso_maximo
                from eva_base.afinidade_regra r
               where r.produto = p_produto
                 and r.tipo = case when f.is_mei then 'regiao' else 'regiao_b2b' end) m), 0)
  ))::smallint;
$$;

-- Calcula a nota de um lote pequeno de fichas (a partir de p_apos). O job chama fora do horário de
-- pico, com limite baixo, e guarda o cursor; nunca se calcula tudo de uma vez.
create or replace function eva_base.calcular_lote(p_produto text, p_apos bigint, p_limite integer)
returns table (ultimo bigint, calculadas integer) language plpgsql set search_path = pg_catalog, eva_base as $$
declare
  v_versao integer;
  v_ultimo bigint := p_apos;
  v_n integer := 0;
begin
  select versao into v_versao from eva_base.produto where chave = p_produto and ativo;
  if v_versao is null then return query select p_apos, 0; return; end if;
  with alvo as (
    select f.* from eva_base.ficha f where f.id > p_apos order by f.id
     limit greatest(1, least(coalesce(p_limite, 500), 2000))),
  funil as (
    update eva_base.ficha f set funil = eva_base.funil_de(f.cnae)
      from alvo where f.id = alvo.id and f.funil is distinct from eva_base.funil_de(f.cnae)
    returning f.id),
  nota as (
    insert into eva_base.afinidade (ficha_id, produto, nota, segmento, prioridade, versao)
    select a.id, p_produto, eva_base.calcular_nota(p_produto, a),
           eva_base.segmento_de(p_produto, a.cnae),
           eva_base.prioridade(eva_base.calcular_nota(p_produto, a),
                               eva_base.segmento_ordem(p_produto, eva_base.segmento_de(p_produto, a.cnae))),
           v_versao
      from alvo a
    on conflict (ficha_id, produto) do update set nota = excluded.nota, segmento = excluded.segmento,
           prioridade = excluded.prioridade, versao = excluded.versao, calculado_em = now()
    returning ficha_id)
  select coalesce(max(ficha_id), p_apos), count(*)::integer into v_ultimo, v_n from nota;
  return query select v_ultimo, v_n;
end $$;

-- Troca TODAS as regras de um produto de uma vez e sobe a versão (as notas são refeitas aos poucos).
create or replace function eva_base.definir_regras(p_produto text, p_regras jsonb)
returns integer language plpgsql set search_path = pg_catalog, eva_base as $$
declare v_n integer;
begin
  if jsonb_typeof(p_regras) <> 'array' or jsonb_array_length(p_regras) > 200 then
    raise exception 'regras_invalidas' using errcode = '22023';
  end if;
  if not exists (select 1 from eva_base.produto where chave = p_produto) then
    raise exception 'produto_invalido' using errcode = '22023';
  end if;
  delete from eva_base.afinidade_regra where produto = p_produto;
  insert into eva_base.afinidade_regra (produto, tipo, chave, peso)
  select p_produto, e ->> 'tipo', e ->> 'chave', (e ->> 'peso')::integer
    from jsonb_array_elements(p_regras) e
  on conflict (produto, tipo, chave) do update set peso = excluded.peso;
  get diagnostics v_n = row_count;
  update eva_base.produto set versao = versao + 1 where chave = p_produto;
  return v_n;
end $$;

create or replace function eva_base.definir_alvos(p_produto text, p_alvos jsonb)
returns integer language plpgsql set search_path = pg_catalog, eva_base as $$
declare v_n integer;
begin
  if jsonb_typeof(p_alvos) <> 'array' or jsonb_array_length(p_alvos) > 50 then
    raise exception 'alvos_invalidos' using errcode = '22023';
  end if;
  if not exists (select 1 from eva_base.produto where chave = p_produto) then
    raise exception 'produto_invalido' using errcode = '22023';
  end if;
  delete from eva_base.fila_alvo where produto = p_produto;
  insert into eva_base.fila_alvo (produto, tipo, uf, chave)
  select p_produto, e ->> 'tipo', coalesce(e ->> 'uf', ''), e ->> 'chave'
    from jsonb_array_elements(p_alvos) e
  on conflict do nothing;
  get diagnostics v_n = row_count;
  return v_n;
end $$;

-- Atualiza a ficha com o que a Receita diz hoje (a Receita vence): situação, porte, abertura, sócios,
-- e nome, cidade, UF e atividade. Baixa na Receita tira o contato da fila (a faixa cai para P3).
-- Colunas da personalização em bases já criadas (idempotente).
alter table eva_base.ficha add column if not exists nome_fantasia text;
alter table eva_base.ficha add column if not exists razao_social text;
alter table eva_base.ficha add column if not exists primeiro_nome text;

-- A assinatura antiga (10 parâmetros) sai: com a nova, a chamada de 10 argumentos ficaria ambígua.
drop function if exists eva_base.atualizar_receita(
  text, boolean, text, date, integer, text, text, text, text, boolean);
drop function if exists eva_base.atualizar_receita(
  text, boolean, text, date, integer, text, text, text, text, boolean, text, text);
create or replace function eva_base.atualizar_receita(
  p_cnpj text, p_situacao_ativa boolean, p_porte text, p_abertura date, p_socios integer,
  p_nome text, p_cidade text, p_uf text, p_cnae text, p_email_valido boolean default false,
  p_nome_fantasia text default null, p_primeiro_nome text default null, p_razao_social text default null
) returns boolean language plpgsql set search_path = pg_catalog, eva_base as $$
declare v_n integer;
begin
  update eva_base.ficha f set
    situacao_ativa = p_situacao_ativa,
    dados_da_receita = true,
    receita_revisada_em = now(),
    porte = coalesce(p_porte, f.porte),
    abertura_em = coalesce(p_abertura, f.abertura_em),
    socios = coalesce(least(p_socios, 32000)::smallint, f.socios),
    email_valido = coalesce(p_email_valido, false),
    nome = coalesce(nullif(left(btrim(coalesce(p_nome, '')), 120), ''), f.nome),
    nome_fantasia = coalesce(nullif(left(btrim(coalesce(p_nome_fantasia, '')), 120), ''), f.nome_fantasia),
    razao_social = coalesce(nullif(left(btrim(coalesce(p_razao_social, '')), 150), ''), f.razao_social),
    -- Só letras: com dígito, sem sócio ou nome estranho fica nulo (nunca sobra o nome antigo) e nunca
    -- chega a uma mensagem de abertura.
    primeiro_nome = case
      when p_primeiro_nome ~ '^[A-Za-zÀ-ÖØ-öø-ÿ]{2,30}$' then initcap(lower(p_primeiro_nome))
      else null end,
    cidade = coalesce(nullif(left(btrim(coalesce(p_cidade, '')), 80), ''), f.cidade),
    uf = coalesce(nullif(upper(left(btrim(coalesce(p_uf, '')), 2)), ''), f.uf),
    cnae = coalesce(nullif(left(regexp_replace(coalesce(p_cnae, ''), '\D', '', 'g'), 7), ''), f.cnae),
    atualizado_em = now()
   where f.cnpj = p_cnpj;
  get diagnostics v_n = row_count;
  return v_n > 0;
end $$;
-- O drop acima perde os grants: repete o do papel do job (a função recriada não herda o de create-base-role.sql).
do $$
begin
  if exists (select 1 from pg_roles where rolname = 'lead_base_rw') then
    grant execute on function eva_base.atualizar_receita(
      text, boolean, text, date, integer, text, text, text, text, boolean, text, text, text)
      to lead_base_rw;
  end if;
end $$;


-- ---------------------------------------------------------------- segmentos, prioridade e funil
-- Tabela de segmentos EDITÁVEL pelo dono (nome, CNAEs, ordem e horário). A frente das Mensagens
-- variadas usa esta mesma tabela (eva_base.segmento) e as funções segmento_de, segmento_bonus e
-- prioridade: nada de segmento duplicado em outro lugar. A posição do segmento na ordem de venda
-- (da mais fácil para a mais difícil) vira um bônus na prioridade da fila: máximo - (ordem - 1) x passo,
-- ambos configuráveis (estado 'segmento_bonus'). Segmento sem CNAE é o genérico (pega o que sobra).
create or replace function eva_base.cnaes_validos(p_cnaes text[])
returns boolean language sql immutable set search_path = pg_catalog as $$
  select p_cnaes is not null and cardinality(p_cnaes) <= 30
     and not exists (select 1 from unnest(p_cnaes) c where c !~ '^[0-9]{2,7}$');
$$;

-- Horários de envio do segmento: "8-10,14-16" (horas cheias, sempre entre 8h e 20h, até 3 janelas).
create or replace function eva_base.horarios_validos(p_horarios text)
returns boolean language plpgsql immutable set search_path = pg_catalog as $$
declare v_part text; v_n integer := 0; v_ini integer; v_fim integer;
begin
  if p_horarios is null or p_horarios !~ '^[0-9]{1,2}-[0-9]{1,2}(,[0-9]{1,2}-[0-9]{1,2}){0,2}$' then
    return false;
  end if;
  foreach v_part in array string_to_array(p_horarios, ',') loop
    v_ini := split_part(v_part, '-', 1)::integer;
    v_fim := split_part(v_part, '-', 2)::integer;
    if v_ini < 8 or v_fim > 20 or v_ini >= v_fim then return false; end if;
    v_n := v_n + 1;
  end loop;
  return v_n between 1 and 3;
end $$;

create table if not exists eva_base.segmento (
  produto text not null references eva_base.produto (chave),
  chave text not null check (chave ~ '^[a-z0-9_]{2,40}$'),
  nome text not null check (char_length(btrim(nome)) between 2 and 60),
  cnaes text[] not null default '{}' check (eva_base.cnaes_validos(cnaes)),
  ordem integer not null check (ordem between 1 and 99),
  horarios text not null default '8-20' check (eva_base.horarios_validos(horarios)),
  ativo boolean not null default true,
  primary key (produto, chave)
);

-- Ordem aprovada pelo dono em 27/10 (MEI, da venda mais fácil para a mais difícil).
insert into eva_base.segmento (produto, chave, nome, cnaes, ordem, horarios) values
  ('mobimedical', 'beleza', 'Beleza e estética', '{9602}', 1, '8-10,14-16'),
  ('mobimedical', 'vendedor', 'Vendedor e revendedor autônomo', '{7319,4789}', 2, '8-20'),
  ('mobimedical', 'entregador', 'Entregador, motoboy, motorista e frete', '{5320,4930,4923,5229}', 3, '9-12,14-17'),
  ('mobimedical', 'restaurantes', 'Restaurantes, lanchonetes e marmitas (iFood)', '{5611,5612,5620}', 4, '14-17'),
  ('mobimedical', 'vestuario', 'Vestuário e varejo', '{4781,47}', 5, '8-20'),
  ('mobimedical', 'ensino', 'Ensino livre, aulas e personal', '{8599,8593,9313}', 6, '8-20'),
  ('mobimedical', 'obras', 'Obras e reformas', '{4399,433,4321,4322}', 7, '8-20'),
  ('mobimedical', 'generico', 'Demais de alta afinidade (genérico MEI)', '{}', 8, '8-20')
on conflict (produto, chave) do nothing;

-- Funil próprio: órgão público, partido e associação política NÃO são excluídos nem descartados.
-- Ficam marcados com o funil "publico_licitacao" (comercial de licitação e órgão público, para depois):
-- fora do disparo automático, mas guardados.
create table if not exists eva_base.funil_cnae (
  funil text not null check (funil in ('publico_licitacao')),
  prefixo text not null check (prefixo ~ '^[0-9]{2,7}$'),
  primary key (funil, prefixo)
);
insert into eva_base.funil_cnae (funil, prefixo) values
  ('publico_licitacao', '84'),
  ('publico_licitacao', '9492'),
  ('publico_licitacao', '9430')
on conflict do nothing;

create or replace function eva_base.funil_de(p_cnae text)
returns text language sql stable set search_path = pg_catalog, eva_base as $$
  select f.funil from eva_base.funil_cnae f
   where p_cnae is not null and p_cnae like f.prefixo || '%'
   order by length(f.prefixo) desc limit 1;
$$;

-- Segmento do contato: o de CNAE mais específico (prefixo mais longo); sem CNAE que case, o genérico.
create or replace function eva_base.segmento_de(p_produto text, p_cnae text)
returns text language sql stable set search_path = pg_catalog, eva_base as $$
  select s.chave from eva_base.segmento s
   where s.produto = p_produto and s.ativo
     and (cardinality(s.cnaes) = 0
          or exists (select 1 from unnest(s.cnaes) c where p_cnae like c || '%'))
   order by coalesce((select max(length(c)) from unnest(s.cnaes) c where p_cnae like c || '%'), 0) desc,
            s.ordem
   limit 1;
$$;

create or replace function eva_base.segmento_ordem(p_produto text, p_chave text)
returns integer language sql stable set search_path = pg_catalog, eva_base as $$
  select ordem from eva_base.segmento where produto = p_produto and chave = p_chave;
$$;

-- Bônus da posição: máximo - (ordem - 1) x passo, nunca abaixo de zero. Padrão: 20 e 3 por posição.
create or replace function eva_base.segmento_bonus(p_ordem integer)
returns integer language sql stable set search_path = pg_catalog, eva_base as $$
  select greatest(0,
    coalesce((select (valor ->> 'maximo')::integer from eva_base.estado where chave = 'segmento_bonus'), 20)
    - (greatest(coalesce(p_ordem, 99), 1) - 1)
      * coalesce((select (valor ->> 'passo')::integer from eva_base.estado where chave = 'segmento_bonus'), 3));
$$;

-- Prioridade da fila = nota de afinidade + bônus da posição do segmento (a fila ordena por ela).
-- Função de prioridade ÚNICA: a fila diária e as Mensagens variadas usam esta.
create or replace function eva_base.prioridade(p_nota integer, p_ordem integer)
returns integer language sql stable set search_path = pg_catalog, eva_base as $$
  select least(200, greatest(0, coalesce(p_nota, 0)) + eva_base.segmento_bonus(p_ordem));
$$;

-- Troca TODOS os segmentos de um produto de uma vez (nome, CNAEs, ordem e horário) e o bônus da posição.
-- Sobe a versão do produto: nota, segmento e prioridade são refeitos aos poucos, fora do pico.
create or replace function eva_base.definir_segmentos(
  p_produto text, p_segmentos jsonb, p_bonus_maximo integer, p_bonus_passo integer
) returns integer language plpgsql set search_path = pg_catalog, eva_base as $$
declare v_n integer;
begin
  if jsonb_typeof(p_segmentos) <> 'array' or jsonb_array_length(p_segmentos) not between 1 and 30 then
    raise exception 'segmentos_invalidos' using errcode = '22023';
  end if;
  if not exists (select 1 from eva_base.produto where chave = p_produto) then
    raise exception 'produto_invalido' using errcode = '22023';
  end if;
  if p_bonus_maximo not between 0 and 100 or p_bonus_passo not between 0 and 50 then
    raise exception 'bonus_invalido' using errcode = '22023';
  end if;
  delete from eva_base.segmento where produto = p_produto;
  insert into eva_base.segmento (produto, chave, nome, cnaes, ordem, horarios, ativo)
  select p_produto, e ->> 'chave', e ->> 'nome',
         coalesce((select array_agg(c) from jsonb_array_elements_text(e -> 'cnaes') c), '{}'),
         (e ->> 'ordem')::integer, coalesce(e ->> 'horarios', '8-20'),
         coalesce((e ->> 'ativo')::boolean, true)
    from jsonb_array_elements(p_segmentos) e;
  get diagnostics v_n = row_count;
  insert into eva_base.estado (chave, valor, atualizado_em)
  values ('segmento_bonus', jsonb_build_object('maximo', p_bonus_maximo, 'passo', p_bonus_passo), now())
  on conflict (chave) do update set valor = excluded.valor, atualizado_em = now();
  update eva_base.produto set versao = versao + 1 where chave = p_produto;
  return v_n;
end $$;

-- ---------------------------------------------------------------- piloto por praça
-- Piloto: fila pronta por praça (capital e região metropolitana) e segmento, só com nota mínima.
-- A fila fica PRONTA e o disparo continua DESLIGADO: nada aqui cria campanha nem envia mensagem.
create table if not exists eva_base.piloto (
  chave text primary key check (chave ~ '^[a-z0-9_]{2,40}$'),
  produto text not null references eva_base.produto (chave),
  nome text not null,
  segmentos text[] not null,
  meta_por_segmento integer not null default 5000 check (meta_por_segmento between 1 and 50000),
  nota_minima integer not null default 75 check (nota_minima between 0 and 100),
  ativo boolean not null default false
);
create table if not exists eva_base.piloto_praca (
  piloto text not null references eva_base.piloto (chave),
  praca text not null check (praca ~ '^[a-z0-9_]{2,40}$'),
  nome text not null,
  uf text not null check (uf ~ '^[A-Z]{2}$'),
  ddds text[] not null,
  cidades text[] not null,
  primary key (piloto, praca)
);
create table if not exists eva_base.fila_piloto (
  piloto text not null references eva_base.piloto (chave),
  ficha_id bigint not null references eva_base.ficha (id) on delete cascade,
  praca text not null,
  segmento text not null,
  entrou_em timestamptz not null default now(),
  primary key (piloto, ficha_id)
);
create index if not exists fila_piloto_grupo_idx on eva_base.fila_piloto (piloto, praca, segmento);

insert into eva_base.piloto (chave, produto, nome, segmentos, meta_por_segmento, nota_minima, ativo) values
  ('curitiba_porto_alegre', 'mobimedical', 'Piloto Curitiba e Porto Alegre',
   '{restaurantes,beleza,vendedor,entregador}', 5000, 75, true)
on conflict (chave) do nothing;
insert into eva_base.piloto_praca (piloto, praca, nome, uf, ddds, cidades) values
  ('curitiba_porto_alegre', 'curitiba', 'Curitiba e região metropolitana', 'PR', '{41}',
   '{CURITIBA,"SAO JOSE DOS PINHAIS",COLOMBO,PINHAIS,ARAUCARIA,"FAZENDA RIO GRANDE","ALMIRANTE TAMANDARE","CAMPO LARGO",PIRAQUARA,"CAMPINA GRANDE DO SUL",QUATRO BARRAS,MANDIRITUBA,"CAMPO MAGRO",BOCAIUVA DO SUL}'),
  ('curitiba_porto_alegre', 'porto_alegre', 'Porto Alegre e região metropolitana', 'RS', '{51}',
   '{"PORTO ALEGRE",CANOAS,GRAVATAI,VIAMAO,"NOVO HAMBURGO","SAO LEOPOLDO",ALVORADA,CACHOEIRINHA,"SAPUCAIA DO SUL",ESTEIO,GUAIBA,"ELDORADO DO SUL",CAMPO BOM,SAPIRANGA,"SANTO ANTONIO DA PATRULHA"}')
on conflict (piloto, praca) do nothing;

-- Marca a ficha como alvo do piloto (a checagem de WhatsApp atende o piloto primeiro).
create or replace function eva_base.marcar_piloto(p_cnpj text, p_piloto text)
returns void language sql set search_path = pg_catalog, eva_base as $$
  update eva_base.ficha set piloto = p_piloto, atualizado_em = now()
   where cnpj = p_cnpj and piloto is distinct from p_piloto;
$$;

-- Completa a fila do piloto: por praça e segmento, até a meta, só com WhatsApp confirmado há menos de
-- 90 dias, fora de opt-out e do funil de licitação, faixas P1 e P2, nota >= a mínima, sem disparo em 90
-- dias, nos DDDs e cidades da praça, da maior prioridade para a menor. Devolve como está cada grupo.
create or replace function eva_base.montar_piloto(p_piloto text)
returns table (praca text, segmento text, membros integer, meta integer)
language plpgsql set search_path = pg_catalog, eva_base as $$
declare
  v_p eva_base.piloto;
  v_pr eva_base.piloto_praca;
  v_seg text;
  v_atual integer;
begin
  select * into v_p from eva_base.piloto where chave = p_piloto and ativo;
  if v_p.chave is null then return; end if;
  for v_pr in select * from eva_base.piloto_praca where piloto = p_piloto order by praca loop
    foreach v_seg in array v_p.segmentos loop
      select count(*)::integer into v_atual from eva_base.fila_piloto fp
       where fp.piloto = p_piloto and fp.praca = v_pr.praca and fp.segmento = v_seg;
      if v_atual < v_p.meta_por_segmento then
        insert into eva_base.fila_piloto (piloto, ficha_id, praca, segmento)
        select p_piloto, f.id, v_pr.praca, v_seg
          from eva_base.ficha f
          join eva_base.afinidade a on a.ficha_id = f.id and a.produto = v_p.produto
         where f.whatsapp_ativo is true
           and f.whatsapp_checado_em > now() - interval '90 days'
           and not f.opt_out and f.funil is null and f.faixa in (1, 2)
           and f.cnpj is not null and f.ordem is not null
           and a.nota >= v_p.nota_minima and a.segmento = v_seg
           and f.uf = v_pr.uf and f.ddd = any (v_pr.ddds) and f.cidade = any (v_pr.cidades)
           and (f.ultimo_disparo_em is null or f.ultimo_disparo_em < now() - interval '90 days')
           and not exists (select 1 from eva_base.fila_piloto x where x.piloto = p_piloto and x.ficha_id = f.id)
         order by a.prioridade desc, f.ordem, f.id
         limit v_p.meta_por_segmento - v_atual
        on conflict do nothing;
      end if;
      select count(*)::integer into v_atual from eva_base.fila_piloto fp
       where fp.piloto = p_piloto and fp.praca = v_pr.praca and fp.segmento = v_seg;
      praca := v_pr.praca; segmento := v_seg; membros := v_atual; meta := v_p.meta_por_segmento;
      return next;
    end loop;
  end loop;
end $$;

-- ------------------------------------------------------------------ cadastro multi-fonte
-- Uma linha por CNPJ, com os contatos ao lado. `ficha` continua sendo a camada de operação do
-- WhatsApp (uma linha por celular); a junção entre as duas é por cnpj ou telefone.
-- Chaves canônicas em CONTRATO-EVA-BASE.md. Os dados da empresa vêm da Receita, a fonte mais recente;
-- as outras fontes somam contatos em empresa_email/empresa_telefone e registros em fonte_registro.

create table if not exists eva_base.empresa (
  cnpj text primary key check (cnpj ~ '^[0-9]{14}$'),
  razao_social text,
  nome_fantasia text,
  matriz boolean,
  situacao_cadastral text,
  situacao_em date,
  abertura_em date,
  cnae text,
  natureza_juridica text,
  porte text,
  capital_social numeric,
  is_mei boolean not null default false,
  optante_simples boolean not null default false,
  uf text,
  municipio text,
  cidade text,
  bairro text,
  cep text,
  -- Data do dado na fonte, não a da carga.
  coletado_em timestamptz not null,
  criado_em timestamptz not null default now(),
  atualizado_em timestamptz not null default now()
);
create index if not exists empresa_regiao_idx on eva_base.empresa (uf, municipio);
create index if not exists empresa_cnae_idx on eva_base.empresa (cnae);

-- O mesmo contato vindo de duas fontes são duas linhas, cada uma com origem e data. Contato que saiu
-- da fonte não é apagado: fica com o coletado_em antigo.
create table if not exists eva_base.empresa_email (
  cnpj text not null references eva_base.empresa (cnpj),
  email text not null check (email = lower(btrim(email)) and email ~ '^[^@\s]+@[^@\s]+\.[^@\s]+$'),
  fonte text not null check (fonte ~ '^[a-z0-9_]{1,40}$'),
  coletado_em timestamptz not null,
  primary key (cnpj, email, fonte)
);
create index if not exists empresa_email_email_idx on eva_base.empresa_email (email);

create table if not exists eva_base.empresa_telefone (
  cnpj text not null references eva_base.empresa (cnpj),
  telefone text not null check (telefone ~ '^55[1-9][0-9]([2-5][0-9]{7}|9[0-9]{8})$'),
  celular boolean generated always as (length(telefone) = 13) stored,
  fonte text not null check (fonte ~ '^[a-z0-9_]{1,40}$'),
  coletado_em timestamptz not null,
  primary key (cnpj, telefone, fonte)
);
create index if not exists empresa_telefone_telefone_idx on eva_base.empresa_telefone (telefone);

-- Quem trouxe cada chave e quando. Aceita e-mail ou telefone sem CNPJ conhecido (listas, site);
-- `dados` guarda o que a fonte tem além das colunas acima (na Receita fica vazio).
create table if not exists eva_base.fonte_registro (
  chave_tipo text not null check (chave_tipo in ('cnpj', 'email', 'telefone')),
  chave text not null,
  fonte text not null check (fonte ~ '^[a-z0-9_]{1,40}$'),
  coletado_em timestamptz not null,
  lote text,
  dados jsonb not null default '{}'::jsonb,
  primary key (chave_tipo, chave, fonte)
);

-- Fila própria: a de e-mail anda em ciclo pelas mesmas cidades, a carga passa uma vez por município.
-- Depois de uma nova importação da Receita: update eva_base.carga_receita_fila set ultima_execucao = null.
create table if not exists eva_base.carga_receita_fila (
  uf text not null,
  municipio text not null,
  descricao text,
  ativo boolean not null default true,
  ultima_execucao timestamptz,
  ultima_duracao_ms integer,
  ultimo_total integer,
  primary key (uf, municipio)
);

-- Telefone canônico (55 + DDD + número), ou null. Mesma regra de normalizeMobile em
-- postgres-adapter.mjs para celular (8 dígitos de 6 a 9 ganham o nono dígito); aqui o fixo também fica.
create or replace function eva_base.normalizar_telefone(p_ddd text, p_numero text)
returns text
language sql
immutable
as $$
  select '55' || d || n
  from (
    select ltrim(regexp_replace(coalesce(p_ddd, ''), '[^0-9]', '', 'g'), '0') as d,
      case
        when btrim(p_numero) ~ '^[6-9][0-9]{7}$' then '9' || btrim(p_numero)
        when btrim(p_numero) ~ '^(9[0-9]{8}|[2-5][0-9]{7})$' then btrim(p_numero)
      end as n
  ) x
  where n !~ '^(.)\1+$'
    and d = any (string_to_array('11 12 13 14 15 16 17 18 19 21 22 24 27 28 31 32 33 34 35 37 38 41 42 '
      || '43 44 45 46 47 48 49 51 53 54 55 61 62 63 64 65 66 67 68 69 71 73 74 75 77 79 81 82 83 84 85 '
      || '86 87 88 89 91 92 93 94 95 96 97 98 99', ' '))
$$;

-- Enche a fila com os municípios de uma UF. Pula de valor em valor no índice uf + municipio, sem
-- varrer a tabela. Devolve quantos entraram; quem já está na fila não muda.
create or replace function eva_base.enfileirar_carga_receita(p_uf text)
returns integer
language plpgsql
as $$
declare v_total integer;
begin
  with recursive m(municipio) as (
    (select e.municipio from public.receita_estabelecimentos e
      where e.uf = p_uf and e.municipio is not null order by e.municipio limit 1)
    union all
    select (select e.municipio from public.receita_estabelecimentos e
      where e.uf = p_uf and e.municipio > m.municipio order by e.municipio limit 1)
    from m where m.municipio is not null
  )
  insert into eva_base.carga_receita_fila (uf, municipio, descricao)
    select p_uf, m.municipio, r.descricao
    from m
    left join public.receita_municipios r on r.codigo = m.municipio
    where m.municipio is not null
    on conflict do nothing;
  get diagnostics v_total = row_count;
  return v_total;
end;
$$;

-- Carrega um município da Receita (usa o índice uf + municipio): os CNPJs ativos e os que já estão em
-- empresa, para a baixa de quem deixou de ser ativo chegar ao cadastro. Pode repetir: só regrava o que
-- veio de importação mais nova. Devolve o total de empresas lidas.
create or replace function eva_base.carregar_receita_municipio(p_uf text, p_municipio text)
returns integer
language plpgsql
as $$
declare v_total integer; v_inicio timestamptz := clock_timestamp();
begin
  drop table if exists tmp_carga_receita;
  create temp table tmp_carga_receita on commit drop as
    select e.cnpj_digits as cnpj, emp.razao_social, e.nome_fantasia, e.matriz_filial = '1' as matriz,
      e.situacao_cadastral, e.data_situacao_cadastral as situacao_em, e.data_inicio_atividade as abertura_em,
      e.cnae_fiscal_principal as cnae, emp.natureza_juridica,
      case when s.opcao_mei = 'S' and s.data_exclusao_mei is null then 'mei'
        when emp.porte_empresa = '01' then 'me'
        when emp.porte_empresa = '03' then 'epp'
        when emp.porte_empresa = '05' then 'demais'
      end as porte,
      emp.capital_social,
      coalesce(s.opcao_mei = 'S' and s.data_exclusao_mei is null, false) as is_mei,
      coalesce(s.opcao_simples = 'S' and s.data_exclusao_simples is null, false) as optante_simples,
      e.uf, e.municipio, m.descricao as cidade, e.bairro, e.cep,
      e.email, e.ddd1, e.telefone1, e.ddd2, e.telefone2,
      coalesce(e.updated_at, e.imported_at, now()) as coletado_em
    from public.receita_estabelecimentos e
    left join public.receita_empresas emp on emp.cnpj_basico = e.cnpj_basico
    left join public.receita_simples s on s.cnpj_basico = e.cnpj_basico
    left join public.receita_municipios m on m.codigo = e.municipio
    where e.uf = p_uf and e.municipio = p_municipio and e.cnpj_digits ~ '^[0-9]{14}$'
      and (e.situacao_cadastral = '02'
        or exists (select 1 from eva_base.empresa x where x.cnpj = e.cnpj_digits));
  get diagnostics v_total = row_count;

  insert into eva_base.empresa (cnpj, razao_social, nome_fantasia, matriz, situacao_cadastral, situacao_em,
      abertura_em, cnae, natureza_juridica, porte, capital_social, is_mei, optante_simples, uf, municipio,
      cidade, bairro, cep, coletado_em)
    select cnpj, razao_social, nome_fantasia, matriz, situacao_cadastral, situacao_em,
      abertura_em, cnae, natureza_juridica, porte, capital_social, is_mei, optante_simples, uf, municipio,
      cidade, bairro, cep, coletado_em
    from tmp_carga_receita
    on conflict (cnpj) do update set
      razao_social = excluded.razao_social, nome_fantasia = excluded.nome_fantasia,
      matriz = excluded.matriz, situacao_cadastral = excluded.situacao_cadastral,
      situacao_em = excluded.situacao_em, abertura_em = excluded.abertura_em, cnae = excluded.cnae,
      natureza_juridica = excluded.natureza_juridica, porte = excluded.porte,
      capital_social = excluded.capital_social, is_mei = excluded.is_mei,
      optante_simples = excluded.optante_simples, uf = excluded.uf, municipio = excluded.municipio,
      cidade = excluded.cidade, bairro = excluded.bairro, cep = excluded.cep,
      coletado_em = excluded.coletado_em, atualizado_em = now()
    where eva_base.empresa.coletado_em < excluded.coletado_em;

  insert into eva_base.empresa_email (cnpj, email, fonte, coletado_em)
    select cnpj, lower(btrim(email)), 'receita', coletado_em
    from tmp_carga_receita
    where lower(btrim(email)) ~ '^[^@\s]+@[^@\s]+\.[^@\s]+$'
    on conflict (cnpj, email, fonte) do update set coletado_em = excluded.coletado_em
    where eva_base.empresa_email.coletado_em < excluded.coletado_em;

  insert into eva_base.empresa_telefone (cnpj, telefone, fonte, coletado_em)
    select distinct t.cnpj, f.telefone, 'receita', t.coletado_em
    from tmp_carga_receita t
    cross join lateral (values (eva_base.normalizar_telefone(t.ddd1, t.telefone1)),
      (eva_base.normalizar_telefone(t.ddd2, t.telefone2))) f (telefone)
    where f.telefone is not null
    on conflict (cnpj, telefone, fonte) do update set coletado_em = excluded.coletado_em
    where eva_base.empresa_telefone.coletado_em < excluded.coletado_em;

  insert into eva_base.fonte_registro (chave_tipo, chave, fonte, coletado_em)
    select 'cnpj', cnpj, 'receita', coletado_em
    from tmp_carga_receita
    on conflict (chave_tipo, chave, fonte) do update set coletado_em = excluded.coletado_em
    where eva_base.fonte_registro.coletado_em < excluded.coletado_em;

  update eva_base.carga_receita_fila
    set ultima_execucao = now(), ultimo_total = v_total,
        ultima_duracao_ms = (extract(epoch from clock_timestamp() - v_inicio) * 1000)::integer
    where uf = p_uf and municipio = p_municipio;
  return v_total;
end;
$$;

-- Piloto: Curitiba. Para o resto do país: select eva_base.enfileirar_carga_receita('PR'), uma UF por vez.
insert into eva_base.carga_receita_fila (uf, municipio, descricao)
  values ('PR', '7535', 'CURITIBA')
  on conflict do nothing;

commit;
