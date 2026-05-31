Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$TaskName = 'BatteryPowerProfiler'
$AppDir = Join-Path $env:LOCALAPPDATA 'BatteryPowerProfiler'
$ReportsDir = Join-Path $AppDir 'reports'
$SourceDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$FilesToCopy = @(
    'BatteryProfiler.ps1',
    'Start-BatteryProfiler.cmd',
    'BatteryProfiler.Logger.ps1',
    'Measure-BatteryProfilerSession.ps1',
    'New-BatteryProfilerReport.ps1',
    'Stop-BatteryProfiler.ps1',
    'Uninstall-BatteryProfiler.ps1',
    'README.md'
)

function Write-Info {
    param([string] $Message)
    Write-Host $Message
}

function Copy-ProfilerFiles {
    if (-not (Test-Path -LiteralPath $AppDir)) {
        New-Item -ItemType Directory -Path $AppDir -Force | Out-Null
    }
    if (-not (Test-Path -LiteralPath $ReportsDir)) {
        New-Item -ItemType Directory -Path $ReportsDir -Force | Out-Null
    }

    foreach ($file in $FilesToCopy) {
        $source = Join-Path $SourceDir $file
        if (Test-Path -LiteralPath $source) {
            Copy-Item -LiteralPath $source -Destination (Join-Path $AppDir $file) -Force
        }
    }

    $modeTag = Join-Path $AppDir 'mode_tag.txt'
    if (-not (Test-Path -LiteralPath $modeTag)) {
        Set-Content -LiteralPath $modeTag -Value 'untagged' -Encoding UTF8
    }
}

function Stop-ExistingLoggerProcesses {
    $loggerPath = Join-Path $AppDir 'BatteryProfiler.Logger.ps1'
    try {
        $escaped = $loggerPath.Replace('\', '\\')
        $processes = Get-CimInstance -ClassName Win32_Process -Filter "Name = 'powershell.exe' OR Name = 'pwsh.exe'" |
            Where-Object { $_.CommandLine -and $_.CommandLine -like ('*' + $loggerPath + '*') }
        foreach ($process in $processes) {
            try {
                Stop-Process -Id $process.ProcessId -Force -ErrorAction Stop
            } catch {
                Write-Warning ('Could not stop logger process {0}: {1}' -f $process.ProcessId, $_.Exception.Message)
            }
        }
    } catch {
        Write-Warning ('Could not inspect existing logger processes: {0}' -f $_.Exception.Message)
    }
}

function Register-ProfilerTask {
    $loggerPath = Join-Path $AppDir 'BatteryProfiler.Logger.ps1'
    $arguments = '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "{0}"' -f $loggerPath

    try {
        $existing = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
        if ($null -ne $existing) {
            try {
                Stop-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
            } catch {
            }
            Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false -ErrorAction Stop
        }

        $action = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument $arguments
        $trigger = New-ScheduledTaskTrigger -AtLogOn
        $settings = New-ScheduledTaskSettingsSet `
            -AllowStartIfOnBatteries `
            -DontStopIfGoingOnBatteries `
            -MultipleInstances IgnoreNew `
            -ExecutionTimeLimit (New-TimeSpan -Days 3650)

        Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger -Settings $settings -Description 'Logs battery and power settings every 60 seconds for offline reporting.' -Force | Out-Null
    } catch {
        throw ('Failed to register scheduled task "{0}". Try running this installer from a normal PowerShell session for your user account. Details: {1}' -f $TaskName, $_.Exception.Message)
    }
}

Copy-ProfilerFiles
Stop-ExistingLoggerProcesses
Register-ProfilerTask

Write-Info ('Installed Battery Power Profiler to: {0}' -f $AppDir)
Write-Info ('Scheduled task registered: {0}' -f $TaskName)
Write-Info 'The logger starts at next logon. To start immediately, run the scheduled task from Task Scheduler or execute the logger script directly.'
