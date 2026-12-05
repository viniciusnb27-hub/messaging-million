-- Registro de contato da Base de Leads (Frente C, Trem 1). Cofre, banco mega_data, schema eva_base.
-- NÃO foi aplicado: a coordenação aplica em lote, como superusuário, no container
-- yatta-cofre-postgres-1. Aditivo e idempotente; nenhuma tabela existente é alterada.
--
-- Guarda cada envio de e-mail e de WhatsApp feito pela EVA, pelas chaves canônicas do contrato
-- (CONTRATO-EVA-BASE.md): e-mail em minúsculas, telefone 55+DDD+número. A fila de disparo da base
-- consulta eva_base.ultimo_contato para não repetir contato em menos de 90 dias.
-- Quem grava: eva-contato-sync-job.mjs (modo pull da EVA). Um envio = uma linha (origem + origem_id).

begin;

create schema if not exists eva_base;

create table if not exists eva_base.contato_registro (
  id bigint generated always as identity primary key,
  chave_tipo text not null check (chave_tipo in ('email', 'telefone')),
  chave text not null check (chave <> '' and chave = btrim(chave)),
  cnpj text check (cnpj is null or cnpj ~ '^[0-9]{14}$'),
  canal text not null check (canal in ('email', 'whatsapp', 'sms', 'ligacao')),
  campanha text,
  enviado_em timestamptz not null,
  resultado text not null default 'enviado',
  origem text not null default 'eva',
  origem_id text not null,
  registrado_em timestamptz not null default now(),
  constraint contato_registro_chave_formato check (
    (chave_tipo = 'email' and chave = lower(chave) and position('@' in chave) > 1)
    or (chave_tipo = 'telefone' and chave ~ '^55[0-9]{10,11}$')
  ),
  constraint contato_registro_origem_unica unique (origem, origem_id)
);

create index if not exists contato_registro_chave_idx
  on eva_base.contato_registro (chave, canal, enviado_em desc);
create index if not exists contato_registro_cnpj_idx
  on eva_base.contato_registro (cnpj, enviado_em desc) where cnpj is not null;
create index if not exists contato_registro_campanha_idx
  on eva_base.contato_registro (campanha, enviado_em desc) where campanha is not null;

-- Cursor do pull (uma linha por origem). O job só avança depois de gravar o lote.
create table if not exists eva_base.contato_sync_cursor (
  origem text primary key,
  enviado_em timestamptz not null,
  origem_id text not null,
  atualizado_em timestamptz not null default now()
);

-- Último contato por chave e canal. A fila filtra assim (90 dias, sem repetir):
--   where not exists (select 1 from eva_base.ultimo_contato u
--                     where u.chave = <chave> and u.canal in (<canal>, 'todos')
--                       and u.enviado_em > now() - interval '90 days')
-- Aceite 'todos' só para comparar entre canais; o registro grava o canal real do envio.
create or replace view eva_base.ultimo_contato as
select distinct on (chave, canal)
  chave_tipo, chave, cnpj, canal, campanha, enviado_em, resultado
from eva_base.contato_registro
order by chave, canal, enviado_em desc, id desc;

do $$
begin
  if exists (select 1 from pg_roles where rolname = 'lead_base_rw') then
    grant select, insert, update on eva_base.contato_registro, eva_base.contato_sync_cursor
      to lead_base_rw;
    grant select on eva_base.ultimo_contato to lead_base_rw;
  end if;
  if exists (select 1 from pg_roles where rolname = 'lead_data_api_ro') then
    grant select on eva_base.contato_registro, eva_base.ultimo_contato to lead_data_api_ro;
  end if;
end $$;

commit;
