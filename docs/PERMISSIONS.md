# Permission & Setup Platform — LAN File Drop & Clipboard Mesh

Bagian Aoi. Port discovery UDP **53318**, server lokal TCP port dinamis
(sesuai `ARCHITECTURE.md`). Ganti `<applicationId>` dengan applicationId
proyek final dari Raphael.

## Android — `android/app/src/main/AndroidManifest.xml`

```xml
<manifest xmlns:android="http://schemas.android.com/apk/res/android">
    <!-- Server lokal + discovery LAN -->
    <uses-permission android:name="android.permission.INTERNET" />
    <uses-permission android:name="android.permission.ACCESS_NETWORK_STATE" />
    <uses-permission android:name="android.permission.ACCESS_WIFI_STATE" />
    <!-- Wajib agar paket multicast mDNS tidak dibuang Wi-Fi driver.
         Lock-nya sendiri dipegang selama discovery aktif (lihat catatan). -->
    <uses-permission android:name="android.permission.CHANGE_WIFI_MULTICAST_STATE" />

    <!-- TIDAK meminta READ_EXTERNAL_STORAGE / MANAGE_EXTERNAL_STORAGE:
         file masuk lewat Share Sheet / SAF, file diterima ditulis ke
         folder pilihan pengguna atau app-specific storage. -->

    <application ...>
        <activity
            android:name=".MainActivity"
            android:exported="true"
            android:launchMode="singleTop"
            ...>
            <intent-filter>
                <action android:name="android.intent.action.MAIN" />
                <category android:name="android.intent.category.LAUNCHER" />
            </intent-filter>

            <!-- Terima teks dari Share Sheet -->
            <intent-filter>
                <action android:name="android.intent.action.SEND" />
                <category android:name="android.intent.category.DEFAULT" />
                <data android:mimeType="text/*" />
            </intent-filter>

            <!-- Terima satu file apa pun dari Share Sheet -->
            <intent-filter>
                <action android:name="android.intent.action.SEND" />
                <category android:name="android.intent.category.DEFAULT" />
                <data android:mimeType="*/*" />
            </intent-filter>

            <!-- Terima banyak file sekaligus -->
            <intent-filter>
                <action android:name="android.intent.action.SEND_MULTIPLE" />
                <category android:name="android.intent.category.DEFAULT" />
                <data android:mimeType="*/*" />
            </intent-filter>
        </activity>

        <!-- Wajib untuk super_clipboard menulis gambar/data kustom
             ke clipboard Android. -->
        <provider
            android:name="com.superlist.super_native_extensions.DataProvider"
            android:authorities="<applicationId>.SuperClipboardDataProvider"
            android:exported="true"
            android:grantUriPermissions="true" />
    </application>
</manifest>
```

Catatan Android:

- `launchMode="singleTop"` penting agar share saat aplikasi hidup masuk
  lewat `getMediaStream()`, bukan membuat Activity kedua.
- Multicast lock: permission di atas hanya izinnya. Lock runtime
  (`WifiManager.MulticastLock`) harus di-acquire selama discovery aktif
  dan di-release saat berhenti, kalau tidak mDNS sering diam di sebagian
  perangkat. Ini perlu dicek: apakah `bonsoir_android` sudah memegang lock
  sendiri — kalau belum, perlu method channel kecil (usulan untuk Hana/
  Raphael, di luar modul platform ini).
- `minSdk` minimal 23 untuk super_clipboard; NDK dibutuhkan saat build
  (diunduh otomatis bila belum ada, ukurannya besar).
- Android 10+ membatasi akses clipboard hanya untuk aplikasi foreground /
  default IME. Jadi sinkronisasi clipboard dari Android hanya andal saat
  aplikasi terbuka di depan; ini batasan OS, bukan bug. Catat di README.

## Windows

- Saat pertama kali server lokal bind, Windows Defender Firewall akan
  meminta izin. Pengguna harus mengizinkan untuk jaringan **Private**.
  Bila terlanjur ditolak: Windows Security → Firewall & network protection
  → Allow an app through firewall → centang aplikasi (Private).
- Rule manual (admin, opsional) untuk discovery:
  `netsh advfirewall firewall add rule name="LAN Mesh Discovery" dir=in action=allow protocol=UDP localport=53318 profile=private`
- Port TCP server dinamis, jadi rule per-port tidak praktis; izin per
  aplikasi (prompt pertama) adalah jalur yang benar.
- Ikon tray menerima `.png` maupun `.ico` (tray_manager 0.9.x).

## Linux

- Umumnya tidak ada prompt firewall. Bila `ufw` aktif:
  `sudo ufw allow 53318/udp` dan izinkan port TCP dinamis aplikasi,
  atau batasi ke subnet LAN: `sudo ufw allow from 192.168.0.0/16`.
- Build tray_manager butuh: `sudo apt-get install libgtk-3-dev libx11-dev libxi-dev`
- Ikon tray = StatusNotifierItem. GNOME memerlukan ekstensi AppIndicator
  (Ubuntu sudah mengaktifkannya secara bawaan); KDE Plasma langsung bisa.
  Klik ikon tidak dilaporkan di Linux, semua aksi lewat menu konteks.
- mDNS memakai Avahi bila tersedia; fallback UDP broadcast tetap jalan
  tanpa Avahi.

## Semua platform

- Aplikasi hanya bekerja di LAN yang sama; jaringan tamu / AP isolation
  pada router akan memblokir discovery antar perangkat.
- Tidak ada akun, tidak ada server internet: jangan buka port ini ke
  internet (port forwarding) karena protokolnya dirancang untuk LAN
  tepercaya dengan pairing/trusted peer.
