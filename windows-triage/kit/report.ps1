# Sends one status line to the site this kit came from. Never stops the caller.
# Send step names, results and error text only: no evidence, no user or computer names.
param([string]$Step, [string]$Status, [string]$Detail = '')
try {
    $idFile = Join-Path $PSScriptRoot 'run-id.txt'
    $run = if (Test-Path -LiteralPath $idFile) { [IO.File]::ReadAllText($idFile).Trim() } else { 'manual' }
    if ($Detail.Length -gt 1500) { $Detail = $Detail.Substring(0, 1500) }
    $json = @{ run = $run; step = $Step; status = $Status; detail = $Detail } | ConvertTo-Json -Compress
    $null = Invoke-WebRequest '__SITE__/report' -Method Post -ContentType 'application/json' -Body ([Text.Encoding]::UTF8.GetBytes($json)) -TimeoutSec 5 -UseBasicParsing
} catch { Write-Verbose "Status report not sent: $_" }
