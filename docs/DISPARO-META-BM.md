# Disparo WhatsApp oficial: EVA → Messaging Million → Meta

Revisão de 07/12/2026 sobre `feat/eva-disparo-bm-oficial`, commit
`82852f166502da4fe996fd6c4c45a49187c677d7`. Correções preparadas em
`fix/eva-bm-piloto-20261207`. Veja [a revisão e o roteiro do piloto](REVISAO-PILOTO-20261207.md).

## Situação

O Messaging Million recebe mensagens, persiste a fila e envia pela WhatsApp Cloud API.
A EVA administra campanhas, contatos, templates e controles por empresa. O canal oficial
nasce desligado e depende de Supabase próprio, permissões e configuração Meta.

**A integração completa da EVA ainda não está liberada para produção.** Dois impedimentos
foram confirmados: a autorização receptiva ainda aceita somente `uazapi`; a reserva diária
da campanha ainda precisa ser idempotente por contato para recuperar falhas entre aceite
do Messaging Million e gravação do recibo na EVA. O primeiro teste deve usar diretamente
o Messaging Million, com um destinatário autorizado e orçamento de piloto habilitado.

As correções e os arquivos de infraestrutura não publicam serviços, não aplicam migrations,
não ligam flags e não enviam mensagens.

## Fluxo

1. A EVA valida empresa, usuário, consentimento, supressões, autorização, janela de envio,
   frequência por contato e meta diária. No canal oficial, escolhe número e template.
2. `POST /v1/messages` recebe remetente, template, destinatário e prazo. Mensagem e outbox
   são gravadas na mesma transação no PostgreSQL do Messaging Million.
3. A SQS transporta o identificador; o worker lê a mensagem persistida, valida piloto,
   velocidade, habilitação do remetente/BM e capacidade configurada da BM.
4. O gateway chama `/{phone_number_id}/messages`. Aceite não comprova entrega.
5. O webhook fornece os estados posteriores. Na integração completa, a EVA valida e
   encaminha o corpo original e a assinatura ao Messaging Million.
6. A reconciliação consulta recibos pendentes inclusive de campanhas encerradas ou pausadas,
   fora da janela de novos envios.

No piloto direto, o webhook HTTPS aponta para `/webhooks/whatsapp` do MM. Depois de validar
a EVA, seu endpoint poderá receber e encaminhar eventos. Essa troca exige teste de assinatura
e entrega; configurar uma URL não substitui a assinatura da conta WhatsApp pelo app Meta.

## Contratos importantes

| Tema                  | Contrato                                                                                                                                                                                                      |
| --------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Canal                 | `blast_campaigns.channel` continua legado, incluindo `whatsapp`. O novo seletor é `dispatch_channel`: `uazapi` ou `meta_official`. As RPCs o expõem como `channel` no JSON esperado pelo cliente.             |
| Credenciais de saída  | `META_BM_TOKENS` mapeia chave lógica da BM para token. A EVA guarda `bm_key` e consulta templates pelo MM nesse fluxo.                                                                                        |
| Respostas             | A resposta automática ainda depende do caminho legado `WHATSAPP_CLOUD_ACCESS_TOKEN` e da autorização receptiva. Saída por várias BMs não prova funcionamento das respostas de todas elas.                     |
| Cota BM               | O contador local usa destinatários únicos em 24h móveis por `bm_key`. Configurar conforme o limite real do portfólio. Outros sistemas no mesmo portfólio também consomem capacidade Meta.                     |
| Idempotência          | Mesma campanha/destinatário e conteúdo devolvem o registro existente. Conteúdo diferente retorna HTTP `409`, `IDEMPOTENCY_CONFLICT`; validação comum permanece HTTP `400`.                                    |
| Prazo                 | A EVA calcula 20h de Brasília. O prazo faz parte do conteúdo idempotente; uma repetição em outro dia pode conflitar. HTTP `409` preserva estado ambíguo e não autoriza novo envio.                            |
| Adiamento             | `MessageStore.defer` devolve a tentativa e reabre o mesmo número na outbox, invalidando a concessão anterior. Um publicador atrasado não finaliza a nova reserva.                                             |
| Remetente             | A seleção determinística permanece estável enquanto não mudar a configuração de remetentes. Não alterar essa configuração durante recuperação ambígua.                                                        |
| Webhook indisponível  | Com MM configurado, falha de encaminhamento retorna HTTP `503` para permitir retry Meta. Sem configuração MM, preserva-se o webhook legado.                                                                   |
| Reconciliação         | Lotes de 200 usam `official_checked_at` separado do status. Lookup válido avança a conferência de todos os IDs consultados, inclusive ausentes, sem inventar estados. Lookup indisponível não avança a marca. |
| Frequência por pessoa | `eva_blast_official_record_queued` registra aceite e consumo na mesma transação, com claim válido; repetir o recibo não duplica consumo. Isso não corrige a reserva diária agregada da campanha.              |

O limite Meta vale por portfólio, para destinatários únicos fora da janela de atendimento,
em 24 horas móveis. A promessa de 2 mil não foi conferida nesta revisão.
Fonte: [Messaging Limits](https://developers.facebook.com/documentation/business-messaging/whatsapp/messaging-limits).

## API do Messaging Million

Os endpoints abaixo exigem `X-API-Key` válido.

| Endpoint                               | Finalidade                                                   |
| -------------------------------------- | ------------------------------------------------------------ |
| `POST /v1/messages`                    | Enfileirar; `senderId` pode selecionar um número cadastrado. |
| `POST /v1/messages/lookup`             | Consultar até 500 UUIDs.                                     |
| `PUT /v1/meta/accounts/{bmKey}`        | Cadastrar nome, `dailyLimit` e habilitação da BM.            |
| `GET /v1/meta/accounts`                | Consultar cadastro, consumo local e presença de token.       |
| `PUT /v1/meta/senders/{phoneNumberId}` | Associar BM, WABA, telefone, velocidade e caminho da API.    |
| `GET /v1/meta/senders`                 | Consultar remetentes.                                        |
| `GET /v1/meta/senders/{id}/templates`  | Consultar templates com o token da BM.                       |

Sem `senderId`, permanece o remetente padrão de `META_PHONE_NUMBER_ID` e `META_ACCESS_TOKEN`,
útil para o primeiro teste. Configurar a UI não cadastra automaticamente o número e a BM no MM.

## Piloto direto

Use `homologacao/compose.aws-piloto.yaml` e `homologacao/.env.aws-piloto.example` como pacote
independente. O arranque é mock, sem workers e envio real. Mock e Meta têm bancos/volumes distintos.

Antes de um teste Meta autorizado, preparar:

- Domínio HTTPS próprio, imagem revisada, senha nova do banco e `APP_API_KEY` de pelo menos 32 caracteres.
- `MESSAGING_MODE=meta`, `QUEUE_MODE=sqs`, região e URL de SQS Standard dedicada,
  `LIVE_SEND_ENABLED=true` e ativação explícita dos workers.
- Versão Graph suportada pelo app, `META_PHONE_NUMBER_ID`, token, app secret e verify token.
  Para várias BMs, configurar os mapas aplicáveis.
- `META_PILOT_ENABLED=true`, `META_PILOT_CAMPAIGN_ID`, `META_PILOT_RECIPIENTS`,
  `META_PILOT_TEMPLATE_NAME` e `META_PILOT_TEMPLATE_LANGUAGE`.
- Um destinatário interno autorizado para o primeiro teste. O Compose fixa um worker,
  uma mensagem por segundo, uma tentativa e orçamento persistente de dez requests.

O orçamento do piloto não representa a cota comercial Meta. Não há autorização de campanha
em massa implícita no teste técnico. Tokens reais ficam no ambiente do servidor, nunca no GitHub.

## Preparação futura da EVA

Validar primeiro um Supabase próprio. A cópia contém configuração e migrations históricas
de outra instalação; não executar deploys ou seeders históricos contra esses projetos.
As chaves públicas `VITE_SUPABASE_*` entram no build. Variáveis de runtime não trocam
o projeto de uma imagem já compilada.

A integração usa `MESSAGING_MILLION_URL` por HTTPS, `MESSAGING_MILLION_API_KEY` igual à chave
do backend e os segredos Meta aplicáveis ao webhook. O número deve pertencer à empresa,
ter finalidade `disparo`, BM e templates aprovados. As flags `eva.disparo_oficial` e
`eva.whatsapp_cloud` permanecem desligadas até homologação.

`WHATSAPP_OFFICIAL_RECONCILIATION_ENABLED=true` permite ao scheduler conferir recibos com
`reconcile_only=true` quando os envios estão desligados; o padrão continua `false`.
Conferência de recibos não remove autorizações exigidas para campanhas/respostas.

As novas RPCs têm `search_path` explícito e grants restritos. Registro de aceite e leitura
de configuração do processador são exclusivos de `service_role`; as RPCs de tela preservam
verificações de dono, empresa e capabilities. A revisão humana de isolamento/permissões
prevista no `AGENTS.md` da EVA continua necessária antes da aplicação externa.

## Pendências

1. **Reserva diária por contato:** persistir intenção e reserva antes do POST; reutilizá-las
   após timeout/falha local, sem consumir outra unidade ou devolver uma aceitação ambígua.
   Testar meta 1, queda após aceite, mudança de dia e concorrência.
2. **Resposta oficial:** o helper receptivo exige UAZAPI e mantém `reply_scope_missing`.
   Validar provider, credenciais, ownership, tenant e effects antes de estendê-lo a Meta.
3. **Instalação própria:** schema, Auth, empresa, dono, agentes e dados mínimos reproduzíveis;
   executar pgTAP e testar UI/Edges no projeto isolado.
4. **Migrations:** a migration inicial de BM altera três funções por correspondência de texto;
   testar com as definições reais da base nova antes de aplicar.
5. **Homologação externa:** SQS, boot, HTTPS, assinatura/subscrição de webhook, entrega autorizada
   e confirmação real. UI completa somente após resolver os itens anteriores.

Evidências e limites dos testes: [relatório da revisão](REVISAO-PILOTO-20261207.md).
