import 'dart:io';

import 'package:tray_manager/tray_manager.dart';

/// Integrasi system tray desktop (Windows/Linux) memakai API native
/// tray_manager 0.9.x (bukan `legacy.dart` yang deprecated).
///
/// Syarat versi: Flutter >= 3.50 / Dart ^3.14. Di Linux ikon adalah
/// StatusNotifierItem: GNOME butuh ekstensi AppIndicator (Ubuntu sudah
/// mengaktifkannya), KDE Plasma dan kebanyakan desktop lain langsung bisa.
/// Klik ikon tidak dilaporkan di Linux — panel membuka menu sendiri —
/// jadi semua aksi wajib tersedia lewat menu konteks.
///
/// Objek [TrayIcon] harus dipertahankan referensinya selama ikon tampil;
/// [dispose] melepasnya.
class TrayService {
  TrayService({
    required this.onShowWindow,
    required this.onToggleClipboardMesh,
    required this.onExit,
    this.iconAsset = 'assets/tray_icon.png',
    this.tooltip = 'MeshDrop',
  });

  final void Function() onShowWindow;

  /// Dipanggil dengan nilai baru toggle "Live Clipboard Mesh".
  final void Function(bool enabled) onToggleClipboardMesh;

  final void Function() onExit;

  /// Asset ikon tray. Windows menerima .png maupun .ico pada 0.9.x.
  final String iconAsset;
  final String tooltip;

  TrayIcon? _trayIcon;
  MenuItem? _clipboardItem;
  bool _clipboardEnabled = false;

  bool get isSupported => Platform.isWindows || Platform.isLinux;
  bool get clipboardEnabled => _clipboardEnabled;

  /// Pasang ikon + menu. No-op di platform non-desktop.
  void init({required bool clipboardEnabled}) {
    if (!isSupported || _trayIcon != null) return;
    _clipboardEnabled = clipboardEnabled;

    final trayIcon = TrayIcon.create();
    if (trayIcon == null) return;
    _trayIcon = trayIcon;

    trayIcon.icon = ImageAsset.fromAsset(iconAsset);
    trayIcon.setTooltip(tooltip);

    final menu = Menu.create();
    if (menu != null) {
      final showItem = MenuItem.createWithLabelAndType(
        'Tampilkan jendela',
        MenuItemType.normal,
      );
      showItem?.addListener((event) {
        if (event is MenuItemClickedEvent) onShowWindow();
      });
      if (showItem != null) menu.addItem(showItem);

      final clipboardItem = MenuItem.createWithLabelAndType(
        'Live Clipboard Mesh',
        MenuItemType.checkbox,
      );
      _clipboardItem = clipboardItem;
      if (clipboardItem != null) {
        // Klik tidak mengubah state checkbox secara otomatis di API native;
        // kita yang membalik dan menulis balik state-nya.
        clipboardItem.state =
            _clipboardEnabled ? MenuItemState.checked : MenuItemState.unchecked;
        clipboardItem.addListener((event) {
          if (event is MenuItemClickedEvent) {
            setClipboardEnabled(!_clipboardEnabled);
            onToggleClipboardMesh(_clipboardEnabled);
          }
        });
        menu.addItem(clipboardItem);
      }

      menu.addSeparator();

      final exitItem = MenuItem.createWithLabelAndType(
        'Keluar',
        MenuItemType.normal,
      );
      exitItem?.addListener((event) {
        if (event is MenuItemClickedEvent) onExit();
      });
      if (exitItem != null) menu.addItem(exitItem);

      trayIcon.setContextMenu(menu);
      // Tanpa trigger ini menu tidak akan terbuka (default: none).
      trayIcon.setContextMenuTrigger(ContextMenuTrigger.rightClicked);
    }

    trayIcon.addListener((event) {
      if (event is TrayIconClickedEvent ||
          event is TrayIconDoubleClickedEvent) {
        onShowWindow();
      }
    });

    trayIcon.setVisible(true);
  }

  /// Tandai ada permintaan pairing masuk lewat tooltip tray
  /// (Poin 3). Membawa jendela ke depan belum bisa: window_manager
  /// belum terpasang di pubspec v0.2.5, jadi ini tanda yang jujur
  /// sampai integrasi window selesai (Raphael/Rio).
  void notifyPairingRequest(String deviceName) {
    _trayIcon?.setTooltip(
      'MeshDrop — $deviceName minta pairing, buka aplikasi',
    );
  }

  /// Kembalikan tooltip tray setelah pairing selesai/ditolak.
  void clearPairingNotification() {
    _trayIcon?.setTooltip(tooltip);
  }

  /// Sinkronkan checkbox tray bila toggle diubah dari UI utama.
  void setClipboardEnabled(bool enabled) {
    _clipboardEnabled = enabled;
    final item = _clipboardItem;
    if (item != null) {
      item.state = enabled ? MenuItemState.checked : MenuItemState.unchecked;
    }
  }

  void dispose() {
    _trayIcon?.dispose();
    _trayIcon = null;
    _clipboardItem = null;
  }
}
