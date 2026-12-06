# Messaging Million

**Pacote de fontes consolidado em 04/12/2026:** base 0.1.0 + hotfix SQL e teste de carga + piloto Meta direto + piloto RCS Twilio. As atualizações já estão aplicadas; não execute os antigos instaladores de patches sobre esta pasta.

- Para publicar o código: [GITHUB.md](GITHUB.md).
- Para executar SQS + mock e depois o piloto WhatsApp direto com a Meta: [homologacao/README.md](homologacao/README.md).
- Para o piloto RCS, em ambiente separado: [homologacao/RCS.md](homologacao/RCS.md).
- Para saber o que foi conferido neste pacote e o que falta validar: [docs/CONSOLIDACAO.md](docs/CONSOLIDACAO.md).

Este backend não depende de 360dialog. O disparo da Eva pelas contas BM da Meta (vários números e tokens, teto diário por BM) está descrito em [docs/DISPARO-META-BM.md](docs/DISPARO-META-BM.md), ainda em homologação. O novo fluxo de telemedicina não foi implementado.

Base independente em **Java 21 + Spring Boot + PostgreSQL + SQS**, com meta de capacidade de **1.000.000 de mensagens por dia**. Inspira-se nos padrões de outbox, identidade da mensagem, retentativas e contingência discutidos para `queue_messages_v2`. Não contém código dos repositórios da Assurant.

**O modo padrão é simulado.** Não envia mensagens reais, não coleta contatos e não cria recursos na AWS. Há adaptadores implementados para SQS e API oficial da Meta. A entrega real depende da conta, da capacidade liberada pelo provedor e da confirmação pelos webhooks.

## Capacidade e critério de aceite

| Janela de processamento | Média mínima, sem margem |
| --- | ---: |
| 24 horas | 11,58 mensagens/s |
| 12 horas | 23,15 mensagens/s |
| 8 horas | 34,73 mensagens/s |

A configuração inicial usa **50 submissões/s compartilhadas entre todas as instâncias com o mesmo `RATE_SCOPE`**, 8 consumidores por instância e até 16 publicações SQS simultâneas. A 50/s, um milhão de submissões requer, teoricamente, 5h33min20s, sem falhas ou pausas. O teste local não certifica esse resultado em produção.

O teste de capacidade percorre PostgreSQL, outbox, fila local, consumidores, limitação global e confirmação simulada. Não usa SQS/Meta reais. Resultados, quando executados, ficam em `reports/capacity-local.json`. Validar 24 horas contínuas, latências reais, indisponibilidade, custos e capacidade externa é uma etapa de homologação adicional.

## Executar localmente

Com Docker e Docker Compose:

```bash
docker compose up --build
```

Os serviços são expostos apenas em `127.0.0.1`. A fila local é volátil e serve para desenvolvimento: reiniciar o processo pode perder itens já publicados nessa fila. O banco permanece no volume Docker. **Use SQS para transporte durável e para execução em múltiplas instâncias.**

Com JDK 21 e Maven 3.9+, usando um PostgreSQL disponível:

```bash
mvn clean verify
mvn spring-boot:run
```

Este pacote contém o código-fonte. Depois de `mvn clean verify`, o JAR atualizado será gerado em `target/messaging-million-0.1.0.jar`. Com Java 21 e PostgreSQL configurado, execute `java -jar target/messaging-million-0.1.0.jar` usando as mesmas variáveis de ambiente. O JAR antigo de `dist/` não faz parte desta distribuição.

Os testes de persistência iniciam PostgreSQL embarcado e exigem um usuário não-root. Não exigem uma conta AWS ou credenciais Meta. No Windows, executar os testes de PostgreSQL embarcado por WSL/Linux ou adaptar para PostgreSQL de teste disponível.

Exemplo de criação de uma mensagem **apenas no modo mock**:

```bash
curl -H 'X-API-Key: local-development-key-change-before-deploy' \
     -H 'Content-Type: application/json' \
     --data-binary @examples/campaign.json \
     http://localhost:8080/v1/messages
```

O número do exemplo é fictício e não deve ser usado no modo real. Substitua campanha, template, destinatários e expiração antes de qualquer operação real. O link da campanha deve fazer parte do template aprovado ou de seus componentes; a API recebe o objeto `template` completo.

## API HTTP

| Endpoint | Função |
| --- | --- |
| `POST /v1/messages` | Grava até 500 destinatários por chamada, com outbox na mesma transação |
| `GET /v1/messages/{id}` | Consulta estado, tentativas, ID externo e expiração |
| `GET /v1/campaigns/{campaignId}/stats` | Contadores de estado da campanha |
| `GET /v1/runtime` | Modo, transporte, taxa e quantidade de workers |
| `GET /actuator/health` | Saúde básica sem dados internos |
| `GET /actuator/prometheus` | Métricas protegidas por chave |
| `GET /webhooks/whatsapp` | Verificação do endpoint pela Meta |
| `POST /webhooks/whatsapp` | Eventos autenticados por HMAC-SHA256 |

Os endpoints administrativos exigem `X-API-Key`. Em produção, coloque TLS, autenticação corporativa e controle de acesso no ingress. O corpo das requisições é limitado a 1 MiB, inclusive quando enviado em chunks. Telefones e tokens não são registrados nos logs da aplicação.

`campaignId + recipient` é a chave única de negócio: há uma mensagem por destinatário por campanha. Uma repetição idêntica retorna os mesmos IDs. Conteúdo, referência de autorização ou expiração diferentes para a mesma chave são rejeitados e revertem o lote. Para outra etapa de contato, use outro `campaignId`. A aplicação valida sintaxe internacional, não comprova titularidade ou existência do WhatsApp.

## Fluxo e garantias

1. API grava `messages` e `message_outbox` atomicamente.
2. Publicadores reservam pendências com `FOR UPDATE SKIP LOCKED` e token de lease; publicam somente o UUID na fila.
3. Consumidores reservam uma posição no limitador global do PostgreSQL e obtêm exclusividade por mensagem antes da chamada externa.
4. A resposta é persistida antes do ACK. Reentregas da fila não repetem um envio já aceito ou em processamento.
5. Webhooks autenticados registram entrega/leitura/falha, tolerando duplicatas e chegada fora de ordem.

Estados: `PENDING`, `SUBMITTING`, `RETRY`, `ACCEPTED`, `SENT`, `DELIVERED`, `READ`, `FAILED`, `UNKNOWN`, `EXPIRED`.

**Não há promessa de exactly-once na chamada HTTP externa.** Timeout, desconexão, HTTP 408/5xx ou sucesso sem ID podem ocorrer após aceite pelo provedor. Esses resultados ficam em `UNKNOWN`, sem reenvio automático. Um processo que caia durante `SUBMITTING` também deixa `UNKNOWN` após o lease. A reconciliação usa evidência do provedor/webhooks; a base não oferece um botão de reenvio cego.

Rejeições transitórias explícitas recebem backoff com jitter, respeitando `Retry-After` e teto de tentativas. Falhas permanentes não são repetidas. Expiração impede novas tentativas; um envio já aceito depende também do TTL suportado/configurado no provedor. `ACCEPTED` nunca significa `DELIVERED`.

## SQS e produção

`infra/sqs.yaml` contém somente a fila Standard e sua DLQ, com criptografia gerenciada, visibilidade de 120s e redrive após 5 recebimentos. O provisionamento é separado da execução local; este pacote não cria recursos sozinho. A role da aplicação precisa de `sqs:SendMessage`, `sqs:ReceiveMessage`, `sqs:DeleteMessage` e `sqs:ChangeMessageVisibility` na fila. O SDK usa a cadeia padrão de credenciais; prefira IAM role ao invés de chaves no código.

Configuração mínima de produção:

| Variável | Valor/uso |
| --- | --- |
| `MESSAGING_MODE` | `meta` |
| `LIVE_SEND_ENABLED` | `true`, necessário para habilitar chamadas reais |
| `QUEUE_MODE` | `sqs` |
| `SQS_QUEUE_URL` / `AWS_REGION` | Fila e região da sua conta |
| `DATABASE_URL`, `DATABASE_USER`, `DATABASE_PASSWORD` | PostgreSQL protegido, TLS conforme ambiente |
| `APP_API_KEY` | Segredo próprio com pelo menos 32 caracteres |
| `META_API_VERSION` | Versão explicitamente habilitada e homologada na sua conta |
| `META_PHONE_NUMBER_ID`, `META_ACCESS_TOKEN` | Identidade do remetente e credencial da Meta |
| `META_MESSAGE_PATH` | `/marketing_messages` ou `/messages`, conforme integração habilitada |
| `META_APP_SECRET`, `META_VERIFY_TOKEN` | Assinatura e verificação dos webhooks |
| `RATE_SCOPE` | Mesma chave para todos os workers que compartilham uma cota |
| `MESSAGES_PER_SECOND` | Valor confirmado para a conta; padrão local 50 |
| `WORKER_COUNT` | 8 por instância inicialmente; medir latência e conexões antes de aumentar |
| `SERVER_ADDRESS` | `0.0.0.0` somente atrás de uma rede/ingress apropriados |

Todas as instâncias da mesma cota devem usar a mesma taxa, o mesmo escopo e o mesmo banco. A reserva global não substitui as quotas de destinatários da Meta. A conta, país, template e autorização do destinatário devem estar elegíveis antes da importação; `consentReference` registra uma referência operacional e não cria nem verifica consentimento.

Recebimentos da SQS, tentativas externas e tentativas de publicação são eventos diferentes. A DLQ não deve ser consumida com reenvio automático indiscriminado: investigar a causa e preservar o UUID original em qualquer redrive autorizado.

Dimensione a concorrência total pela latência medida: como aproximação inicial, `workers >= taxa desejada × latência em segundos`, acrescentando margem. Por exemplo, chamadas de 1 segundo a 50/s precisam de pelo menos 50 workers no conjunto de instâncias. Os 8 workers locais e a taxa configurada não garantem essa vazão contra uma API com latência real. O SDK SQS usa timeout de 25s por tentativa e 45s por operação.

## Teste de capacidade

```bash
mvn -Dtest=PipelineCapacityTest -Dcapacity=true \
    -Dcapacity.messages=5000 -Dcapacity.rate=50 test
```

Esse comando não chama a Meta. O teste é opt-in para não acrescentar minutos a cada build. Para um ensaio local de um milhão de mensagens a 50/s, use `-Dcapacity.messages=1000000 -Dcapacity.timeoutSeconds=25000`; reserve mais de 5h33min, além da inserção. O timeout padrão é 300 segundos. Para homologação, adapte o ensaio para banco e infraestrutura equivalentes à produção; o PostgreSQL temporário local não substitui uma execução de longa duração com os serviços reais.

## Operação e limites desta entrega

- O repositório inclui uma API e workers, sem interface gráfica, cadastro automático de contas ou captação de contatos.
- Adaptadores externos foram testados com mocks/servidor HTTP local; a integração com uma conta real ainda precisa de homologação.
- Não foi realizado ensaio contínuo de 24h. A projeção de vazão no relatório é aritmética, não um SLA.
- A ingestão é paginada em lotes de até 500. Não carregue um milhão de objetos em uma requisição.
- A 1 milhão/dia, há aproximadamente 30 milhões de mensagens/mês, além de outbox e webhooks. Defina retenção/arquivamento, backup e monitoramento de índices antes de manter esse volume recorrente.
- Monitore erros, idade do backlog, estados `UNKNOWN`, DLQ, latência de submissão e contadores de entrega. [docs/CONSOLIDACAO.md](docs/CONSOLIDACAO.md) descreve a conferência desta distribuição; as evidências dos pacotes anteriores estão em [docs/validacao-historica/](docs/validacao-historica/).

## Referências técnicas

- [Transactional outbox — AWS](https://docs.aws.amazon.com/prescriptive-guidance/latest/cloud-design-patterns/transactional-outbox.html)
- [SQS at-least-once delivery](https://docs.aws.amazon.com/AWSSimpleQueueService/latest/SQSDeveloperGuide/standard-queues-at-least-once-delivery.html)
- [WhatsApp Cloud API — início da integração direta](https://developers.facebook.com/documentation/business-messaging/whatsapp/get-started)
- [Política de mensagens WhatsApp](https://business.whatsapp.com/policy)
