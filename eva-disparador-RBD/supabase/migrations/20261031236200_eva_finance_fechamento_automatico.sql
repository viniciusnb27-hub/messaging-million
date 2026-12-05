-- F10 (Trem 47): o mês fecha sozinho com a DRE (eva_finance_month_close_report, 20261027190000).
-- Flag DESLIGADA: eva.finance_month_close_auto (e a eva.finance_month_close de sempre).
--
-- O que faltava: o fechamento só existia pelo botão da tela. Agora o agendador chama
-- eva_finance_month_close_auto_tick (service_role) e, para cada empresa com as duas flags,
-- fotografa o mês anterior (data de São Paulo) se ele ainda não foi fechado. Sem efeito externo.
--
-- Caminho próprio do sistema, sem se passar por ninguém (revisão Opus 29/10): a DRE, o extrato
-- das franquias e a unidade da revenda passam a aceitar o service_role (o agendador) além da
-- sessão de uma pessoa; para pessoas nada muda. O fechamento automático grava
-- closed_by = null e closed_by_system = true, e o ledger tem actor_user_id nulo e o ator
-- "system:eva_finance_month_close_auto_tick". A pessoa que fechou o último mês à mão entra só
-- como referência (referenceUserId) e é exigida: o primeiro fechamento de cada empresa é
-- sempre de uma pessoa. A DRE contábil (lançamentos) é só conferência e exige sessão; no
-- automático ela fica nula (ledgerDre = null), sem mudar o resultado. Se a empresa tem
-- franquia ativa e o extrato não vier, o mês NÃO é fechado (auto_failed com motivo).
--
-- SECURITY DEFINER (justificativa): grava no schema private; só service_role executa e a função
-- confere auth.role(). search_path vazio.
begin;

-- dono: a Diretoria (dono da Eva) liga e desliga eva.finance_month_close_auto por empresa, com o financeiro.
insert into private.eva_feature_flag_defaults(flag_key, enabled, config)
values ('eva.finance_month_close_auto', false, '{}'::jsonb)
on conflict (flag_key) do nothing;

alter table private.eva_finance_month_closes
  add column if not exists closed_by_system boolean not null default false;
alter table private.eva_finance_month_closes alter column closed_by drop not null;
alter table private.eva_finance_month_closes
  add constraint eva_finance_month_closes_actor_check
  check ((closed_by is not null and not closed_by_system) or (closed_by is null and closed_by_system));

-- Troca de texto exata (falha se o trecho não existir uma vez só; segurança conferida).
create function private.eva_f10_close_patch(p_target regprocedure, p_old text, p_new text)
returns void language plpgsql set search_path='' as $$
declare b pg_catalog.pg_proc; a pg_catalog.pg_proc; d text;
begin
  select * into strict b from pg_catalog.pg_proc where oid=p_target;
  d := pg_catalog.pg_get_functiondef(p_target);
  if length(p_old)=0 or (length(d)-length(replace(d,p_old,'')))/length(p_old)<>1 then
    raise exception 'f10_close_patch_mismatch: %', p_target;
  end if;
  execute replace(d, p_old, p_new);
  select * into strict a from pg_catalog.pg_proc where oid=p_target;
  if a.oid is distinct from b.oid or a.proowner is distinct from b.proowner
  or a.proacl is distinct from b.proacl or a.prosecdef is distinct from b.prosecdef
  or a.proconfig is distinct from b.proconfig or a.provolatile is distinct from b.provolatile then
    raise exception 'f10_close_patch_security_changed: %', p_target;
  end if;
end; $$;
revoke all on function private.eva_f10_close_patch(regprocedure, text, text) from public, anon, authenticated, service_role;

-- DRE do mês: sessão de pessoa (como hoje) ou o agendador.
select private.eva_f10_close_patch('public.eva_finance_month_close_report(uuid,date)',
 $old$if auth.uid() is null then raise exception 'Sessao obrigatoria' using errcode='42501'; end if;$old$,
 $new$if auth.uid() is null and auth.role() is distinct from 'service_role' then raise exception 'Sessao obrigatoria' using errcode='42501'; end if;$new$);
select private.eva_f10_close_patch('public.eva_finance_month_close_report(uuid,date)',
 $old$if not private.eva_n4_finance_reader(p_empresa_id) then$old$,
 $new$if auth.role() is distinct from 'service_role' and not private.eva_n4_finance_reader(p_empresa_id) then$new$);
-- Extrato de todas as franquias do mês: idem.
select private.eva_f10_close_patch('public.eva_franchise_month_statements(uuid,date)',
 $old$if auth.uid() is null then raise exception 'Sessao obrigatoria' using errcode='42501'; end if;$old$,
 $new$if auth.uid() is null and auth.role() is distinct from 'service_role' then raise exception 'Sessao obrigatoria' using errcode='42501'; end if;$new$);
-- Unidade da revenda: o agendador lê uma unidade explícita, ativa, sem sessão.
select private.eva_f10_close_patch('private.eva_revenda_resolve_unit(uuid,uuid)',
 $old$if v_actor is null then raise exception 'Sessao obrigatoria' using errcode='42501'; end if;$old$,
 $new$if v_actor is null and auth.role() is distinct from 'service_role' then raise exception 'Sessao obrigatoria' using errcode='42501'; end if;
  -- 20261031236200: o agendador (service_role) só com unidade explícita e ativa.
  if v_actor is null then
    select * into v_unit from private.eva_business_units u
     where u.empresa_id=p_empresa_id and u.id=p_business_unit_id and u.active
       and u.unit_type in ('franchise_external','franchise_like');
    if not found then raise exception 'Unidade inexistente' using errcode='22023'; end if;
    return v_unit;
  end if;$new$);

drop function private.eva_f10_close_patch(regprocedure, text, text);

create function public.eva_finance_month_close_auto_tick(p_at timestamptz default now(), p_limit integer default 50)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  v_month date := (date_trunc('month', (p_at at time zone 'America/Sao_Paulo')) - interval '1 month')::date;
  e record;
  v_reference uuid;
  v_units integer;
  v_report jsonb; v_sha text; v_version integer; v_id uuid;
  v_frozen integer := 0; v_skipped integer := 0; v_failed integer := 0;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'finance_month_close_auto_access_denied' using errcode='42501';
  end if;
  if p_at is null or p_limit is null or p_limit < 1 or p_limit > 500 then
    raise exception 'finance_month_close_auto_invalid_input' using errcode='22023';
  end if;
  for e in
    select co.id from public.crm_empresas co
     where co.active
       and coalesce(private.eva_chips_flag(co.id, 'eva.finance_month_close'), false)
       and coalesce(private.eva_chips_flag(co.id, 'eva.finance_month_close_auto'), false)
       and not exists (select 1 from private.eva_finance_month_closes m where m.empresa_id=co.id and m.period_month=v_month)
     order by co.id
     limit p_limit
  loop
    v_reference := null;
    select m.closed_by into v_reference from private.eva_finance_month_closes m
     where m.empresa_id=e.id and not m.closed_by_system
     order by m.closed_at desc, m.id desc limit 1;
    if v_reference is null then
      insert into public.eva_event_ledger(empresa_id, aggregate_type, event_type, payload)
      values (e.id, 'finance.month_close', 'finance.month_close.auto_skipped',
        jsonb_build_object('periodMonth', v_month, 'reason', 'no_manual_close_yet',
          'actor', 'system:eva_finance_month_close_auto_tick', 'externalEffects', false));
      v_skipped := v_skipped + 1;
      continue;
    end if;
    begin
      v_report := public.eva_finance_month_close_report(e.id, v_month);
      if not coalesce((v_report->>'monthEnded')::boolean, false) then
        raise exception 'finance_month_close_month_not_ended' using errcode='22023';
      end if;
      select count(*) into v_units from private.eva_business_units u
       where u.empresa_id=e.id and u.active and u.unit_type='franchise_external';
      if v_units > 0 and (v_report->'franchise' is null or jsonb_typeof(v_report->'franchise')='null'
         or coalesce((v_report#>>'{franchise,totals,units}')::integer, 0) < v_units) then
        raise exception 'finance_month_close_franchise_statement_unavailable' using errcode='55000';
      end if;
      v_report := v_report - 'closed' - 'closeEnabled';
      v_sha := pg_catalog.encode(extensions.digest(v_report::text, 'sha256'), 'hex');
      perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('eva_finance_month_close:'||e.id::text||':'||v_month::text, 0));
      select coalesce(max(version), 0) + 1 into v_version from private.eva_finance_month_closes
       where empresa_id=e.id and period_month=v_month;
      insert into private.eva_finance_month_closes(empresa_id, period_month, version, snapshot, snapshot_sha256, reason, closed_by, closed_by_system)
      values (e.id, v_month, v_version, v_report, v_sha, 'Fechamento automático do mês', null, true)
      returning id into v_id;
      insert into public.eva_event_ledger(empresa_id, aggregate_type, aggregate_id, event_type, payload, actor_user_id)
      values (e.id, 'finance.month_close', v_id, 'finance.month_close.auto_frozen',
        jsonb_build_object('periodMonth', v_month, 'version', v_version, 'sha256', v_sha,
          'resultCents', v_report#>'{dre,resultCents}', 'actor', 'system:eva_finance_month_close_auto_tick',
          'referenceUserId', v_reference, 'externalEffects', false), null);
      v_frozen := v_frozen + 1;
    exception when others then
      v_failed := v_failed + 1;
      insert into public.eva_event_ledger(empresa_id, aggregate_type, event_type, payload)
      values (e.id, 'finance.month_close', 'finance.month_close.auto_failed',
        jsonb_build_object('periodMonth', v_month, 'sqlstate', sqlstate,
          'reason', case when sqlerrm ~ '^finance_[a-z_]{3,80}$' then sqlerrm else 'unexpected' end,
          'actor', 'system:eva_finance_month_close_auto_tick', 'externalEffects', false));
    end;
  end loop;
  return jsonb_build_object('periodMonth', v_month, 'frozen', v_frozen, 'skipped', v_skipped,
    'failed', v_failed, 'externalEffects', false);
end; $$;
revoke all on function public.eva_finance_month_close_auto_tick(timestamptz, integer) from public, anon, authenticated;
grant execute on function public.eva_finance_month_close_auto_tick(timestamptz, integer) to service_role;

notify pgrst, 'reload schema';
commit;
