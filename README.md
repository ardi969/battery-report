# battery-report

Ringkas laporan baterai Windows (`powercfg /batteryreport`) dari CLI:
kesehatan baterai, jumlah siklus, dan estimasi durasi pemakaian — tanpa
membuka file HTML yang dihasilkan `powercfg`.

## Cara pakai

```powershell
# Buat laporan baru lewat powercfg, tampilkan tabel ringkasan
.\Get-BatteryReport.ps1

# Baca laporan XML yang sudah ada
.\Get-BatteryReport.ps1 -ReportPath .\battery-report.xml

# Keluarkan JSON (buat diolah script lain)
.\Get-BatteryReport.ps1 -AsJson

# Simpan ringkasan per baterai ke CSV
.\Get-BatteryReport.ps1 -ExportCsv .\baterai.csv

# Simpan XML laporan yang di-generate (bukan file sementara)
.\Get-BatteryReport.ps1 -XmlPath .\battery-report.xml
```

Contoh output:

```
Battery       Health        Design      Full        Cycles
-------       ------        ------      ----        ------
SMP-BATT-01   92.6% (Good)  56160 mWh  52000 mWh  120

Baterai: 1  |  Kesehatan keseluruhan: 92.6% (Good)
Estimasi durasi pemakaian: 06:30  (sumber: BatteryLifeEstimates)
Tren kapasitas: 55000 mWh (2026-06-01 00:00:00) -> 52000 mWh (2026-12-01 00:00:00), perubahan -5.5%
```

## Yang dilaporkan

- **Kesehatan** per baterai: `FullChargeCapacity / DesignCapacity`.
  Status mengikuti aturan umum: `>= 80%` Good, `>= 60%` Fair,
  `< 60%` Poor. Kesehatan keseluruhan dihitung dari total kapasitas
  semua baterai (bukan rata-rata persen).
- **Estimasi durasi pemakaian**: diambil dari entri
  `BatteryLifeEstimates` terbaru (periode Active) kalau ada; kalau
  tidak ada, dihitung dari laju pemakaian di `BatteryUsage`
  (mWh terpakai per jam saat memakai baterai).
- **Tren kapasitas**: kapasitas full-charge pertama vs terakhir dari
  `BatteryCapacityHistory`, kalau datanya ada.

## Exit code

| Kode | Arti |
| --- | --- |
| 0 | Laporan terbaca, ada baterai |
| 1 | Tidak ada baterai terdeteksi di laporan |
| 2 | Error (powercfg gagal / XML tidak bisa dibaca / pemakaian salah) |

## Catatan

- Membuat laporan baru butuh Windows + `powercfg` (tidak butuh admin).
  Membaca file XML yang sudah ada bisa di mana saja, termasuk
  PowerShell di Linux — lihat `tests/smoke.ps1`.
- Script ini hanya membaca; tidak mengubah pengaturan apa pun.
- Ambang status Good/Fair/Poor adalah aturan umum, bukan angka resmi
  dari Windows.
- **Belum diuji di Windows asli** — baru parsing XML + logika yang
  diuji dengan fixture dan mock `powercfg` di PowerShell 7.4.6 Linux
  (lihat `tests/`). Struktur XML fixture mengikuti format laporan
  `powercfg /batteryreport /xml` yang sebenarnya, tapi bagian
  opsional yang hilang ditangani dengan aman (diabaikan).

## Test

```powershell
pwsh ./tests/smoke.ps1
```

Smoke test memakai 4 fixture XML (sehat, aus, tanpa baterai, dua
baterai) dan mock `powercfg` di `tests/mockbin/` — tidak butuh Windows.

## Lisensi

MIT — lihat `LICENSE`.
