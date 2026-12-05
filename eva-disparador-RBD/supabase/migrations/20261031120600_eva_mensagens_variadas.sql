-- eva_mensagens_variadas_20261030: biblioteca de mensagens variadas (flag eva.mensagens_variadas, OFF).
--
-- O que é: cada disparo sai diferente, pessoal e verdadeiro, sem gastar IA no envio. A IA (Luna)
-- só gera as peças (uma vez, depois uma vez por mês, sempre aguardando aprovação). O compositor
-- (supabase/functions/_shared/mensagensVariadas.ts) monta a mensagem a partir de peças aprovadas.
--
-- O que esta migration cria:
--   * eva_mv_segmentos: segmentos (nome, CNAEs, ordem, horário) que o dono edita; a ordem vira
--     bônus de prioridade na fila pela RPC eva_mv_afinidade_bonus (a nota de afinidade é a da
--     Base de Leads, #966; aqui só se entrega o bônus no formato das regras dela);
--   * eva_mv_pecas e eva_mv_peca_versoes: peças por produto, segmento, etapa e parte, com
--     histórico de versões (quem, quando, antes e depois) e retorno a versão anterior;
--   * eva_mv_composicoes: registro do que cada contato recebeu (seed determinística por lead,
--     peças, formato), com resposta, venda, SAIR e bloqueio para o aprendizado;
--   * eva_mv_uso_diario (teto por peça), eva_mv_metricas (resultado por peça, segmento e DDD,
--     com o peso do aprendizado) e eva_mv_config (liga/desliga do aprendizado e limites).
-- Nada é apagado: peça e segmento são arquivados. Nenhum envio nasce aqui; a flag nasce OFF.
-- "Primeiro abrir a conversa": quem não responde continua contato da base e NÃO vira lead. A
-- resposta cria o lead pelo caminho que já existe (eva_crm_materialize_lead_for_new_message) e
-- eva_mv_registrar_resposta só grava a origem do lead (crm_lead_origins) com a peça e o formato.
--
-- dono: Diretoria da MobiMedical liga e desliga por empresa (eva.mensagens_variadas).
-- Permissões: Diretoria (role admin) e gestor de marketing (role campaign_approver) editam; os
-- demais membros da empresa só veem.

begin;

insert into private.eva_feature_flag_defaults(flag_key, enabled)
values ('eva.mensagens_variadas', false)
on conflict (flag_key) do nothing;

-- ── Funções de apoio (schema private) ───────────────────────────────────────────────────

-- SECURITY DEFINER (justificativa): lê a flag nas tabelas private; sem EXECUTE para a API.
create or replace function private.eva_mv_flag(p_empresa uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(
    (select coalesce(o.enabled, d.enabled, false)
       from private.eva_feature_flag_defaults d
       left join private.eva_feature_flag_overrides o
         on o.flag_key = d.flag_key and o.empresa_id = p_empresa
      where d.flag_key = 'eva.mensagens_variadas' and p_empresa is not null),
    false);
$$;
revoke all on function private.eva_mv_flag(uuid) from public, anon, authenticated;
grant execute on function private.eva_mv_flag(uuid) to service_role;

-- SECURITY DEFINER (justificativa): confere o papel em crm_empresa_members, que o chamador não lê direto.
create or replace function private.eva_mv_pode_ver(p_empresa uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select auth.uid() is not null and exists (
    select 1 from public.crm_empresa_members m
     where m.empresa_id = p_empresa and m.user_id = auth.uid() and m.active);
$$;
revoke all on function private.eva_mv_pode_ver(uuid) from public, anon;
grant execute on function private.eva_mv_pode_ver(uuid) to authenticated, service_role;

-- SECURITY DEFINER (justificativa): idem; edita só Diretoria (admin) e gestor de marketing (campaign_approver).
create or replace function private.eva_mv_pode_editar(p_empresa uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select auth.uid() is not null and exists (
    select 1 from public.crm_empresa_members m
     where m.empresa_id = p_empresa and m.user_id = auth.uid() and m.active
       and m.role in ('admin', 'campaign_approver'));
$$;
revoke all on function private.eva_mv_pode_editar(uuid) from public, anon;
grant execute on function private.eva_mv_pode_editar(uuid) to authenticated, service_role;

-- ── Tabelas ──────────────────────────────────────────────────────────────────────────────

create table public.eva_mv_segmentos (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id),
  produto text not null default 'mobimedical' check (produto ~ '^[a-z0-9_]{2,40}$'),
  slug text not null check (slug ~ '^[a-z0-9_]{2,60}$'),
  nome text not null check (char_length(btrim(nome)) between 2 and 80),
  audiencia text not null check (audiencia in ('mei', 'b2b')),
  cnaes text[] not null default '{}',
  ordem integer not null default 100,
  -- [{"inicio":"14:00","fim":"17:00"}] sempre dentro de 08:00-20:00; "chuva" opcional (delivery cheio).
  horarios jsonb not null default '[]'::jsonb check (jsonb_typeof(horarios) = 'array'),
  horario_chuva jsonb check (horario_chuva is null or jsonb_typeof(horario_chuva) = 'object'),
  ativo boolean not null default true,
  arquivado_em timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (empresa_id, produto, slug)
);

create table public.eva_mv_pecas (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id),
  produto text not null default 'mobimedical',
  segmento_slug text not null,
  etapa text not null check (etapa in ('abertura', 'pos_resposta', 'followup')),
  parte text not null check (parte in ('saudacao', 'gancho', 'beneficio', 'pergunta')),
  followup_apos_horas smallint,
  texto text not null check (char_length(btrim(texto)) between 3 and 400),
  fatos text[] not null default '{}',
  status text not null default 'aguardando_aprovacao' check (status in (
    'aguardando_aprovacao', 'aprovada', 'pausada', 'pausada_auto', 'reprovada', 'arquivada')),
  origem text not null default 'editor' check (origem in ('biblioteca_inicial', 'editor', 'luna', 'duplicada')),
  versao integer not null default 1,
  pai_id uuid references public.eva_mv_pecas(id),
  motivo_pausa text,
  criado_por uuid,
  aprovado_por uuid,
  aprovado_em timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  foreign key (empresa_id, produto, segmento_slug)
    references public.eva_mv_segmentos (empresa_id, produto, slug),
  constraint eva_mv_pecas_followup_horas_check
  check ((etapa = 'followup' and followup_apos_horas in (24, 72))
      or (etapa <> 'followup' and followup_apos_horas is null))
);
create index eva_mv_pecas_busca_idx on public.eva_mv_pecas (empresa_id, produto, segmento_slug, etapa, parte, status);

-- Histórico: só cresce (trigger abaixo recusa update e delete).
create table public.eva_mv_peca_versoes (
  id uuid primary key default gen_random_uuid(),
  peca_id uuid not null references public.eva_mv_pecas(id),
  empresa_id uuid not null references public.crm_empresas(id),
  versao integer not null,
  tipo text not null check (tipo in ('criacao', 'edicao', 'rollback', 'status')),
  texto_antes text,
  texto_depois text,
  status_antes text,
  status_depois text,
  motivo text,
  por uuid,
  em timestamptz not null default now()
);
create index eva_mv_peca_versoes_peca_idx on public.eva_mv_peca_versoes (peca_id, em desc);

create table public.eva_mv_config (
  empresa_id uuid primary key references public.crm_empresas(id),
  aprendizado_ativo boolean not null default false,
  teto_pct numeric not null default 0.03 check (teto_pct > 0 and teto_pct <= 0.5),
  amostra_minima integer not null default 200 check (amostra_minima >= 20),
  limiar_sair_pct numeric not null default 3 check (limiar_sair_pct > 0 and limiar_sair_pct <= 50),
  limiar_bloqueio_pct numeric not null default 1 check (limiar_bloqueio_pct > 0 and limiar_bloqueio_pct <= 50),
  peso_maximo numeric not null default 3 check (peso_maximo between 1 and 10),
  sotaque_fracao numeric not null default 0.7 check (sotaque_fracao between 0.3 and 1),
  distancia_chip integer not null default 6 check (distancia_chip between 0 and 20),
  distancia_geral integer not null default 3 check (distancia_geral between 0 and 20),
  updated_at timestamptz not null default now(),
  updated_by uuid
);

create table public.eva_mv_composicoes (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id),
  campaign_id uuid,
  contact_id uuid not null,
  device_id uuid,
  segmento_slug text not null,
  ddd text,
  formato smallint not null,
  seed text not null,
  -- Registro reprodutível: seed, tentativa, formato, emoji, quebra, peças, instante.
  registro jsonb not null,
  peca_ids uuid[] not null,
  simhash text not null,
  texto_hash text not null,
  enviado_em timestamptz not null default now(),
  respondeu_em timestamptz,
  resposta_message_id uuid,
  lead_id uuid,
  vendeu_em timestamptz,
  sair_em timestamptz,
  bloqueio_em timestamptz,
  unique (contact_id)
);
create index eva_mv_composicoes_chip_idx on public.eva_mv_composicoes (device_id, enviado_em desc);
create index eva_mv_composicoes_empresa_idx on public.eva_mv_composicoes (empresa_id, enviado_em desc);
create index eva_mv_composicoes_lead_idx on public.eva_mv_composicoes (empresa_id, lead_id) where lead_id is not null;

create table public.eva_mv_uso_diario (
  empresa_id uuid not null references public.crm_empresas(id),
  dia date not null,
  peca_id uuid not null references public.eva_mv_pecas(id),
  usos integer not null default 0,
  primary key (empresa_id, dia, peca_id)
);

create table public.eva_mv_metricas (
  empresa_id uuid not null references public.crm_empresas(id),
  peca_id uuid not null references public.eva_mv_pecas(id),
  segmento_slug text not null,
  ddd text not null default '',
  enviados integer not null default 0,
  respostas integer not null default 0,
  vendas integer not null default 0,
  sair integer not null default 0,
  bloqueios integer not null default 0,
  peso numeric not null default 1,
  atualizado_em timestamptz not null default now(),
  primary key (empresa_id, peca_id, segmento_slug, ddd)
);

-- Aprendizado e pausas automáticas deixam rastro (nada some).
create table public.eva_mv_eventos (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id),
  tipo text not null check (tipo in ('pausa_automatica', 'peso_ajustado', 'renovacao_pedida', 'renovacao_gerada')),
  peca_id uuid references public.eva_mv_pecas(id),
  detalhe jsonb not null default '{}'::jsonb,
  em timestamptz not null default now()
);

-- ── RLS: leitura para membros da empresa; escrita só pelas RPCs ─────────────────────────

alter table public.eva_mv_segmentos enable row level security;
alter table public.eva_mv_pecas enable row level security;
alter table public.eva_mv_peca_versoes enable row level security;
alter table public.eva_mv_config enable row level security;
alter table public.eva_mv_composicoes enable row level security;
alter table public.eva_mv_uso_diario enable row level security;
alter table public.eva_mv_metricas enable row level security;
alter table public.eva_mv_eventos enable row level security;

-- O bloqueio restritivo de Auth do paciente cobre cada tabela RLS pública,
-- inclusive para membros da equipe. A policy permissiva de tenant abaixo não
-- deve permitir acesso se a sessão falhar no portão independente.
create policy eva_patient_auth_lock on public.eva_mv_segmentos as restrictive for all to authenticated
  using ((select public.eva_patient_auth_session_gate()))
  with check ((select public.eva_patient_auth_session_gate()));
create policy eva_patient_auth_lock on public.eva_mv_pecas as restrictive for all to authenticated
  using ((select public.eva_patient_auth_session_gate()))
  with check ((select public.eva_patient_auth_session_gate()));
create policy eva_patient_auth_lock on public.eva_mv_peca_versoes as restrictive for all to authenticated
  using ((select public.eva_patient_auth_session_gate()))
  with check ((select public.eva_patient_auth_session_gate()));
create policy eva_patient_auth_lock on public.eva_mv_config as restrictive for all to authenticated
  using ((select public.eva_patient_auth_session_gate()))
  with check ((select public.eva_patient_auth_session_gate()));
create policy eva_patient_auth_lock on public.eva_mv_composicoes as restrictive for all to authenticated
  using ((select public.eva_patient_auth_session_gate()))
  with check ((select public.eva_patient_auth_session_gate()));
create policy eva_patient_auth_lock on public.eva_mv_uso_diario as restrictive for all to authenticated
  using ((select public.eva_patient_auth_session_gate()))
  with check ((select public.eva_patient_auth_session_gate()));
create policy eva_patient_auth_lock on public.eva_mv_metricas as restrictive for all to authenticated
  using ((select public.eva_patient_auth_session_gate()))
  with check ((select public.eva_patient_auth_session_gate()));
create policy eva_patient_auth_lock on public.eva_mv_eventos as restrictive for all to authenticated
  using ((select public.eva_patient_auth_session_gate()))
  with check ((select public.eva_patient_auth_session_gate()));

create policy eva_mv_segmentos_ver on public.eva_mv_segmentos for select to authenticated
  using (private.eva_mv_pode_ver(empresa_id));
create policy eva_mv_pecas_ver on public.eva_mv_pecas for select to authenticated
  using (private.eva_mv_pode_ver(empresa_id));
create policy eva_mv_peca_versoes_ver on public.eva_mv_peca_versoes for select to authenticated
  using (private.eva_mv_pode_ver(empresa_id));
create policy eva_mv_config_ver on public.eva_mv_config for select to authenticated
  using (private.eva_mv_pode_ver(empresa_id));
-- Composições têm dado do contato: só quem edita lê (e nunca o telefone, que nem é guardado aqui).
create policy eva_mv_composicoes_ver on public.eva_mv_composicoes for select to authenticated
  using (private.eva_mv_pode_editar(empresa_id));
create policy eva_mv_uso_diario_ver on public.eva_mv_uso_diario for select to authenticated
  using (private.eva_mv_pode_ver(empresa_id));
create policy eva_mv_metricas_ver on public.eva_mv_metricas for select to authenticated
  using (private.eva_mv_pode_ver(empresa_id));
create policy eva_mv_eventos_ver on public.eva_mv_eventos for select to authenticated
  using (private.eva_mv_pode_ver(empresa_id));

revoke all on public.eva_mv_segmentos, public.eva_mv_pecas, public.eva_mv_peca_versoes,
  public.eva_mv_config, public.eva_mv_composicoes, public.eva_mv_uso_diario,
  public.eva_mv_metricas, public.eva_mv_eventos from public, anon, authenticated;
grant select on public.eva_mv_segmentos, public.eva_mv_pecas, public.eva_mv_peca_versoes,
  public.eva_mv_config, public.eva_mv_composicoes, public.eva_mv_uso_diario,
  public.eva_mv_metricas, public.eva_mv_eventos to authenticated;
grant select, insert, update on public.eva_mv_segmentos, public.eva_mv_pecas, public.eva_mv_peca_versoes,
  public.eva_mv_config, public.eva_mv_composicoes, public.eva_mv_uso_diario,
  public.eva_mv_metricas, public.eva_mv_eventos to service_role;

create function private.eva_mv_versoes_so_cresce()
returns trigger language plpgsql set search_path = '' as $$
begin
  raise exception 'O histórico de versões não pode ser alterado nem apagado.' using errcode = '42501';
end;
$$;
create trigger eva_mv_peca_versoes_imutavel
  before update or delete on public.eva_mv_peca_versoes
  for each row execute function private.eva_mv_versoes_so_cresce();

-- ── Validação mínima no banco (a completa, com parecença, roda no editor e no compositor) ──

create function private.eva_mv_texto_ok(p_texto text, p_etapa text)
returns text
language plpgsql
immutable
set search_path = ''
as $$
declare
  v text := lower(coalesce(p_texto, ''));
begin
  if char_length(btrim(coalesce(p_texto, ''))) < 3 then return 'Texto muito curto.'; end if;
  if char_length(p_texto) > 400 then return 'Texto muito longo (máximo 400 caracteres).'; end if;
  if v ~ '(https?:|www\.|bit\.ly|wa\.me)' then return 'Não pode ter link.'; end if;
  if v ~ '(r\s?\$|\mreais\M|\mreal\M|\mpix\M|\mboleto\M)' then return 'Não pode ter preço nem forma de pagamento.'; end if;
  if v ~ '(garant|100\s?%|ganhe|renda extra|lucro|imperd|última chance|ultima chance|urgente)' then
    return 'Tem promessa ou gatilho proibido.';
  end if;
  if p_etapa = 'abertura' and v ~ '(gr[aá]tis|gratuit|de gra[cç]a|sem custo|promo[cç][aã]o|desconto|oferta|clique|aproveite)' then
    return 'A 1ª mensagem não pode ter "grátis", promoção, desconto, oferta nem chamada para clicar.';
  end if;
  if v ~ '(prezad[oa]|caro cliente|cara cliente)' then return 'Não use tratamento genérico (Prezado cliente).'; end if;
  return null;
end;
$$;
revoke all on function private.eva_mv_texto_ok(text, text) from public, anon, authenticated;
grant execute on function private.eva_mv_texto_ok(text, text) to service_role, authenticated;

-- ── RPCs da tela (authenticated; leitura para membros, escrita para quem edita) ─────────

-- SECURITY DEFINER (justificativa): authenticated não tem USAGE no schema private (helpers e RLS);
-- a função confere o membro ativo da empresa antes de ler e filtra tudo por p_empresa.
create function public.eva_mv_arvore(p_empresa uuid, p_produto text default 'mobimedical')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not private.eva_mv_pode_ver(p_empresa) then
    raise exception 'Sem acesso à biblioteca desta empresa.' using errcode = '42501';
  end if;
  return jsonb_build_object(
    'podeEditar', private.eva_mv_pode_editar(p_empresa),
    'ligado', private.eva_mv_flag(p_empresa),
    'segmentos', coalesce((
      select jsonb_agg(to_jsonb(s) - 'empresa_id' order by s.ordem, s.nome)
        from public.eva_mv_segmentos s
       where s.empresa_id = p_empresa and s.produto = p_produto and s.arquivado_em is null), '[]'::jsonb),
    'pecas', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', p.id, 'segmento', p.segmento_slug, 'etapa', p.etapa, 'parte', p.parte,
        'texto', p.texto, 'fatos', p.fatos, 'status', p.status, 'origem', p.origem,
        'versao', p.versao, 'motivoPausa', p.motivo_pausa, 'atualizadoEm', p.updated_at,
        'followupAposHoras', p.followup_apos_horas,
        'enviados', coalesce(m.enviados, 0), 'respostas', coalesce(m.respostas, 0),
        'vendas', coalesce(m.vendas, 0), 'sair', coalesce(m.sair, 0),
        'bloqueios', coalesce(m.bloqueios, 0), 'peso', coalesce(m.peso, 1)
      ) order by p.segmento_slug, p.etapa, p.parte, p.created_at)
        from public.eva_mv_pecas p
        left join lateral (
          select sum(x.enviados)::int enviados, sum(x.respostas)::int respostas,
                 sum(x.vendas)::int vendas, sum(x.sair)::int sair, sum(x.bloqueios)::int bloqueios,
                 max(x.peso) peso
            from public.eva_mv_metricas x where x.peca_id = p.id) m on true
       where p.empresa_id = p_empresa and p.produto = p_produto and p.status <> 'arquivada'), '[]'::jsonb),
    'config', (select to_jsonb(c) - 'empresa_id' from public.eva_mv_config c where c.empresa_id = p_empresa)
  );
end;
$$;
revoke all on function public.eva_mv_arvore(uuid, text) from public, anon;
grant execute on function public.eva_mv_arvore(uuid, text) to authenticated, service_role;

-- SECURITY DEFINER (justificativa): grava em tabelas que o navegador só lê; confere o papel
-- (Diretoria ou gestor de marketing) e a empresa antes de qualquer escrita. GRANT só para authenticated.
create function public.eva_mv_peca_salvar(p_empresa uuid, p_peca_id uuid, p_dados jsonb)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid := p_peca_id;
  v_texto text := btrim(coalesce(p_dados->>'texto', ''));
  v_etapa text;
  v_parte text;
  v_segmento text;
  v_produto text;
  v_followup_apos_horas smallint;
  v_fatos text[];
  v_erro text;
  v_atual public.eva_mv_pecas;
begin
  if not private.eva_mv_pode_editar(p_empresa) then
    raise exception 'Só a Diretoria e o gestor de marketing editam a biblioteca.' using errcode = '42501';
  end if;
  select coalesce(array_agg(x), '{}') into v_fatos from jsonb_array_elements_text(coalesce(p_dados->'fatos', '[]'::jsonb)) x;
  if p_peca_id is null then
    v_etapa := p_dados->>'etapa'; v_parte := p_dados->>'parte';
    v_segmento := p_dados->>'segmento'; v_produto := coalesce(p_dados->>'produto', 'mobimedical');
  else
    select * into v_atual from public.eva_mv_pecas where id = p_peca_id and empresa_id = p_empresa for update;
    if not found then raise exception 'Peça não encontrada.' using errcode = 'P0002'; end if;
    if v_atual.status = 'arquivada' then raise exception 'Peça arquivada não pode ser editada.' using errcode = '22023'; end if;
    v_etapa := v_atual.etapa;
  end if;
  v_erro := private.eva_mv_texto_ok(v_texto, v_etapa);
  if v_erro is not null then raise exception '%', v_erro using errcode = '22023'; end if;
  v_followup_apos_horas := nullif(p_dados->>'followup_apos_horas', '')::smallint;
  if (v_etapa = 'followup' and v_followup_apos_horas not in (24, 72))
     or (v_etapa <> 'followup' and v_followup_apos_horas is not null) then
    raise exception 'Follow-up deve usar prazo de 24 ou 72 horas.' using errcode = '22023';
  end if;

  if p_peca_id is null then
    insert into public.eva_mv_pecas (empresa_id, produto, segmento_slug, etapa, parte, texto, fatos,
                                      followup_apos_horas, status, origem, criado_por, aprovado_por, aprovado_em)
    values (p_empresa, v_produto, v_segmento, v_etapa, v_parte, v_texto, v_fatos, v_followup_apos_horas,
            'aprovada', 'editor', auth.uid(), auth.uid(), now())
    returning id into v_id;
    insert into public.eva_mv_peca_versoes (peca_id, empresa_id, versao, tipo, texto_depois, status_depois, por)
    values (v_id, p_empresa, 1, 'criacao', v_texto, 'aprovada', auth.uid());
  else
    update public.eva_mv_pecas
       set texto = v_texto, fatos = v_fatos,
           followup_apos_horas = coalesce(v_followup_apos_horas, v_atual.followup_apos_horas),
           versao = versao + 1, updated_at = now()
     where id = p_peca_id;
    insert into public.eva_mv_peca_versoes (peca_id, empresa_id, versao, tipo, texto_antes, texto_depois,
                                             status_antes, status_depois, por)
    values (p_peca_id, p_empresa, v_atual.versao + 1, 'edicao', v_atual.texto, v_texto,
            v_atual.status, v_atual.status, auth.uid());
  end if;
  return v_id;
end;
$$;
revoke all on function public.eva_mv_peca_salvar(uuid, uuid, jsonb) from public, anon;
grant execute on function public.eva_mv_peca_salvar(uuid, uuid, jsonb) to authenticated;

-- SECURITY DEFINER (justificativa): idem eva_mv_peca_salvar.
create function public.eva_mv_peca_status(p_peca uuid, p_acao text, p_motivo text default null)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v public.eva_mv_pecas;
  v_novo text;
begin
  select * into v from public.eva_mv_pecas where id = p_peca for update;
  if not found then raise exception 'Peça não encontrada.' using errcode = 'P0002'; end if;
  if not private.eva_mv_pode_editar(v.empresa_id) then
    raise exception 'Só a Diretoria e o gestor de marketing editam a biblioteca.' using errcode = '42501';
  end if;
  v_novo := case p_acao
    when 'aprovar' then 'aprovada'
    when 'reprovar' then 'reprovada'
    when 'pausar' then 'pausada'
    when 'reativar' then 'aprovada'
    when 'arquivar' then 'arquivada'
    else null end;
  if v_novo is null then raise exception 'Ação desconhecida.' using errcode = '22023'; end if;
  if v.status = 'arquivada' then raise exception 'Peça arquivada não muda de estado.' using errcode = '22023'; end if;
  update public.eva_mv_pecas
     set status = v_novo,
         motivo_pausa = case when v_novo in ('pausada', 'reprovada') then p_motivo else null end,
         aprovado_por = case when v_novo = 'aprovada' then auth.uid() else aprovado_por end,
         aprovado_em = case when v_novo = 'aprovada' then now() else aprovado_em end,
         updated_at = now()
   where id = p_peca;
  insert into public.eva_mv_peca_versoes (peca_id, empresa_id, versao, tipo, texto_antes, texto_depois,
                                           status_antes, status_depois, motivo, por)
  values (p_peca, v.empresa_id, v.versao, 'status', v.texto, v.texto, v.status, v_novo, p_motivo, auth.uid());
  return v_novo;
end;
$$;
revoke all on function public.eva_mv_peca_status(uuid, text, text) from public, anon;
grant execute on function public.eva_mv_peca_status(uuid, text, text) to authenticated;

-- SECURITY DEFINER (justificativa): idem eva_mv_peca_salvar. A cópia nasce aguardando aprovação.
create function public.eva_mv_peca_duplicar(p_peca uuid)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v public.eva_mv_pecas;
  v_id uuid;
begin
  select * into v from public.eva_mv_pecas where id = p_peca;
  if not found then raise exception 'Peça não encontrada.' using errcode = 'P0002'; end if;
  if not private.eva_mv_pode_editar(v.empresa_id) then
    raise exception 'Só a Diretoria e o gestor de marketing editam a biblioteca.' using errcode = '42501';
  end if;
  insert into public.eva_mv_pecas (empresa_id, produto, segmento_slug, etapa, parte, texto, fatos,
                                    status, origem, pai_id, criado_por)
  values (v.empresa_id, v.produto, v.segmento_slug, v.etapa, v.parte, v.texto, v.fatos,
          'aguardando_aprovacao', 'duplicada', v.id, auth.uid())
  returning id into v_id;
  insert into public.eva_mv_peca_versoes (peca_id, empresa_id, versao, tipo, texto_depois, status_depois, por)
  values (v_id, v.empresa_id, 1, 'criacao', v.texto, 'aguardando_aprovacao', auth.uid());
  return v_id;
end;
$$;
revoke all on function public.eva_mv_peca_duplicar(uuid) from public, anon;
grant execute on function public.eva_mv_peca_duplicar(uuid) to authenticated;

-- SECURITY DEFINER (justificativa): idem eva_mv_arvore; só devolve o histórico a membro ativo da
-- empresa dona da peça (peça de outra empresa devolve lista vazia).
create function public.eva_mv_peca_historico(p_peca uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', h.id, 'versao', h.versao, 'tipo', h.tipo, 'textoAntes', h.texto_antes,
    'textoDepois', h.texto_depois, 'statusAntes', h.status_antes, 'statusDepois', h.status_depois,
    'motivo', h.motivo, 'por', h.por, 'em', h.em) order by h.em desc, h.versao desc), '[]'::jsonb)
  from public.eva_mv_peca_versoes h
  where h.peca_id = p_peca and private.eva_mv_pode_ver(h.empresa_id);
$$;
revoke all on function public.eva_mv_peca_historico(uuid) from public, anon;
grant execute on function public.eva_mv_peca_historico(uuid) to authenticated;

-- SECURITY DEFINER (justificativa): idem eva_mv_peca_salvar. Voltar a uma versão cria uma versão nova.
create function public.eva_mv_peca_rollback(p_peca uuid, p_historico_id uuid)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v public.eva_mv_pecas;
  h public.eva_mv_peca_versoes;
  v_erro text;
begin
  select * into v from public.eva_mv_pecas where id = p_peca for update;
  if not found then raise exception 'Peça não encontrada.' using errcode = 'P0002'; end if;
  if not private.eva_mv_pode_editar(v.empresa_id) then
    raise exception 'Só a Diretoria e o gestor de marketing editam a biblioteca.' using errcode = '42501';
  end if;
  select * into h from public.eva_mv_peca_versoes where id = p_historico_id and peca_id = p_peca;
  if not found or h.texto_depois is null then
    raise exception 'Versão não encontrada.' using errcode = 'P0002';
  end if;
  v_erro := private.eva_mv_texto_ok(h.texto_depois, v.etapa);
  if v_erro is not null then raise exception '%', v_erro using errcode = '22023'; end if;
  update public.eva_mv_pecas set texto = h.texto_depois, versao = versao + 1, updated_at = now() where id = p_peca;
  insert into public.eva_mv_peca_versoes (peca_id, empresa_id, versao, tipo, texto_antes, texto_depois,
                                           status_antes, status_depois, motivo, por)
  values (p_peca, v.empresa_id, v.versao + 1, 'rollback', v.texto, h.texto_depois, v.status, v.status,
          'Voltou para a versão ' || h.versao, auth.uid());
  return v.versao + 1;
end;
$$;
revoke all on function public.eva_mv_peca_rollback(uuid, uuid) from public, anon;
grant execute on function public.eva_mv_peca_rollback(uuid, uuid) to authenticated;

-- SECURITY DEFINER (justificativa): idem eva_mv_peca_salvar. Cria ou edita um segmento (nome, CNAEs, horário).
create function public.eva_mv_segmento_salvar(p_empresa uuid, p_dados jsonb)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_slug text := coalesce(nullif(btrim(p_dados->>'slug'), ''), '');
  v_produto text := coalesce(p_dados->>'produto', 'mobimedical');
  v_cnaes text[];
  v_id uuid;
  v_faixa jsonb;
begin
  if not private.eva_mv_pode_editar(p_empresa) then
    raise exception 'Só a Diretoria e o gestor de marketing editam a biblioteca.' using errcode = '42501';
  end if;
  if v_slug !~ '^[a-z0-9_]{2,60}$' then raise exception 'Código do segmento inválido.' using errcode = '22023'; end if;
  select coalesce(array_agg(regexp_replace(x, '\D', '', 'g')), '{}')
    into v_cnaes from jsonb_array_elements_text(coalesce(p_dados->'cnaes', '[]'::jsonb)) x;
  -- Horário sempre dentro da janela das 8h às 20h.
  for v_faixa in select * from jsonb_array_elements(coalesce(p_dados->'horarios', '[]'::jsonb)) loop
    if (v_faixa->>'inicio') !~ '^([01][0-9]|2[0-3]):[0-5][0-9]$' or (v_faixa->>'fim') !~ '^([01][0-9]|2[0-3]):[0-5][0-9]$'
       or (v_faixa->>'inicio') < '08:00' or (v_faixa->>'fim') > '20:00' or (v_faixa->>'inicio') >= (v_faixa->>'fim') then
      raise exception 'O horário precisa ficar entre 08:00 e 20:00.' using errcode = '22023';
    end if;
  end loop;
  insert into public.eva_mv_segmentos (empresa_id, produto, slug, nome, audiencia, cnaes, ordem, horarios, horario_chuva, ativo)
  values (p_empresa, v_produto, v_slug, btrim(p_dados->>'nome'), p_dados->>'audiencia', v_cnaes,
          coalesce((p_dados->>'ordem')::int, 100), coalesce(p_dados->'horarios', '[]'::jsonb),
          p_dados->'horarioChuva', coalesce((p_dados->>'ativo')::boolean, true))
  on conflict (empresa_id, produto, slug) do update
    set nome = excluded.nome, audiencia = excluded.audiencia, cnaes = excluded.cnaes,
        ordem = excluded.ordem, horarios = excluded.horarios, horario_chuva = excluded.horario_chuva,
        ativo = excluded.ativo, updated_at = now()
  returning id into v_id;
  return v_id;
end;
$$;
revoke all on function public.eva_mv_segmento_salvar(uuid, jsonb) from public, anon;
grant execute on function public.eva_mv_segmento_salvar(uuid, jsonb) to authenticated;

-- SECURITY DEFINER (justificativa): idem. Arrastar muda só a ordem de prioridade.
create function public.eva_mv_segmentos_ordenar(p_empresa uuid, p_produto text, p_slugs text[])
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_n integer;
begin
  if not private.eva_mv_pode_editar(p_empresa) then
    raise exception 'Só a Diretoria e o gestor de marketing editam a biblioteca.' using errcode = '42501';
  end if;
  update public.eva_mv_segmentos s
     set ordem = (o.pos * 10)::int, updated_at = now()
    from unnest(p_slugs) with ordinality as o(slug, pos)
   where s.empresa_id = p_empresa and s.produto = p_produto and s.slug = o.slug;
  get diagnostics v_n = row_count;
  return v_n;
end;
$$;
revoke all on function public.eva_mv_segmentos_ordenar(uuid, text, text[]) from public, anon;
grant execute on function public.eva_mv_segmentos_ordenar(uuid, text, text[]) to authenticated;

-- SECURITY DEFINER (justificativa): idem. Segmento é arquivado, nunca apagado; as peças dele ficam guardadas.
create function public.eva_mv_segmento_arquivar(p_empresa uuid, p_produto text, p_slug text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not private.eva_mv_pode_editar(p_empresa) then
    raise exception 'Só a Diretoria e o gestor de marketing editam a biblioteca.' using errcode = '42501';
  end if;
  update public.eva_mv_segmentos
     set ativo = false, arquivado_em = now(), updated_at = now()
   where empresa_id = p_empresa and produto = p_produto and slug = p_slug;
end;
$$;
revoke all on function public.eva_mv_segmento_arquivar(uuid, text, text) from public, anon;
grant execute on function public.eva_mv_segmento_arquivar(uuid, text, text) to authenticated;

-- SECURITY DEFINER (justificativa): faz a carga inicial em lote, confere a empresa e o papel
-- editor, e cria cada versão ainda aguardando aprovação. O lock e a verificação impedem duplicar.
create function public.eva_mv_biblioteca_inicializar(
  p_empresa uuid, p_segmentos jsonb, p_pecas jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_segmento jsonb;
  v_peca jsonb;
  v_id uuid;
  v_texto text;
  v_total_segmentos integer := 0;
  v_total_pecas integer := 0;
begin
  if not private.eva_mv_pode_editar(p_empresa) then
    raise exception 'Só a Diretoria e o gestor de marketing editam a biblioteca.' using errcode = '42501';
  end if;
  if jsonb_typeof(p_segmentos) is distinct from 'array'
     or jsonb_typeof(p_pecas) is distinct from 'array' then
    raise exception 'A biblioteca inicial está incompleta ou excede o limite.' using errcode = '22023';
  end if;
  if jsonb_array_length(p_segmentos) < 1 or jsonb_array_length(p_segmentos) > 100
     or jsonb_array_length(p_pecas) < 1 or jsonb_array_length(p_pecas) > 2000 then
    raise exception 'A biblioteca inicial está incompleta ou excede o limite.' using errcode = '22023';
  end if;

  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('eva_mv|' || p_empresa::text, 0));
  if exists (select 1 from public.eva_mv_segmentos s where s.empresa_id = p_empresa and s.produto = 'mobimedical')
     or exists (select 1 from public.eva_mv_pecas p where p.empresa_id = p_empresa and p.produto = 'mobimedical') then
    raise exception 'A biblioteca já tem segmentos ou peças.' using errcode = '23505';
  end if;

  for v_segmento in select x.value from jsonb_array_elements(p_segmentos) as x(value) loop
    insert into public.eva_mv_segmentos
      (empresa_id, produto, slug, nome, audiencia, cnaes, ordem, horarios, ativo)
    values (
      p_empresa,
      coalesce(v_segmento->>'produto', 'mobimedical'),
      v_segmento->>'slug',
      v_segmento->>'nome',
      v_segmento->>'audiencia',
      array(select c.value from jsonb_array_elements_text(coalesce(v_segmento->'cnaes', '[]'::jsonb)) as c(value)),
      coalesce((v_segmento->>'ordem')::integer, 100),
      coalesce(v_segmento->'horarios', '[]'::jsonb),
      coalesce((v_segmento->>'ativo')::boolean, true)
    );
    v_total_segmentos := v_total_segmentos + 1;
  end loop;

  for v_peca in select x.value from jsonb_array_elements(p_pecas) as x(value) loop
    v_texto := v_peca->>'texto';
    if not exists (
      select 1
        from jsonb_array_elements(p_segmentos) as s(value)
       where s.value->>'slug' = v_peca->>'segmento'
         and coalesce(s.value->>'produto', 'mobimedical') = coalesce(v_peca->>'produto', 'mobimedical')
    ) then
      raise exception 'Uma peça aponta para um segmento que não está na biblioteca inicial.' using errcode = '22023';
    end if;
    if private.eva_mv_texto_ok(v_texto, v_peca->>'etapa') is not null then
      raise exception 'Uma peça da biblioteca inicial não passou pela conferência.' using errcode = '22023';
    end if;
    insert into public.eva_mv_pecas
      (empresa_id, produto, segmento_slug, etapa, parte, texto, fatos, followup_apos_horas, status, origem, criado_por)
    values (
      p_empresa,
      coalesce(v_peca->>'produto', 'mobimedical'),
      v_peca->>'segmento',
      v_peca->>'etapa',
      v_peca->>'parte',
      v_texto,
      array(select f.value from jsonb_array_elements_text(coalesce(v_peca->'fatos', '[]'::jsonb)) as f(value)),
      nullif(v_peca->>'followup_apos_horas', '')::smallint,
      'aguardando_aprovacao',
      'biblioteca_inicial',
      auth.uid()
    ) returning id into v_id;
    insert into public.eva_mv_peca_versoes
      (peca_id, empresa_id, versao, tipo, texto_depois, status_depois, por)
    values (v_id, p_empresa, 1, 'criacao', v_texto, 'aguardando_aprovacao', auth.uid());
    v_total_pecas := v_total_pecas + 1;
  end loop;

  return jsonb_build_object('segmentos', v_total_segmentos, 'pecas', v_total_pecas);
end;
$$;
revoke all on function public.eva_mv_biblioteca_inicializar(uuid, jsonb, jsonb) from public, anon;
grant execute on function public.eva_mv_biblioteca_inicializar(uuid, jsonb, jsonb) to authenticated;

-- SECURITY DEFINER (justificativa): idem. Liga e desliga o aprendizado e ajusta limites.
create function public.eva_mv_config_salvar(p_empresa uuid, p_dados jsonb)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not private.eva_mv_pode_editar(p_empresa) then
    raise exception 'Só a Diretoria e o gestor de marketing editam a biblioteca.' using errcode = '42501';
  end if;
  insert into public.eva_mv_config (empresa_id, updated_by) values (p_empresa, auth.uid())
  on conflict (empresa_id) do nothing;
  update public.eva_mv_config c set
    aprendizado_ativo = coalesce((p_dados->>'aprendizadoAtivo')::boolean, c.aprendizado_ativo),
    teto_pct = coalesce((p_dados->>'tetoPct')::numeric, c.teto_pct),
    amostra_minima = coalesce((p_dados->>'amostraMinima')::int, c.amostra_minima),
    limiar_sair_pct = coalesce((p_dados->>'limiarSairPct')::numeric, c.limiar_sair_pct),
    limiar_bloqueio_pct = coalesce((p_dados->>'limiarBloqueioPct')::numeric, c.limiar_bloqueio_pct),
    updated_at = now(), updated_by = auth.uid()
  where c.empresa_id = p_empresa;
end;
$$;
revoke all on function public.eva_mv_config_salvar(uuid, jsonb) from public, anon;
grant execute on function public.eva_mv_config_salvar(uuid, jsonb) to authenticated;

-- SECURITY DEFINER (justificativa): devolve só números e regras de CNAE (sem dado de contato).
-- Formato igual ao das regras de afinidade da Base de Leads (#966: tipo, chave, peso), para ela
-- somar o bônus de prioridade do segmento sem criar outra nota. Bônus: 10 para o 1º, caindo até 1.
create function public.eva_mv_afinidade_bonus(p_empresa uuid, p_produto text default 'mobimedical')
returns table (tipo text, chave text, peso integer, segmento text, posicao integer)
language sql
stable
security definer
set search_path = ''
as $$
  with seg as (
    select s.slug, s.cnaes, row_number() over (order by s.ordem, s.nome) as pos,
           count(*) over () as total
      from public.eva_mv_segmentos s
     where s.empresa_id = p_empresa and s.produto = p_produto and s.ativo and s.audiencia = 'mei'
       and cardinality(s.cnaes) > 0
  )
  select 'cnae'::text, c, greatest(1, 10 - ((seg.pos - 1) * 9 / greatest(seg.total - 1, 1)))::int,
         seg.slug, seg.pos::int
    from seg, unnest(seg.cnaes) as c
   where private.eva_mv_pode_ver(p_empresa) or auth.role() = 'service_role';
$$;
revoke all on function public.eva_mv_afinidade_bonus(uuid, text) from public, anon;
grant execute on function public.eva_mv_afinidade_bonus(uuid, text) to authenticated, service_role;

-- ── RPCs do envio e do aprendizado (service_role) ───────────────────────────────────────

-- SECURITY DEFINER (justificativa): o disparo (edge function, service_role) lê peças, usos e recentes de
-- várias tabelas que o navegador não vê. Só service_role. Sem a flag, devolve ativo=false.
create function public.eva_mv_contexto_envio(
  p_empresa uuid, p_device uuid, p_audiencia text, p_segmento text, p_produto text default 'mobimedical')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_hoje date := (now() at time zone 'America/Sao_Paulo')::date;
  v_generico text := case when p_audiencia = 'mei' then 'mei_generico' else 'b2b_generico' end;
  v_config public.eva_mv_config;
  v_volume integer;
begin
  if not private.eva_mv_flag(p_empresa) then return jsonb_build_object('ativo', false); end if;
  select * into v_config from public.eva_mv_config where empresa_id = p_empresa;
  select count(*)::int into v_volume from public.eva_mv_composicoes
   where empresa_id = p_empresa and (enviado_em at time zone 'America/Sao_Paulo')::date = v_hoje;
  return jsonb_build_object(
    'ativo', true,
    'config', coalesce(to_jsonb(v_config) - 'empresa_id', '{}'::jsonb),
    'segmentos', coalesce((
      select jsonb_agg(jsonb_build_object('slug', s.slug, 'nome', s.nome, 'audiencia', s.audiencia,
        'cnaes', s.cnaes, 'ordem', s.ordem, 'horarios', s.horarios, 'horarioChuva', s.horario_chuva, 'ativo', s.ativo))
        from public.eva_mv_segmentos s where s.empresa_id = p_empresa and s.produto = p_produto and s.arquivado_em is null), '[]'::jsonb),
    'pecas', coalesce((
      select jsonb_agg(jsonb_build_object('id', p.id, 'produto', p.produto, 'segmento', p.segmento_slug,
        'parte', p.parte, 'etapa', p.etapa, 'texto', p.texto, 'fatos', p.fatos,
        'followupAposHoras', p.followup_apos_horas,
        'peso', coalesce((select max(m.peso) from public.eva_mv_metricas m
                           where m.peca_id = p.id and m.segmento_slug = p.segmento_slug), 1)))
        from public.eva_mv_pecas p
       where p.empresa_id = p_empresa and p.produto = p_produto and p.status = 'aprovada'
         and p.segmento_slug in (p_segmento, v_generico)), '[]'::jsonb),
    'usoHoje', coalesce((select jsonb_object_agg(u.peca_id, u.usos)
                          from public.eva_mv_uso_diario u where u.empresa_id = p_empresa and u.dia = v_hoje), '{}'::jsonb),
    'volumeDia', v_volume,
    'recentesChip', coalesce((select jsonb_agg(jsonb_build_object('simhash', r.simhash, 'formato', r.formato))
                               from (select simhash, formato from public.eva_mv_composicoes
                                      where device_id = p_device order by enviado_em desc limit 30) r), '[]'::jsonb),
    'recentesGeral', coalesce((select jsonb_agg(jsonb_build_object('simhash', r.simhash, 'formato', r.formato))
                                from (select simhash, formato from public.eva_mv_composicoes
                                       where empresa_id = p_empresa order by enviado_em desc limit 200) r), '[]'::jsonb)
  );
end;
$$;
revoke all on function public.eva_mv_contexto_envio(uuid, uuid, text, text, text) from public, anon, authenticated;
grant execute on function public.eva_mv_contexto_envio(uuid, uuid, text, text, text) to service_role;

-- SECURITY DEFINER (justificativa): grava o registro do envio e o uso diário; só service_role.
-- Idempotente por contato: repetir não duplica nem conta uso duas vezes.
create function public.eva_mv_registrar_composicao(
  p_empresa uuid, p_campaign uuid, p_contact uuid, p_device uuid, p_segmento text, p_ddd text,
  p_registro jsonb, p_peca_ids uuid[], p_simhash text, p_texto_hash text)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid;
  v_hoje date := (now() at time zone 'America/Sao_Paulo')::date;
  v_peca uuid;
begin
  if not private.eva_mv_flag(p_empresa) then return null; end if;
  insert into public.eva_mv_composicoes (empresa_id, campaign_id, contact_id, device_id, segmento_slug, ddd,
      formato, seed, registro, peca_ids, simhash, texto_hash)
  values (p_empresa, p_campaign, p_contact, p_device, p_segmento, nullif(p_ddd, ''),
      coalesce((p_registro->>'formato')::smallint, 0), coalesce(p_registro->>'seed', ''),
      p_registro, p_peca_ids, p_simhash, p_texto_hash)
  on conflict (contact_id) do nothing
  returning id into v_id;
  if v_id is null then
    select id into v_id from public.eva_mv_composicoes where contact_id = p_contact;
    return v_id;
  end if;
  foreach v_peca in array p_peca_ids loop
    insert into public.eva_mv_uso_diario (empresa_id, dia, peca_id, usos) values (p_empresa, v_hoje, v_peca, 1)
    on conflict (empresa_id, dia, peca_id) do update set usos = public.eva_mv_uso_diario.usos + 1;
  end loop;
  return v_id;
end;
$$;
revoke all on function public.eva_mv_registrar_composicao(uuid, uuid, uuid, uuid, text, text, jsonb, uuid[], text, text) from public, anon, authenticated;
grant execute on function public.eva_mv_registrar_composicao(uuid, uuid, uuid, uuid, text, text, jsonb, uuid[], text, text) to service_role;

-- SECURITY DEFINER (justificativa): chamada pelo recebimento de mensagens (service_role) DEPOIS de
-- eva_crm_materialize_lead_for_new_message. Não cria lead: só liga a resposta à composição que a
-- gerou e grava a origem do lead (peça e formato) em crm_lead_origins, onde o Flow já observa a
-- entrada. SAIR conta como pedido de saída, não como resposta.
create function public.eva_mv_registrar_resposta(p_message_id uuid)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_msg public.messages;
  v_conv public.conversations;
  v_comp public.eva_mv_composicoes;
  v_lead uuid;
  v_digitos text;
  v_sair boolean;
begin
  select * into v_msg from public.messages where id = p_message_id;
  if not found or v_msg.role <> 'user'::public.message_role then return null; end if;
  select * into v_conv from public.conversations where id = v_msg.conversation_id;
  if not found or not private.eva_mv_flag(v_conv.empresa_id) then return null; end if;
  v_digitos := regexp_replace(coalesce(v_conv.contact_number, ''), '\D', '', 'g');
  if v_digitos = '' then return null; end if;

  select c.* into v_comp
    from public.eva_mv_composicoes c
    join public.blast_contacts b on b.id = c.contact_id
   where c.empresa_id = v_conv.empresa_id
     and right(regexp_replace(coalesce(b.phone, ''), '\D', '', 'g'), 8) = right(v_digitos, 8)
     and c.respondeu_em is null and c.sair_em is null
     and c.enviado_em > now() - interval '14 days'
   order by c.enviado_em desc
   limit 1
   for update of c;
  if not found then return null; end if;

  v_sair := lower(translate(btrim(coalesce(v_msg.content, '')), 'ÁÀÂÃáàâã', 'AAAAaaaa')) ~ '^(sair|parar|pare|nao quero|não quero|descadastrar)\M';
  if v_sair then
    update public.eva_mv_composicoes set sair_em = now(), resposta_message_id = p_message_id where id = v_comp.id;
    return v_comp.id;
  end if;

  select e.lead_id into v_lead
    from private.eva_crm_lead_materialization_events e where e.message_id = p_message_id;
  update public.eva_mv_composicoes
     set respondeu_em = now(), resposta_message_id = p_message_id, lead_id = v_lead
   where id = v_comp.id;

  if v_lead is not null then
    insert into public.crm_lead_origins (empresa_id, lead_id, source, external_id, campaign_id, attribution)
    values (v_comp.empresa_id, v_lead, 'mensagens_variadas', v_comp.id::text, v_comp.campaign_id,
            jsonb_build_object('pecas', v_comp.peca_ids, 'formato', v_comp.formato,
                               'segmento', v_comp.segmento_slug, 'ddd', v_comp.ddd))
    on conflict (empresa_id, source, external_id) do nothing;
  end if;
  return v_comp.id;
end;
$$;
revoke all on function public.eva_mv_registrar_resposta(uuid) from public, anon, authenticated;
grant execute on function public.eva_mv_registrar_resposta(uuid) to service_role;

-- SECURITY DEFINER (justificativa): acompanha conversões do CRM sem dar escrita direta
-- à aplicação nas composições. Só composições que já materializaram esta origem de lead
-- recebem a venda; leads sem resposta da biblioteca não criam uma atribuição.
create function private.eva_mv_marcar_venda_lead_convertido()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.lifecycle_status = 'converted'
     and old.lifecycle_status is distinct from new.lifecycle_status then
    update public.eva_mv_composicoes c
       set vendeu_em = coalesce(c.vendeu_em, now())
     where c.empresa_id = new.empresa_id
       and c.lead_id = new.id
       and c.respondeu_em is not null
       and c.vendeu_em is null;
  end if;
  return new;
end;
$$;
revoke all on function private.eva_mv_marcar_venda_lead_convertido() from public, anon, authenticated, service_role;

create trigger eva_mv_marcar_venda_apos_conversao
  after update of lifecycle_status on public.crm_leads
  for each row execute function private.eva_mv_marcar_venda_lead_convertido();

-- SECURITY DEFINER (justificativa): o provedor/reputação do chip avisa bloqueio ou denúncia; só service_role.
create function public.eva_mv_registrar_bloqueio(p_composicao uuid)
returns void
language sql
security definer
set search_path = ''
as $$
  update public.eva_mv_composicoes set bloqueio_em = coalesce(bloqueio_em, now()) where id = p_composicao;
$$;
revoke all on function public.eva_mv_registrar_bloqueio(uuid) from public, anon, authenticated;
grant execute on function public.eva_mv_registrar_bloqueio(uuid) to service_role;

-- SECURITY DEFINER (justificativa): recalcula métricas, pesos e pausas automáticas; só service_role.
-- Só age com a flag ligada e o aprendizado ligado. Peso: resposta relativa à média do segmento
-- (e DDD, quando a amostra do DDD basta), limitado a [0,5; peso_maximo]. Peça com SAIR ou
-- bloqueio acima do limiar (amostra mínima atingida) é pausada sozinha, mesmo com boa resposta.
create function public.eva_mv_aprendizado_rodar(p_empresa uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  c public.eva_mv_config;
  v_pausadas integer := 0;
  v_pesos integer := 0;
  r record;
begin
  if not private.eva_mv_flag(p_empresa) then return jsonb_build_object('rodou', false, 'motivo', 'flag_desligada'); end if;
  select * into c from public.eva_mv_config where empresa_id = p_empresa;
  if not found or not c.aprendizado_ativo then
    return jsonb_build_object('rodou', false, 'motivo', 'aprendizado_desligado');
  end if;

  insert into public.eva_mv_metricas (empresa_id, peca_id, segmento_slug, ddd, enviados, respostas, vendas, sair, bloqueios, atualizado_em)
  select p_empresa, pid, k.segmento_slug, coalesce(k.ddd, ''), count(*)::int,
         count(*) filter (where k.respondeu_em is not null)::int,
         count(*) filter (where k.vendeu_em is not null)::int,
         count(*) filter (where k.sair_em is not null)::int,
         count(*) filter (where k.bloqueio_em is not null)::int, now()
    from public.eva_mv_composicoes k, unnest(k.peca_ids) as pid
   where k.empresa_id = p_empresa
   group by pid, k.segmento_slug, coalesce(k.ddd, '')
  on conflict (empresa_id, peca_id, segmento_slug, ddd) do update
    set enviados = excluded.enviados, respostas = excluded.respostas, vendas = excluded.vendas,
        sair = excluded.sair, bloqueios = excluded.bloqueios, atualizado_em = now();

  -- Pausa automática (por peça, somando DDDs).
  for r in
    select p.id, sum(m.enviados) env, sum(m.sair) sair, sum(m.bloqueios) blq
      from public.eva_mv_pecas p join public.eva_mv_metricas m on m.peca_id = p.id
     where p.empresa_id = p_empresa and p.status = 'aprovada'
     group by p.id
    having sum(m.enviados) >= c.amostra_minima
       and (100.0 * sum(m.sair) / sum(m.enviados) > c.limiar_sair_pct
         or 100.0 * sum(m.bloqueios) / sum(m.enviados) > c.limiar_bloqueio_pct)
  loop
    update public.eva_mv_pecas set status = 'pausada_auto', updated_at = now(),
           motivo_pausa = 'SAIR ou bloqueio acima do limite'
     where id = r.id;
    insert into public.eva_mv_eventos (empresa_id, tipo, peca_id, detalhe)
    values (p_empresa, 'pausa_automatica', r.id,
            jsonb_build_object('enviados', r.env, 'sair', r.sair, 'bloqueios', r.blq));
    v_pausadas := v_pausadas + 1;
  end loop;

  -- Pesos: taxa de resposta da peça / taxa média do segmento, só com amostra mínima.
  with taxa as (
    select m.empresa_id, m.peca_id, m.segmento_slug, m.ddd, m.enviados,
           m.respostas::numeric / nullif(m.enviados, 0) as t,
           sum(m.respostas) over (partition by m.segmento_slug, m.ddd)::numeric
             / nullif(sum(m.enviados) over (partition by m.segmento_slug, m.ddd), 0) as media
      from public.eva_mv_metricas m where m.empresa_id = p_empresa
  )
  update public.eva_mv_metricas m
     set peso = case when t.enviados >= c.amostra_minima and t.media > 0
                     then least(c.peso_maximo, greatest(0.5, t.t / t.media)) else 1 end
    from taxa t
   where m.empresa_id = t.empresa_id and m.peca_id = t.peca_id and m.segmento_slug = t.segmento_slug and m.ddd = t.ddd;
  get diagnostics v_pesos = row_count;
  insert into public.eva_mv_eventos (empresa_id, tipo, detalhe)
  values (p_empresa, 'peso_ajustado', jsonb_build_object('linhas', v_pesos, 'pausadas', v_pausadas));
  return jsonb_build_object('rodou', true, 'pausadas', v_pausadas, 'linhas', v_pesos);
end;
$$;
revoke all on function public.eva_mv_aprendizado_rodar(uuid) from public, anon, authenticated;
grant execute on function public.eva_mv_aprendizado_rodar(uuid) to service_role;

notify pgrst, 'reload schema';
commit;
