-- eva_funil_mobimedical_instalar_20261026: instala o funil único no pipeline real da MobiMedical e
-- redistribui os leads pela etapa do status real de cada um (20261026910000).
--
-- * "Mobimedical" (40458c2a, 0 leads) fica arquivado e apontando para o "Comercial MobiMedical"
--   (48d97eb1). Nada é apagado; se já estiver arquivado, nada muda.
-- * "Comercial MobiMedical": Importado vira Novo lead, Qualificacao vira Qualificado e Proposta vira
--   Proposta enviada, com os mesmos ids; as outras 9 etapas são criadas.
-- * Cada lead do pipeline passa pela sincronia (private.eva_funil_sync_lead): idempotente, sem
--   handoff de agente e sem efeito externo. Rodar de novo não move ninguém.
-- * A contagem por etapa antes e depois sai em NOTICE, só números (sem dado pessoal).
-- Banco sem esse pipeline (CI, homologação vazia): só avisa e não faz nada.

begin;

do $$
declare
  v_empresa constant uuid:='8669ed16-61bf-41e1-a95a-35d27ea2972e';
  v_pipeline constant uuid:='48d97eb1-78eb-443c-bd27-6cda0b39ae93';
  v_duplicado constant uuid:='40458c2a-0493-4e48-aad1-fcde5036d23d';
  v_lead uuid; v_criadas integer; v_movidos integer:=0; v_antes jsonb; v_depois jsonb;
begin
  if not exists(select 1 from public.pipelines where id=v_pipeline and empresa_id=v_empresa) then
    raise notice 'funil MobiMedical: pipeline 48d97eb1 ausente neste banco, nada a fazer';
    return;
  end if;

  update public.pipelines set archived_at=coalesce(archived_at,now()), merged_into_id=coalesce(merged_into_id,v_pipeline)
    where id=v_duplicado and empresa_id=v_empresa and (archived_at is null or merged_into_id is null);

  select coalesce(jsonb_object_agg(x.name,x.n),'{}'::jsonb) into v_antes from (
    select s.name, count(l.id) n from public.pipeline_stages s
      left join public.crm_leads l on l.stage_id=s.id
      where s.pipeline_id=v_pipeline group by s.name) x;

  v_criadas:=private.eva_funil_instalar(v_pipeline);

  for v_lead in select l.id from public.crm_leads l where l.pipeline_id=v_pipeline order by l.id loop
    if private.eva_funil_sync_lead(v_lead) is not null then v_movidos:=v_movidos+1; end if;
  end loop;

  select coalesce(jsonb_object_agg(x.name,x.n),'{}'::jsonb) into v_depois from (
    select s.name, count(l.id) n from public.pipeline_stages s
      left join public.crm_leads l on l.stage_id=s.id
      where s.pipeline_id=v_pipeline group by s.name) x;

  raise notice 'funil MobiMedical: etapas criadas=%, leads movidos=%', v_criadas, v_movidos;
  raise notice 'funil MobiMedical antes: %', v_antes;
  raise notice 'funil MobiMedical depois: %', v_depois;
end $$;

commit;
