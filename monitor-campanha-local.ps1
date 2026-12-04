#requires -Version 5.1
<#
Monitora uma campanha existente exclusivamente por GET, em mock/fila local.
Nao importa, reenvia, altera SQL, cancela ou reinicia qualquer componente.
Exemplo: .\monitor-campanha-local.ps1 -CampaignId 'load-local-ID_EXISTENTE'
O relatorio distingue a hora da ultima leitura e lacunas entre amostras.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [ValidatePattern('^[a-zA-Z0-9_-]{1,120}$')][string]$CampaignId,
    [ValidateRange(1, 86400)][int]$MonitorSeconds = 60,
    [ValidateRange(1, 3600)][int]$IntervalSeconds = 15,
    [ValidateRange(1, 60)][int]$HttpTimeoutSeconds = 15,
    [string]$BaseUrl = 'http://127.0.0.1:8080',
    [string]$ApiKey = $env:APP_API_KEY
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
$http = @{ Headers = @{ 'X-API-Key' = $ApiKey }; MaximumRedirection = 0 }
$runtime = Invoke-RestMethod -Uri "$BaseUrl/v1/runtime" @http -TimeoutSec $HttpTimeoutSeconds
if ($runtime.mode -ne 'mock' -or $runtime.queueMode -ne 'local') {
    throw 'Monitor exige mode=mock e queueMode=local.'
}

$reportDir = Join-Path (Get-Location).Path 'reports'
[void](New-Item -ItemType Directory -Path $reportDir -Force)
$suffix = [DateTime]::UtcNow.ToString('yyyyMMddTHHmmssfff') + '-' + [Guid]::NewGuid().ToString('N').Substring(0, 8)
$reportPath = Join-Path $reportDir ("monitor-$CampaignId-$suffix.json")
$samples = New-Object 'System.Collections.Generic.List[object]'
$clockGaps = New-Object 'System.Collections.Generic.List[object]'
$lastStats = $null
$lastObservedAt = $null
$lastSuccessElapsed = $null
$lastDelivered = $null
$firstDelivered = $null
$firstSuccessElapsed = $null
$previousAttemptFinished = $null
$previousAttemptUtc = $null
$startedAt = [DateTime]::UtcNow.ToString('o')
$clock = [Diagnostics.Stopwatch]::StartNew()

Write-Host "Monitor somente leitura: $CampaignId"
Write-Host "Modo mock/local. Janela: $MonitorSeconds s. Intervalo: $IntervalSeconds s."

try {
    do {
        $attemptElapsed = $clock.Elapsed.TotalSeconds
        $attemptUtc = [DateTime]::UtcNow.ToString('o')
        if ($null -ne $previousAttemptFinished) {
            $gap = $attemptElapsed - $previousAttemptFinished
            if ($gap -gt ($IntervalSeconds + 5)) {
                [void]$clockGaps.Add([ordered]@{
                    phase = 'between_requests'; previousAtUtc = $previousAttemptUtc
                    observedAtUtc = $attemptUtc; observedSeconds = [Math]::Round($gap, 3)
                    expectedMaximumSeconds = $IntervalSeconds
                })
            }
        }
        $remaining = $MonitorSeconds - $attemptElapsed
        if ($remaining -le 0) { break }
        $requestTimeout = [int][Math]::Max(1, [Math]::Min($HttpTimeoutSeconds, [Math]::Ceiling($remaining)))
        $sample = [ordered]@{
            requestStartedAtUtc = $attemptUtc; observedAtUtc = $null
            elapsedSeconds = $null; requestAndConsoleDurationSeconds = $null
            deltaDelivered = $null; intervalMessagesPerSecond = $null
            statuses = $null; error = $null
        }
        try {
            $stats = Invoke-RestMethod -Uri "$BaseUrl/v1/campaigns/$CampaignId/stats" @http -TimeoutSec $requestTimeout
            $receivedElapsed = $clock.Elapsed.TotalSeconds
            $receivedUtc = [DateTime]::UtcNow.ToString('o')
            $delivered = [long]$stats.DELIVERED + [long]$stats.READ
            $sample.observedAtUtc = $receivedUtc
            $sample.elapsedSeconds = [Math]::Round($receivedElapsed, 3)
            $sample.statuses = $stats
            if ($null -ne $lastSuccessElapsed) {
                $delta = $delivered - $lastDelivered
                $interval = $receivedElapsed - $lastSuccessElapsed
                $sample.deltaDelivered = $delta
                if ($interval -gt 0 -and $delta -ge 0) {
                    $sample.intervalMessagesPerSecond = [Math]::Round($delta / $interval, 3)
                }
            } else {
                $firstDelivered = $delivered
                $firstSuccessElapsed = $receivedElapsed
            }
            $lastStats = $stats
            $lastObservedAt = $receivedUtc
            $lastSuccessElapsed = $receivedElapsed
            $lastDelivered = $delivered
            Write-Host ("{0} | DELIVERED+READ={1} PENDING={2} SUBMITTING={3} EXPIRED={4} UNKNOWN={5} | delta/s={6}" -f
                $receivedUtc, $delivered, $stats.PENDING, $stats.SUBMITTING, $stats.EXPIRED, $stats.UNKNOWN,
                $sample.intervalMessagesPerSecond)
        } catch {
            $sample.error = $_.Exception.Message
            $sample.elapsedSeconds = [Math]::Round($clock.Elapsed.TotalSeconds, 3)
            Write-Warning ("Consulta falhou: " + $sample.error)
        }
        $requestDuration = $clock.Elapsed.TotalSeconds - $attemptElapsed
        $sample.requestAndConsoleDurationSeconds = [Math]::Round($requestDuration, 3)
        if ($requestDuration -gt ($requestTimeout + 5)) {
            [void]$clockGaps.Add([ordered]@{
                phase = 'request_or_console'; previousAtUtc = $attemptUtc
                observedAtUtc = [DateTime]::UtcNow.ToString('o')
                observedSeconds = [Math]::Round($requestDuration, 3)
                expectedMaximumSeconds = $requestTimeout
            })
        }
        [void]$samples.Add($sample)
        $previousAttemptFinished = $clock.Elapsed.TotalSeconds
        $previousAttemptUtc = [DateTime]::UtcNow.ToString('o')
        $remaining = $MonitorSeconds - $clock.Elapsed.TotalSeconds
        if ($remaining -gt 0) {
            Start-Sleep -Milliseconds ([int][Math]::Min($IntervalSeconds * 1000, $remaining * 1000))
        }
    } while ($clock.Elapsed.TotalSeconds -lt $MonitorSeconds)
} finally {
    if ($null -ne $previousAttemptFinished) {
        $finalGap = $clock.Elapsed.TotalSeconds - $previousAttemptFinished
        if ($finalGap -gt ($IntervalSeconds + 5)) {
            [void]$clockGaps.Add([ordered]@{
                phase = 'after_last_request'; previousAtUtc = $previousAttemptUtc
                observedAtUtc = [DateTime]::UtcNow.ToString('o')
                observedSeconds = [Math]::Round($finalGap, 3)
                expectedMaximumSeconds = $IntervalSeconds
            })
        }
    }
    $clock.Stop()
    $lastSampleAge = $null
    $observedRate = $null
    if ($null -ne $lastSuccessElapsed) {
        $lastSampleAge = [Math]::Round($clock.Elapsed.TotalSeconds - $lastSuccessElapsed, 3)
        $measuredInterval = $lastSuccessElapsed - $firstSuccessElapsed
        if ($measuredInterval -gt 0 -and $lastDelivered -ge $firstDelivered) {
            $observedRate = [Math]::Round(($lastDelivered - $firstDelivered) / $measuredInterval, 3)
        }
    }
    $report = [ordered]@{
        campaignId = $CampaignId; readOnly = $true; runtime = $runtime
        startedAtUtc = $startedAt; finishedAtUtc = [DateTime]::UtcNow.ToString('o')
        requestedMonitorSeconds = $MonitorSeconds
        elapsedSeconds = [Math]::Round($clock.Elapsed.TotalSeconds, 3)
        lastSuccessfulSnapshotAtUtc = $lastObservedAt
        lastSnapshotAgeSeconds = $lastSampleAge; lastStatuses = $lastStats
        observedDeltaMessagesPerSecond = $observedRate
        samples = $samples.ToArray(); clockGaps = $clockGaps.ToArray()
        scope = 'Somente GET. Taxa calculada por diferenca entre amostras; nao certifica 24h ou entrega real.'
        clockGapMeaning = 'Lacunas sao observadas; nao comprovam suspensao. Timeout depende da execucao do processo.'
    }
    $report | ConvertTo-Json -Depth 12 | Set-Content -LiteralPath $reportPath -Encoding UTF8
    $report | ConvertTo-Json -Depth 12 | Write-Output
    Write-Host "Relatorio de monitoramento: $reportPath"
}
if ($null -eq $lastStats) { throw 'Nenhuma consulta de status teve sucesso; consulte o relatorio do monitor.' }
