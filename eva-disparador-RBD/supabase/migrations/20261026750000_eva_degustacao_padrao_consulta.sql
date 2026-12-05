-- Decisão do dono (26/10, item 1): o modo padrão da degustação é "1 consulta"
-- (CONSULTA), não 7 dias. Vale para a MobiMedical e para toda configuração nova.
--
-- * Sem configuração gravada, private.eva_clinic_degustacao_config já devolve
--   CONSULTA/1 (20261026210000). Aqui o padrão das colunas fica explícito e a
--   configuração da MobiMedical que estiver em DIAS volta para CONSULTA/1.
-- * Degustações já concedidas ou em andamento não mudam: cada uma guardou o
--   próprio modo (eva_clinic_degustacoes.kind/days_granted) na concessão, e esta
--   migration não toca nessa tabela.
-- * A Diretoria continua podendo escolher 7 dias depois, pela tela da Diretoria
--   (public.eva_clinic_degustacao_settings_set), com motivo e comando auditado.
-- Sem cobrança, sem flag, sem chamada externa.

alter table private.eva_clinic_degustacao_settings alter column kind set default 'CONSULTA';
alter table private.eva_clinic_degustacao_settings alter column consultations set default 1;

update private.eva_clinic_degustacao_settings s
   set kind='CONSULTA', consultations=1, updated_at=now()
 where s.kind<>'CONSULTA'
   and exists (select 1 from public.eva_products p where p.id=s.product_id and p.code='MOBIMEDICAL');

comment on table private.eva_clinic_degustacao_settings is
  'Modo da degustação por produto, escolhido pela Diretoria. Padrão do dono (26/10): CONSULTA, 1 consulta grátis com validade de 30 dias. Mudar só vale para as próximas concessões.';
