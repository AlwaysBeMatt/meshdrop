# Logo Final MeshDrop — Paket Integrasi Rio

Status: FINAL, di-approve Matt ("yaya boleh", dilaporkan Raphael
2026-12-17). Menggantikan logo draf di paket Poin 1 Rio.

Path siap tempel ke root repo (timpa file lama):
- `assets/icon/meshdrop_icon.png` — master 1024x1024 (sumber
  `flutter_launcher_icons` di pubspec Poin 1)
- `assets/tray_icon.png` — 256x256 dari master final (asset tray)
- `windows/runner/resources/app_icon.ico` — ico Windows multi-size
- `android/app/src/main/res/mipmap-{mdpi,hdpi,xhdpi,xxhdpi,xxxhdpi}/ic_launcher.png`
  — 48/72/96/144/192
- `web/favicon.png` — 48x48 (bila scaffold web dipakai)
- `assets/tray/meshdrop_{16,24,32,48}x*.png` — tray kecil cadangan
- `assets/favicon/meshdrop_{16,32,48}x*.png` — favicon cadangan

Catatan integrasi:
- Bila `dart run flutter_launcher_icons` dijalankan, ico+mipmap akan
  diregenerate dari master final yang sama — hasil harus setara.
- Belum ada klaim build/CI lolos; verifikasi ikon tampil benar di
  exe/taskbar/tray masuk smoke test runtime.
