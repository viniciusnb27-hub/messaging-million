-- Execute all assertions as the database owner, except the runtime RPC calls
-- which deliberately exercise its authenticated grant and JWT-derived actor.
do $$
declare v jsonb;
begin
  perform set_config('request.jwt.claims', '{"sub":"10000000-0000-0000-0000-000000000001","role":"authenticated"}', false);
  execute 'set local role authenticated';
  select public.eva_my_runtime_context('20000000-0000-0000-0000-000000000002') into v;
  if v->>'empresaId' <> '20000000-0000-0000-0000-000000000002' then raise exception 'owner without membership denied: %', v; end if;
  execute 'reset role';

  perform set_config('request.jwt.claims', '{"sub":"10000000-0000-0000-0000-000000000002","role":"authenticated"}', false);
  execute 'set local role authenticated';
  select public.eva_my_runtime_context('20000000-0000-0000-0000-000000000001') into v;
  if v->>'empresaId' <> '20000000-0000-0000-0000-000000000001' then raise exception 'active member denied: %', v; end if;
  execute 'reset role';

  if private.eva_can_access_single_eva_context('20000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000003') then raise exception 'inactive profile accepted through membership'; end if;
  if private.eva_can_access_single_eva_context('20000000-0000-0000-0000-000000000003', '10000000-0000-0000-0000-000000000001') then raise exception 'inactive company accepted for owner'; end if;
  if private.eva_can_access_single_eva_context('20000000-0000-0000-0000-000000000002', '10000000-0000-0000-0000-000000000004') then raise exception 'ordinary admin crossed unassigned context'; end if;

  if private.eva_resolve_profile_user_id('10000000-0000-0000-0000-000000000005') is not null then raise exception 'legacy no-profile fixture is invalid'; end if;
  if not private.eva_has_capability('20000000-0000-0000-0000-000000000001'::uuid,'crm.lead.read'::text,'10000000-0000-0000-0000-000000000005'::uuid) then raise exception 'legacy member capability lost without profile'; end if;
  if private.eva_has_capability('20000000-0000-0000-0000-000000000001'::uuid,'finance.management.read'::text,'10000000-0000-0000-0000-000000000005'::uuid) then raise exception 'legacy member gained unrelated capability'; end if;

  update public.test_effects set enabled = true;
  if (private.eva_campaign_dispatch_ready('whatsapp', '30000000-0000-0000-0000-000000000001')->>'allowed') <> 'true' then raise exception 'active owner campaign was not ready'; end if;
  update public.test_effects set enabled = false;
  if (private.eva_campaign_dispatch_ready('whatsapp', '30000000-0000-0000-0000-000000000001')->>'reason') <> 'external_effect_disabled' then raise exception 'effect-disabled campaign was allowed'; end if;

  perform set_config('request.jwt.claims', '{"sub":"10000000-0000-0000-0000-000000000001","role":"authenticated"}', false);
  execute 'set local role authenticated';
  if (select count(*) from public.blast_contacts where campaign_id='30000000-0000-0000-0000-000000000002') <> 7 then raise exception 'owner could not read seven non-creator contacts'; end if;
  update public.blast_contacts set status='sent' where campaign_id='30000000-0000-0000-0000-000000000002';
  if found then raise exception 'owner received mutation authority'; end if;
  execute 'reset role';
  perform set_config('request.jwt.claims', '{"sub":"10000000-0000-0000-0000-000000000004","role":"authenticated"}', false);
  execute 'set local role authenticated';
  if exists(select 1 from public.blast_contacts where campaign_id='30000000-0000-0000-0000-000000000002') then raise exception 'ordinary admin can read contacts'; end if;
  execute 'reset role';
  perform set_config('request.jwt.claims', '{"sub":"10000000-0000-0000-0000-000000000006","role":"authenticated"}', false);
  execute 'set local role authenticated';
  if exists(select 1 from public.blast_contacts where campaign_id='30000000-0000-0000-0000-000000000002') then raise exception 'non-owner C-Level can read contacts'; end if;
  execute 'reset role';
  perform set_config('request.jwt.claims', '{"sub":"10000000-0000-0000-0000-000000000001","role":"authenticated"}', false);
  execute 'set local role authenticated';
  if exists(select 1 from public.blast_contacts where campaign_id='30000000-0000-0000-0000-000000000003') then raise exception 'owner can read inactive-company contacts'; end if;
  execute 'reset role';
end;
$$;

select 'SINGLE_EVA_CONTEXT_RUNTIME_PASS' as result;
