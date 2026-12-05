-- eva_flags_diretoria_mobimedical_20261026: flags de tela e leitura do menu da Diretoria.
--
-- Levantamento em produção (25/10, só leitura): para a MobiMedical
-- (8669ed16-61bf-41e1-a95a-35d27ea2972e) todas as flags de tela do menu da Diretoria já têm
-- override ligado (executive_management, executive_bi, finance_management/dre/centers/units/
-- debt/cash/budget, team_management, goals, hr, franchise_*, seller_workspace, legal_tenders,
-- integrations_center, orchestration_center). A única OFF era eva.finance_planning (sem
-- override, default false): o item Financeiro > Planejamento caía em /dashboard/operacional.
--
-- Esta migration liga só essa flag, que gateia tela e leitura (sem efeito externo). Não mexe
-- em flag de WhatsApp, cobrança, LSX, Salvy, fila nem em allowed_user_ids de nenhuma flag.
-- Só cria o override se ele não existir: não sobrescreve decisão anterior do dono.
-- Cada mudança fica em private.eva_feature_flag_audit com o motivo.

do $$
declare
  v_empresa constant uuid := '8669ed16-61bf-41e1-a95a-35d27ea2972e';
  v_flag constant text := 'eva.finance_planning';
  v_new jsonb;
begin
  if not exists (select 1 from public.crm_empresas where id = v_empresa) then
    return;
  end if;
  if exists (
    select 1 from private.eva_feature_flag_overrides o
    where o.empresa_id = v_empresa and o.flag_key = v_flag
  ) then
    return;
  end if;

  insert into private.eva_feature_flag_defaults(flag_key, enabled)
  values (v_flag, false)
  on conflict (flag_key) do nothing;

  insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled, config, updated_by, updated_at)
  values (v_empresa, v_flag, true, '{}'::jsonb, null, now());

  v_new := jsonb_build_object('enabled', true, 'config', '{}'::jsonb);
  insert into private.eva_feature_flag_audit(empresa_id, flag_key, previous_value, new_value, reason, actor_user_id, actor_role)
  values (
    v_empresa, v_flag, null, v_new,
    'Frente G2 (25/10/2026): liga a tela Financeiro > Planejamento para a MobiMedical; com a flag OFF o item do menu da Diretoria caía em /dashboard/operacional. Flag só de tela e leitura, sem efeito externo.',
    null, 'migration'
  );
end;
$$;
