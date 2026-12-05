-- Follow-ups em 24h e 72h para a biblioteca MobiMedical.
-- As peças aguardam aprovação; o envio continua condicionado à flag e ao agendador.
begin;

alter table public.eva_mv_pecas
  add column if not exists followup_apos_horas smallint;

do $$ begin
  alter table public.eva_mv_pecas
    add constraint eva_mv_pecas_followup_horas_check
    check ((etapa = 'followup' and followup_apos_horas in (24, 72))
        or (etapa <> 'followup' and followup_apos_horas is null));
exception when duplicate_object then null;
end $$;

create index if not exists eva_mv_pecas_followup_idx
  on public.eva_mv_pecas (empresa_id, segmento_slug, followup_apos_horas, status)
  where etapa = 'followup';

do $seed$
declare
  v_empresa constant uuid := '8669ed16-61bf-41e1-a95a-35d27ea2972e'::uuid;
  v_segmento record;
  v_horas smallint;
  v_parte text;
  v_texto text;
  v_textos text[];
  v_peca uuid;
  v_gancho_a text;
  v_gancho_b text;
  v_pergunta_a text;
  v_pergunta_b text;
begin
  if not exists (
    select 1 from public.crm_empresas
     where id = v_empresa and name = 'MobiMedical'
       and slug = 'mobimedical-67043320000108' and active
  ) then
    return;
  end if;

  for v_segmento in
    select slug, audiencia from public.eva_mv_segmentos
     where empresa_id = v_empresa and produto = 'mobimedical' and arquivado_em is null
  loop
    if v_segmento.audiencia = 'mei' then
      v_gancho_a := 'A consulta é por vídeo, pelo celular, sem sair de casa.';
      v_gancho_b := 'A MobiMedical conecta você a atendimento médico por vídeo.';
      v_pergunta_a := 'Quer entender como funciona para você e sua família?';
      v_pergunta_b := 'Posso explicar em poucas linhas como funciona para você e sua família?';
    else
      v_gancho_a := 'O atendimento é por vídeo, pelo celular, para você e seus colaboradores.';
      v_gancho_b := 'A MobiMedical oferece atendimento médico por vídeo para a equipe.';
      v_pergunta_a := 'Quer entender como funciona para você e seus colaboradores?';
      v_pergunta_b := 'Posso explicar em poucas linhas como funciona para você e seus colaboradores?';
    end if;

    foreach v_horas in array array[24::smallint, 72::smallint] loop
      foreach v_parte in array array['saudacao', 'gancho', 'pergunta'] loop
        v_textos := case v_parte
          when 'saudacao' then
            case when v_horas = 24
              then array['Oi, de novo!', 'Olá, voltei por aqui.']
              else array['Oi, passando novamente por aqui!', 'Olá, retomando nossa conversa.'] end
          when 'gancho' then
            case when v_horas = 24
              then array[v_gancho_a, v_gancho_b]
              when v_segmento.audiencia = 'mei'
                then array['Retomando: a consulta é por vídeo pelo celular, sem sair de casa.',
                           'Se preferir, explico como a MobiMedical conecta você a médicos por vídeo.']
              else array['Retomando: o atendimento é por vídeo para você e seus colaboradores.',
                         'Se preferir, explico como a MobiMedical atende sua equipe por vídeo.'] end
          else
            case when v_horas = 24
              then array[v_pergunta_a, v_pergunta_b]
              when v_segmento.audiencia = 'mei'
                then array['Quer retomar e entender como funciona para você e sua família?',
                           'Ainda faz sentido eu explicar em poucas linhas para você e sua família?']
              else array['Quer retomar e entender como funciona para você e seus colaboradores?',
                         'Ainda faz sentido eu explicar em poucas linhas para você e seus colaboradores?'] end
        end;
        foreach v_texto in array v_textos loop
          if not exists (
            select 1 from public.eva_mv_pecas p
             where p.empresa_id = v_empresa and p.produto = 'mobimedical'
               and p.segmento_slug = v_segmento.slug and p.etapa = 'followup'
               and p.parte = v_parte and p.followup_apos_horas = v_horas
               and p.texto = v_texto
          ) then
            insert into public.eva_mv_pecas
              (empresa_id, produto, segmento_slug, etapa, parte, texto, followup_apos_horas,
               status, origem)
            values
              (v_empresa, 'mobimedical', v_segmento.slug, 'followup', v_parte, v_texto,
               v_horas, 'aguardando_aprovacao', 'biblioteca_inicial')
            returning id into v_peca;
            insert into public.eva_mv_peca_versoes
              (peca_id, empresa_id, versao, tipo, texto_depois, status_depois, motivo)
            values
              (v_peca, v_empresa, 1, 'criacao', v_texto, 'aguardando_aprovacao',
               'Follow-up de ' || v_horas::text || ' horas');
          end if;
        end loop;
      end loop;
    end loop;
  end loop;
end;
$seed$;

commit;
