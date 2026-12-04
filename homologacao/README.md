# Homologacao: SQS com mock, depois um envio Meta

Este roteiro separa o transporte AWS da entrega WhatsApp. Primeiro, o aplicativo usa PostgreSQL e SQS reais com provedor simulado. Depois, um ambiente diferente permite um piloto restrito com o numero de teste da Meta. Os comandos AWS abaixo sao instrucoes para o operador; nenhum recurso AWS, conta ou envio real foi criado durante a preparacao deste pacote.

| Ambiente | Compose independente | API local | Banco/volume | Transporte/provedor |
| --- | --- | --- | --- | --- |
| SQS + mock | `compose.sqs-mock.yaml` | `http://127.0.0.1:8081` | Projeto `messaging-sqs-homologacao` | Fila Standard exclusiva / mock |
| Piloto Meta | `compose.meta-piloto.yaml` | `http://127.0.0.1:8082` | Projeto `messaging-meta-piloto` | Outra fila Standard exclusiva / Meta |

Nao combine estes arquivos com `compose.yaml` da raiz. Nao use `-p` para trocar seus nomes de projeto. Os bancos nao publicam porta no host; seus volumes nao reutilizam o volume do teste local. URLs diferentes sao obrigatorias: o Compose exige preencher cada URL, mas nao consegue comprovar que a fila e nova ou exclusiva. Nao aponte nenhum ambiente para uma fila de producao, uma fila compartilhada ou um banco de outro ambiente.

## 1. Preparar a base e os arquivos locais

Use `aplicar-piloto.ps1` do pacote para validar os hashes e copiar as fontes/scripts com backup dos arquivos substituidos antes do build destes ambientes. Esse aplicador **nao reinicia a aplicacao, nao toca o banco e nao modifica o Compose original**. A instalacao dos arquivos nao exige que o ambiente original esteja no ar ou seja interrompido. O container original continua executando sua versao atual ate um build e uma recriacao deliberados, fora deste roteiro. Os dois ambientes abaixo usam bancos, volumes e filas separados.

Requisitos: Docker Desktop com Compose v2, AWS CLI v2 com `configure export-credentials`, perfil AWS ja autorizado e acesso HTTPS de saida. Execute os blocos PowerShell 5.1 na raiz do projeto. Mantenha o computador acordado durante o ensaio.

```powershell
$ErrorActionPreference = 'Stop'
docker compose version
if ($LASTEXITCODE -ne 0) { throw 'Docker Compose indisponivel.' }
aws --version
if ($LASTEXITCODE -ne 0) { throw 'AWS CLI indisponivel.' }

if (-not (Test-Path -LiteralPath '.\homologacao\.env.sqs')) {
    Copy-Item -LiteralPath '.\homologacao\.env.sqs.example' -Destination '.\homologacao\.env.sqs'
}
if (-not (Test-Path -LiteralPath '.\homologacao\.env.meta')) {
    Copy-Item -LiteralPath '.\homologacao\.env.meta.example' -Destination '.\homologacao\.env.meta'
}
```

Preencha os arquivos `.env.sqs` e `.env.meta` localmente. Os campos vazios sao placeholders intencionais: a configuracao rejeita obrigatorios vazios. Use senhas distintas para os bancos e chaves `APP_API_KEY` aleatorias com pelo menos 32 caracteres. Se um valor contiver `$` ou `#`, delimite-o com aspas simples no arquivo `.env`. Nao publique esses arquivos nem inclua seu conteudo em screenshots ou suporte. As variaveis ja definidas no PowerShell prevalecem sobre o arquivo `--env-file`; evite manter valores antigos de outro ambiente.

`LIVE_SEND_ENABLED=false` fica assim ate a etapa Meta. A aplicacao configurada como `meta` recusa iniciar com essa chave desligada; isso e esperado. O modo SQS+mock fixa `LIVE_SEND_ENABLED=false` no Compose, independentemente do arquivo local.

## 2. Permissoes e sessao AWS temporaria

O principal usado pelo aplicativo precisa somente de `sqs:SendMessage`, `sqs:ReceiveMessage`, `sqs:DeleteMessage` e `sqs:ChangeMessageVisibility` no ARN da sua fila. Para verificar o ensaio, o operador tambem precisa de `sqs:GetQueueAttributes` na fila e na DLQ. `sqs:GetQueueUrl` so e necessario se for descobrir a URL pelo nome. Nao e necessario conceder criacao, exclusao ou purge de filas ao aplicativo.

O provisionamento e separado: quem executar `cloudformation deploy` deve ter as permissoes CloudFormation para criar/executar/consultar o change set e stack, e uma identidade/role de execucao autorizada a criar/configurar as duas filas do template. As permissoes de provisionamento nao estao incluidas nas quatro permissoes de consumo. `DescribeStacks` e necessario para ler os outputs. O template nao cria usuarios, chaves ou roles IAM e nao requer `CAPABILITY_IAM`.

Use um perfil ja configurado. Se sua organizacao usa SSO, autentique esse perfil pelo procedimento da organizacao antes do bloco. Nao envie credenciais pelo chat. O bloco importa a sessao sem imprimir seus valores:

```powershell
$awsProfile = Read-Host 'Nome do perfil AWS ja configurado'
$awsRegion = Read-Host 'Regiao AWS das filas (ex.: us-east-1)'
aws sts get-caller-identity --profile $awsProfile --region $awsRegion --no-cli-pager
if ($LASTEXITCODE -ne 0) { throw 'Falha ao verificar a identidade AWS.' }

$credentialJson = & aws configure export-credentials --profile $awsProfile --format process --no-cli-pager
if ($LASTEXITCODE -ne 0) { throw 'Falha ao exportar a sessao AWS.' }
$session = ($credentialJson -join "`n") | ConvertFrom-Json
if ([string]::IsNullOrWhiteSpace($session.AccessKeyId) -or
    [string]::IsNullOrWhiteSpace($session.SecretAccessKey) -or
    [string]::IsNullOrWhiteSpace($session.SessionToken) -or
    [string]::IsNullOrWhiteSpace($session.Expiration)) {
    throw 'Este roteiro exige credenciais temporarias com token e expiracao.'
}
if ([DateTimeOffset]::Parse($session.Expiration) -le [DateTimeOffset]::UtcNow.AddMinutes(30)) {
    throw 'Renove a sessao AWS antes de iniciar o ensaio.'
}
$env:AWS_ACCESS_KEY_ID = $session.AccessKeyId
$env:AWS_SECRET_ACCESS_KEY = $session.SecretAccessKey
$env:AWS_SESSION_TOKEN = $session.SessionToken
Remove-Variable credentialJson,session
```

Confirme a conta/identidade exibida. Use a mesma regiao nos arquivos `.env`. O SDK Java atual inclui SQS, mas nao os modulos SSO/SSOOIDC; montar um perfil SSO dentro do container nao basta. A sessao exportada acima funciona pela cadeia padrao de credenciais. A copia no ambiente do container **nao se renova automaticamente**: planeje o ensaio dentro de sua validade. Para longa duracao, configure uma role do ambiente AWS ou um provedor de credenciais com renovacao e homologue-o separadamente. Nao rode `docker compose config` sem `--quiet`, `docker inspect` nem AWS `--debug` ao compartilhar diagnosticos: podem revelar segredos.

## 3. Criar a fila dedicada de SQS+mock

Este bloco, quando executado por voce na conta indicada, cria uma stack nova com uma fila Standard e uma DLQ e pode gerar cobrancas AWS. Ele nao foi executado na preparacao do pacote. Use um nome novo; `deploy` atualiza uma stack se o nome ja existir.

```powershell
$sqsStack = 'messaging-sqs-homologacao-' + (Get-Date -Format 'yyyyMMddHHmmss')
aws cloudformation deploy --profile $awsProfile --region $awsRegion --template-file '.\infra\sqs.yaml' --stack-name $sqsStack --no-cli-pager
if ($LASTEXITCODE -ne 0) { throw 'Provisionamento da fila mock falhou.' }

$outputsJson = & aws cloudformation describe-stacks --profile $awsProfile --region $awsRegion --stack-name $sqsStack --query 'Stacks[0].Outputs' --output json --no-cli-pager
if ($LASTEXITCODE -ne 0) { throw 'Falha ao consultar os outputs da stack.' }
$outputs = ($outputsJson -join "`n") | ConvertFrom-Json
$sqsUrl = ($outputs | Where-Object { $_.OutputKey -eq 'QueueUrl' }).OutputValue
$sqsDlqUrl = ($outputs | Where-Object { $_.OutputKey -eq 'DeadLetterQueueUrl' }).OutputValue
if ([string]::IsNullOrWhiteSpace($sqsUrl) -or [string]::IsNullOrWhiteSpace($sqsDlqUrl)) {
    throw 'Outputs das filas ausentes.'
}
$sqsUrl
$sqsDlqUrl

aws sqs get-queue-attributes --profile $awsProfile --region $awsRegion --queue-url $sqsUrl --attribute-names All --no-cli-pager
if ($LASTEXITCODE -ne 0) { throw 'Falha ao consultar a fila principal.' }
aws sqs get-queue-attributes --profile $awsProfile --region $awsRegion --queue-url $sqsDlqUrl --attribute-names All --no-cli-pager
if ($LASTEXITCODE -ne 0) { throw 'Falha ao consultar a DLQ.' }
```

Preencha `SQS_HOMOLOGATION_QUEUE_URL` em `.env.sqs` com `$sqsUrl`. Guarde os nomes/URLs da stack e DLQ para monitorar o ensaio; eles nao sao credenciais. Verifique fila Standard (nome nao termina em `.fifo`), visibilidade 120 segundos, `RedrivePolicy` apontando para a DLQ criada e `maxReceiveCount=5`. A retencao e 345600 segundos na fila principal e 1209600 na DLQ; `SqsManagedSseEnabled=true`. Antes de usar, a fila nova e a DLQ devem estar vazias e sem outros produtores/consumidores.

## 4. Subir SQS+mock e enviar somente um lote pequeno

```powershell
$sqsCompose = @('--env-file', '.\homologacao\.env.sqs', '-f', '.\homologacao\compose.sqs-mock.yaml')
docker compose @sqsCompose config --quiet
if ($LASTEXITCODE -ne 0) { throw 'Configuracao SQS+mock invalida.' }
docker compose @sqsCompose up -d --build
if ($LASTEXITCODE -ne 0) { throw 'Falha ao iniciar SQS+mock.' }
```

Aguarde a inicializacao e verifique a API. A chave solicitada abaixo e a `APP_API_KEY` de `.env.sqs`; ela nao aparece na tela:

```powershell
$secret = Read-Host 'APP_API_KEY do ambiente SQS+mock' -AsSecureString
$headers = @{ 'X-API-Key' = ([System.Net.NetworkCredential]::new('', $secret)).Password }
$baseUrl = 'http://127.0.0.1:8081'
$health = Invoke-RestMethod -Uri "$baseUrl/actuator/health"
if ($health.status -ne 'UP') { throw 'Aplicacao ainda nao esta pronta.' }
$runtime = Invoke-RestMethod -Uri "$baseUrl/v1/runtime" -Headers $headers
if ($runtime.mode -ne 'mock' -or $runtime.queueMode -ne 'sqs') {
    throw 'Modo inesperado. Nao importar o lote.'
}
$runtime

& '.\homologacao\teste-sqs-mock.ps1' -Total 100 -ApiKey ($headers['X-API-Key'])
```

O script cria dados sinteticos de teste e deve recusar outro runtime que nao seja `mock/sqs`. Nao use esse teste no ambiente Meta. Guarde o `campaignId` exibido. O aceite inicial e `DELIVERED=100`; a simulacao confirma entrega no proprio processo, sem rede WhatsApp. Depois de estabilizar as metricas, confira fila principal sem pendencias e DLQ vazia com `get-queue-attributes`. Contadores SQS sao aproximados e podem levar pelo menos um minuto apos o fim das publicacoes para convergir. Nao use `receive-message` manualmente como verificacao: isso torna mensagens temporariamente invisiveis para a aplicacao.

`health=UP` verifica a saude basica/banco, mas nao autentica a SQS. O lote percorrendo a fila, sem erros de polling/publicacao, e a evidencia da integracao. Os logs podem ser consultados localmente com `docker compose @sqsCompose logs --tail 100 app`; nao compartilhe logs completos, e revise/remova segredos de qualquer trecho enviado para diagnostico. Se houver `Queue poll failed`, publicacoes falhando ou contadores parados, corrija IAM, regiao, URL, conectividade ou expiracao da sessao antes de ampliar o lote.

## 5. Verificar retomada sem apagar os dados

Depois de o primeiro lote terminar, desabilite os workers **apenas no ambiente SQS+mock**, recrie o app e grave outro lote sem esperar entrega:

```powershell
$env:WORKERS_ENABLED = 'false'
docker compose @sqsCompose up -d --no-deps --force-recreate app
if ($LASTEXITCODE -ne 0) { throw 'Falha ao desabilitar os workers do mock.' }
# Aguarde a API iniciar antes de continuar.
& '.\homologacao\teste-sqs-mock.ps1' -Total 100 -EnqueueOnly -ApiKey ($headers['X-API-Key'])
```

Guarde o `campaignId` exibido. Com `WORKERS_ENABLED=false`, dispatcher e consumidores ficam desligados: os itens estao persistidos em PostgreSQL/outbox, **ainda nao publicados na SQS**. Habilite o processamento e monitore a mesma campanha, sem importar novamente:

```powershell
$env:WORKERS_ENABLED = 'true'
docker compose @sqsCompose up -d --no-deps --force-recreate app
if ($LASTEXITCODE -ne 0) { throw 'Falha ao habilitar os workers do mock.' }
# Aguarde a API iniciar antes de continuar.
$campaign = Read-Host 'campaignId exibido por EnqueueOnly'
& '.\homologacao\teste-sqs-mock.ps1' -CampaignId $campaign -ApiKey ($headers['X-API-Key'])
Remove-Item Env:WORKERS_ENABLED -ErrorAction SilentlyContinue
```

O criterio e os mesmos 100 IDs chegarem ao estado simulado esperado, sem novas importacoes, com DLQ vazia. Esse ensaio valida a retomada do outbox depois da recriacao do processo e a passagem posterior pela SQS. Nao simula queda no meio de uma chamada externa nem certifica a recuperacao de todas as falhas de producao.

Uma interrupcao durante `SUBMITTING` pode resultar em `UNKNOWN` depois do lease de 90 segundos, mesmo no ensaio mock. Por isso o roteiro nao manda matar o processo durante a submissao. Se isso acontecer, investigue `UNKNOWN`, DLQ, `FAILED` ou `EXPIRED`; nao lance outra campanha para esconder esses estados. `UNKNOWN` exige reconciliacao, pois a aplicacao evita repetir uma chamada externa cujo resultado seria incerto. Nao use `down -v`, purge, exclusao de stack ou troca de banco neste teste.

## 6. Preparar um piloto Meta separado

Avance depois de observar o pequeno lote SQS+mock e sua retomada. O primeiro objetivo Meta e **uma mensagem** ao seu destinatario de teste verificado. Isso nao depende de um suposto "tier 5", nem comprova cota de um milhao/dia. A capacidade e elegibilidade da conta real sao verificadas posteriormente no provedor.

No painel Meta, obtenha numero/ID de teste, token autorizado, App Secret, versao Graph API habilitada e destinatario de teste adicionado/verificado. Use `hello_world` em `en_US` somente se esse template estiver disponivel para o numero no painel; caso contrario confirme o template permitido antes de preencher o arquivo. Nao se presume template promocional aprovado. O Compose fixa Cloud API `/messages`.

Crie **outra** stack usando o mesmo `infra/sqs.yaml`, com nome novo `messaging-meta-piloto-<sufixo-unico>`, repetindo os comandos da etapa 3 para esse nome. Leia seus outputs e atributos. Coloque a nova URL em `META_PILOT_QUEUE_URL` de `.env.meta`; ela deve ser diferente de `$sqsUrl`, com outra DLQ e sem trafego anterior. As credenciais de execucao precisam das quatro permissoes somente nessa fila. Nunca transporte mensagens sinteticas do mock para essa fila.

Preencha os demais campos de `.env.meta`. Escolha um `META_PILOT_CAMPAIGN_ID` fixo, de 1 a 5 destinatarios E164 separados por virgula (comece com um), template e idioma exatos. O piloto fixa um worker, uma submissao por segundo e `MAX_ATTEMPTS=1`. `META_PILOT_MAX_REQUESTS=10` limita chamadas de saida pelo controle duravel do aplicativo; nao e uma cota concedida pela Meta. O limite persiste no banco e nao deve ser reiniciado apagando o volume. Uma campanha nova ou uma API key diferente nao transforma o piloto em liberacao para campanha em massa.

O teto de chamadas e o uso ficam persistidos; destinatarios permitidos, campanha, template e idioma sao configuracoes do runtime. Este roteiro usa uma unica instancia. Mantenha a lista e o template estaveis durante o piloto. O aplicativo nao persiste um limite historico de cinco destinatarios unicos por campanha: trocar a lista modifica os destinatarios permitidos naquele processo. Uma futura homologacao com replicas exige configuracao identica, mesmo banco e mesma fila; nao interprete uma mudanca de ambiente como renovacao do limite.

Prepare um endpoint **HTTPS publico** encaminhando apenas `GET` e `POST /webhooks/whatsapp` para a aplicacao em `127.0.0.1:8082`. O ingress deve negar os demais caminhos externos, inclusive `/v1/*` e `/actuator/*`. Este pacote nao instala dominio, certificado, proxy ou tunel. Depois de iniciar a aplicacao, conclua a verificacao do endpoint no painel Meta com o mesmo `META_VERIFY_TOKEN` e a assinatura dos eventos pertinentes. O `META_APP_SECRET` verifica o HMAC dos POSTs. Sem o webhook funcionando, o aceite HTTP do envio nao comprova entrega.

Somente quando estiver pronto para o piloto real, altere **manualmente** `LIVE_SEND_ENABLED=true` em `.env.meta`. Nao ha alteracao automatica dessa chave. Como o banco e a fila sao novos, iniciar o aplicativo nao importa destinatarios; o envio ocorre quando uma mensagem elegivel e inserida. Renove/exporte novamente a sessao AWS da etapa 2 se sua validade nao cobrir o piloto antes de criar o container.

```powershell
$metaCompose = @('--env-file', '.\homologacao\.env.meta', '-f', '.\homologacao\compose.meta-piloto.yaml')
docker compose @metaCompose config --quiet
if ($LASTEXITCODE -ne 0) { throw 'Configuracao do piloto Meta invalida.' }
docker compose @metaCompose up -d --build
if ($LASTEXITCODE -ne 0) { throw 'Falha ao iniciar o piloto Meta.' }
```

Confira o ambiente pelo preflight do script abaixo. Sem `-Send`, ele faz apenas consultas GET, sem importar uma mensagem. Use a chave de `.env.meta`; mantenha apenas um destinatario para o primeiro envio:

```powershell
$metaSecret = Read-Host 'APP_API_KEY do piloto Meta' -AsSecureString
$metaApiKey = ([System.Net.NetworkCredential]::new('', $metaSecret)).Password
& '.\homologacao\enviar-piloto.ps1' -ApiKey $metaApiKey
```

O runtime precisa informar `meta/sqs`, piloto habilitado, taxa 1, um worker, campanha e template previstos. Depois de verificar o preflight e o webhook, a chamada abaixo **importa uma mensagem real**. Informe somente seu destinatario permitido e a referencia da autorizacao para este teste:

```powershell
$recipient = Read-Host 'Seu destinatario de teste permitido, em E164 com +'
$consentReference = Read-Host 'Referencia da autorizacao para este teste'
& '.\homologacao\enviar-piloto.ps1' -Send -To $recipient -ConsentReference $consentReference -ApiKey $metaApiKey
```

O script obtem campanha e template do runtime. Registre o UUID retornado, acompanhe `GET /v1/messages/{id}` e compare com o evento de webhook recebido. `ACCEPTED` significa aceite pelo provedor; `DELIVERED`/`READ` dependem da evidencia do webhook. Resultado `UNKNOWN` nao deve ser reenviado sem reconciliacao.

## Evidencias e proximos criterios

O ensaio de um milhao realizado anteriormente usa mock/fila local. Ele nao valida SQS, latencia Meta, custos, disponibilidade de template, webhooks ou capacidade liberada na conta. Este pacote prepara os ambientes; a homologacao externa permanece pendente ate que voce execute e guarde suas evidencias.

Registre por ambiente: campanha/UUIDs, quantidade aceita, estados finais, duracao, fila/DLQ e observacoes da parada/retomada. Nao inclua telefones completos, chaves ou tokens nos relatorios compartilhados. Depois de SQS+mock e da mensagem Meta com webhook, planeje teste gradual com destinatarios autorizados e uma execucao prolongada com renovacao de credenciais, recuperacao, latencias e monitoramento. Um budget local de dez chamadas nao certifica uma cota de entrega da Meta.

Ao encerrar, `docker compose @sqsCompose stop` e `docker compose @metaCompose stop` preservam os dados; verifique os codigos de saida. Nao apague bancos/filas para tentar novamente. No mesmo PowerShell, voce pode remover as copias das credenciais de sessao com `Remove-Item Env:AWS_ACCESS_KEY_ID,Env:AWS_SECRET_ACCESS_KEY,Env:AWS_SESSION_TOKEN -ErrorAction SilentlyContinue`; isso nao revoga a sessao nem modifica o ambiente de containers ja criados.

Fontes tecnicas consultadas:

- [AWS CLI: exportar credenciais da sessao](https://docs.aws.amazon.com/cli/latest/reference/configure/export-credentials.html)
- [AWS SDK Java: credenciais temporarias e dependencias SSO](https://docs.aws.amazon.com/sdk-for-java/latest/developer-guide/credentials-temporary.html)
- [SQS: permissoes por operacao](https://docs.aws.amazon.com/AWSSimpleQueueService/latest/SQSDeveloperGuide/sqs-api-permissions-reference.html)
- [SQS: atributos e consistencia dos contadores](https://docs.aws.amazon.com/AWSSimpleQueueService/latest/APIReference/API_GetQueueAttributes.html)
- [AWS CLI: CloudFormation deploy](https://docs.aws.amazon.com/cli/latest/reference/cloudformation/deploy.html)
