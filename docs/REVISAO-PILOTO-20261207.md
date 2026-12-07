# Revisão da branch e preparação do piloto AWS/Meta

Data: 07/12/2026. Repositório: `viniciusnb27-hub/messaging-million`.

## Resultado

Revisado o [PR #1](https://github.com/viniciusnb27-hub/messaging-million/pull/1),
branch `feat/eva-disparo-bm-oficial`, commit `82852f166502da4fe996fd6c4c45a49187c677d7`.
Correções e configuração do piloto: `fix/eva-bm-piloto-20261207`.

**É possível preparar o piloto direto do Messaging Million. A integração completa da EVA
ainda tem bloqueios e não deve ser ligada em produção.**

Esta revisão não criou recursos AWS, Supabase ou Meta, não aplicou migrations externas,
não enviou mensagens, não habilitou flags e não mesclou o PR. Nenhum repositório ou ambiente
original da Yatta foi alterado.

## Achados

| Achado                                                | Efeito                                                               | Tratamento                                                                                |
| ----------------------------------------------------- | -------------------------------------------------------------------- | ----------------------------------------------------------------------------------------- |
| Outbox com tentativa incompatível após adiamento      | Mensagem podia ficar sem republicação até expirar.                   | Reabertura da mesma tentativa e invalidação da concessão anterior; testes com PostgreSQL. |
| Conflito idempotente era HTTP 400                     | Recuperação ambígua podia ser tratada como recusa definitiva.        | Exceção específica e HTTP 409; validação comum mantém 400.                                |
| Constraint reutilizava `channel` legado               | Dados `channel='whatsapp'` podiam impedir migration/inserts.         | Coluna aditiva `dispatch_channel`.                                                        |
| Reconciliação exigia campanha ativa e janela de envio | Campanhas concluídas ficavam sem correção de FAILED/EXPIRED/UNKNOWN. | Conferência global, marca temporal própria e scheduler somente para recibos.              |
| Falha de encaminhamento do webhook respondia 200      | Meta encerrava retry de evento não recebido pelo MM.                 | HTTP 503 em falha da integração configurada, mantendo corpo e HMAC.                       |
| Aceite oficial não registrava frequência por pessoa   | Controle local de frequência incompleto.                             | Aceite/consumo transacionais com claim e repetição idempotente.                           |
| Prévia exigia chips/texto legados                     | Campanha oficial configurada era tratada como campanha por chip.     | Prévia por template/número/BM, preservando bloqueios comuns.                              |
| Componente de presets ausente                         | TypeScript/build da UI falhavam.                                     | Controle mínimo usando a Edge existente, escopo de usuário/empresa e datas validadas.     |

### Dois impedimentos restantes da EVA

**Reserva diária não idempotente.** A reserva recebe a campanha e incrementa um agregado.
Se o MM aceitar e a gravação do UUID local falhar, a cota fica consumida e o contato sem
recibo. Com meta 1, a própria cota impede recuperar o UUID; com cota maior, tentativas podem
contar a mesma mensagem novamente. Um timeout também pode devolver cota apesar de aceite.
A solução exige intenção/reserva persistente por contato, requisição estável e recuperação.
Essa alteração não foi implementada nesta revisão.

**Autorização receptiva incompatível.** O helper
`private.eva_receptive_text_continuous_activate_for_actor` exige provider `uazapi`.
O lançamento oficial continua bloqueado por `reply_scope_missing`. Não removemos a proteção.
O teste SQL cria somente um escopo sintético, desfeito por rollback, para exercitar os
demais contratos; isso não prova que a UI pode autorizar Meta. Respostas multi-BM precisam
de implementação/validação próprias.

Além disso, o Supabase ainda precisa ser preparado. Há mais de mil migrations e referências
históricas de implantação. Validar schema, tenant, Auth, dono e agentes em projeto próprio.
Os scripts e projetos originais não são instruções para o novo ambiente.

## Validação local

Testes com dados sintéticos, sem chamadas à Meta:

| Verificação                                                                         | Resultado                                                                                                                                             |
| ----------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------- |
| Reprodução do defeito original de adiamento                                         | Dois testes falharam como esperado antes da correção.                                                                                                 |
| `MessageStoreIntegrationTest` + `SenderRoutingIntegrationTest` após correção        | 33 passaram com PostgreSQL embarcado.                                                                                                                 |
| Contrato 409: HTTP, rollback, validação e remetente                                 | Seis testes focados passaram; sobrepõem parte dos 33 anteriores.                                                                                      |
| Adaptador, reconciliação, webhook, scheduler, Meta Cloud, cliente oficial e presets | 69 testes passaram em sete arquivos na rodada final; inclui 205 recibos, IDs ausentes, campanha encerrada, HTTP 503 e `reconcile_only`.               |
| TypeScript                                                                          | `tsc --noEmit` passou.                                                                                                                                |
| Build da UI                                                                         | `bun run build:linux` passou com Bun 1.3.14 e instalação limpa por `bun install --frozen-lockfile --ignore-scripts`; usou URL/chave fictícias locais. |
| Padrão EVA/formatação/diff                                                          | `padrao-eva-check`, Prettier e `git diff --check` passaram. ESLint sem erros; nove avisos `any` preexistentes no processador.                         |
| CloudFormation                                                                      | `cfn-lint` 1.61.0 aprovou o template em `us-east-2`.                                                                                                  |
| Compose                                                                             | Docker Compose 2.40.3 oficial, checksum conferido: `config --quiet` passou em mock, Meta e perfil EVA; domínio ausente foi rejeitado.                 |

O [CI original](https://github.com/viniciusnb27-hub/messaging-million/actions/runs/47622592633)
passou, mas não cobre esta correção. O workflow existente roda em PR, `main` ou acionamento
manual; uma branch isolada não implica execução automática desse CI.

Não executados: pgTAP com schema EVA completo, E2E, build/boot dos containers, cloud-init
na EC2, HTTPS real, SQS real, migration externa, envio Meta e confirmação real de entrega.
O lock do Bun foi validado. O lock pnpm apresentou divergência no modo frozen e não foi
regravado para evitar uma atualização ampla fora do escopo.

## Hospedagem proposta

| Componente                   | Local                         | Função                                                                  |
| ---------------------------- | ----------------------------- | ----------------------------------------------------------------------- |
| EC2 `t3a.medium`             | AWS Ohio (`us-east-2`)        | Java, PostgreSQL do MM e HTTPS.                                         |
| SQS Standard + DLQ dedicadas | Mesma região                  | Piloto real, separado do mock anterior.                                 |
| Supabase próprio             | Serviço separado              | Banco, Auth e Edge Functions da EVA.                                    |
| WhatsApp Cloud API           | Meta                          | Envio e eventos do número oficial.                                      |
| EVA opcional                 | EC2, inicialmente em loopback | UI após schema próprio e correções pendentes, sem scheduler no Compose. |

O PostgreSQL do MM não substitui o Supabase. A fila SQS criada anteriormente não é um
servidor de aplicação.

### Arquivos

- `infra/aws-pilot.yaml`: EC2, 30 GiB gp3 criptografado, Elastic IP, SSM, IMDSv2 e role
  com quatro operações SQS sobre um ARN específico.
- `infra/sqs.yaml`: template existente para criar fila e DLQ novas.
- `homologacao/compose.aws-piloto.yaml`: imagens pré-construídas/revisadas, banco sem
  porta pública, Java em loopback, Caddy público e logs limitados.
- `homologacao/Caddyfile.aws-piloto`: HTTPS do backend; API autenticada e webhook
  validado pelo Java; endpoints administrativos bloqueados externamente.
- `homologacao/.env.aws-piloto.example`: campos vazios para segredos/destinos; mock,
  workers e envios desligados por padrão.

O UserData instala Docker e diretórios. **Compose v2 ainda deve ser instalado separadamente.**
Não baixa imagens nem inicia a aplicação. Verificar checksum e `docker compose version`.
Fonte: [instalação oficial do Compose](https://docs.docker.com/compose/install/linux/).

Mock e Meta têm bancos/volumes explicitamente distintos, inclusive se `-p` for reutilizado.
Parar o mock antes de iniciar Meta porque compartilham portas. Não copiar volume/backlog mock.

É uma máquina de piloto sem alta disponibilidade. O banco usa disco local: backup e teste de
restauração precedem qualquer desmontagem, pois terminar a instância apaga o disco. Backups
automatizados e alertas permanecem necessários antes de produção. CPU em modo `standard`
pode reduzir desempenho ao esgotar créditos; não foi feito teste de capacidade para campanhas.
O SDK usa a role EC2, sem chaves estáticas AWS nos containers.

## Custo de referência

Ohio, Linux sob demanda, 730h/mês, consulta em 07/12/2026:

| Item             | Cálculo          |        Mensal |
| ---------------- | ---------------- | ------------: |
| EC2 `t3a.medium` | 730 × US$ 0,0376 |     US$ 27,45 |
| gp3 de 30 GiB    | 30 × US$ 0,08    |      US$ 2,40 |
| Um IPv4 público  | 730 × US$ 0,005  |      US$ 3,65 |
| **Base**         |                  | **US$ 33,50** |

EC2/EBS: [catálogo público oficial de Ohio](https://pricing.us-east-1.amazonaws.com/offers/v1.0/aws/AmazonEC2/current/us-east-2/index.csv),
itens com vigência `2026-12-01`, SKUs `5KJU7G42EKAGH3H4` e `M6UGCCQ3CDJQAA37`.
IPv4: [AWS VPC Pricing](https://aws.amazon.com/vpc/pricing/).

Não inclui tráfego, snapshots, SQS, domínio, impostos, Supabase e mensagens Meta, nem deduz
créditos promocionais. Supabase tem plano gratuito para preparação e Pro a partir de US$ 25/mês;
verificar pausa por inatividade, backups e requisitos de produção: [preços oficiais](https://supabase.com/pricing).
Mensagens dependem de destino, categoria e tabela vigente; limite comercial da BM não é preço.

## Etapas de implantação

### 1. Conferir a Meta

1. Entrar no Facebook com o perfil que recebeu acesso à BM.
2. Abrir o [WhatsApp Manager](https://business.facebook.com/wa/manage/home/).
3. Selecionar portfólio e conta WhatsApp corretos.
4. Abrir **Ferramentas da conta → Números de telefone** e verificar status.
5. Abrir **Ferramentas da conta → Limites de mensagens** e verificar a capacidade real.

O número precisa estar registrado e `CONNECTED`; adicioná-lo à conta não garante registro
na API. Fonte: [Business phone numbers](https://developers.facebook.com/documentation/business-messaging/whatsapp/business-phone-numbers/phone-numbers).
O limite é por portfólio/24h móveis: [Messaging Limits](https://developers.facebook.com/documentation/business-messaging/whatsapp/messaging-limits).

Em seguida, conferir controle de ativos, app Meta, usuário de sistema, permissões da conta,
token do servidor, WABA ID, Phone Number ID, template aprovado e cobrança aplicável.
Fonte: [Access tokens](https://developers.facebook.com/documentation/business-messaging/whatsapp/access-tokens).
Ocultar tokens, códigos e PIN em capturas. IDs identificam ativos e não substituem segredos.

### 2. Preparar a AWS

Conferir o perfil local existente, região, VPC e subnet pública com rota para Internet Gateway
e DNS. Confirmar domínio próprio e custo antes de criar a EC2. Criar fila Meta com nome novo
usando `infra/sqs.yaml`; conferir ARN, URL, atributos e ausência de tráfego anterior.

Preparar change set de `infra/aws-pilot.yaml` com `VpcId`, `PublicSubnetId` e o ARN exato da
nova fila. Executar criação após confirmação do responsável. O template não cria/corrige rotas;
subnet sem Internet Gateway impede downloads e SSM. Não reutilizar a fila mock de homologação.

### 3. Instalar sem envios

Construir imagem Java do commit revisado; selecionar PostgreSQL 16 e Caddy 2 por versão/digest;
transferir/publicar em registry autorizado. A EC2 não compila imagens. Instalar Compose v2,
copiar arquivos e preencher ambiente com novos segredos. Apontar domínio ao Elastic IP.

Na pasta `homologacao`, com o arquivo de ambiente preenchido localmente:

```sh
docker compose --env-file .env.aws-piloto -f compose.aws-piloto.yaml config --quiet
```

O `--quiet` evita imprimir segredos interpolados. Iniciar em mock, com workers desligados.
Conferir saúde pelo loopback, persistência/reinício, HTTPS e autenticação.

### 4. Piloto Meta autorizado

Configurar os campos de piloto, um destinatário interno autorizado, webhook e assinatura
do app à WABA. Validar challenge GET e HMAC POST.
Fonte: [Create a webhook endpoint](https://developers.facebook.com/documentation/business-messaging/whatsapp/webhooks/create-webhook-endpoint).

Parar mock e iniciar Meta em seu próprio volume/fila, com liberação explícita de envio/workers.
O Compose mantém piloto ligado, um worker, uma mensagem/s, uma tentativa e dez requests no
máximo. Conferir UUID, ID do provedor, webhook e `DELIVERED`/`READ`. HTTP 202/`ACCEPTED`
não comprova entrega. `UNKNOWN` exige investigação antes de repetir com chave diferente.

### 5. EVA completa

Resolver reserva diária e resposta oficial, preparar Supabase, executar migrations/pgTAP
isolados, revisar tenant/permissões e testar UI → MM → Meta → webhook → UI. Compilar a EVA
para esse projeto, configurar hostname separado, validar respostas e então avaliar flags/volume.

Esta branch é um pacote de revisão e preparação do piloto; não comprova implantação,
entrega Meta ou limite comercial da BM.
