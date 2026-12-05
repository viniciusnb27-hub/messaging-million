-- Sentry em toda a EVA (front, Edge Functions, worker e agendador). Nasce DESLIGADO.
--
-- Liga só quando existem os dois: o DSN (VITE_SENTRY_DSN no front; SENTRY_DSN nas Edges e nos
-- workers) E a flag global eva.observability_sentry. Esta migration só registra a flag (OFF) e
-- uma leitura de um único booleano para o front, as Edges e os workers consultarem sem login.
-- Nenhuma linha existente muda. Nada é enviado por esta migration.

-- dono: Ederson liga eva.observability_sentry (padrão global) depois de criar a conta Sentry e
-- colocar o DSN no ambiente do front, das Edges e do worker.

-- SECURITY DEFINER (justificativa): a flag mora no schema private, que anon/authenticated não
-- alcançam; a função devolve só o booleano do padrão global, sem empresa, usuário nem config,
-- tem search_path vazio e GRANT só para authenticated (front logado) e service_role (Edges e workers); anon fica fechado.

begin;

insert into private.eva_feature_flag_defaults (flag_key, enabled)
values ('eva.observability_sentry', false)
on conflict (flag_key) do nothing;

create or replace function public.eva_observability_sentry_enabled()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(
    (select d.enabled from private.eva_feature_flag_defaults d where d.flag_key = 'eva.observability_sentry'),
    false
  );
$$;

comment on function public.eva_observability_sentry_enabled() is
  'Padrão global da flag eva.observability_sentry (somente o booleano). Sentry só envia com DSN e esta flag ligadas.';

revoke all on function public.eva_observability_sentry_enabled() from public, anon;
grant execute on function public.eva_observability_sentry_enabled() to authenticated, service_role;

commit;
