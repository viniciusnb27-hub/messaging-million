-- Trem 47 / F8, sugestões 14 e 15: aviso ao vendedor que recebe lead e redistribuição
-- quando ele não responde em X minutos de horário comercial. Tudo revertido no fim.
begin;

create extension if not exists pgtap with schema extensions;
select plan(28);

-- 01 Diretoria (dono) · 02 supervisora · 03 vendedor 1 · 04 vendedor 2 · 05 vendedor interno da Yatta
insert into auth.users (
  id, instance_id, aud, role, email, encrypted_password, email_confirmed_at,
  raw_app_meta_data, raw_user_meta_data, created_at, updated_at
)
select ('f4790000-0000-0000-0000-00000000000' || n)::uuid, '00000000-0000-0000-0000-000000000000',
  'authenticated', 'authenticated', 'f47r-user-' || n || '@example.test', 'not-used', now(),
  '{"provider":"email"}', '{}'::jsonb, now(), now()
from generate_series(1, 5) n
on conflict (id) do nothing;
insert into public.profiles (id, name, email, active)
select ('f4790000-0000-0000-0000-00000000000' || n)::uuid, (array['Diretoria','Sup','Vend 1','Vend 2','Interno'])[n],
  'f47r-user-' || n || '@example.test', true
from generate_series(1, 5) n
on conflict (id) do update set name = excluded.name, active = true;
insert into public.crm_empresas (id, name, slug, active)
values ('f4790000-0000-0000-0000-000000000010', 'F47 Redistribuição', 'f47-redistribuicao', true)
on conflict (id) do update set active = true;
insert into public.crm_empresa_members (empresa_id, user_id, role, permissions, active)
select 'f4790000-0000-0000-0000-000000000010', ('f4790000-0000-0000-0000-00000000000' || n)::uuid,
  case when n = 1 then 'admin' else 'operator' end, '{}'::jsonb, true
from generate_series(1, 5) n
on conflict (empresa_id, user_id) do update set active = true;
insert into public.user_roles (user_id, role) values
  ('f4790000-0000-0000-0000-000000000001', 'c_level'),
  ('f4790000-0000-0000-0000-000000000002', 'franchise_manager'),
  ('f4790000-0000-0000-0000-000000000003', 'seller'),
  ('f4790000-0000-0000-0000-000000000004', 'seller'),
  ('f4790000-0000-0000-0000-000000000005', 'seller')
on conflict do nothing;
insert into private.eva_c_level_owner(singleton, user_id, active, appointed_by, appointment_reason)
values (true, 'f4790000-0000-0000-0000-000000000001', true, 'f4790000-0000-0000-0000-000000000001', 'f47r pgTAP owner')
on conflict (singleton) do update set user_id = excluded.user_id, active = true,
  appointed_by = excluded.appointed_by, appointment_reason = excluded.appointment_reason,
  revoked_at = null, revoked_by = null, revocation_reason = null;
insert into public.pipelines(id, name, owner_id, position, empresa_id)
values ('f4790000-0000-0000-0000-000000000301', 'F47R pipeline', 'f4790000-0000-0000-0000-000000000001', 0,
  'f4790000-0000-0000-0000-000000000010');
insert into public.pipeline_stages(id, pipeline_id, name, position, color, empresa_id)
values ('f4790000-0000-0000-0000-000000000302', 'f4790000-0000-0000-0000-000000000301', 'Novo', 0, 'slate',
  'f4790000-0000-0000-0000-000000000010');

-- Flags (a faixa transacional é da F7; aqui só o valor por empresa importa).
insert into private.eva_feature_flag_defaults(flag_key, enabled, config)
values ('eva.whatsapp_transacional', false, '{}'::jsonb) on conflict (flag_key) do nothing;
select is((select bool_or(enabled) from private.eva_feature_flag_defaults
    where flag_key in ('eva.franquia_aviso_vendedor', 'eva.franquia_redistribuicao')), false,
  'aviso e redistribuição nascem desligados');
insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled)
select 'f4790000-0000-0000-0000-000000000010', k, true
from unnest(array['eva.franquia_equipe', 'eva.distribuicao_franquia', 'eva.franquia_aviso_vendedor',
  'eva.whatsapp_transacional']) k;

select set_config('request.jwt.claims', '{"sub":"f4790000-0000-0000-0000-000000000001","role":"authenticated"}', true);
set local role authenticated;
select set_config('f47r.u', (public.eva_revenda_create('f4790000-0000-0000-0000-000000000010', 'Franquia R', 'F47-R',
  'f4790000-0000-0000-0000-000000000002', 'f47r franquia', 'f47r-create-01')->>'businessUnitId'), true);
select public.eva_revenda_set_sales_ready('f4790000-0000-0000-0000-000000000010', current_setting('f47r.u')::uuid,
  true, 'f47r libera', 'f47r-ready-01');
select public.eva_franquia_membro_cadastrar('f4790000-0000-0000-0000-000000000010', current_setting('f47r.u')::uuid,
  ('f4790000-0000-0000-0000-00000000000' || n)::uuid, 'vendedor', 'MEI', true, true, 'vendedor disponível')
from generate_series(3, 4) n;
-- Horário comercial o dia todo, todos os dias, para o teste não depender do relógio.
select public.eva_franquia_parametros_set('f4790000-0000-0000-0000-000000000010', current_setting('f47r.u')::uuid,
  null, null, null, '00:00', '23:59:59', '{1,2,3,4,5,6,7}', 'horário de teste', null);
select public.eva_franquia_whatsapp_aviso_set('f4790000-0000-0000-0000-000000000010', current_setting('f47r.u')::uuid,
  ('f4790000-0000-0000-0000-00000000000' || n)::uuid, '+55 11 90000-000' || n)
from generate_series(3, 4) n;
reset role;
select is((select redistribuir_minutos from private.eva_franquia_parametros
    where business_unit_id = current_setting('f47r.u')::uuid), 15, 'redistribuir em 15 min é o padrão');

select set_config('request.jwt.claims', '{}', true);
insert into public.crm_leads(id, empresa_id, pipeline_id, stage_id, contact_name, lifecycle_status)
values ('f4790000-0000-0000-0000-000000000401', 'f4790000-0000-0000-0000-000000000010',
  'f4790000-0000-0000-0000-000000000301', 'f4790000-0000-0000-0000-000000000302', 'Lead R', 'active');

-- ── 14. Aviso ao vendedor ───────────────────────────────────────────────────────────────────
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select set_config('f47r.d1', public.eva_franquia_distribuir_lead('f4790000-0000-0000-0000-000000000010',
  'f4790000-0000-0000-0000-000000000401', 'flow')::text, true);
select is(current_setting('f47r.d1')::jsonb->>'status', 'atribuido', 'a EVA atribui o lead');
select set_config('f47r.v1', current_setting('f47r.d1')::jsonb->>'vendedorId', true);
select is((select count(*)::integer from private.eva_franquia_avisos
    where user_id = current_setting('f47r.v1')::uuid and tipo = 'lead_recebido'
      and lead_id = 'f4790000-0000-0000-0000-000000000401'), 1, 'quem recebeu ganha um aviso no sistema');
select is((select whatsapp_status || '|' || whatsapp_motivo from private.eva_franquia_avisos
    where user_id = current_setting('f47r.v1')::uuid), 'pendente|aviso_vendedor',
  'o aviso fica pendente para o worker da F7, motivo aviso_vendedor');
select is((select count(*)::integer from private.eva_franquia_atribuicoes
    where lead_id = 'f4790000-0000-0000-0000-000000000401' and encerrado_em is null), 1,
  'a atribuição fica aberta esperando resposta');
select is((select p.destino || '|' || (p.texto like 'EVA: você recebeu um novo lead%')::text
    from public.eva_franquia_avisos_whatsapp_pegar(10) p),
  '551190000000' || right(current_setting('f47r.v1'), 1) || '|true',
  'o worker pega o aviso com o número do vendedor e o texto, sem dado do cliente');
select is((select count(*)::integer from public.eva_franquia_avisos_whatsapp_pegar(10)), 0,
  'o mesmo aviso não é pego duas vezes');
select lives_ok($$select public.eva_franquia_avisos_whatsapp_marcar((select id from private.eva_franquia_avisos
    where user_id = current_setting('f47r.v1')::uuid), 'enviado', null)$$, 'o worker marca enviado');
select is((select whatsapp_status from private.eva_franquia_avisos where user_id = current_setting('f47r.v1')::uuid),
  'enviado', 'o aviso fica como enviado');
select ok(not has_function_privilege('authenticated', 'public.eva_franquia_avisos_whatsapp_pegar(integer)', 'execute'),
  'usuário logado não pega avisos para envio');
select ok(not has_function_privilege('authenticated', 'public.eva_franquia_redistribuir_tick(integer,timestamptz)', 'execute'),
  'usuário logado não roda a redistribuição');

select set_config('request.jwt.claims', format('{"sub":"%s","role":"authenticated"}', current_setting('f47r.v1')), true);
set local role authenticated;
select is(jsonb_array_length(public.eva_franquia_meus_avisos('f4790000-0000-0000-0000-000000000010')->'avisos'), 1,
  'o vendedor vê o próprio aviso');
reset role;
select set_config('request.jwt.claims', '{"sub":"f4790000-0000-0000-0000-000000000002","role":"authenticated"}', true);
set local role authenticated;
select is(jsonb_array_length(public.eva_franquia_meus_avisos('f4790000-0000-0000-0000-000000000010')->'avisos'), 0,
  'outra pessoa não vê o aviso do vendedor');
select throws_ok($$select public.eva_franquia_lead_assumir('f4790000-0000-0000-0000-000000000010',
    'f4790000-0000-0000-0000-000000000401')$$, '22023', 'franquia_lead_nao_encontrado',
  'só o dono atual assume o lead');
reset role;

-- ── 15. Redistribuição sem resposta ────────────────────────────────────────────────────────
-- Desligada: nada muda.
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
update private.eva_franquia_atribuicoes set atribuido_em = '2026-11-02 16:30:00+00'
 where lead_id = 'f4790000-0000-0000-0000-000000000401' and encerrado_em is null;
select is((public.eva_franquia_redistribuir_tick(50, '2026-11-02 17:00:00+00')->>'redistribuidos')::integer, 0,
  'com a flag desligada não redistribui');
insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled)
values ('f4790000-0000-0000-0000-000000000010', 'eva.franquia_redistribuicao', true);
select is((public.eva_franquia_redistribuir_tick(50, '2026-11-02 16:40:00+00')->>'redistribuidos')::integer, 0,
  'antes dos 15 minutos não redistribui');
select is((public.eva_franquia_redistribuir_tick(50, '2026-11-02 17:00:00+00')->>'redistribuidos')::integer, 1,
  'sem resposta em 15 minutos a EVA redistribui');
select isnt((select assigned_seller_id::text from public.crm_leads where id = 'f4790000-0000-0000-0000-000000000401'),
  current_setting('f47r.v1'), 'o lead vai para o outro vendedor disponível');
select is((select count(*)::integer from private.eva_franquia_avisos
    where user_id = current_setting('f47r.v1')::uuid and tipo = 'lead_redistribuido'), 1,
  'quem perdeu o lead também é avisado');
select is((select tentativa from private.eva_franquia_atribuicoes
    where lead_id = 'f4790000-0000-0000-0000-000000000401' and encerrado_em is null), 2,
  'a nova atribuição é a 2ª tentativa');
-- Quem perdeu o lead não vê mais o nome dele no aviso.
select set_config('request.jwt.claims', format('{"sub":"%s","role":"authenticated"}', current_setting('f47r.v1')), true);
set local role authenticated;
select is((select count(*)::integer from jsonb_array_elements(
    public.eva_franquia_meus_avisos('f4790000-0000-0000-0000-000000000010', false)->'avisos') x
    where x->>'lead' = 'Lead R'), 0, 'o vendedor antigo não vê o nome do lead redistribuído');
reset role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
-- O 2º também não responde: não há 3º vendedor, o lead fica com ele.
update private.eva_franquia_atribuicoes set atribuido_em = '2026-11-02 17:00:00+00'
 where lead_id = 'f4790000-0000-0000-0000-000000000401' and encerrado_em is null;
select is((public.eva_franquia_redistribuir_tick(50, '2026-11-02 17:30:00+00')->>'semAlternativa')::integer, 1,
  'sem outro vendedor disponível o lead não volta para quem já recebeu');

-- O vendedor que responde (assume) encerra a espera.
select set_config('request.jwt.claims', '{}', true);
update public.crm_leads set assigned_seller_id = null, claimed_from_queue_id = null
 where id = 'f4790000-0000-0000-0000-000000000401';
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select set_config('f47r.v3', public.eva_franquia_distribuir_lead('f4790000-0000-0000-0000-000000000010',
  'f4790000-0000-0000-0000-000000000401', 'flow')->>'vendedorId', true);
select set_config('request.jwt.claims', format('{"sub":"%s","role":"authenticated"}', current_setting('f47r.v3')), true);
set local role authenticated;
select lives_ok($$select public.eva_franquia_lead_assumir('f4790000-0000-0000-0000-000000000010',
    'f4790000-0000-0000-0000-000000000401')$$, 'o vendedor assume pelo aviso');
reset role;
select is((select count(*)::integer from private.eva_franquia_atribuicoes
    where lead_id = 'f4790000-0000-0000-0000-000000000401' and encerrado_em is null), 0,
  'assumir encerra a espera sem redistribuir');

-- Passagem pela IA com a flag ligada: a EVA escolhe e registra; sem ninguém, fica com a EVA.
create or replace function public.create_crm_lead_for_transfer_pipeline_rr(_conversation_id uuid)
returns public.crm_leads language plpgsql security definer set search_path = '' as $stub$
declare v_lead public.crm_leads;
begin
  insert into public.pipeline_sellers(pipeline_id, seller_id, position, empresa_id)
  values ('f4790000-0000-0000-0000-000000000301', 'f4790000-0000-0000-0000-000000000005', 0,
    'f4790000-0000-0000-0000-000000000010') on conflict do nothing;
  insert into public.crm_leads(empresa_id, pipeline_id, stage_id, contact_name, lifecycle_status, assigned_seller_id)
  values ('f4790000-0000-0000-0000-000000000010', 'f4790000-0000-0000-0000-000000000301',
    'f4790000-0000-0000-0000-000000000302', 'IA handoff', 'active', 'f4790000-0000-0000-0000-000000000005')
  returning * into v_lead;
  return v_lead;
end; $stub$;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select set_config('f47r.ia1', (public.create_crm_lead_for_transfer(gen_random_uuid())).id::text, true);
select ok((select assigned_seller_id in ('f4790000-0000-0000-0000-000000000003'::uuid, 'f4790000-0000-0000-0000-000000000004'::uuid)
    from public.crm_leads where id = current_setting('f47r.ia1')::uuid),
  'com a flag ligada a passagem da IA vai para um vendedor disponível da franquia');
select is((select count(*)::integer from private.eva_franquia_atribuicoes
    where lead_id = current_setting('f47r.ia1')::uuid and encerrado_em is null), 1,
  'a passagem da IA registra a atribuição (aviso e redistribuição)');
select set_config('request.jwt.claims', '{"sub":"f4790000-0000-0000-0000-000000000001","role":"authenticated"}', true);
set local role authenticated;
select public.eva_franquia_disponibilidade_set('f4790000-0000-0000-0000-000000000010', current_setting('f47r.u')::uuid,
  ('f4790000-0000-0000-0000-00000000000' || n)::uuid, false)
from generate_series(3, 4) n;
reset role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select set_config('f47r.ia2', (public.create_crm_lead_for_transfer(gen_random_uuid())).id::text, true);
select is((select assigned_seller_id from public.crm_leads where id = current_setting('f47r.ia2')::uuid), null::uuid,
  'sem ninguém disponível o lead fica com a EVA, não com o vendedor da pipeline');

select * from finish();
rollback;
