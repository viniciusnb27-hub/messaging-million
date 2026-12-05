-- Flow: "Diga o que quer mudar" (flag eva.flow_editar_natural, nasce DESLIGADA).
-- Só a flag. A edge eva-flow-rewrite apenas PROPÕE a alteração; quem grava no rascunho é a tela,
-- depois do clique em Aplicar, pelas RPCs de sempre. Nada é publicado nem enviado.
begin;

-- dono: a Diretoria liga eva.flow_editar_natural por empresa, depois de testar com um Flow de rascunho.
insert into private.eva_feature_flag_defaults (flag_key, enabled)
values ('eva.flow_editar_natural', false)
on conflict (flag_key) do nothing;

commit;
