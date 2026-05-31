param(
    [string] $LogPath = (Join-Path (Join-Path $env:LOCALAPPDATA 'BatteryPowerProfiler') 'battery_power_log.csv'),
    [string] $OutputPath,
    [string] $DeviceModelOverride,
    [switch] $SkipOfficialBatteryReport,
    [switch] $Quiet
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$AppDir = Join-Path $env:LOCALAPPDATA 'BatteryPowerProfiler'
$ReportsDir = Join-Path $AppDir 'reports'

function HtmlEncode {
    param($Value)
    if ($null -eq $Value) {
        return ''
    }
    return [System.Net.WebUtility]::HtmlEncode([string] $Value)
}

function AttrEncode {
    param($Value)
    return (HtmlEncode $Value).Replace("'", '&#39;')
}

function Parse-Decimal {
    param($Value)
    if ($null -eq $Value) {
        return $null
    }
    $text = ([string] $Value).Trim()
    if ($text.Length -eq 0) {
        return $null
    }
    $parsed = 0.0
    if ([double]::TryParse($text, [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref] $parsed)) {
        return $parsed
    }
    return $null
}

function Parse-MWhText {
    param($Value)
    if ($null -eq $Value) {
        return $null
    }

    $text = ([string] $Value).Trim()
    if ($text.Length -eq 0) {
        return $null
    }

    $match = [System.Text.RegularExpressions.Regex]::Match($text, '([0-9][0-9,\.\s]*)\s*mWh', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
    if (-not $match.Success) {
        $match = [System.Text.RegularExpressions.Regex]::Match($text, '([0-9][0-9,\.\s]*)')
    }
    if (-not $match.Success) {
        return $null
    }

    $numberText = ($match.Groups[1].Value -replace '[,\s]', '')
    return Parse-Decimal $numberText
}

function Parse-IntegerText {
    param($Value)
    if ($null -eq $Value) {
        return $null
    }

    $text = ([string] $Value).Trim()
    $match = [System.Text.RegularExpressions.Regex]::Match($text, '([0-9][0-9,\s]*)')
    if (-not $match.Success) {
        return $null
    }

    $numberText = ($match.Groups[1].Value -replace '[,\s]', '')
    $parsed = 0
    if ([int]::TryParse($numberText, [ref] $parsed)) {
        return $parsed
    }
    return $null
}

function Parse-Bool {
    param($Value)
    if ($null -eq $Value) {
        return $false
    }
    $text = ([string] $Value).Trim().ToLowerInvariant()
    return ($text -eq 'true' -or $text -eq '1' -or $text -eq 'yes')
}

function Get-Field {
    param(
        $Row,
        [string] $Name
    )

    if ($null -eq $Row) {
        return ''
    }
    if ($Row.PSObject.Properties.Name -contains $Name) {
        return $Row.$Name
    }
    return ''
}

function Get-BatteryReportLabelValue {
    param(
        [string] $Html,
        [string] $Label
    )

    if ([string]::IsNullOrWhiteSpace($Html) -or [string]::IsNullOrWhiteSpace($Label)) {
        return ''
    }

    $classPattern = "class\s*=\s*[""']label[""']"
    $pattern = '<span[^>]*' + $classPattern + '[^>]*>\s*' + [System.Text.RegularExpressions.Regex]::Escape($Label) + '\s*</span>\s*</td>\s*<td[^>]*>(.*?)</td>'
    $options = [System.Text.RegularExpressions.RegexOptions]::IgnoreCase -bor [System.Text.RegularExpressions.RegexOptions]::Singleline
    $match = [System.Text.RegularExpressions.Regex]::Match($Html, $pattern, $options)
    if (-not $match.Success) {
        return ''
    }

    $value = [System.Text.RegularExpressions.Regex]::Replace($match.Groups[1].Value, '<[^>]+>', ' ')
    $value = [System.Net.WebUtility]::HtmlDecode($value)
    return (($value -replace '\s+', ' ').Trim())
}

function Get-WindowsBatteryReportInfo {
    param([string] $ReportOutputPath)

    $targetDir = Split-Path -Parent $ReportOutputPath
    if ([string]::IsNullOrWhiteSpace($targetDir)) {
        $targetDir = (Get-Location).Path
    }
    if (-not (Test-Path -LiteralPath $targetDir)) {
        return [pscustomobject] @{
            Available = $false
            Source = 'unavailable'
            Error = ('Output directory does not exist: {0}' -f $targetDir)
            ReportPath = ''
            Name = ''
            Manufacturer = ''
            DesignCapacityMWh = $null
            FullChargeCapacityMWh = $null
            BatteryHealthPct = $null
            CycleCount = $null
        }
    }

    $stamp = (Get-Date).ToString('yyyyMMdd_HHmmss_fff')
    $tempReportPath = Join-Path $targetDir ('BatteryPowerProfiler_WindowsBatteryReport_{0}.html' -f $stamp)

    try {
        $powercfgOutput = @(& powercfg.exe /batteryreport /output $tempReportPath 2>&1)
        $exitCode = $LASTEXITCODE
        if (($exitCode -ne 0) -and -not (Test-Path -LiteralPath $tempReportPath)) {
            throw ('powercfg /batteryreport failed with exit code {0}: {1}' -f $exitCode, ([string]::Join(' ', $powercfgOutput)))
        }
        if (-not (Test-Path -LiteralPath $tempReportPath)) {
            throw 'powercfg /batteryreport did not create a report file.'
        }

        $reader = New-Object System.IO.StreamReader -ArgumentList $tempReportPath, $true
        try {
            $html = $reader.ReadToEnd()
        } finally {
            $reader.Close()
        }

        $designMWh = Parse-MWhText (Get-BatteryReportLabelValue -Html $html -Label 'DESIGN CAPACITY')
        $fullMWh = Parse-MWhText (Get-BatteryReportLabelValue -Html $html -Label 'FULL CHARGE CAPACITY')
        $health = $null
        if ($null -ne $designMWh -and $designMWh -gt 0 -and $null -ne $fullMWh) {
            $health = ([double] $fullMWh / [double] $designMWh) * 100.0
        }

        return [pscustomobject] @{
            Available = ($null -ne $health)
            Source = 'powercfg'
            Error = ''
            ReportPath = $tempReportPath
            Name = Get-BatteryReportLabelValue -Html $html -Label 'NAME'
            Manufacturer = Get-BatteryReportLabelValue -Html $html -Label 'MANUFACTURER'
            DesignCapacityMWh = $designMWh
            FullChargeCapacityMWh = $fullMWh
            BatteryHealthPct = $health
            CycleCount = Parse-IntegerText (Get-BatteryReportLabelValue -Html $html -Label 'CYCLE COUNT')
        }
    } catch {
        return [pscustomobject] @{
            Available = $false
            Source = 'unavailable'
            Error = $_.Exception.Message
            ReportPath = $tempReportPath
            Name = ''
            Manufacturer = ''
            DesignCapacityMWh = $null
            FullChargeCapacityMWh = $null
            BatteryHealthPct = $null
            CycleCount = $null
        }
    } finally {
        if (Test-Path -LiteralPath $tempReportPath) {
            Remove-Item -LiteralPath $tempReportPath -Force -ErrorAction SilentlyContinue
        }
    }
}

function Format-Number {
    param(
        $Value,
        [int] $Decimals = 1,
        [string] $Empty = '없음'
    )

    if ($null -eq $Value) {
        return $Empty
    }
    return ([double] $Value).ToString(('F{0}' -f $Decimals), [System.Globalization.CultureInfo]::InvariantCulture)
}

function Format-Watt {
    param($Value)
    if ($null -eq $Value) {
        return '없음'
    }
    return (([double] $Value).ToString('F2', [System.Globalization.CultureInfo]::InvariantCulture) + ' W')
}

function Format-DeltaW {
    param($Value)
    if ($null -eq $Value) {
        return '없음'
    }
    $number = [double] $Value
    if ($number -le 0) {
        return '범위 내'
    }
    return ('+{0} W' -f (Format-Number -Value $number -Decimals 1))
}

function Get-Percentile {
    param(
        [double[]] $Values,
        [double] $Percentile
    )

    if ($null -eq $Values -or $Values.Count -eq 0) {
        return $null
    }

    $sorted = @($Values | Sort-Object)
    $rank = [math]::Ceiling(($Percentile / 100.0) * $sorted.Count) - 1
    if ($rank -lt 0) { $rank = 0 }
    if ($rank -ge $sorted.Count) { $rank = $sorted.Count - 1 }
    return [double] $sorted[$rank]
}

function Get-Median {
    param([double[]] $Values)

    if ($null -eq $Values -or $Values.Count -eq 0) {
        return $null
    }

    $sorted = @($Values | Sort-Object)
    $middle = [int] [math]::Floor($sorted.Count / 2)
    if (($sorted.Count % 2) -eq 1) {
        return [double] $sorted[$middle]
    }
    return ([double] $sorted[$middle - 1] + [double] $sorted[$middle]) / 2.0
}

function Get-Stats {
    param([object[]] $Rows)

    $values = @()
    foreach ($row in $Rows) {
        if ($null -ne $row.DischargeW) {
            $values += [double] $row.DischargeW
        }
    }

    $stats = [ordered] @{
        Count = $values.Count
        AvgW = $null
        MedianW = $null
        P95W = $null
        MaxW = $null
        Over15 = 0
        Over20 = 0
        Over25 = 0
    }

    if ($values.Count -eq 0) {
        return [pscustomobject] $stats
    }

    $measure = $values | Measure-Object -Average -Maximum
    $stats.AvgW = [double] $measure.Average
    $stats.MedianW = Get-Median -Values $values
    $stats.P95W = Get-Percentile -Values $values -Percentile 95
    $stats.MaxW = [double] $measure.Maximum
    $stats.Over15 = @($values | Where-Object { $_ -gt 15 }).Count
    $stats.Over20 = @($values | Where-Object { $_ -gt 20 }).Count
    $stats.Over25 = @($values | Where-Object { $_ -gt 25 }).Count

    return [pscustomobject] $stats
}

function Get-BrightnessBucket {
    param($BrightnessPct)

    $value = Parse-Decimal $BrightnessPct
    if ($null -eq $value) {
        return 'Unknown'
    }
    if ($value -le 20) { return '0-20' }
    if ($value -le 40) { return '21-40' }
    if ($value -le 60) { return '41-60' }
    if ($value -le 80) { return '61-80' }
    return '81-100'
}

function Group-DischargeRows {
    param(
        [object[]] $Rows,
        [scriptblock] $KeyScript
    )

    $buckets = @{}
    foreach ($row in $Rows) {
        $key = [string] (& $KeyScript $row)
        if ([string]::IsNullOrWhiteSpace($key)) {
            $key = 'Unknown'
        }
        if (-not $buckets.ContainsKey($key)) {
            $buckets[$key] = New-Object System.Collections.Generic.List[object]
        }
        $buckets[$key].Add($row)
    }

    $result = @()
    foreach ($key in ($buckets.Keys | Sort-Object)) {
        $groupRows = @($buckets[$key].ToArray())
        $stats = Get-Stats -Rows $groupRows
        $durations = @(Get-SampleDurations -Rows $groupRows)
        $durationSeconds = 0.0
        $over15Seconds = 0.0
        $over20Seconds = 0.0
        $over25Seconds = 0.0
        for ($i = 0; $i -lt $groupRows.Count; $i++) {
            $seconds = 60.0
            if ($i -lt $durations.Count -and $durations[$i] -gt 0) {
                $seconds = [double] $durations[$i]
            }
            $durationSeconds += $seconds
            if ($null -ne $groupRows[$i].DischargeW) {
                if ([double] $groupRows[$i].DischargeW -gt 15) { $over15Seconds += $seconds }
                if ([double] $groupRows[$i].DischargeW -gt 20) { $over20Seconds += $seconds }
                if ([double] $groupRows[$i].DischargeW -gt 25) { $over25Seconds += $seconds }
            }
        }
        $result += [pscustomobject] @{
            Key = $key
            Count = $stats.Count
            DurationSeconds = $durationSeconds
            AvgW = $stats.AvgW
            MedianW = $stats.MedianW
            P95W = $stats.P95W
            MaxW = $stats.MaxW
            Over15 = $stats.Over15
            Over20 = $stats.Over20
            Over25 = $stats.Over25
            Over15Seconds = $over15Seconds
            Over20Seconds = $over20Seconds
            Over25Seconds = $over25Seconds
        }
    }

    return @($result | Sort-Object -Property @{ Expression = 'AvgW'; Descending = $true }, @{ Expression = 'Count'; Descending = $true })
}

function Normalize-Rows {
    param([object[]] $CsvRows)

    $normalized = @()
    foreach ($row in $CsvRows) {
        try {
            $dischargeW = Parse-Decimal (Get-Field -Row $row -Name 'Discharge_W')
            $percent = Parse-Decimal (Get-Field -Row $row -Name 'Percent')
            $brightness = Get-Field -Row $row -Name 'BrightnessPct'
            $refresh = Get-Field -Row $row -Name 'RefreshRateHz'
            $tag = Get-Field -Row $row -Name 'UserModeTag'
            if ([string]::IsNullOrWhiteSpace($tag)) { $tag = 'untagged' }

            $energy = Get-Field -Row $row -Name 'EnergySaverStatus'
            $batterySaver = Get-Field -Row $row -Name 'BatterySaverEnabled'
            $energyKey = $energy
            if ([string]::IsNullOrWhiteSpace($energyKey)) { $energyKey = $batterySaver }
            if ([string]::IsNullOrWhiteSpace($energyKey)) { $energyKey = 'Unknown' }

            $normalized += [pscustomobject] @{
                TimeLocal = Get-Field -Row $row -Name 'TimeLocal'
                TimeUtc = Get-Field -Row $row -Name 'TimeUtc'
                PowerOnline = Parse-Bool (Get-Field -Row $row -Name 'PowerOnline')
                Charging = Parse-Bool (Get-Field -Row $row -Name 'Charging')
                Discharging = Parse-Bool (Get-Field -Row $row -Name 'Discharging')
                Percent = $percent
                RemainingMWh = Parse-Decimal (Get-Field -Row $row -Name 'Remaining_mWh')
                DischargeW = $dischargeW
                ChargeW = Parse-Decimal (Get-Field -Row $row -Name 'Charge_W')
                BatteryHealthPct = Parse-Decimal (Get-Field -Row $row -Name 'BatteryHealthPct')
                DesignCapacityMWh = Parse-Decimal (Get-Field -Row $row -Name 'DesignCapacity_mWh')
                FullChargeCapacityMWh = Parse-Decimal (Get-Field -Row $row -Name 'FullChargeCapacity_mWh')
                UserModeTag = $tag
                ActivePowerPlanName = Get-Field -Row $row -Name 'ActivePowerPlanName'
                EnergySaverStatus = $energy
                BatterySaverEnabled = $batterySaver
                EnergyKey = $energyKey
                BrightnessPct = $brightness
                BrightnessBucket = Get-BrightnessBucket -BrightnessPct $brightness
                RefreshRateHz = $refresh
                DisplayResolution = Get-Field -Row $row -Name 'DisplayResolution'
                DisplayPixelCount = Parse-Decimal (Get-Field -Row $row -Name 'DisplayPixelCount')
                SamsungPerformanceValue = Get-Field -Row $row -Name 'SamsungPerformanceValue'
                SamsungPerformanceModeHint = Get-Field -Row $row -Name 'SamsungPerformanceModeHint'
                SamsungPerformanceModeLabel = Get-Field -Row $row -Name 'SamsungPerformanceModeLabel'
                SamsungPerformanceReadSource = Get-Field -Row $row -Name 'SamsungPerformanceReadSource'
                SamsungWindowsPowerOption = Get-Field -Row $row -Name 'SamsungWindowsPowerOption'
                SamsungBatteryProtectOn = Get-Field -Row $row -Name 'SamsungBatteryProtectOn'
                SamsungBatteryProtectLimitPct = Get-Field -Row $row -Name 'SamsungBatteryProtectLimitPct'
                TopCPU = Get-Field -Row $row -Name 'TopCPU'
            }
        } catch {
            continue
        }
    }

    $spanStartIndex = $null
    for ($i = 0; $i -lt $normalized.Count; $i++) {
        $current = $normalized[$i]

        if ($current.Discharging -ne $true -or $null -eq $current.RemainingMWh) {
            $spanStartIndex = $null
            continue
        }

        if ($null -eq $spanStartIndex) {
            $spanStartIndex = $i
            continue
        }

        $spanStart = $normalized[[int] $spanStartIndex]
        if ($null -eq $spanStart.RemainingMWh) {
            $spanStartIndex = $i
            continue
        }

        $deltaMWh = [double] $spanStart.RemainingMWh - [double] $current.RemainingMWh
        if ($deltaMWh -lt 0) {
            $spanStartIndex = $i
            continue
        }
        if ($deltaMWh -eq 0) {
            continue
        }

        $startTime = Get-RowDateTime -Row $spanStart
        $endTime = Get-RowDateTime -Row $current
        if ($null -eq $startTime -or $null -eq $endTime) {
            $spanStartIndex = $i
            continue
        }

        $seconds = ($endTime - $startTime).TotalSeconds
        if ($seconds -lt 10 -or $seconds -gt 3600) {
            $spanStartIndex = $i
            continue
        }

        $derivedW = ($deltaMWh / 1000.0) / ($seconds / 3600.0)
        if ($derivedW -le 0 -or $derivedW -gt 250) {
            $spanStartIndex = $i
            continue
        }

        for ($j = [int] $spanStartIndex; $j -lt $i; $j++) {
            $target = $normalized[$j]
            if ($target.Discharging -eq $true -and ($null -eq $target.DischargeW -or $target.DischargeW -le 0)) {
                $target.DischargeW = $derivedW
            }
        }

        $spanStartIndex = $i
    }

    $lastKnownDischargeW = $null
    $lastKnownDischargeTime = $null
    for ($i = 0; $i -lt $normalized.Count; $i++) {
        $row = $normalized[$i]
        $rowTime = Get-RowDateTime -Row $row

        if ($row.Discharging -eq $true -and $null -ne $row.DischargeW -and $row.DischargeW -gt 0) {
            $lastKnownDischargeW = [double] $row.DischargeW
            $lastKnownDischargeTime = $rowTime
            continue
        }

        if ($row.Discharging -ne $true -or $null -eq $lastKnownDischargeW) {
            continue
        }
        if ($null -eq $rowTime -or $null -eq $lastKnownDischargeTime) {
            continue
        }

        $secondsFromLast = ($rowTime - $lastKnownDischargeTime).TotalSeconds
        if ($secondsFromLast -ge 0 -and $secondsFromLast -le 300 -and ($null -eq $row.DischargeW -or $row.DischargeW -le 0)) {
            $row.DischargeW = $lastKnownDischargeW
        }
    }

    return $normalized
}

function Get-DateRangeText {
    param([object[]] $Rows)

    $times = @(Get-RowTimes -Rows $Rows)

    if ($times.Count -eq 0) {
        return '시간 기록 없음'
    }

    $first = ($times | Select-Object -First 1)
    $last = ($times | Select-Object -Last 1)
    if ($first.Date -eq $last.Date) {
        return ('{0}년 {1}월 {2}일 {3}-{4}' -f
            $first.Year, $first.Month, $first.Day,
            (Format-TimeOfDay -Value $first),
            (Format-TimeOfDay -Value $last))
    }

    return ('{0}년 {1}월 {2}일 {3} - {4}년 {5}월 {6}일 {7}' -f
        $first.Year, $first.Month, $first.Day,
        (Format-TimeOfDay -Value $first),
        $last.Year, $last.Month, $last.Day,
        (Format-TimeOfDay -Value $last))
}

function Format-TimeOfDay {
    param([datetime] $Value)

    if ($Value.Second -eq 0) {
        return ('{0}:{1}' -f $Value.Hour.ToString('00'), $Value.Minute.ToString('00'))
    }
    return ('{0}:{1}:{2}' -f $Value.Hour.ToString('00'), $Value.Minute.ToString('00'), $Value.Second.ToString('00'))
}

function Get-RowTimes {
    param([object[]] $Rows)

    $times = @()
    foreach ($row in $Rows) {
        $time = Get-RowDateTime -Row $row
        if ($null -ne $time) {
            $times += $time
        }
    }
    return @($times)
}

function Format-DurationText {
    param([double] $Seconds)

    if ($Seconds -lt 0) { $Seconds = 0 }
    $rounded = [int] [math]::Round($Seconds)
    $hours = [int] [math]::Floor($rounded / 3600)
    $minutes = [int] [math]::Floor(($rounded % 3600) / 60)
    $secondsPart = [int] ($rounded % 60)

    $parts = @()
    if ($hours -gt 0) { $parts += ('{0}시간' -f $hours) }
    if ($minutes -gt 0) { $parts += ('{0}분' -f $minutes) }
    if ($parts.Count -eq 0 -or $secondsPart -gt 0) { $parts += ('{0}초' -f $secondsPart) }
    return [string]::Join(' ', $parts)
}

function Format-HoursAsDuration {
    param($Hours)

    $value = Parse-Decimal $Hours
    if ($null -eq $value -or $value -le 0) {
        return '없음'
    }

    $minutes = [math]::Max(1, [int] [math]::Round([double] $value * 60.0))
    return Format-DurationText -Seconds ([double] $minutes * 60.0)
}

function Format-RuntimeValue {
    param($Hours)

    $value = Parse-Decimal $Hours
    if ($null -eq $value -or $value -le 0) {
        return '계산 불가'
    }

    return Format-HoursAsDuration -Hours $value
}

function Get-RuntimeDetailText {
    param(
        $RuntimeHours,
        $Stats,
        $FullChargeCapacityMWh
    )

    if ($null -eq $RuntimeHours -or $RuntimeHours -le 0) {
        if ($null -eq $Stats -or $Stats.Count -eq 0 -or $null -eq $Stats.AvgW -or $Stats.AvgW -le 0) {
            return '배터리 사용 평균 소비전력이 필요합니다.'
        }
        if ($null -eq $FullChargeCapacityMWh -or $FullChargeCapacityMWh -le 0) {
            return 'Windows 완충 용량을 읽지 못해 계산할 수 없습니다.'
        }
        return '계산할 수 없습니다.'
    }

    $parts = @()
    if ($null -ne $Stats -and $null -ne $Stats.AvgW -and $Stats.AvgW -gt 0) {
        $parts += ('현재 측정 평균 {0} 기준' -f (Format-Watt $Stats.AvgW))
    } else {
        $parts += '현재 측정 평균 기준'
    }

    if ($null -ne $FullChargeCapacityMWh -and $FullChargeCapacityMWh -gt 0) {
        $parts += ('Windows 완충 용량 {0}Wh' -f (Format-Number -Value ([double] $FullChargeCapacityMWh / 1000.0) -Decimals 1))
    }

    return [string]::Join(' · ', $parts)
}

function Format-RowTimeText {
    param($Value)

    if ($null -eq $Value) { return '' }
    $dt = [datetime]::MinValue
    if ([datetime]::TryParse(
            [string] $Value,
            [System.Globalization.CultureInfo]::InvariantCulture,
            [System.Globalization.DateTimeStyles]::AssumeLocal,
            [ref] $dt)) {
        return ('{0}월 {1}일 {2}' -f $dt.Month, $dt.Day, (Format-TimeOfDay -Value $dt))
    }

    return [string] $Value
}

function Format-TimeRangeText {
    param(
        $StartValue,
        $EndValue
    )

    $start = [datetime]::MinValue
    $end = [datetime]::MinValue
    $hasStart = [datetime]::TryParse(
        [string] $StartValue,
        [System.Globalization.CultureInfo]::InvariantCulture,
        [System.Globalization.DateTimeStyles]::AssumeLocal,
        [ref] $start)
    $hasEnd = [datetime]::TryParse(
        [string] $EndValue,
        [System.Globalization.CultureInfo]::InvariantCulture,
        [System.Globalization.DateTimeStyles]::AssumeLocal,
        [ref] $end)

    if ($hasStart -and $hasEnd) {
        if ($start -eq $end) {
            return Format-RowTimeText -Value $StartValue
        }
        if ($start.Date -eq $end.Date) {
            return ('{0}월 {1}일 {2}-{3}' -f $start.Month, $start.Day, (Format-TimeOfDay -Value $start), (Format-TimeOfDay -Value $end))
        }
    }

    return ('{0} - {1}' -f (Format-RowTimeText -Value $StartValue), (Format-RowTimeText -Value $EndValue))
}

function Get-DateRangeDurationText {
    param([object[]] $Rows)

    $times = @(Get-RowTimes -Rows $Rows)
    if ($times.Count -lt 2) {
        return '기간 확인 안 됨'
    }

    $first = ($times | Select-Object -First 1)
    $last = ($times | Select-Object -Last 1)
    return Format-DurationText -Seconds (($last - $first).TotalSeconds)
}

function Get-StateDurationInfo {
    param([object[]] $Rows)

    $result = [ordered] @{
        TotalSeconds = 0.0
        BatterySeconds = 0.0
        AcSeconds = 0.0
        UnknownSeconds = 0.0
    }

    if ($null -eq $Rows -or $Rows.Count -lt 2) {
        return [pscustomobject] $result
    }

    for ($i = 0; $i -lt ($Rows.Count - 1); $i++) {
        $start = Get-RowDateTime -Row $Rows[$i]
        $end = Get-RowDateTime -Row $Rows[$i + 1]
        if ($null -eq $start -or $null -eq $end) {
            continue
        }

        $seconds = ($end - $start).TotalSeconds
        if ($seconds -le 0 -or $seconds -gt 3600) {
            continue
        }

        $result.TotalSeconds += $seconds
        if ($Rows[$i].PowerOnline -eq $true -or $Rows[$i].Charging -eq $true) {
            $result.AcSeconds += $seconds
        } elseif ($Rows[$i].Discharging -eq $true) {
            $result.BatterySeconds += $seconds
        } else {
            $result.UnknownSeconds += $seconds
        }
    }

    return [pscustomobject] $result
}

function Get-DurationByKey {
    param(
        [object[]] $Rows,
        [scriptblock] $KeyScript
    )

    $durations = @{}
    if ($null -eq $Rows -or $Rows.Count -lt 2) {
        return $durations
    }

    for ($i = 0; $i -lt ($Rows.Count - 1); $i++) {
        $start = Get-RowDateTime -Row $Rows[$i]
        $end = Get-RowDateTime -Row $Rows[$i + 1]
        if ($null -eq $start -or $null -eq $end) {
            continue
        }

        $seconds = ($end - $start).TotalSeconds
        if ($seconds -le 0 -or $seconds -gt 3600) {
            continue
        }

        $key = [string] (& $KeyScript $Rows[$i])
        if ([string]::IsNullOrWhiteSpace($key)) {
            $key = 'Unknown'
        }
        if (-not $durations.ContainsKey($key)) {
            $durations[$key] = 0.0
        }
        $durations[$key] = [double] $durations[$key] + [double] $seconds
    }

    return $durations
}

function Get-SampleSummaryText {
    param(
        [object[]] $Rows,
        [object[]] $DischargeRows,
        [object[]] $AcRows
    )

    $intervalText = '기록'
    $durations = @(Get-SampleDurations -Rows $Rows)
    $validDurations = @($durations | Where-Object { $_ -gt 0 })
    if ($validDurations.Count -gt 0) {
        $seconds = [double] (Get-Median -Values ([double[]] $validDurations))
        if ($seconds -ge 50 -and $seconds -le 70) {
            $intervalText = '1분 간격 기록'
        } elseif ($seconds -ge 90) {
            $intervalText = ('약 {0}분 간격 기록' -f (Format-Number -Value ($seconds / 60.0) -Decimals 0))
        } else {
            $intervalText = ('약 {0}초 간격 기록' -f (Format-Number -Value $seconds -Decimals 0))
        }
    }

    return ('{0} {1}개 (배터리 사용 {2}개, 전원 연결 {3}개)' -f $intervalText, $Rows.Count, $DischargeRows.Count, $AcRows.Count)
}

function Get-StatusInfo {
    param($Stats)

    if ($Stats.Count -eq 0 -or $null -eq $Stats.AvgW) {
        return [pscustomobject] @{ Badge = 'hold'; Korean = '판정 불가'; Css = 'unknown'; Level = 'insufficient'; Summary = '배터리 사용 기록 없음' }
    }
    if ($Stats.AvgW -lt 6) {
        return [pscustomobject] @{ Badge = 'low'; Korean = '낮음'; Css = 'normal'; Level = 'low'; Summary = '소비전력 낮음' }
    }
    if ($Stats.AvgW -lt 8) {
        return [pscustomobject] @{ Badge = 'slightly-low'; Korean = '다소 낮음'; Css = 'normal'; Level = 'slightly-low'; Summary = '소비전력 다소 낮음' }
    }
    if ($Stats.AvgW -lt 12) {
        return [pscustomobject] @{ Badge = 'normal'; Korean = '보통'; Css = 'normal'; Level = 'normal'; Summary = '소비전력 보통' }
    }
    if ($Stats.AvgW -lt 18) {
        return [pscustomobject] @{ Badge = 'slightly-high'; Korean = '다소 높음'; Css = 'elevated'; Level = 'slightly-high'; Summary = '소비전력 다소 높음' }
    }
    if ($Stats.AvgW -lt 25) {
        return [pscustomobject] @{ Badge = 'high'; Korean = '높음'; Css = 'high'; Level = 'high'; Summary = '소비전력 높음' }
    }
    return [pscustomobject] @{ Badge = 'very-high'; Korean = '매우 높음'; Css = 'critical'; Level = 'very-high'; Summary = '소비전력 매우 높음' }
}

function Get-BatteryEfficiencyInfo {
    param(
        $BatteryHealthPct,
        $ChargeLimitInfo,
        $DesignCapacityMWh,
        $FullChargeCapacityMWh,
        [string] $Source = 'csv',
        $CycleCount
    )

    if ($null -eq $BatteryHealthPct) {
        return [pscustomobject] @{ Css = 'unknown'; Label = '확인 불가'; Summary = 'Windows 공식 배터리 리포트에서 설계/완충 용량을 읽지 못했습니다.'; EfficiencyPct = $null; Source = $Source }
    }

    $chargeLimitMayAffect = $false
    $chargeLimitText = ''
    if ($Source -ne 'powercfg' -and
        $null -ne $ChargeLimitInfo -and
        $ChargeLimitInfo.Confirmed -eq $true -and
        $ChargeLimitInfo.On -eq $true -and
        $null -ne $ChargeLimitInfo.LimitPct) {
        $limitDiff = [math]::Abs([double] $BatteryHealthPct - [double] $ChargeLimitInfo.LimitPct)
        if ($limitDiff -le 5.0) {
            $chargeLimitMayAffect = $true
            $chargeLimitText = ('충전 제한 {0}%와 가까움' -f (Format-Number -Value $ChargeLimitInfo.LimitPct -Decimals 0))
        }
    }

    $efficiencyText = (Format-Number -Value $BatteryHealthPct -Decimals 1) + '%'
    $css = 'normal'
    $conditionText = '정상 범위'
    if ($BatteryHealthPct -lt 70) {
        $css = 'critical'
        $conditionText = '저하 큼'
    } elseif ($BatteryHealthPct -lt 80) {
        $css = 'high'
        $conditionText = '저하 있음'
    } elseif ($BatteryHealthPct -lt 90) {
        $css = 'elevated'
        $conditionText = '경미한 저하'
    } elseif ($BatteryHealthPct -lt 95) {
        $conditionText = '정상 범위 하단'
    }

    $lossPct = [math]::Max(0, 100.0 - [double] $BatteryHealthPct)
    if ($chargeLimitMayAffect) {
        $css = 'info'
        $efficiencyText = $efficiencyText + ' 보고값'
        $summary = $chargeLimitText + ' · 실제 열화율로 단정하지 않음'
    } elseif ($Source -eq 'powercfg') {
        $summary = $conditionText + ' · Windows 공식 배터리 리포트 기준'
    } else {
        $summary = ('{0} · CSV 기록값 기준' -f $conditionText)
        if ($lossPct -lt 1) {
            $summary = '정상 범위 · CSV 기록값 기준'
        }
    }

    $capacityParts = @()
    if ($null -ne $DesignCapacityMWh -and $DesignCapacityMWh -gt 0) {
        $capacityParts += ('설계 {0}Wh' -f (Format-Number -Value ([double] $DesignCapacityMWh / 1000.0) -Decimals 1))
    }
    if ($null -ne $FullChargeCapacityMWh -and $FullChargeCapacityMWh -gt 0) {
        $capacityParts += ('완충 {0}Wh' -f (Format-Number -Value ([double] $FullChargeCapacityMWh / 1000.0) -Decimals 1))
    }
    if ($null -ne $CycleCount) {
        $capacityParts += ('사이클 {0}회' -f (Format-Number -Value $CycleCount -Decimals 0))
    }
    if ($capacityParts.Count -gt 0) {
        $summary = $summary + ' · ' + ([string]::Join(' / ', $capacityParts))
    }

    return [pscustomobject] @{ Css = $css; Label = $efficiencyText; Summary = $summary; EfficiencyPct = $BatteryHealthPct; Source = $Source }
}

function Get-CapacityInfo {
    param(
        $DesignCapacityMWh,
        $FullChargeCapacityMWh
    )

    $designWh = $null
    $fullWh = $null
    if ($null -ne $DesignCapacityMWh -and $DesignCapacityMWh -gt 0) {
        $designWh = $DesignCapacityMWh / 1000.0
    }
    if ($null -ne $FullChargeCapacityMWh -and $FullChargeCapacityMWh -gt 0) {
        $fullWh = $FullChargeCapacityMWh / 1000.0
    }

    if ($null -eq $designWh -and $null -eq $fullWh) {
        return [pscustomobject] @{ Css = 'unknown'; Label = '기준 없음'; Detail = '설계/완충 기록 없음'; DesignWh = $null; FullWh = $null }
    }

    $parts = @()
    if ($null -ne $designWh) { $parts += ('설계 {0}Wh' -f (Format-Number -Value $designWh -Decimals 1)) }
    if ($null -ne $fullWh) { $parts += ('현재 완충 {0}Wh' -f (Format-Number -Value $fullWh -Decimals 1)) }

    $label = '기준 용량'
    if ($null -ne $designWh) {
        $label = ('설계 {0}Wh' -f (Format-Number -Value $designWh -Decimals 1))
    } elseif ($null -ne $fullWh) {
        $label = ('현재 완충 {0}Wh' -f (Format-Number -Value $fullWh -Decimals 1))
    }

    return [pscustomobject] @{ Css = 'unknown'; Label = $label; Detail = ([string]::Join(' / ', $parts)); DesignWh = $designWh; FullWh = $fullWh }
}

function Test-HasText {
    param($Value)

    return (-not [string]::IsNullOrWhiteSpace([string] $Value))
}

function Test-SamsungPerformanceData {
    param([object[]] $Rows)

    if ($null -eq $Rows) {
        return $false
    }

    foreach ($row in $Rows) {
        if ((Test-HasText $row.SamsungPerformanceModeLabel) -or
            (Test-HasText $row.SamsungPerformanceModeHint) -or
            (Test-HasText $row.SamsungPerformanceValue) -or
            (Test-HasText $row.SamsungPerformanceReadSource) -or
            (Test-HasText $row.SamsungWindowsPowerOption)) {
            return $true
        }
    }

    return $false
}

function Test-SamsungChargeLimitData {
    param([object[]] $Rows)

    if ($null -eq $Rows) {
        return $false
    }

    foreach ($row in $Rows) {
        if ((Test-HasText $row.SamsungBatteryProtectOn) -or
            (Test-HasText $row.SamsungBatteryProtectLimitPct)) {
            return $true
        }
    }

    return $false
}

function Test-SamsungSettingsData {
    param([object[]] $Rows)

    return ((Test-SamsungPerformanceData -Rows $Rows) -or (Test-SamsungChargeLimitData -Rows $Rows))
}

function Get-ChargeLimitStateFromRow {
    param($Row)

    if ($null -eq $Row) {
        return $null
    }

    $onText = ([string] $Row.SamsungBatteryProtectOn).Trim()
    $limitText = ([string] $Row.SamsungBatteryProtectLimitPct).Trim()
    if ([string]::IsNullOrWhiteSpace($onText) -and [string]::IsNullOrWhiteSpace($limitText)) {
        return $null
    }

    $limitPct = Parse-Decimal $limitText
    $hasOnValue = -not [string]::IsNullOrWhiteSpace($onText)
    $isOn = $false
    if ($hasOnValue) {
        $isOn = Parse-Bool $onText
    } elseif ($null -ne $limitPct) {
        $isOn = $true
    }

    if ($isOn) {
        if ($null -ne $limitPct) {
            $limitLabel = ('{0}%' -f (Format-Number -Value $limitPct -Decimals 0))
            return [pscustomobject] @{ Key = ('on:{0}' -f (Format-Number -Value $limitPct -Decimals 0)); Label = $limitLabel; On = $true; LimitPct = $limitPct }
        }
        return [pscustomobject] @{ Key = 'on'; Label = '켜짐'; On = $true; LimitPct = $null }
    }

    return [pscustomobject] @{ Key = 'off'; Label = '꺼짐'; On = $false; LimitPct = $limitPct }
}

function Get-ChargeLimitHistoryInfo {
    param([object[]] $Rows)

    $statesByKey = @{}
    $durationsByKey = @{}
    $orderedKeys = @()
    $latestState = $null
    $confirmedRows = @()

    foreach ($row in $Rows) {
        $state = Get-ChargeLimitStateFromRow -Row $row
        if ($null -ne $state) {
            $confirmedRows += $row
            $latestState = $state
            if (-not $statesByKey.ContainsKey($state.Key)) {
                $statesByKey[$state.Key] = $state
                $durationsByKey[$state.Key] = 0.0
                $orderedKeys += $state.Key
            }
        }
    }

    if ($confirmedRows.Count -eq 0 -or $null -eq $latestState) {
        return [pscustomobject] @{
            HasConfirmed = $false
            Changed = $false
            Latest = $null
            StateCount = 0
            Summary = ''
            TotalSeconds = 0.0
        }
    }

    for ($i = 0; $i -lt ($Rows.Count - 1); $i++) {
        $state = Get-ChargeLimitStateFromRow -Row $Rows[$i]
        if ($null -eq $state) {
            continue
        }

        $start = Get-RowDateTime -Row $Rows[$i]
        $end = Get-RowDateTime -Row $Rows[$i + 1]
        $seconds = 60.0
        if ($null -ne $start -and $null -ne $end) {
            $intervalSeconds = ($end - $start).TotalSeconds
            if ($intervalSeconds -gt 0 -and $intervalSeconds -le 3600) {
                $seconds = [double] $intervalSeconds
            }
        }

        $durationsByKey[$state.Key] = [double] $durationsByKey[$state.Key] + $seconds
    }

    $summaryParts = @()
    $totalSeconds = 0.0
    foreach ($key in $orderedKeys) {
        $seconds = 0.0
        if ($durationsByKey.ContainsKey($key)) {
            $seconds = [double] $durationsByKey[$key]
        }
        $totalSeconds += $seconds
        $label = [string] $statesByKey[$key].Label
        if ($seconds -gt 0) {
            $summaryParts += ('{0} {1}' -f $label, (Format-DurationText -Seconds $seconds))
        } else {
            $summaryParts += $label
        }
    }

    return [pscustomobject] @{
        HasConfirmed = $true
        Changed = ($orderedKeys.Count -gt 1)
        Latest = $latestState
        StateCount = $orderedKeys.Count
        Summary = ([string]::Join(', ', $summaryParts))
        TotalSeconds = $totalSeconds
    }
}

function Get-ChargeLimitInfo {
    param(
        [object[]] $Rows,
        $BatteryHealthPct,
        $FullChargeCapacityMWh,
        $DesignCapacityMWh
    )

    $percentValues = @($Rows | Where-Object { $null -ne $_.Percent } | ForEach-Object { [double] $_.Percent })
    $history = Get-ChargeLimitHistoryInfo -Rows $Rows
    if ($history.HasConfirmed -eq $true) {
        $latest = $history.Latest
        $label = [string] $latest.Label
        $summary = ('{0}로 기록됨' -f $history.Summary)
        if ($history.Changed) {
            $label = '측정 중 변경'
            $summary = ('{0} · 마지막 {1}' -f $history.Summary, $latest.Label)
        } elseif ($history.TotalSeconds -gt 0) {
            $summary = ('{0}로 기록됨 · {1}' -f $latest.Label, (Format-DurationText -Seconds $history.TotalSeconds))
        }
        return [pscustomobject] @{
            Suspected = $latest.On
            Confirmed = $true
            On = $latest.On
            LimitPct = $latest.LimitPct
            Css = 'info'
            Label = $label
            Summary = $summary
            MaxPercent = $null
            Changed = $history.Changed
            StateSummary = $history.Summary
            Source = 'samsung'
        }
    }

    if ($percentValues.Count -eq 0) {
        return [pscustomobject] @{ Suspected = $false; Confirmed = $false; On = $false; LimitPct = $null; Css = 'unknown'; Label = '미확인'; Summary = '잔량 기록 없음'; MaxPercent = $null; Changed = $false; StateSummary = ''; Source = 'none' }
    }

    $maxPercent = [double] (($percentValues | Measure-Object -Maximum).Maximum)
    $acPercentValues = @($Rows | Where-Object { ($_.PowerOnline -eq $true -or $_.Charging -eq $true) -and $null -ne $_.Percent } | ForEach-Object { [double] $_.Percent })
    $maxAcPercent = $null
    if ($acPercentValues.Count -gt 0) {
        $maxAcPercent = [double] (($acPercentValues | Measure-Object -Maximum).Maximum)
    }

    $capacityRatio = $null
    if ($null -ne $BatteryHealthPct) {
        $capacityRatio = [double] $BatteryHealthPct
    } elseif ($null -ne $DesignCapacityMWh -and $DesignCapacityMWh -gt 0 -and $null -ne $FullChargeCapacityMWh) {
        $capacityRatio = ([double] $FullChargeCapacityMWh / [double] $DesignCapacityMWh) * 100.0
    }

    $limitBasis = $maxPercent
    if ($null -ne $maxAcPercent) {
        $limitBasis = [math]::Max($maxPercent, $maxAcPercent)
    }

    $suspected = $false
    if ($limitBasis -ge 78 -and $limitBasis -le 92) {
        $suspected = $true
    }
    if ($null -ne $capacityRatio -and $capacityRatio -ge 82 -and $capacityRatio -le 92 -and $limitBasis -le 95) {
        $suspected = $true
    }

    if ($suspected) {
        return [pscustomobject] @{
            Suspected = $true
            Confirmed = $false
            On = $false
            LimitPct = $null
            Css = 'info'
            Label = '제한 가능성'
            Summary = ('직접 판독 없음 · 기록된 최대 잔량 {0}%' -f (Format-Number -Value $limitBasis -Decimals 0))
            MaxPercent = $limitBasis
            Changed = $false
            StateSummary = ''
            Source = 'estimated'
        }
    }

    return [pscustomobject] @{
        Suspected = $false
        Confirmed = $false
        On = $false
        LimitPct = $null
        Css = 'unknown'
        Label = '제한 신호 없음'
        Summary = ('기록된 최대 잔량 {0}%' -f (Format-Number -Value $limitBasis -Decimals 0))
        MaxPercent = $limitBasis
        Changed = $false
        StateSummary = ''
        Source = 'estimated'
    }
}

function Normalize-SamsungPerformanceModeLabel {
    param([string] $Value)

    $text = ([string] $Value).Trim()
    if ([string]::IsNullOrWhiteSpace($text)) {
        return ''
    }

    switch -Regex ($text) {
        '^(0|FanOff|Silent|최고효율)$' { return 'Silent' }
        '^(1|LowNoise|Quiet|Quite|저소음)$' { return 'Quiet' }
        '^(2|Optimize|Optimized|최적화)$' { return 'Optimized' }
        '^(3|HighPerf|High Performance|고성능)$' { return 'High Performance' }
        default { return $text }
    }
}

function Resolve-SamsungPerformanceLabel {
    param($Row)

    $label = ''
    if ($null -ne $Row -and -not [string]::IsNullOrWhiteSpace($Row.SamsungPerformanceModeLabel)) {
        return Normalize-SamsungPerformanceModeLabel -Value ([string] $Row.SamsungPerformanceModeLabel)
    }

    $hint = ''
    if ($null -ne $Row) { $hint = [string] $Row.SamsungPerformanceModeHint }
    $hintLabel = Normalize-SamsungPerformanceModeLabel -Value $hint
    if (-not [string]::IsNullOrWhiteSpace($hintLabel)) { return $hintLabel }

    $value = ''
    if ($null -ne $Row) { $value = [string] $Row.SamsungPerformanceValue }
    $valueLabel = Normalize-SamsungPerformanceModeLabel -Value $value
    if (-not [string]::IsNullOrWhiteSpace($valueLabel)) { return $valueLabel }

    return ''
}

function Get-SamsungModeInfo {
    param([object[]] $Rows)

    $samsungRows = @($Rows | Where-Object {
        -not [string]::IsNullOrWhiteSpace($_.SamsungPerformanceModeLabel) -or
        -not [string]::IsNullOrWhiteSpace($_.SamsungPerformanceModeHint) -or
        -not [string]::IsNullOrWhiteSpace($_.SamsungPerformanceValue)
    })

    if ($samsungRows.Count -eq 0) {
        return [pscustomobject] @{ Label = '미확인'; Css = 'unknown'; Detail = 'Samsung Settings 레지스트리 없음'; Source = ''; Value = ''; WindowsPowerOption = '' }
    }

    $latest = $samsungRows | Select-Object -Last 1
    $label = Resolve-SamsungPerformanceLabel -Row $latest
    if ([string]::IsNullOrWhiteSpace($label)) {
        $label = '미확인'
    }

    $source = $latest.SamsungPerformanceReadSource
    if ([string]::IsNullOrWhiteSpace($source)) {
        if (-not [string]::IsNullOrWhiteSpace($latest.SamsungPerformanceModeHint)) { $source = 'PerfModeProcted' }
        elseif (-not [string]::IsNullOrWhiteSpace($latest.SamsungPerformanceValue)) { $source = 'Value' }
        else { $source = 'unknown' }
    }

    $css = 'unknown'
    if ($label -eq 'Silent' -or $label -eq 'Quiet') { $css = 'normal' }
    elseif ($label -eq 'Optimized') { $css = 'unknown' }
    elseif ($label -eq 'High Performance') { $css = 'elevated' }

    return [pscustomobject] @{
        Label = $label
        Css = $css
        Detail = $(if ($source -eq 'PerfModeProcted') { '현재 자동 판독값' } elseif ($source -eq 'Value') { '숫자값으로 추정' } else { '자동 판독값 없음' })
        Source = $source
        Value = $latest.SamsungPerformanceValue
        WindowsPowerOption = $latest.SamsungWindowsPowerOption
    }
}

function Get-PowerUserSummary {
    param(
        $Stats,
        $RuntimeHours
    )

    if ($Stats.Count -eq 0 -or $null -eq $Stats.AvgW) {
        return [pscustomobject] @{ Label = '판정 불가'; Detail = '배터리 사용 기록이 더 필요합니다.' }
    }

    $runtimeText = '예상 시간 계산 불가'
    if ($null -ne $RuntimeHours) {
        $runtimeText = ('예상 {0}시간' -f (Format-Number -Value $RuntimeHours -Decimals 1))
    }

    if ($Stats.AvgW -lt 6) {
        return [pscustomobject] @{ Label = '소비전력 낮음'; Detail = ('{0} · 효율이 좋은 상태입니다.' -f $runtimeText) }
    }
    if ($Stats.AvgW -lt 8) {
        return [pscustomobject] @{ Label = '소비전력 다소 낮음'; Detail = ('{0} · 가벼운 작업 기준 좋은 편입니다.' -f $runtimeText) }
    }
    if ($Stats.AvgW -lt 12) {
        return [pscustomobject] @{ Label = '소비전력 보통'; Detail = ('{0} · 일반적인 가벼운 사용 범위입니다.' -f $runtimeText) }
    }
    if ($Stats.AvgW -lt 18) {
        return [pscustomobject] @{ Label = '소비전력 다소 높음'; Detail = ('{0} · 밝기, 주사율, 전원 모드별 비교가 필요합니다.' -f $runtimeText) }
    }
    if ($Stats.AvgW -lt 25) {
        return [pscustomobject] @{ Label = '소비전력 높음'; Detail = ('{0} · 시스템 소비전력이 배터리 사용시간을 줄이는 수준입니다.' -f $runtimeText) }
    }
    return [pscustomobject] @{ Label = '소비전력 매우 높음'; Detail = ('{0} · High Performance 모드나 백그라운드 부하를 우선 확인하세요.' -f $runtimeText) }
}

function Get-StateColor {
    param([string] $Css)

    if ($Css -eq 'normal') { return '#0b7a4b' }
    if ($Css -eq 'elevated') { return '#b36800' }
    if ($Css -eq 'high' -or $Css -eq 'critical') { return '#b42318' }
    return '#6f6b64'
}

function Get-PowerComparisonInfo {
    param(
        $ActualW,
        $MinW,
        $MaxW
    )

    if ($null -eq $ActualW -or $null -eq $MinW -or $null -eq $MaxW) {
        return [pscustomobject] @{ Css = 'unknown'; Label = '판정 불가' }
    }

    $actual = [double] $ActualW
    $min = [double] $MinW
    $max = [double] $MaxW

    if ($actual -lt ($min - 1.0)) {
        return [pscustomobject] @{ Css = 'normal'; Label = '낮음' }
    }
    if ($actual -lt $min) {
        return [pscustomobject] @{ Css = 'normal'; Label = '다소 낮음' }
    }
    if ($actual -le $max) {
        return [pscustomobject] @{ Css = 'normal'; Label = '보통' }
    }
    if ($actual -le ($max + 3.0)) {
        return [pscustomobject] @{ Css = 'elevated'; Label = '다소 높음' }
    }
    if ($actual -le ($max + 7.0) -and $actual -lt 25.0) {
        return [pscustomobject] @{ Css = 'high'; Label = '높음' }
    }
    return [pscustomobject] @{ Css = 'critical'; Label = '매우 높음' }
}

function Get-ExpectedPowerRangeForRow {
    param($Row)

    $mode = Resolve-SamsungPerformanceLabel -Row $Row
    $minW = 7.5
    $maxW = 14.0
    if ($mode -eq 'Silent') {
        $minW = 5.0
        $maxW = 9.0
    } elseif ($mode -eq 'Quiet') {
        $minW = 6.0
        $maxW = 10.5
    } elseif ($mode -eq 'Optimized') {
        $minW = 7.5
        $maxW = 13.5
    } elseif ($mode -eq 'High Performance') {
        $minW = 11.5
        $maxW = 19.0
    }

    $brightness = Parse-Decimal $Row.BrightnessPct
    if ($null -ne $brightness) {
        if ($brightness -ge 80) {
            $minW += 1.5
            $maxW += 1.8
        } elseif ($brightness -ge 60) {
            $minW += 0.9
            $maxW += 1.2
        } elseif ($brightness -ge 40) {
            $minW += 0.4
            $maxW += 0.6
        } elseif ($brightness -le 20) {
            $minW -= 0.4
            $maxW -= 0.4
        }
    }

    $refreshNumber = Parse-Decimal $Row.RefreshRateHz
    if ($null -ne $refreshNumber) {
        if ($refreshNumber -ge 120) {
            $minW += 0.7
            $maxW += 1.1
        } elseif ($refreshNumber -ge 90) {
            $minW += 0.3
            $maxW += 0.5
        }
    }

    if ($null -ne $Row.DisplayPixelCount -and $Row.DisplayPixelCount -gt 0) {
        $pixels = [double] $Row.DisplayPixelCount
        if ($pixels -ge 5000000) {
            $minW += 1.0
            $maxW += 1.5
        } elseif ($pixels -ge 3500000) {
            $minW += 0.5
            $maxW += 0.9
        } elseif ($pixels -ge 2300000) {
            $minW += 0.2
            $maxW += 0.4
        }
    }

    $energyText = [string] $Row.EnergyKey
    if ($energyText -match 'on|true|1|enabled') {
        $minW -= 0.8
        $maxW -= 0.8
    }

    if ($minW -lt 3.5) { $minW = 3.5 }
    if ($maxW -lt ($minW + 2.0)) { $maxW = $minW + 2.0 }

    return [pscustomobject] @{
        MinW = $minW
        MaxW = $maxW
        MidW = (($minW + $maxW) / 2.0)
    }
}

function Get-RowDateTime {
    param($Row)

    $dt = [datetime]::MinValue
    if ($null -ne $Row -and -not [string]::IsNullOrWhiteSpace([string] $Row.TimeUtc)) {
        if ([datetime]::TryParse(
                [string] $Row.TimeUtc,
                [System.Globalization.CultureInfo]::InvariantCulture,
                [System.Globalization.DateTimeStyles]::AssumeUniversal,
                [ref] $dt)) {
            return $dt
        }
    }

    if ($null -ne $Row -and -not [string]::IsNullOrWhiteSpace([string] $Row.TimeLocal)) {
        if ([datetime]::TryParse(
                [string] $Row.TimeLocal,
                [System.Globalization.CultureInfo]::InvariantCulture,
                [System.Globalization.DateTimeStyles]::AssumeLocal,
                [ref] $dt)) {
            return $dt
        }
    }

    return $null
}

function Get-SampleDurations {
    param([object[]] $Rows)

    if ($null -eq $Rows -or $Rows.Count -eq 0) {
        return @()
    }

    $times = @()
    foreach ($row in $Rows) {
        $times += Get-RowDateTime -Row $row
    }

    $intervals = @()
    for ($i = 0; $i -lt ($times.Count - 1); $i++) {
        if ($null -ne $times[$i] -and $null -ne $times[$i + 1]) {
            $seconds = ($times[$i + 1] - $times[$i]).TotalSeconds
            if ($seconds -ge 20 -and $seconds -le 180) {
                $intervals += [double] $seconds
            }
        }
    }

    $typical = 60.0
    if ($intervals.Count -gt 0) {
        $typical = [double] (Get-Median -Values ([double[]] $intervals))
    }

    $durations = @()
    for ($i = 0; $i -lt $Rows.Count; $i++) {
        $duration = $typical
        if ($i -lt ($Rows.Count - 1) -and $null -ne $times[$i] -and $null -ne $times[$i + 1]) {
            $seconds = ($times[$i + 1] - $times[$i]).TotalSeconds
            if ($seconds -ge 20 -and $seconds -le 180) {
                $duration = [double] $seconds
            }
        }
        $durations += $duration
    }

    return $durations
}

function Get-SegmentKey {
    param($Row)

    $samsungMode = Resolve-SamsungPerformanceLabel -Row $Row
    if ([string]::IsNullOrWhiteSpace($samsungMode)) { $samsungMode = 'Unknown' }

    $userMode = [string] $Row.UserModeTag
    if ([string]::IsNullOrWhiteSpace($userMode)) { $userMode = 'untagged' }

    $energy = [string] $Row.EnergyKey
    if ([string]::IsNullOrWhiteSpace($energy)) { $energy = 'Unknown' }

    $brightness = [string] $Row.BrightnessBucket
    if ([string]::IsNullOrWhiteSpace($brightness)) { $brightness = 'Unknown' }

    $refresh = [string] $Row.RefreshRateHz
    if ([string]::IsNullOrWhiteSpace($refresh)) { $refresh = 'Unknown' }

    $resolution = [string] $Row.DisplayResolution
    if ([string]::IsNullOrWhiteSpace($resolution)) { $resolution = 'Unknown' }

    return ('{0}|{1}|{2}|{3}|{4}|{5}' -f $samsungMode, $userMode, $energy, $brightness, $refresh, $resolution)
}

function Get-SegmentSettingsLabel {
    param([object[]] $Rows)

    if ($null -eq $Rows -or $Rows.Count -eq 0) {
        return '설정 없음'
    }

    $first = $Rows[0]
    $parts = @()
    $samsungMode = Resolve-SamsungPerformanceLabel -Row $first
    if (-not [string]::IsNullOrWhiteSpace($samsungMode) -and $samsungMode -ne 'Unknown') {
        $parts += ('Samsung 모드 {0}' -f $samsungMode)
    }
    if (-not [string]::IsNullOrWhiteSpace([string] $first.UserModeTag) -and $first.UserModeTag -ne 'untagged') {
        $parts += ('수동 메모: {0}' -f ([string] $first.UserModeTag))
    }
    if (-not [string]::IsNullOrWhiteSpace([string] $first.BrightnessBucket) -and $first.BrightnessBucket -ne 'Unknown') {
        $parts += ('밝기 {0}%' -f $first.BrightnessBucket)
    }
    if (-not [string]::IsNullOrWhiteSpace([string] $first.RefreshRateHz)) {
        $parts += ('{0}Hz' -f $first.RefreshRateHz)
    }
    if (-not [string]::IsNullOrWhiteSpace([string] $first.EnergyKey) -and $first.EnergyKey -ne 'Unknown') {
        $parts += (Format-WindowsEnergyLabel -Value $first.EnergyKey)
    }
    if (-not [string]::IsNullOrWhiteSpace([string] $first.DisplayResolution)) {
        $parts += ('해상도 {0}' -f ([string] $first.DisplayResolution))
    }

    if ($parts.Count -eq 0) {
        return '설정 미확인'
    }
    return [string]::Join(' · ', $parts)
}

function Get-TopProcessSummary {
    param([object[]] $Rows)

    $counts = @{}
    $scores = @{}
    foreach ($row in $Rows) {
        foreach ($entry in (Get-TopCpuEntries -TopCPU $row.TopCPU)) {
            $name = $entry.Name
            $value = $entry.CpuSeconds
            if (-not $counts.ContainsKey($name)) {
                $counts[$name] = 0
                $scores[$name] = 0.0
            }
            $counts[$name] = [int] $counts[$name] + 1
            if ($null -ne $value) {
                $scores[$name] = [double] $scores[$name] + [double] $value
            }
        }
    }

    $itemsOut = @()
    foreach ($name in $counts.Keys) {
        $itemsOut += [pscustomobject] @{
            Name = [string] $name
            Count = [int] $counts[$name]
            Score = [double] $scores[$name]
        }
    }

    $top = @($itemsOut | Sort-Object -Property @{ Expression = 'Count'; Descending = $true }, @{ Expression = 'Score'; Descending = $true }, @{ Expression = 'Name'; Descending = $false } | Select-Object -First 4)
    if ($top.Count -eq 0) {
        return '기록 없음'
    }

    $parts = @()
    foreach ($item in $top) {
        $processInfo = Resolve-ProcessDisplayInfo -Name $item.Name
        $durationText = ''
        if ($item.Count -gt 1) {
            $durationText = ' 관측 ' + (Format-DurationText -Seconds ([double] $item.Count * 60.0))
        }
        if ($item.Score -gt 0) {
            $parts += ('{0}{1} · CPU 활동 {2}초' -f $processInfo.DisplayName, $durationText, (Format-Number -Value $item.Score -Decimals 1))
        } else {
            $parts += ('{0}{1}' -f $processInfo.DisplayName, $durationText)
        }
    }

    return [string]::Join(', ', $parts)
}

function Resolve-ProcessDisplayInfo {
    param([string] $Name)

    $raw = ([string] $Name).Trim()
    if ([string]::IsNullOrWhiteSpace($raw)) {
        return [pscustomobject] @{ DisplayName = '알 수 없음'; ProcessName = ''; Tooltip = '기록된 앱 이름이 없습니다.' }
    }

    $baseName = $raw
    if ($baseName.EndsWith('.exe', [System.StringComparison]::OrdinalIgnoreCase)) {
        $baseName = $baseName.Substring(0, $baseName.Length - 4)
    }

    $key = $baseName.ToLowerInvariant()
    $displayName = ''
    $tooltip = ''
    switch ($key) {
        'system' {
            $displayName = 'System'
            $tooltip = '개별 앱이 아니라 Windows 커널과 장치 드라이버 쪽 활동입니다. 디스크, 네트워크, 그래픽, 전원 관리 드라이버 작업이 포함될 수 있어 원인은 아래 시간대의 사용 상황과 함께 봐야 합니다.'
            break
        }
        'system idle process' {
            $displayName = 'System Idle Process'
            $tooltip = 'CPU가 쉬고 있던 시간을 나타내는 항목입니다. 전력을 많이 쓴 앱이 아니므로 원인 후보로 보지 않아도 됩니다.'
            break
        }
        'registry' {
            $displayName = 'Windows Registry'
            $tooltip = 'Windows 설정 저장소 작업입니다. 앱 설치, 업데이트, 설정 변경 직후 잠깐 보일 수 있으며 일반 앱 이름은 아닙니다.'
            break
        }
        'svchost' {
            $displayName = 'Windows 서비스 호스트'
            $tooltip = '여러 Windows 백그라운드 서비스를 담는 공통 호스트입니다. 업데이트, 네트워크, 오디오, 검색 같은 서비스 활동이 이 이름으로 묶여 보일 수 있습니다.'
            break
        }
        'services' {
            $displayName = 'Windows 서비스 관리자'
            $tooltip = 'Windows 서비스 시작과 중지를 관리하는 핵심 프로세스입니다. 특정 앱이라기보다 백그라운드 서비스 관리 활동입니다.'
            break
        }
        'lsass' {
            $displayName = 'Windows 보안 인증'
            $tooltip = '로그인, 계정, 보안 인증을 담당하는 Windows 핵심 프로세스입니다. 일반적으로 종료하거나 조정할 대상이 아닙니다.'
            break
        }
        'csrss' {
            $displayName = 'Windows 세션 관리'
            $tooltip = 'Windows 사용자 세션을 유지하는 핵심 프로세스입니다. 앱처럼 해석하기보다 시스템 내부 활동으로 보는 항목입니다.'
            break
        }
        'winlogon' {
            $displayName = 'Windows 로그인'
            $tooltip = '로그인, 잠금 화면, 사용자 세션 전환과 관련된 Windows 핵심 프로세스입니다.'
            break
        }
        'msedge' {
            $displayName = 'Microsoft Edge'
            $tooltip = '웹 브라우저입니다. 여러 탭, 확장 프로그램, 영상 재생, 웹앱 활동이 모두 Edge 프로세스로 합쳐 보일 수 있습니다.'
            break
        }
        'msedgewebview2' {
            $displayName = 'Microsoft Edge WebView2'
            $tooltip = '앱 안에 웹 화면을 띄우는 Edge 기반 구성요소입니다. Teams, Office, 위젯, 설정 앱 같은 프로그램의 내부 웹 화면이 이 이름으로 보일 수 있습니다.'
            break
        }
        'chrome' {
            $displayName = 'Google Chrome'
            $tooltip = '웹 브라우저입니다. 여러 탭, 확장 프로그램, 영상 재생, 웹앱 활동이 모두 Chrome 프로세스로 합쳐 보일 수 있습니다.'
            break
        }
        'firefox' {
            $displayName = 'Mozilla Firefox'
            $tooltip = '웹 브라우저입니다. 탭, 확장 프로그램, 영상 재생, 웹앱 활동이 전력 사용에 영향을 줄 수 있습니다.'
            break
        }
        'brave' {
            $displayName = 'Brave'
            $tooltip = '웹 브라우저입니다. 탭, 확장 프로그램, 영상 재생, 웹앱 활동이 전력 사용에 영향을 줄 수 있습니다.'
            break
        }
        'whale' {
            $displayName = 'Naver Whale'
            $tooltip = '웹 브라우저입니다. 탭, 확장 프로그램, 영상 재생, 웹앱 활동이 전력 사용에 영향을 줄 수 있습니다.'
            break
        }
        'code' {
            $displayName = 'Code 개발 도구'
            $tooltip = 'Windows에는 Code라는 이름으로 기록됐습니다. Codex, Visual Studio Code, Cursor 같은 코드 편집기나 IDE가 이 이름으로 보일 수 있어 정확한 제품명은 구분하지 않습니다.'
            break
        }
        'cursor' {
            $displayName = 'Cursor'
            $tooltip = '코드 편집기입니다. 대형 프로젝트 인덱싱, 확장 프로그램, 터미널, AI 기능 사용 시 CPU 활동이 늘 수 있습니다.'
            break
        }
        'devenv' {
            $displayName = 'Visual Studio'
            $tooltip = 'Visual Studio IDE입니다. 빌드, IntelliSense, 테스트 실행, 확장 프로그램이 CPU 활동으로 잡힐 수 있습니다.'
            break
        }
        'windowsterminal' {
            $displayName = 'Windows Terminal'
            $tooltip = 'PowerShell, 명령 프롬프트, WSL 같은 셸을 여는 터미널 앱입니다. 터미널 자체보다 그 안에서 실행한 명령, 빌드, 개발 작업의 영향일 수 있습니다.'
            break
        }
        'wt' {
            $displayName = 'Windows Terminal'
            $tooltip = 'PowerShell, 명령 프롬프트, WSL 같은 셸을 여는 터미널 앱입니다. 터미널 자체보다 그 안에서 실행한 명령, 빌드, 개발 작업의 영향일 수 있습니다.'
            break
        }
        'openconsole' {
            $displayName = 'Windows Console'
            $tooltip = '명령줄 창을 표시하는 Windows 콘솔 구성요소입니다. 실제 부하는 그 안에서 실행 중인 PowerShell, CMD, 빌드 명령일 수 있습니다.'
            break
        }
        'conhost' {
            $displayName = 'Console Host'
            $tooltip = '명령줄 프로그램의 창 표시를 돕는 Windows 콘솔 호스트입니다. 실제 부하는 연결된 명령이나 스크립트에서 생겼을 수 있습니다.'
            break
        }
        'powershell' {
            $displayName = 'Windows PowerShell'
            $tooltip = 'PowerShell 5.1입니다. 스크립트 실행, 빌드, 파일 검색, 로그 처리 작업이 CPU 활동으로 잡힐 수 있습니다.'
            break
        }
        'pwsh' {
            $displayName = 'PowerShell 7'
            $tooltip = 'PowerShell 7입니다. 스크립트 실행, 빌드, 파일 검색, 로그 처리 작업이 CPU 활동으로 잡힐 수 있습니다.'
            break
        }
        'cmd' {
            $displayName = 'Command Prompt'
            $tooltip = '명령 프롬프트입니다. 배치 파일, 빌드 명령, 콘솔 도구 실행이 이 이름으로 보일 수 있습니다.'
            break
        }
        'explorer' {
            $displayName = 'File Explorer'
            $tooltip = '파일 탐색기와 Windows 셸입니다. 폴더 열기, 파일 복사, 미리보기, 작업 표시줄/바탕화면 동작이 포함될 수 있습니다.'
            break
        }
        'dwm' {
            $displayName = 'Desktop Window Manager'
            $tooltip = 'Windows 화면 합성과 창 애니메이션을 담당합니다. 고주사율, 외부 모니터, 동영상, 화면 녹화, 투명 효과가 있을 때 활동이 늘 수 있습니다.'
            break
        }
        'searchhost' {
            $displayName = 'Windows Search'
            $tooltip = '작업 표시줄과 시작 메뉴의 검색 화면입니다. 앱, 설정, 파일을 찾는 검색 UI 활동으로 보면 됩니다.'
            break
        }
        'searchapp' {
            $displayName = 'Windows Search'
            $tooltip = '작업 표시줄과 시작 메뉴의 검색 화면입니다. 앱, 설정, 파일을 찾는 검색 UI 활동으로 보면 됩니다.'
            break
        }
        'searchindexer' {
            $displayName = 'Windows Search Indexer'
            $tooltip = 'Windows 검색을 빠르게 하려고 파일 이름, 속성, 일부 내용을 색인으로 정리하는 서비스입니다. 새 파일이 많거나 색인을 다시 만들 때 CPU와 디스크 활동이 늘 수 있습니다.'
            break
        }
        'searchprotocolhost' {
            $displayName = 'Windows Search Protocol Host'
            $tooltip = 'Windows 검색 색인 작업의 보조 프로세스입니다. 파일이나 메일 같은 항목을 색인에 넣기 위해 읽는 과정에서 보일 수 있습니다.'
            break
        }
        'searchfilterhost' {
            $displayName = 'Windows Search Filter Host'
            $tooltip = 'Windows 검색 색인 작업의 보조 프로세스입니다. 문서 내용을 읽어 검색 가능하게 만드는 과정에서 보일 수 있습니다.'
            break
        }
        'shellexperiencehost' {
            $displayName = 'Windows Shell'
            $tooltip = '작업 표시줄, 알림, 창 전환 같은 Windows 화면 요소와 관련된 프로세스입니다.'
            break
        }
        'startmenuexperiencehost' {
            $displayName = 'Start Menu'
            $tooltip = 'Windows 시작 메뉴 프로세스입니다. 시작 메뉴 검색, 앱 목록, 추천 항목 표시와 관련됩니다.'
            break
        }
        'runtimebroker' {
            $displayName = 'Runtime Broker'
            $tooltip = 'Microsoft Store 앱과 Windows 앱의 권한 사용을 중개하는 프로세스입니다. 특정 앱의 백그라운드 동작이 이 이름 근처에서 보일 수 있습니다.'
            break
        }
        'applicationframehost' {
            $displayName = 'Application Frame Host'
            $tooltip = 'Microsoft Store 앱이나 일부 Windows 앱의 창을 표시하는 호스트입니다. 실제 원인은 그 안에서 열린 앱일 수 있습니다.'
            break
        }
        'textinputhost' {
            $displayName = 'Windows 입력'
            $tooltip = '터치 키보드, 이모지 패널, 한글/영문 입력기 같은 Windows 입력 기능과 관련된 프로세스입니다.'
            break
        }
        'ctfmon' {
            $displayName = 'Windows 입력 서비스'
            $tooltip = '키보드 입력, 입력기, 언어 전환 같은 Windows 텍스트 입력 기능을 담당합니다.'
            break
        }
        'taskmgr' {
            $displayName = 'Task Manager'
            $tooltip = '작업 관리자입니다. 리포트 측정 중 작업 관리자를 열어두면 프로세스 감시 자체가 약간의 CPU 활동으로 잡힐 수 있습니다.'
            break
        }
        'msmpeng' {
            $displayName = 'Microsoft Defender Antivirus'
            $tooltip = 'Windows 보안의 바이러스 검사 프로세스입니다. 다운로드, 압축 해제, 새 파일 생성, 예약 검사 중 CPU와 디스크 활동이 늘 수 있습니다.'
            break
        }
        'securityhealthservice' {
            $displayName = 'Windows Security'
            $tooltip = 'Windows 보안 상태를 확인하는 서비스입니다. Defender, 방화벽, 계정 보호 같은 보안 상태 확인과 관련됩니다.'
            break
        }
        'onedrive' {
            $displayName = 'OneDrive'
            $tooltip = 'Microsoft OneDrive 동기화 앱입니다. 파일 업로드, 다운로드, 동기화 확인 중 네트워크와 디스크 활동이 늘 수 있습니다.'
            break
        }
        'nordvpn' {
            $displayName = 'NordVPN'
            $tooltip = 'NordVPN 앱입니다. VPN에 연결하지 않았더라도 자동 연결 상태 확인, Threat Protection, Meshnet, 업데이트, 가상 어댑터 감시 때문에 CPU 활동이 생길 수 있습니다. 이 표시는 활성 VPN 연결을 뜻하지 않습니다.'
            break
        }
        'nordvpn-service' {
            $displayName = 'NordVPN 서비스'
            $tooltip = 'NordVPN의 백그라운드 서비스입니다. 연결 상태 감시, 가상 네트워크 어댑터 관리, 보안 기능, 업데이트 확인 작업이 VPN 미연결 상태에서도 실행될 수 있습니다.'
            break
        }
        'nordsec-threatprotection-service' {
            $displayName = 'NordVPN Threat Protection'
            $tooltip = 'NordVPN의 위협 방지 기능입니다. VPN 연결과 별도로 웹/파일 보호 기능을 켜둔 경우 백그라운드 CPU 활동이 생길 수 있습니다.'
            break
        }
        'nordupdateservice' {
            $displayName = 'NordVPN 업데이트'
            $tooltip = 'NordVPN 업데이트 서비스입니다. 업데이트 확인이나 앱 구성 변경 직후 잠깐 CPU 활동으로 잡힐 수 있습니다.'
            break
        }
        'teams' {
            $displayName = 'Microsoft Teams'
            $tooltip = '화상회의와 채팅 앱입니다. 회의, 화면 공유, 알림, 백그라운드 동기화가 전력 사용에 영향을 줄 수 있습니다.'
            break
        }
        'ms-teams' {
            $displayName = 'Microsoft Teams'
            $tooltip = '화상회의와 채팅 앱입니다. 회의, 화면 공유, 알림, 백그라운드 동기화가 전력 사용에 영향을 줄 수 있습니다.'
            break
        }
        'slack' {
            $displayName = 'Slack'
            $tooltip = '업무용 메신저입니다. 알림, 통화, 파일 동기화, 워크스페이스 백그라운드 활동이 포함될 수 있습니다.'
            break
        }
        'zoom' {
            $displayName = 'Zoom'
            $tooltip = '화상회의 앱입니다. 카메라, 마이크, 화면 공유, 영상 처리 때문에 전력 사용이 늘 수 있습니다.'
            break
        }
        'discord' {
            $displayName = 'Discord'
            $tooltip = '음성/영상 채팅 앱입니다. 통화, 화면 공유, 오버레이 기능이 전력 사용에 영향을 줄 수 있습니다.'
            break
        }
        'docker desktop' {
            $displayName = 'Docker Desktop'
            $tooltip = '컨테이너 실행 도구입니다. 컨테이너, 이미지 빌드, 백그라운드 VM 활동이 CPU와 디스크 사용으로 잡힐 수 있습니다.'
            break
        }
        'dockerdesktop' {
            $displayName = 'Docker Desktop'
            $tooltip = '컨테이너 실행 도구입니다. 컨테이너, 이미지 빌드, 백그라운드 VM 활동이 CPU와 디스크 사용으로 잡힐 수 있습니다.'
            break
        }
        'vmmem' {
            $displayName = 'WSL / 가상 머신'
            $tooltip = 'WSL, Docker, Hyper-V 같은 가상화 작업의 메모리와 CPU 활동이 이 이름으로 묶여 보일 수 있습니다.'
            break
        }
        'vmmemwsl' {
            $displayName = 'WSL'
            $tooltip = 'Windows Subsystem for Linux 실행 환경입니다. Linux 터미널, 개발 서버, Docker 연동 작업이 CPU 활동으로 잡힐 수 있습니다.'
            break
        }
        'widgets' {
            $displayName = 'Windows Widgets'
            $tooltip = 'Windows 위젯 보드입니다. 뉴스, 날씨, 웹 콘텐츠 동기화가 백그라운드 활동으로 보일 수 있습니다.'
            break
        }
        'widgetservice' {
            $displayName = 'Windows Widgets'
            $tooltip = 'Windows 위젯 보드의 백그라운드 서비스입니다. 뉴스, 날씨, 웹 콘텐츠 동기화가 포함될 수 있습니다.'
            break
        }
        default { $displayName = '' }
    }

    if ([string]::IsNullOrWhiteSpace($displayName)) {
        if ($baseName -cmatch '[a-z][A-Z]' -or $baseName -match '[_-]') {
            $displayName = $baseName -creplace '([A-Z]+)([A-Z][a-z])', '$1 $2'
            $displayName = $displayName -creplace '([a-z])([A-Z])', '$1 $2'
            $displayName = $displayName -replace '[_-]+', ' '
            $displayName = $displayName.Trim()
        } else {
            $displayName = $baseName
        }
    }

    if ([string]::IsNullOrWhiteSpace($tooltip)) {
        $tooltip = ('Windows에 기록된 실제 프로세스 이름: {0}' -f $raw)
    }
    return [pscustomobject] @{ DisplayName = $displayName; ProcessName = $raw; Tooltip = $tooltip }
}

function Get-TopCpuEntries {
    param($TopCPU)

    $entries = @()
    if ($null -eq $TopCPU -or [string]::IsNullOrWhiteSpace([string] $TopCPU)) {
        return @()
    }

    $items = ([string] $TopCPU).Split(';')
    foreach ($item in $items) {
        $text = $item.Trim()
        if ($text.Length -eq 0 -or $text.IndexOf(':') -lt 1) {
            continue
        }

        $name = $text.Substring(0, $text.IndexOf(':')).Trim()
        if ($name.Length -eq 0) {
            continue
        }

        $valueText = $text.Substring($text.IndexOf(':') + 1).Replace('s', '').Trim()
        $value = Parse-Decimal $valueText
        $entries += [pscustomobject] @{
            Name = $name
            CpuSeconds = $value
        }
    }

    return @($entries)
}

function Get-ProcessShareInfo {
    param([object[]] $Rows)

    if ($null -eq $Rows -or $Rows.Count -eq 0) {
        return [pscustomobject] @{
            Css = 'unknown'
            Label = '기록 없음'
            Detail = '배터리 사용 중 TopCPU 기록이 없습니다.'
        }
    }

    $scores = @{}
    $counts = @{}
    $totalScore = 0.0
    foreach ($row in $Rows) {
        $watt = Parse-Decimal $row.DischargeW
        if ($null -eq $watt -or $watt -le 0) {
            $watt = 1.0
        }

        foreach ($entry in (Get-TopCpuEntries -TopCPU $row.TopCPU)) {
            $name = ([string] $entry.Name).Trim()
            if ([string]::IsNullOrWhiteSpace($name)) {
                continue
            }

            $cpuSeconds = Parse-Decimal $entry.CpuSeconds
            if ($null -eq $cpuSeconds -or $cpuSeconds -le 0) {
                $cpuSeconds = 1.0
            }

            $score = [double] $cpuSeconds * [double] $watt
            if (-not $scores.ContainsKey($name)) {
                $scores[$name] = 0.0
                $counts[$name] = 0
            }
            $scores[$name] = [double] $scores[$name] + $score
            $counts[$name] = [int] $counts[$name] + 1
            $totalScore += $score
        }
    }

    if ($scores.Count -eq 0 -or $totalScore -le 0) {
        return [pscustomobject] @{
            Css = 'unknown'
            Label = '기록 없음'
            Detail = '배터리 사용 중 TopCPU 기록이 없습니다.'
        }
    }

    $items = @()
    foreach ($name in $scores.Keys) {
        $sharePct = ([double] $scores[$name] / $totalScore) * 100.0
        $items += [pscustomobject] @{
            Name = [string] $name
            Score = [double] $scores[$name]
            SharePct = $sharePct
            Count = [int] $counts[$name]
        }
    }

    $top = @($items | Sort-Object -Property @{ Expression = 'Score'; Descending = $true }, @{ Expression = 'Count'; Descending = $true }, @{ Expression = 'Name'; Descending = $false } | Select-Object -First 3)
    $labelParts = @()
    $topShare = 0.0
    foreach ($item in $top) {
        $topShare += [double] $item.SharePct
        $processInfo = Resolve-ProcessDisplayInfo -Name $item.Name
        $labelParts += ('{0} {1}%' -f $processInfo.DisplayName, (Format-Number -Value $item.SharePct -Decimals 0))
    }

    return [pscustomobject] @{
        Css = 'info'
        Label = ([string]::Join(' · ', $labelParts))
        Items = $top
        TopSharePct = $topShare
    }
}

function Get-ProcessImpactRows {
    param([object[]] $Rows)

    $counts = @{}
    $scores = @{}
    $seenSeconds = @{}
    $wattSums = @{}
    $wattCounts = @{}
    $maxWatts = @{}
    $aboveExpectedCounts = @{}
    $aboveExpectedSeconds = @{}
    $durations = @(Get-SampleDurations -Rows $Rows)

    for ($rowIndex = 0; $rowIndex -lt $Rows.Count; $rowIndex++) {
        $row = $Rows[$rowIndex]
        $seconds = 60.0
        if ($rowIndex -lt $durations.Count -and $durations[$rowIndex] -gt 0) {
            $seconds = [double] $durations[$rowIndex]
        }
        $entries = @(Get-TopCpuEntries -TopCPU $row.TopCPU)
        if ($entries.Count -eq 0) {
            continue
        }

        $range = Get-ExpectedPowerRangeForRow -Row $row
        $aboveExpected = $false
        if ($null -ne $row.DischargeW -and $null -ne $range.MaxW -and $row.DischargeW -gt $range.MaxW) {
            $aboveExpected = $true
        }

        foreach ($entry in $entries) {
            $name = $entry.Name
            if (-not $counts.ContainsKey($name)) {
                $counts[$name] = 0
                $scores[$name] = 0.0
                $seenSeconds[$name] = 0.0
                $wattSums[$name] = 0.0
                $wattCounts[$name] = 0
                $maxWatts[$name] = 0.0
                $aboveExpectedCounts[$name] = 0
                $aboveExpectedSeconds[$name] = 0.0
            }

            $counts[$name] = [int] $counts[$name] + 1
            $seenSeconds[$name] = [double] $seenSeconds[$name] + $seconds
            if ($null -ne $entry.CpuSeconds) {
                $scores[$name] = [double] $scores[$name] + [double] $entry.CpuSeconds
            }
            if ($null -ne $row.DischargeW) {
                $wattSums[$name] = [double] $wattSums[$name] + [double] $row.DischargeW
                $wattCounts[$name] = [int] $wattCounts[$name] + 1
                if ([double] $row.DischargeW -gt [double] $maxWatts[$name]) {
                    $maxWatts[$name] = [double] $row.DischargeW
                }
            }
            if ($aboveExpected) {
                $aboveExpectedCounts[$name] = [int] $aboveExpectedCounts[$name] + 1
                $aboveExpectedSeconds[$name] = [double] $aboveExpectedSeconds[$name] + $seconds
            }
        }
    }

    $result = @()
    foreach ($name in $counts.Keys) {
        $avgW = $null
        if ([int] $wattCounts[$name] -gt 0) {
            $avgW = [double] $wattSums[$name] / [double] $wattCounts[$name]
        }
        $processInfo = Resolve-ProcessDisplayInfo -Name $name
        $result += [pscustomobject] @{
            ProcessName = [string] $name
            DisplayName = [string] $processInfo.DisplayName
            Count = [int] $counts[$name]
            ObservedSeconds = [double] $seenSeconds[$name]
            CpuSeconds = [double] $scores[$name]
            AvgWWhenSeen = $avgW
            MaxWWhenSeen = [double] $maxWatts[$name]
            AboveExpectedCount = [int] $aboveExpectedCounts[$name]
            AboveExpectedSeconds = [double] $aboveExpectedSeconds[$name]
        }
    }

    return @($result | Sort-Object -Property @{ Expression = 'CpuSeconds'; Descending = $true }, @{ Expression = 'Count'; Descending = $true }, @{ Expression = 'ProcessName'; Descending = $false } | Select-Object -First 20)
}

function New-SegmentSummary {
    param(
        [int] $Index,
        [object[]] $Rows,
        [double[]] $Durations
    )

    $totalSeconds = 0.0
    $weightedActual = 0.0
    $weightedMin = 0.0
    $weightedMax = 0.0

    for ($i = 0; $i -lt $Rows.Count; $i++) {
        $duration = 60.0
        if ($null -ne $Durations -and $i -lt $Durations.Count -and $Durations[$i] -gt 0) {
            $duration = [double] $Durations[$i]
        }
        $range = Get-ExpectedPowerRangeForRow -Row $Rows[$i]
        $totalSeconds += $duration
        $weightedActual += ([double] $Rows[$i].DischargeW * $duration)
        $weightedMin += ([double] $range.MinW * $duration)
        $weightedMax += ([double] $range.MaxW * $duration)
    }

    $actualAvg = $null
    $expectedMin = $null
    $expectedMax = $null
    if ($totalSeconds -gt 0) {
        $actualAvg = $weightedActual / $totalSeconds
        $expectedMin = $weightedMin / $totalSeconds
        $expectedMax = $weightedMax / $totalSeconds
    }

    $comparison = Get-PowerComparisonInfo -ActualW $actualAvg -MinW $expectedMin -MaxW $expectedMax
    $stats = Get-Stats -Rows $Rows

    return [pscustomobject] @{
        SegmentNo = $Index
        StartTime = [string] $Rows[0].TimeLocal
        EndTime = [string] $Rows[$Rows.Count - 1].TimeLocal
        DurationMin = ($totalSeconds / 60.0)
        SampleCount = $Rows.Count
        AvgW = $actualAvg
        MedianW = $stats.MedianW
        P95W = $stats.P95W
        MaxW = $stats.MaxW
        ExpectedMinW = $expectedMin
        ExpectedMaxW = $expectedMax
        DeltaToMaxW = $(if ($null -ne $actualAvg -and $null -ne $expectedMax) { $actualAvg - $expectedMax } else { $null })
        Css = $comparison.Css
        Label = $comparison.Label
        Settings = Get-SegmentSettingsLabel -Rows $Rows
        TopCPU = Get-TopProcessSummary -Rows $Rows
        Rows = @($Rows)
    }
}

function Get-MeasurementSegments {
    param([object[]] $DischargeRows)

    if ($null -eq $DischargeRows -or $DischargeRows.Count -eq 0) {
        return @()
    }

    $durations = @(Get-SampleDurations -Rows $DischargeRows)
    $segments = @()
    $currentRows = New-Object System.Collections.Generic.List[object]
    $currentDurations = New-Object System.Collections.Generic.List[double]
    $currentKey = ''
    $segmentNo = 1

    for ($i = 0; $i -lt $DischargeRows.Count; $i++) {
        $row = $DischargeRows[$i]
        $key = Get-SegmentKey -Row $row
        if ($currentRows.Count -gt 0 -and $key -ne $currentKey) {
            $segments += New-SegmentSummary -Index $segmentNo -Rows @($currentRows.ToArray()) -Durations ([double[]] $currentDurations.ToArray())
            $segmentNo++
            $currentRows.Clear()
            $currentDurations.Clear()
        }

        $currentKey = $key
        $currentRows.Add($row) | Out-Null
        $duration = 60.0
        if ($i -lt $durations.Count) {
            $duration = [double] $durations[$i]
        }
        $currentDurations.Add($duration) | Out-Null
    }

    if ($currentRows.Count -gt 0) {
        $segments += New-SegmentSummary -Index $segmentNo -Rows @($currentRows.ToArray()) -Durations ([double[]] $currentDurations.ToArray())
    }

    return @($segments)
}

function Get-ExpectedPowerInfo {
    param(
        [object[]] $DischargeRows,
        $Stats,
        $SamsungModeInfo,
        [object[]] $Segments
    )

    if ($null -eq $Segments -or $Segments.Count -eq 0) {
        return [pscustomobject] @{
            Css = 'unknown'
            Label = '판정 불가'
            Detail = '배터리 사용 기록이 부족합니다.'
            MinW = $null
            MaxW = $null
        }
    }

    $totalSeconds = 0.0
    $weightedActual = 0.0
    $weightedMin = 0.0
    $weightedMax = 0.0
    foreach ($segment in $Segments) {
        if ($null -eq $segment.DurationMin -or $segment.DurationMin -le 0) {
            continue
        }
        $seconds = [double] $segment.DurationMin * 60.0
        $totalSeconds += $seconds
        $weightedActual += ([double] $segment.AvgW * $seconds)
        $weightedMin += ([double] $segment.ExpectedMinW * $seconds)
        $weightedMax += ([double] $segment.ExpectedMaxW * $seconds)
    }

    if ($totalSeconds -le 0) {
        return [pscustomobject] @{
            Css = 'unknown'
            Label = '판정 불가'
            Detail = '조건 구간의 지속시간을 계산할 수 없습니다.'
            MinW = $null
            MaxW = $null
        }
    }

    $avg = $weightedActual / $totalSeconds
    $minW = $weightedMin / $totalSeconds
    $maxW = $weightedMax / $totalSeconds
    $comparison = Get-PowerComparisonInfo -ActualW $avg -MinW $minW -MaxW $maxW

    $rangeText = ('기준 범위 {0}-{1}W' -f (Format-Number -Value $minW -Decimals 1), (Format-Number -Value $maxW -Decimals 1))
    $detail = ('{0} · 실제 {1}W' -f $rangeText, (Format-Number -Value $avg -Decimals 1))
    return [pscustomobject] @{
        Css = $comparison.Css
        Label = $comparison.Label
        Detail = $detail
        MinW = $minW
        MaxW = $maxW
        AvgW = $avg
    }
}

function Get-MostCommonValue {
    param(
        [object[]] $Rows,
        [scriptblock] $ValueScript
    )

    $values = @()
    foreach ($row in $Rows) {
        $value = & $ValueScript $row
        if ($null -ne $value -and -not [string]::IsNullOrWhiteSpace([string] $value)) {
            $values += [string] $value
        }
    }
    if ($values.Count -eq 0) { return '' }
    return ($values | Group-Object | Sort-Object Count -Descending | Select-Object -First 1).Name
}

function Get-DisplayConditionInfo {
    param([object[]] $DischargeRows)

    if ($null -eq $DischargeRows -or $DischargeRows.Count -eq 0) {
        return [pscustomobject] @{ Css = 'unknown'; Label = '미확인'; Detail = '배터리 사용 기록 없음' }
    }

    $brightnessValues = @($DischargeRows | ForEach-Object { Parse-Decimal $_.BrightnessPct } | Where-Object { $null -ne $_ })
    $avgBrightness = $null
    if ($brightnessValues.Count -gt 0) {
        $avgBrightness = ($brightnessValues | Measure-Object -Average).Average
    }

    $refreshText = Get-MostCommonValue -Rows $DischargeRows -ValueScript { param($r) $r.RefreshRateHz }
    $refreshDurations = @{}
    $sampleDurations = @(Get-SampleDurations -Rows $DischargeRows)
    for ($i = 0; $i -lt $DischargeRows.Count; $i++) {
        $refreshKey = ([string] $DischargeRows[$i].RefreshRateHz).Trim()
        if ([string]::IsNullOrWhiteSpace($refreshKey)) {
            continue
        }
        $duration = 60.0
        if ($i -lt $sampleDurations.Count -and $sampleDurations[$i] -gt 0) {
            $duration = [double] $sampleDurations[$i]
        }
        if (-not $refreshDurations.ContainsKey($refreshKey)) {
            $refreshDurations[$refreshKey] = 0.0
        }
        $refreshDurations[$refreshKey] = [double] $refreshDurations[$refreshKey] + $duration
    }
    $refreshItems = @()
    foreach ($key in $refreshDurations.Keys) {
        $refreshItems += [pscustomobject] @{
            Label = [string] $key
            Seconds = [double] $refreshDurations[$key]
            Numeric = Parse-Decimal $key
        }
    }
    $refreshItems = @($refreshItems | Sort-Object -Property @{ Expression = 'Seconds'; Descending = $true }, @{ Expression = 'Numeric'; Descending = $true }, @{ Expression = 'Label'; Descending = $false })
    $resolutionText = Get-MostCommonValue -Rows $DischargeRows -ValueScript { param($r) $r.DisplayResolution }
    $pixelValues = @($DischargeRows | Where-Object { $null -ne $_.DisplayPixelCount -and $_.DisplayPixelCount -gt 0 } | ForEach-Object { [double] $_.DisplayPixelCount })
    $maxPixels = $null
    if ($pixelValues.Count -gt 0) { $maxPixels = ($pixelValues | Measure-Object -Maximum).Maximum }

    $risk = 0
    $parts = @()
    if ($null -ne $avgBrightness) {
        $parts += ('밝기 평균 {0}%' -f (Format-Number -Value $avgBrightness -Decimals 0))
        if ($avgBrightness -ge 80) { $risk += 2 }
        elseif ($avgBrightness -ge 60) { $risk += 1 }
    } else {
        $parts += '밝기 미확인'
    }

    $refreshNumber = Parse-Decimal $refreshText
    if (-not [string]::IsNullOrWhiteSpace($refreshText)) {
        $parts += ('주사율 {0}Hz' -f $refreshText)
        if ($null -ne $refreshNumber -and $refreshNumber -ge 120) { $risk += 1 }
    } else {
        $parts += '주사율 미확인'
    }

    if (-not [string]::IsNullOrWhiteSpace($resolutionText)) {
        $parts += $resolutionText
    } else {
        $parts += '해상도 미확인'
    }
    if ($null -ne $maxPixels -and $maxPixels -ge 3500000) {
        $risk += 1
    }

    $labelParts = @()
    if ($null -ne $avgBrightness) {
        $labelParts += ('밝기 평균 {0}%' -f (Format-Number -Value $avgBrightness -Decimals 0))
    } else {
        $labelParts += '밝기 미확인'
    }
    if ($refreshItems.Count -eq 1) {
        $labelParts += ('{0}Hz 고정' -f $refreshItems[0].Label)
    } elseif ($refreshItems.Count -gt 1) {
        $labelParts += '주사율 변동'
    } elseif (-not [string]::IsNullOrWhiteSpace($refreshText)) {
        $labelParts += ('{0}Hz' -f $refreshText)
    } else {
        $labelParts += '주사율 미확인'
    }

    $label = [string]::Join(' · ', $labelParts)
    $css = 'info'
    $detailParts = @()
    if ($refreshItems.Count -gt 1) {
        $totalRefreshSeconds = [double] (($refreshItems | Measure-Object -Property Seconds -Sum).Sum)
        $refreshParts = @()
        foreach ($item in $refreshItems) {
            $pct = 0.0
            if ($totalRefreshSeconds -gt 0) {
                $pct = ([double] $item.Seconds / $totalRefreshSeconds) * 100.0
            }
            $refreshParts += ('{0}Hz {1}({2}%)' -f $item.Label, (Format-DurationText -Seconds $item.Seconds), (Format-Number -Value $pct -Decimals 1))
        }
        $detailParts += ('주사율 ' + ([string]::Join(' · ', $refreshParts)))
    }
    if (-not [string]::IsNullOrWhiteSpace($resolutionText)) {
        $detailParts += ('해상도 {0}' -f $resolutionText)
    } else {
        $detailParts += '해상도 미확인'
    }
    $detail = [string]::Join(' · ', $detailParts)
    return [pscustomobject] @{ Css = $css; Label = $label; Detail = $detail }
}

function Get-CoverageInfo {
    param(
        [object[]] $DischargeRows,
        [object[]] $UserModeGroups,
        [object[]] $SamsungModeGroups
    )

    if ($null -eq $DischargeRows -or $DischargeRows.Count -eq 0) {
        return [pscustomobject] @{ Css = 'unknown'; Label = '배터리 사용 구간 없음'; Detail = 'Samsung 모드 비교에 쓸 배터리 사용 구간이 없습니다.' }
    }

    $knownSamsungModes = @('Silent', 'Quiet', 'Optimized', 'High Performance')
    $durationByMode = Get-DurationByKey -Rows $DischargeRows -KeyScript {
        param($row)
        $label = Resolve-SamsungPerformanceLabel -Row $row
        if ([string]::IsNullOrWhiteSpace($label)) { 'Unknown' } else { $label }
    }

    $knownDurations = @()
    foreach ($mode in $knownSamsungModes) {
        if ($durationByMode.ContainsKey($mode) -and [double] $durationByMode[$mode] -gt 0) {
            $knownDurations += [pscustomobject] @{ Mode = $mode; Seconds = [double] $durationByMode[$mode] }
        }
    }

    if ($knownDurations.Count -eq 0) {
        return [pscustomobject] @{ Css = 'unknown'; Label = 'Samsung 모드 확인 안 됨'; Detail = '배터리 사용 구간에서 자동 판독 Samsung 모드가 비어 있습니다.' }
    }

    $durationTextParts = @()
    foreach ($item in ($knownDurations | Sort-Object -Property Seconds -Descending)) {
        $durationTextParts += ('{0} {1}' -f $item.Mode, (Format-DurationText -Seconds $item.Seconds))
    }

    $missing = @($knownSamsungModes | Where-Object {
        $mode = $_
        -not (@($knownDurations | ForEach-Object { $_.Mode }) -contains $mode)
    })

    $css = 'normal'
    $label = ('Samsung 모드 {0}가지 비교 가능' -f $knownDurations.Count)
    if ($knownDurations.Count -eq 1) {
        $css = 'elevated'
        $label = ('{0}만 기록됨' -f $knownDurations[0].Mode)
    } elseif ($knownDurations.Count -lt $knownSamsungModes.Count) {
        $css = 'elevated'
    }

    $missingText = if ($missing.Count -gt 0) { [string]::Join(', ', $missing) } else { '없음' }
    $detail = ('자동 판독 기준으로 {0}. 비교하지 않은 모드: {1}.' -f ([string]::Join(', ', $durationTextParts)), $missingText)
    return [pscustomobject] @{ Css = $css; Label = $label; Detail = $detail }
}

function Get-LocalDeviceModel {
    $modelText = ''
    try {
        $system = Get-CimInstance -ClassName Win32_ComputerSystem -ErrorAction Stop | Select-Object -First 1
        if ($null -ne $system) {
            $modelText = Format-DeviceModelText -Manufacturer $system.Manufacturer -Model $system.Model -BoardProduct ''
            if (-not [string]::IsNullOrWhiteSpace($modelText)) { return $modelText }
        }
    } catch {
    }

    foreach ($path in @('HKLM:\HARDWARE\DESCRIPTION\System\BIOS', 'HKLM:\SYSTEM\CurrentControlSet\Control\SystemInformation')) {
        try {
            $item = Get-ItemProperty -Path $path -ErrorAction Stop
            $boardProduct = ''
            if ($item.PSObject.Properties.Name -contains 'BaseBoardProduct') {
                $boardProduct = [string] $item.BaseBoardProduct
            }
            $modelText = Format-DeviceModelText -Manufacturer $item.SystemManufacturer -Model $item.SystemProductName -BoardProduct $boardProduct
            if (-not [string]::IsNullOrWhiteSpace($modelText)) { return $modelText }
        } catch {
        }
    }

    return '기기 모델 확인 안 됨'
}

function Get-SamsungGalaxyBookModelMap {
    return @(
        [pscustomobject] @{ Pattern = '(?:^|[^A-Z0-9])(?:NT|NP)?964UJH[A-Z]?(?:-|[^A-Z0-9]|$)'; Name = 'Galaxy Book6 Ultra 16"' },
        [pscustomobject] @{ Pattern = '(?:^|[^A-Z0-9])(?:NT|NP)?960UJH[A-Z]?(?:-|[^A-Z0-9]|$)'; Name = 'Galaxy Book6 Ultra 16"' },
        [pscustomobject] @{ Pattern = '(?:^|[^A-Z0-9])(?:NT|NP)?964UJG[A-Z]?(?:-|[^A-Z0-9]|$)'; Name = 'Galaxy Book6 Ultra 16"' },
        [pscustomobject] @{ Pattern = '(?:^|[^A-Z0-9])(?:NT|NP)?960UJG[A-Z]?(?:-|[^A-Z0-9]|$)'; Name = 'Galaxy Book6 Ultra 16"' },
        [pscustomobject] @{ Pattern = '(?:^|[^A-Z0-9])(?:NT|NP)?960XJG[A-Z]?(?:-|[^A-Z0-9]|$)'; Name = 'Galaxy Book6 Pro 16"' },
        [pscustomobject] @{ Pattern = '(?:^|[^A-Z0-9])(?:NT|NP)?940XJG[A-Z]?(?:-|[^A-Z0-9]|$)'; Name = 'Galaxy Book6 Pro 14"' },
        [pscustomobject] @{ Pattern = '(?:^|[^A-Z0-9])(?:NT|NP)?760VJG[A-Z]?(?:-|[^A-Z0-9]|$)'; Name = 'Galaxy Book6 16"' },
        [pscustomobject] @{ Pattern = '(?:^|[^A-Z0-9])(?:NT|NP)?760XJG[A-Z]?(?:-|[^A-Z0-9]|$)'; Name = 'Galaxy Book6 16"' },
        [pscustomobject] @{ Pattern = '(?:^|[^A-Z0-9])(?:NT|NP)?740VJG[A-Z]?(?:-|[^A-Z0-9]|$)'; Name = 'Galaxy Book6 14"' },

        [pscustomobject] @{ Pattern = '(?:^|[^A-Z0-9])(?:NT|NP)?960QHA[A-Z]?(?:-|[^A-Z0-9]|$)'; Name = 'Galaxy Book5 Pro 360 16"' },
        [pscustomobject] @{ Pattern = '(?:^|[^A-Z0-9])(?:NT|NP)?964QHA[A-Z]?(?:-|[^A-Z0-9]|$)'; Name = 'Galaxy Book5 Pro 360 16"' },
        [pscustomobject] @{ Pattern = '(?:^|[^A-Z0-9])(?:NT|NP)?960XHZ[A-Z]?(?:-|[^A-Z0-9]|$)'; Name = 'Galaxy Book5 Pro 16"' },
        [pscustomobject] @{ Pattern = '(?:^|[^A-Z0-9])(?:NT|NP)?964XHA[A-Z]?(?:-|[^A-Z0-9]|$)'; Name = 'Galaxy Book5 Pro 16"' },
        [pscustomobject] @{ Pattern = '(?:^|[^A-Z0-9])(?:NT|NP)?960XHA[A-Z]?(?:-|[^A-Z0-9]|$)'; Name = 'Galaxy Book5 Pro 16"' },
        [pscustomobject] @{ Pattern = '(?:^|[^A-Z0-9])(?:NT|NP)?944XHA[A-Z]?(?:-|[^A-Z0-9]|$)'; Name = 'Galaxy Book5 Pro 14"' },
        [pscustomobject] @{ Pattern = '(?:^|[^A-Z0-9])(?:NT|NP)?940XHA[A-Z]?(?:-|[^A-Z0-9]|$)'; Name = 'Galaxy Book5 Pro 14"' },
        [pscustomobject] @{ Pattern = '(?:^|[^A-Z0-9])(?:NT|NP)?754QHA[A-Z]?(?:-|[^A-Z0-9]|$)'; Name = 'Galaxy Book5 360 15.6"' },
        [pscustomobject] @{ Pattern = '(?:^|[^A-Z0-9])(?:NT|NP)?750QHA[A-Z]?(?:-|[^A-Z0-9]|$)'; Name = 'Galaxy Book5 360 15.6"' },
        [pscustomobject] @{ Pattern = '(?:^|[^A-Z0-9])(?:NT|NP)?754XHD[A-Z]?(?:-|[^A-Z0-9]|$)'; Name = 'Galaxy Book5 15.6"' },
        [pscustomobject] @{ Pattern = '(?:^|[^A-Z0-9])(?:NT|NP)?750XHD[A-Z]?(?:-|[^A-Z0-9]|$)'; Name = 'Galaxy Book5 15.6"' },

        [pscustomobject] @{ Pattern = '(?:^|[^A-Z0-9])(?:NT|NP)?960XGL[A-Z]?(?:-|[^A-Z0-9]|$)'; Name = 'Galaxy Book4 Ultra 16"' },
        [pscustomobject] @{ Pattern = '(?:^|[^A-Z0-9])(?:NT|NP)?964XGL[A-Z]?(?:-|[^A-Z0-9]|$)'; Name = 'Galaxy Book4 Ultra 16"' },
        [pscustomobject] @{ Pattern = '(?:^|[^A-Z0-9])(?:NT|NP)?960QGK[A-Z]?(?:-|[^A-Z0-9]|$)'; Name = 'Galaxy Book4 Pro 360 16"' },
        [pscustomobject] @{ Pattern = '(?:^|[^A-Z0-9])(?:NT|NP)?960XGK[A-Z]?(?:-|[^A-Z0-9]|$)'; Name = 'Galaxy Book4 Pro 16"' },
        [pscustomobject] @{ Pattern = '(?:^|[^A-Z0-9])(?:NT|NP)?964XGK[A-Z]?(?:-|[^A-Z0-9]|$)'; Name = 'Galaxy Book4 Pro 16"' },
        [pscustomobject] @{ Pattern = '(?:^|[^A-Z0-9])(?:NT|NP)?940XGK[A-Z]?(?:-|[^A-Z0-9]|$)'; Name = 'Galaxy Book4 Pro 14"' },
        [pscustomobject] @{ Pattern = '(?:^|[^A-Z0-9])(?:NT|NP)?944XGK[A-Z]?(?:-|[^A-Z0-9]|$)'; Name = 'Galaxy Book4 Pro 14"' },
        [pscustomobject] @{ Pattern = '(?:^|[^A-Z0-9])(?:NT|NP)?750QGK[A-Z]?(?:-|[^A-Z0-9]|$)'; Name = 'Galaxy Book4 360 15.6"' },
        [pscustomobject] @{ Pattern = '(?:^|[^A-Z0-9])(?:NT|NP)?754XGK[A-Z]?(?:-|[^A-Z0-9]|$)'; Name = 'Galaxy Book4 15.6"' },
        [pscustomobject] @{ Pattern = '(?:^|[^A-Z0-9])(?:NT|NP)?750XGK[A-Z]?(?:-|[^A-Z0-9]|$)'; Name = 'Galaxy Book4 15.6"' },
        [pscustomobject] @{ Pattern = '(?:^|[^A-Z0-9])(?:NT|NP)?960XMB[A-Z]?(?:-|[^A-Z0-9]|$)'; Name = 'Galaxy Book4 Edge 16"' },
        [pscustomobject] @{ Pattern = '(?:^|[^A-Z0-9])(?:NT|NP)?964XMB[A-Z]?(?:-|[^A-Z0-9]|$)'; Name = 'Galaxy Book4 Edge 16"' },
        [pscustomobject] @{ Pattern = '(?:^|[^A-Z0-9])(?:NT|NP)?960XMA[A-Z]?(?:-|[^A-Z0-9]|$)'; Name = 'Galaxy Book4 Edge 16"' },
        [pscustomobject] @{ Pattern = '(?:^|[^A-Z0-9])(?:NT|NP)?944XMA[A-Z]?(?:-|[^A-Z0-9]|$)'; Name = 'Galaxy Book4 Edge 14"' },
        [pscustomobject] @{ Pattern = '(?:^|[^A-Z0-9])(?:NT|NP)?940XMA[A-Z]?(?:-|[^A-Z0-9]|$)'; Name = 'Galaxy Book4 Edge 14"' },
        [pscustomobject] @{ Pattern = '(?:^|[^A-Z0-9])(?:NT|NP)?750XQA[A-Z]?(?:-|[^A-Z0-9]|$)'; Name = 'Galaxy Book4 Edge 15.6"' },
        [pscustomobject] @{ Pattern = '(?:^|[^A-Z0-9])(?:NT|NP)?750XQB[A-Z]?(?:-|[^A-Z0-9]|$)'; Name = 'Galaxy Book4 Edge 15.6"' },

        [pscustomobject] @{ Pattern = '(?:^|[^A-Z0-9])(?:NT|NP)?960XFH[A-Z]?(?:-|[^A-Z0-9]|$)'; Name = 'Galaxy Book3 Ultra 16"' },
        [pscustomobject] @{ Pattern = '(?:^|[^A-Z0-9])(?:NT|NP)?964XFH[A-Z]?(?:-|[^A-Z0-9]|$)'; Name = 'Galaxy Book3 Ultra 16"' },
        [pscustomobject] @{ Pattern = '(?:^|[^A-Z0-9])(?:NT|NP)?965QFG[A-Z]?(?:-|[^A-Z0-9]|$)'; Name = 'Galaxy Book3 Pro 360 16"' },
        [pscustomobject] @{ Pattern = '(?:^|[^A-Z0-9])(?:NT|NP)?960QFG[A-Z]?(?:-|[^A-Z0-9]|$)'; Name = 'Galaxy Book3 Pro 360 16"' },
        [pscustomobject] @{ Pattern = '(?:^|[^A-Z0-9])(?:NT|NP)?960XFG[A-Z]?(?:-|[^A-Z0-9]|$)'; Name = 'Galaxy Book3 Pro 16"' },
        [pscustomobject] @{ Pattern = '(?:^|[^A-Z0-9])(?:NT|NP)?940XFG[A-Z]?(?:-|[^A-Z0-9]|$)'; Name = 'Galaxy Book3 Pro 14"' },
        [pscustomobject] @{ Pattern = '(?:^|[^A-Z0-9])(?:NT|NP)?750QFG[A-Z]?(?:-|[^A-Z0-9]|$)'; Name = 'Galaxy Book3 360 15.6"' },
        [pscustomobject] @{ Pattern = '(?:^|[^A-Z0-9])(?:NT|NP)?730QFG[A-Z]?(?:-|[^A-Z0-9]|$)'; Name = 'Galaxy Book3 360 13.3"' },
        [pscustomobject] @{ Pattern = '(?:^|[^A-Z0-9])(?:NT|NP)?750XFH[A-Z]?(?:-|[^A-Z0-9]|$)'; Name = 'Galaxy Book3 15.6"' },
        [pscustomobject] @{ Pattern = '(?:^|[^A-Z0-9])(?:NT|NP)?750XFG[A-Z]?(?:-|[^A-Z0-9]|$)'; Name = 'Galaxy Book3 15.6"' },

        [pscustomobject] @{ Pattern = '(?:^|[^A-Z0-9])(?:NT|NP)?950QED[A-Z]?(?:-|[^A-Z0-9]|$)'; Name = 'Galaxy Book2 Pro 360 15.6"' },
        [pscustomobject] @{ Pattern = '(?:^|[^A-Z0-9])(?:NT|NP)?930QED[A-Z]?(?:-|[^A-Z0-9]|$)'; Name = 'Galaxy Book2 Pro 360 13.3"' },
        [pscustomobject] @{ Pattern = '(?:^|[^A-Z0-9])(?:NT|NP)?955XED[A-Z]?(?:-|[^A-Z0-9]|$)'; Name = 'Galaxy Book2 Pro 15.6"' },
        [pscustomobject] @{ Pattern = '(?:^|[^A-Z0-9])(?:NT|NP)?950XED[A-Z]?(?:-|[^A-Z0-9]|$)'; Name = 'Galaxy Book2 Pro 15.6"' },
        [pscustomobject] @{ Pattern = '(?:^|[^A-Z0-9])(?:NT|NP)?930XED[A-Z]?(?:-|[^A-Z0-9]|$)'; Name = 'Galaxy Book2 Pro 13.3"' },
        [pscustomobject] @{ Pattern = '(?:^|[^A-Z0-9])(?:NT|NP)?730QED[A-Z]?(?:-|[^A-Z0-9]|$)'; Name = 'Galaxy Book2 360 13.3"' },
        [pscustomobject] @{ Pattern = '(?:^|[^A-Z0-9])(?:NT|NP)?750XED[A-Z]?(?:-|[^A-Z0-9]|$)'; Name = 'Galaxy Book2 15.6"' }
    )
}

function Resolve-SamsungConsumerModelName {
    param([string] $DetailedModelText)

    if ([string]::IsNullOrWhiteSpace($DetailedModelText)) {
        return ''
    }

    $text = $DetailedModelText.ToUpperInvariant()
    foreach ($entry in Get-SamsungGalaxyBookModelMap) {
        if ($text -match $entry.Pattern) {
            return [string] $entry.Name
        }
    }

    return ''
}

function Format-DeviceModelText {
    param(
        $Manufacturer,
        $Model,
        $BoardProduct
    )

    $maker = ([string] $Manufacturer).Trim()
    $modelText = ([string] $Model).Trim()
    $boardText = ([string] $BoardProduct).Trim()

    if ($maker -match 'SAMSUNG') {
        $maker = 'Samsung'
    }

    $parts = @()
    if (-not [string]::IsNullOrWhiteSpace($maker)) { $parts += $maker }
    if (-not [string]::IsNullOrWhiteSpace($modelText) -and $modelText -ne 'System Product Name') { $parts += $modelText }

    $result = [string]::Join(' ', $parts)
    if (-not [string]::IsNullOrWhiteSpace($boardText) -and $boardText -ne $modelText) {
        if (-not [string]::IsNullOrWhiteSpace($result)) {
            $result = $result + ' / ' + $boardText
        } else {
            $result = $boardText
        }
    }

    $consumerName = Resolve-SamsungConsumerModelName -DetailedModelText $result
    if (-not [string]::IsNullOrWhiteSpace($consumerName) -and $result -notmatch [regex]::Escape($consumerName)) {
        if ([string]::IsNullOrWhiteSpace($result)) {
            return $consumerName
        }
        return ($consumerName + ' / ' + $result)
    }

    return $result
}

function Get-DeviceModelDisplayParts {
    param([string] $DeviceModelText)

    $detailText = ([string] $DeviceModelText).Trim()
    if ([string]::IsNullOrWhiteSpace($detailText)) {
        $detailText = '기기 모델 확인 안 됨'
    }

    $consumerName = Resolve-SamsungConsumerModelName -DetailedModelText $detailText
    if (-not [string]::IsNullOrWhiteSpace($consumerName)) {
        $prefix = $consumerName + ' / '
        if ($detailText.StartsWith($prefix, [System.StringComparison]::OrdinalIgnoreCase)) {
            $detailText = $detailText.Substring($prefix.Length).Trim()
        }
        return [pscustomobject] @{
            HasConsumerName = $true
            ConsumerName = $consumerName
            DetailText = $detailText
        }
    }

    return [pscustomobject] @{
        HasConsumerName = $false
        ConsumerName = ''
        DetailText = $detailText
    }
}

function New-DeviceModelHeaderHtml {
    param([string] $DeviceModelText)

    $parts = Get-DeviceModelDisplayParts -DeviceModelText $DeviceModelText
    if ($parts.HasConsumerName -eq $true) {
        return '<div class="model-block model-block-split model-block-inline"><div class="model-item model-item-primary"><div class="model-item-label">기기 모델</div><div class="model-inline-values"><span class="model-item-value">' + (HtmlEncode $parts.ConsumerName) + '</span><span class="model-item-detail">' + (HtmlEncode $parts.DetailText) + '</span></div></div></div>'
    }

    return '<div class="model-block"><div class="model-item model-item-primary"><div class="model-item-label">기기 모델</div><div class="model-item-value model-item-detail">' + (HtmlEncode $parts.DetailText) + '</div></div></div>'
}

function New-FactKeyHtml {
    param(
        [string] $Text,
        [string] $Tooltip = ''
    )

    $helpHtml = ''
    if (-not [string]::IsNullOrWhiteSpace($Tooltip)) {
        $helpHtml = '<span class="fact-help" tabindex="0" aria-label="' + (AttrEncode $Tooltip) + '" data-tooltip="' + (AttrEncode $Tooltip) + '">?</span>'
    }

    return '<div class="fact-key"><span>' + (HtmlEncode $Text) + '</span>' + $helpHtml + '</div>'
}

function New-ProcessNameHtml {
    param([string] $Name)

    $processInfo = Resolve-ProcessDisplayInfo -Name $Name
    $helpHtml = ''
    if (-not [string]::IsNullOrWhiteSpace($processInfo.ProcessName)) {
        $helpHtml = '<span class="process-help" tabindex="0" aria-label="' + (AttrEncode $processInfo.Tooltip) + '" data-tooltip="' + (AttrEncode $processInfo.Tooltip) + '">?</span>'
    }

    return '<span class="process-name-wrap"><span class="process-name">' + (HtmlEncode $processInfo.DisplayName) + '</span>' + $helpHtml + '</span>'
}

function New-ProcessNameCell {
    param([string] $Name)

    return New-RawHtml -Html (New-ProcessNameHtml -Name $Name)
}

function New-JudgementItem {
    param(
        [string] $Class,
        [string] $Kicker,
        [string] $Value,
        [string] $Detail,
        [string] $Tooltip = ''
    )

    return '<div class="fact-row ' + (HtmlEncode $Class) + '">' + (New-FactKeyHtml -Text $Kicker -Tooltip $Tooltip) + '<div class="fact-value">' + (HtmlEncode $Value) + '</div><div class="fact-detail">' + (HtmlEncode $Detail) + '</div></div>'
}

function New-ProcessShareJudgementItem {
    param($ProcessShareInfo)

    if ($null -eq $ProcessShareInfo -or
        -not ($ProcessShareInfo.PSObject.Properties.Name -contains 'Items') -or
        $null -eq $ProcessShareInfo.Items -or
        $ProcessShareInfo.Items.Count -eq 0) {
        return ''
    }

    $chips = @()
    foreach ($item in @($ProcessShareInfo.Items)) {
        $share = [double] $item.SharePct
        if ($share -lt 0) { $share = 0 }
        if ($share -gt 100) { $share = 100 }
        $shareText = (Format-Number -Value $share -Decimals 0) + '%'
        $chips += '<span class="process-chip">' + (New-ProcessNameHtml -Name $item.Name) + '<b>' + (HtmlEncode $shareText) + '</b></span>'
    }

    $tooltip = '전력을 직접 잰 앱 목록은 아닙니다. 배터리 사용 중 CPU 활동이 많았던 앱을 소비전력이 높았던 시간대와 함께 본 참고 순위입니다.'
    return '<div class="fact-row info process-fact process-fact-compact">' + (New-FactKeyHtml -Text '주요 프로세스' -Tooltip $tooltip) + '<div class="fact-value process-chip-list">' + ([string]::Join('', $chips)) + '</div></div>'
}

function New-SummaryCard {
    param(
        [string] $Label,
        [string] $Value,
        [string] $Sub = ''
    )

    $subHtml = ''
    if (-not [string]::IsNullOrWhiteSpace($Sub)) {
        $subHtml = '<div class="metric-sub">' + (HtmlEncode $Sub) + '</div>'
    }
    return '<section class="metric"><div class="metric-label">' + (HtmlEncode $Label) + '</div><div class="metric-value">' + (HtmlEncode $Value) + '</div>' + $subHtml + '</section>'
}

function Normalize-WindowsEnergyKey {
    param($Value)

    $text = ([string] $Value).Trim()
    if ([string]::IsNullOrWhiteSpace($text)) {
        return 'Unknown'
    }
    if ($text -match '^(On|True|1|Enabled)$') {
        return 'On'
    }
    if ($text -match '^(Off|False|0|Disabled)$') {
        return 'Off'
    }
    return $text
}

function Format-WindowsEnergyLabel {
    param($Value)

    $key = Normalize-WindowsEnergyKey -Value $Value
    if ($key -eq 'On') { return '절전 (Energy Saver) ON' }
    if ($key -eq 'Off') { return '절전 (Energy Saver) OFF' }
    if ($key -eq 'Unknown') { return '절전 (Energy Saver) 상태 미확인' }
    return [string] $key
}

function Format-ModeComparisonLabel {
    param($Label)

    if ([string]::IsNullOrWhiteSpace([string] $Label) -or $Label -eq '판정 불가') {
        return '판정 없음'
    }
    return ('소비전력 {0}' -f $Label)
}

function New-ModeBucket {
    return [pscustomobject] @{
        Rows = New-Object System.Collections.Generic.List[object]
        Durations = New-Object System.Collections.Generic.List[double]
    }
}

function Get-ModeConditionSummary {
    param(
        [object[]] $Rows,
        [double[]] $Durations
    )

    if ($null -eq $Rows -or $Rows.Count -eq 0) {
        return [pscustomobject] @{ Observed = $false }
    }

    $stats = Get-Stats -Rows $Rows
    $totalSeconds = 0.0
    $weightedActual = 0.0
    $weightedMin = 0.0
    $weightedMax = 0.0

    for ($i = 0; $i -lt $Rows.Count; $i++) {
        $seconds = 60.0
        if ($null -ne $Durations -and $i -lt $Durations.Count -and $Durations[$i] -gt 0) {
            $seconds = [double] $Durations[$i]
        }

        $range = Get-ExpectedPowerRangeForRow -Row $Rows[$i]
        $actual = Parse-Decimal $Rows[$i].DischargeW
        if ($null -ne $actual) {
            $weightedActual += ([double] $actual * $seconds)
            $weightedMin += ([double] $range.MinW * $seconds)
            $weightedMax += ([double] $range.MaxW * $seconds)
            $totalSeconds += $seconds
        }
    }

    $actualAvg = $null
    $expectedMin = $null
    $expectedMax = $null
    if ($totalSeconds -gt 0) {
        $actualAvg = $weightedActual / $totalSeconds
        $expectedMin = $weightedMin / $totalSeconds
        $expectedMax = $weightedMax / $totalSeconds
    }

    $comparison = Get-PowerComparisonInfo -ActualW $actualAvg -MinW $expectedMin -MaxW $expectedMax

    return [pscustomobject] @{
        Observed = $true
        DurationSeconds = $totalSeconds
        Count = $stats.Count
        AvgW = $actualAvg
        MedianW = $stats.MedianW
        P95W = $stats.P95W
        MaxW = $stats.MaxW
        ExpectedMinW = $expectedMin
        ExpectedMaxW = $expectedMax
        Css = $comparison.Css
        Label = $comparison.Label
    }
}

function New-GenericModeCoveragePanel {
    param([object[]] $DischargeRows)

    $observedTags = @()
    foreach ($row in $DischargeRows) {
        $tag = ([string] $row.UserModeTag).Trim()
        if ([string]::IsNullOrWhiteSpace($tag) -or $tag -eq 'untagged') {
            $tag = '수동 태그 없음'
        }
        if ($observedTags -notcontains $tag) {
            $observedTags += $tag
        }
    }

    $hasManualTags = @($observedTags | Where-Object { $_ -ne '수동 태그 없음' }).Count -gt 0
    if (-not $hasManualTags) {
        $observedTags = @('수동 태그 없음')
    } else {
        $observedTags = @($observedTags | Sort-Object)
    }

    $knownWindowsModes = @('On', 'Off')
    $windowsModes = @()
    foreach ($mode in $knownWindowsModes) { $windowsModes += $mode }
    foreach ($row in $DischargeRows) {
        $key = Normalize-WindowsEnergyKey -Value $row.EnergyKey
        if ($windowsModes -notcontains $key) { $windowsModes += $key }
    }

    $baseDurations = @(Get-SampleDurations -Rows $DischargeRows)
    $buckets = @{}
    for ($i = 0; $i -lt $DischargeRows.Count; $i++) {
        $row = $DischargeRows[$i]
        $tag = ([string] $row.UserModeTag).Trim()
        if ([string]::IsNullOrWhiteSpace($tag) -or $tag -eq 'untagged') {
            $tag = '수동 태그 없음'
        }
        if (-not $hasManualTags) {
            $tag = '수동 태그 없음'
        }
        $windowsKey = Normalize-WindowsEnergyKey -Value $row.EnergyKey
        $bucketKey = ('{0}|{1}' -f $tag, $windowsKey)
        if (-not $buckets.ContainsKey($bucketKey)) {
            $buckets[$bucketKey] = New-ModeBucket
        }

        $seconds = 60.0
        if ($i -lt $baseDurations.Count -and $baseDurations[$i] -gt 0) {
            $seconds = [double] $baseDurations[$i]
        }
        $buckets[$bucketKey].Rows.Add($row)
        $buckets[$bucketKey].Durations.Add($seconds)
    }

    $observedCount = 0
    foreach ($tag in $observedTags) {
        foreach ($windowsKey in $knownWindowsModes) {
            if ($buckets.ContainsKey(('{0}|{1}' -f $tag, $windowsKey))) {
                $observedCount++
            }
        }
    }

    $fallbackObservedCount = 0
    foreach ($bucketKey in $buckets.Keys) {
        $parts = ([string] $bucketKey).Split([char[]] @('|'), 2)
        if ($parts.Count -lt 2) { continue }
        if ($knownWindowsModes -notcontains $parts[1]) {
            $fallbackObservedCount++
        }
    }

    $totalCells = $observedTags.Count * $knownWindowsModes.Count
    $missingCount = $totalCells - $observedCount
    $summary = ('관측 {0}/{1}' -f $observedCount, $totalCells)
    if ($fallbackObservedCount -gt 0) {
        $summary += (' · 미확인 {0}' -f $fallbackObservedCount)
    }
    $manualTagTip = '직접 적어 둔 테스트 조건입니다. 제조사 앱 모드를 자동으로 읽지 못하는 노트북에서도 이 태그로 Silent, Optimized, High Performance 같은 조건을 구분할 수 있습니다.'
    $windowsControlTip = 'Windows 절전 (Energy Saver)은 화면 밝기와 백그라운드 앱/동기화 작업을 줄여 배터리를 아끼는 설정입니다. 비교 기준은 ON/OFF 2가지이며, 값을 읽지 못한 경우는 상태 미확인으로 별도 표시합니다.'

    $observedCards = @()
    $missingItems = @()
    foreach ($tag in $observedTags) {
        foreach ($windowsKey in $windowsModes) {
            $bucketKey = ('{0}|{1}' -f $tag, $windowsKey)
            $windowsLabel = Format-WindowsEnergyLabel -Value $windowsKey
            $conditionParts = @()
            if ($hasManualTags) {
                $conditionParts += '<span class="source-badge source-tag">T</span>' + (HtmlEncode $tag)
            }
            $conditionParts += '<span class="source-badge source-windows">W</span>' + (HtmlEncode $windowsLabel)
            $conditionLabel = [string]::Join('<span class="chip-separator"></span>', $conditionParts)
            $isComparableCombo = ($knownWindowsModes -contains $windowsKey)
            if ($buckets.ContainsKey($bucketKey)) {
                $bucket = $buckets[$bucketKey]
                $summaryInfo = Get-ModeConditionSummary -Rows @($bucket.Rows.ToArray()) -Durations ([double[]] @($bucket.Durations.ToArray()))
                $expectedText = '없음'
                if ($null -ne $summaryInfo.ExpectedMinW -and $null -ne $summaryInfo.ExpectedMaxW) {
                    $expectedText = ('{0}-{1} W' -f (Format-Number -Value $summaryInfo.ExpectedMinW -Decimals 1), (Format-Number -Value $summaryInfo.ExpectedMaxW -Decimals 1))
                }
                $tagLine = ''
                if ($hasManualTags) {
                    $tagLine = '<div class="mode-source-line tag-control"><span class="source-badge source-tag">T</span><strong>' + (HtmlEncode $tag) + '</strong></div>'
                }
                $windowsLine = '<div class="mode-source-line windows-control"><span class="source-badge source-windows">W</span><span>' + (HtmlEncode $windowsLabel) + '</span></div>'
                $observedCards += '    <div class="mode-card observed ' + (HtmlEncode $summaryInfo.Css) + '"><div class="mode-card-title">' + $tagLine + $windowsLine + '</div><div class="mode-card-state"><span class="mode-state-dot"></span>' + (HtmlEncode (Format-ModeComparisonLabel -Label $summaryInfo.Label)) + '</div><div class="mode-card-main"><strong>' + (HtmlEncode (Format-DurationText -Seconds $summaryInfo.DurationSeconds)) + '</strong><span>관측</span></div><div class="mode-card-lines"><div><span>평균</span><b>' + (HtmlEncode (Format-Watt $summaryInfo.AvgW)) + '</b></div><div><span>기준</span><b>' + (HtmlEncode $expectedText) + '</b></div></div></div>'
            } elseif ($isComparableCombo) {
                $missingItems += $conditionLabel
            }
        }
    }

    $missingHtml = ''
    if ($missingItems.Count -gt 0) {
        $chips = @()
        foreach ($item in $missingItems) {
            $chips += '<span>' + $item + '</span>'
        }
        $missingHtml = '<details class="mode-missing-details"><summary><span>관측 없음</span><strong>' + (HtmlEncode ('{0}가지 조건' -f $missingCount)) + '</strong></summary><div class="mode-missing-list">' + ([string]::Join('', $chips)) + '</div></details>'
    }

    $legendParts = @()
    if ($hasManualTags) {
        $legendParts += '<span><span class="source-badge source-tag">T</span>수동 태그<span class="control-help mode-legend-help" tabindex="0" aria-label="' + (AttrEncode $manualTagTip) + '" data-tooltip="' + (AttrEncode $manualTagTip) + '">?</span></span>'
    }
    $legendParts += '<span><span class="source-badge source-windows">W</span>Windows 절전 (Energy Saver)<span class="control-help mode-legend-help" tabindex="0" aria-label="' + (AttrEncode $windowsControlTip) + '" data-tooltip="' + (AttrEncode $windowsControlTip) + '">?</span></span>'
    $description = 'Windows 절전(Energy Saver) ON/OFF 중 관측된 조건만 표시합니다.'
    if ($hasManualTags) {
        $description = '수동 태그와 Windows 절전(Energy Saver) ON/OFF 조합 중 관측된 조건만 표시합니다.'
    }

    $html = @()
    $html += '<section class="mode-panel">'
    $html += '  <div class="mode-panel-head"><div><div class="mode-panel-title">조건별 소비전력</div><div class="mode-panel-description">' + (HtmlEncode $description) + '</div><div class="mode-source-legend">' + ([string]::Join('', $legendParts)) + '</div></div><div class="mode-panel-summary">' + (HtmlEncode $summary) + '</div></div>'
    $html += '  <div class="mode-observed-grid">'
    $html += [string]::Join("`n", $observedCards)
    $html += '  </div>'
    if (-not [string]::IsNullOrWhiteSpace($missingHtml)) {
        $html += '  ' + $missingHtml
    }
    $html += '</section>'
    return [string]::Join("`n", $html)
}

function New-ModeCoveragePanel {
    param([object[]] $DischargeRows)

    if ($null -eq $DischargeRows -or $DischargeRows.Count -eq 0) {
        return @"
<section class="mode-panel">
  <div class="mode-panel-head">
    <div>
      <div class="mode-panel-title">조건별 소비전력</div>
      <div class="mode-panel-description">전원 모드와 Windows 절전 (Energy Saver) 상태를 비교할 배터리 사용 구간이 없습니다.</div>
    </div>
  </div>
</section>
"@
    }

    $hasSamsungPerformance = Test-SamsungPerformanceData -Rows $DischargeRows
    if (-not $hasSamsungPerformance) {
        return New-GenericModeCoveragePanel -DischargeRows $DischargeRows
    }

    $knownSamsungModes = @('Silent', 'Quiet', 'Optimized', 'High Performance')
    $observedSamsungModes = @()
    foreach ($row in $DischargeRows) {
        $mode = Resolve-SamsungPerformanceLabel -Row $row
        if ([string]::IsNullOrWhiteSpace($mode)) { $mode = 'Samsung 미확인' }
        if ($observedSamsungModes -notcontains $mode) { $observedSamsungModes += $mode }
    }

    $samsungModes = @()
    foreach ($mode in $knownSamsungModes) { $samsungModes += $mode }
    foreach ($mode in ($observedSamsungModes | Sort-Object)) {
        if ($samsungModes -notcontains $mode) { $samsungModes += $mode }
    }

    $knownWindowsModes = @('On', 'Off')
    $windowsModes = @()
    foreach ($mode in $knownWindowsModes) { $windowsModes += $mode }
    foreach ($row in $DischargeRows) {
        $key = Normalize-WindowsEnergyKey -Value $row.EnergyKey
        if ($windowsModes -notcontains $key) { $windowsModes += $key }
    }

    $baseDurations = @(Get-SampleDurations -Rows $DischargeRows)
    $buckets = @{}
    for ($i = 0; $i -lt $DischargeRows.Count; $i++) {
        $row = $DischargeRows[$i]
        $mode = Resolve-SamsungPerformanceLabel -Row $row
        if ([string]::IsNullOrWhiteSpace($mode)) { $mode = 'Samsung 미확인' }
        $windowsKey = Normalize-WindowsEnergyKey -Value $row.EnergyKey
        $bucketKey = ('{0}|{1}' -f $mode, $windowsKey)
        if (-not $buckets.ContainsKey($bucketKey)) {
            $buckets[$bucketKey] = New-ModeBucket
        }

        $seconds = 60.0
        if ($i -lt $baseDurations.Count -and $baseDurations[$i] -gt 0) {
            $seconds = [double] $baseDurations[$i]
        }
        $buckets[$bucketKey].Rows.Add($row)
        $buckets[$bucketKey].Durations.Add($seconds)
    }

    $observedCount = 0
    foreach ($mode in $knownSamsungModes) {
        foreach ($windowsKey in $knownWindowsModes) {
            if ($buckets.ContainsKey(('{0}|{1}' -f $mode, $windowsKey))) {
                $observedCount++
            }
        }
    }

    $fallbackObservedCount = 0
    foreach ($bucketKey in $buckets.Keys) {
        $parts = ([string] $bucketKey).Split([char[]] @('|'), 2)
        if ($parts.Count -lt 2) { continue }
        if (($knownSamsungModes -notcontains $parts[0]) -or ($knownWindowsModes -notcontains $parts[1])) {
            $fallbackObservedCount++
        }
    }

    $totalCells = $knownSamsungModes.Count * $knownWindowsModes.Count
    $missingCount = $totalCells - $observedCount
    $summary = ('관측 {0}/{1}' -f $observedCount, $totalCells)
    if ($fallbackObservedCount -gt 0) {
        $summary += (' · 미확인 {0}' -f $fallbackObservedCount)
    }
    $description = ('Samsung Settings 전력 모드와 Windows 절전(Energy Saver) ON/OFF 조합은 {0}가지입니다. 관측된 조합만 표시합니다.' -f $totalCells)
    $samsungControlTip = 'Samsung Settings 성능 모드는 제조사 전원/냉각 정책입니다. Silent와 Quiet은 팬 소음, CPU/GPU 순간 성능, 열 한계를 더 엄격히 제한해 전력을 줄이고, Optimized는 균형 설정, High Performance는 제한을 완화해 성능을 우선합니다. 비교 기준은 Silent, Quiet, Optimized, High Performance 4개 모드입니다.'
    $windowsControlTip = 'Windows 절전 (Energy Saver)은 화면 밝기와 백그라운드 앱/동기화 작업을 줄여 배터리를 아끼는 설정입니다. 비교 기준은 ON/OFF 2가지이며, 값을 읽지 못한 경우는 상태 미확인으로 별도 표시합니다.'

    $observedCards = @()
    $missingItems = @()
    foreach ($mode in $samsungModes) {
        foreach ($windowsKey in $windowsModes) {
            $bucketKey = ('{0}|{1}' -f $mode, $windowsKey)
            $windowsLabel = Format-WindowsEnergyLabel -Value $windowsKey
            $conditionLabel = '<span class="source-badge source-samsung">S</span>' + (HtmlEncode $mode) + '<span class="chip-separator"></span><span class="source-badge source-windows">W</span>' + (HtmlEncode $windowsLabel)
            $isComparableCombo = (($knownSamsungModes -contains $mode) -and ($knownWindowsModes -contains $windowsKey))
            if ($buckets.ContainsKey($bucketKey)) {
                $bucket = $buckets[$bucketKey]
                $summaryInfo = Get-ModeConditionSummary -Rows @($bucket.Rows.ToArray()) -Durations ([double[]] @($bucket.Durations.ToArray()))
                $expectedText = '없음'
                if ($null -ne $summaryInfo.ExpectedMinW -and $null -ne $summaryInfo.ExpectedMaxW) {
                    $expectedText = ('{0}-{1} W' -f (Format-Number -Value $summaryInfo.ExpectedMinW -Decimals 1), (Format-Number -Value $summaryInfo.ExpectedMaxW -Decimals 1))
                }
                $samsungLine = '<div class="mode-source-line samsung-control"><span class="source-badge source-samsung">S</span><strong>' + (HtmlEncode $mode) + '</strong></div>'
                $windowsLine = '<div class="mode-source-line windows-control"><span class="source-badge source-windows">W</span><span>' + (HtmlEncode $windowsLabel) + '</span></div>'
                $observedCards += '    <div class="mode-card observed ' + (HtmlEncode $summaryInfo.Css) + '"><div class="mode-card-title">' + $samsungLine + $windowsLine + '</div><div class="mode-card-state"><span class="mode-state-dot"></span>' + (HtmlEncode (Format-ModeComparisonLabel -Label $summaryInfo.Label)) + '</div><div class="mode-card-main"><strong>' + (HtmlEncode (Format-DurationText -Seconds $summaryInfo.DurationSeconds)) + '</strong><span>관측</span></div><div class="mode-card-lines"><div><span>평균</span><b>' + (HtmlEncode (Format-Watt $summaryInfo.AvgW)) + '</b></div><div><span>기준</span><b>' + (HtmlEncode $expectedText) + '</b></div></div></div>'
            } elseif ($isComparableCombo) {
                $missingItems += $conditionLabel
            }
        }
    }

    $missingHtml = ''
    if ($missingItems.Count -gt 0) {
        $chips = @()
        foreach ($item in $missingItems) {
            $chips += '<span>' + $item + '</span>'
        }
        $missingHtml = '<details class="mode-missing-details"><summary><span>관측 없음</span><strong>' + (HtmlEncode ('{0}가지 조건' -f $missingCount)) + '</strong></summary><div class="mode-missing-list">' + ([string]::Join('', $chips)) + '</div></details>'
    }

    $html = @()
    $html += '<section class="mode-panel">'
    $html += '  <div class="mode-panel-head"><div><div class="mode-panel-title">모드별 소비전력</div><div class="mode-panel-description">' + (HtmlEncode $description) + '</div><div class="mode-source-legend"><span><span class="source-badge source-samsung">S</span>Samsung Settings<span class="control-help mode-legend-help" tabindex="0" aria-label="' + (AttrEncode $samsungControlTip) + '" data-tooltip="' + (AttrEncode $samsungControlTip) + '">?</span></span><span><span class="source-badge source-windows">W</span>Windows 절전 (Energy Saver)<span class="control-help mode-legend-help" tabindex="0" aria-label="' + (AttrEncode $windowsControlTip) + '" data-tooltip="' + (AttrEncode $windowsControlTip) + '">?</span></span></div></div><div class="mode-panel-summary">' + (HtmlEncode $summary) + '</div></div>'
    $html += '  <div class="mode-observed-grid">'
    $html += [string]::Join("`n", $observedCards)
    $html += '  </div>'
    if (-not [string]::IsNullOrWhiteSpace($missingHtml)) {
        $html += '  ' + $missingHtml
    }
    $html += '</section>'
    return [string]::Join("`n", $html)
}

function New-MeasurementPanel {
    param(
        [object[]] $Rows,
        [object[]] $DischargeRows,
        [object[]] $AcRows
    )

    $durationInfo = Get-StateDurationInfo -Rows $Rows
    $segments = @(
        @{ Key = 'battery'; Label = '배터리 사용'; Seconds = [double] $durationInfo.BatterySeconds; Detail = '소비전력 판정에 사용' },
        @{ Key = 'ac'; Label = '전원 연결'; Seconds = [double] $durationInfo.AcSeconds; Detail = '그래프에서 배경 음영으로 표시' }
    )
    if ($durationInfo.UnknownSeconds -gt 0) {
        $segments += @{ Key = 'unknown'; Label = '상태 미확인'; Seconds = [double] $durationInfo.UnknownSeconds; Detail = '전원 상태가 비어 있음' }
    }

    if ($durationInfo.TotalSeconds -le 0) {
        return '<section class="measurement-panel"><div class="measurement-title">배터리 사용 비율</div><div class="measurement-description">전체 측정 중 소비전력 판정에 반영된 배터리 사용 시간을 확인합니다.</div>' + (New-EmptyState '전원 상태별 시간을 계산할 수 없습니다.') + '</section>'
    }

    $radius = 44.0
    $circumference = 2.0 * [math]::PI * $radius
    $offset = 0.0
    $svgSegments = @()
    $legendRows = @()
    foreach ($segment in $segments) {
        $seconds = [double] $segment.Seconds
        if ($seconds -le 0) {
            continue
        }

        $ratio = $seconds / [double] $durationInfo.TotalSeconds
        $dash = $circumference * $ratio
        $gap = $circumference - $dash
        $dashText = $dash.ToString('F3', [System.Globalization.CultureInfo]::InvariantCulture)
        $gapText = $gap.ToString('F3', [System.Globalization.CultureInfo]::InvariantCulture)
        $offsetText = (-1.0 * $offset).ToString('F3', [System.Globalization.CultureInfo]::InvariantCulture)
        $svgSegments += '<circle class="donut-segment donut-' + (HtmlEncode $segment.Key) + '" cx="60" cy="60" r="44" pathLength="' + $circumference.ToString('F3', [System.Globalization.CultureInfo]::InvariantCulture) + '" stroke-dasharray="' + $dashText + ' ' + $gapText + '" stroke-dashoffset="' + $offsetText + '"><title>' + (HtmlEncode ('{0}: {1}' -f $segment.Label, (Format-DurationText -Seconds $seconds))) + '</title></circle>'
        $offset += $dash

        $pct = $ratio * 100.0
        $legendRows += '<div class="measure-legend-row"><span class="measure-dot measure-dot-' + (HtmlEncode $segment.Key) + '"></span><span class="measure-name">' + (HtmlEncode $segment.Label) + '</span><strong>' + (HtmlEncode (Format-DurationText -Seconds $seconds)) + '</strong><em>' + (HtmlEncode ((Format-Number -Value $pct -Decimals 0) + '%')) + '</em><small>' + (HtmlEncode $segment.Detail) + '</small></div>'
    }

    $batteryRatio = 0.0
    if ($durationInfo.TotalSeconds -gt 0) {
        $batteryRatio = ([double] $durationInfo.BatterySeconds / [double] $durationInfo.TotalSeconds) * 100.0
    }
    $measurementDescription = ('전체 측정 중 {0}%가 배터리 사용 시간이었습니다. 소비전력 판정은 이 구간만 기준으로 계산합니다.' -f (Format-Number -Value $batteryRatio -Decimals 0))
    $donutHtml = '<div class="measurement-donut-wrap"><svg class="measurement-donut" viewBox="0 0 120 120" role="img" aria-label="배터리 사용 구간 비율"><circle class="donut-track" cx="60" cy="60" r="44"></circle>' + ([string]::Join('', $svgSegments)) + '</svg><div class="donut-center"><strong>' + (HtmlEncode ((Format-Number -Value $batteryRatio -Decimals 0) + '%')) + '</strong><span>배터리</span></div></div>'

    return '<section class="measurement-panel"><div class="measurement-title">배터리 사용 비율</div><div class="measurement-description">' + (HtmlEncode $measurementDescription) + '</div><div class="measurement-body">' + $donutHtml + '<div class="measure-legend">' + ([string]::Join('', $legendRows)) + '</div></div></section>'
}

function New-EmptyState {
    param([string] $Message)
    return '<div class="empty">' + (HtmlEncode $Message) + '</div>'
}

function New-RawHtml {
    param([string] $Html)

    return [pscustomobject] @{
        __BatteryProfilerRawHtml = $true
        Html = $Html
    }
}

function Convert-TableCellToHtml {
    param($Value)

    if ($null -ne $Value -and
        $Value.PSObject.Properties.Name -contains '__BatteryProfilerRawHtml' -and
        $Value.__BatteryProfilerRawHtml -eq $true) {
        return [string] $Value.Html
    }

    return HtmlEncode $Value
}

function New-TimeDetailCell {
    param(
        [string] $Label,
        $StartValue,
        $EndValue = $null,
        $DurationSeconds = $null
    )

    $timeText = if ($null -ne $EndValue) {
        Format-TimeRangeText -StartValue $StartValue -EndValue $EndValue
    } else {
        Format-RowTimeText -Value $StartValue
    }

    $durationText = ''
    $duration = Parse-Decimal $DurationSeconds
    if ($null -ne $duration -and $duration -gt 0) {
        $durationText = '<span>' + (HtmlEncode (Format-DurationText -Seconds $duration)) + '</span>'
    }

    $html = '<details class="time-detail"><summary>' + (HtmlEncode $Label) + '</summary><div><span>' + (HtmlEncode $timeText) + '</span>' + $durationText + '</div></details>'
    return New-RawHtml -Html $html
}

function New-LineChart {
    param(
        [object[]] $Points,
        [string] $Title,
        [string] $YLabel,
        [scriptblock] $ValueScript,
        [string] $Color = '#2563eb'
    )

    $values = @()
    foreach ($point in $Points) {
        $value = & $ValueScript $point
        if ($null -ne $value) {
            $values += [pscustomobject] @{ Row = $point; Value = [double] $value }
        }
    }

    if ($values.Count -lt 2) {
        return '<section class="chart-card"><h3>' + (HtmlEncode $Title) + '</h3>' + (New-EmptyState '차트를 그리기에 데이터가 부족합니다.') + '</section>'
    }

    $width = 820
    $height = 300
    $left = 58
    $right = 24
    $top = 34
    $bottom = 48
    $plotW = $width - $left - $right
    $plotH = $height - $top - $bottom
    $min = [double] (($values | ForEach-Object { $_.Value } | Measure-Object -Minimum).Minimum)
    $max = [double] (($values | ForEach-Object { $_.Value } | Measure-Object -Maximum).Maximum)
    if ($min -eq $max) {
        $min = [math]::Max(0, $min - 1)
        $max = $max + 1
    }

    $pointsText = @()
    $circleText = @()
    for ($i = 0; $i -lt $values.Count; $i++) {
        $x = $left + (($plotW * $i) / [math]::Max(1, ($values.Count - 1)))
        $y = $top + ($plotH * (1.0 - (($values[$i].Value - $min) / ($max - $min))))
        $pointsText += ('{0},{1}' -f $x.ToString('F1', [System.Globalization.CultureInfo]::InvariantCulture), $y.ToString('F1', [System.Globalization.CultureInfo]::InvariantCulture))
        if ($i -eq 0 -or $i -eq ($values.Count - 1) -or ($i % [math]::Max(1, [int]($values.Count / 12))) -eq 0) {
            $tip = '{0}: {1}' -f $values[$i].Row.TimeLocal, (Format-Number -Value $values[$i].Value -Decimals 2)
            $circleText += '<circle cx="' + $x.ToString('F1', [System.Globalization.CultureInfo]::InvariantCulture) + '" cy="' + $y.ToString('F1', [System.Globalization.CultureInfo]::InvariantCulture) + '" r="3" fill="' + $Color + '"><title>' + (HtmlEncode $tip) + '</title></circle>'
        }
    }

    $yMaxLabel = Format-Number -Value $max -Decimals 1 -Empty ''
    $yMinLabel = Format-Number -Value $min -Decimals 1 -Empty ''
    $yMid = ($min + $max) / 2.0
    $yMidLabel = Format-Number -Value $yMid -Decimals 1 -Empty ''
    $yMidPos = $top + ($plotH * (1.0 - (($yMid - $min) / ($max - $min))))
    $avg = (($values | ForEach-Object { $_.Value }) | Measure-Object -Average).Average
    $avgLabel = Format-Number -Value $avg -Decimals 1 -Empty ''
    $actualMax = (($values | ForEach-Object { $_.Value }) | Measure-Object -Maximum).Maximum
    $actualMaxLabel = Format-Number -Value $actualMax -Decimals 1 -Empty ''
    $latestLabel = Format-Number -Value $values[$values.Count - 1].Value -Decimals 1 -Empty ''
    $statSuffix = ''
    if (-not [string]::IsNullOrWhiteSpace($YLabel)) {
        $statSuffix = $YLabel
    }

    $tickIndexes = @()
    $tickCount = [math]::Min(5, [math]::Max(2, $values.Count))
    for ($i = 0; $i -lt $tickCount; $i++) {
        $idx = [int] [math]::Round((($values.Count - 1) * $i) / [math]::Max(1, ($tickCount - 1)))
        if ($tickIndexes -notcontains $idx) {
            $tickIndexes += $idx
        }
    }

    $xTickParts = @()
    foreach ($idx in $tickIndexes) {
        $x = $left + (($plotW * $idx) / [math]::Max(1, ($values.Count - 1)))
        $time = Get-RowDateTime -Row $values[$idx].Row
        $label = if ($null -ne $time) { Format-TimeOfDay -Value $time } else { [string] $values[$idx].Row.TimeLocal }
        $anchorClass = ''
        if ($idx -eq 0) { $anchorClass = ' start' }
        elseif ($idx -eq ($values.Count - 1)) { $anchorClass = ' end' }
        $xTickParts += '<line class="grid-line" x1="' + $x.ToString('F1', [System.Globalization.CultureInfo]::InvariantCulture) + '" y1="' + $top + '" x2="' + $x.ToString('F1', [System.Globalization.CultureInfo]::InvariantCulture) + '" y2="' + ($top + $plotH) + '" />'
        $xTickParts += '<text class="tick' + $anchorClass + '" x="' + $x.ToString('F1', [System.Globalization.CultureInfo]::InvariantCulture) + '" y="' + ($height - 12) + '">' + (HtmlEncode $label) + '</text>'
    }

    return @"
<section class="chart-card">
  <div class="chart-head">
    <h3>$(HtmlEncode $Title)</h3>
    <div class="chart-stat">현재 $latestLabel$statSuffix · 평균 $avgLabel$statSuffix · 최고 $actualMaxLabel$statSuffix</div>
  </div>
  <svg class="chart" viewBox="0 0 $width $height" role="img" aria-label="$(AttrEncode $Title)">
    <line class="grid-line" x1="$left" y1="$top" x2="$($left + $plotW)" y2="$top" />
    <line class="grid-line" x1="$left" y1="$($yMidPos.ToString('F1', [System.Globalization.CultureInfo]::InvariantCulture))" x2="$($left + $plotW)" y2="$($yMidPos.ToString('F1', [System.Globalization.CultureInfo]::InvariantCulture))" />
    <line class="grid-line" x1="$left" y1="$($top + $plotH)" x2="$($left + $plotW)" y2="$($top + $plotH)" />
    $([string]::Join("`n    ", $xTickParts))
    <line class="axis" x1="$left" y1="$top" x2="$left" y2="$($top + $plotH)" />
    <line class="axis" x1="$left" y1="$($top + $plotH)" x2="$($left + $plotW)" y2="$($top + $plotH)" />
    <text class="tick ytick" x="8" y="$($top + 5)">$yMaxLabel</text>
    <text class="tick ytick" x="8" y="$($yMidPos.ToString('F1', [System.Globalization.CultureInfo]::InvariantCulture))">$yMidLabel</text>
    <text class="tick ytick" x="8" y="$($top + $plotH)">$yMinLabel</text>
    <text class="axis-label" x="8" y="$($top + ($plotH / 2))">$([System.Net.WebUtility]::HtmlEncode($YLabel))</text>
    <polyline points="$([string]::Join(' ', $pointsText))" fill="none" stroke="$Color" stroke-width="3" />
    $([string]::Join("`n    ", $circleText))
  </svg>
</section>
"@
}

function New-SegmentedLineChart {
    param(
        [object[]] $Segments,
        [string] $Title,
        [object[]] $AllRows = @()
    )

    $values = @()
    foreach ($segment in $Segments) {
        foreach ($row in $segment.Rows) {
            if ($null -ne $row.DischargeW) {
                $values += [pscustomobject] @{
                    Row = $row
                    Value = [double] $row.DischargeW
                    SegmentNo = [int] $segment.SegmentNo
                    Segment = $segment
                    Kind = 'Discharge'
                }
            }
        }
    }

    $width = 820
    $height = 320
    $left = 58
    $right = 24
    $top = 36
    $bottom = 52
    $plotW = $width - $left - $right
    $plotH = $height - $top - $bottom
    $timelineRows = @($AllRows)
    if ($timelineRows.Count -eq 0) {
        $timelineRows = @($values | ForEach-Object { $_.Row })
    }
    $rowIndexByKey = @{}
    for ($i = 0; $i -lt $timelineRows.Count; $i++) {
        $key = [string] $timelineRows[$i].TimeUtc
        if ([string]::IsNullOrWhiteSpace($key)) { $key = [string] $timelineRows[$i].TimeLocal }
        if ([string]::IsNullOrWhiteSpace($key)) { $key = 'index:' + $i }
        if (-not $rowIndexByKey.ContainsKey($key)) {
            $rowIndexByKey[$key] = $i
        }
    }

    $values = @($values | Sort-Object -Property @{
        Expression = {
            $key = [string] $_.Row.TimeUtc
            if ([string]::IsNullOrWhiteSpace($key)) { $key = [string] $_.Row.TimeLocal }
            if (-not [string]::IsNullOrWhiteSpace($key) -and $rowIndexByKey.ContainsKey($key)) {
                return [int] $rowIndexByKey[$key]
            }
            return [int]::MaxValue
        }
    })

    if ($values.Count -lt 2) {
        return '<section class="chart-card"><h3>' + (HtmlEncode $Title) + '</h3>' + (New-EmptyState '차트를 그리기에 배터리 전력 데이터가 부족합니다.') + '</section>'
    }

    $step = if ($timelineRows.Count -gt 1) { $plotW / [double] ($timelineRows.Count - 1) } else { $plotW }
    $halfStep = $step / 2.0
    $scaleValues = @()
    foreach ($value in $values) {
        $scaleValues += [double] $value.Value
        if ($null -ne $value.Segment -and $null -ne $value.Segment.ExpectedMinW) { $scaleValues += [double] $value.Segment.ExpectedMinW }
        if ($null -ne $value.Segment -and $null -ne $value.Segment.ExpectedMaxW) { $scaleValues += [double] $value.Segment.ExpectedMaxW }
    }
    $min = 0.0
    $max = [math]::Max(0.0, [double] (($scaleValues | Measure-Object -Maximum).Maximum))
    if ($min -eq $max) {
        $max = $max + 1
    }
    $max = [math]::Ceiling($max + 1.0)

    $items = @()
    for ($i = 0; $i -lt $values.Count; $i++) {
        $key = [string] $values[$i].Row.TimeUtc
        if ([string]::IsNullOrWhiteSpace($key)) { $key = [string] $values[$i].Row.TimeLocal }
        $timelineIndex = $i
        if (-not [string]::IsNullOrWhiteSpace($key) -and $rowIndexByKey.ContainsKey($key)) {
            $timelineIndex = [int] $rowIndexByKey[$key]
        }
        $x = $left + (($plotW * $timelineIndex) / [math]::Max(1, ($timelineRows.Count - 1)))
        $y = $top + ($plotH * (1.0 - (($values[$i].Value - $min) / ($max - $min))))
        $items += [pscustomobject] @{
            X = $x
            Y = $y
            Index = $timelineIndex
            Value = $values[$i].Value
            Row = $values[$i].Row
            Segment = $values[$i].Segment
            SegmentNo = $values[$i].SegmentNo
            Kind = $values[$i].Kind
        }
    }

    $expectedBandParts = @()
    foreach ($item in $items) {
        if ($null -eq $item.Segment -or $null -eq $item.Segment.ExpectedMinW -or $null -eq $item.Segment.ExpectedMaxW) {
            continue
        }
        $bandMin = [double] $item.Segment.ExpectedMinW
        $bandMax = [double] $item.Segment.ExpectedMaxW
        $yUpper = $top + ($plotH * (1.0 - (($bandMax - $min) / ($max - $min))))
        $yLower = $top + ($plotH * (1.0 - (($bandMin - $min) / ($max - $min))))
        $x1 = $item.X - $halfStep
        if ($x1 -lt $left) { $x1 = $left }
        $bandWidth = [math]::Max(2, $step)
        if (($x1 + $bandWidth) -gt ($left + $plotW)) {
            $bandWidth = ($left + $plotW) - $x1
        }
        $tip = ('기준 범위 {0}-{1}W' -f (Format-Number -Value $bandMin -Decimals 1), (Format-Number -Value $bandMax -Decimals 1))
        $expectedBandParts += '<rect class="expected-zone" x="' + $x1.ToString('F1', [System.Globalization.CultureInfo]::InvariantCulture) + '" y="' + $yUpper.ToString('F1', [System.Globalization.CultureInfo]::InvariantCulture) + '" width="' + $bandWidth.ToString('F1', [System.Globalization.CultureInfo]::InvariantCulture) + '" height="' + ([math]::Max(1, $yLower - $yUpper)).ToString('F1', [System.Globalization.CultureInfo]::InvariantCulture) + '"><title>' + (HtmlEncode $tip) + '</title></rect>'
    }

    $shadeParts = @()
    $runStart = $null
    for ($i = 0; $i -lt $timelineRows.Count; $i++) {
        $isAc = ($timelineRows[$i].PowerOnline -eq $true -or $timelineRows[$i].Charging -eq $true)
        if ($isAc -and $null -eq $runStart) {
            $runStart = $i
        }
        if ((-not $isAc -or $i -eq ($timelineRows.Count - 1)) -and $null -ne $runStart) {
            $runEnd = if ($isAc -and $i -eq ($timelineRows.Count - 1)) { $i } else { $i - 1 }
            $x1 = $left + (($plotW * $runStart) / [math]::Max(1, ($timelineRows.Count - 1))) - $halfStep
            $x2 = $left + (($plotW * $runEnd) / [math]::Max(1, ($timelineRows.Count - 1))) + $halfStep
            if ($x1 -lt $left) { $x1 = $left }
            if ($x2 -gt ($left + $plotW)) { $x2 = $left + $plotW }
            $w = [math]::Max(1, $x2 - $x1)
            $startLabel = [string] $timelineRows[$runStart].TimeLocal
            $endLabel = [string] $timelineRows[$runEnd].TimeLocal
            $shadeParts += '<rect class="ac-zone" x="' + $x1.ToString('F1', [System.Globalization.CultureInfo]::InvariantCulture) + '" y="' + $top + '" width="' + $w.ToString('F1', [System.Globalization.CultureInfo]::InvariantCulture) + '" height="' + $plotH + '"><title>전원 연결 구간: ' + (HtmlEncode $startLabel) + ' - ' + (HtmlEncode $endLabel) + '</title></rect>'
            if ($w -gt 72) {
                $labelX = $x1 + ($w / 2.0)
                $shadeParts += '<text class="zone-label" x="' + $labelX.ToString('F1', [System.Globalization.CultureInfo]::InvariantCulture) + '" y="' + ($top + 24) + '">전원 연결 · 방전 없음</text>'
            }
            $runStart = $null
        }
    }

    $parts = @()
    for ($i = 0; $i -lt ($items.Count - 1); $i++) {
        $item = $items[$i]
        $next = $items[$i + 1]
        if (($next.Index - $item.Index) -gt 1) {
            continue
        }
        if ($item.Kind -ne $next.Kind) {
            continue
        }
        if ($item.Kind -eq 'Charge') {
            $tip = ('충전 전력 {0}W' -f (Format-Number -Value ([math]::Abs($item.Value)) -Decimals 1))
            $parts += '<line class="charge-line" x1="' + $item.X.ToString('F1', [System.Globalization.CultureInfo]::InvariantCulture) + '" y1="' + $item.Y.ToString('F1', [System.Globalization.CultureInfo]::InvariantCulture) + '" x2="' + $next.X.ToString('F1', [System.Globalization.CultureInfo]::InvariantCulture) + '" y2="' + $next.Y.ToString('F1', [System.Globalization.CultureInfo]::InvariantCulture) + '"><title>' + (HtmlEncode $tip) + '</title></line>'
        } else {
            $segment = $item.Segment
            $color = Get-StateColor -Css $segment.Css
            $tip = ('조건 구간 {0}: {1}, 평균 {2}W, 기준 범위 {3}-{4}W' -f $segment.SegmentNo, $segment.Label, (Format-Number -Value $segment.AvgW -Decimals 1), (Format-Number -Value $segment.ExpectedMinW -Decimals 1), (Format-Number -Value $segment.ExpectedMaxW -Decimals 1))
            $parts += '<line x1="' + $item.X.ToString('F1', [System.Globalization.CultureInfo]::InvariantCulture) + '" y1="' + $item.Y.ToString('F1', [System.Globalization.CultureInfo]::InvariantCulture) + '" x2="' + $next.X.ToString('F1', [System.Globalization.CultureInfo]::InvariantCulture) + '" y2="' + $next.Y.ToString('F1', [System.Globalization.CultureInfo]::InvariantCulture) + '" stroke="' + $color + '" stroke-width="3.2" stroke-linecap="round"><title>' + (HtmlEncode $tip) + '</title></line>'
        }
    }

    $markerItems = @()
    $dischargeItems = @($items | Where-Object { $_.Kind -eq 'Discharge' })
    $chargeItems = @($items | Where-Object { $_.Kind -eq 'Charge' })
    if ($items.Count -le 24) {
        $markerItems = @($items)
    } else {
        $maxItem = $dischargeItems | Sort-Object -Property Value -Descending | Select-Object -First 1
        $lastItem = $dischargeItems | Select-Object -Last 1
        $chargeItem = $chargeItems | Select-Object -First 1
        $markerItems = @($chargeItem, $maxItem, $lastItem)
    }
    foreach ($marker in $markerItems) {
        if ($null -eq $marker) { continue }
        if ($marker.Kind -eq 'Charge') {
            $tip = ('{0}: 충전 {1}W' -f (Format-RowTimeText -Value $marker.Row.TimeLocal), (Format-Number -Value ([math]::Abs($marker.Value)) -Decimals 1))
            $parts += '<circle class="charge-marker" cx="' + $marker.X.ToString('F1', [System.Globalization.CultureInfo]::InvariantCulture) + '" cy="' + $marker.Y.ToString('F1', [System.Globalization.CultureInfo]::InvariantCulture) + '" r="4.2"><title>' + (HtmlEncode $tip) + '</title></circle>'
        } else {
            $color = Get-StateColor -Css $marker.Segment.Css
            $tip = ('{0}: {1}W, 기준 범위 {2}-{3}W' -f (Format-RowTimeText -Value $marker.Row.TimeLocal), (Format-Number -Value $marker.Value -Decimals 1), (Format-Number -Value $marker.Segment.ExpectedMinW -Decimals 1), (Format-Number -Value $marker.Segment.ExpectedMaxW -Decimals 1))
            $parts += '<circle cx="' + $marker.X.ToString('F1', [System.Globalization.CultureInfo]::InvariantCulture) + '" cy="' + $marker.Y.ToString('F1', [System.Globalization.CultureInfo]::InvariantCulture) + '" r="4.2" fill="' + $color + '"><title>' + (HtmlEncode $tip) + '</title></circle>'
        }
    }

    $yMaxLabel = Format-Number -Value $max -Decimals 1 -Empty ''
    $yMinLabel = Format-Number -Value $min -Decimals 1 -Empty ''
    $yMid = ($min + $max) / 2.0
    $yMidLabel = Format-Number -Value $yMid -Decimals 1 -Empty ''
    $yMidPos = $top + ($plotH * (1.0 - (($yMid - $min) / ($max - $min))))
    $dischargePointValues = @($values | Where-Object { $_.Kind -eq 'Discharge' } | ForEach-Object { [double] $_.Value })
    $chargePointValues = @($values | Where-Object { $_.Kind -eq 'Charge' } | ForEach-Object { [math]::Abs([double] $_.Value) })
    $avg = if ($dischargePointValues.Count -gt 0) { ($dischargePointValues | Measure-Object -Average).Average } else { $null }
    $avgLabel = Format-Number -Value $avg -Decimals 1 -Empty ''
    $actualMax = if ($dischargePointValues.Count -gt 0) { ($dischargePointValues | Measure-Object -Maximum).Maximum } else { $null }
    $actualMaxLabel = Format-Number -Value $actualMax -Decimals 1 -Empty ''
    $chargeMax = if ($chargePointValues.Count -gt 0) { ($chargePointValues | Measure-Object -Maximum).Maximum } else { $null }
    $chargeText = ''
    if ($null -ne $chargeMax) {
        $chargeText = ' · 충전 최대 ' + (Format-Number -Value $chargeMax -Decimals 1) + ' W'
    }
    $durationInfo = Get-StateDurationInfo -Rows $timelineRows
    $batteryDurationLabel = Format-DurationText -Seconds $durationInfo.BatterySeconds
    if ($durationInfo.BatterySeconds -le 0) {
        $batteryDurationLabel = Format-DurationText -Seconds (($Segments | ForEach-Object { [double] $_.DurationMin * 60.0 } | Measure-Object -Sum).Sum)
    }
    $powerStatText = '배터리 사용 없음'
    if ($dischargePointValues.Count -gt 0) {
        $powerStatText = '배터리 사용 ' + $batteryDurationLabel + ' · 평균 소비 ' + $avgLabel + ' W · 최고 소비 ' + $actualMaxLabel + ' W'
    }
    $powerStatText = $powerStatText + $chargeText
    $legend = '<div class="chart-legend"><span><i class="legend-band expected"></i>기준 범위</span><span><i class="legend-dot normal"></i>정상 이하</span><span><i class="legend-dot elevated"></i>다소 높음</span><span><i class="legend-dot critical"></i>높음/매우 높음</span><span><i class="legend-band ac"></i>전원 연결 구간</span></div>'

    $tickIndexes = @()
    $tickCount = [math]::Min(6, [math]::Max(2, $timelineRows.Count))
    for ($i = 0; $i -lt $tickCount; $i++) {
        $idx = [int] [math]::Round((($timelineRows.Count - 1) * $i) / [math]::Max(1, ($tickCount - 1)))
        if ($tickIndexes -notcontains $idx) {
            $tickIndexes += $idx
        }
    }

    $xTickParts = @()
    foreach ($idx in $tickIndexes) {
        $x = $left + (($plotW * $idx) / [math]::Max(1, ($timelineRows.Count - 1)))
        $time = Get-RowDateTime -Row $timelineRows[$idx]
        $label = if ($null -ne $time) { Format-TimeOfDay -Value $time } else { [string] $timelineRows[$idx].TimeLocal }
        $anchorClass = ''
        if ($idx -eq 0) { $anchorClass = ' start' }
        elseif ($idx -eq ($timelineRows.Count - 1)) { $anchorClass = ' end' }
        $xTickParts += '<line class="grid-line" x1="' + $x.ToString('F1', [System.Globalization.CultureInfo]::InvariantCulture) + '" y1="' + $top + '" x2="' + $x.ToString('F1', [System.Globalization.CultureInfo]::InvariantCulture) + '" y2="' + ($top + $plotH) + '" />'
        $xTickParts += '<text class="tick' + $anchorClass + '" x="' + $x.ToString('F1', [System.Globalization.CultureInfo]::InvariantCulture) + '" y="' + ($height - 14) + '">' + (HtmlEncode $label) + '</text>'
    }

    $zeroLine = ''
    if ($min -lt 0 -and $max -gt 0) {
        $zeroY = $top + ($plotH * (1.0 - ((0.0 - $min) / ($max - $min))))
        $zeroLine = '<line class="zero-line" x1="' + $left + '" y1="' + $zeroY.ToString('F1', [System.Globalization.CultureInfo]::InvariantCulture) + '" x2="' + ($left + $plotW) + '" y2="' + $zeroY.ToString('F1', [System.Globalization.CultureInfo]::InvariantCulture) + '" />'
    }

    return @"
<section class="chart-card chart-card-wide">
  <div class="chart-head">
    <h3>$(HtmlEncode $Title)</h3>
    <div class="chart-stat">$powerStatText</div>
  </div>
  $legend
  <svg class="chart" viewBox="0 0 $width $height" role="img" aria-label="$(AttrEncode $Title)">
    $([string]::Join("`n    ", $shadeParts))
    $([string]::Join("`n    ", $expectedBandParts))
    <line class="grid-line" x1="$left" y1="$top" x2="$($left + $plotW)" y2="$top" />
    <line class="grid-line" x1="$left" y1="$($yMidPos.ToString('F1', [System.Globalization.CultureInfo]::InvariantCulture))" x2="$($left + $plotW)" y2="$($yMidPos.ToString('F1', [System.Globalization.CultureInfo]::InvariantCulture))" />
    <line class="grid-line" x1="$left" y1="$($top + $plotH)" x2="$($left + $plotW)" y2="$($top + $plotH)" />
    $zeroLine
    $([string]::Join("`n    ", $xTickParts))
    <line class="axis" x1="$left" y1="$top" x2="$left" y2="$($top + $plotH)" />
    <line class="axis" x1="$left" y1="$($top + $plotH)" x2="$($left + $plotW)" y2="$($top + $plotH)" />
    <text class="tick ytick" x="8" y="$($top + 5)">$yMaxLabel</text>
    <text class="tick ytick" x="8" y="$($yMidPos.ToString('F1', [System.Globalization.CultureInfo]::InvariantCulture))">$yMidLabel</text>
    <text class="tick ytick" x="8" y="$($top + $plotH)">$yMinLabel</text>
    <text class="axis-label" x="8" y="$($top + ($plotH / 2))">W</text>
    $([string]::Join("`n    ", $parts))
  </svg>
</section>
"@
}

function New-BarChart {
    param(
        [object[]] $Items,
        [string] $Title,
        [scriptblock] $LabelScript,
        [scriptblock] $ValueScript,
        [string] $Color = '#475569',
        [string] $ValueSuffix = ''
    )

    $rows = @()
    foreach ($item in $Items) {
        $value = & $ValueScript $item
        if ($null -ne $value) {
            $rows += [pscustomobject] @{ Label = [string] (& $LabelScript $item); Value = [double] $value }
        }
    }

    if ($rows.Count -eq 0) {
        return '<section class="chart-card"><h3>' + (HtmlEncode $Title) + '</h3>' + (New-EmptyState '차트를 그리기에 데이터가 부족합니다.') + '</section>'
    }

    $rows = @($rows | Sort-Object -Property Value -Descending | Select-Object -First 10)
    $width = 820
    $barH = 28
    $gap = 12
    $top = 30
    $left = 340
    $right = 78
    $height = $top + (($barH + $gap) * $rows.Count) + 26
    $plotW = $width - $left - $right
    $max = [double] (($rows | ForEach-Object { $_.Value } | Measure-Object -Maximum).Maximum)
    if ($max -le 0) { $max = 1 }

    $bars = @()
    for ($i = 0; $i -lt $rows.Count; $i++) {
        $y = $top + ($i * ($barH + $gap))
        $w = [math]::Max(2, ($plotW * $rows[$i].Value / $max))
        $label = HtmlEncode $rows[$i].Label
        $valueLabel = (Format-Number -Value $rows[$i].Value -Decimals 1 -Empty '') + $ValueSuffix
        $labelX = $left - 16
        $bars += '<text class="bar-label" x="' + $labelX + '" y="' + ($y + 19) + '"><title>' + $label + '</title>' + $label + '</text>'
        $bars += '<rect x="' + $left + '" y="' + $y + '" width="' + $w.ToString('F1', [System.Globalization.CultureInfo]::InvariantCulture) + '" height="' + $barH + '" fill="' + $Color + '"><title>' + $label + ': ' + $valueLabel + '</title></rect>'
        $bars += '<text class="bar-value" x="' + ($left + $w + 10).ToString('F1', [System.Globalization.CultureInfo]::InvariantCulture) + '" y="' + ($y + 19) + '">' + $valueLabel + '</text>'
    }

    return @"
<section class="chart-card">
  <div class="chart-head">
    <h3>$(HtmlEncode $Title)</h3>
    <div class="chart-stat">최대 $((Format-Number -Value $max -Decimals 1 -Empty '') + $ValueSuffix)</div>
  </div>
  <svg class="chart" viewBox="0 0 $width $height" role="img" aria-label="$(AttrEncode $Title)">
    $([string]::Join("`n    ", $bars))
  </svg>
</section>
"@
}

function New-DistributionChart {
    param([object[]] $Rows)

    $bins = @(
        @{ Label = '0-5'; Min = 0; Max = 5 },
        @{ Label = '5-10'; Min = 5; Max = 10 },
        @{ Label = '10-15'; Min = 10; Max = 15 },
        @{ Label = '15-20'; Min = 15; Max = 20 },
        @{ Label = '20-25'; Min = 20; Max = 25 },
        @{ Label = '25-30'; Min = 25; Max = 30 },
        @{ Label = '30+'; Min = 30; Max = 9999 }
    )

    $items = @()
    $durations = @(Get-SampleDurations -Rows $Rows)
    foreach ($bin in $bins) {
        $seconds = 0.0
        for ($i = 0; $i -lt $Rows.Count; $i++) {
            if ($null -eq $Rows[$i].DischargeW -or $Rows[$i].DischargeW -lt $bin.Min -or $Rows[$i].DischargeW -ge $bin.Max) {
                continue
            }
            $duration = 60.0
            if ($i -lt $durations.Count -and $durations[$i] -gt 0) {
                $duration = [double] $durations[$i]
            }
            $seconds += $duration
        }
        $items += [pscustomobject] @{ Label = ($bin.Label + ' W'); Minutes = ($seconds / 60.0) }
    }

    return New-BarChart -Items $items -Title '소비전력 구간별 시간' -LabelScript { param($x) $x.Label } -ValueScript { param($x) $x.Minutes } -Color '#6e6255' -ValueSuffix '분'
}

function New-Table {
    param(
        [string] $Title,
        [string[]] $Headers,
        [object[]] $Rows,
        [scriptblock] $CellScript,
        [string] $EmptyMessage = '표시할 데이터가 없습니다.',
        [string] $SubTitle = '',
        [switch] $Collapsed
    )

    $subHtml = ''
    if (-not [string]::IsNullOrWhiteSpace($SubTitle)) {
        $subHtml = '<div class="table-subtitle">' + (HtmlEncode $SubTitle) + '</div>'
    }

    if ($null -eq $Rows -or $Rows.Count -eq 0) {
        $emptyBody = '<h3>' + (HtmlEncode $Title) + '</h3>' + $subHtml + (New-EmptyState $EmptyMessage)
        if ($Collapsed) {
            return '<details class="table-card table-details"><summary class="table-summary"><div class="summary-text"><strong>' + (HtmlEncode $Title) + '</strong>' + $subHtml + '</div></summary>' + (New-EmptyState $EmptyMessage) + '</details>'
        }
        return '<section class="table-card">' + $emptyBody + '</section>'
    }

    $head = ($Headers | ForEach-Object { '<th>' + (HtmlEncode $_) + '</th>' }) -join ''
    $bodyRows = @()
    foreach ($row in $Rows) {
        $cells = @(& $CellScript $row)
        $cellHtmlParts = @()
        for ($i = 0; $i -lt $cells.Count; $i++) {
            $headerLabel = ''
            if ($i -lt $Headers.Count) {
                $headerLabel = $Headers[$i]
            }
            $cellHtmlParts += '<td data-label="' + (AttrEncode $headerLabel) + '">' + (Convert-TableCellToHtml $cells[$i]) + '</td>'
        }
        $cellHtml = $cellHtmlParts -join ''
        $bodyRows += '<tr>' + $cellHtml + '</tr>'
    }

    $tableHtml = @"
  <div class="table-wrap">
    <table>
      <thead><tr>$head</tr></thead>
      <tbody>
        $([string]::Join("`n        ", $bodyRows))
      </tbody>
    </table>
  </div>
"@

    if ($Collapsed) {
        return @"
<details class="table-card table-details">
  <summary class="table-summary"><div class="summary-text"><strong>$(HtmlEncode $Title)</strong>$subHtml</div></summary>
$tableHtml
</details>
"@
    }

    return @"
<section class="table-card">
  <h3>$(HtmlEncode $Title)</h3>
  $subHtml
$tableHtml
</section>
"@
}

function New-StatsTable {
    param(
        [string] $Title,
        [object[]] $Rows,
        [string] $SubTitle = '',
        [switch] $Collapsed
    )

    return New-Table -Title $Title -Headers @('조건', '측정 시간', '평균 W', '중앙 W', '상위 5% W', '최대 W', '15W 초과 시간', '20W 초과 시간', '25W 초과 시간') -Rows $Rows -CellScript {
        param($row)
        @(
            $row.Key,
            (Format-DurationText -Seconds $row.DurationSeconds),
            (Format-Number -Value $row.AvgW -Decimals 2),
            (Format-Number -Value $row.MedianW -Decimals 2),
            (Format-Number -Value $row.P95W -Decimals 2),
            (Format-Number -Value $row.MaxW -Decimals 2),
            (Format-DurationText -Seconds $row.Over15Seconds),
            (Format-DurationText -Seconds $row.Over20Seconds),
            (Format-DurationText -Seconds $row.Over25Seconds)
        )
    } -SubTitle $SubTitle -Collapsed:$Collapsed
}

if (-not (Test-Path -LiteralPath $LogPath)) {
    throw ('Log file not found: {0}' -f $LogPath)
}

if ([string]::IsNullOrWhiteSpace($OutputPath)) {
    if (-not (Test-Path -LiteralPath $ReportsDir)) {
        New-Item -ItemType Directory -Path $ReportsDir -Force | Out-Null
    }
    $stamp = (Get-Date).ToString('yyyyMMdd_HHmmss')
    $OutputPath = Join-Path $ReportsDir ('BatteryPowerReport_{0}.html' -f $stamp)
} else {
    $outputDir = Split-Path -Parent $OutputPath
    if (-not [string]::IsNullOrWhiteSpace($outputDir) -and -not (Test-Path -LiteralPath $outputDir)) {
        New-Item -ItemType Directory -Path $outputDir -Force | Out-Null
    }
}

$csvRows = @()
try {
    $csvRows = @(Import-Csv -LiteralPath $LogPath -Encoding UTF8)
} catch {
    throw ('Could not read CSV log. Check for a malformed row near the end of the file. Details: {0}' -f $_.Exception.Message)
}

$rows = @(Normalize-Rows -CsvRows $csvRows)
$dischargeRows = @($rows | Where-Object { $_.Discharging -eq $true -and $null -ne $_.DischargeW -and $_.DischargeW -gt 0 })
$acRows = @($rows | Where-Object { $_.PowerOnline -eq $true -or $_.Charging -eq $true })
$stats = Get-Stats -Rows $dischargeRows
$status = Get-StatusInfo -Stats $stats
$officialBatteryInfo = [pscustomobject] @{
    Available = $false
    Source = 'skipped'
    Error = ''
    ReportPath = ''
    Name = ''
    Manufacturer = ''
    DesignCapacityMWh = $null
    FullChargeCapacityMWh = $null
    BatteryHealthPct = $null
    CycleCount = $null
}
if (-not $SkipOfficialBatteryReport) {
    $officialBatteryInfo = Get-WindowsBatteryReportInfo -ReportOutputPath $OutputPath
}

$healthValues = @($rows | Where-Object { $null -ne $_.BatteryHealthPct } | ForEach-Object { $_.BatteryHealthPct })
$batteryHealth = $null
if ($healthValues.Count -gt 0) {
    $batteryHealth = [double] ($healthValues | Select-Object -Last 1)
}

$designValues = @($rows | Where-Object { $null -ne $_.DesignCapacityMWh -and $_.DesignCapacityMWh -gt 0 } | ForEach-Object { $_.DesignCapacityMWh })
$designMWh = $null
if ($designValues.Count -gt 0) {
    $designMWh = [double] ($designValues | Select-Object -Last 1)
}

$fullValues = @($rows | Where-Object { $null -ne $_.FullChargeCapacityMWh -and $_.FullChargeCapacityMWh -gt 0 } | ForEach-Object { $_.FullChargeCapacityMWh })
$fullMWh = $null
if ($fullValues.Count -gt 0) {
    $fullMWh = [double] ($fullValues | Select-Object -Last 1)
}

if ($null -eq $batteryHealth -and $null -ne $designMWh -and $designMWh -gt 0 -and $null -ne $fullMWh) {
    $batteryHealth = ($fullMWh / $designMWh) * 100.0
}

$batteryCapacitySource = 'csv'
$batteryCycleCount = $null
if ($null -ne $officialBatteryInfo -and $officialBatteryInfo.Available -eq $true) {
    $batteryCapacitySource = 'powercfg'
    $batteryHealth = $officialBatteryInfo.BatteryHealthPct
    $designMWh = $officialBatteryInfo.DesignCapacityMWh
    $fullMWh = $officialBatteryInfo.FullChargeCapacityMWh
    $batteryCycleCount = $officialBatteryInfo.CycleCount
}

$runtimeHours = $null
if ($null -ne $fullMWh -and $null -ne $stats.AvgW -and $stats.AvgW -gt 0) {
    $fullWh = $fullMWh / 1000.0
    $runtimeHours = $fullWh / $stats.AvgW
}
$runtimeValueText = Format-RuntimeValue -Hours $runtimeHours
$runtimeDetailText = Get-RuntimeDetailText -RuntimeHours $runtimeHours -Stats $stats -FullChargeCapacityMWh $fullMWh

$rangeText = Get-DateRangeText -Rows $rows
$rangeDurationText = Get-DateRangeDurationText -Rows $rows
$deviceModel = Get-LocalDeviceModel
if (-not [string]::IsNullOrWhiteSpace($DeviceModelOverride)) {
    $deviceModel = $DeviceModelOverride
}
$deviceModelHtml = New-DeviceModelHeaderHtml -DeviceModelText $deviceModel
$capacityInfo = Get-CapacityInfo -DesignCapacityMWh $designMWh -FullChargeCapacityMWh $fullMWh
$chargeLimitInfo = Get-ChargeLimitInfo -Rows $rows -BatteryHealthPct $batteryHealth -FullChargeCapacityMWh $fullMWh -DesignCapacityMWh $designMWh
$batteryEfficiencyInfo = Get-BatteryEfficiencyInfo -BatteryHealthPct $batteryHealth -ChargeLimitInfo $chargeLimitInfo -DesignCapacityMWh $designMWh -FullChargeCapacityMWh $fullMWh -Source $batteryCapacitySource -CycleCount $batteryCycleCount
$samsungModeInfo = Get-SamsungModeInfo -Rows $rows
$hasSamsungPerformanceData = Test-SamsungPerformanceData -Rows $rows

$brightnessGroups = @(Group-DischargeRows -Rows $dischargeRows -KeyScript { param($r) $r.BrightnessBucket })
$refreshGroups = @(Group-DischargeRows -Rows $dischargeRows -KeyScript { param($r) if ([string]::IsNullOrWhiteSpace($r.RefreshRateHz)) { 'Unknown' } else { $r.RefreshRateHz } })
$segments = @(Get-MeasurementSegments -DischargeRows $dischargeRows)
$powerUserSummary = Get-PowerUserSummary -Stats $stats -RuntimeHours $runtimeHours
$expectedPowerInfo = Get-ExpectedPowerInfo -DischargeRows $dischargeRows -Stats $stats -SamsungModeInfo $samsungModeInfo -Segments $segments
$displayConditionInfo = Get-DisplayConditionInfo -DischargeRows $dischargeRows
$processImpactRows = @(Get-ProcessImpactRows -Rows $dischargeRows)
$processShareInfo = Get-ProcessShareInfo -Rows $dischargeRows

$highestRows = @($dischargeRows | Sort-Object -Property DischargeW -Descending | Select-Object -First 50)

$primaryConclusion = $expectedPowerInfo.Detail
if ($stats.Count -lt 30) {
    $primaryConclusion = '배터리 사용 시간이 짧아 조건별 비교 신뢰도가 낮습니다.'
}

$judgementItems = @()
$powerStateTooltip = '현재 밝기, 주사율, 해상도, Windows 절전 상태에서 보통 기대되는 소비전력과 실제 평균을 비교합니다. 조건이 바뀐 구간은 따로 계산한 뒤 합산합니다.'
if ($hasSamsungPerformanceData) {
    $powerStateTooltip = '현재 밝기, 주사율, 해상도, Samsung 모드, Windows 절전 상태에서 보통 기대되는 소비전력과 실제 평균을 비교합니다. 조건이 바뀐 구간은 따로 계산한 뒤 합산합니다.'
}
$displayTooltip = '화면 밝기, 120Hz 같은 높은 주사율, 높은 해상도는 배터리 사용 시간을 줄일 수 있습니다. 이 값들은 소비전력 판정의 기준을 정할 때 함께 반영됩니다.'
$batteryEfficiencyTooltip = '새 배터리가 담을 수 있도록 설계된 용량과, 지금 Windows가 완충 가능하다고 보는 용량을 비교한 값입니다. 90% 이상은 대체로 정상, 80-90%는 경미한 저하, 80% 미만은 사용 시간이 줄었다고 느낄 수 있고, 70% 안팎이면 점검이나 교체를 권장합니다.'
$chargeLimitTooltip = '제조사 앱, BIOS, 전원 관리 앱에서 설정할 수 있는 충전 한도입니다. 예를 들어 90% 제한은 배터리를 오래 쓰기 위한 충전 한도이며, 배터리 효율이 90%라는 뜻은 아닙니다.'
if ($chargeLimitInfo.Source -eq 'samsung') {
    $chargeLimitTooltip = 'Samsung Settings의 배터리 보호 설정입니다. 예를 들어 90% 제한은 배터리를 오래 쓰기 위한 충전 한도이며, 배터리 효율이 90%라는 뜻은 아닙니다.'
}
$judgementItems += New-JudgementItem -Class $expectedPowerInfo.Css -Kicker '소비전력 상태' -Value $expectedPowerInfo.Label -Detail $expectedPowerInfo.Detail -Tooltip $powerStateTooltip
$judgementItems += New-JudgementItem -Class $displayConditionInfo.Css -Kicker '화면 조건' -Value $displayConditionInfo.Label -Detail $displayConditionInfo.Detail -Tooltip $displayTooltip
$judgementItems += New-JudgementItem -Class $batteryEfficiencyInfo.Css -Kicker '배터리 효율' -Value $batteryEfficiencyInfo.Label -Detail $batteryEfficiencyInfo.Summary -Tooltip $batteryEfficiencyTooltip
$judgementItems += New-JudgementItem -Class $chargeLimitInfo.Css -Kicker '충전 제한' -Value $chargeLimitInfo.Label -Detail $chargeLimitInfo.Summary -Tooltip $chargeLimitTooltip
$judgementItems += New-ProcessShareJudgementItem -ProcessShareInfo $processShareInfo
$coveragePanel = New-ModeCoveragePanel -DischargeRows $dischargeRows
$measurementPanel = New-MeasurementPanel -Rows $rows -DischargeRows $dischargeRows -AcRows $acRows

$summaryCards = @()
$summaryCards += New-SummaryCard -Label '평균 소비전력' -Value (Format-Watt $stats.AvgW) -Sub $expectedPowerInfo.Label
$summaryCards += New-SummaryCard -Label '기준 범위' -Value ($(if ($null -ne $expectedPowerInfo.MinW -and $null -ne $expectedPowerInfo.MaxW) { ('{0}-{1} W' -f (Format-Number -Value $expectedPowerInfo.MinW -Decimals 1), (Format-Number -Value $expectedPowerInfo.MaxW -Decimals 1)) } else { '없음' })) -Sub '현재 조건 반영'
$summaryCards += New-SummaryCard -Label '분포' -Value (('{0} / {1} / {2}' -f (Format-Watt $stats.MedianW), (Format-Watt $stats.P95W), (Format-Watt $stats.MaxW))) -Sub '중앙 / 상위 5% / 최대'

$charts = @()
$charts += New-SegmentedLineChart -Segments $segments -Title '시간별 배터리 사용 전력' -AllRows $rows
$charts += New-LineChart -Points $rows -Title '시간별 배터리 잔량' -YLabel '%' -ValueScript { param($r) $r.Percent } -Color '#3d4a54'
$charts += New-LineChart -Points $rows -Title '시간별 충전 전력' -YLabel 'W' -ValueScript { param($r) $r.ChargeW } -Color '#1d5f8f'
$charts += New-DistributionChart -Rows $dischargeRows
$charts += New-BarChart -Items $brightnessGroups -Title '밝기 구간별 평균 소비전력' -LabelScript { param($x) $x.Key } -ValueScript { param($x) $x.AvgW } -Color '#6e6255' -ValueSuffix ' W'
$charts += New-BarChart -Items $refreshGroups -Title '주사율별 평균 소비전력' -LabelScript { param($x) $x.Key } -ValueScript { param($x) $x.AvgW } -Color '#6e6255' -ValueSuffix ' W'

$tableRangeText = ('전체 구간: {0} (총 {1})' -f $rangeText, $rangeDurationText)
$tables = @()
if ($segments.Count -gt 0) {
    $tables += New-Table -Title '조건 구간별 소비전력' -SubTitle $tableRangeText -Collapsed -Headers @('구간', '조건', '실제 평균', '기준 범위', '판정', '같이 높았던 CPU 활동') -Rows $segments -CellScript {
        param($row)
        @(
            (New-TimeDetailCell -Label ('#{0}' -f $row.SegmentNo) -StartValue $row.StartTime -EndValue $row.EndTime -DurationSeconds ([double] $row.DurationMin * 60.0)),
            $row.Settings,
            (Format-Watt $row.AvgW),
            ('{0}-{1} W' -f (Format-Number -Value $row.ExpectedMinW -Decimals 1), (Format-Number -Value $row.ExpectedMaxW -Decimals 1)),
            ('{0} · {1}' -f $row.Label, (Format-DeltaW $row.DeltaToMaxW)),
            $row.TopCPU
        )
    }
}
if ($processImpactRows.Count -gt 0) {
    $tables += New-Table -Title '프로그램별 CPU 활동' -SubTitle $tableRangeText -Collapsed -Headers @('프로그램', '관측 시간', 'CPU 활동 누적', '관측 중 평균 소비전력', '기준 범위 초과 시간') -Rows $processImpactRows -CellScript {
        param($row)
        @(
            (New-ProcessNameCell -Name $row.ProcessName),
            (Format-DurationText -Seconds $row.ObservedSeconds),
            ('{0}초' -f (Format-Number -Value $row.CpuSeconds -Decimals 1)),
            (Format-Watt $row.AvgWWhenSeen),
            (Format-DurationText -Seconds $row.AboveExpectedSeconds)
        )
    }
}
if ($highestRows.Count -gt 0) {
    $tables += New-Table -Title '소비전력이 높았던 시점' -SubTitle $tableRangeText -Collapsed -Headers @('상세 시간', '잔량', '소비전력 W', '수동 태그', '밝기', '주사율', '절전', '같이 높았던 CPU 활동') -Rows $highestRows -CellScript {
        param($row)
        @(
            (New-TimeDetailCell -Label '보기' -StartValue $row.TimeLocal -DurationSeconds 60),
            $(if ($null -ne $row.Percent) { (Format-Number -Value $row.Percent -Decimals 0) + '%' } else { '' }),
            (Format-Number -Value $row.DischargeW -Decimals 2),
            $row.UserModeTag,
            $row.BrightnessPct,
            $row.RefreshRateHz,
            $row.EnergyKey,
            (Get-TopProcessSummary -Rows @($row))
        )
    }
}

$detailSectionHtml = ''
if ($tables.Count -gt 0) {
    $detailSectionHtml = '<h2>검토 데이터</h2>' + "`n    " + ([string]::Join("`n    ", $tables))
}

$generated = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')

$html = @"
<!doctype html>
<html lang="ko">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>배터리 전력 진단</title>
  <style>
    :root {
      --bg: #0b0d10;
      --panel: #111418;
      --panel-2: #0f1216;
      --panel-soft: #171b20;
      --text: #e6edf3;
      --muted: #8b949e;
      --line: #2b3138;
      --strong-line: #3d444d;
      --normal: #7ee787;
      --info: #58a6ff;
      --elevated: #d29922;
      --critical: #f85149;
      --unknown: #8b949e;
      --shadow: none;
    }
    * { box-sizing: border-box; }
    body {
      margin: 0;
      background: var(--bg);
      color: var(--text);
      font-family: "Malgun Gothic", "Segoe UI Variable", "Segoe UI", Arial, sans-serif;
      font-size: 16px;
      line-height: 1.58;
      text-rendering: optimizeLegibility;
      -webkit-font-smoothing: antialiased;
    }
    main { position: relative; width: min(1280px, calc(100% - 40px)); margin: 0 auto; padding: 84px 0 52px; }
    header {
      padding: 18px 0 24px;
      border-bottom: 1px solid var(--line);
      margin-bottom: 22px;
    }
    .header-top {
      display: flex;
      align-items: flex-end;
      justify-content: space-between;
      gap: 28px;
    }
    .header-device {
      display: flex;
      align-items: flex-start;
      justify-content: flex-end;
      gap: 12px;
      min-width: min(560px, 100%);
    }
    .language-toggle {
      appearance: none;
      position: absolute;
      top: 20px;
      right: 20px;
      z-index: 20;
      border: 1px solid var(--strong-line);
      background: var(--text);
      color: var(--text);
      font: inherit;
      line-height: 1;
      padding: 9px 14px;
      display: inline-flex;
      align-items: center;
      gap: 10px;
      cursor: pointer;
      border-radius: 999px;
      box-shadow: 0 10px 26px rgba(0, 0, 0, .24);
      transition: border-color .18s ease, background .18s ease, box-shadow .18s ease, transform .18s ease;
    }
    .language-toggle:hover,
    .language-toggle:focus-visible {
      border-color: #59636f;
      background: #1d232a;
      outline: none;
      transform: translateY(-1px);
    }
    .lang-dot {
      width: 7px;
      height: 7px;
      border-radius: 999px;
      background: var(--bg);
      opacity: .95;
    }
    .lang-current {
      color: var(--bg);
      font-size: 13px;
      font-weight: 820;
      line-height: 1;
      white-space: nowrap;
    }
    .lang-next {
      color: color-mix(in srgb, var(--bg) 52%, transparent);
      font-size: 12px;
      font-weight: 760;
      line-height: 1;
      white-space: nowrap;
    }
    h1 { margin: 0; font-size: 31px; letter-spacing: 0; font-weight: 650; line-height: 1.16; }
    h2 { font-size: 15px; margin: 34px 0 14px; color: #c9d1d9; text-transform: uppercase; letter-spacing: .08em; }
    h3 { margin: 0; font-size: 18px; font-weight: 660; line-height: 1.25; }
    .header-label {
      color: var(--muted);
      font-size: 13px;
      text-transform: uppercase;
      letter-spacing: .07em;
      margin-bottom: 7px;
      font-weight: 700;
    }
    .period-block {
      margin-top: 18px;
      padding-top: 16px;
      border-top: 1px solid var(--line);
    }
    .period-value {
      color: var(--text);
      font-size: 23px;
      font-weight: 680;
      line-height: 1.32;
    }
    .duration-inline {
      color: #aebbc8;
      font-size: 18px;
      font-weight: 650;
      white-space: nowrap;
    }
    .model-block {
      min-width: min(460px, 100%);
      max-width: 560px;
      display: grid;
      gap: 1px;
      background: var(--line);
      border: 1px solid var(--line);
      text-align: left;
    }
    .model-item {
      display: grid;
      grid-template-columns: 96px minmax(0, 1fr);
      align-items: baseline;
      gap: 14px;
      background: var(--panel);
      padding: 10px 12px;
    }
    .model-item-primary { background: var(--panel-soft); }
    .model-item-label {
      color: var(--muted);
      font-size: 13px;
      line-height: 1.3;
      font-weight: 730;
      letter-spacing: 0;
      white-space: nowrap;
    }
    .model-item-value {
      color: var(--text);
      font-size: 18px;
      font-weight: 730;
      line-height: 1.28;
      overflow-wrap: anywhere;
    }
    .model-item-detail {
      color: #c9d1d9;
      font-size: 15px;
      font-weight: 640;
    }
    .diagnosis {
      display: grid;
      grid-template-columns: minmax(300px, .95fr) minmax(0, 2fr);
      gap: 1px;
      background: var(--line);
      border: 1px solid var(--line);
      margin-bottom: 18px;
    }
    .verdict {
      background: var(--panel);
      border: 0;
      padding: 24px;
      min-height: 190px;
      position: relative;
    }
    .verdict-signal {
      display: grid;
      grid-template-columns: 58px minmax(0, 1fr);
      gap: 20px;
      align-items: center;
    }
    .signal-dot {
      position: relative;
      width: 34px;
      height: 34px;
      border-radius: 50%;
      background: var(--unknown);
      box-shadow:
        0 0 0 10px rgba(139, 148, 158, .10),
        0 0 0 22px rgba(139, 148, 158, .045);
      animation: signalPulseUnknown 2.4s ease-out infinite;
    }
    .verdict.normal .signal-dot {
      background: var(--normal);
      box-shadow:
        0 0 0 10px rgba(126, 231, 135, .11),
        0 0 0 22px rgba(126, 231, 135, .045);
      animation-name: signalPulseNormal;
    }
    .verdict.elevated .signal-dot {
      background: var(--elevated);
      box-shadow:
        0 0 0 10px rgba(210, 153, 34, .12),
        0 0 0 22px rgba(210, 153, 34, .05);
      animation-name: signalPulseElevated;
    }
    .verdict.high .signal-dot,
    .verdict.critical .signal-dot {
      background: var(--critical);
      box-shadow:
        0 0 0 10px rgba(248, 81, 73, .12),
        0 0 0 22px rgba(248, 81, 73, .05);
      animation-name: signalPulseCritical;
    }
    @keyframes signalPulseElevated {
      0% { box-shadow: 0 0 0 0 rgba(210, 153, 34, .28), 0 0 0 10px rgba(210, 153, 34, .12); }
      70% { box-shadow: 0 0 0 16px rgba(210, 153, 34, 0), 0 0 0 24px rgba(210, 153, 34, 0); }
      100% { box-shadow: 0 0 0 0 rgba(210, 153, 34, 0), 0 0 0 10px rgba(210, 153, 34, .12); }
    }
    @keyframes signalPulseNormal {
      0% { box-shadow: 0 0 0 0 rgba(126, 231, 135, .22), 0 0 0 10px rgba(126, 231, 135, .10); }
      70% { box-shadow: 0 0 0 16px rgba(126, 231, 135, 0), 0 0 0 24px rgba(126, 231, 135, 0); }
      100% { box-shadow: 0 0 0 0 rgba(126, 231, 135, 0), 0 0 0 10px rgba(126, 231, 135, .10); }
    }
    @keyframes signalPulseCritical {
      0% { box-shadow: 0 0 0 0 rgba(248, 81, 73, .28), 0 0 0 10px rgba(248, 81, 73, .12); }
      70% { box-shadow: 0 0 0 16px rgba(248, 81, 73, 0), 0 0 0 24px rgba(248, 81, 73, 0); }
      100% { box-shadow: 0 0 0 0 rgba(248, 81, 73, 0), 0 0 0 10px rgba(248, 81, 73, .12); }
    }
    @keyframes signalPulseUnknown {
      0% { box-shadow: 0 0 0 0 rgba(139, 148, 158, .22), 0 0 0 10px rgba(139, 148, 158, .10); }
      70% { box-shadow: 0 0 0 16px rgba(139, 148, 158, 0), 0 0 0 24px rgba(139, 148, 158, 0); }
      100% { box-shadow: 0 0 0 0 rgba(139, 148, 158, 0), 0 0 0 10px rgba(139, 148, 158, .10); }
    }
    .verdict-title { color: var(--text); font-size: 19px; font-weight: 720; letter-spacing: 0; }
    .verdict-value { margin-top: 12px; font-size: 42px; line-height: 1.08; font-weight: 700; }
    .verdict-detail { margin-top: 18px; color: #c9d1d9; font-size: 18px; line-height: 1.5; max-width: 560px; }
    .verdict-runtime {
      margin-top: 22px;
      padding-top: 18px;
      border-top: 1px solid var(--line);
      max-width: 560px;
    }
    .verdict-runtime-label {
      color: #9ea8b3;
      font-size: 13px;
      font-weight: 780;
      letter-spacing: .08em;
      text-transform: uppercase;
    }
    .verdict-runtime-value {
      margin-top: 8px;
      color: var(--text);
      font-size: 31px;
      line-height: 1.08;
      font-weight: 800;
      letter-spacing: 0;
    }
    .verdict.normal .verdict-runtime-value { color: var(--normal); }
    .verdict.elevated .verdict-runtime-value { color: var(--elevated); }
    .verdict.high .verdict-runtime-value,
    .verdict.critical .verdict-runtime-value { color: var(--critical); }
    .verdict-runtime-detail {
      margin-top: 7px;
      color: #aeb8c4;
      font-size: 15px;
      line-height: 1.45;
    }
    .fact-grid {
      display: grid;
      grid-template-columns: 1fr;
      background: var(--panel);
    }
    .fact-row {
      display: grid;
      grid-template-columns: 150px minmax(180px, 260px) minmax(0, 1fr);
      gap: 18px;
      align-items: baseline;
      padding: 16px 18px;
      border-bottom: 1px solid var(--line);
    }
    .fact-row:last-child { border-bottom: 0; }
    .fact-row.normal .fact-value { color: var(--normal); }
    .fact-row.info .fact-value { color: var(--info); }
    .fact-row.elevated .fact-value { color: var(--elevated); }
    .fact-row.high .fact-value, .fact-row.critical .fact-value { color: var(--critical); }
    .fact-key {
      display: inline-flex;
      align-items: center;
      gap: 7px;
      color: #d7e0ea;
      font-size: 17px;
      font-weight: 720;
      letter-spacing: 0;
    }
    .fact-help {
      position: relative;
      display: inline-flex;
      align-items: center;
      justify-content: center;
      width: 19px;
      height: 19px;
      border-radius: 50%;
      border: 1px solid var(--strong-line);
      background: #0b0d10;
      color: #c9d1d9;
      font-size: 12px;
      font-weight: 820;
      line-height: 1;
      cursor: help;
      flex: 0 0 auto;
    }
    .fact-help::after {
      content: attr(data-tooltip);
      position: absolute;
      z-index: 12;
      left: 0;
      top: 28px;
      width: min(360px, 76vw);
      padding: 10px 11px;
      border: 1px solid var(--strong-line);
      background: #080a0d;
      color: #d7e0ea;
      font-size: 13px;
      line-height: 1.5;
      font-weight: 560;
      box-shadow: 0 12px 28px rgba(0,0,0,.34);
      opacity: 0;
      transform: translateY(-4px);
      pointer-events: none;
      transition: opacity .12s ease, transform .12s ease;
    }
    .fact-help:hover::after,
    .fact-help:focus::after {
      opacity: 1;
      transform: translateY(0);
    }
    .metric-label { color: #aebbc8; font-size: 14px; font-weight: 700; letter-spacing: 0; }
    .fact-value { color: var(--text); font-size: 21px; font-weight: 700; line-height: 1.32; }
    .fact-detail { color: #aebbc8; font-size: 16px; line-height: 1.48; }
    .fact-row.process-fact {
      grid-template-columns: 150px minmax(320px, 560px) minmax(0, 1fr);
      align-items: start;
    }
    .process-fact .process-share-list {
      grid-column: 2 / 4;
      max-width: 560px;
    }
    .process-share-list {
      display: grid;
      gap: 8px;
      width: 100%;
    }
    .process-share-row {
      display: grid;
      grid-template-columns: minmax(96px, 1fr) 48px 86px;
      gap: 10px;
      align-items: center;
      min-height: 24px;
    }
    .process-name-wrap {
      display: inline-flex;
      align-items: center;
      gap: 6px;
      min-width: 0;
      max-width: 100%;
    }
    .process-name {
      color: var(--text);
      font-size: 16px;
      font-weight: 730;
      line-height: 1.25;
      overflow: hidden;
      text-overflow: ellipsis;
      white-space: nowrap;
    }
    .process-help {
      position: relative;
      display: inline-flex;
      align-items: center;
      justify-content: center;
      width: 17px;
      height: 17px;
      border-radius: 50%;
      border: 1px solid var(--strong-line);
      background: #0b0d10;
      color: #c9d1d9;
      font-size: 11px;
      font-weight: 820;
      line-height: 1;
      cursor: help;
      flex: 0 0 auto;
    }
    .process-help::after {
      content: attr(data-tooltip);
      position: absolute;
      z-index: 12;
      left: 0;
      top: 25px;
      width: max-content;
      max-width: min(320px, 72vw);
      padding: 8px 10px;
      border: 1px solid var(--strong-line);
      background: #080a0d;
      color: #d7e0ea;
      font-size: 13px;
      line-height: 1.45;
      font-weight: 560;
      box-shadow: 0 12px 28px rgba(0,0,0,.34);
      opacity: 0;
      transform: translateY(-4px);
      pointer-events: none;
      transition: opacity .12s ease, transform .12s ease;
    }
    .process-help:hover::after,
    .process-help:focus::after {
      opacity: 1;
      transform: translateY(0);
    }
    .process-percent {
      color: var(--info);
      font-size: 16px;
      font-weight: 780;
      line-height: 1.25;
      text-align: right;
      font-variant-numeric: tabular-nums;
    }
    .process-bar {
      display: block;
      height: 7px;
      background: rgba(88, 166, 255, .16);
      border: 1px solid rgba(88, 166, 255, .22);
    }
    .process-bar i {
      display: block;
      height: 100%;
      background: var(--info);
    }
    .metrics {
      display: grid;
      grid-template-columns: repeat(4, minmax(0, 1fr));
      gap: 1px;
      background: var(--line);
      border: 1px solid var(--line);
    }
    .metric, .chart-card, .table-card {
      background: var(--panel);
      border: 1px solid var(--line);
      box-shadow: var(--shadow);
      border-radius: 0;
    }
    .metric { padding: 18px; min-height: 112px; border: 0; }
    .metric-value { font-size: 28px; font-weight: 690; margin-top: 12px; line-height: 1.15; }
    .metric-sub { color: var(--muted); font-size: 15px; margin-top: 7px; }
    .coverage-panel {
      background: var(--panel);
      border: 1px solid var(--line);
      padding: 20px 22px;
      margin-top: 20px;
    }
    .measurement-panel {
      background: var(--panel);
      border: 1px solid var(--line);
      padding: 22px;
      margin-top: 20px;
    }
    .measurement-title {
      color: var(--text);
      font-size: 24px;
      font-weight: 760;
      line-height: 1.25;
      letter-spacing: 0;
      margin-bottom: 18px;
    }
    .measurement-body {
      display: grid;
      grid-template-columns: 210px minmax(0, 1fr);
      gap: 24px;
      align-items: center;
    }
    .measurement-donut-wrap {
      position: relative;
      width: 184px;
      height: 184px;
      display: grid;
      place-items: center;
    }
    .measurement-donut {
      width: 184px;
      height: 184px;
      display: block;
      overflow: visible;
    }
    .donut-track,
    .donut-segment {
      fill: none;
      stroke-width: 18;
      transform: rotate(-90deg);
      transform-origin: 60px 60px;
    }
    .donut-track { stroke: #171c24; }
    .donut-segment { stroke-linecap: butt; }
    .donut-battery { stroke: var(--info); }
    .donut-ac { stroke: var(--normal); }
    .donut-unknown { stroke: var(--unknown); }
    .donut-center {
      position: absolute;
      inset: 48px;
      border-radius: 50%;
      background: var(--panel);
      display: grid;
      place-items: center;
      align-content: center;
      border: 1px solid var(--line);
    }
    .donut-center strong {
      color: var(--text);
      font-size: 28px;
      line-height: 1.08;
      font-weight: 760;
      font-variant-numeric: tabular-nums;
    }
    .donut-center span {
      color: #aebbc8;
      font-size: 14px;
      font-weight: 680;
      margin-top: 5px;
    }
    .measure-legend {
      display: grid;
      gap: 1px;
      background: var(--line);
      border: 1px solid var(--line);
    }
    .measure-legend-row {
      display: grid;
      grid-template-columns: 12px minmax(120px, 1fr) 92px 52px;
      gap: 12px;
      align-items: center;
      background: var(--panel-2);
      padding: 14px 16px;
    }
    .measure-dot {
      width: 10px;
      height: 10px;
      border-radius: 50%;
      background: var(--unknown);
    }
    .measure-dot-battery { background: var(--info); }
    .measure-dot-ac { background: var(--normal); }
    .measure-dot-unknown { background: var(--unknown); }
    .measure-name {
      color: #d7e0ea;
      font-size: 17px;
      line-height: 1.3;
      font-weight: 720;
    }
    .measure-legend-row strong,
    .measure-legend-row em {
      color: var(--text);
      font-size: 17px;
      line-height: 1.25;
      font-weight: 740;
      font-style: normal;
      text-align: right;
      font-variant-numeric: tabular-nums;
    }
    .measure-legend-row em {
      color: #aebbc8;
      font-weight: 680;
    }
    .measure-legend-row small {
      grid-column: 2 / 5;
      color: var(--muted);
      font-size: 14px;
      line-height: 1.4;
      margin-top: -4px;
    }
    .measure-grid {
      display: grid;
      grid-template-columns: repeat(3, minmax(0, 1fr));
      gap: 1px;
      background: var(--line);
      border: 1px solid var(--line);
    }
    .measure-item {
      background: var(--panel-2);
      padding: 16px;
      min-height: 104px;
    }
    .measure-label {
      color: #aebbc8;
      font-size: 14px;
      font-weight: 700;
    }
    .measure-value {
      color: var(--text);
      font-size: 25px;
      line-height: 1.15;
      font-weight: 700;
      margin-top: 10px;
    }
    .measure-detail {
      color: var(--muted);
      font-size: 15px;
      margin-top: 8px;
      line-height: 1.45;
    }
    .coverage-label {
      color: var(--muted);
      font-size: 13px;
      text-transform: uppercase;
      letter-spacing: .07em;
      margin-bottom: 10px;
    }
    .coverage-value {
      color: var(--text);
      font-size: 24px;
      font-weight: 700;
      line-height: 1.25;
    }
    .coverage-detail {
      color: #aebbc8;
      font-size: 16px;
      line-height: 1.5;
      margin-top: 8px;
    }
    .mode-panel {
      background: var(--panel);
      border: 1px solid var(--line);
      padding: 22px;
      margin-top: 20px;
      box-shadow: var(--shadow);
    }
    .mode-panel-head {
      display: flex;
      justify-content: space-between;
      align-items: flex-start;
      gap: 24px;
      margin-bottom: 18px;
    }
    .mode-panel-title {
      color: var(--text);
      font-size: 24px;
      font-weight: 760;
      line-height: 1.25;
      letter-spacing: 0;
    }
    .mode-panel-description {
      color: #aebbc8;
      font-size: 16px;
      line-height: 1.5;
      margin-top: 7px;
      max-width: 760px;
    }
    .mode-source-legend {
      display: flex;
      flex-wrap: wrap;
      gap: 10px;
      margin-top: 12px;
      color: #aebbc8;
      font-size: 14px;
      font-weight: 650;
    }
    .mode-source-legend > span {
      display: inline-flex;
      align-items: center;
      gap: 6px;
    }
    .source-badge {
      display: inline-flex;
      align-items: center;
      justify-content: center;
      width: 20px;
      height: 20px;
      border: 1px solid currentColor;
      font-size: 11px;
      line-height: 1;
      font-weight: 820;
      letter-spacing: 0;
      flex: 0 0 auto;
    }
    .source-samsung {
      color: #2189ff;
      background: rgba(33, 137, 255, .12);
    }
    .source-windows {
      color: #7cc7ff;
      background: rgba(124, 199, 255, .10);
    }
    .source-tag {
      color: #b7a7ff;
      background: rgba(183, 167, 255, .12);
    }
    .mode-panel-summary {
      color: #d7e0ea;
      border: 1px solid var(--line);
      background: var(--panel-soft);
      padding: 10px 12px;
      font-size: 15px;
      line-height: 1.35;
      font-weight: 650;
      min-width: 220px;
      text-align: right;
    }
    .mode-observed-grid {
      display: grid;
      grid-template-columns: repeat(auto-fit, minmax(250px, 1fr));
      gap: 1px;
      background: var(--line);
      border: 1px solid var(--line);
    }
    .mode-matrix {
      display: grid;
      grid-template-columns: minmax(132px, .6fr) repeat(var(--mode-cols), minmax(190px, 1fr));
      gap: 1px;
      background: var(--line);
      border: 1px solid var(--line);
    }
    .mode-corner,
    .mode-column-head,
    .mode-row-head,
    .mode-card {
      background: var(--panel-2);
      padding: 15px 16px;
    }
    .mode-corner,
    .mode-column-head {
      color: #cbd5e1;
      background: var(--panel-soft);
      font-size: 15px;
      font-weight: 720;
    }
    .mode-row-head {
      color: var(--text);
      font-size: 17px;
      font-weight: 760;
      display: flex;
      align-items: center;
      min-height: 132px;
    }
    .mode-card {
      min-height: 132px;
      position: relative;
    }
    .mode-card-title {
      display: grid;
      gap: 7px;
      margin-bottom: 14px;
    }
    .mode-source-line {
      display: grid;
      grid-template-columns: 20px minmax(0, 1fr);
      align-items: center;
      gap: 8px;
    }
    .mode-card-title strong {
      color: var(--text);
      font-size: 17px;
      line-height: 1.25;
      font-weight: 740;
    }
    .mode-source-line > span:not(.source-badge):not(.control-help) {
      color: #aebbc8;
      font-size: 17px;
      line-height: 1.25;
      font-weight: 740;
    }
    .samsung-control strong { color: #dcecff; }
    .tag-control strong { color: #e3dcff; }
    .windows-control > span:not(.source-badge):not(.control-help) { color: #bdddf4; }
    .mode-card-title .source-samsung { color: #2189ff; }
    .mode-card-title .source-tag { color: #b7a7ff; }
    .mode-card-title .source-windows { color: #7cc7ff; }
    .control-help {
      position: relative;
      display: inline-flex;
      align-items: center;
      justify-content: center;
      width: 20px;
      height: 20px;
      border-radius: 50%;
      border: 1px solid var(--strong-line);
      color: #c9d1d9;
      background: #0b0d10;
      font-size: 12px;
      font-weight: 820;
      cursor: help;
      outline: none;
    }
    .control-help::after {
      content: attr(data-tooltip);
      position: absolute;
      z-index: 10;
      right: 0;
      top: 28px;
      width: min(360px, 72vw);
      padding: 11px 12px;
      border: 1px solid var(--strong-line);
      background: #080a0d;
      color: #d7e0ea;
      font-size: 13px;
      line-height: 1.5;
      font-weight: 560;
      box-shadow: 0 12px 28px rgba(0, 0, 0, .34);
      opacity: 0;
      transform: translateY(-4px);
      pointer-events: none;
      transition: opacity .12s ease, transform .12s ease;
    }
    .control-help:hover::after,
    .control-help:focus::after {
      opacity: 1;
      transform: translateY(0);
    }
    .mode-legend-help {
      width: 18px;
      height: 18px;
      font-size: 11px;
      margin-left: 2px;
    }
    .mode-legend-help::after {
      left: 0;
      right: auto;
    }
    .mode-source-legend > span:last-child .mode-legend-help::after {
      left: auto;
      right: 0;
    }
    .mode-card.missing {
      background: #0e1218;
      color: var(--muted);
    }
    .mode-mobile-label {
      display: none;
      color: #cbd5e1;
      font-size: 15px;
      font-weight: 720;
      margin-bottom: 10px;
    }
    .mode-card-state {
      display: inline-flex;
      align-items: center;
      gap: 8px;
      color: #d7e0ea;
      font-size: 16px;
      line-height: 1.3;
      font-weight: 760;
    }
    .mode-card.normal .mode-card-state { color: var(--normal); }
    .mode-card.elevated .mode-card-state { color: var(--elevated); }
    .mode-card.high .mode-card-state,
    .mode-card.critical .mode-card-state { color: var(--critical); }
    .mode-state-dot {
      position: relative;
      width: 11px;
      height: 11px;
      background: currentColor;
      border-radius: 50%;
      box-shadow: 0 0 0 5px color-mix(in srgb, currentColor 13%, transparent);
      flex: 0 0 auto;
    }
    .mode-state-dot::after {
      content: "";
      position: absolute;
      inset: -7px;
      border: 1px solid currentColor;
      border-radius: 50%;
      opacity: .45;
      animation: modeStatePulse 2.2s ease-out infinite;
    }
    @keyframes modeStatePulse {
      0% { transform: scale(.55); opacity: .5; }
      72% { transform: scale(1.75); opacity: 0; }
      100% { transform: scale(1.75); opacity: 0; }
    }
    .mode-card-main {
      margin-top: 16px;
      display: flex;
      align-items: baseline;
      gap: 8px;
    }
    .mode-card-main strong {
      color: var(--text);
      font-size: 26px;
      line-height: 1.1;
      font-weight: 760;
    }
    .mode-card-main span {
      color: #aebbc8;
      font-size: 15px;
      font-weight: 650;
    }
    .mode-card-lines {
      display: grid;
      gap: 7px;
      margin-top: 13px;
      color: #aebbc8;
      font-size: 15px;
      line-height: 1.35;
    }
    .mode-card-lines div {
      display: flex;
      justify-content: space-between;
      gap: 12px;
    }
    .mode-card-lines b {
      color: #d7e0ea;
      font-weight: 720;
      white-space: nowrap;
    }
    .mode-card-empty {
      color: #8b949e;
      font-size: 15px;
      line-height: 1.45;
      margin-top: 14px;
      max-width: 240px;
    }
    .mode-missing-details {
      margin-top: 12px;
      border: 1px solid var(--line);
      background: var(--panel-2);
    }
    .mode-missing-details summary {
      list-style: none;
      cursor: pointer;
      display: flex;
      justify-content: space-between;
      align-items: center;
      gap: 14px;
      padding: 12px 14px;
      color: #aebbc8;
      font-size: 15px;
      font-weight: 650;
    }
    .mode-missing-details summary::-webkit-details-marker { display: none; }
    .mode-missing-details summary::before {
      content: '+';
      color: var(--muted);
      font-size: 16px;
      line-height: 1;
      margin-right: 2px;
    }
    .mode-missing-details[open] summary::before { content: '-'; }
    .mode-missing-details summary span { margin-right: auto; }
    .mode-missing-details summary strong {
      color: #d7e0ea;
      font-size: 15px;
      font-weight: 720;
    }
    .mode-missing-list {
      display: flex;
      flex-wrap: wrap;
      gap: 8px;
      border-top: 1px solid var(--line);
      padding: 12px 14px 14px;
    }
    .mode-missing-list > span {
      display: inline-flex;
      align-items: center;
      gap: 6px;
      color: #8b949e;
      border: 1px solid var(--line);
      padding: 5px 8px;
      font-size: 13px;
      line-height: 1.25;
      background: #0b0d10;
    }
    .mode-missing-list .source-badge {
      width: 17px;
      height: 17px;
      font-size: 10px;
    }
    .chip-separator {
      width: 1px;
      height: 14px;
      background: var(--line);
      margin: 0 2px;
    }
    .chart-grid { display: grid; grid-template-columns: repeat(2, minmax(0, 1fr)); gap: 18px; }
    .chart-card { padding: 20px; overflow: hidden; }
    .chart-card-wide { grid-column: 1 / -1; }
    .chart-head {
      display: flex;
      align-items: baseline;
      justify-content: space-between;
      gap: 16px;
      margin-bottom: 16px;
    }
    .chart-legend {
      display: flex;
      flex-wrap: wrap;
      gap: 14px;
      margin: -4px 0 12px;
      color: #aebbc8;
      font-size: 15px;
      font-weight: 620;
    }
    .chart-legend span {
      display: inline-flex;
      align-items: center;
      gap: 7px;
    }
    .legend-dot {
      display: inline-block;
      width: 10px;
      height: 10px;
      border-radius: 50%;
      background: var(--unknown);
    }
    .legend-band {
      display: inline-block;
      width: 18px;
      height: 10px;
      background: var(--unknown);
      border: 1px solid rgba(201, 209, 217, .22);
    }
    .legend-line {
      display: inline-block;
      width: 20px;
      height: 0;
      border-top: 2px dashed #58a6ff;
    }
    .legend-dot.normal { background: var(--normal); }
    .legend-dot.elevated { background: var(--elevated); }
    .legend-dot.critical { background: var(--critical); }
    .legend-band.ac { background: rgba(88, 166, 255, .18); }
    .legend-band.expected { background: rgba(139, 148, 158, .18); }
    .chart-stat {
      color: #c9d1d9;
      font-size: 16px;
      font-weight: 620;
      white-space: nowrap;
    }
    .chart { width: 100%; height: auto; display: block; }
    .ac-zone { fill: rgba(88, 166, 255, .09); }
    .zone-label {
      fill: #aebbc8;
      font-size: 15px;
      font-weight: 700;
      text-anchor: middle;
    }
    .expected-zone { fill: rgba(139, 148, 158, .12); }
    .charge-line {
      stroke: #58a6ff;
      stroke-width: 3;
      stroke-linecap: round;
      stroke-dasharray: 6 5;
    }
    .charge-marker {
      fill: #58a6ff;
      stroke: var(--bg);
      stroke-width: 1.5;
    }
    .grid-line { stroke: rgba(139, 148, 158, .18); stroke-width: 1; }
    .zero-line { stroke: rgba(201, 209, 217, .42); stroke-width: 1.2; }
    .axis { stroke: var(--strong-line); stroke-width: 1; }
    .tick, .axis-label, .bar-label, .bar-value { fill: var(--muted); font-size: 16px; }
    .ytick, .bar-value { fill: var(--text); font-weight: 650; }
    .tick.start { text-anchor: start; }
    .tick.end { text-anchor: end; }
    .axis-label { writing-mode: tb; glyph-orientation-vertical: 0; }
    .bar-label { text-anchor: end; }
    .bar-value { font-size: 17px; }
    .empty {
      background: var(--panel-2);
      border: 1px dashed var(--strong-line);
      color: var(--muted);
      border-radius: 0;
      padding: 22px;
      font-size: 16px;
    }
    .table-card { padding: 18px; margin-bottom: 18px; }
    .table-details { padding: 0; }
    .table-summary {
      display: flex;
      align-items: center;
      justify-content: space-between;
      gap: 18px;
      cursor: pointer;
      list-style: none;
      padding: 18px 20px;
      border-bottom: 1px solid transparent;
    }
    .table-summary::-webkit-details-marker { display: none; }
    .table-summary::after {
      content: "열기";
      color: #c9d1d9;
      border: 1px solid var(--strong-line);
      padding: 5px 10px;
      font-size: 14px;
      font-weight: 700;
      white-space: nowrap;
    }
    .table-details[open] .table-summary { border-bottom-color: var(--line); }
    .table-details[open] .table-summary::after { content: "접기"; }
    .table-summary strong {
      display: block;
      color: var(--text);
      font-size: 19px;
      line-height: 1.3;
      font-weight: 700;
    }
    .table-subtitle {
      color: var(--muted);
      font-size: 15px;
      margin-top: 6px;
      line-height: 1.45;
    }
    .table-details .table-wrap { padding: 0 18px 18px; }
    .table-wrap { overflow-x: auto; }
    .time-detail summary {
      cursor: pointer;
      color: #d7e0ea;
      font-weight: 700;
      list-style: none;
      display: inline-flex;
      align-items: center;
      gap: 6px;
    }
    .time-detail summary::-webkit-details-marker { display: none; }
    .time-detail summary::after {
      content: "";
      width: 6px;
      height: 6px;
      border-right: 1px solid var(--muted);
      border-bottom: 1px solid var(--muted);
      transform: rotate(45deg);
      margin-top: -3px;
    }
    .time-detail[open] summary::after {
      transform: rotate(225deg);
      margin-top: 3px;
    }
    .time-detail div {
      margin-top: 8px;
      color: var(--muted);
      font-size: 14px;
      line-height: 1.45;
    }
    .time-detail span {
      display: block;
      white-space: nowrap;
    }
    table { width: 100%; border-collapse: collapse; font-size: 15px; }
    th, td { text-align: left; padding: 11px 12px; border-bottom: 1px solid var(--line); vertical-align: top; }
    th { color: #cbd5e1; background: var(--panel-soft); font-weight: 650; white-space: nowrap; }
    td { color: #d7e0ea; }
    tr:hover td { background: rgba(148, 163, 184, 0.06); }
    footer {
      color: var(--muted);
      border-top: 1px solid var(--line);
      padding-top: 16px;
      margin-top: 24px;
      font-size: 14px;
    }
    @media (max-width: 900px) {
      main { width: min(100% - 28px, 1180px); }
      .header-top { display: block; }
      .header-device { justify-content: flex-start; margin-top: 18px; min-width: 0; }
      .language-toggle { top: 18px; right: 0; }
      .model-block { max-width: none; margin-top: 18px; }
      .diagnosis { grid-template-columns: 1fr; }
      .fact-row { grid-template-columns: 140px minmax(160px, 220px) minmax(0, 1fr); }
      .fact-row.process-fact { grid-template-columns: 140px minmax(280px, 520px) minmax(0, 1fr); }
      .metrics { grid-template-columns: repeat(2, minmax(0, 1fr)); }
      .mode-panel-head { display: block; }
      .mode-panel-summary { text-align: left; margin-top: 14px; min-width: 0; }
      .mode-matrix { grid-template-columns: 1fr; gap: 10px; background: transparent; border: 0; }
      .mode-corner, .mode-column-head { display: none; }
      .mode-row-head { min-height: auto; border: 1px solid var(--line); background: var(--panel-soft); }
      .mode-card { border: 1px solid var(--line); }
      .mode-mobile-label { display: block; }
      .measurement-body { grid-template-columns: 1fr; }
      .measurement-donut-wrap { margin: 0 auto; }
      .measure-grid { grid-template-columns: 1fr; }
      .chart-grid { grid-template-columns: 1fr; }
      .chart-head { display: block; }
      .chart-stat { margin-top: 6px; white-space: normal; }
    }
    @media (max-width: 520px) {
      .metrics { grid-template-columns: 1fr; }
      .model-item { grid-template-columns: 1fr; gap: 5px; }
      .fact-row { grid-template-columns: 1fr; gap: 6px; }
      .fact-row.process-fact { grid-template-columns: 1fr; }
      .process-fact .process-share-list { grid-column: auto; max-width: none; }
      .process-share-row { grid-template-columns: minmax(90px, 1fr) 48px 74px; }
      .measurement-panel { padding: 18px; }
      .measurement-title { font-size: 22px; }
      .measurement-donut-wrap,
      .measurement-donut { width: 164px; height: 164px; }
      .donut-center { inset: 43px; }
      .donut-center strong { font-size: 25px; }
      .measure-legend-row { grid-template-columns: 12px minmax(0, 1fr) 74px 46px; gap: 9px; padding: 13px; }
      .measure-legend-row small { grid-column: 2 / 5; }
      .verdict-signal { grid-template-columns: 1fr; gap: 18px; }
      .signal-dot { margin-left: 2px; }
      h1 { font-size: 27px; }
      .period-value { font-size: 20px; }
      .duration-inline { display: block; margin-top: 4px; font-size: 16px; }
      .verdict-value { font-size: 34px; }
      .metric-value { font-size: 25px; }
    }
    @media print {
      :root {
        --bg: #fff;
        --panel: #fff;
        --panel-2: #fff;
        --panel-soft: #f1f5f9;
        --text: #0f172a;
        --muted: #475569;
        --line: #cbd5e1;
        --strong-line: #94a3b8;
      }
      body { background: #fff; }
      main { width: 100%; padding: 0; }
      .metric, .chart-card, .table-card, .mode-panel { box-shadow: none; break-inside: avoid; }
      .chart-grid { grid-template-columns: 1fr; }
    }
  </style>
  <style>
    :root {
      color-scheme: light;
      --bg: #16130f;
      --paper: #f3eddf;
      --paper-raised: #f8f2e6;
      --paper-muted: #e8dfce;
      --panel: transparent;
      --panel-2: #f8f2e6;
      --panel-soft: #e8dfce;
      --text: #181715;
      --muted: #685f55;
      --line: #d1c5b4;
      --strong-line: #1c1a17;
      --normal: #18713b;
      --info: #1d5f8f;
      --elevated: #a56000;
      --critical: #b3261e;
      --unknown: #6f6b64;
      --shadow: none;
    }

    body {
      background: var(--bg);
      color: var(--text);
      font-family: "Malgun Gothic", "Segoe UI Variable", "Segoe UI", Arial, sans-serif;
      font-size: 16px;
      line-height: 1.56;
    }

    main {
      width: min(1320px, calc(100% - 48px));
      margin: 34px auto;
      padding: 88px min(64px, 5vw) 72px;
      background: var(--paper);
      color: var(--text);
      border: 1px solid #2c271f;
    }

    .language-toggle {
      top: 22px;
      right: min(64px, 5vw);
      border-color: #2c271f;
      background: #171717;
      color: #f8f2e6;
      box-shadow: 0 16px 36px rgba(22, 19, 15, .18);
    }

    .language-toggle:hover,
    .language-toggle:focus-visible {
      border-color: #171717;
      background: #2a2620;
    }

    .lang-dot {
      background: #f8f2e6;
    }

    .lang-current {
      color: #f8f2e6;
    }

    .lang-next {
      color: #bdb3a5;
    }

    header {
      padding: 0 0 28px;
      border-bottom: 3px solid var(--strong-line);
      margin-bottom: 34px;
    }

    .header-top {
      align-items: flex-start;
      gap: 42px;
    }

    .report-kicker {
      color: #5e574f;
      font-size: 13px;
      font-weight: 800;
      letter-spacing: .12em;
      text-transform: uppercase;
      margin-bottom: 14px;
    }

    h1 {
      color: var(--text);
      font-size: clamp(45px, 6.2vw, 82px);
      line-height: .94;
      font-weight: 860;
      letter-spacing: 0;
    }

    h2 {
      margin: 50px 0 16px;
      padding-top: 16px;
      border-top: 2px solid var(--strong-line);
      color: var(--text);
      font-size: 22px;
      line-height: 1.2;
      font-weight: 830;
      text-transform: none;
      letter-spacing: 0;
    }

    h3 {
      color: var(--text);
      font-size: 22px;
      font-weight: 800;
    }

    .header-label {
      color: #5e574f;
      font-size: 13px;
      font-weight: 800;
      letter-spacing: .09em;
    }

    .period-block {
      display: grid;
      grid-template-columns: 128px minmax(0, 1fr);
      gap: 18px;
      align-items: baseline;
      margin-top: 30px;
      padding-top: 18px;
      border-top: 1px solid var(--line);
    }

    .period-value {
      color: var(--text);
      font-size: 22px;
      font-weight: 780;
    }

    .duration-inline {
      color: #6f675d;
      font-size: 18px;
      font-weight: 700;
    }

    .model-block {
      min-width: min(520px, 100%);
      max-width: 560px;
      display: grid;
      gap: 0;
      background: transparent;
      border: 0;
    }

    .model-item {
      grid-template-columns: 104px minmax(0, 1fr);
      background: transparent;
      padding: 12px 0;
      border-bottom: 1px solid var(--line);
    }

    .model-item:first-child {
      border-top: 1px solid var(--line);
    }

    .model-item-primary {
      background: transparent;
    }

    .model-item-label {
      color: #6f675d;
      font-size: 14px;
      font-weight: 780;
    }

    .model-item-value {
      color: var(--text);
      font-size: 19px;
      font-weight: 790;
    }

    .model-item-detail {
      color: #423d37;
      font-size: 16px;
      font-weight: 680;
    }

    .diagnosis {
      grid-template-columns: minmax(310px, .88fr) minmax(0, 1.45fr);
      gap: 0;
      background: transparent;
      border: 0;
      border-top: 3px solid var(--strong-line);
      border-bottom: 1px solid var(--strong-line);
      margin-bottom: 34px;
    }

    .verdict {
      background: transparent;
      min-height: 250px;
      padding: 30px 34px 30px 0;
      border-right: 1px solid var(--strong-line);
    }

    .verdict-signal {
      grid-template-columns: 52px minmax(0, 1fr);
      gap: 22px;
      align-items: start;
    }

    .signal-dot {
      width: 32px;
      height: 32px;
      margin-top: 10px;
      border: 2px solid rgba(24, 23, 21, .35);
      box-shadow: none;
    }

    .verdict-title {
      color: #625a51;
      font-size: 15px;
      font-weight: 850;
      letter-spacing: .08em;
      text-transform: uppercase;
    }

    .verdict-value {
      color: var(--text);
      margin-top: 18px;
      font-size: clamp(42px, 4.9vw, 68px);
      line-height: .98;
      font-weight: 870;
      letter-spacing: 0;
    }

    .verdict.normal .verdict-value { color: var(--normal); }
    .verdict.elevated .verdict-value { color: var(--elevated); }
    .verdict.high .verdict-value,
    .verdict.critical .verdict-value { color: var(--critical); }

    .verdict-detail {
      color: #38332d;
      margin-top: 20px;
      font-size: 19px;
      line-height: 1.58;
      max-width: 560px;
    }

    .verdict-runtime {
      margin-top: 28px;
      padding-top: 22px;
      border-top: 1px solid var(--strong-line);
      max-width: 560px;
    }

    .verdict-runtime-label {
      color: #625a51;
      font-size: 14px;
      font-weight: 850;
      letter-spacing: .08em;
      text-transform: uppercase;
    }

    .verdict-runtime-value {
      color: var(--text);
      margin-top: 10px;
      font-size: clamp(30px, 3.3vw, 44px);
      line-height: 1.04;
      font-weight: 850;
      letter-spacing: 0;
    }

    .verdict.normal .verdict-runtime-value { color: var(--normal); }
    .verdict.elevated .verdict-runtime-value { color: var(--elevated); }
    .verdict.high .verdict-runtime-value,
    .verdict.critical .verdict-runtime-value { color: var(--critical); }

    .verdict-runtime-detail {
      color: #4b453e;
      margin-top: 9px;
      font-size: 16px;
      line-height: 1.48;
      font-weight: 610;
    }

    .fact-grid {
      background: transparent;
    }

    .fact-row {
      grid-template-columns: 148px minmax(160px, 230px) minmax(0, 1fr);
      gap: 20px;
      padding: 18px 0 18px 28px;
      border-bottom: 1px solid var(--line);
    }

    .fact-row:last-child {
      border-bottom: 0;
    }

    .fact-key {
      color: #332f2a;
      font-size: 17px;
      font-weight: 820;
    }

    .fact-value {
      color: var(--text);
      font-size: 22px;
      font-weight: 830;
    }

    .fact-row.normal .fact-value { color: var(--normal); }
    .fact-row.info .fact-value { color: var(--info); }
    .fact-row.elevated .fact-value { color: var(--elevated); }
    .fact-row.high .fact-value,
    .fact-row.critical .fact-value { color: var(--critical); }

    .fact-detail {
      color: #625a51;
      font-size: 16px;
      line-height: 1.52;
    }

    .fact-help,
    .process-help,
    .control-help {
      background: transparent;
      border-color: #8d8071;
      color: #4f473f;
    }

    .fact-help::after,
    .process-help::after,
    .control-help::after {
      background: #17130f;
      border-color: #17130f;
      color: #f5efe3;
      box-shadow: none;
    }

    .process-share-row {
      grid-template-columns: minmax(130px, 1fr) 48px 96px;
    }

    .process-name {
      color: var(--text);
      font-size: 16px;
      font-weight: 760;
    }

    .process-percent {
      color: var(--info);
      font-weight: 850;
    }

    .process-bar {
      height: 6px;
      background: #ded3c2;
      border: 0;
    }

    .process-bar i {
      background: var(--info);
    }

    .metrics {
      grid-template-columns: repeat(7, minmax(0, 1fr));
      gap: 0;
      background: transparent;
      border: 0;
      border-top: 1px solid var(--strong-line);
      border-bottom: 1px solid var(--strong-line);
      margin-bottom: 36px;
    }

    .metric {
      background: transparent;
      border: 0;
      border-right: 1px solid var(--line);
      min-height: 118px;
      padding: 17px 16px;
    }

    .metric:last-child {
      border-right: 0;
    }

    .metric-label {
      color: #625a51;
      font-size: 13px;
      font-weight: 820;
    }

    .metric-value {
      color: var(--text);
      font-size: 30px;
      font-weight: 850;
      margin-top: 13px;
      letter-spacing: 0;
    }

    .metric-sub {
      color: #6f675d;
      font-size: 14px;
      line-height: 1.4;
    }

    .measurement-panel,
    .mode-panel,
    .chart-card,
    .table-card {
      background: transparent;
      border: 0;
      border-top: 2px solid var(--strong-line);
      border-radius: 0;
      box-shadow: none;
    }

    .measurement-panel,
    .mode-panel {
      padding: 22px 0 28px;
      margin-top: 38px;
    }

    .measurement-title,
    .mode-panel-title {
      color: var(--text);
      font-size: 25px;
      font-weight: 850;
    }

    .measurement-description {
      color: #625a51;
      font-size: 16px;
      line-height: 1.5;
      margin: -6px 0 18px;
      max-width: 780px;
    }

    .measurement-body {
      grid-template-columns: 210px minmax(0, 1fr);
      gap: 34px;
    }

    .donut-track { stroke: #ded3c2; }
    .donut-battery { stroke: var(--info); }
    .donut-ac { stroke: var(--normal); }
    .donut-unknown { stroke: var(--unknown); }

    .donut-center {
      background: var(--paper);
      border: 1px solid var(--line);
    }

    .donut-center strong {
      color: var(--text);
    }

    .donut-center span,
    .measure-legend-row em,
    .measure-legend-row small,
    .mode-panel-description,
    .mode-source-legend,
    .mode-card-lines,
    .mode-card-main span,
    .mode-card-empty {
      color: #625a51;
    }

    .measure-legend {
      background: transparent;
      border: 0;
      border-top: 1px solid var(--line);
    }

    .measure-legend-row {
      background: transparent;
      border-bottom: 1px solid var(--line);
      padding: 14px 0;
    }

    .measure-name,
    .measure-legend-row strong {
      color: var(--text);
    }

    .mode-panel-head {
      border-bottom: 1px solid var(--line);
      padding-bottom: 18px;
      margin-bottom: 0;
    }

    .mode-panel-summary {
      background: transparent;
      border: 0;
      color: #332f2a;
      font-size: 16px;
      font-weight: 780;
      padding: 0;
    }

    .source-badge {
      background: transparent;
      border-radius: 50%;
    }

    .source-samsung { color: #1d5f8f; }
    .source-windows { color: #305f72; }
    .source-tag { color: #6b4ea2; }

    .mode-observed-grid,
    .mode-matrix {
      background: var(--line);
      border: 0;
      border-bottom: 1px solid var(--line);
    }

    .mode-corner,
    .mode-column-head,
    .mode-row-head,
    .mode-card {
      background: var(--paper-raised);
      color: var(--text);
      border: 0;
    }

    .mode-corner,
    .mode-column-head {
      background: var(--paper-muted);
      color: #332f2a;
    }

    .mode-row-head {
      background: var(--paper-muted);
      color: var(--text);
    }

    .mode-card.observed,
    .mode-card.normal,
    .mode-card.elevated,
    .mode-card.high,
    .mode-card.critical {
      box-shadow: none;
    }

    .mode-card-title strong,
    .mode-card-main strong,
    .mode-card-lines b {
      color: var(--text);
    }

    .mode-source-line > span:not(.source-badge):not(.control-help),
    .windows-control > span:not(.source-badge):not(.control-help) {
      color: #423d37;
    }

    .mode-state-dot {
      box-shadow: none;
    }

    .mode-missing-details {
      background: transparent;
      border: 0;
      border-top: 1px solid var(--line);
    }

    .mode-missing-details summary {
      color: #625a51;
      padding: 13px 0;
    }

    .mode-missing-details summary strong {
      color: var(--text);
    }

    .mode-missing-list {
      border-top: 1px solid var(--line);
      padding: 12px 0 0;
    }

    .mode-missing-list > span {
      background: transparent;
      color: #6f675d;
      border: 1px solid var(--line);
    }

    .chart-grid {
      gap: 34px 28px;
    }

    .chart-card {
      padding: 22px 0 26px;
      overflow: visible;
    }

    .chart-head {
      margin-bottom: 18px;
    }

    .chart-stat {
      color: #5b534a;
      font-size: 15px;
      font-weight: 700;
    }

    .chart-legend {
      color: #5b534a;
      font-size: 14px;
      margin: -4px 0 14px;
    }

    .legend-band.expected { background: rgba(110, 98, 85, .18); border-color: rgba(110, 98, 85, .32); }
    .legend-band.ac { background: rgba(29, 95, 143, .14); border-color: rgba(29, 95, 143, .28); }
    .legend-dot.normal { background: var(--normal); }
    .legend-dot.elevated { background: var(--elevated); }
    .legend-dot.critical { background: var(--critical); }

    .chart {
      background: transparent;
    }

    .ac-zone { fill: rgba(29, 95, 143, .10); }
    .expected-zone { fill: rgba(110, 98, 85, .14); }
    .charge-line { stroke: var(--info); }
    .charge-marker {
      fill: var(--info);
      stroke: var(--paper);
    }
    .grid-line { stroke: rgba(24, 23, 21, .16); }
    .zero-line { stroke: rgba(24, 23, 21, .42); }
    .axis { stroke: rgba(24, 23, 21, .72); }
    .tick,
    .axis-label,
    .bar-label,
    .bar-value {
      fill: #5b534a;
      font-size: 16px;
    }
    .ytick,
    .bar-value {
      fill: var(--text);
      font-weight: 760;
    }
    .zone-label {
      fill: #5b534a;
      font-size: 14px;
    }
    .bar-label {
      fill: #332f2a;
      font-weight: 720;
    }

    .empty {
      background: transparent;
      border: 1px dashed #a99c8a;
      color: #625a51;
    }

    .table-card {
      padding: 0;
      margin-bottom: 0;
      border-top: 1px solid var(--line);
    }

    .table-summary {
      padding: 18px 0;
      border-bottom: 1px solid transparent;
    }

    .table-summary::after {
      content: "펼치기";
      color: #4f473f;
      border: 0;
      padding: 0;
      font-size: 14px;
      font-weight: 800;
      text-decoration: underline;
      text-underline-offset: 4px;
    }

    .table-details[open] .table-summary {
      border-bottom-color: var(--line);
    }

    .table-details[open] .table-summary::after {
      content: "접기";
    }

    .table-summary strong {
      color: var(--text);
      font-size: 20px;
      font-weight: 830;
    }

    .table-subtitle {
      color: #625a51;
      font-size: 15px;
    }

    .table-details .table-wrap {
      padding: 0 0 20px;
    }

    table {
      font-size: 15px;
    }

    th,
    td {
      border-bottom: 1px solid var(--line);
      padding: 12px 12px;
    }

    th {
      background: var(--paper-muted);
      color: #332f2a;
      font-weight: 820;
    }

    td {
      color: #332f2a;
    }

    tr:hover td {
      background: rgba(29, 95, 143, .055);
    }

    .time-detail summary {
      color: #332f2a;
      font-weight: 800;
    }

    .time-detail div {
      color: #625a51;
    }

    footer {
      color: #625a51;
      border-top: 2px solid var(--strong-line);
      margin-top: 42px;
      padding-top: 16px;
    }

    @media (max-width: 1000px) {
      main {
        width: min(100% - 28px, 1320px);
        padding: 86px min(30px, 5vw) 52px;
      }
      .language-toggle {
        top: 18px;
        right: min(30px, 5vw);
      }
      .metrics {
        grid-template-columns: repeat(2, minmax(0, 1fr));
      }
      .metric {
        border-bottom: 1px solid var(--line);
      }
      .fact-row,
      .fact-row.process-fact {
        padding-left: 0;
      }
    }

    @media (max-width: 720px) {
      main {
        width: 100%;
        margin: 0;
        border: 0;
      }
      .period-block {
        grid-template-columns: 1fr;
        gap: 8px;
      }
      .diagnosis {
        grid-template-columns: 1fr;
      }
      .verdict {
        border-right: 0;
        border-bottom: 1px solid var(--strong-line);
        padding-right: 0;
      }
      .fact-row,
      .fact-row.process-fact {
        grid-template-columns: 1fr;
      }
      .metrics {
        grid-template-columns: 1fr;
      }
      .metric {
        border-right: 0;
      }
    }

    html {
      background: #e7e1d6;
    }

    *,
    *::before,
    *::after {
      min-width: 0;
    }

    body {
      background: #e7e1d6;
      color: #141414;
      overflow-x: hidden;
      word-break: keep-all;
      overflow-wrap: anywhere;
      font-family: "SamsungOneKorean", "SamsungOneKoreanOTF", "Malgun Gothic", "Segoe UI Variable Text", "Segoe UI Variable", "Segoe UI", Arial, sans-serif;
    }

    main {
      width: min(1360px, calc(100% - 32px));
      background: #f8f5ed;
      border-color: #292622;
    }

    :root {
      --bg: #e7e1d6;
      --paper: #f8f5ed;
      --paper-raised: #fcfaf5;
      --paper-muted: #ebe5d9;
      --text: #141414;
      --muted: #5d6266;
      --line: #d7d0c4;
      --strong-line: #171717;
      --normal: #0b7a4b;
      --info: #1f5f88;
      --elevated: #b36800;
      --critical: #b42318;
      --unknown: #6f7377;
    }

    h1 {
      max-width: 780px;
      font-size: clamp(38px, 5.2vw, 72px);
      line-height: .97;
      letter-spacing: 0;
    }

    h2 {
      margin-top: 54px;
      color: #141414;
      font-size: clamp(22px, 2.2vw, 30px);
      line-height: 1.18;
    }

    h3,
    .measurement-title,
    .mode-panel-title {
      font-size: clamp(21px, 1.7vw, 26px);
      line-height: 1.24;
    }

    .header-top {
      display: grid;
      grid-template-columns: minmax(0, 1fr) minmax(300px, 520px);
      align-items: start;
    }

    .report-kicker,
    .header-label {
      color: #616263;
    }

    .period-value,
    .model-item-value,
    .model-item-detail,
    .verdict-value,
    .fact-value,
    .metric-value,
    .table-summary strong {
      overflow-wrap: anywhere;
    }

    .period-value {
      font-size: clamp(20px, 2vw, 26px);
    }

    .model-item {
      grid-template-columns: 112px minmax(0, 1fr);
    }

    .diagnosis {
      grid-template-columns: minmax(320px, .82fr) minmax(0, 1.58fr);
    }

    .verdict {
      padding-right: 38px;
    }

    .verdict-value {
      font-size: clamp(42px, 4.3vw, 62px);
    }

    .verdict-detail {
      color: #3f3f3f;
      font-size: clamp(17px, 1.35vw, 20px);
    }

    .fact-row {
      grid-template-columns: minmax(124px, 148px) minmax(120px, 220px) minmax(0, 1fr);
    }

    .fact-key,
    .fact-value {
      color: #171717;
    }

    .fact-detail {
      color: #595f63;
    }

    .process-share-row {
      grid-template-columns: minmax(0, 1fr) 54px minmax(72px, 96px);
    }

    .metrics {
      grid-template-columns: repeat(auto-fit, minmax(158px, 1fr));
      margin-top: 8px;
    }

    .metric {
      min-height: 116px;
      border-bottom: 1px solid var(--line);
    }

    .metric-label,
    .metric-sub,
    .chart-stat,
    .chart-legend,
    .table-subtitle,
    .measurement-description {
      color: #5d6266;
    }

    .metric-value {
      font-size: clamp(25px, 2.15vw, 34px);
      line-height: 1.12;
    }

    .measurement-panel,
    .mode-panel,
    .chart-card,
    .table-card {
      border-top-color: #171717;
    }

    .chart-card {
      overflow-x: auto;
      scrollbar-gutter: stable;
    }

    .chart {
      min-width: 760px;
    }

    .chart-card-wide .chart {
      min-width: 920px;
    }

    .tick,
    .axis-label,
    .bar-label,
    .bar-value,
    .zone-label {
      font-family: "SamsungOneKorean", "SamsungOneKoreanOTF", "Malgun Gothic", "Segoe UI Variable Text", "Segoe UI", Arial, sans-serif;
    }

    .bar-label {
      font-size: 15px;
    }

    table {
      border-collapse: separate;
      border-spacing: 0;
      table-layout: auto;
    }

    th {
      background: #ebe5d9;
      border-top: 1px solid #171717;
      border-bottom: 2px solid #171717;
      color: #171717;
      font-size: 14px;
      line-height: 1.35;
    }

    td {
      color: #272727;
      line-height: 1.48;
    }

    tbody tr:nth-child(even) td {
      background: rgba(255, 255, 255, .38);
    }

    tr:hover td {
      background: rgba(31, 95, 136, .07);
    }

    .table-summary {
      align-items: flex-start;
    }

    .table-summary strong {
      font-size: clamp(19px, 1.55vw, 23px);
    }

    .table-summary::after {
      color: #171717;
    }

    @media (max-width: 1180px) {
      main {
        width: min(100% - 22px, 1360px);
        padding: 86px min(34px, 4vw) 56px;
      }
      .language-toggle {
        top: 18px;
        right: min(34px, 4vw);
      }

      .header-top,
      .diagnosis {
        grid-template-columns: 1fr;
      }

      .model-block {
        max-width: none;
        margin-top: 22px;
      }

      .verdict {
        border-right: 0;
        border-bottom: 1px solid var(--strong-line);
        padding-right: 0;
      }

      .fact-row,
      .fact-row.process-fact {
        padding-left: 0;
      }
    }

    @media (max-width: 780px) {
      main {
        width: 100%;
        margin: 0;
        padding: 82px 18px 46px;
        border: 0;
      }
      .language-toggle {
        top: 18px;
        right: 18px;
      }

      header {
        margin-bottom: 26px;
      }

      .period-block,
      .model-item,
      .fact-row,
      .fact-row.process-fact,
      .measurement-body {
        grid-template-columns: 1fr;
      }

      .verdict {
        min-height: auto;
        padding: 24px 0;
      }

      .verdict-signal {
        grid-template-columns: 42px minmax(0, 1fr);
        gap: 14px;
      }

      .signal-dot {
        width: 26px;
        height: 26px;
      }

      .fact-row {
        gap: 7px;
        padding: 15px 0;
      }

      .metrics {
        grid-template-columns: 1fr;
      }

      .metric {
        min-height: auto;
        border-right: 0;
        padding: 16px 0;
      }

      .chart-card {
        padding-bottom: 22px;
      }

      .chart-head {
        display: block;
      }

      .chart-stat {
        margin-top: 7px;
        white-space: normal;
      }

      .chart {
        min-width: 700px;
      }

      .chart-card-wide .chart {
        min-width: 820px;
      }

      .table-wrap {
        overflow: visible;
        padding: 0 0 18px !important;
      }

      table,
      thead,
      tbody,
      tr,
      td {
        display: block;
        width: 100%;
      }

      thead {
        display: none;
      }

      tr {
        padding: 13px 0;
        border-bottom: 2px solid var(--line);
      }

      tbody tr:nth-child(even) td,
      tr:hover td {
        background: transparent;
      }

      td {
        display: grid;
        grid-template-columns: minmax(96px, 34%) minmax(0, 1fr);
        gap: 12px;
        padding: 9px 0;
        border-bottom: 1px solid rgba(23, 23, 23, .08);
      }

      td::before {
        content: attr(data-label);
        color: #66645f;
        font-size: 13px;
        line-height: 1.45;
        font-weight: 820;
      }

      td:last-child {
        border-bottom: 0;
      }
    }

    @media (max-width: 460px) {
      main {
        padding-left: 15px;
        padding-right: 15px;
      }

      h1 {
        font-size: 34px;
      }

      .verdict-signal {
        grid-template-columns: 1fr;
      }

      .signal-dot {
        margin-left: 0;
      }

      .process-share-row {
        grid-template-columns: minmax(0, 1fr) 48px;
      }

      .process-bar {
        grid-column: 1 / 3;
      }

      td {
        grid-template-columns: 1fr;
        gap: 4px;
      }
    }

    h2 {
      border-top: 0;
      padding-top: 0;
      margin: 54px 0 18px;
    }

    h2::before {
      content: "";
      display: block;
      width: 54px;
      height: 3px;
      background: #171717;
      margin-bottom: 14px;
    }

    .measurement-panel,
    .mode-panel {
      border-top: 1px solid var(--strong-line);
    }

    .chart-card {
      border-top: 0;
      border-bottom: 1px solid var(--line);
      padding-top: 0;
    }

    .chart-grid .chart-card:nth-last-child(-n+2) {
      border-bottom: 0;
    }

    .chart-card-wide {
      border-bottom: 1px solid var(--strong-line);
      padding-bottom: 30px;
    }

    .table-card {
      border-top: 0;
      border-bottom: 1px solid var(--line);
    }

    .table-card:last-of-type {
      border-bottom: 0;
    }

    .table-summary {
      border-bottom: 0;
    }

    .table-details[open] .table-summary {
      border-bottom-color: var(--line);
    }

    @media (max-width: 780px) {
      h2 {
        margin-top: 42px;
      }

      .chart-grid .chart-card:nth-last-child(-n+2) {
        border-bottom: 1px solid var(--line);
      }

      .chart-grid .chart-card:last-child {
        border-bottom: 0;
      }
    }

    body {
      color: #161616;
      font-size: 16px;
      line-height: 1.6;
      font-family: "SamsungOneKorean", "SamsungOneKoreanOTF", "Segoe UI Variable Text", "Segoe UI Variable", "Segoe UI", "Malgun Gothic", Arial, sans-serif;
      font-weight: 400;
    }

    main {
      padding-top: clamp(36px, 4.6vw, 60px);
    }

    header {
      padding-bottom: 30px;
      margin-bottom: 40px;
      border-bottom: 1px solid #171717;
    }

    .header-top {
      grid-template-columns: minmax(0, 1fr) minmax(280px, 500px);
      gap: clamp(28px, 5vw, 68px);
    }

    .report-kicker {
      margin-bottom: 12px;
      color: #6f6b64;
      font-size: 12px;
      font-weight: 760;
      letter-spacing: .11em;
    }

    h1 {
      max-width: 740px;
      font-size: clamp(38px, 5vw, 66px);
      line-height: 1.01;
      font-weight: 760;
    }

    .model-block {
      min-width: 0;
      max-width: 500px;
      gap: 12px;
      align-self: start;
      background: transparent;
      border: 0;
      padding-top: 4px;
    }

    .model-item,
    .model-item:first-child {
      display: grid;
      grid-template-columns: 88px minmax(0, 1fr);
      gap: 16px;
      align-items: start;
      padding: 0;
      margin: 0;
      background: transparent;
      border: 0;
    }

    .model-item + .model-item {
      margin-top: 12px;
    }

    .model-item-label,
    .header-label {
      color: #6f6b64;
      font-size: 12px;
      line-height: 1.35;
      font-weight: 760;
      letter-spacing: .02em;
    }

    .model-item-value {
      color: #171717;
      font-size: 17px;
      line-height: 1.38;
      font-weight: 720;
    }

    .model-item-detail {
      color: #46423d;
      font-size: 15px;
      line-height: 1.42;
      font-weight: 600;
    }

    .model-block-inline {
      max-width: 620px;
    }

    .model-block-inline .model-item {
      grid-template-columns: 88px minmax(0, 1fr);
    }

    .model-inline-values {
      display: flex;
      align-items: baseline;
      flex-wrap: wrap;
      gap: 8px 14px;
      min-width: 0;
    }

    .model-inline-values .model-item-detail::before {
      content: "세부 모델";
      color: #6f6b64;
      font-size: 12px;
      font-weight: 760;
      margin-right: 6px;
    }

    html[lang="en"] .table-summary::after {
      content: "Expand";
    }

    html[lang="en"] .table-details[open] .table-summary::after {
      content: "Collapse";
    }

    html[lang="en"] .model-inline-values .model-item-detail::before {
      content: "Detailed model";
    }

    .period-block {
      grid-template-columns: 88px minmax(0, 1fr);
      gap: 16px;
      align-items: start;
      margin-top: 30px;
      padding-top: 0;
      border-top: 0;
    }

    .period-value {
      color: #171717;
      display: flex;
      align-items: baseline;
      flex-wrap: wrap;
      gap: 6px 10px;
      font-size: clamp(18px, 1.55vw, 21px);
      line-height: 1.42;
      font-weight: 720;
    }

    .duration-inline {
      color: #6f6b64;
      display: inline;
      margin: 0;
      font-size: 16px;
      font-weight: 600;
    }

    .diagnosis {
      border-top: 0;
      border-bottom: 1px solid #171717;
      margin-bottom: 34px;
    }

    .verdict-title {
      color: #171717;
      font-size: 17px;
      line-height: 1.2;
      font-weight: 780;
      letter-spacing: 0;
      text-transform: none;
    }

    .verdict-value {
      font-size: clamp(40px, 4.1vw, 58px);
      font-weight: 780;
      line-height: 1.02;
    }

    .verdict-detail {
      color: #45413c;
      font-size: clamp(17px, 1.25vw, 19px);
      line-height: 1.6;
    }

    .fact-key {
      font-size: 16px;
      font-weight: 760;
    }

    .fact-value {
      font-size: 20px;
      font-weight: 760;
      line-height: 1.34;
    }

    .fact-detail {
      font-size: 15px;
      color: #5f5b55;
    }

    .metric-label {
      font-size: 12px;
      font-weight: 760;
      color: #6f6b64;
    }

    .metric-value {
      font-size: clamp(24px, 1.9vw, 30px);
      font-weight: 760;
    }

    .metric-sub {
      color: #6f6b64;
      font-size: 13px;
    }

    h2::before {
      width: 44px;
      height: 2px;
      margin-bottom: 13px;
    }

    h2,
    h3,
    .measurement-title,
    .mode-panel-title,
    .table-summary strong {
      font-weight: 760;
    }

    th {
      background: transparent;
      border-top: 0;
      border-bottom: 1px solid #171717;
      color: #5b5751;
      font-size: 13px;
      line-height: 1.35;
      font-weight: 760;
      padding: 10px 12px;
    }

    td {
      color: #262421;
      font-size: 15px;
      line-height: 1.52;
      padding: 13px 12px;
      border-bottom: 1px solid #ddd6ca;
    }

    .table-summary strong {
      font-size: clamp(19px, 1.45vw, 22px);
      line-height: 1.3;
    }

    .table-summary::after {
      font-weight: 720;
      text-decoration-thickness: 1px;
    }

    @media (max-width: 1180px) {
      .header-top {
        grid-template-columns: 1fr;
        gap: 24px;
      }

      .model-block {
        max-width: none;
        margin-top: 0;
        padding-top: 0;
      }
    }

    @media (max-width: 780px) {
      header {
        padding-bottom: 26px;
        margin-bottom: 30px;
      }

      .report-kicker {
        font-size: 11px;
        margin-bottom: 10px;
      }

      h1 {
        font-size: clamp(32px, 10vw, 40px);
        line-height: 1.04;
      }

      .model-item,
      .model-item:first-child,
      .period-block {
        grid-template-columns: 1fr;
        gap: 5px;
      }

      .model-item + .model-item {
        margin-top: 14px;
      }

      .period-block {
        margin-top: 24px;
      }

      .model-item-value {
        font-size: 16px;
      }

      .model-item-detail {
        font-size: 14px;
      }

      .period-value {
        font-size: 17px;
      }

      .duration-inline {
        display: inline;
        margin-top: 0;
        font-size: 14px;
      }
    }

    .source-badge,
    .mode-missing-list .source-badge {
      width: 22px;
      height: 22px;
      border: 0;
      border-radius: 50%;
      color: #fff;
      font-size: 11px;
      font-weight: 820;
      box-shadow: inset 0 0 0 1px rgba(255, 255, 255, .22);
    }

    .mode-missing-list .source-badge {
      width: 19px;
      height: 19px;
      font-size: 10px;
    }

    .source-badge.source-samsung,
    .mode-card-title .source-badge.source-samsung,
    .mode-missing-list .source-badge.source-samsung {
      background: #1428a0;
      color: #fff;
    }

    .source-badge.source-windows,
    .mode-card-title .source-badge.source-windows,
    .mode-missing-list .source-badge.source-windows {
      background: #0078d4;
      color: #fff;
    }

    .source-badge.source-tag,
    .mode-card-title .source-badge.source-tag,
    .mode-missing-list .source-badge.source-tag {
      background: #6d4aff;
      color: #fff;
    }

    .mode-source-legend .source-badge {
      margin-right: 1px;
    }

    .diagnosis {
      display: block;
      margin-bottom: 32px;
      border-top: 0;
      border-bottom: 1px solid #171717;
    }

    .verdict {
      min-height: 0;
      padding: clamp(34px, 5vw, 58px) 0 clamp(30px, 4vw, 46px);
      border-right: 0;
    }

    .verdict-signal {
      grid-template-columns: 58px minmax(0, 1fr);
      gap: clamp(20px, 3vw, 34px);
      align-items: start;
      max-width: 980px;
    }

    .signal-dot {
      margin-top: 8px;
    }

    .verdict-detail,
    .verdict-runtime {
      max-width: 840px;
    }

    .fact-grid {
      display: grid;
      grid-template-columns: repeat(2, minmax(0, 1fr));
      gap: 0 34px;
      padding: 0;
      border-top: 1px solid #171717;
    }

    .fact-row,
    .fact-row.process-fact {
      grid-template-columns: minmax(136px, .45fr) minmax(0, 1fr);
      gap: 6px 16px;
      align-items: start;
      padding: 15px 0;
      border-bottom: 1px solid #d8d0c5;
    }

    .fact-row:nth-last-child(-n+2) {
      border-bottom: 0;
    }

    .fact-key {
      align-self: start;
      overflow-wrap: normal;
      word-break: normal;
    }

    .fact-value {
      font-size: clamp(18px, 1.25vw, 21px);
      line-height: 1.3;
    }

    .fact-detail {
      font-size: 14px;
      line-height: 1.45;
      grid-column: 2;
    }

    .fact-row.process-fact-compact {
      grid-column: 1 / -1;
      grid-template-columns: minmax(136px, .22fr) minmax(0, 1fr);
      align-items: center;
      border-bottom: 0;
    }

    .process-fact-compact .process-chip-list {
      grid-column: auto;
      display: flex;
      flex-wrap: wrap;
      gap: 6px;
      width: 100%;
      max-width: none;
    }

    .process-chip {
      display: inline-flex;
      align-items: center;
      gap: 7px;
      min-width: 0;
      max-width: 100%;
      padding: 4px 8px;
      border: 1px solid #d9d1c4;
      background: #f5efe5;
      color: #171717;
      line-height: 1.25;
    }

    .process-chip .process-name-wrap {
      min-width: 0;
    }

    .process-chip .process-name {
      max-width: min(220px, 42vw);
      color: #171717;
      font-size: 14px;
      font-weight: 740;
    }

    .process-chip b {
      color: #655f57;
      font-size: 13px;
      font-weight: 760;
      white-space: nowrap;
    }

    .process-chip .process-help {
      width: 16px;
      height: 16px;
      font-size: 10px;
      background: #eee6da;
      color: #514b44;
      border-color: #cfc5b8;
    }

    .metrics {
      grid-template-columns: repeat(3, minmax(0, 1fr));
      margin-top: 4px;
      gap: 0;
    }

    .metric {
      min-height: 96px;
      padding-top: 13px;
      padding-bottom: 13px;
    }

    .metric-value {
      overflow-wrap: anywhere;
    }

    .metric:nth-child(3) .metric-value {
      font-size: clamp(18px, 1.25vw, 22px);
      line-height: 1.25;
    }

    .measurement-panel,
    .mode-panel {
      padding-top: 18px;
      padding-bottom: 22px;
    }

    .mode-observed-grid {
      gap: 1px;
    }

    .mode-card {
      min-height: 0;
    }

    .chart-grid,
    .chart-card,
    .chart-head,
    .chart-legend {
      min-width: 0;
    }

    .chart-card,
    .chart-card-wide {
      overflow: hidden;
      scrollbar-gutter: auto;
    }

    .chart-head {
      flex-wrap: wrap;
    }

    .chart-stat,
    .chart-legend {
      white-space: normal;
      overflow-wrap: anywhere;
    }

    .chart,
    .chart-card .chart,
    .chart-card-wide .chart {
      width: 100%;
      max-width: 100%;
      min-width: 0 !important;
      height: auto;
    }

    .chart-card svg {
      display: block;
    }

    @media (max-width: 1180px) {
      .fact-grid {
        grid-template-columns: 1fr;
        gap: 0;
      }

      .fact-row:nth-last-child(-n+2) {
        border-bottom: 1px solid #d8d0c5;
      }

      .fact-row:last-child {
        border-bottom: 0;
      }

      .metrics {
        grid-template-columns: repeat(2, minmax(0, 1fr));
      }
    }

    @media (max-width: 780px) {
      .chart-card {
        padding-left: 0;
        padding-right: 0;
      }

      .chart-head,
      .chart-legend,
      .chart-card > h3,
      .chart-card > .empty {
        margin-left: 0;
        margin-right: 0;
      }

      .fact-row,
      .fact-row.process-fact,
      .fact-row.process-fact-compact {
        grid-template-columns: 1fr;
        gap: 7px;
        padding: 12px 0;
      }

      .fact-detail {
        grid-column: auto;
      }

      .verdict-signal {
        grid-template-columns: 42px minmax(0, 1fr);
        gap: 16px;
      }

      .signal-dot {
        width: 28px;
        height: 28px;
      }

      .process-fact-compact .process-chip-list {
        grid-column: auto;
      }

      .process-chip {
        padding: 4px 7px;
      }

      .process-chip .process-name {
        max-width: 58vw;
      }

      .metrics {
        grid-template-columns: 1fr;
      }

      .metric:nth-child(3) .metric-value {
        font-size: 21px;
      }
    }

    @media print {
      body {
        background: #fff;
      }
      main {
        width: 100%;
        margin: 0;
        padding: 0;
        border: 0;
        background: #fff;
      }
      .language-toggle {
        display: none;
      }
    }
  </style>
  <script>
    (function () {
      var textNodes = [];
      var attrNames = ['title', 'aria-label', 'data-tooltip'];
      var exact = [
        ['Battery Condition Report', 'Battery Power Diagnostics'],
        ['배터리 전력 진단', 'Battery Power Diagnostics'],
        ['배터리 전력 검사 결과', 'Battery Power Diagnostics'],
        ['언어 전환', 'Switch language'],
        ['언어', 'Language'],
        ['한국어', 'Korean'],
        ['측정 기간', 'Period'],
        ['종합 판정', 'Power Consumption Assessment'],
        ['소비전력 판정', 'Power Consumption Assessment'],
        ['소비전력 상태', 'Power status'],
        ['화면 조건', 'Display'],
        ['배터리 효율', 'Battery Health'],
        ['충전 제한', 'Charge Limit'],
        ['주요 프로세스', 'Main processes'],
        ['평균 소비전력', 'Average Power Consumption'],
        ['기준 범위', 'Expected Range'],
        ['분포', 'Distribution'],
        ['예상 사용 시간', 'Estimated Runtime'],
        ['예상 지속시간', 'Estimated Runtime'],
        ['현재 측정 평균 기준', 'Based on the current measured average'],
        ['측정 평균 기준', 'Based on the measured average'],
        ['측정 평균', 'Measured average'],
        ['Windows 완충 용량', 'Windows full-charge capacity'],
        ['계산 불가', 'Not available'],
        ['계산할 수 없습니다.', 'Cannot calculate.'],
        ['배터리 사용 평균 소비전력이 필요합니다.', 'On-battery average power is required.'],
        ['Windows 완충 용량을 읽지 못해 계산할 수 없습니다.', 'Windows full-charge capacity was not available, so runtime cannot be calculated.'],
        ['배터리 사용 비율', 'Battery Test Coverage'],
        ['모드별 소비전력', 'Power Consumption by Mode'],
        ['조건별 소비전력', 'Power Consumption by Condition'],
        ['차트', 'Charts'],
        ['검토 데이터', 'Review Data'],
        ['시간별 배터리 사용 전력', 'Battery Power Consumption Over Time'],
        ['시간별 배터리 잔량', 'Battery Level Over Time'],
        ['시간별 충전 전력', 'Charge Power Over Time'],
        ['밝기 구간별 평균 소비전력', 'Average Power by Brightness'],
        ['주사율별 평균 소비전력', 'Average Power by Refresh Rate'],
        ['소비전력 구간별 시간', 'Time by Power Band'],
        ['조건 구간별 소비전력', 'Power Consumption by Condition Segment'],
        ['프로그램별 CPU 활동', 'CPU Activity by Program'],
        ['소비전력이 높았던 시점', 'Highest Power Samples'],
        ['상세 시간', 'Detailed Time'],
        ['잔량', 'Battery Level'],
        ['소비전력 W', 'Power W'],
        ['수동 태그', 'Manual Tag'],
        ['밝기', 'Brightness'],
        ['주사율', 'Refresh Rate'],
        ['절전', 'Energy Saver'],
        ['같이 높았던 CPU 활동', 'CPU Activity Seen Together'],
        ['프로그램', 'Program'],
        ['관측 시간', 'Observed Time'],
        ['CPU 활동 누적', 'CPU Time'],
        ['관측 중 평균 소비전력', 'Average Power When Seen'],
        ['기준 범위 초과 시간', 'Time Above Expected'],
        ['구간', 'Segment'],
        ['조건', 'Condition'],
        ['실제 평균', 'Actual Average'],
        ['판정', 'Assessment'],
        ['보기', 'View'],
        ['관측', 'Observed'],
        ['관측 없음', 'Not observed'],
        ['평균', 'Average'],
        ['기준', 'Expected'],
        ['현재 조건 반영', 'Adjusted for current conditions'],
        ['중앙 / 상위 5% / 최대', 'Median / P95 / Max'],
        ['정상 이하', 'Normal or lower'],
        ['다소 높음', 'Slightly high'],
        ['약간 높음', 'Slightly high'],
        ['높음/매우 높음', 'High / Very high'],
        ['매우 높음', 'Very high'],
        ['높음', 'High'],
        ['정상 범위', 'Normal range'],
        ['판정 불가', 'Not enough data'],
        ['확인 불가', 'Unavailable'],
        ['미확인', 'Unknown'],
        ['기록 없음', 'No record'],
        ['없음', 'None'],
        ['전원 연결 구간', 'AC connected interval'],
        ['전원 연결 · 방전 없음', 'AC connected · no battery discharge'],
        ['전원 연결', 'AC connected'],
        ['배터리 사용', 'On battery'],
        ['배터리', 'Battery'],
        ['소비전력 판정에 사용', 'Used for assessment'],
        ['그래프에서 배경 음영으로 표시', 'Shown as shaded background in the chart'],
        ['생성 시간:', 'Generated:'],
        ['기기 모델', 'Device Model'],
        ['절전 (Energy Saver) ON', 'Energy Saver ON'],
        ['절전 (Energy Saver) OFF', 'Energy Saver OFF'],
        ['절전 (Energy Saver) 상태 미확인', 'Energy Saver status unknown'],
        ['Windows 절전 (Energy Saver)', 'Windows Energy Saver'],
        ['Windows 절전(Energy Saver)', 'Windows Energy Saver'],
        ['Samsung Settings 전력 모드와 Windows 절전(Energy Saver) ON/OFF 조합은 8가지입니다. 관측된 조합만 표시합니다.', 'There are 8 combinations of Samsung Settings power mode and Windows Energy Saver ON/OFF. Only observed combinations are shown.'],
        ['수동 태그와 Windows 절전(Energy Saver) ON/OFF 조합 중 관측된 조건만 표시합니다.', 'Only observed manual tag and Windows Energy Saver ON/OFF combinations are shown.'],
        ['Windows 절전(Energy Saver) ON/OFF 중 관측된 조건만 표시합니다.', 'Only observed Windows Energy Saver ON/OFF states are shown.'],
        ['이 리포트는 Windows와 기기 펌웨어가 보고한 배터리 값을 사용합니다. 값은 기기와 드라이버 상태에 따라 달라질 수 있습니다.', 'This report uses battery telemetry reported by Windows and device firmware. Values can vary by device and driver state.'],
        ['이 리포트는 배터리 고장 여부를 단독으로 확정하지 않고, 배터리 효율과 측정 구간의 시스템 소비전력을 분리해 보여줍니다.', 'This report does not determine battery failure by itself. It separates battery health from system power draw during the measured period.'],
        ['현재 밝기, 주사율, 해상도, Samsung 모드, Windows 절전 상태에서 보통 기대되는 소비전력과 실제 평균을 비교합니다. 조건이 바뀐 구간은 따로 계산한 뒤 합산합니다.', 'Compares the actual average with the expected power consumption for the current brightness, refresh rate, resolution, Samsung mode, and Windows Energy Saver state. Segments with changed conditions are calculated separately and then combined.'],
        ['현재 밝기, 주사율, 해상도, Windows 절전 상태에서 보통 기대되는 소비전력과 실제 평균을 비교합니다. 조건이 바뀐 구간은 따로 계산한 뒤 합산합니다.', 'Compares the actual average with the expected power consumption for the current brightness, refresh rate, resolution, and Windows Energy Saver state. Segments with changed conditions are calculated separately and then combined.'],
        ['배터리 사용 시간이 짧아 조건별 비교 신뢰도가 낮습니다.', 'The on-battery period is short, so condition-level confidence is limited.'],
        ['현재 기록만 보면 소비전력은 정상적인 가벼운 사용 범위입니다.', 'Based on this log, power draw is in the normal light-use range.'],
        ['평균 소비전력이 높아 배터리가 빨리 닳는 체감이 설명됩니다.', 'Average power draw is high enough to explain fast battery drain.'],
        ['전체 측정 중 소비전력 판정에 반영된 배터리 사용 시간을 확인합니다.', 'Shows how much of the measurement was usable on-battery time for the assessment.'],
        ['소비전력 판정은 이 구간만 기준으로 계산합니다.', 'The assessment is calculated only from this interval.'],
        ['차트를 그리기에 데이터가 부족합니다.', 'Not enough data to draw this chart.'],
        ['차트를 그리기에 배터리 전력 데이터가 부족합니다.', 'Not enough battery power data to draw this chart.'],
        ['전력을 직접 잰 앱 목록은 아닙니다. 배터리 사용 중 CPU 활동이 많았던 앱을 소비전력이 높았던 시간대와 함께 본 참고 순위입니다.', 'This is not a direct per-app power measurement. It is a reference ranking of CPU activity seen during on-battery periods with high system power draw.'],
        ['새 배터리가 담을 수 있도록 설계된 용량과, 지금 Windows가 완충 가능하다고 보는 용량을 비교한 값입니다.', 'Compares the capacity the battery was designed to hold with the full-charge capacity Windows currently reports.'],
        ['90% 이상은 대체로 정상, 80-90%는 경미한 저하, 80% 미만은 사용 시간이 줄었다고 느낄 수 있고, 70% 안팎이면 점검이나 교체를 권장합니다.', '90% or higher is generally normal, 80-90% suggests mild wear, below 80% may reduce runtime, and around 70% is a reasonable point to inspect or replace.'],
        ['Samsung Settings의 배터리 보호 설정입니다.', 'This is the Battery Protection setting from Samsung Settings.'],
        ['제조사 앱, BIOS, 전원 관리 앱에서 설정할 수 있는 충전 한도입니다.', 'This is a charge limit set by the manufacturer app, BIOS, or power management software.'],
        ['예를 들어 90% 제한은 배터리를 오래 쓰기 위한 충전 한도이며, 배터리 효율이 90%라는 뜻은 아닙니다.', 'For example, a 90% limit is a charging cap for battery longevity, not 90% battery health.'],
        ['화면 밝기, 120Hz 같은 높은 주사율, 높은 해상도는 배터리 사용 시간을 줄일 수 있습니다.', 'Display brightness, high refresh rates such as 120Hz, and high resolution can reduce battery runtime.'],
        ['이 값들은 소비전력 판정의 기준을 정할 때 함께 반영됩니다.', 'These values are included when setting the expected power range.'],
        ['Samsung Settings 성능 모드는 제조사 전원/냉각 정책입니다.', 'Samsung Settings performance mode is the manufacturer power and cooling policy.'],
        ['Silent와 Quiet은 팬 소음, CPU/GPU 순간 성능, 열 한계를 더 엄격히 제한해 전력을 줄이고, Optimized는 균형 설정, High Performance는 제한을 완화해 성능을 우선합니다.', 'Silent and Quiet reduce power by tightening fan noise, CPU/GPU boost, and thermal limits; Optimized balances them; High Performance relaxes limits for performance.'],
        ['비교 기준은 Silent, Quiet, Optimized, High Performance 4개 모드입니다.', 'The comparison baseline is the four modes: Silent, Quiet, Optimized, and High Performance.'],
        ['Windows 절전 (Energy Saver)은 화면 밝기와 백그라운드 앱/동기화 작업을 줄여 배터리를 아끼는 설정입니다.', 'Windows Energy Saver reduces screen brightness and background app or sync work to save battery.'],
        ['비교 기준은 ON/OFF 2가지이며, 값을 읽지 못한 경우는 상태 미확인으로 별도 표시합니다.', 'The comparison baseline is ON/OFF; unreadable values are shown separately as unknown.'],
        ['웹 브라우저입니다. 여러 탭, 확장 프로그램, 영상 재생, 웹앱 활동이 모두 Edge 프로세스로 합쳐 보일 수 있습니다.', 'Web browser. Tabs, extensions, video playback, and web app activity can appear together under Edge processes.'],
        ['PowerShell, 명령 프롬프트, WSL 같은 셸을 여는 터미널 앱입니다. 터미널 자체보다 그 안에서 실행한 명령, 빌드, 개발 작업의 영향일 수 있습니다.', 'Terminal app for shells such as PowerShell, Command Prompt, and WSL. The load may come from commands, builds, or development work running inside it.'],
        ['파일 탐색기와 Windows 셸입니다. 폴더 열기, 파일 복사, 미리보기, 작업 표시줄/바탕화면 동작이 포함될 수 있습니다.', 'File Explorer and the Windows shell. Folder browsing, file copy, previews, taskbar activity, and desktop actions can appear here.'],
        ['PowerShell 5.1입니다. 스크립트 실행, 빌드, 파일 검색, 로그 처리 작업이 CPU 활동으로 잡힐 수 있습니다.', 'PowerShell 5.1. Script execution, builds, file search, and log processing can appear as CPU activity.'],
        ['Windows에 기록된 실제 프로세스 이름:', 'Actual process name recorded by Windows:'],
        ['키보드 입력, 입력기, 언어 전환 같은 Windows 텍스트 입력 기능을 담당합니다.', 'Handles Windows text input, IME, and language switching.'],
        ['Windows 공식 배터리 리포트 기준', 'based on the official Windows battery report'],
        ['CSV 기록값 기준', 'based on CSV log values'],
        ['전체 구간', 'Entire period'],
        ['평균 소비', 'average consumption'],
        ['최고 소비', 'peak consumption'],
        ['소비전력 매우 높음', 'Very high power consumption'],
        ['소비전력 높음', 'High power consumption'],
        ['소비전력 다소 높음', 'Slightly high power consumption'],
        ['소비전력 보통', 'Normal power consumption'],
        ['소비전력 다소 낮음', 'Slightly low power consumption'],
        ['소비전력 낮음', 'Low power consumption'],
        ['Samsung 모드', 'Samsung mode'],
        ['Windows 입력 서비스', 'Windows Text Input Service'],
        ['Windows 입력', 'Windows Text Input'],
        ['Code 개발 도구', 'Code development tool'],
        ['설계', 'design'],
        ['현재 완충', 'current full charge'],
        ['완충', 'full charge'],
        ['사이클', 'cycles'],
        ['방전 없음', 'no discharge'],
        ['상태', 'status'],
        ['초과 시간', 'time above'],
        ['비율', 'share'],
        ['신뢰도가 낮습니다.', 'confidence is limited.'],
        ['시간이었습니다.', 'was on-battery time.'],
        ['최대', 'Max'],
        ['최고', 'Max'],
        ['현재', 'Current']
      ];

      exact.sort(function (a, b) {
        return b[0].length - a[0].length;
      });

      function pad(value) {
        value = String(value);
        return value.length < 2 ? '0' + value : value;
      }

      function translateCore(text) {
        var result = text;
        result = result.replace(/현재 측정 평균\s*([0-9.]+)\s*W\s*기준\s*·\s*Windows 완충 용량\s*([0-9.]+)Wh/g, function (match, avg, wh) {
          return 'Based on the current measured average ' + avg + ' W · Windows full-charge capacity ' + wh + ' Wh';
        });
        result = result.replace(/현재 측정 평균\s*([0-9.]+)\s*W\s*기준/g, function (match, avg) {
          return 'Based on the current measured average ' + avg + ' W';
        });
        result = result.replace(/측정 평균\s*([0-9.]+)\s*W\s*기준\s*·\s*Windows 완충 용량\s*([0-9.]+)Wh/g, function (match, avg, wh) {
          return 'Based on measured average ' + avg + ' W · Windows full-charge capacity ' + wh + ' Wh';
        });
        result = result.replace(/측정 평균\s*([0-9.]+)\s*W\s*기준/g, function (match, avg) {
          return 'Based on measured average ' + avg + ' W';
        });
        result = result.replace(/전체 측정 중\s*([0-9.]+)%가 배터리 사용 시간이었습니다\./g, function (match, value) {
          return 'Of the full measurement, ' + value + '% was on-battery time.';
        });
        for (var i = 0; i < exact.length; i++) {
          result = result.split(exact[i][0]).join(exact[i][1]);
        }
        result = result.replace(/cycles\s+([0-9]+)회/g, function (match, value) {
          return 'cycles ' + value;
        });
        result = result.replace(/(\d{4})년\s*(\d{1,2})월\s*(\d{1,2})일/g, function (match, year, month, day) {
          return year + '-' + pad(month) + '-' + pad(day);
        });
        result = result.replace(/(\d{1,2})월\s*(\d{1,2})일/g, function (match, month, day) {
          return pad(month) + '/' + pad(day);
        });
        result = result.replace(/총\s*/g, 'total ');
        result = result.replace(/(\d+(?:\.\d+)?)시간/g, function (match, value) { return value + ' hr'; });
        result = result.replace(/(\d+(?:\.\d+)?)분/g, function (match, value) { return value + ' min'; });
        result = result.replace(/(\d+(?:\.\d+)?)초/g, function (match, value) { return value + ' sec'; });
        result = result.replace(/(\d+(?:\.\d+)?)가지 조건/g, function (match, value) { return value + ' conditions'; });
        result = result.replace(/(\d+(?:\.\d+)?)가지/g, function (match, value) { return value + ' cases'; });
        result = result.replace(/관측\s*(\d+)\/(\d+)/g, function (match, observed, total) {
          return 'Observed ' + observed + '/' + total;
        });
        result = result.replace(/미확인\s*(\d+)/g, function (match, count) {
          return 'unknown ' + count;
        });
        result = result.replace(/기준 범위\s*([0-9.]+)-([0-9.]+)W/g, function (match, low, high) {
          return 'expected range ' + low + '-' + high + ' W';
        });
        result = result.replace(/실제\s*([0-9.]+)W/g, function (match, value) {
          return 'actual ' + value + ' W';
        });
        result = result.replace(/밝기 평균\s*([0-9.]+)%/g, function (match, value) {
          return 'average brightness ' + value + '%';
        });
        result = result.replace(/([0-9.]+)Hz 고정/g, function (match, value) {
          return value + 'Hz fixed';
        });
        result = result.replace(/해상도\s*/g, 'resolution ');
        result = result.replace(/([0-9.]+)%로 기록됨/g, function (match, value) {
          return 'recorded as ' + value + '%';
        });
        result = result.replace(/조건 구간\s*(\d+):/g, function (match, value) {
          return 'condition segment ' + value + ':';
        });
        result = result.replace(/평균\s*([0-9.]+)W/g, function (match, value) {
          return 'average ' + value + ' W';
        });
        result = result.replace(/최고 소비\s*([0-9.]+)\s*W/g, function (match, value) {
          return 'peak draw ' + value + ' W';
        });
        result = result.replace(/평균 소비\s*([0-9.]+)\s*W/g, function (match, value) {
          return 'average draw ' + value + ' W';
        });
        result = result.replace(/CPU 활동\s*([0-9.]+)\s*sec/g, function (match, value) {
          return 'CPU activity ' + value + ' sec';
        });
        return result;
      }

      function translateText(text) {
        if (!text || !(/[가-힣]/.test(text) || text.indexOf('Battery Condition Report') >= 0)) {
          return text;
        }
        var leading = text.match(/^\s*/)[0];
        var trailing = text.match(/\s*$/)[0];
        var core = text.trim();
        if (!core) {
          return text;
        }
        return leading + translateCore(core) + trailing;
      }

      function collectTextNodes() {
        textNodes = [];
        var walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT, {
          acceptNode: function (node) {
            var parent = node.parentElement;
            if (!parent) { return NodeFilter.FILTER_REJECT; }
            var tag = parent.tagName;
            if (tag === 'SCRIPT' || tag === 'STYLE') { return NodeFilter.FILTER_REJECT; }
            if (!node.nodeValue || !node.nodeValue.trim()) { return NodeFilter.FILTER_REJECT; }
            return NodeFilter.FILTER_ACCEPT;
          }
        });
        var node;
        while ((node = walker.nextNode())) {
          textNodes.push({ node: node, ko: node.nodeValue });
        }
      }

      function collectAttributes() {
        var elements = document.querySelectorAll('body *');
        for (var i = 0; i < elements.length; i++) {
          for (var j = 0; j < attrNames.length; j++) {
            var name = attrNames[j];
            if (!elements[i].hasAttribute(name)) { continue; }
            var storeName = 'data-ko-' + name.replace('data-', '');
            if (!elements[i].hasAttribute(storeName)) {
              elements[i].setAttribute(storeName, elements[i].getAttribute(name));
            }
          }
        }
      }

      function applyLanguage(lang) {
        if (!textNodes.length) {
          collectTextNodes();
        }
        collectAttributes();
        document.documentElement.lang = lang;
        document.title = lang === 'en' ? 'Battery Power Diagnostics' : '배터리 전력 진단';

        for (var i = 0; i < textNodes.length; i++) {
          textNodes[i].node.nodeValue = lang === 'en' ? translateText(textNodes[i].ko) : textNodes[i].ko;
        }

        var elements = document.querySelectorAll('body *');
        for (var e = 0; e < elements.length; e++) {
          for (var a = 0; a < attrNames.length; a++) {
            var attr = attrNames[a];
            var stored = elements[e].getAttribute('data-ko-' + attr.replace('data-', ''));
            if (stored === null) { continue; }
            elements[e].setAttribute(attr, lang === 'en' ? translateText(stored) : stored);
          }
        }

        var toggle = document.querySelector('[data-lang-toggle]');
        if (toggle) {
          toggle.setAttribute('aria-label', lang === 'en' ? 'Switch language. Current language: English.' : '언어 전환. 현재 언어: 한국어.');
        }
        var currentLabel = document.querySelector('[data-lang-current-label]');
        var nextLabel = document.querySelector('[data-lang-next-label]');
        if (currentLabel) { currentLabel.textContent = lang === 'en' ? 'English' : '한국어'; }
        if (nextLabel) { nextLabel.textContent = lang === 'en' ? '한국어' : 'English'; }
        try { window.localStorage.setItem('battery-profiler-lang', lang); } catch (error) {}
      }

      window.addEventListener('DOMContentLoaded', function () {
        collectTextNodes();
        collectAttributes();
        var saved = null;
        try { saved = window.localStorage.getItem('battery-profiler-lang'); } catch (error) {}
        var browserLang = (navigator.language || navigator.userLanguage || '').toLowerCase();
        var initial = saved || (browserLang.indexOf('ko') === 0 ? 'ko' : 'en');
        applyLanguage(initial);
        var button = document.querySelector('[data-lang-toggle]');
        if (button) {
          button.addEventListener('click', function () {
            var next = document.documentElement.lang === 'en' ? 'ko' : 'en';
            applyLanguage(next);
          });
        }
      });
    })();
  </script>
</head>
<body>
  <main>
    <button class="language-toggle" type="button" data-lang-toggle aria-label="언어 전환">
      <span class="lang-dot" aria-hidden="true"></span>
      <span class="lang-current" data-lang-current-label>한국어</span>
      <span class="lang-next" data-lang-next-label>English</span>
    </button>
    <header>
      <div class="header-top">
        <div class="report-title-wrap">
          <div class="report-kicker">Battery Power Diagnostics</div>
          <h1>배터리 전력 진단</h1>
        </div>
        <div class="header-device">
          $deviceModelHtml
        </div>
      </div>
      <div class="period-block">
        <div class="header-label">측정 기간</div>
        <div class="period-value">$(HtmlEncode $rangeText) <span class="duration-inline">(총 $(HtmlEncode $rangeDurationText))</span></div>
      </div>
    </header>

    <section class="diagnosis">
      <section class="verdict $($expectedPowerInfo.Css)">
        <div class="verdict-signal">
          <div class="signal-dot"></div>
          <div>
            <div class="verdict-title">소비전력 판정</div>
            <div class="verdict-value">$(HtmlEncode $expectedPowerInfo.Label)</div>
            <div class="verdict-detail">$(HtmlEncode $primaryConclusion)</div>
            <div class="verdict-runtime">
              <div class="verdict-runtime-label">예상 지속시간</div>
              <div class="verdict-runtime-value">$(HtmlEncode $runtimeValueText)</div>
              <div class="verdict-runtime-detail">$(HtmlEncode $runtimeDetailText)</div>
            </div>
          </div>
        </div>
      </section>
      <section class="fact-grid">
        $([string]::Join("`n        ", $judgementItems))
      </section>
    </section>

    <section class="metrics">
      $([string]::Join("`n      ", $summaryCards))
    </section>

    $measurementPanel

    $coveragePanel

    <h2>차트</h2>
    <section class="chart-grid">
      $([string]::Join("`n      ", $charts))
    </section>

    $detailSectionHtml

    <footer>
      <div>생성 시간: $(HtmlEncode $generated)</div>
      <div>이 리포트는 배터리 고장 여부를 단독으로 확정하지 않고, 배터리 효율과 측정 구간의 시스템 소비전력을 분리해 보여줍니다.</div>
      <div>이 리포트는 Windows와 기기 펌웨어가 보고한 배터리 값을 사용합니다. 값은 기기와 드라이버 상태에 따라 달라질 수 있습니다.</div>
    </footer>
  </main>
</body>
</html>
"@

$utf8Bom = New-Object System.Text.UTF8Encoding($true)
[System.IO.File]::WriteAllText($OutputPath, $html, $utf8Bom)
if (-not $Quiet) {
    Write-Host ('Report written: {0}' -f $OutputPath)
}
