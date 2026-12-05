-- Flow: galeria de modelos (flag eva.flow_galeria_modelos, nasce DESLIGADA).
-- Só a flag. A vitrine lê os modelos de eva_flow_templates (eva_flow_templates) e "Usar modelo"
-- chama eva_flow_template_use, que cria um fluxo CUSTOM em RASCUNHO. Nada é publicado nem enviado.
begin;

-- dono: a Diretoria liga eva.flow_galeria_modelos por empresa.
insert into private.eva_feature_flag_defaults (flag_key, enabled)
values ('eva.flow_galeria_modelos', false)
on conflict (flag_key) do nothing;

commit;
