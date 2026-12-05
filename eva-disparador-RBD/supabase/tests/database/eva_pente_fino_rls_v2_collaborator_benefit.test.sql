-- Pente fino 09/11 (lote RLS v2, 20261117400100): só o dono singleton da EVA concede a cortesia de
-- colaborador (grant, grant_all e a liberação eva_collaborator_benefit_set); a elegibilidade continua
-- global (equipe EVA e franquias); sem telefone na identidade a cortesia é recusada (PHONE_MISSING) e
-- p_phone não grava o telefone global. Sintético; tudo volta no rollback.
begin;
create extension if not exists pgtap with schema extensions;
select plan(20);

-- Empresa EVA (E1, MobiMedical) e uma empresa de franquia (E2, também com MobiMedical).
-- 01 dono singleton (Diretoria de E1). 02 outra Diretoria de E1 (não é o dono).
-- 03 franqueado: dono de unidade de franquia em E1, sem vínculo de membro.
-- 04 vendedor só de commercial_team (equipe da unidade de E1), sem vínculo de membro.
-- 05 ativo em E1 e em E2. 06 Diretoria de E2 (franquia), não é o dono.
-- 07 franqueado SÓ de E2 (dono da unidade de E2). 08 vendedor SÓ da equipe da unidade de E2.
-- 09 vendedor de E1 sem telefone na identidade (o lead dele tem o número).
insert into auth.users(id,aud,role,email,created_at,updated_at) values
 ('fe181000-0000-4000-8000-000000000001','authenticated','authenticated','owner.v2@example.invalid',now(),now()),
 ('fe181000-0000-4000-8000-000000000002','authenticated','authenticated','dir.v2@example.invalid',now(),now()),
 ('fe181000-0000-4000-8000-000000000003','authenticated','authenticated','franchise.v2@example.invalid',now(),now()),
 ('fe181000-0000-4000-8000-000000000004','authenticated','authenticated','team.v2@example.invalid',now(),now()),
 ('fe181000-0000-4000-8000-000000000005','authenticated','authenticated','both.v2@example.invalid',now(),now()),
 ('fe181000-0000-4000-8000-000000000006','authenticated','authenticated','fdir.v2@example.invalid',now(),now()),
 ('fe181000-0000-4000-8000-000000000007','authenticated','authenticated','franchise2.v2@example.invalid',now(),now()),
 ('fe181000-0000-4000-8000-000000000008','authenticated','authenticated','team2.v2@example.invalid',now(),now()),
 ('fe181000-0000-4000-8000-000000000009','authenticated','authenticated','nophone.v2@example.invalid',now(),now());
insert into public.profiles(id,name,active) values
 ('fe181000-0000-4000-8000-000000000001','Synthetic owner',true),
 ('fe181000-0000-4000-8000-000000000002','Synthetic other diretoria',true),
 ('fe181000-0000-4000-8000-000000000003','Synthetic franchisee',true),
 ('fe181000-0000-4000-8000-000000000004','Synthetic team seller',true),
 ('fe181000-0000-4000-8000-000000000005','Synthetic two companies',true),
 ('fe181000-0000-4000-8000-000000000006','Synthetic franchise diretoria',true),
 ('fe181000-0000-4000-8000-000000000007','Synthetic E2 franchisee',true),
 ('fe181000-0000-4000-8000-000000000008','Synthetic E2 team seller',true),
 ('fe181000-0000-4000-8000-000000000009','Synthetic no phone',true) on conflict(id) do update set active=true;
insert into public.user_roles(user_id,role) values
 ('fe181000-0000-4000-8000-000000000001','c_level'),('fe181000-0000-4000-8000-000000000002','c_level'),
 ('fe181000-0000-4000-8000-000000000003','seller'),('fe181000-0000-4000-8000-000000000004','seller'),
 ('fe181000-0000-4000-8000-000000000005','seller'),('fe181000-0000-4000-8000-000000000006','c_level'),
 ('fe181000-0000-4000-8000-000000000007','seller'),('fe181000-0000-4000-8000-000000000008','seller'),
 ('fe181000-0000-4000-8000-000000000009','seller') on conflict do nothing;
insert into private.eva_c_level_owner(singleton,user_id,appointed_by,appointment_reason)
 values(true,'fe181000-0000-4000-8000-000000000001','fe181000-0000-4000-8000-000000000001','Synthetic pente fino v2; rollback')
 on conflict(singleton) do update set user_id=excluded.user_id,appointed_by=excluded.appointed_by,appointment_reason=excluded.appointment_reason;
insert into public.eva_identity_profiles(user_id,display_name,email,phone,cpf_digits,eva_role,status,identity_source) values
 ('fe181000-0000-4000-8000-000000000001','Synthetic owner','owner.v2@example.invalid',null,null,'c_level','active','supabase'),
 ('fe181000-0000-4000-8000-000000000002','Synthetic other diretoria','dir.v2@example.invalid',null,null,'c_level','active','supabase'),
 ('fe181000-0000-4000-8000-000000000003','Synthetic franchisee','franchise.v2@example.invalid','5511999183003','52998224725','franchise_manager','active','supabase'),
 ('fe181000-0000-4000-8000-000000000004','Synthetic team seller','team.v2@example.invalid','5511999183004','11144477735','seller','active','supabase'),
 ('fe181000-0000-4000-8000-000000000005','Synthetic two companies','both.v2@example.invalid','5511999183005','12345678909','seller','active','supabase'),
 ('fe181000-0000-4000-8000-000000000006','Synthetic franchise diretoria','fdir.v2@example.invalid',null,null,'c_level','active','supabase'),
 ('fe181000-0000-4000-8000-000000000007','Synthetic E2 franchisee','franchise2.v2@example.invalid','5511999183007','41827365080','franchise_manager','active','supabase'),
 ('fe181000-0000-4000-8000-000000000008','Synthetic E2 team seller','team2.v2@example.invalid','5511999183008','73910482678','seller','active','supabase'),
 ('fe181000-0000-4000-8000-000000000009','Synthetic no phone','nophone.v2@example.invalid',null,'26095137470','seller','active','supabase');
insert into public.crm_empresas(id,name,slug,active) values
 ('fe182000-0000-4000-8000-000000000001','Pente V2 EVA','pente-v2-eva',true),
 ('fe182000-0000-4000-8000-000000000002','Pente V2 Franquia','pente-v2-franquia',true);
insert into public.crm_empresa_members(empresa_id,user_id,role,active) values
 ('fe182000-0000-4000-8000-000000000001','fe181000-0000-4000-8000-000000000001','admin',true),
 ('fe182000-0000-4000-8000-000000000001','fe181000-0000-4000-8000-000000000002','admin',true),
 ('fe182000-0000-4000-8000-000000000001','fe181000-0000-4000-8000-000000000005','seller',true),
 ('fe182000-0000-4000-8000-000000000002','fe181000-0000-4000-8000-000000000005','seller',true),
 ('fe182000-0000-4000-8000-000000000002','fe181000-0000-4000-8000-000000000006','admin',true),
 ('fe182000-0000-4000-8000-000000000001','fe181000-0000-4000-8000-000000000009','seller',true);
set local session_replication_role = replica;
insert into public.commercial_teams(id,empresa_id,name,supervisor_user_id,active) values
 ('fe187000-0000-4000-8000-000000000001','fe182000-0000-4000-8000-000000000001','Pente V2 Team','fe181000-0000-4000-8000-000000000003',true),
 ('fe187000-0000-4000-8000-000000000002','fe182000-0000-4000-8000-000000000002','Pente V2 Team F','fe181000-0000-4000-8000-000000000007',true);
insert into public.commercial_team_members(team_id,seller_user_id,active) values
 ('fe187000-0000-4000-8000-000000000001','fe181000-0000-4000-8000-000000000004',true),
 ('fe187000-0000-4000-8000-000000000002','fe181000-0000-4000-8000-000000000008',true);
insert into private.eva_business_units(id,empresa_id,code,name,unit_type,consolidation_mode,ownership_percent,
  external_share_bps,franchise_owner_user_id,source_commercial_team_id,active) values
 ('fe188000-0000-4000-8000-000000000001','fe182000-0000-4000-8000-000000000001','pente-v2-u1','Unidade V2',
  'franchise_external','management_only',0,3000,'fe181000-0000-4000-8000-000000000003','fe187000-0000-4000-8000-000000000001',true),
 ('fe188000-0000-4000-8000-000000000002','fe182000-0000-4000-8000-000000000002','pente-v2-u2','Unidade V2 F',
  'franchise_external','management_only',0,3000,'fe181000-0000-4000-8000-000000000007','fe187000-0000-4000-8000-000000000002',true);
set local session_replication_role = origin;
insert into public.eva_products(code,name,status,sales_enabled,billing_enabled) values('MOBIMEDICAL','MobiMedical','active',true,true)
 on conflict(code) do update set status='active',sales_enabled=true,billing_enabled=true;
select set_config('test.product',(select id::text from public.eva_products where code='MOBIMEDICAL'),true);
insert into public.agents(id,user_id,empresa_id,name,type,status) values
 ('fe183000-0000-4000-8000-000000000001','fe181000-0000-4000-8000-000000000001','fe182000-0000-4000-8000-000000000001','Synthetic clinic agent','receptive','active'),
 ('fe183000-0000-4000-8000-000000000002','fe181000-0000-4000-8000-000000000006','fe182000-0000-4000-8000-000000000002','Synthetic clinic agent 2','receptive','active');
insert into public.eva_clinic_product_config(empresa_id,product_id,provider_key,default_agent_id,base_url,enabled,effect_mode,metadata) values
 ('fe182000-0000-4000-8000-000000000001',current_setting('test.product')::uuid,'MOBIMEDICAL','fe183000-0000-4000-8000-000000000001','https://clinic.invalid',true,'ACTIVE','{}'),
 ('fe182000-0000-4000-8000-000000000002',current_setting('test.product')::uuid,'MOBIMEDICAL','fe183000-0000-4000-8000-000000000002','https://clinic.invalid',true,'ACTIVE','{}');
insert into public.pipelines(id,name,owner_id,empresa_id) values
 ('fe184000-0000-4000-8000-000000000001','Synthetic V2','fe181000-0000-4000-8000-000000000001','fe182000-0000-4000-8000-000000000001'),
 ('fe184000-0000-4000-8000-000000000002','Synthetic V2 F','fe181000-0000-4000-8000-000000000006','fe182000-0000-4000-8000-000000000002');
insert into public.pipeline_stages(id,pipeline_id,name,empresa_id) values
 ('fe185000-0000-4000-8000-000000000001','fe184000-0000-4000-8000-000000000001','Synthetic','fe182000-0000-4000-8000-000000000001'),
 ('fe185000-0000-4000-8000-000000000002','fe184000-0000-4000-8000-000000000002','Synthetic','fe182000-0000-4000-8000-000000000002');
-- Leads de paciente na empresa da EVA (E1): é nela que a cortesia é concedida, inclusive para quem só é de E2.
insert into public.crm_leads(id,empresa_id,pipeline_id,stage_id,contact_name,contact_number) values
 ('fe186000-0000-4000-8000-000000000003','fe182000-0000-4000-8000-000000000001','fe184000-0000-4000-8000-000000000001','fe185000-0000-4000-8000-000000000001','Synthetic franchisee','5511999183003'),
 ('fe186000-0000-4000-8000-000000000004','fe182000-0000-4000-8000-000000000001','fe184000-0000-4000-8000-000000000001','fe185000-0000-4000-8000-000000000001','Synthetic team seller','5511999183004'),
 ('fe186000-0000-4000-8000-000000000005','fe182000-0000-4000-8000-000000000001','fe184000-0000-4000-8000-000000000001','fe185000-0000-4000-8000-000000000001','Synthetic two companies','5511999183005'),
 ('fe186000-0000-4000-8000-000000000015','fe182000-0000-4000-8000-000000000002','fe184000-0000-4000-8000-000000000002','fe185000-0000-4000-8000-000000000002','Synthetic two companies F','5511999183005'),
 ('fe186000-0000-4000-8000-000000000007','fe182000-0000-4000-8000-000000000001','fe184000-0000-4000-8000-000000000001','fe185000-0000-4000-8000-000000000001','Synthetic E2 franchisee','5511999183007'),
 ('fe186000-0000-4000-8000-000000000008','fe182000-0000-4000-8000-000000000001','fe184000-0000-4000-8000-000000000001','fe185000-0000-4000-8000-000000000001','Synthetic E2 team seller','5511999183008'),
 ('fe186000-0000-4000-8000-000000000009','fe182000-0000-4000-8000-000000000001','fe184000-0000-4000-8000-000000000001','fe185000-0000-4000-8000-000000000001','Synthetic no phone','5511999183009');

-- 07 e 08 não são membros de nenhuma empresa e só estão na unidade/equipe de E2.
select is((select count(*)::integer from public.crm_empresa_members
  where user_id in ('fe181000-0000-4000-8000-000000000007','fe181000-0000-4000-8000-000000000008'))
  +(select count(*)::integer from public.commercial_teams t join public.commercial_team_members m on m.team_id=t.id
    where m.seller_user_id='fe181000-0000-4000-8000-000000000008' and t.empresa_id<>'fe182000-0000-4000-8000-000000000002')
  +(select count(*)::integer from private.eva_business_units
    where franchise_owner_user_id='fe181000-0000-4000-8000-000000000007' and empresa_id<>'fe182000-0000-4000-8000-000000000002'),0,
  'franqueado e vendedor da franquia pertencem só a E2');

-- Ataque: outra Diretoria da EVA, que não é o dono, tenta conceder (um, todos e a liberação por CPF).
select set_config('request.jwt.claims','{"role":"authenticated","sub":"fe181000-0000-4000-8000-000000000002"}',true);
set local role authenticated;
select throws_ok($$select public.eva_collaborator_benefit_grant('fe182000-0000-4000-8000-000000000001','fe181000-0000-4000-8000-000000000005',
  'Cortesia concedida por quem não é o dono','(11) 99918-3005')$$,'42501','collaborator_benefit_owner_required',
  'Diretoria que não é o dono não concede a cortesia');
select throws_ok($$select public.eva_collaborator_benefit_grant_all('fe182000-0000-4000-8000-000000000001','Cortesia para toda a equipe')$$,
  '42501','collaborator_benefit_owner_required','Diretoria que não é o dono não concede a todos');
select throws_ok($$select public.eva_collaborator_benefit_set('fe182000-0000-4000-8000-000000000001','Daniel',
  repeat('a',64),true)$$,'42501','collaborator_benefit_owner_required','Diretoria que não é o dono não registra a liberação');
select throws_ok($$select public.eva_collaborator_benefit_set('fe182000-0000-4000-8000-000000000001','Daniel',
  repeat('a',64),false)$$,'42501','collaborator_benefit_owner_required','Diretoria que não é o dono não revoga a liberação');
reset role;

-- Ataque: a Diretoria da franquia (E2, com MobiMedical) tenta conceder na própria empresa.
select set_config('request.jwt.claims','{"role":"authenticated","sub":"fe181000-0000-4000-8000-000000000006"}',true);
set local role authenticated;
select throws_ok($$select public.eva_collaborator_benefit_grant('fe182000-0000-4000-8000-000000000002','fe181000-0000-4000-8000-000000000005',
  'Cortesia concedida pela franquia','(11) 99918-3005')$$,'42501','collaborator_benefit_owner_required',
  'Diretoria da franquia (E2) não concede a cortesia');
reset role;

-- Ataque: o franqueado de verdade (dono da unidade de E2, sem Diretoria) tenta conceder.
select set_config('request.jwt.claims','{"role":"authenticated","sub":"fe181000-0000-4000-8000-000000000007"}',true);
set local role authenticated;
select throws_ok($$select public.eva_collaborator_benefit_grant('fe182000-0000-4000-8000-000000000002','fe181000-0000-4000-8000-000000000008',
  'Cortesia concedida pelo franqueado','(11) 99918-3008')$$,'42501',null,'franqueado não concede a cortesia');
reset role;
select is((select count(*)::integer from private.eva_collaborator_benefits
  where collaborator_user_id::text like 'fe181000-%'),0,'os ataques não gravam cortesia');
select is((select count(*)::integer from private.eva_collaborator_benefit_grants
  where empresa_id::text like 'fe182000-%'),0,'os ataques não gravam liberação');

-- Caminho legítimo: o dono, na empresa da EVA, concede a quem é da equipe por qualquer caminho.
select set_config('request.jwt.claims','{"role":"authenticated","sub":"fe181000-0000-4000-8000-000000000001"}',true);
set local role authenticated;
select is(public.eva_collaborator_benefit_set('fe182000-0000-4000-8000-000000000001','Daniel',repeat('a',64),false)->>'outcome',
  'NOT_FOUND','o dono passa da checagem da liberação');
select is(public.eva_collaborator_benefit_grant('fe182000-0000-4000-8000-000000000001','fe181000-0000-4000-8000-000000000003',
  'Cortesia — franqueado','(11) 99918-3003')->>'status','GRANTED','franqueado (dono de unidade de E1, sem vínculo de membro) recebe');
select is(public.eva_collaborator_benefit_grant('fe182000-0000-4000-8000-000000000001','fe181000-0000-4000-8000-000000000004',
  'Cortesia — vendedor da equipe','(11) 99918-3004')->>'status','GRANTED','vendedor só de commercial_team de E1 recebe');
select is(public.eva_collaborator_benefit_grant('fe182000-0000-4000-8000-000000000001','fe181000-0000-4000-8000-000000000005',
  'Cortesia — ativo em duas empresas','(11) 99918-3005')->>'status','GRANTED','quem é ativo em duas empresas recebe');
select is(public.eva_collaborator_benefit_grant('fe182000-0000-4000-8000-000000000001','fe181000-0000-4000-8000-000000000007',
  'Cortesia — franqueado da franquia')->>'status','GRANTED','franqueado só de E2 recebe a cortesia concedida na E1');
select is(public.eva_collaborator_benefit_grant('fe182000-0000-4000-8000-000000000001','fe181000-0000-4000-8000-000000000008',
  'Cortesia — vendedor da franquia')->>'status','GRANTED','vendedor só de E2 recebe a cortesia concedida na E1');
-- Sem telefone na identidade, o número digitado não concede (o portal não abriria).
select is(public.eva_collaborator_benefit_grant('fe182000-0000-4000-8000-000000000001','fe181000-0000-4000-8000-000000000009',
  'Cortesia — sem telefone','(11) 99918-3009')->'blockers','["PHONE_MISSING"]'::jsonb,
  'sem telefone na identidade a cortesia é recusada com PHONE_MISSING');
select lives_ok($$select public.eva_collaborator_benefit_grant_all('fe182000-0000-4000-8000-000000000001','Cortesia para toda a equipe')$$,
  'o dono concede a todos');
reset role;

select is((select count(*)::integer from public.eva_client_auth_links
  where empresa_id='fe182000-0000-4000-8000-000000000001' and status='ACTIVE'
    and (user_id,client_id) in (('fe181000-0000-4000-8000-000000000003'::uuid,'fe186000-0000-4000-8000-000000000003'::uuid),
      ('fe181000-0000-4000-8000-000000000004'::uuid,'fe186000-0000-4000-8000-000000000004'::uuid),
      ('fe181000-0000-4000-8000-000000000005'::uuid,'fe186000-0000-4000-8000-000000000005'::uuid),
      ('fe181000-0000-4000-8000-000000000007'::uuid,'fe186000-0000-4000-8000-000000000007'::uuid),
      ('fe181000-0000-4000-8000-000000000008'::uuid,'fe186000-0000-4000-8000-000000000008'::uuid))),5,
  'cada um fica ligado ao próprio lead da empresa da EVA');
select is((select count(*)::integer from private.eva_collaborator_benefits
  where granted_by_user_id='fe181000-0000-4000-8000-000000000001' and revoked_at is null
    and collaborator_user_id in ('fe181000-0000-4000-8000-000000000003','fe181000-0000-4000-8000-000000000004',
      'fe181000-0000-4000-8000-000000000005','fe181000-0000-4000-8000-000000000007','fe181000-0000-4000-8000-000000000008')),5,
  'as cinco cortesias são do dono');
select ok((select phone is null from public.eva_identity_profiles where user_id='fe181000-0000-4000-8000-000000000009')
  and not exists(select 1 from public.eva_client_auth_links where user_id='fe181000-0000-4000-8000-000000000009')
  and not exists(select 1 from private.eva_collaborator_benefits where collaborator_user_id='fe181000-0000-4000-8000-000000000009'),
  'quem não tem telefone fica sem telefone gravado, sem vínculo e sem cortesia');

select * from finish();
rollback;
