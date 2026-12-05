-- C2 v2: consulta completa pelo WhatsApp, em cima do cadastro do chat (C1).
-- Fecha as três lacunas: (1) consulta paga com especialista e PIX no chat, (2) vídeo logo depois do
-- cadastro (1ª consulta grátis) e (3) titular pedindo para dependente coberto. Tudo pelas mesmas
-- RPCs e Edges do portal, chamadas com a sessão nativa que a C1 já abre (withNativeSession). O banco
-- só guarda o passo da conversa e devolve o escopo; nada aqui chama provedor, cobrança ou mensagem.
-- Flag eva.whatsapp_cadastro_chat (a mesma da C1), DESLIGADA.
-- dono: Ederson (Diretoria) liga a flag com o coordenador.
-- SECURITY DEFINER (justificativa): o estado e a sessão do chat ficam no schema private; as funções
-- recusam qualquer papel que não seja service_role e o EXECUTE é só do service_role.
begin;

create table private.eva_whatsapp_consulta_state (
  conversation_id uuid primary key references public.conversations(id) on delete cascade,
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  step text not null check (step ~ '^[A-Z_]{2,40}$'),
  beneficiary_client_id uuid,
  request_id uuid,
  -- Só opções mostradas ao cliente (id, nome da especialidade, datas e horários); nunca CPF, PIN ou telefone.
  data jsonb not null default '{}'::jsonb check (jsonb_typeof(data) = 'object' and pg_column_size(data) < 16000),
  expires_at timestamptz not null default now() + interval '30 minutes',
  updated_at timestamptz not null default now()
);
alter table private.eva_whatsapp_consulta_state enable row level security;
create policy eva_whatsapp_consulta_state_no_direct_access on private.eva_whatsapp_consulta_state
  for all to public using (false) with check (false);
revoke all on private.eva_whatsapp_consulta_state from public, anon, authenticated, service_role;

create function public.eva_whatsapp_consulta_state_get(p_conversation_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare s private.eva_whatsapp_consulta_state;
begin
  if auth.role() is distinct from 'service_role' then raise exception 'whatsapp_consulta_denied' using errcode = '42501'; end if;
  select * into s from private.eva_whatsapp_consulta_state where conversation_id = p_conversation_id;
  if s.conversation_id is null then return jsonb_build_object('active', false); end if;
  if s.expires_at <= now() then
    delete from private.eva_whatsapp_consulta_state where conversation_id = p_conversation_id;
    return jsonb_build_object('active', false);
  end if;
  return jsonb_build_object('active', true, 'step', s.step, 'beneficiaryClientId', s.beneficiary_client_id,
    'requestId', s.request_id, 'data', s.data);
end $$;
revoke all on function public.eva_whatsapp_consulta_state_get(uuid) from public, anon, authenticated;
grant execute on function public.eva_whatsapp_consulta_state_get(uuid) to service_role;

create function public.eva_whatsapp_consulta_state_set(
  p_conversation_id uuid, p_step text, p_beneficiary uuid default null, p_request_id uuid default null,
  p_data jsonb default '{}'::jsonb
) returns boolean language plpgsql security definer set search_path = '' as $$
declare v_empresa uuid;
begin
  if auth.role() is distinct from 'service_role' then raise exception 'whatsapp_consulta_denied' using errcode = '42501'; end if;
  select c.empresa_id into v_empresa from public.conversations c where c.id = p_conversation_id;
  if v_empresa is null or not private.eva_patient_plan_flag(v_empresa, 'eva.whatsapp_cadastro_chat') then return false; end if;
  insert into private.eva_whatsapp_consulta_state(conversation_id, empresa_id, step, beneficiary_client_id, request_id, data)
  values (p_conversation_id, v_empresa, p_step, p_beneficiary, p_request_id, coalesce(p_data, '{}'::jsonb))
  on conflict (conversation_id) do update set step = excluded.step, beneficiary_client_id = excluded.beneficiary_client_id,
    request_id = excluded.request_id, data = excluded.data, expires_at = now() + interval '30 minutes', updated_at = now();
  return true;
end $$;
revoke all on function public.eva_whatsapp_consulta_state_set(uuid, text, uuid, uuid, jsonb) from public, anon, authenticated;
grant execute on function public.eva_whatsapp_consulta_state_set(uuid, text, uuid, uuid, jsonb) to service_role;

create function public.eva_whatsapp_consulta_state_clear(p_conversation_id uuid)
returns boolean language plpgsql security definer set search_path = '' as $$
begin
  if auth.role() is distinct from 'service_role' then raise exception 'whatsapp_consulta_denied' using errcode = '42501'; end if;
  delete from private.eva_whatsapp_consulta_state where conversation_id = p_conversation_id;
  return true;
end $$;
revoke all on function public.eva_whatsapp_consulta_state_clear(uuid) from public, anon, authenticated;
grant execute on function public.eva_whatsapp_consulta_state_clear(uuid) to service_role;

-- Escopo de quem fala: conta da sessão do chat (só se autorizada: número do titular ou PIN), o cliente
-- no tenant e os dependentes cobertos do titular (só o primeiro nome).
create function public.eva_whatsapp_consulta_scope(p_conversation_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare s private.eva_whatsapp_chat_sessions; v_client uuid; v_empresa uuid; v_product uuid; v_deps jsonb;
begin
  if auth.role() is distinct from 'service_role' then raise exception 'whatsapp_consulta_denied' using errcode = '42501'; end if;
  select * into s from private.eva_whatsapp_chat_sessions where conversation_id = p_conversation_id and status = 'ACTIVE';
  if s.id is null or s.user_id is null or not private.eva_patient_plan_flag(s.empresa_id, 'eva.whatsapp_cadastro_chat') then
    return jsonb_build_object('outcome', 'NO_SESSION');
  end if;
  if (private.eva_whatsapp_chat_session_json(s)->>'authorized')::boolean is not true then
    return jsonb_build_object('outcome', 'NOT_AUTHORIZED');
  end if;
  select p.id into v_product from public.eva_products p where p.code = 'MOBIMEDICAL' and p.status = 'active';
  select al.client_id, al.empresa_id into v_client, v_empresa from public.eva_client_auth_links al
   where al.user_id = s.user_id and al.empresa_id = s.empresa_id and al.status = 'ACTIVE' limit 1;
  if v_client is null or v_product is null then return jsonb_build_object('outcome', 'NO_CLIENT'); end if;
  select coalesce(jsonb_agg(jsonb_build_object('clientId', d.id, 'firstName', split_part(btrim(coalesce(d.contact_name, '')), ' ', 1))
      order by d.contact_name), '[]'::jsonb) into v_deps
    from public.eva_client_relationships r
    join public.crm_leads d on d.id = r.beneficiary_client_id and d.empresa_id = r.empresa_id
   where r.empresa_id = v_empresa and r.product_id = v_product and r.responsible_client_id = v_client
     and r.relationship_type = 'DEPENDENT' and r.status = 'ACTIVE' and (r.valid_until is null or r.valid_until > now())
     and public.eva_client_status_resolve(r.empresa_id, d.id)->>'status' = 'DEPENDENTE';
  return jsonb_build_object('outcome', 'READY', 'empresaId', v_empresa, 'productId', v_product, 'clientId', v_client,
    'dependents', v_deps);
end $$;
revoke all on function public.eva_whatsapp_consulta_scope(uuid) from public, anon, authenticated;
grant execute on function public.eva_whatsapp_consulta_scope(uuid) to service_role;

-- Evento do Flow/Supervisor, canal whatsapp, sem dado pessoal. Só tipos conhecidos.
create function public.eva_whatsapp_consulta_event(p_conversation_id uuid, p_event text, p_payload jsonb default '{}'::jsonb)
returns boolean language plpgsql security definer set search_path = '' as $$
declare v_empresa uuid; v_product uuid;
begin
  if auth.role() is distinct from 'service_role' then raise exception 'whatsapp_consulta_denied' using errcode = '42501'; end if;
  if p_event not in ('whatsapp.consulta.video_enviada', 'whatsapp.consulta.dependente', 'whatsapp.consulta.especialista_pix',
      'whatsapp.consulta.especialista_confirmada', 'whatsapp.consulta.sem_cobertura') then return false; end if;
  select c.empresa_id into v_empresa from public.conversations c where c.id = p_conversation_id;
  if v_empresa is null or not private.eva_patient_plan_flag(v_empresa, 'eva.whatsapp_cadastro_chat') then return false; end if;
  select p.id into v_product from public.eva_products p where p.code = 'MOBIMEDICAL';
  insert into public.eva_event_ledger(empresa_id, product_id, aggregate_type, aggregate_id, event_type, reason_code, payload)
  values (v_empresa, v_product, 'conversation', p_conversation_id, p_event, 'CLINIC_OPERATION',
    jsonb_build_object('channel', 'whatsapp', 'externalEffects', false)
      || coalesce((select jsonb_object_agg(k, v) from jsonb_each(coalesce(p_payload, '{}'::jsonb)) as t(k, v)
                    where k in ('kind', 'amountCents', 'decision', 'subscriber')), '{}'::jsonb));
  return true;
end $$;
revoke all on function public.eva_whatsapp_consulta_event(uuid, text, jsonb) from public, anon, authenticated;
grant execute on function public.eva_whatsapp_consulta_event(uuid, text, jsonb) to service_role;

commit;
