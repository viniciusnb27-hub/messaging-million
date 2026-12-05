-- CANDIDATE SEED AFTER DB3. Resolve identities by stable email/slug; never hardcode generated user/team UUIDs.
-- Does not remove current admin grants. Scoped-role reduction happens only after capability negative tests pass.
do $$
declare
  v_empresa uuid;
  v_company_unit uuid;
  v_finance_unit uuid;
  v_mcc_unit uuid;
  v_tech_unit uuid;
  v_legal_unit uuid;
  v_hr_unit uuid;
  v_franchise_unit uuid;
  v_ederson uuid;
  v_daniel uuid;
  v_michael uuid;
  v_juliana uuid;
  v_home_team uuid;
begin
  -- Local CI resets intentionally contain no business seed data. Run only when
  -- every stable production identity resolves exactly once; otherwise fail closed.
  if (select count(*) from public.crm_empresas where slug='mobimedical-67043320000108' and active) <> 1
     or (select count(*) from public.profiles where lower(email)=lower('yattatecnologia@gmail.com') and active) <> 1
     or (select count(*) from public.profiles where lower(email)=lower('morphise@gmail.com') and active) <> 1
     or (select count(*) from public.profiles where lower(email)=lower('michaeldiascoach@gmail.com') and active) <> 1
     or (select count(*) from public.profiles where lower(email)=lower('olive.julianajw@gmail.com') and active) <> 1
     or (select count(*)
         from public.commercial_teams t
         join public.crm_empresas e on e.id=t.empresa_id
         where e.slug='mobimedical-67043320000108'
           and e.active and t.name='Equipe Home Office MobiMedical' and t.active) <> 1 then
    raise notice 'Skipping MobiMedical org seed: stable business identities are not exactly-one in this database.';
    return;
  end if;

  select id into v_empresa
  from public.crm_empresas
  where slug='mobimedical-67043320000108' and active;

  select id into v_ederson from public.profiles where lower(email)=lower('yattatecnologia@gmail.com') and active;
  select id into v_daniel from public.profiles where lower(email)=lower('morphise@gmail.com') and active;
  select id into v_michael from public.profiles where lower(email)=lower('michaeldiascoach@gmail.com') and active;
  select id into v_juliana from public.profiles where lower(email)=lower('olive.julianajw@gmail.com') and active;
  select id into v_home_team
  from public.commercial_teams
  where empresa_id=v_empresa and name='Equipe Home Office MobiMedical' and active;

  insert into private.eva_org_units(empresa_id,unit_type,code,name)
  values (v_empresa,'company','company','MobiMedical')
  on conflict (empresa_id,code) do update set name=excluded.name,active=true
  returning id into v_company_unit;

  insert into private.eva_org_units(empresa_id,parent_unit_id,unit_type,code,name) values
    (v_empresa,v_company_unit,'department','finance','Financeiro')
  on conflict (empresa_id,code) do update set parent_unit_id=excluded.parent_unit_id,name=excluded.name,active=true
  returning id into v_finance_unit;

  insert into private.eva_org_units(empresa_id,parent_unit_id,unit_type,code,name) values
    (v_empresa,v_company_unit,'department','mcc','Marketing, Comunicação & Comercial')
  on conflict (empresa_id,code) do update set parent_unit_id=excluded.parent_unit_id,name=excluded.name,active=true
  returning id into v_mcc_unit;

  insert into private.eva_org_units(empresa_id,parent_unit_id,unit_type,code,name) values
    (v_empresa,v_company_unit,'department','technology','Tecnologia')
  on conflict (empresa_id,code) do update set parent_unit_id=excluded.parent_unit_id,name=excluded.name,active=true
  returning id into v_tech_unit;

  insert into private.eva_org_units(empresa_id,parent_unit_id,unit_type,code,name) values
    (v_empresa,v_company_unit,'department','legal','Jurídico & Licitações')
  on conflict (empresa_id,code) do update set parent_unit_id=excluded.parent_unit_id,name=excluded.name,active=true
  returning id into v_legal_unit;

  insert into private.eva_org_units(empresa_id,parent_unit_id,unit_type,code,name) values
    (v_empresa,v_company_unit,'department','hr','Gestão de RH')
  on conflict (empresa_id,code) do update set parent_unit_id=excluded.parent_unit_id,name=excluded.name,active=true
  returning id into v_hr_unit;

  insert into private.eva_org_units(empresa_id,parent_unit_id,unit_type,code,name) values
    (v_empresa,v_company_unit,'department','franchises','Franquias')
  on conflict (empresa_id,code) do update set parent_unit_id=excluded.parent_unit_id,name=excluded.name,active=true
  returning id into v_franchise_unit;

  -- A user can hold multiple positions. Re-runs are idempotent through NOT EXISTS.
  insert into private.eva_org_positions(empresa_id,unit_id,user_id,position_key,title,capability_template_key,is_primary)
  select v_empresa,v_company_unit,v_ederson,'ceo','CEO','ceo_full',true
  where not exists(select 1 from private.eva_org_positions where empresa_id=v_empresa and user_id=v_ederson and position_key='ceo' and active);

  insert into private.eva_org_positions(empresa_id,unit_id,user_id,position_key,title,capability_template_key,is_primary)
  select v_empresa,v_tech_unit,v_ederson,'cto','CTO','ceo_full',false
  where not exists(select 1 from private.eva_org_positions where empresa_id=v_empresa and user_id=v_ederson and position_key='cto' and active);

  insert into private.eva_org_positions(empresa_id,unit_id,user_id,position_key,title,capability_template_key,is_primary)
  select v_empresa,v_legal_unit,v_ederson,'legal_executive','Responsável Jurídico Executivo','ceo_full',false
  where not exists(select 1 from private.eva_org_positions where empresa_id=v_empresa and user_id=v_ederson and position_key='legal_executive' and active);

  insert into private.eva_org_positions(empresa_id,unit_id,user_id,position_key,title,capability_template_key,is_primary)
  select v_empresa,v_finance_unit,v_daniel,'finance_manager','Gerente Financeiro','finance_manager',true
  where not exists(select 1 from private.eva_org_positions where empresa_id=v_empresa and user_id=v_daniel and position_key='finance_manager' and active);

  insert into private.eva_org_positions(empresa_id,unit_id,user_id,position_key,title,capability_template_key,is_primary)
  select v_empresa,v_mcc_unit,v_michael,'mcc_manager','Gerente de Marketing, Comunicação & Comercial','mcc_manager',true
  where not exists(select 1 from private.eva_org_positions where empresa_id=v_empresa and user_id=v_michael and position_key='mcc_manager' and active);

  insert into private.eva_org_positions(empresa_id,unit_id,user_id,position_key,title,capability_template_key,is_primary)
  select v_empresa,v_mcc_unit,v_juliana,'home_office_supervisor','Supervisora — Home Office','supervisor',true
  where not exists(select 1 from private.eva_org_positions where empresa_id=v_empresa and user_id=v_juliana and position_key='home_office_supervisor' and active);

  -- Economic units. Home Office accrues its unit share but payout remains blocked until a real franchise owner/NF workflow is configured.
  insert into private.eva_business_units(
    empresa_id,org_unit_id,code,name,unit_type,consolidation_mode,ownership_percent,external_share_bps,active
  ) values (
    v_empresa,v_mcc_unit,'sales_internal','Comercial Interno — Corporativa','corporate_owned','full',100,0,true
  )
  on conflict (empresa_id,code) do update set
    name=excluded.name,unit_type=excluded.unit_type,consolidation_mode=excluded.consolidation_mode,
    ownership_percent=excluded.ownership_percent,external_share_bps=excluded.external_share_bps,active=true;

  insert into private.eva_business_units(
    empresa_id,org_unit_id,code,name,unit_type,consolidation_mode,ownership_percent,external_share_bps,
    supervisor_user_id,source_commercial_team_id,active
  ) values (
    v_empresa,v_franchise_unit,'sales_home_office','Home Office — Juliana','franchise_external','management_only',0,3000,
    v_juliana,v_home_team,true
  )
  on conflict (empresa_id,code) do update set
    name=excluded.name,unit_type=excluded.unit_type,consolidation_mode=excluded.consolidation_mode,
    external_share_bps=excluded.external_share_bps,supervisor_user_id=excluded.supervisor_user_id,
    source_commercial_team_id=excluded.source_commercial_team_id,active=true;
end $$;

-- Lucas Ramos is intentionally not seeded until a unique real EVA identity/email exists.
