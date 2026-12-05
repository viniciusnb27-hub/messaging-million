-- eva_blast_campaign_metrics: SECURITY INVOKER (respeita a RLS), sem acesso anônimo.
\set ON_ERROR_STOP on
begin;
do $$
begin
  if not exists (select 1 from pg_proc p join pg_namespace n on n.oid=p.pronamespace
                  where n.nspname='public' and p.proname='eva_blast_campaign_metrics' and not p.prosecdef) then
    raise exception 'eva_blast_campaign_metrics deve existir e ser SECURITY INVOKER';
  end if;
  if has_function_privilege('anon','public.eva_blast_campaign_metrics(uuid[])','execute') then
    raise exception 'anon não pode executar eva_blast_campaign_metrics';
  end if;
  if not has_function_privilege('authenticated','public.eva_blast_campaign_metrics(uuid[])','execute') then
    raise exception 'authenticated precisa executar eva_blast_campaign_metrics';
  end if;
  if exists (select 1 from public.eva_blast_campaign_metrics(null)) then
    raise exception 'lista nula deve devolver vazio';
  end if;
end $$;
rollback;
