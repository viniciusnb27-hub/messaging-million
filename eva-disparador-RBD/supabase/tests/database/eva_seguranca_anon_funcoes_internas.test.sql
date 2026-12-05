-- 20261120300000_eva_seguranca_anon_funcoes_internas (leva única, frente segurança). Só catálogo:
-- nenhum dado, tudo volta no rollback. Prova que o anon perdeu o EXECUTE nas funções internas que
-- produção ainda deixava abertas em 14/11/2026 e que ninguém mais perdeu nada.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

-- Funções internas que o anon executava em produção em 14/11 (as que existem neste banco).
create temporary table seg_fechadas on commit drop as
select r.fn
from unnest(array[
  'gestor_private.action_enabled(uuid,text)',
  'gestor_private.audit_row_change()',
  'gestor_private.enforce_tenant_production_gate()',
  'gestor_private.guard_vertical_module_write()',
  'gestor_private.has_permission(uuid,text)',
  'gestor_private.is_active_member(uuid)',
  'gestor_private.is_platform_member(text[])',
  'gestor_private.prevent_mutation()',
  'gestor_private.search_customer_360(uuid,text,integer)',
  'gestor_private.tenant_feature_enabled(uuid,text)',
  'gestor_private.tenant_has_module(uuid,text)',
  'gestor_private.touch_updated_at()',
  'private.assert_agent_chain_configuration()',
  'private.assert_agent_device_tenant_integrity()',
  'private.assert_blast_campaign_tenant_integrity()',
  'private.crm_communication_can_see_user(uuid)',
  'private.crm_communication_role_label(uuid)',
  'private.eva_command_actor(uuid,text)',
  'private.eva_domain_required_capability(text)',
  'private.eva_franchise_reverse_share_for_payment(uuid,text)',
  'private.eva_json_hash(jsonb)',
  'private.eva_queue_assert(text)',
  'private.eva_queue_payload_safe(jsonb)',
  'private.eva_reserve_whatsapp_agent_reply_scope(uuid,uuid,uuid,text,text,text,uuid)',
  'private.eva_voice_transcription_resolve_armed_authorization_for_inbound(uuid,uuid,text,text)',
  'private.eva_workspace_domain(text)',
  'private.eva_workspace_required_capability(text)',
  'private.track_blast_contact_state()'
]) as t(name)
cross join lateral (select to_regprocedure(t.name) as fn) r
where r.fn is not null;

select extensions.ok((select count(*) from seg_fechadas) > 0,
  'o banco de teste tem funções internas da lista de 14/11');

select extensions.is(
  (select coalesce(array_agg(fn::text order by fn::text), '{}') from seg_fechadas
   where has_function_privilege('anon', fn, 'EXECUTE')),
  '{}'::text[],
  'anon não executa nenhuma função interna da lista de 14/11');

select extensions.is(
  (select coalesce(array_agg(fn::text order by fn::text), '{}') from seg_fechadas
   where exists (select 1 from pg_proc p, aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) a
                 where p.oid = fn and a.grantee = 0 and a.privilege_type = 'EXECUTE')),
  '{}'::text[],
  'nenhuma delas segue executável pelo PUBLIC');

-- Ninguém além do anon perdeu: quem tinha pelo PUBLIC ganhou o GRANT explícito. Os auxiliares
-- que as policies chamam seguem executáveis pelo authenticated e pelo service_role.
select extensions.is(
  (select coalesce(array_agg(fn::text order by fn::text), '{}') from seg_fechadas
   where fn::text in ('gestor_private.has_permission(uuid,text)',
                      'gestor_private.is_active_member(uuid)',
                      'gestor_private.is_platform_member(text[])',
                      'gestor_private.tenant_has_module(uuid,text)',
                      'private.eva_domain_required_capability(text)')
     and (not has_function_privilege('authenticated', fn, 'EXECUTE')
          or not has_function_privilege('service_role', fn, 'EXECUTE'))),
  '{}'::text[],
  'authenticated e service_role seguem executando os auxiliares das policies');


-- Exceção revisada: as policies do MobiPedidos chamam pedidos_private.current_user_id().
select extensions.ok(
  to_regprocedure('pedidos_private.current_user_id()') is null
  or has_function_privilege('anon', 'pedidos_private.current_user_id()', 'EXECUTE'),
  'pedidos_private.current_user_id() continua executável pelo anon (policies do MobiPedidos)');

-- O anon continua sem USAGE nos schemas internos (a primeira barreira).
select extensions.ok(
  not exists (select 1 from pg_namespace n
              where n.nspname in ('private', 'gestor_private', 'pedidos_private')
                and has_schema_privilege('anon', n.oid, 'USAGE')),
  'anon sem USAGE em private, gestor_private e pedidos_private');

-- As exceções públicas revisadas seguem abertas para o anon (hook, portão, vitrine, rastreio).
select extensions.ok(
  coalesce(bool_and(has_function_privilege('anon', fn, 'EXECUTE')), true),
  'anon segue executando o hook do PostgREST, o portão do paciente, a vitrine e o rastreio')
from (select to_regprocedure(name) as fn
      from unnest(array['public.eva_enforce_patient_data_api()',
                        'public.eva_patient_auth_session_gate()',
                        'pedidos.mobipedidos_public_storefront(text)',
                        'pedidos.mobipedidos_track_order(text)']) as t(name)) s
where fn is not null;

select * from extensions.finish();
rollback;
