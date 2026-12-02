<#
.SYNOPSIS
    Ringkas laporan baterai Windows (powercfg /batteryreport) dari CLI.

.DESCRIPTION
    Get-BatteryReport.ps1 membaca laporan XML yang dihasilkan
    `powercfg /batteryreport /xml` lalu menampilkan ringkasan yang enak
    dibaca: kesehatan baterai (FullCharge / Design), jumlah siklus,
    dan estimasi durasi pemakaian.

    Secara default script menjalankan `powercfg` sendiri untuk membuat
    laporan baru di file sementara. Kalau laporan XML sudah ada, pakai
    -ReportPath supaya tidak menjalankan powercfg lagi.

    Estimasi durasi diambil dari entri BatteryLifeEstimates terbaru
    (periode Active) kalau ada; kalau tidak ada, dihitung dari laju
    pemakaian di BatteryUsage (mWh yang terpakai per jam).

    Status kesehatan (aturan umum, bukan dari Windows):
      >= 80%  Good   - masih sehat
      >= 60%  Fair   - mulai menurun
      <  60%  Poor   - sebaiknya diganti

    Exit code: 0 = laporan terbaca dan ada baterai, 1 = tidak ada baterai
    terdeteksi, 2 = error (powercfg gagal / XML tidak bisa dibaca /
    pemakaian salah).

.PARAMETER ReportPath
    Path ke file XML laporan baterai yang sudah ada (hasil
    `powercfg /batteryreport /xml`). Kalau diisi, powercfg tidak dijalankan.

.PARAMETER XmlPath
    Kalau laporan dibuat baru lewat powercfg, simpan XML-nya di path ini
    (bukan file sementara yang langsung dihapus).

.PARAMETER AsJson
    Keluarkan hasil sebagai JSON, bukan tabel.

.PARAMETER ExportCsv
    Tulis ringkasan per baterai ke file CSV di path ini.

.PARAMETER Quiet
    Jangan tampilkan tabel (berguna kalau hanya butuh JSON/CSV).

.EXAMPLE
    .\Get-BatteryReport.ps1

    Buat laporan baru lewat powercfg lalu tampilkan tabel ringkasan.

.EXAMPLE
    .\Get-BatteryReport.ps1 -ReportPath .\battery-report.xml -AsJson

    Baca laporan XML yang sudah ada, keluarkan JSON.

.NOTES
    Butuh Windows + powercfg untuk membuat laporan baru. Membaca file XML
    yang sudah ada bisa di mana saja (termasuk PowerShell di Linux).
    Script ini hanya membaca; tidak mengubah pengaturan apa pun.
#>
[CmdletBinding()]
param(
    [string]$ReportPath = "",
    [string]$XmlPath = "",
    [switch]$AsJson,
    [string]$ExportCsv = "",
    [switch]$Quiet
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = "Stop"

function Get-NodeText {
    param($Node, [string]$Name)
    if ($null -eq $Node) { return "" }
    $child = $Node.SelectSingleNode($Name)
    if ($null -eq $child) { return "" }
    return $child.InnerText.Trim()
}

function ConvertTo-IntOrNull {
    param([string]$Text)
    if ([string]::IsNullOrWhiteSpace($Text)) { return $null }
    $digits = $Text -replace "[^0-9]", ""
    if ([string]::IsNullOrWhiteSpace($digits)) { return $null }
    $value = 0
    if ([int]::TryParse($digits, [ref]$value)) { return $value }
    return $null
}

function ConvertTo-TimeSpanOrNull {
    param([string]$Text)
    if ([string]::IsNullOrWhiteSpace($Text)) { return $null }
    $ts = New-Object TimeSpan
    if ([TimeSpan]::TryParse($Text.Trim(), [ref]$ts)) { return $ts }
    return $null
}

function Format-TimeSpan {
    param($Ts)
    if ($null -eq $Ts) { return "n/a" }
    $totalHours = [int][Math]::Floor($Ts.TotalHours)
    return ("{0:D2}:{1:D2}" -f $totalHours, $Ts.Minutes)
}

function Get-HealthStatus {
    param([double]$Percent)
    if ($Percent -ge 80) { return "Good" }
    if ($Percent -ge 60) { return "Fair" }
    return "Poor"
}

# --- Tentukan file XML yang dipakai ---
$xmlFile = $ReportPath
$tempFile = $null
try {
    if ([string]::IsNullOrWhiteSpace($xmlFile)) {
        $powercfg = Get-Command powercfg -ErrorAction SilentlyContinue
        if ($null -eq $powercfg) {
            Write-Error "powercfg tidak ditemukan. Jalankan di Windows, atau beri -ReportPath ke file XML laporan yang sudah ada." -ErrorAction Continue
            exit 2
        }
        if ([string]::IsNullOrWhiteSpace($XmlPath)) {
            $tempFile = [System.IO.Path]::Combine([System.IO.Path]::GetTempPath(), "battery-report-$([Guid]::NewGuid().ToString('N')).xml")
            $xmlFile = $tempFile
        } else {
            $xmlFile = $XmlPath
        }
        Write-Verbose "Membuat laporan baterai: powercfg /batteryreport /xml /output $xmlFile"
        & powercfg /batteryreport /xml /output $xmlFile | Out-Null
        if ($LASTEXITCODE -ne 0) {
            Write-Error "powercfg gagal (exit code $LASTEXITCODE)." -ErrorAction Continue
            exit 2
        }
    }

    if (-not (Test-Path -LiteralPath $xmlFile)) {
        Write-Error "File laporan tidak ditemukan: $xmlFile" -ErrorAction Continue
        exit 2
    }

    try {
        [xml]$report = Get-Content -LiteralPath $xmlFile -Raw
    } catch {
        Write-Error "File XML tidak bisa dibaca: $($_.Exception.Message)" -ErrorAction Continue
        exit 2
    }

    $root = $report.SelectSingleNode("BatteryReport")
    if ($null -eq $root) {
        Write-Error "File ini bukan laporan baterai powercfg (node <BatteryReport> tidak ada)." -ErrorAction Continue
        exit 2
    }

    # --- Baterai terpasang ---
    # Pakai SelectSingleNode/SelectNodes, bukan akses properti langsung:
    # di bawah Set-StrictMode, properti anak XML yang tidak ada melempar.
    $batteryNodes = @()
    $installed = $root.SelectSingleNode("InstalledBatteries")
    if ($null -ne $installed) {
        $batteryNodes = @($installed.SelectNodes("Battery"))
    }
    if ($batteryNodes.Count -eq 0) {
        Write-Error "Tidak ada baterai terdeteksi di laporan ini." -ErrorAction Continue
        exit 1
    }

    $batteries = @()
    $totalDesign = 0
    $totalFull = 0
    foreach ($b in $batteryNodes) {
        $design = ConvertTo-IntOrNull (Get-NodeText $b "DesignCapacity")
        $full = ConvertTo-IntOrNull (Get-NodeText $b "FullChargeCapacity")
        $cycles = ConvertTo-IntOrNull (Get-NodeText $b "CycleCount")
        $name = Get-NodeText $b "Id"
        if ([string]::IsNullOrWhiteSpace($name)) {
            $manufacturer = Get-NodeText $b "Manufacturer"
            if ([string]::IsNullOrWhiteSpace($manufacturer)) { $manufacturer = "Unknown" }
            $name = $manufacturer
        }
        $health = $null
        $status = "n/a"
        if ($null -ne $design -and $design -gt 0 -and $null -ne $full) {
            $health = [Math]::Round(($full / $design) * 100, 1)
            $status = Get-HealthStatus $health
            $totalDesign += $design
            $totalFull += $full
        }
        $batteries += [pscustomobject]@{
            Name            = $name
            Manufacturer    = Get-NodeText $b "Manufacturer"
            Chemistry       = Get-NodeText $b "Chemistry"
            DesignCapacity  = $design
            FullCharge      = $full
            HealthPercent   = $health
            Status          = $status
            CycleCount      = $cycles
        }
    }

    $overallHealth = $null
    if ($totalDesign -gt 0) {
        $overallHealth = [Math]::Round(($totalFull / $totalDesign) * 100, 1)
    }

    # --- Estimasi durasi: BatteryLifeEstimates dulu, fallback laju drain ---
    $estimated = $null
    $estimateSource = "n/a"
    $estimatesNode = $root.SelectSingleNode("BatteryLifeEstimates")
    if ($null -ne $estimatesNode) {
        $allEstimates = @($estimatesNode.SelectNodes("Entry"))
        $estimates = @($allEstimates | Where-Object { (Get-NodeText $_ "Period") -eq "Active" })
        if ($estimates.Count -eq 0) {
            $estimates = $allEstimates
        }
        if ($estimates.Count -gt 0) {
            $latest = $estimates[$estimates.Count - 1]
            $estimated = ConvertTo-TimeSpanOrNull (Get-NodeText $latest "EstimatedDuration")
            if ($null -ne $estimated) { $estimateSource = "BatteryLifeEstimates" }
        }
    }
    $drainRateMw = $null
    $usageNode = $root.SelectSingleNode("BatteryUsage")
    if ($null -eq $estimated -and $null -ne $usageNode) {
        $totalEnergy = 0
        $totalHours = 0.0
        foreach ($entry in @($usageNode.SelectNodes("Entry"))) {
            if ((Get-NodeText $entry "Source") -ne "Battery") { continue }
            $energy = ConvertTo-IntOrNull (Get-NodeText $entry "EnergyDrained")
            $dur = ConvertTo-TimeSpanOrNull (Get-NodeText $entry "Duration")
            if ($null -ne $energy -and $null -ne $dur -and $dur.TotalHours -gt 0) {
                $totalEnergy += $energy
                $totalHours += $dur.TotalHours
            }
        }
        if ($totalHours -gt 0 -and $totalEnergy -gt 0 -and $totalFull -gt 0) {
            $drainRateMw = [int][Math]::Round($totalEnergy / $totalHours)
            $estimated = [TimeSpan]::FromHours($totalFull / $drainRateMw)
            $estimateSource = "BatteryUsage drain rate"
        }
    }

    # --- Tren kapasitas dari BatteryCapacityHistory ---
    $capacityTrend = $null
    $historyNode = $root.SelectSingleNode("BatteryCapacityHistory")
    if ($null -ne $historyNode) {
        $history = @($historyNode.SelectNodes("Entry"))
        if ($history.Count -ge 2) {
            $first = ConvertTo-IntOrNull (Get-NodeText $history[0] "FullChargeCapacity")
            $last = ConvertTo-IntOrNull (Get-NodeText $history[$history.Count - 1] "FullChargeCapacity")
            $firstDate = Get-NodeText $history[0] "StartTime"
            $lastDate = Get-NodeText $history[$history.Count - 1] "StartTime"
            if ($null -ne $first -and $null -ne $last -and $first -gt 0) {
                $change = [Math]::Round((($last - $first) / $first) * 100, 1)
                $capacityTrend = [pscustomobject]@{
                    From           = $firstDate
                    To             = $lastDate
                    FirstFullCharge = $first
                    LastFullCharge  = $last
                    ChangePercent   = $change
                }
            }
        }
    }

    $result = [pscustomobject]@{
        Batteries        = $batteries
        BatteryCount     = $batteries.Count
        OverallHealth    = $overallHealth
        OverallStatus    = if ($null -ne $overallHealth) { Get-HealthStatus $overallHealth } else { "n/a" }
        EstimatedRuntime = if ($null -ne $estimated) { Format-TimeSpan $estimated } else { "n/a" }
        EstimateSource   = $estimateSource
        DrainRateMw      = $drainRateMw
        CapacityTrend    = $capacityTrend
    }

    if ($ExportCsv -ne "") {
        $csvRows = @()
        foreach ($b in $batteries) {
            $csvRows += [pscustomobject]@{
                Name           = $b.Name
                Manufacturer   = $b.Manufacturer
                Chemistry      = $b.Chemistry
                DesignCapacity = $b.DesignCapacity
                FullCharge     = $b.FullCharge
                HealthPercent  = $b.HealthPercent
                Status         = $b.Status
                CycleCount     = $b.CycleCount
            }
        }
        $csvRows | Export-Csv -LiteralPath $ExportCsv -NoTypeInformation -Encoding UTF8
    }

    if ($AsJson) {
        $result | ConvertTo-Json -Depth 4
    } elseif (-not $Quiet) {
        $tableRows = @()
        foreach ($b in $batteries) {
            $tableRows += [pscustomobject]@{
                Battery  = $b.Name
                Health   = if ($null -ne $b.HealthPercent) { "{0:0.0}% ({1})" -f $b.HealthPercent, $b.Status } else { "n/a" }
                Design   = if ($null -ne $b.DesignCapacity) { "$($b.DesignCapacity) mWh" } else { "n/a" }
                Full     = if ($null -ne $b.FullCharge) { "$($b.FullCharge) mWh" } else { "n/a" }
                Cycles   = if ($null -ne $b.CycleCount) { $b.CycleCount } else { "n/a" }
            }
        }
        $tableRows | Format-Table -AutoSize | Out-String -Width 200 | Write-Host
        Write-Host ""
        Write-Host ("Baterai: {0}  |  Kesehatan keseluruhan: {1}" -f $result.BatteryCount,
            $(if ($null -ne $result.OverallHealth) { "{0:0.0}% ({1})" -f $result.OverallHealth, $result.OverallStatus } else { "n/a" }))
        Write-Host ("Estimasi durasi pemakaian: {0}  (sumber: {1})" -f $result.EstimatedRuntime, $result.EstimateSource)
        if ($null -ne $result.DrainRateMw) {
            Write-Host ("Laju pemakaian rata-rata: {0} mW" -f $result.DrainRateMw)
        }
        if ($null -ne $result.CapacityTrend) {
            $t = $result.CapacityTrend
            Write-Host ("Tren kapasitas: {0} mWh ({1}) -> {2} mWh ({3}), perubahan {4}%" -f
                $t.FirstFullCharge, $t.From, $t.LastFullCharge, $t.To, $t.ChangePercent)
        }
    }
    exit 0
} finally {
    if ($null -ne $tempFile -and (Test-Path -LiteralPath $tempFile)) {
        Remove-Item -LiteralPath $tempFile -Force -ErrorAction SilentlyContinue
    }
}
