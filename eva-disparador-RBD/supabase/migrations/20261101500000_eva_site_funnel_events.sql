begin;

-- Funil anônimo do site (pedido do dono, 31/10): quantas visitas chegam a cada página e a
-- cada etapa do pré-cadastro, para saber onde as pessoas param. Nada aqui identifica alguém:
-- sem nome, CPF, telefone, e-mail, IP, user agent, cookie ou id de anúncio. `visit_id` é um
-- uuid aleatório da aba (sessionStorage do site), que some quando a aba fecha. Só o BFF do
-- portal (service_role) grava, recebendo do site pela rota /site/funnel.
create table private.eva_site_funnel_events (
  id bigint generated always as identity primary key,
  created_at timestamptz not null default now(),
  visit_id uuid not null,
  event text not null check (event in (
    'page_view', 'form_start', 'form_step', 'form_error', 'form_submit', 'lead_created',
    'signup_code_requested', 'signup_code_confirmed', 'signup_completed',
    'whatsapp_click', 'cookie_granted', 'cookie_denied'
  )),
  path text not null check (path ~ '^/[a-z0-9/-]{0,79}$'),
  step text check (step is null or step ~ '^[a-z0-9_]{1,40}$'),
  audience text check (audience is null or audience ~ '^[a-z0-9_-]{1,40}$'),
  device text not null check (device in ('mobile', 'desktop')),
  utm_source text check (utm_source is null or (length(utm_source) <= 120 and utm_source !~ '[[:cntrl:]]')),
  utm_medium text check (utm_medium is null or (length(utm_medium) <= 120 and utm_medium !~ '[[:cntrl:]]')),
  utm_campaign text check (utm_campaign is null or (length(utm_campaign) <= 120 and utm_campaign !~ '[[:cntrl:]]')),
  utm_content text check (utm_content is null or (length(utm_content) <= 120 and utm_content !~ '[[:cntrl:]]')),
  from_ad_click boolean not null default false
);
create index eva_site_funnel_events_created_idx on private.eva_site_funnel_events(created_at);
create index eva_site_funnel_events_visit_idx on private.eva_site_funnel_events(visit_id, created_at);
alter table private.eva_site_funnel_events enable row level security;
revoke all on private.eva_site_funnel_events from public, anon, authenticated, service_role;

-- SECURITY DEFINER (justificativa): a tabela é privada e sem grant a ninguém; só esta função
-- grava nela, depois de exigir service_role e validar cada campo.
create function public.eva_site_funnel_record(p_event jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_visit uuid;
begin
  if coalesce(auth.jwt()->>'role', '') is distinct from 'service_role' then
    raise exception 'site_funnel_denied' using errcode = '42501';
  end if;
  if p_event is null or jsonb_typeof(p_event) is distinct from 'object'
    or coalesce(p_event->>'visit', '') !~ '^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$' then
    raise exception 'site_funnel_invalid' using errcode = '22023';
  end if;
  v_visit := (p_event->>'visit')::uuid;
  -- Teto por visita e por dia: a rota é pública (só o Origin do site é conferido), então um
  -- abuso enche no máximo isto, e o excedente é descartado em silêncio.
  if (select count(*) from private.eva_site_funnel_events e
        where e.visit_id = v_visit and e.created_at > now() - interval '1 day') >= 300
    or (select count(*) from private.eva_site_funnel_events e
        where e.created_at > now() - interval '1 day') >= 100000 then
    return jsonb_build_object('recorded', false);
  end if;
  begin
    insert into private.eva_site_funnel_events(
      visit_id, event, path, step, audience, device,
      utm_source, utm_medium, utm_campaign, utm_content, from_ad_click
    ) values (
      v_visit,
      p_event->>'event',
      p_event->>'path',
      nullif(p_event->>'step', ''),
      nullif(p_event->>'audience', ''),
      p_event->>'device',
      nullif(p_event->>'utmSource', ''),
      nullif(p_event->>'utmMedium', ''),
      nullif(p_event->>'utmCampaign', ''),
      nullif(p_event->>'utmContent', ''),
      coalesce((p_event->>'fromAdClick')::boolean, false)
    );
  exception when check_violation or not_null_violation or invalid_text_representation then
    raise exception 'site_funnel_invalid' using errcode = '22023';
  end;
  -- Retenção de 180 dias, aos poucos, sem agendador.
  delete from private.eva_site_funnel_events
    where id in (select e.id from private.eva_site_funnel_events e
      where e.created_at < now() - interval '180 days' order by e.created_at limit 100);
  return jsonb_build_object('recorded', true);
end;
$$;
revoke all on function public.eva_site_funnel_record(jsonb) from public, anon, authenticated;
grant execute on function public.eva_site_funnel_record(jsonb) to service_role;

notify pgrst, 'reload schema';
commit;
