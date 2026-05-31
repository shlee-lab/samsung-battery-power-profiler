Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$TaskName = 'BatteryPowerProfiler'
$AppDir = Join-Path $env:LOCALAPPDATA 'BatteryPowerProfiler'
$LoggerPath = Join-Path $AppDir 'BatteryProfiler.Logger.ps1'

try {
    $task = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
    if ($null -ne $task) {
        Stop-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
    }
} catch {
    Write-Warning ('Could not stop scheduled task: {0}' -f $_.Exception.Message)
}

try {
    $processes = Get-CimInstance -ClassName Win32_Process -Filter "Name = 'powershell.exe' OR Name = 'pwsh.exe'" |
        Where-Object { $_.CommandLine -and $_.CommandLine -like ('*' + $LoggerPath + '*') }
    foreach ($process in $processes) {
        try {
            Stop-Process -Id $process.ProcessId -Force -ErrorAction Stop
            Write-Host ('Stopped logger process {0}' -f $process.ProcessId)
        } catch {
            Write-Warning ('Could not stop logger process {0}: {1}' -f $process.ProcessId, $_.Exception.Message)
        }
    }
} catch {
    Write-Warning ('Could not inspect logger processes: {0}' -f $_.Exception.Message)
}

Write-Host 'Battery Power Profiler logger stop requested.'
