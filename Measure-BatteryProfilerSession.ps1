param(
    [int] $Minutes = 30,
    [int] $Seconds = 0,
    [int] $SampleIntervalSeconds = 60,
    [string] $ModeTag = '',
    [string] $OutputPath = ''
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$AppDir = Join-Path $env:LOCALAPPDATA 'BatteryPowerProfiler'
$ReportsDir = Join-Path $AppDir 'reports'
$SessionsDir = Join-Path $AppDir 'sessions'
$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$LoggerPath = Join-Path $ScriptDir 'BatteryProfiler.Logger.ps1'

if (-not (Test-Path -LiteralPath $LoggerPath)) {
    $LoggerPath = Join-Path $AppDir 'BatteryProfiler.Logger.ps1'
}

if (-not (Test-Path -LiteralPath $LoggerPath)) {
    throw 'BatteryProfiler.Logger.ps1 was not found. Run this script from the project folder or install the profiler first.'
}

if ($Minutes -lt 0 -or $Seconds -lt 0) {
    throw 'Minutes and Seconds cannot be negative.'
}

if (($Minutes * 60 + $Seconds) -le 0) {
    throw 'Measurement duration must be greater than 0.'
}

if ($SampleIntervalSeconds -lt 5) {
    throw 'SampleIntervalSeconds must be 5 or greater.'
}

foreach ($path in @($AppDir, $ReportsDir, $SessionsDir)) {
    if (-not (Test-Path -LiteralPath $path)) {
        New-Item -ItemType Directory -Path $path -Force | Out-Null
    }
}

$stamp = (Get-Date).ToString('yyyyMMdd_HHmmss')
$sessionLogPath = Join-Path $SessionsDir ('battery_session_{0}.csv' -f $stamp)

if ([string]::IsNullOrWhiteSpace($OutputPath)) {
    $OutputPath = Join-Path $ReportsDir ('BatteryPowerReport_{0}.html' -f $stamp)
}

$loggerArgs = @(
    '-NoProfile',
    '-ExecutionPolicy',
    'Bypass',
    '-File',
    $LoggerPath,
    '-LogPath',
    $sessionLogPath,
    '-SampleIntervalSeconds',
    ([string] $SampleIntervalSeconds),
    '-GenerateReport',
    '-ReportOutputPath',
    $OutputPath
)

if ($Minutes -gt 0) {
    $loggerArgs += @('-DurationMinutes', ([string] $Minutes))
}
if ($Seconds -gt 0) {
    $loggerArgs += @('-DurationSeconds', ([string] $Seconds))
}

if (-not [string]::IsNullOrWhiteSpace($ModeTag)) {
    $loggerArgs += @('-ModeTag', $ModeTag)
}

$durationText = ''
if ($Minutes -gt 0 -and $Seconds -gt 0) {
    $durationText = ('{0} minute(s) {1} second(s)' -f $Minutes, $Seconds)
} elseif ($Minutes -gt 0) {
    $durationText = ('{0} minute(s)' -f $Minutes)
} else {
    $durationText = ('{0} second(s)' -f $Seconds)
}
Write-Host ('Measuring for {0}, every {1} second(s).' -f $durationText, $SampleIntervalSeconds)
if (-not [string]::IsNullOrWhiteSpace($ModeTag)) {
    Write-Host ('Mode tag: {0}' -f $ModeTag)
}

$loggerOutput = & powershell.exe @loggerArgs
if ($LASTEXITCODE -ne 0) {
    if ($null -ne $loggerOutput) {
        $loggerOutput | ForEach-Object { Write-Host $_ }
    }
    throw ('Battery profiling session failed with exit code {0}.' -f $LASTEXITCODE)
}

if (-not (Test-Path -LiteralPath $OutputPath)) {
    throw 'The report was not created. If the background logger is already running, stop it first or use the scheduled long-running log instead.'
}

if (-not (Test-Path -LiteralPath $sessionLogPath)) {
    throw 'The session CSV was not created. Check battery_power_log_errors.log for details.'
}

Write-Host ''
Write-Host ('Report written: {0}' -f $OutputPath)
Write-Host ('Session CSV: {0}' -f $sessionLogPath)
