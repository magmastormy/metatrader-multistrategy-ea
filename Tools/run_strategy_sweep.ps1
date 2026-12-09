<#
.SYNOPSIS
    Backtest every strategy on its own, one after another, and keep a separate detailed log for each.

.DESCRIPTION
    Each run uses InpSingleStrategy so exactly one strategy votes, starts from cold state, and uses code
    defaults for every input not written into its tester .ini. Spike Hunter and the scalp engine are off so
    that every trade belongs to the strategy under test.

    InpSingleVoterFloor is lowered to 0.50 by default. At the shipped 0.70 a strategy that votes below 0.70
    can never trade alone, so an isolated test would measure the floor instead of the strategy. Results are
    therefore "this strategy trading by itself", not "its share of the full EA".

    The script backs up the terminal's saved charts and last-used tester inputs before each run and puts
    them back afterwards: a headless tester launch otherwise drops an attached EA from the saved chart.

    Output: Tools\artifacts\sweeps\<name>\SCOREBOARD.md plus one folder per strategy.
    MetaTrader must be closed while this runs.

.EXAMPLE
    .\Tools\run_strategy_sweep.ps1

.EXAMPLE
    .\Tools\run_strategy_sweep.ps1 -Strategies "Turtle Soup","FVG Scalper" -From 2026.11.02 -To 2026.11.30

.EXAMPLE
    # Continue an interrupted sweep; finished strategies are skipped.
    .\Tools\run_strategy_sweep.ps1 -Name oct
#>
param(
    [string]$From = '2026.10.05',
    [string]$To = '2026.11.02',
    [string]$Symbols = 'Crash 1000 Index,Boom 1000 Index,Volatility 75 Index,EURUSD,GBPUSD,USDJPY',
    [string[]]$Strategies = @(),
    [string]$Name = '',
    [ValidateSet(1, 4)][int]$Model = 1,            # 1 = 1-minute OHLC, 4 = real ticks (much slower)
    [double]$SingleVoterFloor = 0.50,
    [ValidateRange(60, 86400)][int]$TimeoutSec = 7200,
    # What-if overrides written into [TesterInputs], e.g. "InpValidatorNewBarMinQuality=0.60".
    [string[]]$ExtraInputs = @()
)

$ErrorActionPreference = 'Stop'

$hash       = 'FB9A56D617EDDDFE29EE54EBEFFE96C1'
$terminal   = 'C:\Program Files\MetaTrader 5 Terminal\terminal64.exe'
$data       = Join-Path $env:APPDATA "MetaQuotes\Terminal\$hash"
$testerLogs = Join-Path $data 'Tester\logs'
$charts     = Join-Path $data 'MQL5\Profiles\Charts\Default'
$lastInputs = Join-Path $data 'MQL5\Profiles\Tester\MultiStrategyAutonomousEA.set'
$agentFiles = Join-Path $env:APPDATA "MetaQuotes\Tester\$hash\Agent-127.0.0.1-3000\MQL5\Files"
$analyzer   = Join-Path $PSScriptRoot 'analyze_strategy_sweep.py'

# Name = enum value of ENUM_STRATEGY_INDEX (Core\Utils\Enums.mqh) and the matching enable input.
# Statistical Arbitrage is left out: it requires the Python bridge to be connected.
$catalog = [ordered]@{
    'Momentum'                  = @(0,  'InpEnableMomentum')
    'Trend'                     = @(1,  'InpEnableTrend')
    'Daily Level Breakout'      = @(2,  'InpEnableDailyLevelBreakout')
    'Daily Level Fade'          = @(3,  'InpEnableDailyLevelFade')
    'Support/Resistance'        = @(4,  'InpEnableSupportResistance')
    'EMA Ribbon Pullback'       = @(5,  'InpEnableEMARibbon')
    'Candlestick'               = @(6,  'InpEnableCandlestick')
    'Mean Reversion'            = @(7,  'InpEnableMeanReversion')
    'Volatility Breakout'       = @(8,  'InpEnableVolatilityBreakout')
    'FVG Scalper'               = @(10, 'InpEnableFVGScalper')
    'Turtle Soup'               = @(11, 'InpEnableTurtleSoup')
    'Breaker Block'             = @(12, 'InpEnableBreakerBlock')
    'NY Open Gap'               = @(13, 'InpEnableNYOpenGap')
    'Asian Range Break'         = @(14, 'InpEnableAsianRangeBreak')
    'Donchian Breakout'         = @(15, 'InpEnableDonchianBreakout')
    'RSI2 Pullback'             = @(16, 'InpEnableRSI2Pullback')
    'Liquidity Sweep'           = @(17, 'InpEnableLiquiditySweep')
    'Range Compression'         = @(18, 'InpEnableRangeCompression')
    'Gap Continuation'          = @(19, 'InpEnableGapContinuation')
    'Opening Range Breakout'    = @(20, 'InpEnableOpeningRangeBreakout')
    'ICT Session Gap'           = @(21, 'InpEnableICTSessionGap')
    'ICT Structure Shift'       = @(22, 'InpEnableICTStructureShift')
    'Volatility Trend Pullback' = @(23, 'InpEnableVolatilityTrendPullback')
}

$selected = if ($Strategies.Count) { $Strategies } else { @($catalog.Keys) }
foreach ($s in $selected) {
    if ($s -ne 'Full EA' -and -not $catalog.Contains($s)) { throw "unknown strategy '$s'. Known: $($catalog.Keys -join ', ')" }
}
if (-not $Name) { $Name = '{0}-{1}' -f ($From -replace '\.', ''), ($To -replace '\.', '') }
$outDir = Join-Path $PSScriptRoot "artifacts\sweeps\$Name"
New-Item -ItemType Directory -Force $outDir | Out-Null

function Test-TerminalRunning { [bool](Get-Process -Name terminal64, metatester64 -ErrorAction SilentlyContinue) }

# The local tester agent listens on port 3000. Another program on that port makes every run fail with an
# agent authorization error and an empty result, so refuse to start instead of producing invalid runs.
function Assert-AgentPortFree {
    $listeners = @(Get-NetTCPConnection -LocalPort 3000 -State Listen -ErrorAction SilentlyContinue)
    if ($listeners.Count -eq 0) { return }
    $owners = foreach ($id in ($listeners.OwningProcess | Sort-Object -Unique)) {
        $proc = Get-Process -Id $id -ErrorAction SilentlyContinue
        if ($proc) { "$($proc.ProcessName) (PID $id)" } else { "PID $id" }
    }
    throw "Port 3000 is in use by $($owners -join ', '). MetaTrader's local tester agent needs it. Stop that program, then rerun with -Name $Name."
}

if (Test-TerminalRunning) { throw 'MetaTrader is running. Close it first, then start the sweep.' }

# A sweep that was killed mid-run never reached its restore step; put those backups back before anything else.
Get-ChildItem -LiteralPath $outDir -Directory | ForEach-Object {
    $leftover = Join-Path $_.FullName '_terminal_backup'
    if (Test-Path -LiteralPath $leftover) {
        Copy-Item -Path (Join-Path $leftover '*') -Destination $charts -Force
        Remove-Item -LiteralPath $leftover -Recurse -Force
        "restored saved charts from an interrupted run ($($_.Name))"
    }
    $leftoverInputs = Join-Path $_.FullName '_last_inputs.set'
    if (Test-Path -LiteralPath $leftoverInputs) { Move-Item -LiteralPath $leftoverInputs -Destination $lastInputs -Force }
}

$n = 0
foreach ($strategy in $selected) {
    $n++
    $slug = ($strategy -replace '[^A-Za-z0-9]+', '_').Trim('_')
    $dir = Join-Path $outDir $slug
    if (Test-Path -LiteralPath (Join-Path $dir 'result.json')) { "[$n/$($selected.Count)] $strategy - already done, skipped"; continue }
    Assert-AgentPortFree
    if (Test-TerminalRunning) { throw "MetaTrader was started during the sweep. Close it and rerun with -Name $Name to continue." }
    New-Item -ItemType Directory -Force $dir | Out-Null

    $reportName = "sweep_${Name}_$slug"
    $lines = @(
        '[Experts]', 'AllowLiveTrading=0', 'Enabled=0',
        '[Tester]', 'Expert=MultiStrategyAutonomousEA\MultiStrategyAutonomousEA',
        'Symbol=Volatility 75 Index', 'Period=M15', "Model=$Model", "FromDate=$From", "ToDate=$To",
        'Deposit=10000', 'Currency=USD', 'Leverage=1:100', 'Optimization=0', 'ShutdownTerminal=1',
        "Report=$reportName", 'ReplaceReport=1', 'Visual=0',
        '[TesterInputs]',
        "InpSymbolsToTrade=$Symbols"
    )
    # "Full EA" is the shipped configuration: every other input stays at its code default.
    if ($strategy -ne 'Full EA') {
        $lines += @(
        "InpSingleStrategy=$($catalog[$strategy][0])",
        ([string]::Format([Globalization.CultureInfo]::InvariantCulture, 'InpSingleVoterFloor={0:F2}', $SingleVoterFloor)),
        'InpSpikeHunterEnabled=false',
        'InpEnableScalpEngine=false',
        'InpEnableAIMode=false'
        )
        foreach ($key in $catalog.Keys) {
            $lines += '{0}={1}' -f $catalog[$key][1], $(if ($key -eq $strategy) { 'true' } else { 'false' })
        }
    }
    $lines += $ExtraInputs
    $ini = Join-Path $dir 'tester.ini'
    Set-Content -LiteralPath $ini -Value $lines -Encoding Unicode

    # Remember where each tester journal ends, so only this run's lines are collected afterwards.
    $offsets = @{}
    Get-ChildItem -LiteralPath $testerLogs -Filter '*.log' | ForEach-Object { $offsets[$_.Name] = $_.Length }
    $offsets | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $dir 'offsets.json') -Encoding ASCII

    $backup = Join-Path $dir '_terminal_backup'
    New-Item -ItemType Directory -Force $backup | Out-Null
    Copy-Item -Path (Join-Path $charts '*') -Destination $backup -Force
    $hadInputs = Test-Path -LiteralPath $lastInputs
    $inputsBackup = Join-Path $dir '_last_inputs.set'
    if ($hadInputs) { Move-Item -LiteralPath $lastInputs -Destination $inputsBackup -Force }

    # Same state files run_window.ps1 -Cold removes: they carry history from one run into the next.
    foreach ($f in 'strategy_scoreboard.csv', 'compounding_tier_state.csv', 'CrashRecoveryState.json', 'AI_Health_Dashboard.csv') {
        $path = Join-Path $agentFiles $f
        if (Test-Path -LiteralPath $path) { Move-Item -LiteralPath $path -Destination "$path.sweep.bak" -Force }
    }

    "[$n/$($selected.Count)] $strategy - running $From..$To ($(Get-Date -Format HH:mm))"
    $watch = [Diagnostics.Stopwatch]::StartNew()
    $timedOut = $false
    try {
        $proc = Start-Process -FilePath $terminal -ArgumentList ('/config:"{0}"' -f $ini) -WindowStyle Hidden -PassThru
        do {
            Start-Sleep -Seconds 5
            $proc.Refresh()
            if ($watch.Elapsed.TotalSeconds -gt $TimeoutSec) {
                $timedOut = $true
                Get-Process -Name terminal64, metatester64 -ErrorAction SilentlyContinue | Stop-Process -Force
                Start-Sleep -Seconds 3
                break
            }
        } while (-not $proc.HasExited -or (Test-TerminalRunning))
    }
    finally {
        Copy-Item -Path (Join-Path $backup '*') -Destination $charts -Force
        if ($hadInputs) { Move-Item -LiteralPath $inputsBackup -Destination $lastInputs -Force }
        Remove-Item -LiteralPath $backup -Recurse -Force
    }

    Get-ChildItem -LiteralPath $data -Filter "$reportName*" -File | ForEach-Object {
        Move-Item -LiteralPath $_.FullName -Destination (Join-Path $dir ($_.Name -replace [regex]::Escape($reportName), 'report')) -Force
    }

    $analyzerArgs = @($analyzer, 'run', $dir, $testerLogs, $strategy, $From, $To, [int]$watch.Elapsed.TotalSeconds)
    if ($timedOut) { $analyzerArgs += '--timed-out' }
    & python @analyzerArgs
    if ($LASTEXITCODE -ne 0) { "  analysis failed for $strategy (exit $LASTEXITCODE); continuing" }
    & python $analyzer 'scoreboard' $outDir
}

& python $analyzer 'scoreboard' $outDir
"Done. Scoreboard: $(Join-Path $outDir 'SCOREBOARD.md')"
