-- Cadastro do portal concluído → Meta CompleteRegistration, e três gatilhos novos dos Fluxos (28/10).
--
-- 1. registration.completed (o marco "canônico futuro" do mapa de conversões, 20261026320000)
--    passa a existir. O autocadastro do portal (public.eva_patient_self_registration_bind_account,
--    também usado pelo cadastro pelo chat do WhatsApp) cria a conta sem cliente do CRM: o lead só
--    é ligado depois, quando o portal materializa o cliente (private.eva_patient_plan_scope(uid,true):
--    reaproveita o único lead sem conta do mesmo celular confirmado, que é o lead do site, ou cria
--    um), ou por outro caminho que grave public.eva_client_auth_links. O lugar em que a conta e o
--    lead se conhecem é a linha ACTIVE de eva_client_auth_links; por isso o marco nasce de um
--    gatilho nela, e não da ligação da conta (sem lead) nem de um remendo no corpo do plan_scope.
--    * Só conta nascida do autocadastro (eva_identity_profiles.identity_source =
--      'portal_self_registration', ativa). Equipe, paciente separado e importação não contam.
--    * Uma vez por conta, para sempre (private.eva_portal_registration_conversions, chave user_id).
--      Contas que já tinham vínculo antes desta migration não ganham evento retroativo, e conta
--      cadastrada há mais de 7 dias (a janela de eventos da Meta) também não: um cadastro antigo
--      ligado agora não vira "cadastro concluído" de hoje.
--    * Evento com aggregate 'client' = lead e payload client_id/lead_id, como trial.started: o
--      gatilho das conversões (flag eva.ads_conversions, que segue como está) acha o lead e
--      enfileira CompleteRegistration; o Fluxo acha o mesmo lead. Sem dado pessoal no payload.
--    * Payload também leva a origem do lead (primeira linha de public.crm_lead_origins: source e
--      attribution channel/utm_source/utm_medium/utm_campaign). Nada de cnpj nem dado pessoal.
--    * Falha aqui nunca derruba o vínculo (vira warning, como o gatilho das conversões) e fica
--      contada em private.eva_portal_conversion_failures (sqlstate, sem dado pessoal; 20261031150400).
-- 2. Fluxos: gatilhos cadastro_portal_concluido (registration.completed), consulta_gratis_liberada
--    (trial.started) e consulta_solicitada, "Pedido de consulta" (clinic.emergency_session.claimed:
--    o pedido de pronto atendimento registrado, ainda COMMIT_PENDING, antes de a LSX confirmar; não
--    quer dizer que a consulta abriu). O catálogo e a leitura do ledger de
--    private.eva_flow_enroll_company ganham os três por remendo de fragmento exato (mesmo OID, dono,
--    ACL e atributos). Cada nova tentativa do mesmo pedido gera outro claimed: no mesmo fluxo, o
--    lead entra no máximo uma vez por consulta_solicitada a cada 1 hora.
--    private.eva_flow_lead_of_event acha o lead do evento da sessão de pronto atendimento
--    (beneficiary_client_id: para um dependente, é o lead do dependente, não o do titular) e passa
--    de immutable para stable, porque agora lê uma tabela. O flag eva.fluxos_execucao não muda.
--
-- Nenhum flag, provedor, mensagem, cobrança ou segredo.
--
-- SECURITY DEFINER (justificativa): o gatilho lê eva_identity_profiles e grava na tabela private
-- nova (RLS ligada, policy que nega tudo, nenhum GRANT) e no eva_event_ledger; não tem EXECUTE para
-- a API. As funções dos Fluxos remendadas mantêm o que já tinham.
begin;

create table private.eva_portal_registration_conversions (
  user_id uuid primary key references auth.users(id) on delete cascade,
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  client_id uuid not null,
  ledger_event_id uuid not null,
  created_at timestamptz not null default clock_timestamp()
);
alter table private.eva_portal_registration_conversions enable row level security;
create policy eva_portal_registration_conversions_no_direct_access on private.eva_portal_registration_conversions
  as restrictive for all to public using (false) with check (false);
revoke all on private.eva_portal_registration_conversions from public, anon, authenticated, service_role;

-- SECURITY DEFINER (justificativa): gatilho de eva_client_auth_links; lê a identidade, grava a
-- marca de uma vez por conta e o evento no ledger. Sem EXECUTE para nenhum papel da API.
create function private.eva_portal_registration_completed_on_link()
returns trigger language plpgsql security definer set search_path = '' as $$
declare
  v_event uuid := gen_random_uuid();
  v_product uuid;
  v_origin record;
begin
  begin
    if new.status is distinct from 'ACTIVE' then return null; end if;
    if not exists (select 1 from public.eva_identity_profiles ip
        where ip.user_id = new.user_id and ip.identity_source = 'portal_self_registration'
          and ip.status = 'active' and ip.created_at > pg_catalog.now() - interval '7 days') then
      return null;
    end if;
    if not exists (select 1 from public.crm_leads l where l.id = new.client_id and l.empresa_id = new.empresa_id) then
      return null;
    end if;
    select c.product_id into v_product from public.eva_clinic_product_config c
     where c.empresa_id = new.empresa_id and c.provider_key = 'MOBIMEDICAL' and c.enabled
     order by c.created_at limit 1;
    insert into private.eva_portal_registration_conversions(user_id, empresa_id, client_id, ledger_event_id)
    values (new.user_id, new.empresa_id, new.client_id, v_event)
    on conflict (user_id) do nothing;
    if not found then return null; end if;
    select o.source as origin_source, o.attribution->>'channel' as origin_channel,
           o.attribution->>'utm_source' as utm_source, o.attribution->>'utm_medium' as utm_medium,
           o.attribution->>'utm_campaign' as utm_campaign
      into v_origin
      from public.crm_lead_origins o
     where o.lead_id = new.client_id and o.empresa_id = new.empresa_id
     order by o.first_seen_at, o.created_at, o.id limit 1;
    insert into public.eva_event_ledger(id, empresa_id, product_id, aggregate_type, aggregate_id, event_type,
      reason_code, payload, actor_user_id)
    values (v_event, new.empresa_id, v_product, 'client', new.client_id, 'registration.completed',
      'CLINIC_OPERATION',
      jsonb_build_object('empresa_id', new.empresa_id, 'client_id', new.client_id, 'lead_id', new.client_id,
        'actor', 'PATIENT', 'source', 'portal_self_registration',
        'origin_source', v_origin.origin_source, 'origin_channel', v_origin.origin_channel,
        'origin_utm_source', v_origin.utm_source, 'origin_utm_medium', v_origin.utm_medium,
        'origin_utm_campaign', v_origin.utm_campaign),
      new.user_id);
  exception when others then
    raise warning 'portal_registration_completed_failed: %', sqlstate;
    -- Contagem da falha sem derrubar o vínculo; se até isto falhar, segue sem contar.
    begin
      insert into private.eva_portal_conversion_failures(sqlstate) values (sqlstate);
    exception when others then null;
    end;
  end;
  return null;
end;
$$;
revoke all on function private.eva_portal_registration_completed_on_link() from public, anon, authenticated, service_role;

create trigger eva_portal_registration_completed_on_link
  after insert on public.eva_client_auth_links
  for each row when (new.status = 'ACTIVE')
  execute function private.eva_portal_registration_completed_on_link();
create trigger eva_portal_registration_completed_on_link_activated
  after update of status on public.eva_client_auth_links
  for each row when (new.status = 'ACTIVE' and old.status is distinct from 'ACTIVE')
  execute function private.eva_portal_registration_completed_on_link();

-- Migration-only exact-fragment patching (fails closed on an unexpected deployed body).
create function private.eva_portal_signup_flow_patch(p_target regprocedure, p_old text, p_new text)
returns void language plpgsql set search_path = '' as $$
declare b pg_catalog.pg_proc; a pg_catalog.pg_proc; d text;
begin
  select * into strict b from pg_catalog.pg_proc where oid = p_target;
  d := pg_catalog.pg_get_functiondef(p_target);
  if length(p_old) = 0 or (length(d) - length(replace(d, p_old, ''))) / length(p_old) <> 1 then
    raise exception 'portal_signup_flow_definition_mismatch: %', p_target;
  end if;
  execute replace(d, p_old, p_new);
  select * into strict a from pg_catalog.pg_proc where oid = p_target;
  if a.oid is distinct from b.oid or a.proowner is distinct from b.proowner
  or a.proacl is distinct from b.proacl or a.prosecdef is distinct from b.prosecdef
  or a.proconfig is distinct from b.proconfig or a.provolatile is distinct from b.provolatile then
    raise exception 'portal_signup_flow_security_changed: %', p_target;
  end if;
end;
$$;
revoke all on function private.eva_portal_signup_flow_patch(regprocedure, text, text) from public, anon, authenticated, service_role;

-- Catálogo: os três gatilhos novos, disponíveis, lidos do eva_event_ledger.
select private.eva_portal_signup_flow_patch('private.eva_flow_trigger_catalog()',
 $old$    ('consulta_concluida','Consulta concluída','EVENTO',true,'eva_event_ledger'),$old$,
 $new$    ('cadastro_portal_concluido','Cadastro no portal concluído','EVENTO',true,'eva_event_ledger registration.completed'),
    ('consulta_gratis_liberada','Consulta grátis liberada','EVENTO',true,'eva_event_ledger trial.started'),
    ('consulta_solicitada','Pedido de consulta','EVENTO',true,'eva_event_ledger clinic.emergency_session.claimed'),
    ('consulta_concluida','Consulta concluída','EVENTO',true,'eva_event_ledger'),$new$);

-- Lead do evento: a sessão de pronto atendimento aponta para quem é atendido. Lê uma tabela,
-- então deixa de ser immutable (stable; o resto do corpo é o mesmo).
alter function private.eva_flow_lead_of_event(text, uuid, jsonb) stable;
select private.eva_portal_signup_flow_patch('private.eva_flow_lead_of_event(text,uuid,jsonb)',
 $old$  if p_aggregate_type='client' then return p_aggregate; end if;$old$,
 $new$  if p_aggregate_type='client' then return p_aggregate; end if;
  if p_aggregate_type='clinic.emergency_session' then
    return (select s.beneficiary_client_id from private.eva_clinic_emergency_sessions s where s.id=p_aggregate);
  end if;$new$);

-- Leitura do ledger na matrícula: os três eventos novos e o gatilho de cada um.
select private.eva_portal_signup_flow_patch('private.eva_flow_enroll_company(uuid)',
 $old$  if v_events && array['pagamento_confirmado','cancelado','consulta_concluida'] then$old$,
 $new$  if v_events && array['pagamento_confirmado','cancelado','consulta_concluida',
      'cadastro_portal_concluido','consulta_gratis_liberada','consulta_solicitada'] then$new$);
select private.eva_portal_signup_flow_patch('private.eva_flow_enroll_company(uuid)',
 $old$         and (e.event_type in ('payment.received','payment.confirmed.internal','plan.cancelled','patient.clinic.consultation.terminal')$old$,
 $new$         and (e.event_type in ('payment.received','payment.confirmed.internal','plan.cancelled','patient.clinic.consultation.terminal',
                'registration.completed','trial.started','clinic.emergency_session.claimed')$new$);
select private.eva_portal_signup_flow_patch('private.eva_flow_enroll_company(uuid)',
 $old$      ev:=case when x.event_type in ('payment.received','payment.confirmed.internal') then 'pagamento_confirmado'$old$,
 $new$      ev:=case when x.event_type='registration.completed' then 'cadastro_portal_concluido'
               when x.event_type='trial.started' then 'consulta_gratis_liberada'
               when x.event_type='clinic.emergency_session.claimed' then 'consulta_solicitada'
               when x.event_type in ('payment.received','payment.confirmed.internal') then 'pagamento_confirmado'$new$);
-- Pedido de consulta: a nova tentativa do mesmo pedido (outro claimed) não matricula de novo o
-- mesmo lead no mesmo fluxo dentro de 1 hora.
select private.eva_portal_signup_flow_patch('private.eva_flow_enroll_company(uuid)',
 $old$          if private.eva_flow_enroll(f.id, x.lead_id, ev, case when ev='cancelado' then 'cancelado:'||x.lead_id else 'ev:'||x.id end) is not null then v_n:=v_n+1; end if;$old$,
 $new$          if (ev<>'consulta_solicitada' or not exists(select 1 from public.eva_flow_runs r
                where r.flow_id=f.id and r.lead_id=x.lead_id and r.trigger_event='consulta_solicitada'
                  and r.started_at > now()-interval '1 hour'))
             and private.eva_flow_enroll(f.id, x.lead_id, ev, case when ev='cancelado' then 'cancelado:'||x.lead_id else 'ev:'||x.id end) is not null then v_n:=v_n+1; end if;$new$);

drop function private.eva_portal_signup_flow_patch(regprocedure, text, text);

commit;
