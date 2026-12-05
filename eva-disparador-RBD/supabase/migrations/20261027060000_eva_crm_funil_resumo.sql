-- eva_crm_funil_resumo_20261027: números do CRM ao vivo (frente F6, pedidos 32 e 33 do dono).
--
-- Uma só leitura alimenta o topo da tela /crm: valor por etapa, o que está em negociação, a
-- conversão por etapa, o tempo médio até a venda, há quanto tempo cada lead está na etapa e o
-- feed "o que mudou hoje". O "ganho no mês" NÃO sai daqui: a tela lê o mesmo número do Cockpit
-- (eva_cockpit_snapshot), para os dois baterem sempre.
--
-- Fonte: public.crm_leads (etapa e valor atuais) e public.crm_lead_audit_events (cada troca de
-- etapa já é gravada pelo gatilho private.audit_crm_lead_change, com to_stage_id). Nenhuma tabela
-- nova, nenhuma coluna nova, nenhum efeito externo, nenhuma escrita.
--
-- Quem vê o quê: a Diretoria (private.eva_patient_principal_assert) vê a empresa inteira; os
-- outros membros da empresa veem só os leads atribuídos a eles. Quem não é membro é recusado.
-- Só leads com lifecycle_status 'active' entram, que é o filtro padrão do quadro: assim os
-- números do topo batem com as colunas.
--
-- Conversão: coorte = leads que passaram por alguma etapa de trabalho (Em contato, Qualificado,
-- Proposta enviada, Degustação ou Aguardando pagamento). Quem já entrou como cliente (importação)
-- fica de fora, para não inflar a conversão nem encurtar o tempo até a venda.
--
-- SECURITY DEFINER (justificativa): a tabela de auditoria tem RLS sem política de leitura para a
-- API, e a Diretoria precisa do histórico da empresa. A função tem search_path vazio, exige
-- membro ativo da empresa, filtra pelo escopo acima e só tem EXECUTE para authenticated.

begin;

create or replace function public.eva_crm_funil_resumo(p_pipeline uuid, p_lead_ids uuid[] default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_emp uuid;
  v_dir boolean := false;
  v_inicio timestamptz := date_trunc('day', now() at time zone 'America/Sao_Paulo') at time zone 'America/Sao_Paulo';
  v_funil boolean;
  v_etapas jsonb;
  v_neg jsonb;
  v_coorte integer;
  v_conv jsonb;
  v_dias numeric;
  v_amostra integer;
  v_desde jsonb;
  v_hoje jsonb;
  v_hoje_total integer;
begin
  if v_uid is null then
    raise exception 'Entre na sua conta para ver o funil.' using errcode = '42501', hint = 'crm_resumo_sem_login';
  end if;
  select p.empresa_id into v_emp from public.pipelines p where p.id = p_pipeline;
  if v_emp is null or not coalesce(private.eva_is_member(v_emp, v_uid), false) then
    raise exception 'Funil não encontrado ou fora da sua empresa.' using errcode = '42501', hint = 'crm_resumo_sem_acesso';
  end if;
  begin
    perform private.eva_patient_principal_assert(v_emp);
    v_dir := true;
  exception when others then
    v_dir := false;
  end;

  select exists(select 1 from public.pipeline_stages s where s.pipeline_id = p_pipeline and s.funnel_key is not null)
    into v_funil;

  create temporary table if not exists pg_temp.crm_resumo_leads (
    id uuid primary key, stage_id uuid, value numeric, created_at timestamptz
  ) on commit drop;
  truncate pg_temp.crm_resumo_leads;
  insert into pg_temp.crm_resumo_leads
    select l.id, l.stage_id, l.value, l.created_at
      from public.crm_leads l
     where l.pipeline_id = p_pipeline
       and l.lifecycle_status = 'active'
       and (v_dir or l.assigned_seller_id = v_uid);

  -- Valor e quantidade por etapa.
  select coalesce(jsonb_agg(jsonb_build_object(
           'stage_id', s.id, 'funnel_key', s.funnel_key, 'funnel_block', s.funnel_block,
           'leads', coalesce(t.n, 0), 'valor', coalesce(t.v, 0)) order by s.position), '[]'::jsonb)
    into v_etapas
    from public.pipeline_stages s
    left join (select r.stage_id, count(*) n, coalesce(sum(r.value), 0) v
                 from pg_temp.crm_resumo_leads r group by r.stage_id) t on t.stage_id = s.id
   where s.pipeline_id = p_pipeline;

  -- Em negociação = leads parados nas etapas do bloco Venda.
  select jsonb_build_object('leads', count(*), 'valor', coalesce(sum(r.value), 0))
    into v_neg
    from pg_temp.crm_resumo_leads r
    join public.pipeline_stages s on s.id = r.stage_id and s.funnel_block = 'VENDA';

  -- Primeira vez que cada lead chegou a cada etapa (criação ou troca de etapa). A etapa atual só
  -- entra pela data de criação quando não há nenhum registro dela.
  create temporary table if not exists pg_temp.crm_resumo_alcance (
    lead_id uuid, stage_id uuid, first_at timestamptz
  ) on commit drop;
  truncate pg_temp.crm_resumo_alcance;
  insert into pg_temp.crm_resumo_alcance
    select x.lead_id, x.stage_id, min(x.at)
      from (
        select e.lead_id,
               case when coalesce(e.metadata->>'to_stage_id', e.metadata->>'stage_id') ~ '^[0-9a-fA-F-]{36}$'
                    then coalesce(e.metadata->>'to_stage_id', e.metadata->>'stage_id')::uuid end as stage_id,
               e.created_at as at
          from public.crm_lead_audit_events e
          join pg_temp.crm_resumo_leads r on r.id = e.lead_id
        union all
        select r.id, r.stage_id, r.created_at from pg_temp.crm_resumo_leads r
         where not exists (
           select 1 from public.crm_lead_audit_events e
            where e.lead_id = r.id
              and coalesce(e.metadata->>'to_stage_id', e.metadata->>'stage_id') = r.stage_id::text)
      ) x
     where x.stage_id is not null
     group by x.lead_id, x.stage_id;

  if v_funil then
    with trabalho as (
      select a.lead_id, min(a.first_at) as first_at
        from pg_temp.crm_resumo_alcance a
        join public.pipeline_stages s on s.id = a.stage_id
         and s.pipeline_id = p_pipeline
         and s.funnel_key in ('EM_CONTATO','QUALIFICADO','PROPOSTA','DEGUSTACAO','AGUARDANDO_PAGAMENTO')
       group by a.lead_id
    )
    select (select count(*) from trabalho),
           coalesce((select jsonb_object_agg(k.funnel_key, k.n) from (
             select s.funnel_key, count(distinct a.lead_id) n
               from pg_temp.crm_resumo_alcance a
               join trabalho t on t.lead_id = a.lead_id
               join public.pipeline_stages s on s.id = a.stage_id and s.pipeline_id = p_pipeline
              where s.funnel_key in ('EM_CONTATO','QUALIFICADO','PROPOSTA','DEGUSTACAO','AGUARDANDO_PAGAMENTO','CLIENTE_ATIVO')
              group by s.funnel_key) k), '{}'::jsonb),
           (select avg(extract(epoch from (a.first_at - r.created_at)) / 86400.0)
              from pg_temp.crm_resumo_alcance a
              join public.pipeline_stages s on s.id = a.stage_id and s.pipeline_id = p_pipeline and s.funnel_key = 'CLIENTE_ATIVO'
              join trabalho t on t.lead_id = a.lead_id and a.first_at >= t.first_at
              join pg_temp.crm_resumo_leads r on r.id = a.lead_id),
           (select count(*)
              from pg_temp.crm_resumo_alcance a
              join public.pipeline_stages s on s.id = a.stage_id and s.pipeline_id = p_pipeline and s.funnel_key = 'CLIENTE_ATIVO'
              join trabalho t on t.lead_id = a.lead_id and a.first_at >= t.first_at)
      into v_coorte, v_conv, v_dias, v_amostra;
  else
    v_coorte := 0; v_conv := '{}'::jsonb; v_dias := null; v_amostra := 0;
  end if;

  -- Há quanto tempo cada lead pedido está na etapa atual.
  select coalesce(jsonb_object_agg(d.id, d.desde), '{}'::jsonb)
    into v_desde
    from (
      select r.id,
             coalesce((select max(e.created_at) from public.crm_lead_audit_events e
                        where e.lead_id = r.id and e.metadata->>'to_stage_id' = r.stage_id::text),
                      r.created_at) as desde
        from pg_temp.crm_resumo_leads r
       where p_lead_ids is not null and r.id = any(p_lead_ids[1:2000])
    ) d;

  -- O que mudou hoje (dia de São Paulo): trocas de etapa, da mais nova para a mais antiga.
  select count(*) into v_hoje_total
    from public.crm_lead_audit_events e
    join pg_temp.crm_resumo_leads r on r.id = e.lead_id
   where e.created_at >= v_inicio and e.metadata ? 'to_stage_id';
  select coalesce(jsonb_agg(h.item order by h.at desc), '[]'::jsonb)
    into v_hoje
    from (
      select e.created_at as at,
             jsonb_build_object(
               'lead_id', l.id, 'nome', l.contact_name, 'em', e.created_at,
               'de', fs.name, 'para', ts.name,
               'quem', case when e.actor_user_id is null then 'Eva' else coalesce(nullif(btrim(pr.name), ''), 'Equipe') end
             ) as item
        from public.crm_lead_audit_events e
        join pg_temp.crm_resumo_leads r on r.id = e.lead_id
        join public.crm_leads l on l.id = e.lead_id
        left join public.pipeline_stages ts on e.metadata->>'to_stage_id' = ts.id::text
        left join public.pipeline_stages fs on e.metadata->>'from_stage_id' = fs.id::text
        left join public.profiles pr on pr.id = e.actor_user_id
       where e.created_at >= v_inicio and e.metadata ? 'to_stage_id'
       order by e.created_at desc
       limit 20
    ) h;

  return jsonb_build_object(
    'escopo', case when v_dir then 'EMPRESA' else 'CARTEIRA' end,
    'funil', v_funil,
    'etapas', v_etapas,
    'em_negociacao', v_neg,
    'coorte', v_coorte,
    'alcancaram', v_conv,
    'dias_ate_venda', case when v_dias is null then null else round(v_dias, 1) end,
    'amostra_venda', v_amostra,
    'desde', v_desde,
    'hoje', jsonb_build_object('total', v_hoje_total, 'itens', v_hoje)
  );
end;
$$;

revoke all on function public.eva_crm_funil_resumo(uuid, uuid[]) from public, anon, service_role;
grant execute on function public.eva_crm_funil_resumo(uuid, uuid[]) to authenticated;

comment on function public.eva_crm_funil_resumo(uuid, uuid[]) is
  'Números do CRM ao vivo (valor por etapa, em negociação, conversão, tempo até a venda, tempo na etapa, o que mudou hoje). Somente leitura. Diretoria vê a empresa; os demais veem a própria carteira.';

commit;
