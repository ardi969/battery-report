# Smoke test Get-BatteryReport.ps1 — dijalankan dengan pwsh 7.4.6 (Linux).
# Memakai fixture XML + mock `powercfg` (tests/mockbin/powercfg),
# jadi tidak butuh Windows/powercfg asli.
# Keluar dengan exit code 0 kalau semua asersi lolos, 1 kalau ada yang gagal.
Set-StrictMode -Version 2.0
$ErrorActionPreference = "Stop"

$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$rootDir = Split-Path -Parent $scriptDir
$scriptPath = Join-Path $rootDir "Get-BatteryReport.ps1"
$fixtureDir = Join-Path $scriptDir "fixtures"
$mockbinDir = Join-Path $scriptDir "mockbin"
$pwshBin = Join-Path $PSHOME "pwsh"

$script:passed = 0
$script:failed = 0

function Assert-True {
    param([bool]$Condition, [string]$Name)
    if ($Condition) {
        $script:passed++
        Write-Host "PASS: $Name"
    } else {
        $script:failed++
        Write-Host "FAIL: $Name"
    }
}

function Assert-Equal {
    param($Actual, $Expected, [string]$Name)
    Assert-True ($Actual -eq $Expected) "$Name (diharapkan '$Expected', dapat '$Actual')"
}

function Assert-Match {
    param([string]$Text, [string]$Pattern, [string]$Name)
    Assert-True ($Text -match $Pattern) "$Name (pola '$Pattern')"
}

# Jalankan script target sebagai proses pwsh terpisah supaya `exit N`
# di dalamnya tidak menutup sesi smoke test ini.
function Invoke-Report {
    param([string[]]$InvokeArgs)
    $out = & $pwshBin -NoProfile -File $scriptPath @InvokeArgs 2>&1 | Out-String
    return @{ Output = $out; ExitCode = $LASTEXITCODE }
}

function ConvertTo-JsonObject {
    param([string]$Text)
    # pwsh di Linux kadang menulis warning ke stdout saat di-redirect;
    # potong dari '{' pertama sampai '}' terakhir.
    $start = $Text.IndexOf("{")
    $end = $Text.LastIndexOf("}")
    if ($start -lt 0 -or $end -lt $start) { return $null }
    $clean = $Text.Substring($start, $end - $start + 1) -replace "`e\[[0-9;]*m", ""
    return ($clean | ConvertFrom-Json)
}

# --- 1. Fixture sehat: tabel ---
$r = Invoke-Report @("-ReportPath", (Join-Path $fixtureDir "healthy.xml"))
Assert-Equal $r.ExitCode 0 "healthy: exit 0"
Assert-Match $r.Output "SMP-BATT-01" "healthy: nama baterai tampil"
Assert-Match $r.Output "92\.6% \(Good\)" "healthy: kesehatan 92,6% Good"
Assert-Match $r.Output "56160 mWh" "healthy: design capacity tampil"
Assert-Match $r.Output "52000 mWh" "healthy: full charge tampil"
Assert-Match $r.Output "120" "healthy: cycle count tampil"
Assert-Match $r.Output "06:30" "healthy: estimasi dari BatteryLifeEstimates (06:30)"
Assert-Match $r.Output "Kesehatan keseluruhan: 92\.6% \(Good\)" "healthy: ringkasan keseluruhan"
Assert-Match $r.Output "Tren kapasitas" "healthy: tren kapasitas tampil"
Assert-Match $r.Output "-5\.5%" "healthy: tren kapasitas -5,5%"

# --- 2. Fixture sehat: JSON ---
$r = Invoke-Report @("-ReportPath", (Join-Path $fixtureDir "healthy.xml"), "-AsJson")
Assert-Equal $r.ExitCode 0 "healthy json: exit 0"
$j = ConvertTo-JsonObject $r.Output
Assert-True ($null -ne $j) "healthy json: bisa di-parse"
if ($null -ne $j) {
    Assert-Equal $j.BatteryCount 1 "healthy json: BatteryCount 1"
    Assert-Equal $j.Batteries[0].HealthPercent 92.6 "healthy json: HealthPercent 92,6"
    Assert-Equal $j.Batteries[0].Status "Good" "healthy json: Status Good"
    Assert-Equal $j.Batteries[0].CycleCount 120 "healthy json: CycleCount 120"
    Assert-Equal $j.EstimatedRuntime "06:30" "healthy json: EstimatedRuntime 06:30"
    Assert-Equal $j.EstimateSource "BatteryLifeEstimates" "healthy json: EstimateSource"
    Assert-Equal $j.OverallHealth 92.6 "healthy json: OverallHealth 92,6"
}

# --- 3. Fixture aus: estimasi fallback dari laju drain ---
$r = Invoke-Report @("-ReportPath", (Join-Path $fixtureDir "degraded.xml"))
Assert-Equal $r.ExitCode 0 "degraded: exit 0"
Assert-Match $r.Output "50\.0% \(Poor\)" "degraded: kesehatan 50,0% Poor"
Assert-Match $r.Output "850" "degraded: cycle count 850 tampil"
Assert-Match $r.Output "02:40" "degraded: estimasi fallback dari drain rate (02:40)"
Assert-Match $r.Output "BatteryUsage drain rate" "degraded: sumber estimasi = drain rate"
Assert-Match $r.Output "9000 mW" "degraded: laju pemakaian 9000 mW"

# --- 4. Fixture aus: JSON ---
$r = Invoke-Report @("-ReportPath", (Join-Path $fixtureDir "degraded.xml"), "-AsJson")
$j = ConvertTo-JsonObject $r.Output
Assert-True ($null -ne $j) "degraded json: bisa di-parse"
if ($null -ne $j) {
    Assert-Equal $j.Batteries[0].HealthPercent 50 "degraded json: HealthPercent 50"
    Assert-Equal $j.Batteries[0].Status "Poor" "degraded json: Status Poor"
    Assert-Equal $j.DrainRateMw 9000 "degraded json: DrainRateMw 9000"
    Assert-Equal $j.CapacityTrend.ChangePercent -48.9 "degraded json: tren kapasitas -48,9%"
}

# --- 5. Dua baterai: agregat ---
$r = Invoke-Report @("-ReportPath", (Join-Path $fixtureDir "twobattery.xml"), "-AsJson")
Assert-Equal $r.ExitCode 0 "twobattery: exit 0"
$j = ConvertTo-JsonObject $r.Output
Assert-True ($null -ne $j) "twobattery json: bisa di-parse"
if ($null -ne $j) {
    Assert-Equal $j.BatteryCount 2 "twobattery json: BatteryCount 2"
    Assert-Equal $j.OverallHealth 91.9 "twobattery json: OverallHealth 91,9 (agregat)"
    Assert-Equal $j.EstimatedRuntime "04:15" "twobattery json: EstimatedRuntime 04:15"
}

# --- 6. CSV export ---
$csvPath = Join-Path ([System.IO.Path]::GetTempPath()) "battery-smoke-test.csv"
if (Test-Path $csvPath) { Remove-Item $csvPath -Force }
$r = Invoke-Report @("-ReportPath", (Join-Path $fixtureDir "healthy.xml"), "-ExportCsv", $csvPath, "-Quiet")
Assert-Equal $r.ExitCode 0 "csv: exit 0"
Assert-True (Test-Path $csvPath) "csv: file dibuat"
if (Test-Path $csvPath) {
    $csv = Import-Csv $csvPath
    Assert-Equal $csv.Count 1 "csv: 1 baris data"
    Assert-Equal $csv[0].HealthPercent "92.6" "csv: HealthPercent 92,6"
    Assert-Equal $csv[0].Status "Good" "csv: Status Good"
    Remove-Item $csvPath -Force
}

# --- 7. Tidak ada baterai -> exit 1 ---
$r = Invoke-Report @("-ReportPath", (Join-Path $fixtureDir "nobattery.xml"))
Assert-Equal $r.ExitCode 1 "nobattery: exit 1"
Assert-Match $r.Output "Tidak ada baterai" "nobattery: pesan jelas"

# --- 8. File tidak ada -> exit 2 ---
$r = Invoke-Report @("-ReportPath", (Join-Path $fixtureDir "tidak-ada.xml"))
Assert-Equal $r.ExitCode 2 "file hilang: exit 2"

# --- 9. XML bukan laporan baterai -> exit 2 ---
$badXml = Join-Path ([System.IO.Path]::GetTempPath()) "battery-smoke-bad.xml"
Set-Content -LiteralPath $badXml -Value "<html><body>bukan laporan</body></html>" -Encoding UTF8
$r = Invoke-Report @("-ReportPath", $badXml)
Assert-Equal $r.ExitCode 2 "xml salah: exit 2"
Remove-Item $badXml -Force

# --- 10. Opsi tidak dikenal -> PowerShell sendiri exit 1 (parameter binding) ---
$r = Invoke-Report @("-ReportPath", (Join-Path $fixtureDir "healthy.xml"), "-Ngawur")
Assert-Equal $r.ExitCode 1 "opsi ngawur: exit 1 (parameter binding PowerShell)"

# --- 11. Jalur generate via mock powercfg ---
$oldPath = $env:PATH
$oldMock = $env:BATTERY_MOCK
$oldFail = $env:BATTERY_MOCK_FAIL
try {
    $env:PATH = $mockbinDir + [System.IO.Path]::PathSeparator + $env:PATH
    $env:BATTERY_MOCK = "degraded"
    $env:BATTERY_MOCK_FAIL = "0"
    $r = Invoke-Report @()
    Assert-Equal $r.ExitCode 0 "mock powercfg: exit 0"
    Assert-Match $r.Output "50\.0% \(Poor\)" "mock powercfg: laporan degraded ter-generate + terbaca"

    $env:BATTERY_MOCK_FAIL = "1"
    $r = Invoke-Report @()
    Assert-Equal $r.ExitCode 2 "mock powercfg gagal: exit 2"

    $env:BATTERY_MOCK_FAIL = "0"
    $env:BATTERY_MOCK = "healthy"
    $xmlKeep = Join-Path ([System.IO.Path]::GetTempPath()) "battery-smoke-keep.xml"
    if (Test-Path $xmlKeep) { Remove-Item $xmlKeep -Force }
    $r = Invoke-Report @("-XmlPath", $xmlKeep)
    Assert-Equal $r.ExitCode 0 "mock powercfg + XmlPath: exit 0"
    Assert-True (Test-Path $xmlKeep) "mock powercfg + XmlPath: XML disimpan"
    if (Test-Path $xmlKeep) {
        Assert-Match (Get-Content -LiteralPath $xmlKeep -Raw) "BatteryReport" "mock powercfg + XmlPath: isi XML benar"
        Remove-Item $xmlKeep -Force
    }
} finally {
    $env:PATH = $oldPath
    $env:BATTERY_MOCK = $oldMock
    $env:BATTERY_MOCK_FAIL = $oldFail
}

# --- 12. powercfg tidak ada -> exit 2 ---
$r = Invoke-Report @()
Assert-Equal $r.ExitCode 2 "tanpa powercfg: exit 2"
Assert-Match $r.Output "powercfg tidak ditemukan" "tanpa powercfg: pesan jelas"

Write-Host ""
Write-Host ("Hasil: {0} lolos, {1} gagal" -f $script:passed, $script:failed)
if ($script:failed -gt 0) { exit 1 }
exit 0
