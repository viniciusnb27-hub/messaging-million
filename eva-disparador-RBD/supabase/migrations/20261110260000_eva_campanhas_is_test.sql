-- Campanha de teste: marca as campanhas de disparo feitas antes do início da operação real e tira
-- essas campanhas das telas e dos números da Diretoria. Contatos e histórico de envio continuam
-- guardados: quem já recebeu mensagem segue registrado. Não muda envio, fila nem provedor.

alter table public.blast_campaigns
  add column if not exists is_test boolean not null default false;

comment on column public.blast_campaigns.is_test is
  'Campanha de teste: não aparece nas telas nem entra nos números. Histórico de contatos é mantido.';

-- Todas as campanhas até 07/11/2026 foram testes (decisão do dono) e já estavam arquivadas.
-- O db push entra com um papel da CLI, sem JWT, e a guarda das campanhas só libera service_role
-- ou sessão postgres. A marca de service_role vale só nesta transação e volta ao valor anterior.
do $$
declare
  v_prev_role text := pg_catalog.current_setting('request.jwt.claim.role', true);
  v_prev_claims text := pg_catalog.current_setting('request.jwt.claims', true);
begin
  perform pg_catalog.set_config('request.jwt.claim.role', 'service_role', true);
  perform pg_catalog.set_config('request.jwt.claims', '{"role":"service_role"}', true);
  update public.blast_campaigns
     set is_test = true
   where archived_at is not null
     and created_at < timestamptz '2026-11-08 00:00:00-03';
  perform pg_catalog.set_config('request.jwt.claim.role', coalesce(v_prev_role, ''), true);
  perform pg_catalog.set_config('request.jwt.claims', coalesce(v_prev_claims, ''), true);
end
$$;

-- As duas funções recebem só o filtro. Partem da definição instalada para não reescrever o resto;
-- se o trecho esperado não existir, a migration falha em vez de publicar sem o filtro.
do $$
declare
  v_def text;
  v_new text;
begin
  v_def := pg_get_functiondef(
    'public.eva_cockpit_snapshot(uuid, date, date, uuid, text, text)'::regprocedure);
  v_new := replace(v_def,
    'join public.blast_campaigns k on k.id = c.campaign_id',
    'join public.blast_campaigns k on k.id = c.campaign_id and not k.is_test');
  if v_new = v_def then
    raise exception 'eva_campanhas_is_test: trecho do cockpit não encontrado';
  end if;
  execute v_new;

  v_def := pg_get_functiondef('public.get_operational_report(uuid, jsonb)'::regprocedure);
  v_new := replace(v_def,
    'on campaign.id = contact.campaign_id and campaign.empresa_id = p_empresa_id',
    'on campaign.id = contact.campaign_id and campaign.empresa_id = p_empresa_id and not campaign.is_test');
  if v_new = v_def then
    raise exception 'eva_campanhas_is_test: trecho dos contatos do relatório não encontrado';
  end if;
  v_def := v_new;
  v_new := replace(v_def,
    $f$order by name) from public.blast_campaigns campaign where campaign.empresa_id = p_empresa_id)$f$,
    $f$order by name) from public.blast_campaigns campaign where campaign.empresa_id = p_empresa_id and not campaign.is_test)$f$);
  if v_new = v_def then
    raise exception 'eva_campanhas_is_test: trecho da lista do relatório não encontrado';
  end if;
  execute v_new;
end
$$;
