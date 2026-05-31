param(
    [int] $Minutes = 30,
    [int] $Seconds = 0,
    [int] $SampleIntervalSeconds = 60,
    [string] $ModeTag = '',
    [string] $OutputPath = '',
    [ValidateSet('Auto', 'ko', 'en')]
    [string] $Language = 'Auto',
    [switch] $NoOpenReport,
    [switch] $KeepOpen
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$AppDir = Join-Path $env:LOCALAPPDATA 'BatteryPowerProfiler'
$ReportsDir = Join-Path $AppDir 'reports'
$SessionsDir = Join-Path $AppDir 'sessions'
$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$LoggerPath = Join-Path $ScriptDir 'BatteryProfiler.Logger.ps1'
$Script:ConsoleLanguage = 'en'

if (-not (Test-Path -LiteralPath $LoggerPath)) {
    $LoggerPath = Join-Path $AppDir 'BatteryProfiler.Logger.ps1'
}

function Resolve-OutputFilePath {
    param([string] $Path)

    return $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path)
}

function Resolve-ConsoleLanguage {
    param([string] $RequestedLanguage)

    if ($RequestedLanguage -eq 'ko' -or $RequestedLanguage -eq 'en') {
        return $RequestedLanguage
    }

    try {
        if ([System.Globalization.CultureInfo]::CurrentUICulture.TwoLetterISOLanguageName -eq 'ko') {
            return 'ko'
        }
    } catch {
    }

    return 'en'
}

function Get-Text {
    param(
        [string] $Ko,
        [string] $En
    )

    if ($Script:ConsoleLanguage -eq 'ko') {
        return $Ko
    }

    return $En
}

function Test-Truthy {
    param($Value)

    if ($null -eq $Value) {
        return $false
    }

    $text = ([string] $Value).Trim()
    return ($text -match '^(?i:true|1|yes|on)$')
}

function Get-SessionSnapshot {
    param([string] $Path)

    $snapshot = [pscustomobject] @{
        Count = 0
        BatteryCount = 0
        AcCount = 0
        LastRow = $null
    }

    if (-not (Test-Path -LiteralPath $Path)) {
        return $snapshot
    }

    try {
        $rows = @(Import-Csv -LiteralPath $Path -Encoding UTF8)
    } catch {
        return $snapshot
    }

    $snapshot.Count = $rows.Count
    if ($rows.Count -gt 0) {
        $snapshot.LastRow = $rows[$rows.Count - 1]
    }

    foreach ($row in $rows) {
        if (Test-Truthy $row.Discharging) {
            $snapshot.BatteryCount++
        } elseif ((Test-Truthy $row.PowerOnline) -or (Test-Truthy $row.Charging)) {
            $snapshot.AcCount++
        }
    }

    return $snapshot
}

function Format-DurationText {
    param([int] $TotalSeconds)

    $minutesPart = [int] [math]::Floor($TotalSeconds / 60)
    $secondsPart = $TotalSeconds % 60

    if ($Script:ConsoleLanguage -eq 'ko') {
        if ($TotalSeconds -lt 60) {
            return ('{0}초' -f $TotalSeconds)
        }

        if ($secondsPart -eq 0) {
            return ('{0}분' -f $minutesPart)
        }

        return ('{0}분 {1}초' -f $minutesPart, $secondsPart)
    }

    if ($TotalSeconds -lt 60) {
        return ('{0} sec' -f $TotalSeconds)
    }

    if ($secondsPart -eq 0) {
        return ('{0} min' -f $minutesPart)
    }

    return ('{0} min {1} sec' -f $minutesPart, $secondsPart)
}

function Write-Step {
    param([string] $Message)

    Write-Host $Message
}

try {
    $Script:ConsoleLanguage = Resolve-ConsoleLanguage -RequestedLanguage $Language

    if (-not (Test-Path -LiteralPath $LoggerPath)) {
        throw 'BatteryProfiler.Logger.ps1 was not found. Run this script from the project folder or install the profiler first.'
    }

    if ($PSBoundParameters.ContainsKey('Seconds') -and -not $PSBoundParameters.ContainsKey('Minutes')) {
        $Minutes = 0
    }

    if ($Minutes -lt 0 -or $Seconds -lt 0) {
        throw 'Minutes and Seconds cannot be negative.'
    }

    $totalSeconds = ($Minutes * 60) + $Seconds
    if ($totalSeconds -le 0) {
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
    } else {
        $OutputPath = Resolve-OutputFilePath $OutputPath
    }

    $outputDir = Split-Path -Parent $OutputPath
    if (-not [string]::IsNullOrWhiteSpace($outputDir) -and -not (Test-Path -LiteralPath $outputDir)) {
        New-Item -ItemType Directory -Path $outputDir -Force | Out-Null
    }

    $loggerArgs = @(
        '-LogPath',
        $sessionLogPath,
        '-SampleIntervalSeconds',
        ([string] $SampleIntervalSeconds),
        '-DurationSeconds',
        ([string] $totalSeconds),
        '-GenerateReport',
        '-ReportOutputPath',
        $OutputPath,
        '-ShowProgress',
        '-Language',
        $Script:ConsoleLanguage
    )

    if (-not [string]::IsNullOrWhiteSpace($ModeTag)) {
        $loggerArgs += @('-ModeTag', $ModeTag)
    }

    $durationText = Format-DurationText -TotalSeconds $totalSeconds

    Write-Host ''
    $title = Get-Text '배터리 전력 진단' 'Battery Power Diagnostics'
    Write-Host $title
    if ($Script:ConsoleLanguage -eq 'ko') {
        Write-Host '----------------'
    } else {
        Write-Host '-------------------------'
    }
    Write-Host ((Get-Text '측정 시간: {0}' 'Duration: {0}') -f $durationText)
    Write-Host ((Get-Text '기록 간격: {0}초' 'Sampling interval: {0} sec') -f $SampleIntervalSeconds)
    if (-not [string]::IsNullOrWhiteSpace($ModeTag)) {
        Write-Host ((Get-Text '수동 메모: {0}' 'Mode note: {0}') -f $ModeTag)
    }
    Write-Host ''
    Write-Step (Get-Text '측정을 시작합니다. 비교하려는 사용 상태를 그대로 유지하세요.' 'Measurement started. Keep the laptop in the state you want to test.')

    & $LoggerPath @loggerArgs

    if (-not (Test-Path -LiteralPath $sessionLogPath)) {
        throw 'The session CSV was not created. If another profiler logger is already running, stop it first and try again.'
    }

    if (-not (Test-Path -LiteralPath $OutputPath)) {
        throw 'The report was not created. If another profiler logger is already running, stop it first and try again.'
    }

    $finalSnapshot = Get-SessionSnapshot -Path $sessionLogPath
    Write-Step (Get-Text '측정이 완료되었습니다.' 'Measurement finished.')
    Write-Host ''
    Write-Host ((Get-Text '기록된 측정값: 전체 {0}개 · 배터리 사용 {1}개 · 전원 연결/충전 {2}개' 'Recorded readings: {0} total · {1} on battery · {2} plugged in or charging') -f $finalSnapshot.Count, $finalSnapshot.BatteryCount, $finalSnapshot.AcCount)
    Write-Host ((Get-Text '리포트: {0}' 'Report: {0}') -f $OutputPath)
    Write-Host ((Get-Text '원본 CSV: {0}' 'Source CSV: {0}') -f $sessionLogPath)

    if (-not $NoOpenReport) {
        try {
            Invoke-Item -LiteralPath $OutputPath
        } catch {
            Write-Warning ('Could not open the report automatically: {0}' -f $_.Exception.Message)
        }
    }
} catch {
    Write-Progress -Activity (Get-Text '배터리 전력 진단' 'Battery Power Diagnostics') -Completed
    Write-Host ''
    Write-Host ((Get-Text '오류: {0}' 'Error: {0}') -f $_.Exception.Message) -ForegroundColor Red
    exit 1
} finally {
    if ($KeepOpen) {
        Write-Host ''
        Read-Host (Get-Text 'Enter 키를 누르면 창을 닫습니다' 'Press Enter to close this window')
    }
}
