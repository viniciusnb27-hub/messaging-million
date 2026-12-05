# EVA Lead Data API — Intelligence Node

Private semantic API used by the EVA Lead Data Gateway.

## Security invariants

- private bind only;
- HMAC SHA-256 request signature;
- timestamp plus nonce replay protection;
- bounded body and response;
- bounded replay cache and HTTP timeouts;
- EVA-side destination hostname allowlist (`LEAD_DATA_NODE_ALLOWED_HOSTS`);
- allowlisted semantic operations;
- no SQL endpoint and no browser access;
- no Supabase service-role key;
- `externalEffects=false` mandatory.

## Modes

```text
OFF      default; health 503 and query disabled
FIXTURE  contract smoke tests only
POSTGRES reads the Cofre read-only; ONLY the `contacts` operation is implemented
```

Never set `FIXTURE` as production truth.

## Expected path

```text
EVA Browser
-> /api/lead-data/v1/query on EVA
-> authenticated Lead Data Gateway
-> private network
-> POST /api/v1/query on this service
-> bounded adapter
-> read-only source clone
```

PostgreSQL mode remains fail-closed until the source clone, freshness,
read-only role, private network, prepared queries and query plans are all
validated. The service must never accept SQL text.

## POSTGRES mode (`contacts`, public of MEIs)

Implemented in `postgres-adapter.mjs` (fixed SQL, read-only transaction, 5 s statement timeout,
no data in logs). Other operations still answer `adapter_not_ready`.

- Source: `mega_data.public` (`receita_estabelecimentos`, `receita_simples`, `receita_empresas`,
  `receita_municipios`). Mapping in `SOURCE-SCHEMA-MAPPING.template.yaml`.
- Filters: UF, city, CNAE prefix (2 to 7 digits); always active (situação 02), MEI active in the
  Simples, valid mobile (55 + DDD + 9 + 8 digits).
- Pagination: keyset by CNPJ ranges, max 200 rows per call, time budget
  `LEAD_DATA_CONTACTS_BUDGET_MS` (default 5000); a partial page with a cursor is normal.
- Database user: `create-readonly-role.sql` (applied without a password on 03/11/2026; reads `receita_*` and `eva_base`). DSN only in `LEAD_DATA_SOURCE_DSN`.
- Install: `npm ci --omit=dev` in this folder (adds `pg`); the node must reach
  `yatta-cofre-postgres-1` on the Docker network `yatta-cofre_default` (the DB publishes no port).

## Base de Leads organizada (ficha única, WhatsApp validado, afinidade e fila diária)

Código: `base-leads.mjs` (fila, importador, painel, pesos), `whatsapp-check.mjs` e
`whatsapp-check-job.mjs` (job), esquema `create-base-schema.sql` e usuário `create-base-role.sql`
(esquema e usuário aplicados em 03/11/2026, sem senha; job desligado). A base fica no Cofre; o CRM só recebe quem responde.

- **Ficha única** por telefone e por CNPJ, com marcas: fonte, cidade/UF, CNAE, porte, abertura, sócios,
  `tem_ifood` (e a data da base do iFood), situação na Receita, `whatsapp_ativo` e a data da checagem,
  último contato, opt-out. A Receita é a fonte mais recente (a base do iFood tem cerca de 2 anos): situação,
  nome, cidade e atividade vêm dela; o iFood é só uma marca.
- **Faixas**: P1 iFood com CNPJ ativo na Receita e WhatsApp; P2 MEI com WhatsApp; P3 demais (iFood sem
  correspondência ativa cai para P3 e nem é checado).
- **Fila diária** (`contacts`): só WhatsApp confirmado há até 90 dias, sem opt-out, sem disparo nos últimos
  90 dias, P1 antes de P2, depois pela nota de afinidade do produto, alternando cidades; se o produto tem DDDs
  ou cidades alvo, só elas. Só produto de venda a distância (WhatsApp); porta a porta (PAP) vem depois.
- **Entrada e saída** da lista: opt-out, baixa na Receita (revisão a cada 90 dias) e número sem WhatsApp tiram
  o contato da fila (`saida_motivo`).
- **Afinidade**: nota 0-100 por contato e produto. MEI e B2B usam os pesos separados da seção 3 de
  `afinidade-mobimedical.md`: CNAE, tempo, iFood, e-mail e região; B2B também porte e sócios. A ficha
  guarda apenas `email_valido` (booleano), nunca o endereço. Regiões com alvo ativo recebem o peso cheio,
  capitais/regiões metropolitanas do piloto 60%, e as demais regiões 25%. Os pesos são editáveis no cartão.
  A nota é calculada em lotes pequenos, só fora do pico (`LEAD_BASE_OFF_PEAK`), nunca a base inteira de uma vez.
- **Operações do nó** (HMAC): `contacts`, `base.stats`, `base.regions`, `base.config`, `base.config_save`,
  `base.import`, `base.offered`. Só `contacts` devolve telefone, e só para o servidor da Eva.

### Como ligar o job de validação de WhatsApp (desligado por padrão)

Antes de qualquer operação, a simulação local valida apenas o formato da configuração de chips. Ela não
abre conexão com banco, não chama UAZAPI e não reserva nem atualiza fichas. Use somente um arquivo local
com valores fictícios:

```powershell
$sim = '[{"id":"sim-01","label":"Chip simulado","finalidade":"checagem","baseUrl":"https://simulacao.uazapi.com","token":"<TOKEN_FICTICIO>"}]'
$sim | Set-Content -LiteralPath .\chips-simulacao.json -Encoding utf8
$env:LEAD_BASE_CHECK_CHIPS_FILE = ".\chips-simulacao.json"
node .\whatsapp-check-job.mjs --simulate
```

O resultado esperado é `lead_base_check_simulation_valid`, com contagem de chips e zero chamadas externas/
gravações. Para testar recusas, use uma finalidade diferente de `checagem` ou um host que não seja UAZAPI.
Não use credenciais ou números reais na simulação.

1. No Cofre, como superusuário, nesta ordem: `create-base-schema.sql`, `create-readonly-role.sql` e
   `create-base-role.sql` (o comando e a senha de 32+ caracteres, por variável de ambiente, estão no topo
   de cada arquivo). O `lead_data_api_ro` já lê `public.leads`, que o job usa para popular as fichas.
2. Escolha os chips de checagem: **números novos, dedicados, só para checar**, conectados na UAZAPI como
   instâncias que NÃO estão cadastradas como chips da Eva (nunca os de venda nem os do Automind). Crie
   `/etc/eva/lead-base-check-chips.json` (chmod 600):
   `[{ "id": "checagem-1", "label": "Chip de checagem 1", "finalidade": "checagem", "baseUrl": "https://<servidor>.uazapi.com", "token": "<token da instância>" }]`.
   O job recusa chip sem `finalidade: "checagem"`, fora de https do UAZAPI, repetido, ou cujo token esteja na
   lista `LEAD_BASE_SALES_TOKEN_SHA256` (hashes sha256 dos tokens dos chips de venda).
3. No arquivo de ambiente do nó: `LEAD_BASE_DSN`, `LEAD_DATA_SOURCE_DSN`, `LEAD_BASE_CHECK_CHIPS_FILE` e, por
   último, `LEAD_BASE_CHECK_ENABLED=true`.
4. Ative o serviço gerado a partir de `lead-base-check.service.template` (`systemctl enable --now`). Para
   desligar: `LEAD_BASE_CHECK_ENABLED=false` ou `systemctl stop`. O painel do cartão Base de Leads mostra
   "Validação ligada", o ritmo e a saúde de cada chip.
5. Ritmo: começa em 50 números por minuto por chip (lotes de 10), sobe 10% a cada 20 lotes sem erro (no máximo
   uma vez a cada 10 minutos) até `LEAD_BASE_CHECK_MAX_PER_MIN` (120), corta pela metade e pausa no 429, corta
   30% e pausa em falha, e para ao desconectar até o status voltar a "connected". Teto diário por chip:
   `LEAD_BASE_CHECK_MAX_PER_DAY` (20000).
6. A UAZAPI documenta `POST /chat/check` (corpo `{ "numbers": [...] }`, resposta com `isInWhatsapp`) e o limite
   de 10 chamadas por segundo por instância (429 com `Retry-After`); não publica limite de lote nem risco de
   banimento, por isso o ritmo acima é bem conservador. O job nunca envia mensagem.

## Personalização das mensagens (17/11/2026)

A ficha passa a guardar `nome_fantasia`, `razao_social` e `primeiro_nome` (1º sócio-administrador **pessoa física**,
só não-MEI, só letras; o do MEI o processor calcula pela razão social). Ordem de aplicação, por quem opera o Cofre
(nada roda sozinho): 1) `create-ficha-personalizacao.sql` (colunas e índice de `receita_socios`, fora de transação); 2) `create-base-schema.sql` (função `atualizar_receita` nova, com grant); 3) deploy do `lead-data-api` e do job.
Confirmar no Cofre os nomes `receita_socios.qualificacao_socio` e `identificador_socio`; se faltarem, só o primeiro
nome do sócio fica nulo (o job avisa com `socios_admin_indisponivel`).

## Promotion templates

- `.env.example` configures the private Node service and defaults it to `OFF`;
- `eva-gateway.env.example` configures the EVA server-side gateway and also
  defaults it to `OFF`;
- `lead-data-api.service.template` is an uninstalled systemd template. Replace
  `__INSTALL_DIR__` and `__ENV_FILE__` only during an authorized maintenance
  window, after creating the restricted service account and runtime directory.

These files are preparation artifacts. Merely merging them must not install,
enable, start or expose the service.

## Tags de e-mail (aplicado no Cofre em 03/11/2026)

`create-email-tags.sql` cria o schema `eva_base` com `email_contabil`, `email_ocorrencia`, a fila
`email_tag_fila` e a view `eva_base.email_tag` (`repetido`, `contador`, `gratuito`, `email_elegivel`,
`motivos`). Marca só o e-mail: o lead continua na base e elegível para WhatsApp.
`eva-email-tags-job.sh` roda às 03:00 pelo crontab do usuário da VPS (`~/eva-cofre-jobs`, log em
`~/.local/state/eva-email-tags/cron.log`) e processa até 5 cidades da fila por noite. Curitiba levou
~17 s. Para incluir cidade: `insert into eva_base.email_tag_fila (uf, municipio, descricao) values (...)`.
Para desligar: `update eva_base.email_tag_fila set ativo = false` ou remover a linha do crontab.

## Cadastro multi-fonte (aplicado no Cofre em 03/11/2026)

`create-base-schema.sql` cria `eva_base.empresa` (uma linha por CNPJ), `empresa_email`, `empresa_telefone`
e `fonte_registro`, com as chaves de `CONTRATO-EVA-BASE.md`. Cada contato guarda `fonte` e `coletado_em`;
`fonte_registro` guarda quem trouxe cada chave, inclusive e-mail ou telefone sem CNPJ. A `ficha` segue como
camada de operação do WhatsApp, sem mudança em `base-leads.mjs`: a junção é por `cnpj` ou `telefone`.

Carga inicial: `eva-base-carga-job.sh` chama `eva_base.carregar_receita_municipio(uf, municipio)` para cada
linha de `eva_base.carga_receita_fila` até acabar o tempo (`EVA_CARGA_MINUTOS`, 120) e para com o disco em
`EVA_CARGA_DISCO_MAX` (90%). Entram só CNPJs ativos (cerca de 28 milhões) e os que já estão em `empresa`.
A fila começa com Curitiba; para uma UF inteira: `select eva_base.enfileirar_carga_receita('PR')`. Depois de
uma nova importação da Receita: `update eva_base.carga_receita_fila set ultima_execucao = null`. Município
que falha fica com `ativo = false` e aparece no log.

Carga noturna: `eva-base-carga-noite.sh` roda às 04:00 CET (00:00 de Brasília) pelo crontab do usuário da
VPS, em `~/eva-cofre-jobs`, por até 6 horas. Esvazia a fila e, ao acabar uma UF, enfileira a próxima de `ORDEM`
(PR, SC, RS, SP, RJ, MG e as demais por tamanho). Para com o disco em 85%, para deixar folga à troca mensal da
Receita. Log em `~/.local/state/eva-base-carga/cron.log`. Para desligar: remover a linha do crontab.

Aplicados em 03/11/2026: `create-base-schema.sql`, `create-readonly-role.sql`, `create-base-role.sql`,
`create-supressao.sql`, `create-contato-registro.sql`, `create-email-dominio.sql` e
`create-receita-atualizacao.sql`. Os usuários `lead_data_api_ro` e `lead_base_rw` seguem sem senha, e os jobs
de supressão, contato, MX e Receita não estão no crontab.

## Atualização mensal da Receita (`receita-atualizar-job.mjs`)

Desligado por padrão (`RECEITA_ATUALIZAR_ENABLED=true`). `node receita-atualizar-job.mjs --plano` só
consulta mês, arquivos e disco. Pré-requisito: aplicar `create-receita-atualizacao.sql` (schema
`receita_carga`, tabela `eva_base.receita_saida`). Fonte oficial: Dados Abertos do CNPJ da Receita,
`https://arquivos.receitafederal.gov.br/public.php/webdav/<AAAA-MM>/` (token público de compartilhamento).
Baixa um ZIP por vez, carrega em `receita_carga.*` (retomável por arquivo), valida contagem mínima, grava
as saídas em `eva_base.receita_saida` (`saida_motivo`: `baixa_receita`, `inapta_receita`, `suspensa_receita`,
`nula_receita`, `removida_receita`) e troca por rename atômico. Antes de trocar, `public.receita_*` fica intocada.
