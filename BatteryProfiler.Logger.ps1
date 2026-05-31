Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$AppDir = Join-Path $env:LOCALAPPDATA 'BatteryPowerProfiler'
$LogPath = Join-Path $AppDir 'battery_power_log.csv'
$ErrorLogPath = Join-Path $AppDir 'battery_power_log_errors.log'
$ModeTagPath = Join-Path $AppDir 'mode_tag.txt'

$SampleIntervalSeconds = 60
$DurationMinutes = 0
$DurationSeconds = 0
$SampleCount = 0
$GenerateReport = $false
$ReportOutputPath = ''
$ModeTagOverride = ''
$ShowProgress = $false
$ProgressLanguage = 'Auto'
$Script:ProgressLanguageResolved = 'en'

for ($argIndex = 0; $argIndex -lt $args.Count; $argIndex++) {
    $arg = [string] $args[$argIndex]
    if ($arg -eq '-LogPath' -and ($argIndex + 1) -lt $args.Count) {
        $argIndex++
        $LogPath = [string] $args[$argIndex]
    } elseif ($arg -eq '-SampleIntervalSeconds' -and ($argIndex + 1) -lt $args.Count) {
        $argIndex++
        $SampleIntervalSeconds = [int] $args[$argIndex]
    } elseif ($arg -eq '-DurationMinutes' -and ($argIndex + 1) -lt $args.Count) {
        $argIndex++
        $DurationMinutes = [int] $args[$argIndex]
    } elseif ($arg -eq '-DurationSeconds' -and ($argIndex + 1) -lt $args.Count) {
        $argIndex++
        $DurationSeconds = [int] $args[$argIndex]
    } elseif ($arg -eq '-SampleCount' -and ($argIndex + 1) -lt $args.Count) {
        $argIndex++
        $SampleCount = [int] $args[$argIndex]
    } elseif ($arg -eq '-ReportOutputPath' -and ($argIndex + 1) -lt $args.Count) {
        $argIndex++
        $ReportOutputPath = [string] $args[$argIndex]
    } elseif ($arg -eq '-ModeTag' -and ($argIndex + 1) -lt $args.Count) {
        $argIndex++
        $ModeTagOverride = [string] $args[$argIndex]
    } elseif ($arg -eq '-GenerateReport') {
        $GenerateReport = $true
    } elseif ($arg -eq '-ShowProgress') {
        $ShowProgress = $true
    } elseif ($arg -eq '-Language' -and ($argIndex + 1) -lt $args.Count) {
        $argIndex++
        $ProgressLanguage = [string] $args[$argIndex]
    }
}

$Columns = @(
    'TimeLocal',
    'TimeUtc',
    'PowerOnline',
    'Charging',
    'Discharging',
    'Percent',
    'Remaining_mWh',
    'DischargeRate_mW',
    'ChargeRate_mW',
    'Discharge_W',
    'Charge_W',
    'Voltage_mV',
    'DesignCapacity_mWh',
    'FullChargeCapacity_mWh',
    'BatteryHealthPct',
    'UserModeTag',
    'ActivePowerPlanGuid',
    'ActivePowerPlanName',
    'EnergySaverStatus',
    'BatterySaverEnabled',
    'BrightnessPct',
    'RefreshRateHz',
    'DisplayResolution',
    'DisplayPixelCount',
    'CpuMaxPct_DC',
    'CpuMinPct_DC',
    'CpuEpp_DC',
    'LidPresent',
    'TotalCpuPct',
    'MemoryUsedPct',
    'HasWSL',
    'HasDocker',
    'HasVPN',
    'HasBrowser',
    'TopCPU',
    'SamsungPerformanceValue',
    'SamsungPerformanceModeHint',
    'SamsungPerformanceModeLabel',
    'SamsungPerformanceReadSource',
    'SamsungWindowsPowerOption',
    'SamsungBatteryProtectOn',
    'SamsungBatteryProtectLimitPct'
)

$Script:LoggedErrorKeys = @{}
$Script:LastCpuSnapshot = $null

function Initialize-Storage {
    if (-not (Test-Path -LiteralPath $AppDir)) {
        New-Item -ItemType Directory -Path $AppDir -Force | Out-Null
    }
    $reports = Join-Path $AppDir 'reports'
    if (-not (Test-Path -LiteralPath $reports)) {
        New-Item -ItemType Directory -Path $reports -Force | Out-Null
    }
    $logDir = Split-Path -Parent $LogPath
    if (-not [string]::IsNullOrWhiteSpace($logDir) -and -not (Test-Path -LiteralPath $logDir)) {
        New-Item -ItemType Directory -Path $logDir -Force | Out-Null
    }
}

function Write-ProfilerError {
    param([string] $Message)

    try {
        if ([string]::IsNullOrWhiteSpace($Message)) {
            return
        }
        if ($Script:LoggedErrorKeys.ContainsKey($Message)) {
            return
        }
        $Script:LoggedErrorKeys[$Message] = $true
        Initialize-Storage
        $stamp = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
        $line = '{0} {1}' -f $stamp, $Message
        Add-Content -LiteralPath $ErrorLogPath -Value $line -Encoding UTF8
    } catch {
        # Avoid recursive logging failures in the background task.
    }
}

function ConvertTo-CsvField {
    param($Value)

    if ($null -eq $Value) {
        return ''
    }

    $text = [string] $Value
    if ($text.IndexOfAny(@([char]34, [char]44, [char]13, [char]10)) -ge 0) {
        return '"' + $text.Replace('"', '""') + '"'
    }

    return $text
}

function ConvertTo-CsvLine {
    param([hashtable] $Row)

    $fields = New-Object System.Collections.Generic.List[string]
    foreach ($column in $Columns) {
        if ($Row.ContainsKey($column)) {
            $fields.Add((ConvertTo-CsvField $Row[$column]))
        } else {
            $fields.Add('')
        }
    }
    return [string]::Join(',', $fields.ToArray())
}

function Ensure-CsvHeader {
    Initialize-Storage

    $header = [string]::Join(',', $Columns)
    if (-not (Test-Path -LiteralPath $LogPath)) {
        $utf8Bom = New-Object System.Text.UTF8Encoding($true)
        [System.IO.File]::WriteAllText($LogPath, $header + [Environment]::NewLine, $utf8Bom)
        return
    }

    $firstLine = $null
    try {
        $reader = [System.IO.File]::OpenText($LogPath)
        try {
            $firstLine = $reader.ReadLine()
        } finally {
            $reader.Close()
        }
    } catch {
        Write-ProfilerError ('Unable to inspect CSV header: {0}' -f $_.Exception.Message)
    }

    if ([string]::IsNullOrWhiteSpace($firstLine)) {
        $utf8Bom = New-Object System.Text.UTF8Encoding($true)
        [System.IO.File]::WriteAllText($LogPath, $header + [Environment]::NewLine, $utf8Bom)
    }
}

function Append-CsvRow {
    param([hashtable] $Row)

    Ensure-CsvHeader
    $line = ConvertTo-CsvLine -Row $Row
    Add-Content -LiteralPath $LogPath -Value $line -Encoding UTF8
}

function Invoke-Safely {
    param(
        [scriptblock] $Script,
        [string] $Context
    )

    try {
        return & $Script
    } catch {
        if ($Context) {
            Write-ProfilerError ('{0}: {1}' -f $Context, $_.Exception.Message)
        }
        return $null
    }
}

function Get-FirstCimInstance {
    param(
        [string] $Namespace,
        [string] $ClassName
    )

    return Invoke-Safely -Context $ClassName -Script {
        $items = Get-CimInstance -Namespace $Namespace -ClassName $ClassName -ErrorAction Stop
        foreach ($item in $items) {
            return $item
        }
        return $null
    }
}

$Script:IsSamsungDeviceCache = $null
function Test-IsSamsungDevice {
    if ($null -ne $Script:IsSamsungDeviceCache) {
        return [bool] $Script:IsSamsungDeviceCache
    }

    $system = Get-FirstCimInstance -Namespace 'root\cimv2' -ClassName 'Win32_ComputerSystem'
    $product = Get-FirstCimInstance -Namespace 'root\cimv2' -ClassName 'Win32_ComputerSystemProduct'
    $parts = @()
    if ($null -ne $system) {
        if ($system.PSObject.Properties.Name -contains 'Manufacturer') { $parts += [string] $system.Manufacturer }
        if ($system.PSObject.Properties.Name -contains 'Model') { $parts += [string] $system.Model }
    }
    if ($null -ne $product) {
        if ($product.PSObject.Properties.Name -contains 'Vendor') { $parts += [string] $product.Vendor }
        if ($product.PSObject.Properties.Name -contains 'Name') { $parts += [string] $product.Name }
    }

    $text = [string]::Join(' ', $parts)
    $Script:IsSamsungDeviceCache = ($text -match 'Samsung')
    return [bool] $Script:IsSamsungDeviceCache
}

function Get-ModeTag {
    if (-not [string]::IsNullOrWhiteSpace($ModeTagOverride)) {
        return $ModeTagOverride
    }

    if (-not (Test-Path -LiteralPath $ModeTagPath)) {
        return 'untagged'
    }

    $value = Invoke-Safely -Context 'Read mode tag' -Script {
        $raw = Get-Content -LiteralPath $ModeTagPath -Encoding UTF8 -ErrorAction Stop
        return (($raw -join ' ').Trim())
    }

    if ([string]::IsNullOrWhiteSpace($value)) {
        return 'untagged'
    }

    return $value
}

function ConvertTo-NullableDouble {
    param($Value)

    if ($null -eq $Value -or $Value -eq '') {
        return $null
    }

    try {
        return [double]::Parse(([string] $Value), [System.Globalization.CultureInfo]::InvariantCulture)
    } catch {
        return $null
    }
}

function Format-InvariantNumber {
    param(
        [Nullable[double]] $Value,
        [int] $Decimals = 2
    )

    if ($null -eq $Value -or -not $Value.HasValue) {
        return ''
    }

    return $Value.Value.ToString(('F{0}' -f $Decimals), [System.Globalization.CultureInfo]::InvariantCulture)
}

function Get-ActivePowerPlan {
    $result = @{
        Guid = ''
        Name = ''
    }

    $lines = Invoke-Safely -Context 'powercfg active scheme' -Script {
        return (& powercfg.exe /GETACTIVESCHEME 2>$null)
    }

    if ($null -eq $lines) {
        return $result
    }

    $text = ($lines -join ' ')
    if ($text -match '([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})') {
        $result.Guid = $Matches[1]
    }
    if ($text -match '\(([^)]+)\)') {
        $result.Name = $Matches[1]
    }

    return $result
}

function Get-PowerSettingDcValue {
    param(
        [string] $SubGroup,
        [string] $Setting
    )

    $lines = Invoke-Safely -Context ('powercfg {0}' -f $Setting) -Script {
        return (& powercfg.exe /QUERY SCHEME_CURRENT $SubGroup $Setting 2>$null)
    }

    if ($null -eq $lines) {
        return ''
    }

    foreach ($line in $lines) {
        if ($line -match 'Current DC Power Setting Index:\s*0x([0-9a-fA-F]+)') {
            return [convert]::ToInt32($Matches[1], 16).ToString([System.Globalization.CultureInfo]::InvariantCulture)
        }
    }

    return ''
}

function Get-RegistryValueSafely {
    param(
        [string] $Path,
        [string] $Name
    )

    return Invoke-Safely -Context ('registry {0}' -f $Name) -Script {
        if (-not (Test-Path -LiteralPath $Path)) {
            return ''
        }
        $item = Get-ItemProperty -LiteralPath $Path -Name $Name -ErrorAction Stop
        return [string] $item.$Name
    }
}

function Get-SamsungSettingsHints {
    $result = @{
        PerformanceValue = ''
        PerformanceModeHint = ''
        PerformanceModeLabel = ''
        PerformanceReadSource = ''
        WindowsPowerOption = ''
        BatteryProtectOn = ''
        BatteryProtectLimitPct = ''
    }

    $settingsRoot = 'HKLM:\SOFTWARE\Samsung\SamsungSettings'
    $hasSamsungRegistry = Test-Path -LiteralPath $settingsRoot -ErrorAction SilentlyContinue
    if (-not $hasSamsungRegistry -and -not (Test-IsSamsungDevice)) {
        return $result
    }

    $performance = Invoke-Safely -Context 'Samsung performance settings' -Script {
        $path = 'HKLM:\SOFTWARE\Samsung\SamsungSettings\ModulePerformance'
        if (Test-Path -LiteralPath $path) {
            return Get-ItemProperty -LiteralPath $path -ErrorAction Stop
        }
        return $null
    }

    if ($null -ne $performance) {
        if ($performance.PSObject.Properties.Name -contains 'Value') {
            $result.PerformanceValue = [string] $performance.Value
        }
        if ($performance.PSObject.Properties.Name -contains 'PerfModeProcted') {
            $rawMode = [string] $performance.PerfModeProcted
            if ($rawMode -eq 'Optimize') {
                $result.PerformanceModeHint = 'Optimize'
                $result.PerformanceModeLabel = 'Optimized'
                $result.PerformanceReadSource = 'PerfModeProcted'
            } elseif ($rawMode -eq 'HighPerf') {
                $result.PerformanceModeHint = 'HighPerf'
                $result.PerformanceModeLabel = 'High Performance'
                $result.PerformanceReadSource = 'PerfModeProcted'
            } elseif ($rawMode -eq 'LowNoise') {
                $result.PerformanceModeHint = 'LowNoise'
                $result.PerformanceModeLabel = 'Quiet'
                $result.PerformanceReadSource = 'PerfModeProcted'
            } elseif ($rawMode -eq 'FanOff') {
                $result.PerformanceModeHint = 'FanOff'
                $result.PerformanceModeLabel = 'Silent'
                $result.PerformanceReadSource = 'PerfModeProcted'
            } elseif (-not [string]::IsNullOrWhiteSpace($rawMode)) {
                $result.PerformanceModeHint = $rawMode
                $result.PerformanceModeLabel = $rawMode
                $result.PerformanceReadSource = 'PerfModeProcted'
            }
        }
        if ([string]::IsNullOrWhiteSpace($result.PerformanceModeHint) -and -not [string]::IsNullOrWhiteSpace($result.PerformanceValue)) {
            $result.PerformanceModeHint = ('Value={0}' -f $result.PerformanceValue)
            $result.PerformanceReadSource = 'Value'
            if ($result.PerformanceValue -eq '0') { $result.PerformanceModeLabel = 'Silent' }
            elseif ($result.PerformanceValue -eq '1') { $result.PerformanceModeLabel = 'Quiet' }
            elseif ($result.PerformanceValue -eq '2') { $result.PerformanceModeLabel = 'Optimized' }
            elseif ($result.PerformanceValue -eq '3') { $result.PerformanceModeLabel = 'High Performance' }
            else { $result.PerformanceModeLabel = $result.PerformanceModeHint }
        }
        if ($performance.PSObject.Properties.Name -contains 'WindowsPowerOption') {
            $result.WindowsPowerOption = [string] $performance.WindowsPowerOption
        }
    }

    $protectBattery = Invoke-Safely -Context 'Samsung protect battery settings' -Script {
        $path = 'HKLM:\SOFTWARE\Samsung\SamsungSettings\ModuleProtectBattery'
        if (Test-Path -LiteralPath $path) {
            return Get-ItemProperty -LiteralPath $path -ErrorAction Stop
        }
        return $null
    }

    if ($null -ne $protectBattery) {
        if ($protectBattery.PSObject.Properties.Name -contains 'OnOff') {
            $result.BatteryProtectOn = [string] ([int] $protectBattery.OnOff -ne 0)
        }
        if ($protectBattery.PSObject.Properties.Name -contains 'Value') {
            $result.BatteryProtectLimitPct = [string] $protectBattery.Value
        }
    }

    return $result
}

function Get-BrightnessPct {
    $brightness = Get-FirstCimInstance -Namespace 'root\wmi' -ClassName 'WmiMonitorBrightness'
    if ($null -eq $brightness) {
        return ''
    }
    if ($brightness.PSObject.Properties.Name -contains 'CurrentBrightness') {
        return [string] $brightness.CurrentBrightness
    }
    return ''
}

function Get-RefreshRateHz {
    $values = Invoke-Safely -Context 'refresh rate' -Script {
        $controllers = Get-CimInstance -ClassName Win32_VideoController -ErrorAction Stop
        $rates = @()
        foreach ($controller in $controllers) {
            if ($controller.CurrentRefreshRate -and $controller.CurrentRefreshRate -gt 1) {
                $rates += [int] $controller.CurrentRefreshRate
            }
        }
        return $rates | Sort-Object -Unique
    }

    if ($null -eq $values -or @($values).Count -eq 0) {
        return ''
    }

    return ([string]::Join(';', @($values)))
}

function Get-DisplayResolutionInfo {
    $result = @{
        Resolution = ''
        PixelCount = ''
    }

    $controllers = Invoke-Safely -Context 'display resolution' -Script {
        return Get-CimInstance -ClassName Win32_VideoController -ErrorAction Stop
    }

    if ($null -eq $controllers) {
        return $result
    }

    $items = @()
    $pixelCounts = @()
    foreach ($controller in $controllers) {
        $w = $null
        $h = $null
        if ($controller.CurrentHorizontalResolution -and $controller.CurrentVerticalResolution) {
            $w = [int] $controller.CurrentHorizontalResolution
            $h = [int] $controller.CurrentVerticalResolution
        }
        if ($null -ne $w -and $null -ne $h -and $w -gt 0 -and $h -gt 0) {
            $items += ('{0}x{1}' -f $w, $h)
            $pixelCounts += ($w * $h)
        }
    }

    if ($items.Count -gt 0) {
        $result.Resolution = [string]::Join(';', @($items | Sort-Object -Unique))
        $result.PixelCount = (($pixelCounts | Measure-Object -Sum).Sum).ToString('F0', [System.Globalization.CultureInfo]::InvariantCulture)
    }

    return $result
}

function Get-LidPresent {
    $found = Invoke-Safely -Context 'lid present' -Script {
        $items = Get-CimInstance -ClassName Win32_PnPEntity -ErrorAction Stop |
            Where-Object { $_.Name -match 'lid|ACPI Lid' -or $_.DeviceID -match 'PNP0C0D' } |
            Select-Object -First 1
        return ($null -ne $items)
    }

    if ($null -eq $found) {
        return ''
    }
    return [string] [bool] $found
}

function Get-TotalCpuPct {
    $processors = Invoke-Safely -Context 'cpu load' -Script {
        return Get-CimInstance -ClassName Win32_Processor -ErrorAction Stop
    }

    if ($null -eq $processors) {
        return ''
    }

    $loads = @()
    foreach ($processor in $processors) {
        if ($null -ne $processor.LoadPercentage) {
            $loads += [double] $processor.LoadPercentage
        }
    }

    if ($loads.Count -eq 0) {
        return ''
    }

    $avg = ($loads | Measure-Object -Average).Average
    return $avg.ToString('F1', [System.Globalization.CultureInfo]::InvariantCulture)
}

function Get-MemoryUsedPct {
    $os = Invoke-Safely -Context 'memory load' -Script {
        return Get-CimInstance -ClassName Win32_OperatingSystem -ErrorAction Stop
    }

    if ($null -eq $os -or -not $os.TotalVisibleMemorySize) {
        return ''
    }

    $used = [double] ($os.TotalVisibleMemorySize - $os.FreePhysicalMemory)
    $total = [double] $os.TotalVisibleMemorySize
    if ($total -le 0) {
        return ''
    }

    return (($used / $total) * 100.0).ToString('F1', [System.Globalization.CultureInfo]::InvariantCulture)
}

function Test-ProcessName {
    param([string[]] $Names)

    $all = Invoke-Safely -Context 'process list' -Script {
        return Get-Process -ErrorAction Stop
    }
    if ($null -eq $all) {
        return ''
    }

    foreach ($process in $all) {
        foreach ($name in $Names) {
            if ($process.ProcessName -like $name) {
                return 'True'
            }
        }
    }
    return 'False'
}

function Get-HasVPN {
    $adapters = Invoke-Safely -Context 'vpn adapters' -Script {
        return Get-CimInstance -ClassName Win32_NetworkAdapter -ErrorAction Stop |
            Where-Object { $_.NetEnabled -eq $true }
    }

    if ($null -eq $adapters) {
        return ''
    }

    foreach ($adapter in $adapters) {
        $name = [string] $adapter.Name
        if ($name -match 'VPN|TAP|TUN|WireGuard|OpenVPN|AnyConnect|GlobalProtect|Fortinet|Pulse|Zscaler') {
            return 'True'
        }
    }
    return 'False'
}

function Get-TopCpu {
    $items = Invoke-Safely -Context 'top cpu' -Script {
        return Get-Process -ErrorAction Stop |
            Where-Object { $null -ne $_.CPU } |
            Select-Object Id, ProcessName, CPU
    }

    if ($null -eq $items) {
        return ''
    }

    $current = @{}
    foreach ($item in $items) {
        $current[[string] $item.Id] = [pscustomobject] @{
            ProcessName = [string] $item.ProcessName
            CPU = [double] $item.CPU
        }
    }

    if ($null -eq $Script:LastCpuSnapshot) {
        $Script:LastCpuSnapshot = $current
        return ''
    }

    $topItems = @()
    foreach ($id in $current.Keys) {
        $cpu = [double] $current[$id].CPU
        $previous = $null
        if ($Script:LastCpuSnapshot.ContainsKey($id)) {
            $previous = [double] $Script:LastCpuSnapshot[$id].CPU
        }
        $delta = $cpu
        if ($null -ne $previous) {
            $delta = $cpu - $previous
        }
        if ($delta -gt 0.01) {
            $topItems += [pscustomobject] @{
                ProcessName = $current[$id].ProcessName
                CPU = $delta
            }
        }
    }

    if ($topItems.Count -eq 0) {
        $Script:LastCpuSnapshot = $current
        return ''
    }

    $topItems = @($topItems | Sort-Object -Property CPU -Descending | Select-Object -First 5)
    $Script:LastCpuSnapshot = $current

    $parts = @()
    foreach ($item in $topItems) {
        $cpu = ([double] $item.CPU).ToString('F1', [System.Globalization.CultureInfo]::InvariantCulture)
        $parts += ('{0}:{1}s' -f $item.ProcessName, $cpu)
    }
    return [string]::Join('; ', $parts)
}

function New-SampleRow {
    $now = Get-Date

    $status = Get-FirstCimInstance -Namespace 'root\wmi' -ClassName 'BatteryStatus'
    $staticData = Get-FirstCimInstance -Namespace 'root\wmi' -ClassName 'BatteryStaticData'
    $fullData = Get-FirstCimInstance -Namespace 'root\wmi' -ClassName 'BatteryFullChargedCapacity'
    $battery = Get-FirstCimInstance -Namespace 'root\cimv2' -ClassName 'Win32_Battery'

    $remaining = $null
    $rate = $null
    $voltage = $null
    $powerOnline = ''
    $charging = ''
    $discharging = ''

    if ($null -ne $status) {
        if ($status.PSObject.Properties.Name -contains 'RemainingCapacity') { $remaining = ConvertTo-NullableDouble $status.RemainingCapacity }
        if ($status.PSObject.Properties.Name -contains 'Rate') { $rate = ConvertTo-NullableDouble $status.Rate }
        if ($status.PSObject.Properties.Name -contains 'Voltage') { $voltage = ConvertTo-NullableDouble $status.Voltage }
        if ($status.PSObject.Properties.Name -contains 'PowerOnline') { $powerOnline = [string] [bool] $status.PowerOnline }
        if ($status.PSObject.Properties.Name -contains 'Charging') { $charging = [string] [bool] $status.Charging }
        if ($status.PSObject.Properties.Name -contains 'Discharging') { $discharging = [string] [bool] $status.Discharging }
    }

    $percent = ''
    if ($null -ne $battery -and $null -ne $battery.EstimatedChargeRemaining) {
        $percent = [string] $battery.EstimatedChargeRemaining
    }

    $designCapacity = $null
    if ($null -ne $staticData -and $staticData.PSObject.Properties.Name -contains 'DesignedCapacity') {
        $designCapacity = ConvertTo-NullableDouble $staticData.DesignedCapacity
    }

    $fullChargeCapacity = $null
    if ($null -ne $fullData -and $fullData.PSObject.Properties.Name -contains 'FullChargedCapacity') {
        $fullChargeCapacity = ConvertTo-NullableDouble $fullData.FullChargedCapacity
    }

    $health = $null
    if ($null -ne $designCapacity -and $null -ne $fullChargeCapacity -and $designCapacity -gt 0) {
        $health = ($fullChargeCapacity / $designCapacity) * 100.0
    }

    $dischargeRate = ''
    $chargeRate = ''
    $dischargeW = ''
    $chargeW = ''
    if ($null -ne $rate) {
        if ($rate -lt 0) {
            $dischargeRate = [math]::Abs($rate).ToString('F0', [System.Globalization.CultureInfo]::InvariantCulture)
            $dischargeW = ([math]::Abs($rate) / 1000.0).ToString('F2', [System.Globalization.CultureInfo]::InvariantCulture)
        } elseif ($rate -gt 0) {
            $chargeRate = $rate.ToString('F0', [System.Globalization.CultureInfo]::InvariantCulture)
            $chargeW = ($rate / 1000.0).ToString('F2', [System.Globalization.CultureInfo]::InvariantCulture)
        }
    }

    $plan = Get-ActivePowerPlan
    $samsung = Get-SamsungSettingsHints
    $display = Get-DisplayResolutionInfo
    $batterySaver = Get-RegistryValueSafely -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\BatterySaver' -Name 'BatterySaverEnabled'
    if ([string]::IsNullOrWhiteSpace($batterySaver)) {
        $batterySaver = Get-RegistryValueSafely -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\BatterySaver\Status' -Name 'BatterySaverOn'
    }

    $row = @{}
    $row.TimeLocal = $now.ToString('yyyy-MM-dd HH:mm:ss')
    $row.TimeUtc = $now.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
    $row.PowerOnline = $powerOnline
    $row.Charging = $charging
    $row.Discharging = $discharging
    $row.Percent = $percent
    $row.Remaining_mWh = if ($null -ne $remaining) { $remaining.ToString('F0', [System.Globalization.CultureInfo]::InvariantCulture) } else { '' }
    $row.DischargeRate_mW = $dischargeRate
    $row.ChargeRate_mW = $chargeRate
    $row.Discharge_W = $dischargeW
    $row.Charge_W = $chargeW
    $row.Voltage_mV = if ($null -ne $voltage) { $voltage.ToString('F0', [System.Globalization.CultureInfo]::InvariantCulture) } else { '' }
    $row.DesignCapacity_mWh = if ($null -ne $designCapacity) { $designCapacity.ToString('F0', [System.Globalization.CultureInfo]::InvariantCulture) } else { '' }
    $row.FullChargeCapacity_mWh = if ($null -ne $fullChargeCapacity) { $fullChargeCapacity.ToString('F0', [System.Globalization.CultureInfo]::InvariantCulture) } else { '' }
    $row.BatteryHealthPct = Format-InvariantNumber -Value $health -Decimals 1
    $row.UserModeTag = Get-ModeTag
    $row.ActivePowerPlanGuid = $plan.Guid
    $row.ActivePowerPlanName = $plan.Name
    $row.EnergySaverStatus = Get-RegistryValueSafely -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\EnergySaver' -Name 'EnergySaverStatus'
    $row.BatterySaverEnabled = $batterySaver
    $row.BrightnessPct = Get-BrightnessPct
    $row.RefreshRateHz = Get-RefreshRateHz
    $row.DisplayResolution = $display.Resolution
    $row.DisplayPixelCount = $display.PixelCount
    $row.CpuMaxPct_DC = Get-PowerSettingDcValue -SubGroup 'SUB_PROCESSOR' -Setting 'PROCTHROTTLEMAX'
    $row.CpuMinPct_DC = Get-PowerSettingDcValue -SubGroup 'SUB_PROCESSOR' -Setting 'PROCTHROTTLEMIN'
    $row.CpuEpp_DC = Get-PowerSettingDcValue -SubGroup 'SUB_PROCESSOR' -Setting 'PERFEPP'
    $row.LidPresent = Get-LidPresent
    $row.TotalCpuPct = Get-TotalCpuPct
    $row.MemoryUsedPct = Get-MemoryUsedPct
    $row.HasWSL = Test-ProcessName -Names @('wsl', 'wslhost', 'vmmem*')
    $row.HasDocker = Test-ProcessName -Names @('Docker Desktop', 'com.docker*', 'dockerd')
    $row.HasVPN = Get-HasVPN
    $row.HasBrowser = Test-ProcessName -Names @('chrome', 'msedge', 'firefox', 'brave', 'vivaldi', 'opera', 'iexplore')
    $row.TopCPU = Get-TopCpu
    $row.SamsungPerformanceValue = $samsung.PerformanceValue
    $row.SamsungPerformanceModeHint = $samsung.PerformanceModeHint
    $row.SamsungPerformanceModeLabel = $samsung.PerformanceModeLabel
    $row.SamsungPerformanceReadSource = $samsung.PerformanceReadSource
    $row.SamsungWindowsPowerOption = $samsung.WindowsPowerOption
    $row.SamsungBatteryProtectOn = $samsung.BatteryProtectOn
    $row.SamsungBatteryProtectLimitPct = $samsung.BatteryProtectLimitPct

    return $row
}

function Test-ProgressTruthy {
    param($Value)

    if ($null -eq $Value) {
        return $false
    }

    $text = ([string] $Value).Trim()
    return ($text -match '^(?i:true|1|yes|on)$')
}

function Resolve-ProgressLanguage {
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

function Get-ProgressText {
    param(
        [string] $Ko,
        [string] $En
    )

    if ($Script:ProgressLanguageResolved -eq 'ko') {
        return $Ko
    }

    return $En
}

function Format-ProgressElapsedLabel {
    param([int] $ElapsedSeconds)

    if ($Script:ProgressLanguageResolved -eq 'ko') {
        if ($ElapsedSeconds -lt 60) {
            return ('{0}초째' -f $ElapsedSeconds)
        }

        $elapsedMinutes = [int] [math]::Floor($ElapsedSeconds / 60)
        $remainingSeconds = $ElapsedSeconds % 60
        if ($remainingSeconds -eq 0) {
            return ('{0}분째' -f $elapsedMinutes)
        }

        return ('{0}분 {1}초째' -f $elapsedMinutes, $remainingSeconds)
    }

    if ($ElapsedSeconds -lt 60) {
        return ('{0} sec' -f $ElapsedSeconds)
    }

    $minutes = [int] [math]::Floor($ElapsedSeconds / 60)
    $seconds = $ElapsedSeconds % 60
    if ($seconds -eq 0) {
        return ('{0} min' -f $minutes)
    }

    return ('{0} min {1} sec' -f $minutes, $seconds)
}

function Get-ProgressRowValue {
    param(
        [hashtable] $Row,
        [string] $Name
    )

    if ($null -eq $Row) {
        return ''
    }

    if ($Row.ContainsKey($Name)) {
        return $Row[$Name]
    }

    return ''
}

function Get-ProgressPercent {
    param(
        [datetime] $StartedAt,
        [double] $TotalSeconds,
        [int] $SamplesWritten
    )

    if ($TotalSeconds -gt 0) {
        $elapsedSeconds = ((Get-Date) - $StartedAt).TotalSeconds
        return [int] [math]::Min(99, [math]::Max(0, [math]::Floor(($elapsedSeconds / $TotalSeconds) * 100.0)))
    }

    if ($SampleCount -gt 0) {
        return [int] [math]::Min(99, [math]::Max(0, [math]::Floor(($SamplesWritten / [double] $SampleCount) * 100.0)))
    }

    return 0
}

function Get-ProgressSecondsRemaining {
    param(
        [datetime] $StartedAt,
        [double] $TotalSeconds
    )

    if ($TotalSeconds -le 0) {
        return -1
    }

    return [int] [math]::Max(0, $TotalSeconds - ((Get-Date) - $StartedAt).TotalSeconds)
}

function Format-ProgressRowStatus {
    param(
        [hashtable] $Row,
        [int] $SamplesWritten
    )

    $elapsedSeconds = [int] [math]::Max(1, $SamplesWritten * $SampleIntervalSeconds)
    $elapsedLabel = Format-ProgressElapsedLabel -ElapsedSeconds $elapsedSeconds
    $parts = @($elapsedLabel)

    $percent = Get-ProgressRowValue -Row $Row -Name 'Percent'
    if (-not [string]::IsNullOrWhiteSpace([string] $percent)) {
        $parts += ((Get-ProgressText '배터리 {0}%' 'Battery {0}%') -f $percent)
    }

    if (Test-ProgressTruthy (Get-ProgressRowValue -Row $Row -Name 'Discharging')) {
        $parts += (Get-ProgressText '배터리 사용' 'On battery')
        $dischargeW = ConvertTo-NullableDouble (Get-ProgressRowValue -Row $Row -Name 'Discharge_W')
        if ($null -ne $dischargeW -and $dischargeW -gt 0) {
            $parts += ('{0} W' -f $dischargeW.ToString('F1', [System.Globalization.CultureInfo]::InvariantCulture))
        }
    } elseif (Test-ProgressTruthy (Get-ProgressRowValue -Row $Row -Name 'Charging')) {
        $parts += (Get-ProgressText '충전 중' 'Charging')
        $chargeW = ConvertTo-NullableDouble (Get-ProgressRowValue -Row $Row -Name 'Charge_W')
        if ($null -ne $chargeW -and $chargeW -gt 0) {
            $parts += ((Get-ProgressText '충전 {0} W' '{0} W charge') -f $chargeW.ToString('F1', [System.Globalization.CultureInfo]::InvariantCulture))
        }
    } elseif (Test-ProgressTruthy (Get-ProgressRowValue -Row $Row -Name 'PowerOnline')) {
        $parts += (Get-ProgressText '전원 연결' 'Plugged in')
    } else {
        $parts += (Get-ProgressText '전원 상태 미확인' 'Power state unknown')
    }

    return ([string]::Join(' · ', $parts))
}

function Update-LoggerProgress {
    param(
        [datetime] $StartedAt,
        [double] $TotalSeconds,
        [hashtable] $LastRow,
        [int] $SamplesWritten
    )

    if (-not $ShowProgress) {
        return
    }

    $status = Format-ProgressRowStatus -Row $LastRow -SamplesWritten $SamplesWritten
    Write-Progress -Activity (Get-ProgressText '배터리 전력 진단' 'Battery Power Diagnostics') `
        -Status $status `
        -PercentComplete (Get-ProgressPercent -StartedAt $StartedAt -TotalSeconds $TotalSeconds -SamplesWritten $SamplesWritten) `
        -SecondsRemaining (Get-ProgressSecondsRemaining -StartedAt $StartedAt -TotalSeconds $TotalSeconds)
}

function Wait-LoggerInterval {
    param(
        [int] $Seconds,
        [datetime] $StartedAt,
        [double] $TotalSeconds,
        [hashtable] $LastRow,
        [int] $SamplesWritten
    )

    if ($Seconds -le 0) {
        return
    }

    if (-not $ShowProgress) {
        Start-Sleep -Seconds $Seconds
        return
    }

    for ($i = 0; $i -lt $Seconds; $i++) {
        Update-LoggerProgress -StartedAt $StartedAt -TotalSeconds $TotalSeconds -LastRow $LastRow -SamplesWritten $SamplesWritten
        Start-Sleep -Seconds 1
    }
}

if ($SampleIntervalSeconds -lt 5) {
    throw 'SampleIntervalSeconds must be 5 or greater.'
}
if ($DurationMinutes -lt 0 -or $DurationSeconds -lt 0 -or $SampleCount -lt 0) {
    throw 'Duration and sample count values cannot be negative.'
}

$Script:ProgressLanguageResolved = Resolve-ProgressLanguage -RequestedLanguage $ProgressLanguage
Initialize-Storage

$finiteSession = ($DurationMinutes -gt 0 -or $DurationSeconds -gt 0 -or $SampleCount -gt 0)
$sessionEndsAt = $null
$totalDurationSeconds = 0.0
if ($DurationMinutes -gt 0 -or $DurationSeconds -gt 0) {
    $totalDurationSeconds = ([double] $DurationSeconds) + (([double] $DurationMinutes) * 60.0)
    $sessionEndsAt = (Get-Date).AddSeconds($totalDurationSeconds)
}

$createdNew = $false
$mutex = New-Object System.Threading.Mutex($true, 'Local\BatteryPowerProfiler.Logger', [ref] $createdNew)
if (-not $createdNew) {
    Write-ProfilerError 'Logger already running; duplicate instance exited.'
    return
}

try {
    Ensure-CsvHeader
    $samplesWritten = 0
    $startedAt = Get-Date
    $lastRow = $null
    while ($true) {
        try {
            $row = New-SampleRow
            Append-CsvRow -Row $row
            $samplesWritten++
            $lastRow = $row
            if ($ShowProgress) {
                Update-LoggerProgress -StartedAt $startedAt -TotalSeconds $totalDurationSeconds -LastRow $lastRow -SamplesWritten $samplesWritten
                Write-Host (Format-ProgressRowStatus -Row $lastRow -SamplesWritten $samplesWritten)
            }
        } catch {
            Write-ProfilerError ('Sample failed: {0}' -f $_.Exception.Message)
        }

        if ($SampleCount -gt 0 -and $samplesWritten -ge $SampleCount) {
            break
        }

        if ($null -ne $sessionEndsAt) {
            $secondsLeft = ($sessionEndsAt - (Get-Date)).TotalSeconds
            if ($secondsLeft -le 0) {
                break
            }
            Wait-LoggerInterval -Seconds ([int] [math]::Max(1, [math]::Min([double] $SampleIntervalSeconds, $secondsLeft))) -StartedAt $startedAt -TotalSeconds $totalDurationSeconds -LastRow $lastRow -SamplesWritten $samplesWritten
        } elseif ($finiteSession) {
            break
        } else {
            Wait-LoggerInterval -Seconds $SampleIntervalSeconds -StartedAt $startedAt -TotalSeconds $totalDurationSeconds -LastRow $lastRow -SamplesWritten $samplesWritten
        }
    }

    if ($GenerateReport) {
        $reportScript = Join-Path (Split-Path -Parent $MyInvocation.MyCommand.Path) 'New-BatteryProfilerReport.ps1'
        if (-not (Test-Path -LiteralPath $reportScript)) {
            $reportScript = Join-Path $AppDir 'New-BatteryProfilerReport.ps1'
        }
        if (-not (Test-Path -LiteralPath $reportScript)) {
            throw 'New-BatteryProfilerReport.ps1 was not found next to the logger or in the profiler app directory.'
        }

        if ([string]::IsNullOrWhiteSpace($ReportOutputPath)) {
            $stamp = (Get-Date).ToString('yyyyMMdd_HHmmss')
            $ReportOutputPath = Join-Path (Join-Path $AppDir 'reports') ('BatteryPowerReport_{0}.html' -f $stamp)
        }

        if ($ShowProgress) {
            & $reportScript -LogPath $LogPath -OutputPath $ReportOutputPath -Quiet
        } else {
            & $reportScript -LogPath $LogPath -OutputPath $ReportOutputPath
            Write-Host ('Session CSV: {0}' -f $LogPath)
            Write-Host ('Report HTML: {0}' -f $ReportOutputPath)
        }
    }
} finally {
    if ($ShowProgress) {
        Write-Progress -Activity (Get-ProgressText '배터리 전력 진단' 'Battery Power Diagnostics') -Completed
    }
    if ($null -ne $mutex) {
        $mutex.ReleaseMutex() | Out-Null
        $mutex.Dispose()
    }
}
