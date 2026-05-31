# Battery Power Profiler

Offline Windows battery power diagnostics and self-contained HTML report generation.

Windows 노트북의 배터리 사용 중 소비전력, 배터리 상태, 전원 설정, 화면 조건, 주요 CPU 활동을 기록하고 한눈에 볼 수 있는 HTML 리포트를 만듭니다.

[샘플 리포트 보기](https://suhyeonlee.com/samsung-battery-power-profiler/) · [Open sample report](https://suhyeonlee.com/samsung-battery-power-profiler/)

## 한국어

### 이 도구는 무엇인가요?

Battery Power Profiler는 배터리가 빨리 닳는 이유가 **배터리 효율 저하**인지, 아니면 **현재 시스템 소비전력 증가**인지 구분하기 위한 Windows PowerShell 도구입니다.

기본 실행은 30분 동안 60초 간격으로 측정하고, 완료되면 HTML 리포트를 자동으로 엽니다.

리포트는 다음을 보여줍니다.

- 측정 기간 평균 소비전력과 판정
- 현재 측정 평균 상태가 계속될 때의 예상 배터리 지속시간
- Windows 공식 배터리 리포트 기준 배터리 효율
- 화면 밝기, 주사율, 해상도, Windows 절전 상태
- Samsung Settings 전력 모드가 있는 경우의 모드별 비교
- 소비전력이 높았던 구간과 함께 관측된 주요 CPU 활동

### 빠른 실행

가장 쉬운 방법은 이 파일을 더블클릭하는 것입니다.

```text
Start-BatteryProfiler.cmd
```

기본값:

- 30분 측정
- 60초 간격 기록
- 진행률 표시
- 완료 후 HTML 리포트 자동 열기

PowerShell에서 직접 실행하려면:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\BatteryProfiler.ps1
```

10분만 측정하려면:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\BatteryProfiler.ps1 -Minutes 10
```

콘솔 언어는 Windows 표시 언어를 따릅니다. 강제로 지정할 수도 있습니다.

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\BatteryProfiler.ps1 -Language ko
powershell -NoProfile -ExecutionPolicy Bypass -File .\BatteryProfiler.ps1 -Language en
```

### 리포트 위치

원클릭 측정 리포트는 완료 후 자동으로 열립니다. 파일은 아래 폴더에 저장됩니다.

```text
%LOCALAPPDATA%\BatteryPowerProfiler\reports\
```

측정 원본 CSV는 아래 폴더에 저장됩니다.

```text
%LOCALAPPDATA%\BatteryPowerProfiler\sessions\
```

### 샘플 리포트

웹에서 바로 볼 수 있습니다.

[샘플 리포트 열기](https://suhyeonlee.com/samsung-battery-power-profiler/)

샘플 리포트는 다음 파일입니다.

```text
docs/index.html
```

로컬에서는 `docs/index.html` 파일을 브라우저로 직접 열면 됩니다.

### 수동 모드 태그

제조사 전력 모드를 표준 Windows API로 직접 읽을 수 없는 경우가 있습니다. 이때 `UserModeTag`로 현재 측정 조건을 직접 표시할 수 있습니다.

```powershell
Set-Content "$env:LOCALAPPDATA\BatteryPowerProfiler\mode_tag.txt" "Windows 저전력 + 밝기 40%" -Encoding UTF8
```

Samsung Galaxy Book에서 수동 비교를 할 때 예시:

```powershell
Set-Content "$env:LOCALAPPDATA\BatteryPowerProfiler\mode_tag.txt" "Samsung Silent + Windows Energy Saver" -Encoding UTF8
Set-Content "$env:LOCALAPPDATA\BatteryPowerProfiler\mode_tag.txt" "Samsung Optimized + Windows Balanced" -Encoding UTF8
Set-Content "$env:LOCALAPPDATA\BatteryPowerProfiler\mode_tag.txt" "Samsung High Performance + Windows Balanced" -Encoding UTF8
```

### 장기 백그라운드 기록 설치

일회성 측정이 아니라 로그인 후 계속 기록하려면 설치 스크립트를 실행합니다.

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\Install-BatteryProfiler.ps1
```

설치하면 현재 사용자 기준 예약 작업 `BatteryPowerProfiler`가 등록됩니다. 이 작업은 로그인 시 시작되고 내부적으로 60초마다 기록합니다.

리포트를 수동으로 생성하려면:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File "$env:LOCALAPPDATA\BatteryPowerProfiler\New-BatteryProfilerReport.ps1"
```

기록을 멈추려면:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File "$env:LOCALAPPDATA\BatteryPowerProfiler\Stop-BatteryProfiler.ps1"
```

제거하려면:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File "$env:LOCALAPPDATA\BatteryPowerProfiler\Uninstall-BatteryProfiler.ps1"
```

로그까지 지우려면:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File "$env:LOCALAPPDATA\BatteryPowerProfiler\Uninstall-BatteryProfiler.ps1" -RemoveLogs
```

### 결과 해석

소비전력 판정은 `Discharging == true`이고 `Discharge_W > 0`인 배터리 사용 구간만 사용합니다.

- 8 W 미만: 매우 낮음
- 8 W 이상 12 W 미만: 가벼운 사용 기준 보통
- 12 W 이상 18 W 미만: 다소 높음
- 18 W 이상 25 W 미만: 높음
- 25 W 이상: 매우 높음

평균 소비전력이 정상인데 사용 시간이 짧다면 배터리 효율 저하 가능성이 커집니다. 반대로 평균 소비전력이 높다면 배터리가 정상이어도 빠른 방전이 체감될 수 있습니다.

배터리 효율은 Windows 공식 `powercfg /batteryreport`의 설계 용량과 현재 완충 용량을 기준으로 표시합니다.

- 90% 이상: 대체로 정상
- 80-90%: 경미한 저하
- 80% 미만: 사용 시간 감소가 체감될 수 있음
- 70% 안팎 이하: 점검 또는 교체 고려

제조사 충전 제한, 예를 들어 90% 충전 제한은 배터리 수명 보호를 위한 충전 한도입니다. 배터리 효율이 90%라는 뜻은 아닙니다.

### 개인정보와 안전성

- 외부 네트워크 호출을 하지 않습니다.
- 생성된 리포트는 CDN이나 외부 리소스를 불러오지 않습니다.
- 측정 데이터는 `%LOCALAPPDATA%\BatteryPowerProfiler` 아래에 로컬로 저장됩니다.
- 원클릭 측정은 백그라운드 서비스를 설치하지 않고, 측정 후 종료됩니다.
- `Install-BatteryProfiler.ps1`은 선택 사항이며, 현재 사용자 예약 작업만 등록합니다.
- Samsung Settings 레지스트리 값은 존재할 때만 읽고 변경하지 않습니다.
- `Uninstall-BatteryProfiler.ps1`은 기본적으로 로그를 남겨두며, `-RemoveLogs`를 줄 때만 삭제합니다.

### 파일 구성

- `Start-BatteryProfiler.cmd`: 더블클릭용 30분 측정 실행 파일
- `BatteryProfiler.ps1`: 진행률을 보여주는 일회성 측정 실행 파일
- `BatteryProfiler.Logger.ps1`: 실제 배터리/시스템 샘플 기록
- `New-BatteryProfilerReport.ps1`: HTML 리포트 생성
- `Install-BatteryProfiler.ps1`: 장기 기록용 예약 작업 설치
- `Stop-BatteryProfiler.ps1`: 실행 중인 로거 중지
- `Uninstall-BatteryProfiler.ps1`: 예약 작업 제거
- `Measure-BatteryProfilerSession.ps1`: 스크립트 기반 일회성 측정
- `docs/index.html`: 샘플 리포트

---

## English

### What is this?

Battery Power Profiler is an offline Windows PowerShell tool for checking whether fast battery drain is more likely caused by **battery wear** or **high system power consumption**.

The default run measures for 30 minutes at 60-second intervals, then opens a self-contained HTML report.

The report shows:

- average battery power consumption and assessment
- estimated runtime if the measured average continues
- battery health based on the official Windows battery report
- display brightness, refresh rate, resolution, and Windows Energy Saver state
- Samsung Settings power-mode comparison when available
- high-power intervals and CPU activity observed at the same time

### Quick Start

The easiest way is to double-click:

```text
Start-BatteryProfiler.cmd
```

Default behavior:

- 30-minute measurement
- 60-second sampling interval
- progress display
- automatic HTML report generation and opening

PowerShell equivalent:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\BatteryProfiler.ps1
```

To measure for 10 minutes:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\BatteryProfiler.ps1 -Minutes 10
```

Console language follows the Windows display language. You can force it:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\BatteryProfiler.ps1 -Language ko
powershell -NoProfile -ExecutionPolicy Bypass -File .\BatteryProfiler.ps1 -Language en
```

### Report Location

The one-shot runner opens the report automatically when finished. Reports are saved under:

```text
%LOCALAPPDATA%\BatteryPowerProfiler\reports\
```

Session CSV files are saved under:

```text
%LOCALAPPDATA%\BatteryPowerProfiler\sessions\
```

### Sample Report

A sample report is available online.

[Open sample report](https://suhyeonlee.com/samsung-battery-power-profiler/)

A sanitized sample report is included at:

```text
docs/index.html
```

Open `docs/index.html` directly in a browser to preview it locally.

### Manual Mode Tag

Some manufacturer performance modes are not exposed through standard Windows APIs. `UserModeTag` lets you label the current test condition manually.

```powershell
Set-Content "$env:LOCALAPPDATA\BatteryPowerProfiler\mode_tag.txt" "Windows Energy Saver + Brightness 40%" -Encoding UTF8
```

Samsung Galaxy Book examples:

```powershell
Set-Content "$env:LOCALAPPDATA\BatteryPowerProfiler\mode_tag.txt" "Samsung Silent + Windows Energy Saver" -Encoding UTF8
Set-Content "$env:LOCALAPPDATA\BatteryPowerProfiler\mode_tag.txt" "Samsung Optimized + Windows Balanced" -Encoding UTF8
Set-Content "$env:LOCALAPPDATA\BatteryPowerProfiler\mode_tag.txt" "Samsung High Performance + Windows Balanced" -Encoding UTF8
```

### Long-Running Background Logging

For continuous logging after sign-in, run:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\Install-BatteryProfiler.ps1
```

This registers a current-user scheduled task named `BatteryPowerProfiler`. It starts at user logon and samples every 60 seconds internally.

Generate a report manually:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File "$env:LOCALAPPDATA\BatteryPowerProfiler\New-BatteryProfilerReport.ps1"
```

Stop the logger:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File "$env:LOCALAPPDATA\BatteryPowerProfiler\Stop-BatteryProfiler.ps1"
```

Uninstall:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File "$env:LOCALAPPDATA\BatteryPowerProfiler\Uninstall-BatteryProfiler.ps1"
```

Remove logs as well:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File "$env:LOCALAPPDATA\BatteryPowerProfiler\Uninstall-BatteryProfiler.ps1" -RemoveLogs
```

### How To Read The Result

Power assessment uses only on-battery rows where `Discharging == true` and `Discharge_W > 0`.

- below 8 W: very low
- 8 to under 12 W: normal for light use
- 12 to under 18 W: slightly high
- 18 to under 25 W: high
- 25 W or higher: very high

If average power is normal but runtime is still poor, battery wear is more likely. If average power is high, fast drain can be explained by system power consumption even with a healthy battery.

Battery health uses the official Windows `powercfg /batteryreport` design capacity and full-charge capacity values.

- 90% or higher: usually normal
- 80-90%: mild wear
- below 80%: shorter runtime may be noticeable
- around 70% or lower: inspection or replacement is worth considering

A manufacturer charge limit, such as a 90% charge cap, is not the same thing as 90% battery health.

### Privacy & Safety

- No external network calls.
- Generated reports do not load CDN or external resources.
- Measurement data is stored locally under `%LOCALAPPDATA%\BatteryPowerProfiler`.
- The one-shot runner does not install a background service.
- `Install-BatteryProfiler.ps1` is optional and registers only a current-user scheduled task.
- Samsung Settings registry values are read only when present and are not modified.
- `Uninstall-BatteryProfiler.ps1` leaves logs intact unless `-RemoveLogs` is explicitly used.

### Files

- `Start-BatteryProfiler.cmd`: double-click 30-minute runner
- `BatteryProfiler.ps1`: one-shot runner with progress
- `BatteryProfiler.Logger.ps1`: battery and system sampler
- `New-BatteryProfilerReport.ps1`: HTML report generator
- `Install-BatteryProfiler.ps1`: optional scheduled-task installer
- `Stop-BatteryProfiler.ps1`: stop the running logger
- `Uninstall-BatteryProfiler.ps1`: remove the scheduled task
- `Measure-BatteryProfilerSession.ps1`: scriptable one-shot session runner
- `docs/index.html`: sample report

## License

MIT License. See `LICENSE`.
