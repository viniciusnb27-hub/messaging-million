#requires -Version 5.1
<#
.SYNOPSIS
Enfileira um pequeno lote sintetico em SQS+mock ou monitora uma campanha existente.
.DESCRIPTION
Aceita somente uma raiz HTTP(S) com IP literal 127.0.0.1 ou [::1].
Confirma mock/sqs em /v1/runtime, nunca segue redirects e nunca repete POST.
Fornecer -CampaignId torna a execucao somente leitura, mesmo com -EnqueueOnly.
Cada execucao grava seus proprios arquivos em homologacao/reports.
.EXAMPLE
& .\homologacao\teste-sqs-mock.ps1 -Total 100
.EXAMPLE
& .\homologacao\teste-sqs-mock.ps1 -Total 100 -EnqueueOnly
.EXAMPLE
& .\homologacao\teste-sqs-mock.ps1 -CampaignId 'sqs-mock-COPIE-O-ID-DO-RELATORIO'
#>
[CmdletBinding()]
param(
    [string]$BaseUrl = 'http://127.0.0.1:8081',
    [string]$ApiKey = $env:APP_API_KEY,
    [ValidateRange(1, 1000)]
    [int]$Total = 100,
    [switch]$EnqueueOnly,
    [string]$CampaignId,
    [ValidateRange(1, 3600)]
    [int]$TimeoutSeconds = 180
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Net.Http

function Assert-LocalRoot {
    param([string]$Value)
    # Inspect the original text before Uri canonicalization: no DNS names,
    # userinfo, shortened IP notation, encoded hosts, path, query or fragment.
    if ([string]::IsNullOrWhiteSpace($Value) -or
        $Value -notmatch '\Ahttps?://(?:127\.0\.0\.1|\[::1\])(?::[0-9]{1,5})?/?\z') {
        throw 'BaseUrl deve ser somente a raiz HTTP(S) de 127.0.0.1 ou [::1], com porta opcional.'
    }
    $parsed = $null
    if (-not [Uri]::TryCreate($Value, [UriKind]::Absolute, [ref]$parsed) -or
        -not $parsed.IsLoopback -or $parsed.Port -lt 1 -or $parsed.Port -gt 65535 -or
        $parsed.AbsolutePath -ne '/' -or $parsed.UserInfo -ne '' -or
        $parsed.Query -ne '' -or $parsed.Fragment -ne '') {
        throw 'BaseUrl local invalida. Caminhos, credenciais, queries e fragments nao sao aceitos.'
    }
    return $parsed
}

function Assert-StrongApiKey {
    param([string]$Value)
    if ([string]::IsNullOrEmpty($Value) -or $Value.Length -lt 32 -or $Value.Length -gt 512 -or
        $Value -match '[^\x21-\x7e]') {
        throw 'APP_API_KEY deve conter de 32 a 512 caracteres ASCII visiveis, sem espacos.'
    }
    $placeholder = '(?i)(change.?me|change.?before|replace.?me|placeholder|your.?api.?key|your.?secret|example.?key|local.?development|sua.?chave|troque.?aqui|preencha)'
    if ($Value -match $placeholder -or $Value -match '^(.+)\1+$') {
        throw 'APP_API_KEY parece placeholder ou padrao repetido. Use um segredo aleatorio proprio.'
    }
    $distinct = @($Value.ToCharArray() | Select-Object -Unique).Count
    if ($distinct -lt 8) {
        throw 'APP_API_KEY tem pouca variedade. Use um segredo aleatorio proprio.'
    }
}

function Write-JsonAudit {
    param([string]$Path, [object]$Value)
    $json = $Value | ConvertTo-Json -Depth 12
    $temporary = $Path + '.tmp-' + [Guid]::NewGuid().ToString('N')
    try {
        [IO.File]::WriteAllText($temporary, $json, [Text.UTF8Encoding]::new($false))
        Move-Item -LiteralPath $temporary -Destination $Path -Force
    }
    finally {
        if (Test-Path -LiteralPath $temporary) {
            Remove-Item -LiteralPath $temporary -Force -ErrorAction SilentlyContinue
        }
    }
}

function Get-RequiredJsonField {
    param([object]$Value, [string]$Name)
    if ($Value -is [System.Collections.IDictionary]) {
        if (-not $Value.Contains($Name)) {
            throw 'Resposta da API local sem um campo obrigatorio.'
        }
        return $Value[$Name]
    }
    if ($null -eq $Value -or $null -eq $Value.PSObject.Properties[$Name]) {
        throw 'Resposta da API local sem um campo obrigatorio.'
    }
    return $Value.PSObject.Properties[$Name].Value
}

function Invoke-LocalJson {
    param(
        [System.Net.Http.HttpClient]$Client,
        [Uri]$Root,
        [string]$Method,
        [string]$RelativePath,
        [string]$Body,
        [double]$RequestTimeoutSeconds = 20
    )
    $request = $null
    $response = $null
    $cancellation = $null
    try {
        $uri = [Uri]::new($Root, $RelativePath)
        if ($uri.Scheme -ne $Root.Scheme -or $uri.Authority -ne $Root.Authority) {
            throw 'A requisicao tentou sair da origem local validada.'
        }
        $request = [System.Net.Http.HttpRequestMessage]::new([System.Net.Http.HttpMethod]::new($Method), $uri)
        if ($Method -eq 'POST') {
            $request.Content = [System.Net.Http.StringContent]::new($Body, [Text.Encoding]::UTF8, 'application/json')
        }
        $cancellation = [System.Threading.CancellationTokenSource]::new()
        $milliseconds = [int][Math]::Max(1, [Math]::Ceiling($RequestTimeoutSeconds * 1000))
        $cancellation.CancelAfter($milliseconds)
        try {
            $response = $Client.SendAsync($request, [System.Net.Http.HttpCompletionOption]::ResponseContentRead,
                $cancellation.Token).GetAwaiter().GetResult()
        }
        catch {
            throw 'Falha de conexao ou timeout na API local. O corpo e os headers da resposta nao foram expostos.'
        }
        $code = [int]$response.StatusCode
        if ($code -ge 300 -and $code -le 399) {
            throw ('Redirect HTTP {0} recusado. Nenhum redirect foi seguido.' -f $code)
        }
        if ($code -lt 200 -or $code -ge 300) {
            throw ('API local retornou HTTP {0}. O corpo da resposta nao foi exposto.' -f $code)
        }
        try {
            $text = $response.Content.ReadAsStringAsync().GetAwaiter().GetResult()
            $decoded = $text | ConvertFrom-Json
        }
        catch {
            throw 'Resposta JSON da API local invalida ou incompleta.'
        }
        if ($null -eq $decoded) {
            throw 'Resposta JSON vazia da API local.'
        }
        return $decoded
    }
    finally {
        if ($null -ne $response) { $response.Dispose() }
        if ($null -ne $request) { $request.Dispose() }
        if ($null -ne $cancellation) { $cancellation.Dispose() }
    }
}

function Assert-MockSqsRuntime {
    param([System.Net.Http.HttpClient]$Client, [Uri]$Root)
    $runtime = Invoke-LocalJson -Client $Client -Root $Root -Method 'GET' -RelativePath 'v1/runtime'
    $mode = Get-RequiredJsonField $runtime 'mode'
    $queueMode = Get-RequiredJsonField $runtime 'queueMode'
    if ($mode -cne 'mock' -or $queueMode -cne 'sqs') {
        throw 'Runtime recusado: este script exige exatamente mode=mock e queueMode=sqs.'
    }
}

function Convert-SafeStats {
    param([object]$Value)
    if ($null -eq $Value) { throw 'Estatisticas vazias da API local.' }
    $names = @('PENDING', 'SUBMITTING', 'RETRY', 'ACCEPTED', 'SENT', 'DELIVERED', 'READ', 'FAILED', 'UNKNOWN', 'EXPIRED')
    foreach ($name in $names) {
        [void](Get-RequiredJsonField -Value $Value -Name $name)
    }
    $safe = [ordered]@{}
    foreach ($name in $names) { $safe[$name] = [long]0 }
    [long]$sum = 0
    $properties = if ($Value -is [System.Collections.IDictionary]) {
        foreach ($key in $Value.Keys) {
            [pscustomobject]@{ Name = [string]$key; Value = $Value[$key] }
        }
    }
    else { $Value.PSObject.Properties }
    foreach ($property in $properties) {
        if ($names -cnotcontains $property.Name) {
            throw 'Estatisticas contem estado desconhecido. Inspecione a versao da API.'
        }
        [long]$number = 0
        if (-not [long]::TryParse([string]$property.Value, [Globalization.NumberStyles]::None,
                [Globalization.CultureInfo]::InvariantCulture, [ref]$number) -or
            $number -lt 0 -or $number -gt ([long]::MaxValue - $sum)) {
            throw 'Estatisticas contem contagem invalida.'
        }
        $safe[$property.Name] = $number
        $sum += $number
    }
    return [pscustomobject]@{ Counts = $safe; Total = $sum }
}

$client = $null
$handler = $null
$report = $null
$reportPath = $null
$runDirectory = $null
$phase = 'PREFLIGHT'
$exitCode = 1
$monitorOnly = $PSBoundParameters.ContainsKey('CampaignId')

try {
    $rootUri = Assert-LocalRoot $BaseUrl
    Assert-StrongApiKey $ApiKey
    if ($monitorOnly) {
        if ([string]::IsNullOrWhiteSpace($CampaignId) -or $CampaignId.Length -gt 120 -or
            $CampaignId -match '[\x00-\x1f\x7f]') {
            throw 'CampaignId deve ser nao vazio, ter ate 120 caracteres e nao conter controles.'
        }
    }
    else {
        $CampaignId = 'sqs-mock-' + [Guid]::NewGuid().ToString('N')
    }

    $runId = [DateTime]::UtcNow.ToString('yyyyMMddTHHmmssfffZ', [Globalization.CultureInfo]::InvariantCulture) + '-' + [Guid]::NewGuid().ToString('N')
    $reportsRoot = Join-Path $PSScriptRoot 'reports'
    $runDirectory = Join-Path $reportsRoot ('sqs-mock-' + $runId)
    [void][IO.Directory]::CreateDirectory($runDirectory)
    $reportPath = Join-Path $runDirectory 'summary.json'
    $report = [ordered]@{
        runId = $runId
        startedAt = [DateTime]::UtcNow.ToString('o')
        finishedAt = $null
        baseUrl = $rootUri.AbsoluteUri
        operation = $(if ($monitorOnly) { 'MONITOR_ONLY' } else { 'NEW_SYNTHETIC_CAMPAIGN' })
        campaignId = $CampaignId
        requestedTotal = $(if ($monitorOnly) { $null } else { $Total })
        mode = $null
        queueMode = $null
        expiresAt = $null
        acceptedCount = 0
        batches = [System.Collections.Generic.List[object]]::new()
        outcome = 'PREFLIGHT'
        pollCount = 0
        lastStats = $null
        note = 'No API key or HTTP headers are stored. Request bodies contain synthetic fixtures only.'
    }
    Write-JsonAudit $reportPath $report

    $handler = [System.Net.Http.HttpClientHandler]::new()
    $handler.AllowAutoRedirect = $false
    $handler.UseProxy = $false
    $handler.UseCookies = $false
    $handler.UseDefaultCredentials = $false
    $client = [System.Net.Http.HttpClient]::new($handler, $false)
    $client.Timeout = [System.Threading.Timeout]::InfiniteTimeSpan
    $client.MaxResponseContentBufferSize = 1048576
    $client.DefaultRequestHeaders.Add('X-API-Key', $ApiKey)
    $client.DefaultRequestHeaders.Accept.Add([System.Net.Http.Headers.MediaTypeWithQualityHeaderValue]::new('application/json'))

    Assert-MockSqsRuntime -Client $client -Root $rootUri
    $report.mode = 'mock'
    $report.queueMode = 'sqs'
    $report.outcome = 'RUNTIME_VERIFIED'
    Write-JsonAudit $reportPath $report
    Write-Host 'Runtime confirmado: mock/sqs. Nenhuma chamada direta ao WhatsApp sera feita por este script.'
    Write-Host ('Campanha: {0}' -f $CampaignId)
    Write-Host ('Relatorio: {0}' -f $reportPath)

    if (-not $monitorOnly) {
        $expiresAt = [DateTime]::UtcNow.AddHours(4).ToString('o', [Globalization.CultureInfo]::InvariantCulture)
        $report.expiresAt = $expiresAt
        # Each area uses only the fictional 555-0100 through 555-0199 fixture range.
        $areaCodes = @('202', '212', '213', '312', '415', '617', '702', '305', '404', '206')
        $allIds = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        for ($offset = 0; $offset -lt $Total; $offset += 500) {
            $phase = 'PREPARING_BATCH'
            $size = [Math]::Min(500, $Total - $offset)
            $batchNumber = [int]($offset / 500) + 1
            $recipients = [System.Collections.Generic.List[object]]::new()
            for ($i = $offset; $i -lt ($offset + $size); $i++) {
                $area = $areaCodes[[int][Math]::Floor($i / 100)]
                $line = (100 + ($i % 100)).ToString('D4', [Globalization.CultureInfo]::InvariantCulture)
                $recipients.Add([ordered]@{
                    phone = '+1' + $area + '555' + $line
                    consentReference = 'synthetic-sqs-mock-only/' + $CampaignId + '/' + ($i + 1)
                })
            }
            $payload = [ordered]@{
                campaignId = $CampaignId
                template = [ordered]@{ name = 'synthetic_sqs_test'; language = [ordered]@{ code = 'en_US' } }
                expiresAt = $expiresAt
                recipients = @($recipients.ToArray())
            }
            $body = $payload | ConvertTo-Json -Depth 8
            $bodyName = 'request-{0:D3}.json' -f $batchNumber
            $bodyPath = Join-Path $runDirectory $bodyName
            # This exact body is durable before any attempt to send it.
            [IO.File]::WriteAllText($bodyPath, $body, [Text.UTF8Encoding]::new($false))
            $batchReport = [ordered]@{
                batch = $batchNumber; requested = $size; bodyFile = $bodyName
                state = 'PREPARED'; responseFile = $null
            }
            $report.batches.Add($batchReport)
            Write-JsonAudit $reportPath $report
            Assert-MockSqsRuntime -Client $client -Root $rootUri

            $phase = 'POST_OUTCOME_UNCONFIRMED'
            $batchReport.state = 'POST_STARTED'
            $report.outcome = 'POST_OUTCOME_UNCONFIRMED'
            Write-JsonAudit $reportPath $report
            # Intentionally exactly one POST per prepared batch: no retry or resend.
            $accepted = Invoke-LocalJson -Client $client -Root $rootUri -Method 'POST' -RelativePath 'v1/messages' -Body $body
            $acceptedMode = Get-RequiredJsonField $accepted 'mode'
            $acceptedRequested = Get-RequiredJsonField $accepted 'requested'
            $messageIds = @(Get-RequiredJsonField $accepted 'messageIds')
            if ($acceptedMode -cne 'mock' -or [string]$acceptedRequested -cne [string]$size -or $messageIds.Count -ne $size) {
                throw 'Resposta de importacao inesperada. Nenhum lote sera repetido automaticamente.'
            }
            $safeIds = [System.Collections.Generic.List[string]]::new()
            foreach ($value in $messageIds) {
                $parsedId = [Guid]::Empty
                if (-not [Guid]::TryParse([string]$value, [ref]$parsedId) -or -not $allIds.Add($parsedId.ToString('D'))) {
                    throw 'Resposta de importacao com IDs invalidos ou duplicados. Inspecione a mesma campanha.'
                }
                $safeIds.Add($parsedId.ToString('D'))
            }
            $responseName = 'accepted-{0:D3}.json' -f $batchNumber
            Write-JsonAudit (Join-Path $runDirectory $responseName) ([ordered]@{
                campaignId = $CampaignId; mode = 'mock'; requested = $size; messageIds = @($safeIds.ToArray())
            })
            $batchReport.state = 'ACCEPTED'
            $batchReport.responseFile = $responseName
            $report.acceptedCount += $size
            $report.outcome = 'ENQUEUED'
            $phase = 'BETWEEN_BATCHES'
            Write-JsonAudit $reportPath $report
            Write-Host ('Lote {0}: {1} mensagens aceitas pela API mock.' -f $batchNumber, $size)
        }
    }
    else {
        Write-Host 'CampaignId fornecido: modo somente monitoramento; nenhum POST sera enviado.'
    }

    if ($EnqueueOnly -and -not $monitorOnly) {
        $report.outcome = 'ENQUEUED_NOT_MONITORED'
        $report.note = 'Aceite pela API nao comprova entrega. Retome com -CampaignId usando este mesmo ID.'
        $exitCode = 0
    }
    else {
        $phase = 'MONITORING'
        $report.outcome = 'MONITORING'
        Write-JsonAudit $reportPath $report
        $statsPath = 'v1/campaigns/' + [Uri]::EscapeDataString($CampaignId) + '/stats'
        $timer = [Diagnostics.Stopwatch]::StartNew()
        $completed = $false
        while ($timer.Elapsed.TotalSeconds -lt $TimeoutSeconds) {
            $remaining = $TimeoutSeconds - $timer.Elapsed.TotalSeconds
            if ($remaining -le 0) { break }
            $rawStats = Invoke-LocalJson -Client $client -Root $rootUri -Method 'GET' -RelativePath $statsPath -RequestTimeoutSeconds ([Math]::Min(15.0, $remaining))
            $stats = Convert-SafeStats $rawStats
            $counts = $stats.Counts
            $report.pollCount++
            $report.lastStats = $counts
            Write-JsonAudit $reportPath $report
            if (-not $monitorOnly -and $stats.Total -gt $Total) {
                throw 'A campanha tem mais mensagens que o lote esperado. Investigue o mesmo ID.'
            }
            [long]$outstanding = $counts.PENDING + $counts.SUBMITTING + $counts.RETRY + $counts.ACCEPTED + $counts.SENT
            [long]$issues = $counts.FAILED + $counts.UNKNOWN + $counts.EXPIRED
            [long]$delivered = $counts.DELIVERED + $counts.READ
            Write-Host ('Total={0}; delivered/read={1}; em andamento={2}; failed/unknown/expired={3}.' -f $stats.Total, $delivered, $outstanding, $issues)
            if ($stats.Total -gt 0 -and $outstanding -eq 0 -and ($monitorOnly -or $stats.Total -eq $Total)) {
                $completed = $true
                if ($issues -eq 0) {
                    $report.outcome = 'COMPLETED_MOCK'
                    $report.note = 'Entrega simulada concluida. Isto nao comprova capacidade nem entrega real no WhatsApp.'
                    $exitCode = 0
                }
                else {
                    $report.outcome = 'COMPLETED_WITH_ISSUES'
                    $report.note = 'Ha FAILED, UNKNOWN ou EXPIRED. Inspecione esta campanha; nao crie outra para repetir mensagens.'
                    $exitCode = 3
                }
                break
            }
            $sleepMilliseconds = [int][Math]::Min(2000, [Math]::Max(0, ($TimeoutSeconds - $timer.Elapsed.TotalSeconds) * 1000))
            if ($sleepMilliseconds -gt 0) { Start-Sleep -Milliseconds $sleepMilliseconds }
        }
        $timer.Stop()
        if (-not $completed) {
            $report.outcome = 'MONITOR_TIMEOUT'
            $report.note = 'Prazo de monitoramento encerrado. Continue somente com -CampaignId; nenhuma mensagem foi reenviada.'
            $exitCode = 2
        }
    }
}
catch {
    # Never print arbitrary exception text, response bodies, request headers or keys.
    if ($null -ne $report) {
        if ($phase -eq 'POST_OUTCOME_UNCONFIRMED') {
            $report.outcome = 'POST_OUTCOME_UNCONFIRMED'
            $report.note = 'O POST pode ter sido aceito. Inspecione a campanha e os bodies gravados; use somente -CampaignId. Nao repita o POST nem crie outra campanha sem reconciliar.'
        }
        else {
            $report.outcome = 'STOPPED_WITH_ERROR'
            $report.note = 'Execucao interrompida na fase ' + $phase + '. Confira chave, raiz local, runtime mock/sqs e disponibilidade. Se houver lotes aceitos, continue com o mesmo CampaignId.'
        }
        Write-Warning $report.note
    }
    else {
        Write-Warning 'Preflight recusado. Confira BaseUrl loopback, APP_API_KEY forte e CampaignId. Nenhum POST foi enviado.'
    }
    $exitCode = 1
}
finally {
    if ($null -ne $client) { $client.Dispose() }
    if ($null -ne $handler) { $handler.Dispose() }
    if ($null -ne $report -and $null -ne $reportPath) {
        $report.finishedAt = [DateTime]::UtcNow.ToString('o')
        try {
            Write-JsonAudit $reportPath $report
            Write-Host ('Resultado: {0}. Relatorio: {1}' -f $report.outcome, $reportPath)
        }
        catch {
            Write-Warning 'Nao foi possivel finalizar o relatorio. Preserve os arquivos ja gravados e inspecione a mesma campanha.'
            $exitCode = 1
        }
    }
}

exit $exitCode
