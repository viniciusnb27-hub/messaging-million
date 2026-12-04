#requires -Version 5.1
<#
Teste HTTP da aplicacao Messaging Million, exclusivamente em mock/fila local.
Exemplo: powershell -NoProfile -File .\teste-carga-local.ps1 -Total 5000
O cronometro inclui importacao e processamento; nao mede WhatsApp ou SQS reais.
Um GET final de diagnostico pode acrescentar ate o timeout HTTP configurado.
O deadline depende de o processo executar; nao impede suspensao do computador.
-KeepAwake solicita ao Windows impedir suspensao por inatividade durante o teste.
O pedido e temporario; nao altera o plano de energia nem impede suspensao manual.
Cada execucao cria uma campanha nova. Os registros permanecem no banco.
Interromper este script nao cancela mensagens ja enfileiradas.
#>
[CmdletBinding()]
param(
    [ValidateRange(1, 1000000)][int]$Total = 5000,
    [ValidateRange(1, 500)][int]$BatchSize = 500,
    [string]$BaseUrl = 'http://127.0.0.1:8080',
    [string]$ApiKey = $env:APP_API_KEY,
    [ValidateRange(0, 259200)][int]$TimeoutSeconds = 0,
    [switch]$KeepAwake
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$uri = [Uri]$BaseUrl
if (-not $uri.IsAbsoluteUri -or $uri.Scheme -notin @('http', 'https') -or
    $uri.Host -notin @('127.0.0.1', 'localhost', '[::1]', '::1') -or
    $uri.UserInfo -or $uri.Query -or $uri.Fragment -or $uri.AbsolutePath -ne '/') {
    throw 'BaseUrl deve apontar para a raiz da API no computador local.'
}
$BaseUrl = $BaseUrl.TrimEnd('/')
if ([string]::IsNullOrWhiteSpace($ApiKey)) {
    $ApiKey = 'local-development-key-change-before-deploy'
}
$headers = @{ 'X-API-Key' = $ApiKey }
$http = @{ Headers = $headers; MaximumRedirection = 0 }
$runtime = Invoke-RestMethod -Uri "$BaseUrl/v1/runtime" @http -TimeoutSec 60
if ($runtime.mode -ne 'mock' -or $runtime.queueMode -ne 'local') {
    throw 'Teste interrompido: exige mode=mock e queueMode=local. Nenhuma campanha foi enviada.'
}
$rate = [double]$runtime.messagesPerSecond
if ($rate -le 0) { throw 'Taxa configurada invalida.' }
if ($TimeoutSeconds -eq 0) {
    $TimeoutSeconds = [int][Math]::Min(259200,
        [Math]::Max(300, [Math]::Ceiling($Total / $rate * 3) + 120))
}

$campaignId = 'load-local-' + [Guid]::NewGuid().ToString('N')
$expiresAt = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds + 3600).ToString('o')
$reportDir = Join-Path (Get-Location).Path 'reports'
[void](New-Item -ItemType Directory -Path $reportDir -Force)
$reportPath = Join-Path $reportDir ($campaignId + '.json')
$accepted = 0
$stats = $null
$completed = $false
$failure = $null
$ingestionSeconds = $null
$statsObservedAtUtc = $null
$statsObservedAtElapsed = $null
$finalSnapshotFresh = $false
$finalSnapshotError = $null
$completionObservedAtUtc = $null
$completionObservedElapsedSeconds = $null
$keepAwakeAcquired = $false
$keepAwakeAcquiredAtUtc = $null
$keepAwakeReleasedAtUtc = $null
$keepAwakeReleaseError = $null
$clockGaps = New-Object 'System.Collections.Generic.List[object]'
$startedAt = [DateTime]::UtcNow.ToString('o')
$clock = [Diagnostics.Stopwatch]::StartNew()
$checkpointElapsed = 0.0
$checkpointUtc = $startedAt

function Add-ObservedClockGap {
    param([string]$Phase, [double]$ElapsedSeconds, [double]$ExpectedSeconds,
          [string]$FromUtc, [string]$ToUtc)
    if ($ElapsedSeconds -gt ($ExpectedSeconds + 5)) {
        [void]$clockGaps.Add([ordered]@{
            phase = $Phase; previousAtUtc = $FromUtc; observedAtUtc = $ToUtc
            observedSeconds = [Math]::Round($ElapsedSeconds, 3)
            expectedMaximumSeconds = $ExpectedSeconds
        })
    }
}

function Get-RemainingHttpTimeout {
    $remaining = $TimeoutSeconds - $clock.Elapsed.TotalSeconds
    if ($remaining -le 0) { throw 'Tempo limite atingido antes da proxima requisicao.' }
    return [int][Math]::Max(1, [Math]::Min(60, [Math]::Ceiling($remaining)))
}

function Invoke-ObservedRequest {
    param([string]$Path, [int]$RequestTimeout, [string]$Method = 'Get', [string]$Body)
    $requestStart = $clock.Elapsed.TotalSeconds
    $requestUtc = [DateTime]::UtcNow.ToString('o')
    try {
        if ($PSBoundParameters.ContainsKey('Body')) {
            Invoke-RestMethod -Uri "$BaseUrl$Path" @http -TimeoutSec $RequestTimeout `
                -Method $Method -ContentType 'application/json' -Body $Body
        } else {
            Invoke-RestMethod -Uri "$BaseUrl$Path" @http -TimeoutSec $RequestTimeout -Method $Method
        }
    } finally {
        Add-ObservedClockGap -Phase 'http_request' `
            -ElapsedSeconds ($clock.Elapsed.TotalSeconds - $requestStart) -ExpectedSeconds $RequestTimeout `
            -FromUtc $requestUtc -ToUtc ([DateTime]::UtcNow.ToString('o'))
        $script:checkpointElapsed = $clock.Elapsed.TotalSeconds
        $script:checkpointUtc = [DateTime]::UtcNow.ToString('o')
    }
}

Write-Host "Campanha: $campaignId"
Write-Host "Modo mock/local. Total: $Total. Taxa configurada: $rate/s."

try {
    # Acquire only after the loopback and mock/local runtime guards succeeded.
    # Any failure here aborts before the first POST.
    if ($KeepAwake) {
        if ([Environment]::OSVersion.Platform -ne [PlatformID]::Win32NT) {
            throw '-KeepAwake exige Windows. Nenhuma campanha foi importada.'
        }
        if (-not ('MessagingMillion.LocalLoadPower' -as [type])) {
            Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
namespace MessagingMillion {
    public static class LocalLoadPower {
        [DllImport("kernel32.dll")]
        public static extern uint SetThreadExecutionState(uint flags);
    }
}
'@
        }
        $previousExecutionState = [MessagingMillion.LocalLoadPower]::SetThreadExecutionState([uint32]2147483649)
        if ($previousExecutionState -eq 0) {
            throw 'Windows recusou o pedido temporario para evitar inatividade. Nenhuma campanha foi importada.'
        }
        $keepAwakeAcquired = $true
        $keepAwakeAcquiredAtUtc = [DateTime]::UtcNow.ToString('o')
        Write-Host 'KeepAwake ativo neste processo; suspensao manual, tampa e reinicializacao continuam possiveis.'
    }
    for ($offset = 0; $offset -lt $Total; $offset += $BatchSize) {
        Add-ObservedClockGap -Phase 'between_import_requests_or_console' `
            -ElapsedSeconds ($clock.Elapsed.TotalSeconds - $checkpointElapsed) -ExpectedSeconds 5 `
            -FromUtc $checkpointUtc -ToUtc ([DateTime]::UtcNow.ToString('o'))
        if ($clock.Elapsed.TotalSeconds -ge $TimeoutSeconds) {
            throw 'Tempo limite atingido durante a importacao.'
        }
        $end = [Math]::Min($offset + $BatchSize, $Total)
        $recipients = @(
            for ($i = $offset; $i -lt $end; $i++) {
                # Identificadores sinteticos que passam na validacao de formato.
                # Nao usar estes valores para qualquer envio real.
                @{ phone = '+1999' + $i.ToString('D9'); consentReference = 'synthetic-load-test' }
            }
        )
        $payload = @{
            campaignId = $campaignId
            template = @{ name = 'local_load_test'; language = @{ code = 'pt_BR' } }
            expiresAt = $expiresAt
            recipients = $recipients
        } | ConvertTo-Json -Depth 10 -Compress

        $response = Invoke-ObservedRequest -Method Post -Path '/v1/messages' -Body $payload `
            -RequestTimeout (Get-RemainingHttpTimeout)
        if ($response.mode -ne 'mock' -or [int]$response.requested -ne $recipients.Count -or
            @($response.messageIds).Count -ne $recipients.Count) {
            throw 'Resposta de importacao inesperada; consulte a campanha no relatorio.'
        }
        $accepted += [int]$response.requested
        if ($clock.Elapsed.TotalSeconds -ge $TimeoutSeconds) {
            throw 'Tempo limite atingido apos a resposta de importacao; lote confirmado foi contabilizado.'
        }
        $checkpointElapsed = $clock.Elapsed.TotalSeconds
        $checkpointUtc = [DateTime]::UtcNow.ToString('o')
        Write-Progress -Activity 'Importando mensagens ficticias' `
            -Status "$accepted de $Total" -PercentComplete (100.0 * $accepted / $Total)
    }
    $ingestionSeconds = $clock.Elapsed.TotalSeconds
    Write-Progress -Activity 'Importando mensagens ficticias' -Completed

    while ($clock.Elapsed.TotalSeconds -lt $TimeoutSeconds) {
        Add-ObservedClockGap -Phase 'between_status_requests_or_console' `
            -ElapsedSeconds ($clock.Elapsed.TotalSeconds - $checkpointElapsed) -ExpectedSeconds 2 `
            -FromUtc $checkpointUtc -ToUtc ([DateTime]::UtcNow.ToString('o'))
        $stats = Invoke-ObservedRequest -Path "/v1/campaigns/$campaignId/stats" `
            -RequestTimeout (Get-RemainingHttpTimeout)
        $statsObservedAtUtc = [DateTime]::UtcNow.ToString('o')
        $statsObservedAtElapsed = $clock.Elapsed.TotalSeconds
        $checkpointElapsed = $statsObservedAtElapsed
        $checkpointUtc = $statsObservedAtUtc
        if ($clock.Elapsed.TotalSeconds -ge $TimeoutSeconds) {
            throw 'Tempo limite atingido apos a consulta; veja o horario da ultima leitura no relatorio.'
        }
        $delivered = [long]$stats.DELIVERED + [long]$stats.READ
        $failed = [long]$stats.FAILED + [long]$stats.UNKNOWN + [long]$stats.EXPIRED
        $allStates = [long]0
        foreach ($property in $stats.PSObject.Properties) { $allStates += [long]$property.Value }
        $terminalSnapshot = $delivered + $failed -ge $Total
        if ($terminalSnapshot) {
            # Success belongs to this pre-deadline HTTP observation. The final
            # diagnostic GET must never turn a failed/late run into a success.
            $completed = ($accepted -eq $Total -and $delivered -eq $Total -and
                $failed -eq 0 -and $allStates -eq $Total -and
                $statsObservedAtElapsed -lt $TimeoutSeconds)
            if ($completed) {
                $completionObservedAtUtc = $statsObservedAtUtc
                $completionObservedElapsedSeconds = $statsObservedAtElapsed
            }
        }
        Write-Progress -Activity 'Processando mensagens ficticias' `
            -Status "$delivered entregues; $failed falhas/incertas/expiradas" `
            -PercentComplete ([Math]::Min(100, 100.0 * ($delivered + $failed) / $Total))
        if ($terminalSnapshot) { break }
        $remaining = $TimeoutSeconds - $clock.Elapsed.TotalSeconds
        if ($remaining -gt 0) {
            Start-Sleep -Milliseconds ([int][Math]::Min(2000, $remaining * 1000))
        }
    }
    if (-not $completed) {
        throw 'A campanha nao terminou com todas as entregas simuladas dentro do criterio esperado.'
    }
} catch {
    $failure = $_.Exception.Message
} finally {
    # Release first: diagnostic HTTP, console output and report writing may fail.
    if ($keepAwakeAcquired) {
        try {
            $releaseResult = [MessagingMillion.LocalLoadPower]::SetThreadExecutionState([uint32]2147483648)
            if ($releaseResult -eq 0) {
                throw 'Windows nao confirmou a liberacao do pedido temporario KeepAwake.'
            }
            $keepAwakeReleasedAtUtc = [DateTime]::UtcNow.ToString('o')
        } catch {
            $keepAwakeReleaseError = $_.Exception.Message
            if ($null -eq $failure) { $failure = $keepAwakeReleaseError }
        }
    }
    Add-ObservedClockGap -Phase 'before_final_diagnostic' `
        -ElapsedSeconds ($clock.Elapsed.TotalSeconds - $checkpointElapsed) -ExpectedSeconds 2 `
        -FromUtc $checkpointUtc -ToUtc ([DateTime]::UtcNow.ToString('o'))
    $workDeadlineExceeded = $clock.Elapsed.TotalSeconds -ge $TimeoutSeconds
    # This read is diagnostic only. It never imports another batch or extends
    # the workload deadline, and it may run after that deadline has elapsed.
    try {
        $freshStats = Invoke-ObservedRequest -Path "/v1/campaigns/$campaignId/stats" -RequestTimeout 15
        $stats = $freshStats
        $statsObservedAtUtc = [DateTime]::UtcNow.ToString('o')
        $statsObservedAtElapsed = $clock.Elapsed.TotalSeconds
        $finalSnapshotFresh = $true
    } catch {
        $finalSnapshotError = $_.Exception.Message
    }
    $clock.Stop()
    Write-Progress -Activity 'Importando mensagens ficticias' -Completed
    Write-Progress -Activity 'Processando mensagens ficticias' -Completed
    $deliveredCount = 0
    if ($null -ne $stats) { $deliveredCount = [long]$stats.DELIVERED + [long]$stats.READ }
    $throughput = 0.0
    if ($clock.Elapsed.TotalSeconds -gt 0) {
        $throughput = $deliveredCount / $clock.Elapsed.TotalSeconds
    }
    $statsAgeSeconds = $null
    if ($null -ne $statsObservedAtElapsed) {
        $statsAgeSeconds = [Math]::Round($clock.Elapsed.TotalSeconds - $statsObservedAtElapsed, 3)
    }
    $report = [ordered]@{
        campaignId = $campaignId
        startedAtUtc = $startedAt
        finishedAtUtc = [DateTime]::UtcNow.ToString('o')
        mode = 'mock'
        queueMode = 'local'
        simulatedDelivery = $true
        requestedMessages = $Total
        acceptedByApi = $accepted
        configuredMessagesPerSecond = $rate
        workers = $runtime.workers
        batchSize = $BatchSize
        timeoutSeconds = $TimeoutSeconds
        ingestionDurationSeconds = $ingestionSeconds
        totalDurationSeconds = [Math]::Round($clock.Elapsed.TotalSeconds, 3)
        deliveredMessagesPerSecond = [Math]::Round($throughput, 3)
        completedSuccessfully = ($completed -and $null -eq $failure)
        deliveryConfirmedWithinDeadline = $completed
        completionObservedAtUtc = $completionObservedAtUtc
        completionObservedElapsedSeconds = $completionObservedElapsedSeconds
        observedAllDeliveredInLatestSnapshot = ($deliveredCount -eq $Total)
        workDeadlineExceeded = $workDeadlineExceeded
        statuses = $stats
        statusesObservedAtUtc = $statsObservedAtUtc
        statusesAgeSeconds = $statsAgeSeconds
        finalSnapshotFresh = $finalSnapshotFresh
        finalSnapshotError = $finalSnapshotError
        clockGaps = $clockGaps.ToArray()
        keepAwake = [ordered]@{
            requested = [bool]$KeepAwake
            acquired = $keepAwakeAcquired
            acquiredAtUtc = $keepAwakeAcquiredAtUtc
            releasedAtUtc = $keepAwakeReleasedAtUtc
            releaseError = $keepAwakeReleaseError
            scope = 'Pedido temporario por thread no Windows; impede apenas suspensao por inatividade durante o trabalho. Liberado antes do GET final. Nao altera plano de energia nem impede suspensao manual, fechamento da tampa ou reinicializacao.'
        }
        error = $failure
        scope = 'HTTP + PostgreSQL + fila local + provedor simulado; nao valida SQS/WhatsApp ou 24h continuas.'
        timing = 'Duracao inclui importacao, processamento e GET final. Lacunas nao comprovam suspensao; o deadline depende de o processo executar.'
    }
    $report | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $reportPath -Encoding UTF8
    $report | ConvertTo-Json -Depth 10 | Write-Output
    Write-Host "Relatorio: $reportPath"
}
if ($null -ne $failure) {
    throw "$failure Registros ja aceitos permanecem na campanha $campaignId. Consulte $reportPath"
}
