# Portal do paciente: benefício colaborador e teste diário da consulta por vídeo

## 1. Benefício colaborador (Daniel e Michael)

Regra: a Eva **não cria conta nem PIN** para ninguém. Cada um cria a própria conta de paciente, com o próprio celular
(código no WhatsApp). A Eva só guarda, antes, a **liberação** do benefício, ligada ao CPF por hash (a tabela não guarda
CPF, telefone nem nome completo). Tudo fica atrás da flag `eva.collaborator_benefit`, **desligada**.

Passo a passo (feito pelo dono):

1. A Diretoria liga a flag `eva.collaborator_benefit` para a MobiMedical.
2. Para cada colaborador, a Diretoria registra a liberação com `eva_collaborator_benefit_set(empresa, 'Daniel', <hash do CPF>, true)`.
   O hash é calculado no servidor com o segredo de identidade; ele nunca aparece em tela ou conversa.
3. O colaborador entra em `paciente.yattatecnologia.com`, toca em "Primeiro acesso", digita o próprio CPF e celular,
   confirma o código do WhatsApp e escolhe o próprio PIN.
4. Quando a conta existe, o serviço chama `eva_collaborator_benefit_claim` e a liberação passa de "Aguardando conta" para "Liberado".
5. A Diretoria aplica a cortesia pelo caminho oficial (`eva_clinic_courtesy_set`) com o prazo desejado.
6. Para tirar o benefício: `eva_collaborator_benefit_set(..., false)` e desligar a cortesia.

Fica de fora (próximo passo): chamar `eva_collaborator_benefit_claim` no fim do cadastro
(`eva-patient-self-registration-complete`, deploy de função só pelo workflow) e uma tela na Diretoria.

## 2. Teste diário da consulta por vídeo (VPS)

`scripts/eva-video-consult-probe.mjs`, disparado por `deploy/systemd/eva-video-probe.timer` (todo dia às 9h de Brasília).
Entra no portal com um paciente de TESTE, abre o pronto atendimento até a fila e confere a sala. Se falhar, grava
`/var/lib/eva-monitor/video-consult-probe.json` e avisa uma vez por dia (e quando voltar) pela URL em
`EVA_PROBE_ALERT_URL`. Sem paciente de teste configurado, sai com código 3 e não alerta.

Para ligar (dono, uma vez):

1. Criar um paciente de teste com cortesia ativa (o dono cria; a Eva não cria conta nem PIN).
2. Gravar `/etc/eva/video-probe.env` (modo 0600, fora do repositório) com `EVA_PROBE_CPF`, `EVA_PROBE_PIN` e, se quiser o aviso, `EVA_PROBE_ALERT_URL`.
3. Instalar: copiar os dois arquivos de `deploy/systemd/` para `/etc/systemd/system/`, `systemctl daemon-reload` e `systemctl enable --now eva-video-probe.timer`.
4. Rodar uma vez à mão (`systemctl start eva-video-probe.service`) e ajustar os textos de botão do passo "fila"/"sala" se o portal usar outras palavras.

O teste **não fala com médico**: ele para na fila/sala. Confirme com a LSX se abrir a fila de teste gera atendimento cobrado.
