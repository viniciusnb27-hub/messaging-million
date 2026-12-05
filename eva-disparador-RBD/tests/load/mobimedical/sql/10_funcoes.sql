-- Carga MobiMedical (licitação), parte 10: trava de ambiente e funções.
--
-- Roda SÓ na homologação (tvgxoxlpdpwxbndlncdy). Mesma trava do seed
-- (scripts/homolog/sql/00_trava_e_ajudantes.sql): o banco precisa ter o
-- marcador eva_environment_marker = 'eva-homolog:tvgxoxlpdpwxbndlncdy' no Vault.
-- A produção não tem esse marcador, então nada aqui roda lá. O Postgres
-- descartável do volume 20x (VPS, container apagado no fim) usa o marcador
-- 'eva-carga-descartavel:local'.
--
-- Tudo o que esta carga cria fica identificável e removível:
--   * schema `carga` (funções auxiliares; some no 90_limpar.sql);
--   * ids no formato c4a0DDDD-0000-4000-8000-NNNNNNNNNNNN (o seed usa e7a0...);
--   * e-mails carga<n>@eva-homolog.test, telefones 55419 1xxxxxxx,
--     CPFs com raiz 8xxxxxxxx (o seed usa 900xxxxxx).

do $trava$
declare
  v_marker text;
begin
  select s.description into v_marker from vault.secrets s where s.name = 'eva_environment_marker';
  if coalesce(v_marker, '') not in ('eva-homolog:tvgxoxlpdpwxbndlncdy', 'eva-carga-descartavel:local') then
    raise exception 'TRAVA_CARGA: este banco não é a homologação EVA (marcador ausente ou diferente)';
  end if;
end
$trava$;

create schema if not exists carga;
revoke all on schema carga from public, anon, authenticated;

-- Trava reutilizável: cada lote chama de novo antes de gravar.
create or replace function carga.assert_homolog()
returns void
language plpgsql
set search_path = ''
as $$
begin
  if coalesce((select s.description from vault.secrets s where s.name = 'eva_environment_marker'), '')
       not in ('eva-homolog:tvgxoxlpdpwxbndlncdy', 'eva-carga-descartavel:local') then
    raise exception 'TRAVA_CARGA: este banco não é a homologação EVA';
  end if;
end;
$$;

-- Id fixo da carga: c4a0DDDD-0000-4000-8000-NNNNNNNNNNNN.
create or replace function carga.id(p_dom integer, p_n bigint)
returns uuid
language sql
immutable
set search_path = ''
as $$
  select ('c4a0' || lpad(p_dom::text, 4, '0') || '-0000-4000-8000-' || lpad(p_n::text, 12, '0'))::uuid
$$;

-- CPF fictício válido com raiz 8xxxxxxxx (até 99.999.999 vidas).
create or replace function carga.cpf(p_n bigint)
returns text
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_base text := '8' || lpad(p_n::text, 8, '0');
  v_sum integer := 0;
  v_d1 integer;
  v_d2 integer;
begin
  for i in 1..9 loop
    v_sum := v_sum + substr(v_base, i, 1)::integer * (11 - i);
  end loop;
  v_d1 := (v_sum * 10) % 11;
  if v_d1 = 10 then v_d1 := 0; end if;
  v_sum := 0;
  for i in 1..9 loop
    v_sum := v_sum + substr(v_base, i, 1)::integer * (12 - i);
  end loop;
  v_sum := v_sum + v_d1 * 2;
  v_d2 := (v_sum * 10) % 11;
  if v_d2 = 10 then v_d2 := 0; end if;
  return v_base || v_d1::text || v_d2::text;
end;
$$;

-- Celular fictício: 55 41 9 1xxxxxxx (o seed usa 9 0000xxxx).
create or replace function carga.fone(p_n bigint)
returns text
language sql
immutable
set search_path = ''
as $$
  select '55419' || lpad((10000000 + p_n)::text, 8, '0')
$$;

-- Mistura de planos por titular (t % 20): 40% Individual, 25% Duplo, 35% Familiar.
-- Média 1,95 vida por titular (IBGE 2022: 2,79 moradores por domicílio; nem todo
-- morador entra no plano).
create or replace function carga.plano(p_t bigint)
returns table (code text, offer_n integer, cents integer, vidas integer)
language sql
immutable
set search_path = ''
as $$
  select * from (values
    ('INDIVIDUAL', 1, 3990, 1),
    ('DUAL', 2, 5990, 2),
    ('FAMILY', 3, 8990, 3)
  ) as p(code, offer_n, cents, vidas)
  where p.code = case when p_t % 20 < 8 then 'INDIVIDUAL' when p_t % 20 < 13 then 'DUAL' else 'FAMILY' end
$$;
