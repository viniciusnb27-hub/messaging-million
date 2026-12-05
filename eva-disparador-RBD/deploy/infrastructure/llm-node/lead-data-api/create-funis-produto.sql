-- Três funis na mesma base (Cofre, banco mega_data): MobiMedical, FreeMobi e Cardápio Digital.
-- NÃO foi aplicado. Rodar como superusuário no container yatta-cofre-postgres-1, com backup antes,
-- nesta ordem: create-base-schema.sql (atualiza as funções) e depois este arquivo.
-- Pode rodar de novo. Não envia mensagem nem liga job.
--
-- Regras do dono (07/11/2026):
--   * A base é uma só para a Eva: quem compra um produto continua apto a receber os outros.
--   * Dentro da cidade, dois grupos: MEI e empresa.
--   * iFood é sinal de WhatsApp da loja: preferencial em FreeMobi e Cardápio Digital. O Cardápio
--     Digital só dispara para quem tem iFood.
--   * Começa em Curitiba e abre as cidades do DDD 41 aos poucos, pelos alvos de cada produto, porque
--     os chips estão aquecendo com DDD 41. Anúncios seguem para o Brasil todo: alvo só controla disparo.

begin;

-- Produto: Cardápio Digital é o nome de venda da chave mobipedidos.
alter table eva_base.produto add column if not exists so_ifood boolean not null default false;
update eva_base.produto set nome = 'Cardápio Digital', so_ifood = true, ativo = true
 where chave = 'mobipedidos';
update eva_base.produto set ativo = true where chave = 'freemobi';

-- Fonte nova entra por cadastro, sem mudar a estrutura. A marca fica em ficha.fontes.
create table if not exists eva_base.fonte (
  chave text primary key check (chave ~ '^[a-z0-9_]{2,30}$'),
  nome text not null,
  base_em date,
  ativa boolean not null default true
);
insert into eva_base.fonte (chave, nome) values
  ('receita', 'Receita Federal'),
  ('ifood', 'Clientes iFood'),
  ('planilha', 'Planilha importada')
on conflict (chave) do nothing;

alter table eva_base.ficha drop constraint if exists ficha_fonte_check;
alter table eva_base.ficha add constraint ficha_fonte_check check (fonte ~ '^[a-z0-9_]{2,30}$');

-- Grupo dentro da cidade.
alter table eva_base.ficha add column if not exists tipo_pessoa text
  generated always as (case when is_mei then 'mei' else 'empresa' end) stored;
create index if not exists ficha_cidade_tipo_idx on eva_base.ficha (uf, cidade, tipo_pessoa);

-- P2 passa a aceitar empresa ativa: antes só MEI, e empresa sem iFood nunca entrava na fila.
-- A coluna é calculada, então só muda recriando. Os índices que dependem dela voltam logo abaixo.
do $$
begin
  if pg_get_expr(
       (select d.adbin from pg_attrdef d
          join pg_attribute a on a.attrelid = d.adrelid and a.attnum = d.adnum
         where a.attrelid = 'eva_base.ficha'::regclass and a.attname = 'faixa'),
       'eva_base.ficha'::regclass) not like '%is_mei OR%'
     and exists (select 1 from pg_attribute
                  where attrelid = 'eva_base.ficha'::regclass and attname = 'faixa') then
    alter table eva_base.ficha drop column faixa;
    alter table eva_base.ficha add column faixa smallint generated always as (
      case
        when opt_out then 3
        when whatsapp_ativo is true and tem_ifood and situacao_ativa is true then 1
        when whatsapp_ativo is true and situacao_ativa is not false
             and (is_mei or situacao_ativa is true) then 2
        else 3
      end) stored;
  end if;
end $$;
create index if not exists ficha_fila_idx on eva_base.ficha (faixa, ordem, id)
  where whatsapp_ativo is true and not opt_out;
create index if not exists ficha_painel_idx on eva_base.ficha (fonte, faixa);

-- Nota de FreeMobi e Cardápio Digital: iFood pesa mais, para empresa e para MEI. Pesos editáveis no cartão.
insert into eva_base.afinidade_regra (produto, tipo, chave, peso) values
  ('freemobi', 'base', 'base', 10),
  ('freemobi', 'ifood', 'sim', 40),
  ('freemobi', 'ifood_b2b', 'sim', 40),
  ('mobipedidos', 'base', 'base', 10),
  ('mobipedidos', 'ifood', 'sim', 40),
  ('mobipedidos', 'ifood_b2b', 'sim', 40)
on conflict (produto, tipo, chave) do nothing;

insert into eva_base.segmento (produto, chave, nome, cnaes, ordem, horarios) values
  ('freemobi', 'alimentacao', 'Restaurantes, lanchonetes e marmitas', '{5611,5612,5620}', 1, '14-17'),
  ('freemobi', 'generico', 'Demais', '{}', 2, '8-20'),
  ('mobipedidos', 'alimentacao', 'Restaurantes, lanchonetes e marmitas', '{5611,5612,5620}', 1, '14-17'),
  ('mobipedidos', 'generico', 'Demais com iFood', '{}', 2, '8-20')
on conflict (produto, chave) do nothing;

-- Primeira praça dos três funis. Para abrir outra cidade do DDD 41, inclua o alvo no cartão Base de
-- Leads ou aqui, e rode montar_fichas_cidade para ela.
insert into eva_base.fila_alvo (produto, tipo, uf, chave) values
  ('mobimedical', 'cidade', 'PR', 'CURITIBA'),
  ('freemobi', 'cidade', 'PR', 'CURITIBA'),
  ('mobipedidos', 'cidade', 'PR', 'CURITIBA')
on conflict do nothing;

-- Leva empresas de um município para a ficha, em lotes, com o celular mais recente de cada CNPJ.
-- Devolve o último CNPJ processado para continuar de onde parou. Não checa WhatsApp nem envia nada.
-- Uso: select * from eva_base.montar_fichas_cidade('PR', '7535', '', 2000);
create or replace function eva_base.montar_fichas_cidade(
  p_uf text, p_municipio text, p_apos text default '', p_limite integer default 2000
) returns table (ultimo_cnpj text, processadas integer)
language plpgsql set search_path = pg_catalog, eva_base, public as $$
declare
  v record;
  v_n integer := 0;
  v_ultimo text := coalesce(p_apos, '');
begin
  for v in
    select e.cnpj, e.razao_social, e.nome_fantasia, e.cidade, e.uf, e.cnae, e.is_mei,
           e.situacao_cadastral, t.telefone,
           exists (select 1 from eva_base.empresa_telefone i
                    where i.cnpj = e.cnpj and i.fonte = 'ifood') as tem_ifood,
           exists (select 1 from eva_base.empresa_email m where m.cnpj = e.cnpj) as tem_email
      from eva_base.empresa e
      join lateral (
        select x.telefone from eva_base.empresa_telefone x
         where x.cnpj = e.cnpj and x.celular
         order by x.coletado_em desc nulls last limit 1) t on true
     where e.uf = p_uf and e.municipio = p_municipio and e.cnpj > coalesce(p_apos, '')
     order by e.cnpj
     limit greatest(1, least(coalesce(p_limite, 2000), 5000))
  loop
    perform eva_base.upsert_ficha(
      v.telefone, v.cnpj, coalesce(nullif(v.nome_fantasia, ''), v.razao_social), v.cidade, v.uf, v.cnae,
      'receita', v.tem_ifood, coalesce(v.is_mei, false), false,
      'cidade:' || p_uf || ':' || p_municipio,
      v.situacao_cadastral = '02', true, null, v.tem_email);
    v_n := v_n + 1;
    v_ultimo := v.cnpj;
  end loop;
  return query select v_ultimo, v_n;
end $$;

grant execute on function eva_base.montar_fichas_cidade(text, text, text, integer) to lead_base_rw;
grant select on eva_base.fonte to lead_base_rw;

commit;
