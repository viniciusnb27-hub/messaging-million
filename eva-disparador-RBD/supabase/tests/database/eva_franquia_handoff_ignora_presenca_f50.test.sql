-- F50-R: o trigger enforce_online_campaign_handoff nao devolve para a fila o lead atribuido pelo
-- rodizio da franquia a vendedor sem presenca legada. Sem a flag, o comportamento legado fica.
-- Tudo revertido no fim.
begin;

create extension if not exists pgtap with schema extensions;
select plan(6);

insert into auth.users (
  id, instance_id, aud, role, email, encrypted_password, email_confirmed_at,
  raw_app_meta_data, raw_user_meta_data, created_at, updated_at
)
select ('f5090000-0000-0000-0000-00000000000' || n)::uuid, '00000000-0000-0000-0000-000000000000',
  'authenticated', 'authenticated', 'f50r-user-' || n || '@example.test', 'not-used', now(),
  '{"provider":"email"}', '{}'::jsonb, now(), now()
from generate_series(1, 3) n
on conflict (id) do nothing;
insert into public.profiles (id, name, email, active)
select ('f5090000-0000-0000-0000-00000000000' || n)::uuid, (array['Diretoria','Sup','Vend'])[n],
  'f50r-user-' || n || '@example.test', true
from generate_series(1, 3) n
on conflict (id) do update set name = excluded.name, active = true;
insert into public.crm_empresas (id, name, slug, active)
values ('f5090000-0000-0000-0000-000000000010', 'F50 Handoff', 'f50-handoff', true)
on conflict (id) do update set active = true;
insert into public.crm_empresa_members (empresa_id, user_id, role, permissions, active)
select 'f5090000-0000-0000-0000-000000000010', ('f5090000-0000-0000-0000-00000000000' || n)::uuid,
  case when n = 1 then 'admin' else 'operator' end, '{}'::jsonb, true
from generate_series(1, 3) n
on conflict (empresa_id, user_id) do update set active = true;
insert into public.user_roles (user_id, role) values
  ('f5090000-0000-0000-0000-000000000001', 'c_level'),
  ('f5090000-0000-0000-0000-000000000002', 'franchise_manager'),
  ('f5090000-0000-0000-0000-000000000003', 'seller')
on conflict do nothing;
insert into private.eva_c_level_owner(singleton, user_id, active, appointed_by, appointment_reason)
values (true, 'f5090000-0000-0000-0000-000000000001', true, 'f5090000-0000-0000-0000-000000000001', 'f50r pgTAP owner')
on conflict (singleton) do update set user_id = excluded.user_id, active = true,
  appointed_by = excluded.appointed_by, appointment_reason = excluded.appointment_reason,
  revoked_at = null, revoked_by = null, revocation_reason = null;
insert into public.pipelines(id, name, owner_id, position, empresa_id)
values ('f5090000-0000-0000-0000-000000000301', 'F50R pipeline', 'f5090000-0000-0000-0000-000000000001', 0,
  'f5090000-0000-0000-0000-000000000010');
insert into public.pipeline_stages(id, pipeline_id, name, position, color, empresa_id)
values ('f5090000-0000-0000-0000-000000000302', 'f5090000-0000-0000-0000-000000000301', 'Novo', 0, 'slate',
  'f5090000-0000-0000-0000-000000000010');

insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled)
select 'f5090000-0000-0000-0000-000000000010', k, true
from unnest(array['eva.franquia_equipe', 'eva.distribuicao_franquia']) k;

select set_config('request.jwt.claims', '{"sub":"f5090000-0000-0000-0000-000000000001","role":"authenticated"}', true);
set local role authenticated;
select set_config('f50r.u', (public.eva_revenda_create('f5090000-0000-0000-0000-000000000010', 'Franquia F50', 'F50-R',
  'f5090000-0000-0000-0000-000000000002', 'f50r franquia', 'f50r-create-01')->>'businessUnitId'), true);
select public.eva_revenda_set_sales_ready('f5090000-0000-0000-0000-000000000010', current_setting('f50r.u')::uuid,
  true, 'f50r libera', 'f50r-ready-01');
select public.eva_franquia_membro_cadastrar('f5090000-0000-0000-0000-000000000010', current_setting('f50r.u')::uuid,
  'f5090000-0000-0000-0000-000000000003'::uuid, 'vendedor', 'MEI', true, true, 'vendedor disponível');
select public.eva_franquia_parametros_set('f5090000-0000-0000-0000-000000000010', current_setting('f50r.u')::uuid,
  null, null, null, '00:00', '23:59:59', '{1,2,3,4,5,6,7}', 'horário de teste', null);
reset role;

select set_config('request.jwt.claims', '{}', true);
insert into public.crm_leads(id, empresa_id, pipeline_id, stage_id, contact_name, lifecycle_status)
values ('f5090000-0000-0000-0000-000000000401', 'f5090000-0000-0000-0000-000000000010',
  'f5090000-0000-0000-0000-000000000301', 'f5090000-0000-0000-0000-000000000302', 'Lead F50', 'active');

select is((select count(*)::int from public.seller_presence
    where seller_id = 'f5090000-0000-0000-0000-000000000003'), 0,
  'o vendedor da franquia nao tem presenca legada (offline)');

-- Rodizio atribui o vendedor da franquia.
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select is(public.eva_franquia_distribuir_lead('f5090000-0000-0000-0000-000000000010',
    'f5090000-0000-0000-0000-000000000401', 'handoff_ia')->>'status', 'atribuido',
  'o rodizio atribui o lead ao vendedor da franquia');

-- Update que dispara o trigger (routing_source da campanha): com a flag ligada o lead continua atribuido.
-- O vendedor esta no funil do lead (pipeline_sellers), como no caminho legado.
insert into public.pipeline_sellers(pipeline_id, seller_id, position, empresa_id)
values ('f5090000-0000-0000-0000-000000000301', 'f5090000-0000-0000-0000-000000000003', 1,
  'f5090000-0000-0000-0000-000000000010')
on conflict do nothing;
update public.crm_leads set routing_source = 'campaign_qualified_reply'
where id = 'f5090000-0000-0000-0000-000000000401';
select is((select assigned_seller_id from public.crm_leads where id = 'f5090000-0000-0000-0000-000000000401'),
  'f5090000-0000-0000-0000-000000000003'::uuid,
  'vendedor offline da franquia continua atribuido depois do update (flag ligada)');
select isnt((select routing_status from public.crm_leads where id = 'f5090000-0000-0000-0000-000000000401'),
  'queued', 'o lead nao volta para a fila');

-- Academy em enforce e o vendedor sem matricula: a excecao nao vale (mesma trava do legado).
update public.crm_leads set routing_source = null where id = 'f5090000-0000-0000-0000-000000000401';
insert into academy.eva_lead_release_policies(empresa_id, mode)
values ('f5090000-0000-0000-0000-000000000010', 'enforce');
update public.crm_leads set routing_source = 'campaign_qualified_reply'
where id = 'f5090000-0000-0000-0000-000000000401';
select is((select assigned_seller_id from public.crm_leads where id = 'f5090000-0000-0000-0000-000000000401'),
  null::uuid, 'Academy bloqueando o vendedor: a excecao da franquia nao segura o lead');
delete from academy.eva_lead_release_policies where empresa_id = 'f5090000-0000-0000-0000-000000000010';

-- (Vendedor fora do funil do lead não é testado: a FK assigned_pipeline_seller_fkey já impede
-- lead atribuído a quem não está em pipeline_sellers do funil.)

-- Legado: sem a flag, o vendedor sem presenca online volta para a fila e o vendedor e limpo.
update private.eva_feature_flag_overrides set enabled = false
where empresa_id = 'f5090000-0000-0000-0000-000000000010' and flag_key = 'eva.distribuicao_franquia';
update public.crm_leads set routing_source = null, assigned_seller_id = 'f5090000-0000-0000-0000-000000000003',
  lead_queue_id = null, routing_status = 'assigned'
where id = 'f5090000-0000-0000-0000-000000000401';
update public.crm_leads set routing_source = 'campaign_qualified_reply'
where id = 'f5090000-0000-0000-0000-000000000401';
select is((select assigned_seller_id from public.crm_leads where id = 'f5090000-0000-0000-0000-000000000401'),
  null::uuid, 'sem a flag o comportamento legado devolve o lead para a fila (sem vendedor)');

select * from finish();
rollback;
