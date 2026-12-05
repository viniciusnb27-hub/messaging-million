-- Seed da homologação EVA, parte 10: empresas, equipe e papéis.
--
-- Matriz = a empresa MobiMedical, com o mesmo id e slug da produção (ver
-- pg_temp.empresa_mm). Franquia e revenda da MobiMedical são unidades de
-- negócio (private.eva_business_units) dentro da matriz, como no app.
-- As empresas clientes dos outros produtos (Celomar, Luto, restaurantes)
-- ficam no registro central (parte 40).
--
-- Todos os usuários usam a senha de teste passada ao runner e e-mail no
-- domínio reservado eva-homolog.test.

do $base$
declare
  v_matriz uuid;
  v_mm uuid;
  v_clevel uuid := pg_temp.hid(2, 1);
  v_supervisor uuid := pg_temp.hid(2, 2);
  v_vend_clt uuid := pg_temp.hid(2, 3);
  v_vend_mei uuid := pg_temp.hid(2, 4);
  v_franquia uuid := pg_temp.hid(2, 5);
  v_revenda uuid := pg_temp.hid(2, 6);
  v_vend_revenda uuid := pg_temp.hid(2, 7);
  v_gestor_celomar uuid := pg_temp.hid(2, 8);
  v_operador_luto uuid := pg_temp.hid(2, 9);
  v_lojista uuid := pg_temp.hid(2, 10);
  v_team_matriz uuid := pg_temp.hid(3, 1);
  v_team_revenda uuid := pg_temp.hid(3, 2);
begin
  v_matriz := pg_temp.empresa_mm();
  select id into strict v_mm from public.eva_products where code = 'MOBIMEDICAL';

  insert into public.crm_empresas (id, name, slug, active)
  values (v_matriz, 'MobiMedical (homologação)', 'mobimedical-67043320000108', true)
  on conflict (id) do update set active = true;

  perform pg_temp.usuario(v_clevel, 'clevel@eva-homolog.test', 'Carla Diretora (teste)');
  perform pg_temp.usuario(v_supervisor, 'supervisor@eva-homolog.test', 'Sérgio Supervisor (teste)');
  perform pg_temp.usuario(v_vend_clt, 'vendedor.clt@eva-homolog.test', 'Vera Vendedora CLT (teste)');
  perform pg_temp.usuario(v_vend_mei, 'vendedor.mei@eva-homolog.test', 'Marcos Vendedor MEI (teste)');
  perform pg_temp.usuario(v_franquia, 'franquia@eva-homolog.test', 'Fábio Franqueado (teste)');
  perform pg_temp.usuario(v_revenda, 'revenda@eva-homolog.test', 'Regina Revenda (teste)');
  perform pg_temp.usuario(v_vend_revenda, 'vendedor.revenda@eva-homolog.test', 'Rui Vendedor Revenda (teste)');
  perform pg_temp.usuario(v_gestor_celomar, 'gestor.celomar@eva-homolog.test', 'Gil Gestor Celomar (teste)');
  perform pg_temp.usuario(v_operador_luto, 'operador.luto@eva-homolog.test', 'Olga Operadora Luto (teste)');
  perform pg_temp.usuario(v_lojista, 'lojista@eva-homolog.test', 'Lia Lojista (teste)');

  insert into public.user_roles (user_id, role) values
    (v_clevel, 'c_level'),
    (v_supervisor, 'supervisor'),
    (v_vend_clt, 'seller'),
    (v_vend_mei, 'seller'),
    (v_franquia, 'franchise_manager'),
    (v_revenda, 'franchise_manager'),
    (v_vend_revenda, 'seller'),
    (v_gestor_celomar, 'user'),
    (v_operador_luto, 'user'),
    (v_lojista, 'user')
  on conflict (user_id, role) do nothing;

  insert into public.eva_identity_profiles (user_id, display_name, email, eva_role, status, identity_source)
  select u.id, p.name, p.email, r.eva_role, 'active', 'homolog-seed'
  from (values
    (v_clevel, 'c_level'), (v_supervisor, 'supervisor'), (v_vend_clt, 'seller'), (v_vend_mei, 'seller'),
    (v_franquia, 'franchise_manager'), (v_revenda, 'reseller'), (v_vend_revenda, 'seller'),
    (v_gestor_celomar, 'operator'), (v_operador_luto, 'operator'), (v_lojista, 'operator')
  ) as r(user_id, eva_role)
  join auth.users u on u.id = r.user_id
  join public.profiles p on p.id = u.id
  on conflict (user_id) do update
    set display_name = excluded.display_name, email = excluded.email, eva_role = excluded.eva_role;

  -- Dono C-Level único e auditado (exigido pelas aprovações de venda).
  insert into private.eva_c_level_owner (singleton, user_id, active, appointed_by, appointment_reason)
  values (true, v_clevel, true, v_clevel, 'Seed da homologação (dados fictícios)')
  on conflict (singleton) do nothing;

  insert into public.crm_empresa_members (empresa_id, user_id, role, permissions, active) values
    (v_matriz, v_clevel, 'admin', '{"financialGovernance":true}', true),
    (v_matriz, v_supervisor, 'operator', '{}', true),
    (v_matriz, v_vend_clt, 'seller', '{}', true),
    (v_matriz, v_vend_mei, 'seller', '{}', true),
    (v_matriz, v_franquia, 'operator', '{}', true),
    (v_matriz, v_revenda, 'operator', '{}', true),
    (v_matriz, v_vend_revenda, 'seller', '{}', true)
  on conflict (empresa_id, user_id) do update set role = excluded.role, permissions = excluded.permissions, active = true;

  insert into private.eva_finance_governance_members (empresa_id, user_id, governance_role, active, seeded_by)
  values (v_matriz, v_clevel, 'c_level', true, 'homolog-seed')
  on conflict do nothing;

  insert into public.eva_user_product_access (user_id, empresa_id, product_id, access_status, can_open, can_sell, can_manage)
  select x.user_id, v_matriz, v_mm, 'enabled', true, x.can_sell, x.can_manage
  from (values
    (v_clevel, true, true), (v_supervisor, true, false), (v_vend_clt, true, false), (v_vend_mei, true, false),
    (v_franquia, true, false), (v_revenda, true, false), (v_vend_revenda, true, false)
  ) as x(user_id, can_sell, can_manage)
  on conflict (user_id, empresa_id, product_id) do update
    set access_status = 'enabled', can_open = true, can_sell = excluded.can_sell, can_manage = excluded.can_manage;

  -- Identidade jurídica da matriz (CNPJ fictício) e financeiro.
  insert into public.eva_finance_tenant_legal_identities (empresa_id, cnpj, legal_name, verified_at, verified_by)
  values (v_matriz, pg_temp.cnpj(1), 'Yatta Tecnologia Homologação Ltda (fictícia)', now(), v_clevel)
  on conflict do nothing;

  -- Equipe da matriz: supervisor + um vendedor CLT e um MEI.
  insert into public.commercial_teams (id, empresa_id, name, supervisor_user_id, active)
  values (v_team_matriz, v_matriz, 'Equipe Matriz (teste)', v_supervisor, true)
  on conflict (id) do update set active = true;
  insert into public.commercial_team_members (team_id, seller_user_id, active, contract_type) values
    (v_team_matriz, v_vend_clt, true, 'CLT'),
    (v_team_matriz, v_vend_mei, true, 'MEI')
  on conflict (team_id, seller_user_id) do update set active = true, contract_type = excluded.contract_type;

  -- Franquia (modelo legado): unidade externa com repasse de 30%.
  insert into private.eva_business_units (
    id, empresa_id, code, name, unit_type, consolidation_mode, ownership_percent, external_share_bps,
    supervisor_user_id, franchise_owner_user_id, active
  ) values (
    pg_temp.hid(4, 1), v_matriz, 'HML-FRANQUIA-CWB', 'Franquia Curitiba (teste)', 'franchise_external',
    'management_only', 0, 3000, v_franquia, v_franquia, true
  ) on conflict (empresa_id, code) do nothing;

  -- Revenda MobiMedical: equipe -> unidade. O gatilho da unidade cria a fila
  -- de entrada de leads da revenda.
  insert into public.commercial_teams (id, empresa_id, name, supervisor_user_id, franchise_user_id, active)
  values (v_team_revenda, v_matriz, 'Revenda Ponta Grossa (teste)', v_revenda, v_revenda, true)
  on conflict (id) do update set active = true;
  insert into public.commercial_team_members (team_id, seller_user_id, active, contract_type)
  values (v_team_revenda, v_vend_revenda, true, 'MEI')
  on conflict (team_id, seller_user_id) do update set active = true;
  insert into private.eva_business_units (
    id, empresa_id, code, name, unit_type, consolidation_mode, ownership_percent, external_share_bps,
    supervisor_user_id, franchise_owner_user_id, source_commercial_team_id, commercial_model,
    revenda_sales_ready, active
  ) values (
    pg_temp.hid(4, 2), v_matriz, 'HML-REVENDA-PG', 'Revenda Ponta Grossa (teste)', 'franchise_external',
    'management_only', 0, 3000, v_revenda, v_revenda, v_team_revenda, 'mobimedical_revenda_20261004',
    true, true
  ) on conflict (empresa_id, code) do nothing;

  -- Telas do v11 ligadas só nesta empresa. Ficam desligadas as flags com
  -- efeito de execução (fila, voz, Salvy, telemetria, mapa ao vivo).
  insert into private.eva_feature_flag_overrides (empresa_id, flag_key, enabled, config, updated_by)
  select v_matriz, d.flag_key, true, '{}'::jsonb, v_clevel
  from private.eva_feature_flag_defaults d
  where d.flag_key not in (
    'eva.queue_kernel', 'eva.voice_transcription', 'eva.voice_reply', 'eva.salvy_foundation',
    'eva.telemetry.tracing', 'eva.live_map'
  )
  on conflict do nothing;
end
$base$;
