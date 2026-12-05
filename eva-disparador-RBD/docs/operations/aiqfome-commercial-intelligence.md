# Aiqfome — inteligência comercial observacional

Estado desta entrega: `PRODUCTION_DEPLOYED_LOCKED`.

Em 09/09/2026, a reconciliação remota confirmou as migrations
`20260908161627`, `20260908161632` e `20260908161635`, além das Functions
`aiqfome-catalog-sync`, `aiqfome-base-enrichment` e
`aiqfome-integration-status`. O catálogo ainda não possui execuções, cidades,
estabelecimentos, observações ou versões de enriquecimento. Não há cron
instalado, coleta observada, escrita de CRM ou outreach.

## Reconciliação remota atual — 02/10/2026

Leitura agregada e sem alterações no projeto Supabase `cuzhggjtfamlhdvbzafj`:

- as três migrations Aiqfome continuam aplicadas e as três Functions estão
  `ACTIVE`, versão 4;
- `aiqfome_catalog_runs`, cidades, lojas, observações, recibos, referências de
  base, versões de enriquecimento e revisões abertas continuam em zero;
- `public.crm_leads` tem 17 registros no total; a busca agregada por origem,
  identidade externa ou atribuição Aiqfome encontrou zero. Esses 17 registros
  não podem ser atribuídos ao Aiqfome;
- `cron.job` não existe neste projeto. A consulta ao serviço de logs falhou com
  erro do backend, então não foi possível usar logs para medir chamadas nas
  últimas 24 horas.

**Veredito:** os endpoints estão implantados, mas a coleta não está funcionando
como ingestão de dados: nenhum catálogo foi carregado e nenhum lead Aiqfome foi
criado. O worker independente segue sem evidência de instalação/execução neste
ambiente. Também não há base observada contra a qual comprovar cobertura total.
Não foi feita chamada ao site Aiqfome nem houve gravação remota nesta
reconciliação.

## Recuperação do runtime que estava no VPS

O VPS retirado era o nó privado de LLM `vmi3529525`, não um host dedicado do
Aiqfome. O registro de retirada diz que coletores Aiqfome antigos usavam o
helper privado desse nó, mas não comprova que havia jobs ativos. A inspeção
registrada não encontrou cron, unidades systemd ou processos dos dois
coletores examinados; ela também não cobre todos os usuários ou serviços
privilegiados. Consulte
[`EVA-LLM-VPS-RETIREMENT-20260930.md`](../releases/EVA-LLM-VPS-RETIREMENT-20260930.md).

Há uma cópia Git do substituto atual: worker Python, testes, política e
templates systemd foram integrados pelo PR #354 e estão no `origin/main`
disponível neste checkout. Os arquivos principais são
[`nightly-catalog-worker.py`](../../scripts/aiqfome/nightly-catalog-worker.py),
[`nightly-README.md`](../../scripts/aiqfome/nightly-README.md) e os templates
`.service`/`.timer` na mesma pasta. Esse código lê metadados públicos de
cidades e estabelecimentos; **não importa contatos nem lê ou cria leads**.
Ele não depende do VPS de LLM, mas também não há evidência de que tenha sido
instalado em qualquer host.

A API privada de dados de leads também tem código versionado em
`deploy/infrastructure/llm-node/lead-data-api/`, mas não está pronta para
servir uma fonte real: começa em `OFF`, o modo PostgreSQL falha fechado, o
adaptador é apenas um contrato e o mapeamento de schema continua
`DISCOVERY_REQUIRED`. Recriar essa API como serviço não recriaria a conexão
com a base nem recuperaria os dados que existiam exclusivamente no VPS.

Para reconstruir o coletor atual em outro host, primeiro procure backups
autorizados dos índices, snapshots e recibos antigos. Não reutilize diretamente
`jobs.sqlite3` ou `identity.json` dos coletores anteriores; o worker atual os
rejeita. Um export imutável e aprovado de URLs pode inicializar um estado novo
com `init --full-catalog --seed`; sem export, a fila deve começar vazia e descobrir o catálogo
gradualmente. A instalação do timer só vem depois da confirmação da origem e
dos limites, configuração dos segredos fora do Git, canário limitado a duas
cidades e vinte lojas por cidade, revisão humana dos recibos e decisão
operacional para o novo host. Sem backup, o Git recupera o código, não os bytes
dos snapshots nem o progresso local perdido.

## Preparação local da conexão com a EVA

A ponte foi preparada sem ativar tráfego:

- o worker aceita entrega de produção somente ao host do projeto Supabase da
  EVA e exige URL/path canônicos, segredo de 32–4096 bytes sem espaços nas
  extremidades e ACK separado;
- execução da fonte pela CLI agora exige a ponte da EVA ativa também, então
  não inicia coleta que fique apenas em uma outbox local;
- o escopo inicial é canário e o limite é aplicado no worker: até duas cidades
  e vinte lojas por cidade. A promoção para o catálogo completo exige
  `--full-catalog` e um ACK adicional. O limite canário é cumulativo entre
  execuções, usando os recursos persistidos no SQLite;
- o template systemd usa conta dedicada, diretório de estado restrito e
  isolamento do filesystem. `nightly.env.example` aponta para a Function da
  EVA, mas mantém ACKs e segredo vazios.
- os workflows locais preparados são `Package EVA Aiqfome host release` e o
  manifesto `aiqfome_catalog_status_20261003` do deploy de produção. O primeiro
  só empacota um SHA de `main`; o segundo altera apenas a Function de status e
  abre a ingestão somente com confirmação explícita. Consulte o
  [handoff de implantação](aiqfome-deployment-handoff.md) para sequência,
  campos e pré-requisitos do host.

A Function de status agora valida o segredo pela mesma faixa de 32–4096 bytes
em UTF-8 do handler. `collectionWorkerState` continua `NOT_OBSERVED`: a EVA não
recebe heartbeat do processo local, então endpoint configurado não prova que
um worker esteja instalado ou rodando.

Esses são artefatos locais. Não houve deploy de Function, configuração de
segredo/ACK, instalação do serviço/timer ou leitura do site nesta alteração.
O procedimento ainda precisa de host e política de backup/retenção aprovados.
O código continua observando catálogo público e não importa nem cria leads.

## O que o catálogo registra

- cidade publicada, chave de fonte e URL pública;
- estabelecimento publicado, URL e identificador de fonte;
- cada estado `OPEN`, `CLOSED` ou `UNKNOWN` como observação imutável com `observed_at`;
- recibo de execução e falha classificada.

Essas tabelas vivem no schema `private`. Não são leads, clientes, pacientes, destinatários de campanha nem autorização de contato. O único caminho de escrita futuro é o RPC de serviço estritamente allowlisted; o browser não tem acesso ao schema nem às tabelas.

## Gate para a primeira leitura contratualmente autorizada

Nenhuma pessoa deve ativar esta integração apenas configurando variáveis. Antes
da primeira leitura, a aprovação operacional precisa registrar:

1. a referência do contrato/autorização do fornecedor no cofre documental,
   com identidade do fornecedor, finalidade, campos permitidos, retenção,
   cadência e responsável;
2. decisão operacional sobre URL avaliada, data, limite de lote e retenção;
3. aprovação explícita de deploy da migration e da Function;
4. segredo interno de chamada configurado fora do repositório;
5. canário com no máximo duas cidades e vinte lojas por cidade, seguido de
   recibo de execução e revisão humana.

`AIQFOME_CATALOG_SYNC_ENABLED=true` e `AIQFOME_CATALOG_SYNC_ACK=CLINIC_FINALIZED` são somente uma segunda trava técnica. Sem o recibo governado acima, permanecem insuficientes para ativação.

O registro externo inicial de proveniência e limites está em
[`docs/eden/evidence/external-sources/AIQFOME-TERMS-OBSERVATION-20260906.md`](../eden/evidence/external-sources/AIQFOME-TERMS-OBSERVATION-20260906.md).
Ele deve ser complementado pela referência contratual no cofre antes do
canário; o documento original não deve ser versionado no Git.

## Limites e falhas

A Function usa redirecionamento manual, aceita apenas HTTPS em `aiqfome.com`, não aceita porta ou credenciais, limita a resposta e falha se não conseguir interpretar ao menos uma loja. O lote é propositalmente curto para caber em uma execução de Edge Function; expansão para o catálogo completo requer uma continuação baseada em fila, cursor e novo desenho aprovado — não aumentar os limites atuais.
