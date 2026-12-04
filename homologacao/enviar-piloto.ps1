#requires -Version 5.1
[CmdletBinding()]
param(
    [string]$BaseUrl = 'http://127.0.0.1:8082',
    [string]$ApiKey = $env:APP_API_KEY,
    [switch]$Send,
    [string]$To = '',
    [string]$ConsentReference = '',
    [ValidateRange(1, 600)]
    [int]$TimeoutSeconds = 120
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
$script:FailureCode = 'LOCAL_ERROR'
$script:FailureMessage = 'Operacao interrompida. Revise os arquivos locais e a configuracao sem expor segredos.'
$script:LastHttpStatus = $null
$client = $null
$handler = $null
$requestLock = $null
$state = $null
$statePath = $null
$reportPath = $null
$exitCode = 0
$utf8 = New-Object System.Text.UTF8Encoding($false)
$report = [ordered]@{
    recordedAt = [DateTimeOffset]::UtcNow.ToString('o')
    operation = 'preflight'
    outcome = 'STARTED'
    messageId = $null
    lastStatus = $null
    attemptCount = $null
    providerIdPresent = $false
    postAttemptedThisRun = $false
    httpStatus = $null
}

function Stop-Safe {
    param([string]$Code, [string]$Message)
    $script:FailureCode = $Code
    $script:FailureMessage = $Message
    throw [System.InvalidOperationException]::new($Message)
}

function Get-Property {
    param($Object, [string]$Name)
    if ($Object -is [System.Collections.IDictionary]) {
        if (-not $Object.Contains($Name)) {
            Stop-Safe 'INVALID_RESPONSE' 'Resposta incompleta ou arquivo local invalido. Nenhum novo envio sera feito.'
        }
        return $Object[$Name]
    }
    if ($null -eq $Object -or $null -eq $Object.PSObject.Properties[$Name]) {
        Stop-Safe 'INVALID_RESPONSE' 'Resposta incompleta ou arquivo local invalido. Nenhum novo envio sera feito.'
    }
    return $Object.PSObject.Properties[$Name].Value
}

function Get-Sha256 {
    param([byte[]]$Bytes)
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        return ([BitConverter]::ToString($sha.ComputeHash($Bytes))).Replace('-', '').ToLowerInvariant()
    } finally {
        $sha.Dispose()
    }
}

function Save-JsonAtomic {
    param([string]$Path, $Value)
    $temporary = $Path + '.' + [Guid]::NewGuid().ToString('N') + '.tmp'
    try {
        [IO.File]::WriteAllText($temporary, ($Value | ConvertTo-Json -Depth 20 -Compress), $utf8)
        if ([IO.File]::Exists($Path)) {
            [IO.File]::Replace($temporary, $Path, $null)
        } else {
            [IO.File]::Move($temporary, $Path)
        }
    } finally {
        if ([IO.File]::Exists($temporary)) { [IO.File]::Delete($temporary) }
    }
}

function Assert-ApiKey {
    if ([string]::IsNullOrWhiteSpace($ApiKey) -or $ApiKey.Length -lt 32 -or $ApiKey.Length -gt 512 -or
        $ApiKey -notmatch '^[\x21-\x7E]+$' -or
        $ApiKey -match '(?i)(change-before|change-me|changeme|replace-me|placeholder|your-api-key)' -or
        $ApiKey -match '^(.+)\1+$' -or
        @($ApiKey.ToCharArray() | Select-Object -Unique).Count -lt 8) {
        Stop-Safe 'WEAK_API_KEY' 'Defina APP_API_KEY com um segredo aleatorio forte de pelo menos 32 caracteres.'
    }
}

function Get-LoopbackRoot {
    $parsed = $null
    $address = $null
    if (-not [Uri]::TryCreate($BaseUrl, [UriKind]::Absolute, [ref]$parsed)) {
        Stop-Safe 'INVALID_BASE_URL' 'BaseUrl deve ser uma URL raiz HTTP(S) de IP literal loopback.'
    }
    if ($parsed.Scheme -notin @('http', 'https') -or
        $parsed.AbsolutePath -ne '/' -or $parsed.Query -ne '' -or
        $parsed.Fragment -ne '' -or $parsed.UserInfo -ne '' -or
        -not [Net.IPAddress]::TryParse($parsed.DnsSafeHost, [ref]$address) -or
        -not [Net.IPAddress]::IsLoopback($address)) {
        Stop-Safe 'INVALID_BASE_URL' 'BaseUrl deve ser raiz loopback, sem usuario, caminho, query, fragmento ou redirecionamento.'
    }
    return [Uri]::new($parsed.GetLeftPart([UriPartial]::Authority) + '/')
}

function Invoke-LocalJson {
    param([string]$Method, [string]$Path, [byte[]]$Body = $null, [int]$Milliseconds = 15000)
    $request = $null
    $response = $null
    $cancellation = $null
    $script:LastHttpStatus = $null
    try {
        $request = [Net.Http.HttpRequestMessage]::new([Net.Http.HttpMethod]::new($Method), [Uri]::new($rootUri, $Path))
        $null = $request.Headers.TryAddWithoutValidation('X-API-Key', $ApiKey)
        if ($null -ne $Body) {
            $request.Content = [Net.Http.ByteArrayContent]::new($Body)
            $request.Content.Headers.ContentType = [Net.Http.Headers.MediaTypeHeaderValue]::new('application/json')
            $request.Content.Headers.ContentType.CharSet = 'utf-8'
        }
        $cancellation = [Threading.CancellationTokenSource]::new()
        $cancellation.CancelAfter([Math]::Max(1, $Milliseconds))
        # Exactly one SendAsync call. Redirects and HTTP authentication replay are disabled.
        $response = $client.SendAsync($request, $cancellation.Token).GetAwaiter().GetResult()
        $script:LastHttpStatus = [int]$response.StatusCode
        if ($script:LastHttpStatus -ge 300 -and $script:LastHttpStatus -lt 400) {
            Stop-Safe 'REDIRECT_BLOCKED' 'Redirecionamento recusado. Confira a API local; a chave nao foi encaminhada.'
        }
        if (-not $response.IsSuccessStatusCode) {
            Stop-Safe 'HTTP_REJECTED' 'A API local rejeitou a operacao. Inspecione o status HTTP do relatorio; nao crie outra campanha.'
        }
        $json = $response.Content.ReadAsStringAsync().GetAwaiter().GetResult()
        if ([string]::IsNullOrWhiteSpace($json)) {
            Stop-Safe 'INVALID_RESPONSE' 'Resposta HTTP sem JSON valido. Inspecione o pedido existente antes de qualquer outra submissao.'
        }
        return ($json | ConvertFrom-Json)
    } finally {
        if ($null -ne $response) { $response.Dispose() }
        if ($null -ne $request) { $request.Dispose() }
        if ($null -ne $cancellation) { $cancellation.Dispose() }
    }
}

function Get-NonnegativeInteger {
    param($Object, [string]$Name)
    $value = Get-Property $Object $Name
    $number = 0L
    if (-not [long]::TryParse([string]$value, [ref]$number) -or $number -lt 0) {
        Stop-Safe 'INVALID_RUNTIME' 'O runtime nao informou os limites numericos esperados do piloto.'
    }
    return $number
}

try {
    Assert-ApiKey
    $rootUri = Get-LoopbackRoot
    Add-Type -AssemblyName System.Net.Http
    $handler = [Net.Http.HttpClientHandler]::new()
    $handler.AllowAutoRedirect = $false
    $handler.UseProxy = $false
    $handler.UseCookies = $false
    $handler.UseDefaultCredentials = $false
    $handler.PreAuthenticate = $false
    $client = [Net.Http.HttpClient]::new($handler)
    $client.Timeout = [Threading.Timeout]::InfiniteTimeSpan
    $client.MaxResponseContentBufferSize = 1048576

    $runtime = Invoke-LocalJson 'GET' 'v1/runtime'
    $enabled = Get-Property $runtime 'pilotEnabled'
    if ((Get-Property $runtime 'mode') -cne 'meta' -or
        (Get-Property $runtime 'queueMode') -cne 'sqs' -or
        $enabled -isnot [bool] -or -not $enabled) {
        Stop-Safe 'WRONG_RUNTIME' 'Runtime recusado: esta rotina exige Meta, SQS e piloto habilitado.'
    }
    $campaign = [string](Get-Property $runtime 'pilotCampaignId')
    $templateName = [string](Get-Property $runtime 'pilotTemplateName')
    $templateLanguage = [string](Get-Property $runtime 'pilotTemplateLanguage')
    $maximum = Get-NonnegativeInteger $runtime 'pilotMaxRequests'
    $used = Get-NonnegativeInteger $runtime 'pilotUsedRequests'
    $allowedCount = Get-NonnegativeInteger $runtime 'pilotAllowedRecipientsCount'
    $messagesPerSecond = Get-NonnegativeInteger $runtime 'messagesPerSecond'
    $workers = Get-NonnegativeInteger $runtime 'workers'
    if ([string]::IsNullOrWhiteSpace($campaign) -or $campaign.Length -gt 120 -or
        $campaign -match '[\x00-\x1f\x7f]' -or
        $templateName -cnotmatch '^[a-z0-9_]{1,512}$' -or
        $templateLanguage -cnotmatch '^[a-zA-Z_]{2,16}$' -or
        $maximum -lt 1 -or $maximum -gt 100 -or $used -gt $maximum -or
        $allowedCount -lt 1 -or $allowedCount -gt 5 -or
        $messagesPerSecond -lt 1 -or $workers -lt 1) {
        Stop-Safe 'INVALID_RUNTIME' 'Configuracao do piloto incompleta ou fora dos limites previstos.'
    }

    $reportsDirectory = Join-Path $PSScriptRoot 'reports'
    $null = [IO.Directory]::CreateDirectory($reportsDirectory)
    $report.mode = 'meta'
    $report.queueMode = 'sqs'
    $report.pilotEnabled = $true
    $report.pilotMaxRequests = $maximum
    $report.pilotUsedRequests = $used
    $report.pilotAllowedRecipientsCount = $allowedCount
    $report.budgetAvailable = ($used -lt $maximum)
    $report.campaignId = $campaign
    $report.templateName = $templateName
    $report.templateLanguage = $templateLanguage
    $report.messagesPerSecond = $messagesPerSecond
    $report.workers = $workers
    $reportPath = Join-Path $reportsDirectory ('pilot-preflight-' + [Guid]::NewGuid().ToString('N') + '.json')
    Write-Host ('Runtime: meta/sqs; campanha: {0}; template: {1}; idioma: {2}.' -f $campaign, $templateName, $templateLanguage)
    Write-Host ('Orcamento usado/maximo: {0}/{1}; destinatarios permitidos: {2}; mensagens/s: {3}; workers: {4}.' -f $used, $maximum, $allowedCount, $messagesPerSecond, $workers)

    if (-not [string]::IsNullOrWhiteSpace($To)) {
        if ($To -notmatch '^\+[1-9][0-9]{6,14}$') {
            Stop-Safe 'INVALID_RECIPIENT' 'To deve conter um unico destinatario no formato E164.'
        }
        $requestKey = Get-Sha256 ($utf8.GetBytes($campaign + "`n" + $To))
        $requestPath = Join-Path $reportsDirectory ('request-' + $requestKey + '.json')
        $statePath = Join-Path $reportsDirectory ('state-' + $requestKey + '.json')
        $reportPath = Join-Path $reportsDirectory ('pilot-' + $requestKey + '.json')
        $report.requestKey = $requestKey
        try {
            $requestLock = [IO.File]::Open((Join-Path $reportsDirectory ('request-' + $requestKey + '.lock')),
                [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
        } catch {
            Stop-Safe 'REQUEST_IN_USE' 'Este pedido ja esta em uso por outra execucao, ou o diretorio nao permite gravacao.'
        }
        if ([IO.File]::Exists($statePath)) {
            $state = [IO.File]::ReadAllText($statePath, $utf8) | ConvertFrom-Json
            if (-not [IO.File]::Exists($requestPath)) {
                Stop-Safe 'MISSING_REQUEST' 'O estado existe sem seu pedido original. Preserve os arquivos e inspecione a mensagem; nao recrie a campanha.'
            }
            $bodyBytes = [IO.File]::ReadAllBytes($requestPath)
            if ((Get-Sha256 $bodyBytes) -cne [string](Get-Property $state 'requestSha256')) {
                Stop-Safe 'REQUEST_CHANGED' 'O pedido salvo foi alterado. Nenhum POST sera realizado.'
            }
            $savedBody = $utf8.GetString($bodyBytes) | ConvertFrom-Json
            $savedRecipients = @(Get-Property $savedBody 'recipients')
            $savedTemplate = Get-Property $savedBody 'template'
            $savedLanguage = Get-Property $savedTemplate 'language'
            if ((Get-Property $savedBody 'campaignId') -cne $campaign -or $savedRecipients.Count -ne 1 -or
                (Get-Property $savedRecipients[0] 'phone') -cne $To -or
                (Get-Property $savedTemplate 'name') -cne $templateName -or
                (Get-Property $savedLanguage 'code') -cne $templateLanguage) {
                Stop-Safe 'REQUEST_RUNTIME_MISMATCH' 'O pedido original nao corresponde ao runtime atual. Inspecione sem criar outra campanha.'
            }
            if (-not [string]::IsNullOrWhiteSpace($ConsentReference) -and
                (Get-Property $savedRecipients[0] 'consentReference') -cne $ConsentReference) {
                Stop-Safe 'CONSENT_CHANGED' 'A referencia de consentimento difere do pedido salvo; o pedido nao sera alterado.'
            }
        } elseif ([IO.File]::Exists($requestPath)) {
            Stop-Safe 'MISSING_STATE' 'Existe um pedido salvo sem estado. Inspecione sua submissao antes de continuar; nao apague nem recrie a campanha.'
        }
    } elseif ($Send) {
        Stop-Safe 'RECIPIENT_REQUIRED' 'Use -Send com -To E164 e -ConsentReference para preparar uma unica mensagem.'
    }

    $messageId = $null
    if ($null -ne $state) {
        if ((Get-Property $state 'postAttempted') -isnot [bool]) {
            Stop-Safe 'INVALID_STATE' 'O estado local da submissao e invalido. Nenhum POST sera realizado.'
        }
        $savedId = Get-Property $state 'messageId'
        if (-not [string]::IsNullOrWhiteSpace([string]$savedId)) {
            $parsedId = [Guid]::Empty
            if (-not [Guid]::TryParse([string]$savedId, [ref]$parsedId)) {
                Stop-Safe 'INVALID_MESSAGE_ID' 'O UUID salvo e invalido. Nenhuma nova submissao sera feita.'
            }
            $messageId = $parsedId.ToString()
        } elseif ((Get-Property $state 'postAttempted') -eq $true) {
            $report.operation = 'inspection_required'
            Stop-Safe 'PREVIOUS_POST_UNCONFIRMED' 'Uma submissao anterior nao tem UUID confirmado. Inspecione a campanha/pedido no servidor; nao reenvie nem crie outra campanha.'
        }
    }

    if ($null -eq $messageId -and $Send) {
        if ([string]::IsNullOrWhiteSpace($ConsentReference) -or $ConsentReference.Length -gt 500) {
            Stop-Safe 'CONSENT_REQUIRED' 'Informe uma referencia de consentimento valida com -ConsentReference.'
        }
        if ($used -ge $maximum) {
            Stop-Safe 'PILOT_BUDGET_EXHAUSTED' 'O orcamento duravel do piloto esta esgotado. Nenhum pedido sera submetido.'
        }
        if ($null -eq $state) {
            $savedBody = [ordered]@{
                campaignId = $campaign
                template = [ordered]@{ name = $templateName; language = [ordered]@{ code = $templateLanguage } }
                expiresAt = [DateTimeOffset]::UtcNow.AddHours(4).ToString('o')
                recipients = @([ordered]@{ phone = $To; consentReference = $ConsentReference })
            }
            # Persist the exact UTF-8 bytes before any POST. Never renew expiresAt on rerun.
            $bodyBytes = $utf8.GetBytes(($savedBody | ConvertTo-Json -Depth 20 -Compress))
            $bodyFile = [IO.File]::Open($requestPath, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
            try {
                $bodyFile.Write($bodyBytes, 0, $bodyBytes.Length)
                $bodyFile.Flush($true)
            } finally {
                $bodyFile.Dispose()
            }
            $state = [pscustomobject]@{
                version = 1
                requestSha256 = Get-Sha256 $bodyBytes
                createdAt = [DateTimeOffset]::UtcNow.ToString('o')
                postAttempted = $false
                messageId = $null
                outcome = 'PREPARED'
            }
            Save-JsonAtomic $statePath $state
        }
        $expiry = [DateTimeOffset]::MinValue
        if (-not [DateTimeOffset]::TryParse([string](Get-Property $savedBody 'expiresAt'), [ref]$expiry)) {
            Stop-Safe 'INVALID_EXPIRY' 'O prazo salvo e invalido. Nenhum envio sera realizado.'
        }
        if ($expiry -le [DateTimeOffset]::UtcNow) {
            Stop-Safe 'EXPIRED_REQUEST' 'O pedido salvo expirou sem UUID confirmado. Inspecione o servidor; nao renove o prazo nem crie outra campanha.'
        }
        $state.postAttempted = $true
        $state.outcome = 'SUBMISSION_UNCONFIRMED'
        Save-JsonAtomic $statePath $state
        $report.operation = 'submit_single_message'
        $report.postAttemptedThisRun = $true
        $script:FailureCode = 'POST_UNCONFIRMED'
        $script:FailureMessage = 'O POST nao teve confirmacao valida. Preserve o pedido e inspecione o servidor; nao reenvie nem crie outra campanha.'
        $submission = Invoke-LocalJson 'POST' 'v1/messages' $bodyBytes
        $ids = @(Get-Property $submission 'messageIds')
        $parsedId = [Guid]::Empty
        if ((Get-Property $submission 'mode') -cne 'meta' -or
            [int](Get-Property $submission 'requested') -ne 1 -or $ids.Count -ne 1 -or
            -not [Guid]::TryParse([string]$ids[0], [ref]$parsedId)) {
            Stop-Safe 'POST_RESPONSE_UNCONFIRMED' 'A resposta nao confirmou um unico UUID. Inspecione o pedido original sem reenvia-lo.'
        }
        $messageId = $parsedId.ToString()
        $state.messageId = $messageId
        $state.outcome = 'QUEUED'
        Save-JsonAtomic $statePath $state
    }

    if ($null -eq $messageId) {
        if ($used -ge $maximum) {
            $report.outcome = 'PREFLIGHT_BUDGET_EXHAUSTED'
            Write-Host 'Preflight concluido: orcamento do piloto esgotado. Nenhum POST foi realizado.'
        } else {
            $report.outcome = 'PREFLIGHT_ONLY'
            Write-Host 'Preflight concluido. Nenhum POST foi realizado. Para submeter, use -Send com os dados autorizados.'
        }
    } else {
        $report.operation = 'monitor_existing_message'
        $report.messageId = $messageId
        $report.outcome = 'AWAITING_DELIVERY'
        Write-Host ('UUID em acompanhamento: ' + $messageId)
        $script:FailureCode = 'MONITOR_INTERRUPTED'
        $script:FailureMessage = 'A consulta foi interrompida. O UUID foi preservado; execute novamente para consultar por GET, sem novo POST.'
        $watch = [Diagnostics.Stopwatch]::StartNew()
        $terminal = $false
        while ($watch.Elapsed.TotalSeconds -lt $TimeoutSeconds) {
            $remainingMs = [int][Math]::Max(1, [Math]::Floor(($TimeoutSeconds - $watch.Elapsed.TotalSeconds) * 1000))
            $message = Invoke-LocalJson 'GET' ('v1/messages/' + $messageId) $null ([Math]::Min(15000, $remainingMs))
            if (([string](Get-Property $message 'id')) -ine $messageId -or
                (Get-Property $message 'campaignId') -cne $campaign) {
                Stop-Safe 'MESSAGE_IDENTITY_MISMATCH' 'A consulta retornou uma identidade diferente. Acompanhamento interrompido.'
            }
            $status = [string](Get-Property $message 'status')
            if ($status -cnotin @('PENDING', 'RETRY', 'SUBMITTING', 'ACCEPTED', 'SENT', 'DELIVERED', 'READ', 'FAILED', 'UNKNOWN', 'EXPIRED')) {
                Stop-Safe 'INVALID_STATUS' 'A API retornou um estado de mensagem desconhecido.'
            }
            $report.lastStatus = $status
            $report.attemptCount = Get-NonnegativeInteger $message 'attemptCount'
            $report.providerIdPresent = -not [string]::IsNullOrWhiteSpace([string](Get-Property $message 'providerId'))
            if ($status -cin @('DELIVERED', 'READ')) {
                $report.outcome = 'DELIVERY_CONFIRMED'
                Write-Host 'Entrega confirmada por estado de webhook.'
                $terminal = $true
            } elseif ($status -cin @('FAILED', 'UNKNOWN', 'EXPIRED')) {
                $report.outcome = $status
                Write-Host 'A mensagem encerrou em estado que exige inspecao. Nenhum reenvio foi feito.'
                $exitCode = 2
                $terminal = $true
            }
            Save-JsonAtomic $reportPath $report
            if ($terminal) { break }
            $remainingMs = [int][Math]::Floor(($TimeoutSeconds - $watch.Elapsed.TotalSeconds) * 1000)
            if ($remainingMs -gt 0) { Start-Sleep -Milliseconds ([Math]::Min(2000, $remainingMs)) }
        }
        if (-not $terminal) {
            if ($report.lastStatus -cin @('ACCEPTED', 'SENT')) {
                $report.outcome = 'ACCEPTED_WITHOUT_DELIVERY_CONFIRMATION'
            } else {
                $report.outcome = 'MONITOR_TIMEOUT'
            }
            Write-Host 'Prazo de consulta encerrado sem confirmacao de entrega. Uma nova execucao com o mesmo destinatario consultara o UUID existente.'
            $exitCode = 3
        }
    }
} catch {
    $report.outcome = $script:FailureCode
    $report.httpStatus = $script:LastHttpStatus
    [Console]::Error.WriteLine($script:FailureMessage)
    $exitCode = 1
} finally {
    if ($null -ne $reportPath) {
        try {
            Save-JsonAtomic $reportPath $report
            Write-Host ('Resultado: {0}; ultimo estado: {1}.' -f $report.outcome, $report.lastStatus)
            Write-Host ('Relatorio local: ' + $reportPath)
        } catch {
            [Console]::Error.WriteLine('Nao foi possivel gravar o relatorio. Preserve os arquivos existentes e inspecione antes de qualquer envio.')
            $exitCode = 1
        }
    }
    if ($null -ne $requestLock) { $requestLock.Dispose() }
    if ($null -ne $client) { $client.Dispose() }
    elseif ($null -ne $handler) { $handler.Dispose() }
}
exit $exitCode
