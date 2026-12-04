# Homologacao RCS com Twilio

Este incremento adiciona envio de texto e link por RCS ao projeto. A primeira integracao usa a Twilio Programmable Messaging API. O remetente RCS e o dispositivo de teste precisam estar habilitados no provedor antes da entrega real. Preparar este pacote nao criou conta, remetente, fila AWS, webhook publico nem enviou mensagens.

## Ambiente separado

| Item | Piloto RCS |
| --- | --- |
| Compose | `homologacao/compose.rcs-piloto.yaml` |
| Projeto Compose | `messaging-rcs-piloto` |
| API local | `http://127.0.0.1:8083` |
| Modo | `twilio-rcs` |
| Banco | `messaging_rcs_piloto`, volume exclusivo, sem porta publicada |
| Transporte | SQS Standard nova e exclusiva com DLQ |
| Envio | RCS, sem fallback automatico para SMS/MMS |
| Piloto | Um worker, uma chamada/s, uma tentativa e teto padrao de dez chamadas |

Execute este Compose sozinho, sem combina-lo com os arquivos Meta ou mock e sem substituir seu nome com `-p`. WhatsApp e RCS funcionam como duas instancias, com bancos, filas, credenciais e campanhas independentes. Este incremento nao implementa divisao automatica de uma campanha em 500 mil mensagens por canal nem soma os resultados em um painel unico.

A API RCS recebe `body`, enquanto a API WhatsApp recebe `template`. O modo RCS usa `POST /v1/rcs/messages` e recusa a rota de importacao WhatsApp `POST /v1/messages`; o endpoint RCS nao importa em uma instancia Meta/mock. As consultas de mensagem e campanha continuam em `GET /v1/messages/{id}` e `GET /v1/campaigns/{campaignId}/stats`, na porta de cada ambiente.

O pedido RCS contem `campaignId`, `body`, `expiresAt` UTC futuro e `recipients`, com `phone` e `consentReference` por destinatario. A API aceita ate 500 itens por lote, mas o piloto continua limitado a sua lista de 1 a 5 numeros. O payload interno fixa `channel=rcs`; filas e identidades de mensagem nao devem ser compartilhadas com WhatsApp.

## 1. Aplicar o incremento e preparar acesso

O projeto deve estar na base esperada pelo pacote, incluindo o hotfix SQL e o incremento de piloto Meta anterior. Execute `aplicar-rcs.ps1` conforme o LEIA-ME do novo ZIP. O aplicador verifica as fontes e faz backup antes de copia-las; o build RCS usa essas fontes atualizadas. Consulte a validacao entregue com o pacote para os testes executados e suas limitacoes.

Requisitos do ensaio real:

- Conta Twilio com o remetente RCS apropriado para o mercado e os destinatarios de teste, obtido e aprovado pelo processo do provedor. Uma conta Twilio ou credencial isolada nao comprova que o remetente esta pronto.
- `Account SID` e `Auth Token` dessa conta, obtidos no Console Twilio e preenchidos apenas localmente. Nesta primeira versao, o adaptador usa esses dois valores para autenticacao; a verificacao de webhook usa o Auth Token.
- Um destinatario que autorizou o teste e tem RCS disponivel no aparelho, aplicativo e rede. A compatibilidade da base completa precisa de homologacao propria.
- Docker Desktop com Compose v2, acesso HTTPS de saida e sessao AWS com acesso a uma fila Standard dedicada.
- Endpoint HTTPS publico para os callbacks, descrito abaixo.

Para provisionar a fila RCS, siga as etapas de sessao temporaria, IAM e CloudFormation de `homologacao/README.md`, mas crie **outra stack**, por exemplo `messaging-rcs-piloto-<sufixo-unico>`. Use o mesmo `infra/sqs.yaml`, confira seus outputs e atributos, e salve a nova URL em `RCS_PILOT_QUEUE_URL`. A fila e sua DLQ precisam estar vazias e sem outros consumidores/produtores. O operador executa o provisionamento em sua conta; ele pode gerar cobrancas AWS.

```powershell
$ErrorActionPreference = 'Stop'
if (-not (Test-Path -LiteralPath '.\homologacao\.env.rcs')) {
    Copy-Item -LiteralPath '.\homologacao\.env.rcs.example' -Destination '.\homologacao\.env.rcs'
}
```

Preencha `.env.rcs`. Use uma senha de banco exclusiva e uma `APP_API_KEY` aleatoria de pelo menos 32 caracteres. O SID da conta tem formato `AC` seguido de 32 caracteres hexadecimais. `TWILIO_RCS_SENDER` deve ser o identificador fornecido pelo provedor, com prefixo `rcs:`, como no exemplo documental `rcs:brand_xyz123_agent`; nao copie esse exemplo como se fosse um remetente real.

Escolha uma campanha fixa em `RCS_PILOT_CAMPAIGN_ID`, uma lista de 1 a 5 numeros E164 em `RCS_PILOT_RECIPIENTS` e o texto exato em `RCS_PILOT_BODY`, de 1 a 1600 caracteres. Comece com um destinatario e uma mensagem neutra de teste. Texto, lista e teto ficam vinculados ao piloto persistido: uma configuracao conflitante para a mesma campanha deve ser corrigida, sem apagar o banco para reiniciar o contador. Timeout ou resultado incerto nao devolve uma reserva de chamada.

As variaveis ja definidas no PowerShell prevalecem sobre o arquivo `--env-file`. Evite herdar valores de outro ambiente, especialmente `APP_API_KEY`, `POSTGRES_PASSWORD` e `LIVE_SEND_ENABLED`. Nao compartilhe `.env.rcs`, pedidos com telefones reais, `docker inspect` ou a saida completa de `docker compose config`. Para validar o Compose use `config --quiet`.

## 2. Publicar o callback HTTPS

Configure um ingresso HTTPS encaminhando somente `POST /webhooks/twilio/rcs` para `http://127.0.0.1:8083/webhooks/twilio/rcs`. Negue os outros caminhos publicos, inclusive `/v1/*` e `/actuator/*`. Este pacote nao instala dominio, certificado, proxy ou tunel.

Em `TWILIO_RCS_STATUS_CALLBACK_URL`, informe a URL publica exata, por exemplo `https://mensagens.sua-empresa.example/webhooks/twilio/rcs`, **sem query, fragmento ou credenciais**. O adaptador acrescenta `?messageId=<UUID>` ao enviar cada mensagem. O proxy deve preservar essa query e o corpo do POST. A assinatura `X-Twilio-Signature` usa o Auth Token, a URL publica completa e os parametros do formulario. Trocar host, esquema, caminho ou query faz a validacao falhar; o aplicativo nao usa um header de host encaminhado como autoridade para essa verificacao.

O callback solicitado na criacao da mensagem e suficiente para os status de saida deste fluxo. Recebimento de conversas, respostas automaticas, cards, carrosseis, midia e fallback SMS/MMS ficam fora desta primeira integracao.

## 3. Iniciar o piloto

Depois de preencher e conferir o ambiente, habilite deliberadamente `LIVE_SEND_ENABLED=true` em `.env.rcs`. Com `false`, o modo de envio real recusa iniciar. Iniciar uma instancia com banco e fila novos nao importa automaticamente nenhum destinatario.

```powershell
$rcsCompose = @('--env-file', '.\homologacao\.env.rcs', '-f', '.\homologacao\compose.rcs-piloto.yaml')
docker compose @rcsCompose config --quiet
if ($LASTEXITCODE -ne 0) { throw 'Configuracao RCS invalida.' }
docker compose @rcsCompose up -d --build
if ($LASTEXITCODE -ne 0) { throw 'Falha ao iniciar o piloto RCS.' }
```

Aguarde o processo iniciar. O bloco seguinte apenas consulta a API local:

```powershell
$secret = Read-Host 'APP_API_KEY do piloto RCS' -AsSecureString
$headers = @{ 'X-API-Key' = ([System.Net.NetworkCredential]::new('', $secret)).Password }
$baseUrl = 'http://127.0.0.1:8083'
$health = Invoke-RestMethod -Uri "$baseUrl/actuator/health" -TimeoutSec 15 -MaximumRedirection 0
if ($health.status -ne 'UP') { throw 'A aplicacao ainda nao esta pronta.' }
$runtime = Invoke-RestMethod -Uri "$baseUrl/v1/rcs/runtime" -Headers $headers -TimeoutSec 15 -MaximumRedirection 0
if ($runtime.mode -ne 'twilio-rcs' -or $runtime.channel -ne 'rcs' -or
    $runtime.queueMode -ne 'sqs' -or $runtime.pilotEnabled -ne $true -or
    $runtime.messagesPerSecond -ne 1 -or $runtime.workers -ne 1 -or
    $runtime.smsFallbackEnabled -ne $false) {
    throw 'Runtime inesperado; nao importar mensagens.'
}
$runtime
```

Confira `pilotCampaignId`, `pilotMaxRequests`, `pilotUsedRequests` e `pilotAllowedRecipientsCount`. O runtime nao expoe o corpo autorizado nem os telefones. `health=UP` nao comprova autenticacao na SQS, remetente Twilio aprovado, credito ou dispositivo com RCS. A evidencia dessas partes vira o percurso real do pedido e seu callback.

## 4. Preparar uma mensagem e salvar antes do POST

Execute o bloco abaixo uma unica vez para preparar o primeiro pedido. Ele nao envia ainda. O corpo deve ser exatamente igual a `RCS_PILOT_BODY` do ambiente; nao acrescente uma assinatura ou link diferente nesta fase. O exemplo em `examples/rcs-campaign.example.json` e apenas um modelo com telefone ficticio e prazo placeholder; nao e um arquivo pronto para envio.

```powershell
$recipient = Read-Host 'Seu numero de teste autorizado, E164 com +'
$messageBody = Read-Host 'Texto exatamente igual a RCS_PILOT_BODY'
$consentReference = Read-Host 'Referencia da autorizacao para este teste'
if ($recipient -notmatch '^\+[1-9][0-9]{6,14}$' -or
    [string]::IsNullOrWhiteSpace($messageBody) -or $messageBody.Length -gt 1600 -or
    [string]::IsNullOrWhiteSpace($consentReference) -or $consentReference.Length -gt 500) {
    throw 'Revise numero, texto e referencia da autorizacao.'
}
if ($runtime.pilotUsedRequests -ge $runtime.pilotMaxRequests) { throw 'Teto do piloto esgotado.' }
$request = [ordered]@{
    campaignId = $runtime.pilotCampaignId
    body = $messageBody
    expiresAt = [DateTimeOffset]::UtcNow.AddHours(4).ToString('o')
    recipients = @(@{ phone = $recipient; consentReference = $consentReference })
}
$runDirectory = Join-Path (Get-Location).Path ('homologacao/reports/rcs-' + [Guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($runDirectory)
$requestFile = Join-Path $runDirectory 'request.json'
$responseFile = Join-Path $runDirectory 'accepted.json'
$attemptFile = Join-Path $runDirectory 'post-attempted.txt'
[IO.File]::WriteAllText($requestFile, ($request | ConvertTo-Json -Depth 6), [Text.UTF8Encoding]::new($false))
Write-Host "Pedido salvo: $requestFile"
```

Confira o pedido localmente e o destinatario permitido. **O proximo bloco importa uma mensagem real e pode gerar cobranca no provedor.** Ele registra a tentativa antes de executar um unico POST, sem repeticao automatica:

```powershell
if (Test-Path -LiteralPath $attemptFile) { throw 'Ja houve tentativa deste pedido. Inspecione a campanha antes de qualquer novo POST.' }
[IO.File]::WriteAllText($attemptFile, [DateTimeOffset]::UtcNow.ToString('o'), [Text.UTF8Encoding]::new($false))
try {
    $accepted = Invoke-RestMethod -Method Post -Uri "$baseUrl/v1/rcs/messages" -Headers $headers `
        -ContentType 'application/json; charset=utf-8' -InFile $requestFile -TimeoutSec 30 -MaximumRedirection 0
    [IO.File]::WriteAllText($responseFile, ($accepted | ConvertTo-Json -Depth 6), [Text.UTF8Encoding]::new($false))
    $accepted | ConvertTo-Json -Depth 6
    Write-Host "Resposta salva: $responseFile"
} catch {
    throw 'POST sem confirmacao persistida. Preserve o pedido e o marcador; consulte a mesma campanha. Nao repita o POST nem crie outra campanha sem reconciliar.'
}
```

Nao recrie o pedido para contornar um timeout ou conflito. `campaignId + recipient` e a chave de idempotencia; renovar o prazo ou mudar o corpo para essa mesma chave pode gerar conflito. Um erro de transporte pode ocorrer depois do aceite no servidor. Os arquivos em `homologacao/reports` contem dados do destinatario e devem permanecer locais.

## 5. Conferir entrega

Com o UUID da resposta, consulte a mesma mensagem por GET. Se abriu outro PowerShell, refaca apenas a leitura da chave e a definicao de `$baseUrl` acima. Recupere os caminhos da execucao original, sem preparar outro pedido:

```powershell
# Somente ao retomar em outro terminal: informe a pasta que contem request.json.
$runDirectory = Read-Host 'Caminho completo da pasta de relatorios da execucao original'
$requestFile = Join-Path $runDirectory 'request.json'
$responseFile = Join-Path $runDirectory 'accepted.json'
```

Se o POST retornou e salvou `accepted.json`, carregue a resposta:

```powershell
$accepted = Get-Content -LiteralPath $responseFile -Raw | ConvertFrom-Json
if ($accepted.mode -ne 'twilio-rcs' -or $accepted.requested -ne 1 -or @($accepted.messageIds).Count -ne 1) {
    throw 'Resposta de importacao inesperada. Inspecione o pedido original.'
}
$messageId = [Guid]::Parse([string]$accepted.messageIds[0]).ToString()
Invoke-RestMethod -Uri "$baseUrl/v1/messages/$messageId" -Headers $headers -TimeoutSec 15 -MaximumRedirection 0
```

Repita apenas essa consulta para acompanhar. `ACCEPTED` e aceite da API/provedor, `SENT` ainda nao comprova entrega, e `DELIVERED`/`READ` dependem dos callbacks autenticados. Nem todo destinatario fornece recibo de leitura; `READ` nao e exigido para comprovar `DELIVERED`.

Se o POST nao trouxe UUID, consulte a campanha original, obtida do runtime e do `request.json` salvo:

```powershell
$savedRequest = Get-Content -LiteralPath $requestFile -Raw | ConvertFrom-Json
$campaignPath = [Uri]::EscapeDataString([string]$savedRequest.campaignId)
Invoke-RestMethod -Uri "$baseUrl/v1/campaigns/$campaignPath/stats" -Headers $headers -TimeoutSec 15 -MaximumRedirection 0
```

`UNKNOWN`, `FAILED` e `EXPIRED` precisam de inspecao. O aplicativo nao repete automaticamente uma submissao de resultado incerto. Falha de compatibilidade RCS permanece falha de RCS: este adaptador nao muda o canal para SMS para contabilizar uma entrega. Confira tambem a fila e a DLQ conforme o roteiro SQS, sem consumir mensagens manualmente.

## O que este incremento comprova

Os testes locais comprovam os cenarios explicitados no relatorio de validacao do pacote, com dublos/servidores locais. A habilitacao do remetente, cobertura da base, cobranca, entrega real e volume sustentado continuam pendentes de homologacao externa. Uma entrega real pequena nao certifica 500 mil ou um milhao de entregas RCS por dia.

Depois do primeiro `DELIVERED`, amplie o ensaio apenas dentro da capacidade contratada e liberada. Mantenha resultados WhatsApp e RCS identificados por ambiente/campanha. Ao encerrar, `docker compose @rcsCompose stop` preserva os dados; nao use `down -v` para renovar o piloto.

Referencias tecnicas:

- [Twilio: envio RCS com e sem fallback](https://www.twilio.com/docs/rcs/send-an-rcs-message)
- [Twilio: status callbacks de mensagens](https://www.twilio.com/docs/messaging/guides/track-outbound-message-status)
- [Twilio: validacao de assinatura de webhooks](https://www.twilio.com/docs/usage/security)
