-- Trem 47 / F8: desconto só com aprovação (I5).
-- O vendedor não aplica desconto (o preço da proposta vem do servidor, sem campo
-- de desconto). Ele PEDE; o supervisor da unidade ou a Diretoria aprova ou recusa,
-- e fica registrado quem decidiu, quando e com que papel. Ninguém aprova o próprio
-- pedido. A aprovação é o registro; aplicar o desconto no preço/cobrança é passo
-- posterior (financeiro, revisão humana) e não acontece aqui.
-- Atrás de eva.franquia_desconto_aprovacao (desligada).
-- SECURITY DEFINER (justificativa): as funções leem e gravam tabelas privadas (private.eva_franquia_*,
-- eva_business_units, metas, contratos) que o usuário não lê direto; cada RPC pública confere
-- quem chama (private.eva_franquia_assert_escopo ou auth.uid()) e as de serviço só têm GRANT a service_role.
begin;

create table private.eva_franquia_pedidos_desconto (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  business_unit_id uuid not null references private.eva_business_units(id) on delete restrict,
  lead_id uuid not null references public.crm_leads(id) on delete restrict,
  solicitado_por uuid not null references auth.users(id),
  desconto_bps integer not null check (desconto_bps between 1 and 5000),
  motivo text not null check (char_length(motivo) between 5 and 500),
  status text not null default 'pendente' check (status in ('pendente','aprovado','recusado','cancelado')),
  decidido_por uuid references auth.users(id),
  decidido_papel text check (decidido_papel in ('supervisor','clevel')),
  decidido_em timestamptz,
  nota_decisao text check (nota_decisao is null or char_length(nota_decisao) <= 500),
  criado_em timestamptz not null default now(),
  check ((status = 'pendente') = (decidido_em is null)),
  check (decidido_por is null or decidido_por <> solicitado_por)
);
create index eva_franquia_pedidos_desconto_unidade_idx
  on private.eva_franquia_pedidos_desconto(business_unit_id, status, criado_em desc);
create unique index eva_franquia_pedidos_desconto_um_pendente
  on private.eva_franquia_pedidos_desconto(lead_id) where status = 'pendente';
alter table private.eva_franquia_pedidos_desconto enable row level security;
revoke all on table private.eva_franquia_pedidos_desconto from public, anon, authenticated;
create policy eva_franquia_pedidos_desconto_sem_acesso_direto on private.eva_franquia_pedidos_desconto
  for all to authenticated using (false) with check (false);

-- O vendedor (ou supervisor) da unidade pede desconto para um lead da unidade.
create function public.eva_franquia_desconto_solicitar(
  p_empresa_id uuid, p_business_unit_id uuid, p_lead_id uuid, p_desconto_bps integer, p_motivo text
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_actor uuid; v_escopo text; v_unit_id uuid; v_unit private.eva_business_units; v_id uuid;
begin
  if not private.eva_chips_flag(p_empresa_id, 'eva.franquia_desconto_aprovacao') then
    raise exception 'franquia_desconto_desligado' using errcode = '42501';
  end if;
  if p_lead_id is null or p_desconto_bps is null or p_desconto_bps not between 1 and 5000
    or char_length(btrim(coalesce(p_motivo, ''))) not between 5 and 500 then
    raise exception 'franquia_desconto_invalido' using errcode = '22023';
  end if;
  select a.actor, a.escopo, a.unit_id into v_actor, v_escopo, v_unit_id
    from private.eva_franquia_assert_escopo(p_empresa_id, p_business_unit_id, false) a;
  select * into v_unit from private.eva_business_units u where u.id = v_unit_id;
  -- O lead precisa ser da fila da unidade; o vendedor só pede para lead dele.
  if not exists(select 1 from public.crm_leads l
      join public.crm_lead_intake_queues q on q.id = coalesce(l.claimed_from_queue_id, l.lead_queue_id)
       and q.empresa_id = l.empresa_id and q.commercial_team_id = v_unit.source_commercial_team_id
      where l.id = p_lead_id and l.empresa_id = p_empresa_id
        and (v_escopo <> 'vendedor' or l.assigned_seller_id = v_actor)) then
    raise exception 'franquia_lead_nao_encontrado' using errcode = '22023';
  end if;
  insert into private.eva_franquia_pedidos_desconto(empresa_id, business_unit_id, lead_id,
    solicitado_por, desconto_bps, motivo)
  values (p_empresa_id, v_unit.id, p_lead_id, v_actor, p_desconto_bps, btrim(p_motivo))
  returning id into v_id;
  insert into public.eva_event_ledger(empresa_id, aggregate_type, aggregate_id, event_type, reason_code,
    payload, actor_user_id)
  values (p_empresa_id, 'commercial.business_unit', v_unit.id, 'franquia.desconto_solicitado', 'USER_REQUEST',
    jsonb_build_object('pedidoId', v_id, 'leadId', p_lead_id, 'descontoBps', p_desconto_bps), v_actor);
  return jsonb_build_object('pedidoId', v_id, 'status', 'pendente', 'externalEffects', false);
end; $$;

-- Supervisor da unidade ou Diretoria decide. Quem pediu não decide.
create function public.eva_franquia_desconto_decidir(
  p_empresa_id uuid, p_pedido_id uuid, p_aprovar boolean, p_nota text default null
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_actor uuid; v_escopo text; v_unit_id uuid; v_pedido private.eva_franquia_pedidos_desconto;
begin
  if not private.eva_chips_flag(p_empresa_id, 'eva.franquia_desconto_aprovacao') then
    raise exception 'franquia_desconto_desligado' using errcode = '42501';
  end if;
  if p_pedido_id is null or p_aprovar is null then
    raise exception 'franquia_desconto_invalido' using errcode = '22023';
  end if;
  select * into v_pedido from private.eva_franquia_pedidos_desconto d
   where d.id = p_pedido_id and d.empresa_id = p_empresa_id for update;
  if not found then raise exception 'franquia_desconto_nao_encontrado' using errcode = '22023'; end if;
  select a.actor, a.escopo, a.unit_id into v_actor, v_escopo, v_unit_id
    from private.eva_franquia_assert_escopo(p_empresa_id, v_pedido.business_unit_id, true) a;
  if v_pedido.solicitado_por = v_actor then
    raise exception 'franquia_desconto_auto_aprovacao' using errcode = '42501';
  end if;
  if v_pedido.status <> 'pendente' then
    raise exception 'franquia_desconto_ja_decidido' using errcode = '22023';
  end if;
  update private.eva_franquia_pedidos_desconto
     set status = case when p_aprovar then 'aprovado' else 'recusado' end,
         decidido_por = v_actor, decidido_papel = v_escopo, decidido_em = now(),
         nota_decisao = nullif(left(btrim(coalesce(p_nota, '')), 500), '')
   where id = v_pedido.id;
  insert into public.eva_event_ledger(empresa_id, aggregate_type, aggregate_id, event_type, reason_code,
    payload, actor_user_id)
  values (p_empresa_id, 'commercial.business_unit', v_pedido.business_unit_id, 'franquia.desconto_decidido',
    case when v_escopo = 'clevel' then 'CLEVEL_DECISION' else 'USER_REQUEST' end,
    jsonb_build_object('pedidoId', v_pedido.id, 'aprovado', p_aprovar, 'papel', v_escopo,
      'descontoBps', v_pedido.desconto_bps), v_actor);
  return jsonb_build_object('pedidoId', v_pedido.id, 'status', case when p_aprovar then 'aprovado' else 'recusado' end,
    'decididoPor', v_actor, 'decididoPapel', v_escopo, 'externalEffects', false);
end; $$;

-- Lista de pedidos: supervisor/Diretoria veem os da unidade; vendedor só os dele.
create function public.eva_franquia_descontos(
  p_empresa_id uuid, p_business_unit_id uuid default null, p_status text default null
) returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_actor uuid; v_escopo text; v_unit_id uuid; v_rows jsonb;
begin
  if not private.eva_chips_flag(p_empresa_id, 'eva.franquia_desconto_aprovacao') then
    return jsonb_build_object('enabled', false, 'externalEffects', false);
  end if;
  select a.actor, a.escopo, a.unit_id into v_actor, v_escopo, v_unit_id
    from private.eva_franquia_assert_escopo(p_empresa_id, p_business_unit_id, false) a;
  select coalesce(jsonb_agg(jsonb_build_object('pedidoId', d.id, 'leadId', d.lead_id,
      'lead', coalesce(l.contact_name, 'Lead'), 'solicitadoPor', d.solicitado_por,
      'solicitante', coalesce(sp.name, 'Sem nome'), 'descontoBps', d.desconto_bps, 'motivo', d.motivo,
      'status', d.status, 'decididoPor', d.decidido_por, 'decisor', dp.name,
      'decididoPapel', d.decidido_papel, 'decididoEm', d.decidido_em, 'nota', d.nota_decisao,
      'criadoEm', d.criado_em) order by d.criado_em desc, d.id), '[]'::jsonb) into v_rows
  from private.eva_franquia_pedidos_desconto d
  left join public.crm_leads l on l.id = d.lead_id
  left join public.profiles sp on sp.id = d.solicitado_por
  left join public.profiles dp on dp.id = d.decidido_por
  where d.business_unit_id = v_unit_id and d.empresa_id = p_empresa_id
    and (p_status is null or d.status = p_status)
    and (v_escopo <> 'vendedor' or d.solicitado_por = v_actor);
  return jsonb_build_object('enabled', true, 'businessUnitId', v_unit_id, 'escopo', v_escopo,
    'pedidos', v_rows, 'externalEffects', false);
end; $$;

revoke all on function public.eva_franquia_desconto_solicitar(uuid, uuid, uuid, integer, text) from public, anon, service_role;
revoke all on function public.eva_franquia_desconto_decidir(uuid, uuid, boolean, text) from public, anon, service_role;
revoke all on function public.eva_franquia_descontos(uuid, uuid, text) from public, anon, service_role;
grant execute on function public.eva_franquia_desconto_solicitar(uuid, uuid, uuid, integer, text) to authenticated;
grant execute on function public.eva_franquia_desconto_decidir(uuid, uuid, boolean, text) to authenticated;
grant execute on function public.eva_franquia_descontos(uuid, uuid, text) to authenticated;

notify pgrst, 'reload schema';
commit;
