-- Teto diário de e-mail de marketing por empresa para aquecer o domínio de envio (flag
-- eva.email_aquecimento_teto, nasce DESLIGADA). Domínio novo que dispara volume de uma vez
-- queima reputação; o teto limita quantos e-mails de marketing a fila reivindica por dia.
--
--   1. private.eva_email_warmup_settings: teto diário por empresa. Sem linha, vale 200/dia.
--   2. private.eva_email_warmup_remaining(empresa): null com a flag desligada (sem limite);
--      senão quantos marketing ainda cabem hoje (dia de America/Sao_Paulo), contando aceitos
--      hoje e os que estão em envio (reivindicados hoje).
--   3. claim_email_delivery_outbox: mesma assinatura e mesmo corpo da versão anterior, mais o
--      corte do teto para category = 'marketing'. Transacional e teste nunca são limitados.
--
-- Nenhuma linha existente muda. Nada é enviado por esta migration.

-- padrao-eva: nome-livre claim_email_delivery_outbox já existe com este nome e assinatura (chamada pelo worker)

-- dono: Ederson liga eva.email_aquecimento_teto e ajusta daily_cap em
-- private.eva_email_warmup_settings conforme o aquecimento do domínio.

-- SECURITY DEFINER (justificativa): claim_email_delivery_outbox já era DEFINER (a fila é
-- reivindicada só pelo worker com service_role); a função private é SECURITY INVOKER, lê a
-- configuração no schema private, tem search_path vazio e nenhum GRANT além do dono.

begin;

insert into private.eva_feature_flag_defaults (flag_key, enabled)
values ('eva.email_aquecimento_teto', false)
on conflict (flag_key) do nothing;

create table if not exists private.eva_email_warmup_settings (
  empresa_id uuid primary key references public.crm_empresas(id) on delete cascade,
  daily_cap integer not null default 200 check (daily_cap between 1 and 100000),
  updated_at timestamptz not null default now()
);
alter table private.eva_email_warmup_settings enable row level security;
revoke all on table private.eva_email_warmup_settings from public, anon, authenticated;
grant select, insert, update, delete on table private.eva_email_warmup_settings to service_role;
drop policy if exists eva_email_warmup_settings_service_role
  on private.eva_email_warmup_settings;
create policy eva_email_warmup_settings_service_role
  on private.eva_email_warmup_settings
  for all to service_role using (true) with check (true);

create or replace function private.eva_email_warmup_remaining(p_empresa_id uuid)
returns integer
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_flag boolean;
  v_cap integer;
  v_day_start timestamptz;
  v_used integer;
begin
  select coalesce(
    (select o.enabled from private.eva_feature_flag_overrides o
      where o.empresa_id = p_empresa_id and o.flag_key = 'eva.email_aquecimento_teto'),
    (select d.enabled from private.eva_feature_flag_defaults d
      where d.flag_key = 'eva.email_aquecimento_teto'),
    false
  ) into v_flag;
  if not v_flag then
    return null;
  end if;
  select s.daily_cap into v_cap
  from private.eva_email_warmup_settings s
  where s.empresa_id = p_empresa_id;
  v_cap := coalesce(v_cap, 200);
  v_day_start := date_trunc('day', now() at time zone 'America/Sao_Paulo')
    at time zone 'America/Sao_Paulo';
  select count(*) into v_used
  from public.email_delivery_outbox as outbox
  where outbox.empresa_id = p_empresa_id
    and outbox.category = 'marketing'
    and (
      outbox.accepted_at >= v_day_start
      or (outbox.status = 'sending' and outbox.claimed_at >= v_day_start)
    );
  return greatest(v_cap - v_used, 0);
end;
$$;
revoke all on function private.eva_email_warmup_remaining(uuid)
  from public, anon, authenticated;

create or replace function public.claim_email_delivery_outbox(
  p_limit integer,
  p_worker_id uuid
)
returns setof public.email_delivery_outbox
language plpgsql
security definer
set search_path = ''
as $$
begin
  if p_limit is null or p_limit < 1 or p_limit > 50 or p_worker_id is null then
    raise exception 'invalid claim request' using errcode = '22023';
  end if;
  -- Serializa as reivindicações para o teto diário não estourar com workers concorrentes.
  perform pg_advisory_xact_lock(hashtext('claim_email_delivery_outbox'));
  return query
  with locked as (
    select outbox.id,
           outbox.category,
           outbox.empresa_id,
           outbox.next_attempt_at,
           outbox.created_at
    from public.email_delivery_outbox as outbox
    left join public.email_campaigns as campaign
      on campaign.id = outbox.campaign_id
    join public.crm_empresas as empresa
      on empresa.id = coalesce(campaign.empresa_id, outbox.empresa_id)
     and empresa.active
    where private.eva_external_effect_allowed_internal(
            'email',
            coalesce(campaign.empresa_id, outbox.empresa_id)
          )
      and outbox.empresa_id = empresa.id
      and (campaign.id is null or campaign.empresa_id = outbox.empresa_id)
      and (outbox.category = 'test' or outbox.campaign_id is null or campaign.status = 'running')
      and (
        (outbox.status = 'pending' and outbox.next_attempt_at <= now())
        or (outbox.status = 'sending' and outbox.claimed_at < now() - interval '10 minutes')
      )
    order by outbox.next_attempt_at, outbox.created_at
    for update of outbox skip locked
    limit p_limit
  ),
  ranked as (
    select locked.id,
           locked.category,
           row_number() over (
             partition by locked.empresa_id, (locked.category = 'marketing')
             order by locked.next_attempt_at, locked.created_at
           ) as position,
           case
             when locked.category = 'marketing'
               then private.eva_email_warmup_remaining(locked.empresa_id)
             else null
           end as remaining
    from locked
  ),
  candidates as (
    select ranked.id
    from ranked
    where ranked.category <> 'marketing'
       or ranked.remaining is null
       or ranked.position <= ranked.remaining
  )
  update public.email_delivery_outbox as outbox
  set status = 'sending',
      claimed_at = now(),
      claim_token = p_worker_id,
      attempt_count = outbox.attempt_count + 1,
      last_attempt_at = now(),
      last_error = null
  from candidates
  where outbox.id = candidates.id
  returning outbox.*;
end;
$$;

revoke all on function public.claim_email_delivery_outbox(integer, uuid)
  from public, anon, authenticated;
grant execute on function public.claim_email_delivery_outbox(integer, uuid)
  to service_role;

commit;
