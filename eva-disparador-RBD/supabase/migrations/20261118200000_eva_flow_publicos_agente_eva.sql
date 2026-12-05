-- Flow + Públicos (frente D, trem 10/11/2026): o nó "agente" ganha o modo 'eva' (a Eva escolhe o
-- agente pelo público do lead, via private.eva_agent_resolve da frente A), os fatos do lead ganham
-- público, porte, tipo de cliente e campanha, e a condição aceita esses campos.
-- Aditiva: nó sem "modo" continua 'fixo'. Nenhuma tabela nova. A escolha automática só age com a
-- flag eva.agentes_publicos (nasce desligada): resultado 'desligado'/'nenhum' => passo PULADO.

-- Remendo de trecho exato: falha se o trecho não aparecer exatamente uma vez. Removido no fim.
create function private.eva_flow_publicos_patch(p_target regprocedure, p_old text, p_new text)
returns void language plpgsql set search_path='' as $$
declare v_def text := pg_catalog.pg_get_functiondef(p_target); v_acl aclitem[]; v_owner oid;
begin
  select p.proacl, p.proowner into v_acl, v_owner from pg_catalog.pg_proc p where p.oid = p_target;
  if strpos(v_def, p_old) = 0 or strpos(substr(v_def, strpos(v_def, p_old) + length(p_old)), p_old) > 0 then
    raise exception 'flow_publicos_patch_mismatch: %', p_target;
  end if;
  execute replace(v_def, p_old, p_new);
  if not exists (select 1 from pg_catalog.pg_proc p where p.oid = p_target
      and p.proacl is not distinct from v_acl and p.proowner = v_owner) then
    raise exception 'flow_publicos_patch_identity_changed: %', p_target;
  end if;
end $$;
revoke all on function private.eva_flow_publicos_patch(regprocedure, text, text) from public, anon, authenticated, service_role;

-- ── 1. Público do lead (conversa -> campanha -> lote -> público) ─────────────────────────────
-- SECURITY DEFINER (justificativa): lê campanha, lote e público do lead sem depender das policies do chamador (motor, service_role); GRANT fechado.
create function private.eva_flow_lead_publico(p_empresa uuid, p_lead uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare v_campaign uuid; v_pub uuid; v_nome text; v_porte text; v_lead_data jsonb;
begin
  select c.campaign_id, c.lead_data into v_campaign, v_lead_data
    from public.crm_leads l join public.conversations c on c.id=l.conversation_id and c.empresa_id=l.empresa_id
   where l.id=p_lead and l.empresa_id=p_empresa;
  if v_campaign is not null then
    select b.lote_publico_id into v_pub from public.blast_campaigns b where b.id=v_campaign;
    if v_pub is not null then
      select p.nome, p.porte into v_nome, v_porte from public.eva_publicos p where p.id=v_pub and p.empresa_id=p_empresa;
      if v_nome is null then v_pub:=null; end if;
    end if;
  end if;
  return jsonb_build_object(
    'publico_id', v_pub, 'publico_nome', v_nome, 'campaign_id', v_campaign,
    'porte', coalesce(nullif(case when v_porte='qualquer' then null else v_porte end,''),
                      nullif(lower(btrim(coalesce(v_lead_data->>'porte',''))),'')),
    'cnae', nullif(regexp_replace(coalesce(v_lead_data->>'cnae', v_lead_data->>'cnae_principal',''),'\D','','g'),''));
end $$;
revoke all on function private.eva_flow_lead_publico(uuid,uuid) from public,anon,authenticated,service_role;

-- ── 2. Fatos do lead: a função vigente vira _base; a nova soma os campos de público ──────────
alter function private.eva_flow_lead_facts(uuid) rename to eva_flow_lead_facts_base;

-- SECURITY DEFINER (justificativa): mantém o definer da função original (lê tabelas do lead para o motor); GRANT fechado.
create function private.eva_flow_lead_facts(p_run uuid)
returns jsonb language plpgsql volatile security definer set search_path='' as $$
declare v_base jsonb; r public.eva_flow_runs; v_pub jsonb; v_tipo text;
begin
  v_base:=private.eva_flow_lead_facts_base(p_run);
  select * into r from public.eva_flow_runs where id=p_run;
  if r.id is null or coalesce((v_base->>'lead_existe')::boolean,false) is not true then return v_base; end if;
  v_pub:=private.eva_flow_lead_publico(r.empresa_id, r.lead_id);
  select t.customer_type into v_tipo from public.crm_lead_customer_types t where t.lead_id=r.lead_id and t.empresa_id=r.empresa_id;
  return v_base || jsonb_build_object('publico_id', v_pub->'publico_id', 'publico_nome', v_pub->'publico_nome',
    'porte', v_pub->'porte', 'tipo_cliente', to_jsonb(v_tipo), 'campaign_id', v_pub->'campaign_id', 'cnae', v_pub->'cnae');
end $$;
revoke all on function private.eva_flow_lead_facts(uuid) from public,anon,authenticated,service_role;
revoke all on function private.eva_flow_lead_facts_base(uuid) from public,anon,authenticated,service_role;

-- ── 3. Condição: campos novos (publico, porte, tipo_cliente, origem_campanha) ────────────────
-- origem_campanha compara o id da campanha; publico compara o nome (ou o id) do público.
create function private.eva_flow_fact_alias(p_facts jsonb, p_campo text)
returns jsonb language sql immutable set search_path='' as $$
  select case p_campo
    when 'publico' then coalesce(p_facts->'publico_nome', p_facts->'publico_id')
    when 'origem_campanha' then p_facts->'campaign_id'
    else p_facts->p_campo end
$$;
revoke all on function private.eva_flow_fact_alias(jsonb,text) from public,anon,authenticated,service_role;

select private.eva_flow_publicos_patch('private.eva_flow_condition_eval(jsonb,jsonb)'::regprocedure,
  $o$v_fact:=p_facts->v_campo;$o$,
  $n$v_fact:=private.eva_flow_fact_alias(p_facts, v_campo);
  if v_campo='publico' and p_facts->>'publico_id' is not null and lower(coalesce(v_val#>>'{}','')) = lower(p_facts->>'publico_id') then
    return v_op <> 'diferente';
  end if;$n$);

select private.eva_flow_publicos_patch('private.eva_flow_graph_errors(jsonb,boolean)'::regprocedure,
  $o$'consultou','motivo_cancelamento'];$o$,
  $n$'consultou','motivo_cancelamento','publico','porte','tipo_cliente','origem_campanha'];$n$);
select private.eva_flow_publicos_patch('private.eva_flow_graph_errors(jsonb,boolean)'::regprocedure,
  $o$c->>'campo' in ('status_cliente','etapa','produto','vidas','nota','motivo_cancelamento') and not (c ? 'valor')$o$,
  $n$c->>'campo' in ('status_cliente','etapa','produto','vidas','nota','motivo_cancelamento','publico','porte','tipo_cliente','origem_campanha') and not (c ? 'valor')$n$);

-- ── 4. Nó agente: modo e papel ──────────────────────────────────────────────────────────────
select private.eva_flow_publicos_patch('private.eva_flow_graph_errors(jsonb,boolean)'::regprocedure,
  $o$if (c ? 'agent_id' or p_strict) and coalesce(c->>'agent_id','') !~ '^[0-9a-fA-F-]{36}$' then$o$,
  $n$if c ? 'modo' and coalesce(c->>'modo','') not in ('fixo','eva') then
          v_err:=v_err||format('O modo do agente "%s" é fixo ou a Eva escolhe.', v_label);
        end if;
        if c ? 'papel' and coalesce(c->>'papel','') not in ('venda','suporte','pos_venda') then
          v_err:=v_err||format('O papel do agente "%s" é venda, suporte ou pós-venda.', v_label);
        end if;
        if coalesce(c->>'modo','fixo')='eva' then
          if coalesce(c->>'papel','') not in ('venda','suporte','pos_venda') then
            v_err:=v_err||format('Escolha o papel (venda, suporte ou pós-venda) que a Eva usa no nó "%s".', v_label);
          end if;
        elsif (c ? 'agent_id' or p_strict) and coalesce(c->>'agent_id','') !~ '^[0-9a-fA-F-]{36}$' then$n$);

-- Publicação: só o agente fixo precisa existir; no modo 'eva' quem escolhe é a Eva na hora.
select private.eva_flow_publicos_patch('public.eva_flow_publish(uuid,uuid)'::regprocedure,
  $o$n.value->>'type'='agente' loop$o$,
  $n$n.value->>'type'='agente' and coalesce(n.value->'config'->>'modo','fixo')<>'eva' loop$n$);

-- Catálogo da tela.
select private.eva_flow_publicos_patch('public.eva_flow_catalog(uuid)'::regprocedure,
  $o$'consultou','motivo_cancelamento'),$o$,
  $n$'consultou','motivo_cancelamento','publico','porte','tipo_cliente','origem_campanha'),$n$);

-- Razões novas do passo.
select private.eva_flow_publicos_patch('private.eva_flow_reason_label(text)'::regprocedure,
  $o$when 'saida_automatica' then$o$,
  $n$when 'agente_eva_desligado' then 'A escolha de agente pela Eva está desligada (Públicos): a conversa fica como está.'
    when 'agente_eva_nenhum' then 'Nenhum agente atende este público: a conversa fica como está.'
    when 'saida_automatica' then$n$);

-- ── 5. Simulador: modo 'eva' ────────────────────────────────────────────────────────────────
-- A variável é declarada ANTES do corpo que a usa: o plpgsql valida o corpo ao recriar a função.
select private.eva_flow_publicos_patch('public.eva_flow_simulate(uuid,uuid,jsonb)'::regprocedure,
  $o$v_label text; v_status text;$o$, $n$v_pick jsonb; v_label text; v_status text;$n$);
select private.eva_flow_publicos_patch('public.eva_flow_simulate(uuid,uuid,jsonb)'::regprocedure,
  $o$else v_txt:='Passaria a conversa para o agente '||coalesce($o$,
  $n$elsif coalesce(c->>'modo','fixo')='eva' then
          v_pick:=private.eva_agent_resolve(f.empresa_id, c->>'papel', nullif(lf->>'porte',''), nullif(regexp_replace(coalesce(lf->>'cnae',''),'\D','','g'),''));
          if coalesce(v_pick->>'source','nenhum') in ('desligado','nenhum') or v_pick->>'agent_id' is null then
            v_res:='PULADO';
            v_txt:=private.eva_flow_reason_label(case when v_pick->>'source'='desligado' then 'agente_eva_desligado' else 'agente_eva_nenhum' end);
          else
            v_txt:='A Eva escolheria o agente '||coalesce((select a.name from public.agents a where a.id::text=v_pick->>'agent_id' and a.empresa_id=f.empresa_id),'do público')
              ||coalesce(' (público '||nullif(v_pick->>'publico_nome','')||')','')||' para o papel '||coalesce(c->>'papel','venda')
              ||coalesce(', com o objetivo: '||nullif(c->>'objetivo',''),'')||'. Ele responde quando o cliente escrever, a qualquer hora.';
          end if;
        else v_txt:='Passaria a conversa para o agente '||coalesce($n$);

-- ── 6. Motor: escolha do agente (só service_role) ────────────────────────────────────────────
-- SECURITY DEFINER (justificativa): o motor (service_role) precisa chamar private.eva_agent_resolve, que não é exposta; assert_service e GRANT só service_role.
create function public.eva_flow_agent_pick(p_empresa uuid, p_lead uuid, p_papel text)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare v_pub jsonb; v_res jsonb;
begin
  perform private.eva_flow_assert_service();
  if p_papel is null or p_papel not in ('venda','suporte','pos_venda') then
    raise exception 'flow_agent_pick_papel_invalido' using errcode='22023';
  end if;
  v_pub:=private.eva_flow_lead_publico(p_empresa, p_lead);
  v_res:=private.eva_agent_resolve(p_empresa, p_papel, v_pub->>'porte', v_pub->>'cnae');
  -- O público que o resolvedor achou vence; sem ele, vale o do lote do lead.
  return v_res || jsonb_build_object('publico_id', coalesce(v_res->'publico_id', v_pub->'publico_id'));
end $$;
revoke all on function public.eva_flow_agent_pick(uuid,uuid,text) from public,anon,authenticated,service_role;
grant execute on function public.eva_flow_agent_pick(uuid,uuid,text) to service_role;

drop function private.eva_flow_publicos_patch(regprocedure, text, text);
