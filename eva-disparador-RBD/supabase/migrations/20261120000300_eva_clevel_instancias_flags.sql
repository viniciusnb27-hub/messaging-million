-- eva_clevel_instancias_flags_20261120: flags das telas do registro central (nascem desligadas).
--
-- * eva.produtos_instancias: tela "Clientes e instâncias" do C-Level (liga/desliga por
--   produto e cliente, modo suporte auditado). Sem a flag a rota volta para /produtos.
-- * eva.login_unico_contexto: a EVA grava a empresa ativa no servidor
--   (eva_set_active_context) ao trocar de empresa. Sem a flag nada é chamado.
-- Só insere defaults; nenhuma linha existente muda.

begin;

-- dono: a Diretoria liga eva.produtos_instancias para ver a tela "Clientes e instâncias".
insert into private.eva_feature_flag_defaults (flag_key, enabled, config)
values ('eva.produtos_instancias', false, jsonb_build_object(
  'description', 'Tela Clientes e instâncias do C-Level (liga/desliga e modo suporte).',
  'release', 'leva_clevel_20261120'))
on conflict (flag_key) do nothing;

-- dono: liga eva.login_unico_contexto quando GestorFlow/MobiPedidos lerem a empresa ativa.
insert into private.eva_feature_flag_defaults (flag_key, enabled, config)
values ('eva.login_unico_contexto', false, jsonb_build_object(
  'description', 'Login único: empresa ativa da EVA guardada no servidor.',
  'release', 'leva_clevel_20261120'))
on conflict (flag_key) do nothing;

commit;
