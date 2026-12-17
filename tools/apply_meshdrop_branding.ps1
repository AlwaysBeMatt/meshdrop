# Terapkan branding MeshDrop ke scaffold windows/ hasil `flutter create`.
# Jalankan dari root repo SETELAH folder windows/ tergenerate lengkap:
#   powershell -ExecutionPolicy Bypass -File tools/apply_meshdrop_branding.ps1
# Script gagal keras (throw) bila pola template tidak ditemukan, supaya
# perubahan template Flutter tidak lolos diam-diam jadi exe bernama lama.
$ErrorActionPreference = "Stop"

function Replace-Required($Path, $Pattern, $Replacement, $Label) {
  if (-not (Test-Path $Path)) { throw "Tidak ada $Path ($Label). Generate scaffold windows/ dulu." }
  $text = Get-Content -Raw $Path
  if ($text -notmatch $Pattern) { throw "Pola $Label tidak ditemukan di $Path - template berubah, cek manual." }
  $text = [regex]::Replace($text, $Pattern, $Replacement)
  Set-Content -NoNewline -Path $Path -Value $text
  Write-Host "OK $Label"
}

# 1) Nama binary: MeshDrop.exe
Replace-Required "windows/CMakeLists.txt" 'set\(BINARY_NAME "[^"]+"\)' 'set(BINARY_NAME "MeshDrop")' "BINARY_NAME"

# 2) Metadata Runner.rc (tampil di Properties / SmartScreen)
foreach ($key in @("FileDescription", "ProductName", "InternalName")) {
  Replace-Required "windows/runner/Runner.rc" ('VALUE "' + $key + '", "[^"]*"') ('VALUE "' + $key + '", "MeshDrop"') $key
}
# OriginalFilename mengikuti nama exe bila ada di template
$rc = Get-Content -Raw "windows/runner/Runner.rc"
if ($rc -match 'VALUE "OriginalFilename", "[^"]*"') {
  $rc = [regex]::Replace($rc, 'VALUE "OriginalFilename", "[^"]*"', 'VALUE "OriginalFilename", "MeshDrop.exe"')
  Set-Content -NoNewline -Path "windows/runner/Runner.rc" -Value $rc
  Write-Host "OK OriginalFilename"
}

# 3) Judul window di main.cpp: Create(L"...", ...)
Replace-Required "windows/runner/main.cpp" 'Create\(L"[^"]+"' 'Create(L"MeshDrop"' "judul window main.cpp"

# 4) Ikon: pakai app_icon.ico hasil flutter_launcher_icons / paket Rio
#    bila sudah ada di repo; jangan timpa dengan ikon Flutter bawaan.
if (Test-Path "assets/icon/meshdrop_icon.png") {
  Write-Host "Logo master ada. Untuk regenerasi ikon resmi jalankan: dart run flutter_launcher_icons"
}
Write-Host "Branding MeshDrop diterapkan. Build: flutter build windows --release -> MeshDrop.exe"
