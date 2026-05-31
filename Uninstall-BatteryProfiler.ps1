param(
    [switch] $RemoveLogs
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$TaskName = 'BatteryPowerProfiler'
$AppDir = Join-Path $env:LOCALAPPDATA 'BatteryPowerProfiler'
$LoggerPath = Join-Path $AppDir 'BatteryProfiler.Logger.ps1'

try {
    $task = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
    if ($null -ne $task) {
        Stop-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
        Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false -ErrorAction Stop
        Write-Host ('Removed scheduled task: {0}' -f $TaskName)
    }
} catch {
    Write-Warning ('Could not remove scheduled task: {0}' -f $_.Exception.Message)
}

try {
    $processes = Get-CimInstance -ClassName Win32_Process -Filter "Name = 'powershell.exe' OR Name = 'pwsh.exe'" |
        Where-Object { $_.CommandLine -and $_.CommandLine -like ('*' + $LoggerPath + '*') }
    foreach ($process in $processes) {
        try {
            Stop-Process -Id $process.ProcessId -Force -ErrorAction Stop
        } catch {
            Write-Warning ('Could not stop logger process {0}: {1}' -f $process.ProcessId, $_.Exception.Message)
        }
    }
} catch {
    Write-Warning ('Could not inspect logger processes: {0}' -f $_.Exception.Message)
}

if ($RemoveLogs) {
    if (Test-Path -LiteralPath $AppDir) {
        Remove-Item -LiteralPath $AppDir -Recurse -Force
        Write-Host ('Removed profiler files and logs: {0}' -f $AppDir)
    }
} else {
    Write-Host ('Profiler task removed. Logs were left intact at: {0}' -f $AppDir)
}
