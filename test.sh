$ErrorActionPreference = 'Continue'

$Address = 'yHCxHBEaJW5tbndqC8JciSThr7U1cqLpdcsvHcx6PRe'
$PollSeconds = 5
$AlertSound = 'C:\Windows\Media\Alarm01.wav'

function Invoke-SolanaRpc {
    param(
        [string]$Method,
        [object[]]$Params
    )
    $body = @{ jsonrpc = '2.0'; id = 1; method = $Method; params = $Params } | ConvertTo-Json -Depth 10
    try {
        $resp = Invoke-RestMethod -Uri $RpcUrl -Method Post -ContentType 'application/json' -Body $body -TimeoutSec 15
        if ($resp.error) {
            Write-Host "RPC error: $($resp.error.message)" -ForegroundColor Yellow
            return $null
        }
        return $resp.result
    } catch {
        Write-Host "RPC request failed: $($_.Exception.Message)" -ForegroundColor Yellow
        return $null
    }
}

function Play-Alert {
    param([string]$TokenName, [string]$Symbol, [string]$Mint, [string]$Signature)
    Write-Host ""
    Write-Host "================================================" -ForegroundColor Red
    Write-Host "   NEW CREATE TOKEN ACTIVITY DETECTED" -ForegroundColor Red
    Write-Host "================================================" -ForegroundColor Red
    Write-Host ("Name:   {0}" -f $TokenName)   -ForegroundColor Cyan
    Write-Host ("Symbol: {0}" -f $Symbol)      -ForegroundColor Cyan
    Write-Host ("Mint:   {0}" -f $Mint)        -ForegroundColor Cyan
    Write-Host ("Tx:     https://solscan.io/tx/{0}" -f $Signature) -ForegroundColor Cyan
    Write-Host ("Time:   {0}" -f (Get-Date))   -ForegroundColor Cyan
    Write-Host "================================================" -ForegroundColor Red
    Write-Host "Press any key to dismiss and resume monitoring..." -ForegroundColor Yellow
    Write-Host ""

    while ([Console]::KeyAvailable) { [Console]::ReadKey($true) | Out-Null }

    try {
        $player = New-Object System.Media.SoundPlayer $AlertSound
        while (-not [Console]::KeyAvailable) {
            $player.PlaySync()
        }
    } catch {
        while (-not [Console]::KeyAvailable) {
            [console]::beep(1200, 300)
        }
    }
    [Console]::ReadKey($true) | Out-Null
    Write-Host "Resuming monitoring..." -ForegroundColor Green
}

function Get-MintActivity {
    param($Tx)
    $allInstructions = New-Object System.Collections.ArrayList
    if ($Tx.transaction.message.instructions) {
        foreach ($ix in $Tx.transaction.message.instructions) { [void]$allInstructions.Add($ix) }
    }
    if ($Tx.meta.innerInstructions) {
        foreach ($grp in $Tx.meta.innerInstructions) {
            foreach ($ix in $grp.instructions) { [void]$allInstructions.Add($ix) }
        }
    }
    $tokenName = $null
    $tokenSymbol = $null
    foreach ($ix in $allInstructions) {
        if ($ix.program -eq 'spl-token' -and $ix.parsed.type -eq 'initializeTokenMetadata') {
            $tokenName = $ix.parsed.info.name
            $tokenSymbol = $ix.parsed.info.symbol
        }
    }
    $found = New-Object System.Collections.ArrayList
    foreach ($ix in $allInstructions) {
        if ($ix.program -eq 'spl-token' -and ($ix.parsed.type -eq 'initializeMint' -or $ix.parsed.type -eq 'initializeMint2')) {
            [void]$found.Add([PSCustomObject]@{
                Mint   = $ix.parsed.info.mint
                Name   = $tokenName
                Symbol = $tokenSymbol
            })
        }
    }
    return $found
}

Write-Host ("Watching {0}" -f $Address) -ForegroundColor Green
Write-Host "for new CREATE TOKEN (SPL init mint) activity via Solana RPC." -ForegroundColor Green
Write-Host ("Polling every {0}s. Press Ctrl+C to stop." -f $PollSeconds) -ForegroundColor Green

$baselineRaw = Invoke-SolanaRpc -Method 'getSignaturesForAddress' -Params @($Address, @{ limit = 1 })
$baseline = @()
if ($null -ne $baselineRaw) { $baseline = @($baselineRaw) }
$lastSig = $null
if ($baseline.Count -gt 0) {
    $lastSig = $baseline[0].signature
    Write-Host ("Baseline set. Only alerting on activity after: {0}" -f $lastSig) -ForegroundColor DarkGray
}

while ($true) {
    Start-Sleep -Seconds $PollSeconds

    $params = @{ limit = 50 }
    if ($lastSig) { $params.until = $lastSig }
    $sigsRaw = Invoke-SolanaRpc -Method 'getSignaturesForAddress' -Params @($Address, $params)
    $sigs = @($sigsRaw)
    if ($null -eq $sigsRaw) { $sigs = @() }

    Write-Host ("[{0}] checked - {1} new signature(s)" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $sigs.Count) -ForegroundColor DarkGray

    if ($sigs.Count -eq 0) { continue }

    $ordered = New-Object System.Collections.ArrayList
    foreach ($s in $sigs) { [void]$ordered.Add($s) }
    $ordered.Reverse()

    foreach ($s in $ordered) {
        if ($s.err) { continue }
        $tx = Invoke-SolanaRpc -Method 'getTransaction' -Params @($s.signature, @{ encoding = 'jsonParsed'; maxSupportedTransactionVersion = 0 })
        if ($null -eq $tx) { continue }
        $mints = Get-MintActivity -Tx $tx
        foreach ($m in $mints) {
            Play-Alert -TokenName $m.Name -Symbol $m.Symbol -Mint $m.Mint -Signature $s.signature
        }
    }

    $lastSig = $sigs[0].signature
}
