-- Formato 8 "Saudação, depois quem fala" (abertura em 2 bolhas): peças novas de saudação e de
-- gancho leve. Todas entram aguardando aprovação do dono; nenhuma flag é ligada e nenhuma
-- peça tem dígito. Semeia os dois produtos (mobimedical e freemobi). A identificação da Eva (por marca) e o rodapé SAIR curto vivem no compositor
-- (`_shared/mensagensVariadas.ts`), não em tabela. Idempotente.
begin;

-- SECURITY INVOKER (padrão): só insere peças de uma empresa informada; sem GRANT a anon/authenticated.
create or replace function private.eva_mv_seed_abertura_eva(p_empresa uuid, p_produto text default 'mobimedical')
returns integer
language plpgsql
set search_path = ''
as $fn$
declare
  v_segmento text;
  v_peca record;
  v_peca_id uuid;
  v_novas integer := 0;
begin
  if p_produto not in ('mobimedical', 'freemobi') then
    raise exception 'produto_invalido' using errcode = '22023';
  end if;
  foreach v_segmento in array array['mei_generico', 'b2b_generico'] loop
    -- Os genéricos da MobiMedical já existem; os da FreeMobi nascem aqui (horário comercial).
    insert into public.eva_mv_segmentos (empresa_id, produto, slug, nome, audiencia, horarios)
    values (p_empresa, p_produto, v_segmento,
            case when v_segmento = 'mei_generico' then 'Demais MEI' else 'Demais empresas' end,
            case when v_segmento = 'mei_generico' then 'mei' else 'b2b' end,
            '[{"inicio":"09:00","fim":"18:00"}]'::jsonb)
    on conflict (empresa_id, produto, slug) do nothing;
    for v_peca in
      select * from (values
      ('abertura','saudacao','Oi, {primeiro_nome}, tudo bem?','{}'),
      ('abertura','saudacao','Olá, {primeiro_nome}! Tudo certo?','{}'),
      ('abertura','saudacao','Oi, {primeiro_nome}! Como vai?','{}'),
      ('abertura','saudacao','Olá, {primeiro_nome}, tudo bem?','{}'),
      ('abertura','saudacao','{saudacao_hora}, {primeiro_nome}! Tudo bem?','{}'),
      ('abertura','saudacao','{saudacao_hora}, {primeiro_nome}, como vai?','{}'),
      ('abertura','saudacao','{saudacao_hora}, {primeiro_nome}! Tudo certo por aí?','{}'),
      ('abertura','saudacao','Oi, {primeiro_nome}! Tudo tranquilo?','{}'),
      ('abertura','saudacao','Olá, {primeiro_nome}! Como você está?','{}'),
      ('abertura','saudacao','E aí, {primeiro_nome}, tudo bem?','{}'),
      ('abertura','saudacao','Oi, {primeiro_nome}, tudo certo?','{}'),
      ('abertura','saudacao','Opa, {primeiro_nome}! Tudo bem?','{}'),
      ('abertura','saudacao','Oi, {primeiro_nome}! Tudo bom?','{}'),
      ('abertura','saudacao','Olá, {primeiro_nome}! Tudo bom?','{}'),
      ('abertura','saudacao','{saudacao_hora}, {primeiro_nome}!','{}'),
      ('abertura','saudacao','Oi, {primeiro_nome}!','{}'),
      ('abertura','saudacao','Olá, {primeiro_nome}!','{}'),
      ('abertura','saudacao','{saudacao_hora}, {primeiro_nome}, tudo bom?','{}'),
      ('abertura','saudacao','Oi, {primeiro_nome}, como vai você?','{}'),
      ('abertura','saudacao','Olá, {primeiro_nome}, como vai?','{}'),
      ('abertura','saudacao','Oi, {primeiro_nome}! Espero que esteja bem.','{}'),
      ('abertura','saudacao','{saudacao_hora}, {primeiro_nome}! Espero que esteja tudo bem.','{}'),
      ('abertura','saudacao','Oi, tudo bem?','{}'),
      ('abertura','saudacao','Olá, tudo bem?','{}'),
      ('abertura','saudacao','Oi! Tudo certo?','{}'),
      ('abertura','saudacao','Olá! Como vai?','{}'),
      ('abertura','saudacao','{saudacao_hora}! Tudo bem?','{}'),
      ('abertura','saudacao','{saudacao_hora}, tudo bem?','{}'),
      ('abertura','saudacao','Oi, como vai?','{}'),
      ('abertura','saudacao','Olá, tudo bom?','{}'),
      ('abertura','saudacao','Oi! Tudo bom?','{}'),
      ('abertura','saudacao','Opa, tudo bem?','{}'),
      ('abertura','saudacao','{saudacao_hora}! Como vai?','{}'),
      ('abertura','saudacao','Olá! Tudo tranquilo?','{}'),
      ('abertura','saudacao','Oi, tudo certo por aí?','{}'),
      ('abertura','saudacao','{saudacao_hora}, tudo certo?','{}'),
      ('abertura','gancho','Vi que você trabalha com {atividade}.','{atividade}'),
      ('abertura','gancho','Vi que o seu ramo é {atividade}.','{atividade}'),
      ('abertura','gancho','Notei que você atua com {atividade}.','{atividade}'),
      ('abertura','gancho','Reparei que você trabalha com {atividade}.','{atividade}'),
      ('abertura','gancho','Encontrei seu contato entre quem trabalha com {atividade}.','{atividade}'),
      ('abertura','gancho','Estou falando com negócios {bairro_ou_cidade}.','{lugar}'),
      ('abertura','gancho','Vi seu contato entre os negócios {bairro_ou_cidade}.','{lugar}'),
      ('abertura','gancho','Escrevo para negócios {bairro_ou_cidade}.','{lugar}'),
      ('abertura','gancho','Vi o {fantasia} por aqui.','{fantasia}'),
      ('abertura','gancho','Encontrei o {fantasia} numa busca online.','{fantasia}'),
      ('abertura','gancho','Vi o {fantasia} e quis me apresentar.','{fantasia}'),
      ('abertura','gancho','Vi que vocês estão no iFood.','{ifood}'),
      ('abertura','gancho','Notei que vocês vendem pelo iFood.','{ifood}'),
      ('abertura','gancho','Vi que o seu negócio está no iFood.','{ifood}')
      ) as t(etapa, parte, texto, fatos)
    loop
      select p.id into v_peca_id from public.eva_mv_pecas p
       where p.empresa_id = p_empresa and p.produto = p_produto and p.segmento_slug = v_segmento
         and p.etapa = v_peca.etapa and p.parte = v_peca.parte and p.texto = v_peca.texto
       limit 1;
      if v_peca_id is null then
        insert into public.eva_mv_pecas
          (empresa_id, produto, segmento_slug, etapa, parte, texto, fatos, status, origem)
        values
          (p_empresa, p_produto, v_segmento, v_peca.etapa, v_peca.parte, v_peca.texto,
           v_peca.fatos::text[], 'aguardando_aprovacao', 'biblioteca_inicial')
        returning id into v_peca_id;
        insert into public.eva_mv_peca_versoes
          (peca_id, empresa_id, versao, tipo, texto_depois, status_depois, motivo)
        values
          (v_peca_id, p_empresa, 1, 'criacao', v_peca.texto, 'aguardando_aprovacao',
           'Seed formato 8: saudação e quem fala');
        v_novas := v_novas + 1;
      end if;
    end loop;
  end loop;
  return v_novas;
end;
$fn$;
revoke all on function private.eva_mv_seed_abertura_eva(uuid, text) from public, anon, authenticated;
grant execute on function private.eva_mv_seed_abertura_eva(uuid, text) to service_role;

do $seed$
declare
  v_empresa constant uuid := '8669ed16-61bf-41e1-a95a-35d27ea2972e'::uuid;
begin
  if exists (select 1 from public.crm_empresas where id = v_empresa and name = 'MobiMedical'
             and slug = 'mobimedical-67043320000108' and active) then
    perform private.eva_mv_seed_abertura_eva(v_empresa, 'mobimedical');
    perform private.eva_mv_seed_abertura_eva(v_empresa, 'freemobi');
  end if;
end;
$seed$;

commit;
