import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';
import 'package:web_socket_channel/io.dart';
import 'package:web_socket_channel/web_socket_channel.dart';
import 'package:window_manager/window_manager.dart';

import '../core/errors/user_error_message.dart';
import '../core/platform/device_identity_service.dart'
    hide formatFingerprint, normalizeFingerprint;
import '../core/platform/dropped_content.dart';
import '../core/platform/ecdsa_p256_verifier.dart';
import '../core/platform/receive_folder.dart';
import '../core/platform/share_intent_service.dart';
import '../core/platform/tray_service.dart';
import '../core/server/local_transfer_server.dart';
import '../features/clipboard/clipboard_sync_manager.dart'
    hide VerifiedPeerIdentity;
import '../features/clipboard/clipboard_trust_gate.dart' as clipgate;
import '../features/clipboard/clipboard_ws_handler.dart';
import '../features/clipboard/super_clipboard_adapter.dart';
import '../features/discovery/peer.dart';
import '../features/discovery/peer_discovery_service.dart';
import '../features/discovery/peer_registry.dart';
import '../features/pairing/pairing_service.dart';
import '../features/pairing/trusted_device_store.dart'
    hide normalizeFingerprint;
import '../features/transfer/file_transfer_client.dart';
import '../features/transfer/transfer_models.dart';
import '../features/transfer/transfer_security.dart';
import 'pending_queue.dart';

/// Trusted-device list persisted in platform secure storage as one
/// JSON string (atomic single write, per Aoi/Hana integration notes).
class _SecureTrustedDeviceStorage implements TrustedDeviceStorage {
  _SecureTrustedDeviceStorage(this._store);
  final IdentitySecretStore _store;
  static const String _key = 'lanmesh.trustedDevices.v2';
  @override
  Future<String?> read() => _store.read(_key);
  @override
  Future<void> write(String contents) => _store.write(_key, contents);
}

/// Adapts Hana's store to Roxy's trusted-peer lookup.
class _StoreTrustedPeerLookup implements TrustedPeerLookup {
  _StoreTrustedPeerLookup(this._store);
  final TrustedDeviceStore _store;
  @override
  Future<TrustedPeerRecord?> byFingerprint(
      String normalizedFingerprint) async {
    final device = _store.deviceForFingerprint(normalizedFingerprint);
    if (device == null) return null;
    return TrustedPeerRecord(
      id: device.deviceId,
      name: device.name,
      fingerprint: device.fingerprint,
      certificateDerBytes: device.certificateDer,
    );
  }
}

/// Outgoing pairing in progress: peer certificate captured from the
/// TLS handshake, waiting for the user to type the code shown on the
/// peer's screen.
class _OutgoingPairing {
  const _OutgoingPairing({
    required this.peer,
    required this.fingerprint,
    required this.certificateDer,
  });
  final Peer peer;
  final String fingerprint;
  final List<int> certificateDer;
}

/// Orkestrasi integrasi (Raphael) v0.2.0: identitas perangkat (Aoi)
/// dimuat dari secure storage, daftar trusted (Hana) dimuat, server
/// TLS (Roxy) jalan dulu sampai dapat port dinamis, baru discovery
/// diumumkan. Keputusan Matt: pairing pakai kode, trusted auto-accept,
/// asing pop-up manual, enkripsi wajib (pinning), clipboard opt-in
/// khusus trusted. Tanpa secure storage aplikasi gagal mulai
/// (fail-closed), tidak ada fallback plaintext.
class AppController extends ChangeNotifier {
  static const String appVersion = '0.2.7';

  String status = 'Menyiapkan…';
  String deviceName = Platform.localHostname;
  String? deviceId;
  int? serverPort;
  List<Peer> peers = const [];
  String? selectedPeerId;
  bool clipboardEnabled = false;

  /// Folder terima file yang sedang aktif (v0.2.7) dan folder
  /// default-nya (`Downloads/MeshDrop` di desktop). Pengguna bisa
  /// menggantinya, mis. ke `D:\MeshDrop`; pilihan tersimpan di
  /// `receive_folder.txt` di folder support aplikasi.
  String? receiveFolderPath;
  String? defaultReceiveFolderPath;
  bool get isCustomReceiveFolder =>
      receiveFolderPath != null &&
      defaultReceiveFolderPath != null &&
      receiveFolderPath != defaultReceiveFolderPath;
  Directory? _supportDir;
  TransferProgress? lastProgress;
  TransferOffer? pendingOffer;
  List<DroppedEntry> pendingEntries = const [];
  final List<String> log = [];

  /// Fingerprint sertifikat perangkat ini (untuk dibandingkan manual).
  String? ownFingerprint;
  List<TrustedDevice> trustedDevices = const [];

  /// Kode pairing masuk yang harus ditampilkan di layar ini
  /// (pop-up PairingRequestDialog, Poin 3).
  String? incomingPairingCode;
  String? incomingPairingName;
  String? incomingPairingDeviceId;
  String? incomingPairingFingerprint;

  /// Kapan [incomingPairingCode] hangus dan diganti otomatis
  /// (auto-reset 5 menit di PairingService).
  DateTime? incomingPairingPinExpiresAt;
  bool get hasOutgoingPairing => _outgoingPairing != null;
  String? get outgoingPairingPeerName => _outgoingPairing?.peer.name;

  /// Kapan kode pairing keluar kedaluwarsa di sisi peer
  /// (dari `expiresInSeconds` respons /pairing/start).
  DateTime? outgoingPairingPinExpiresAt;

  /// Transfer kirim keluar yang sedang berjalan bisa dibatalkan
  /// dari panel progres; transfer masuk belum punya jalur batal.
  bool get canCancelOutgoingTransfer => _sendCancelToken != null;
  TransferCancelToken? _sendCancelToken;

  void cancelOutgoingTransfer() {
    _sendCancelToken?.cancel();
  }

  DeviceIdentity? _identity;
  TrustedDeviceStore? _trustedStore;
  PairingService? _pairing;
  _OutgoingPairing? _outgoingPairing;
  final Set<String> _clipboardConnecting = {};
  LocalTransferServer? _server;
  PeerDiscoveryService? _discovery;
  ClipboardSyncManager? _clipboard;
  bool _clipboardStarted = false;
  TrayService? _tray;
  ShareIntentService? _shareIntent;
  Completer<bool>? _offerCompleter;
  final Map<String, WebSocketChannel> _clipboardChannels = {};
  final List<StreamSubscription<dynamic>> _subs = [];
  bool _disposed = false;

  Peer? get selectedPeer {
    for (final peer in peers) {
      if (peer.id == selectedPeerId) return peer;
    }
    return null;
  }

  void _addLog(String message) {
    final now = DateTime.now();
    final hh = now.hour.toString().padLeft(2, '0');
    final mm = now.minute.toString().padLeft(2, '0');
    log.insert(0, '$hh:$mm  $message');
    if (log.length > 200) log.removeLast();
    if (!_disposed) notifyListeners();
  }

  /// Bawa jendela aplikasi ke depan (klik tray / permintaan pairing
  /// masuk). window_manager 0.7 native API, sinkron — bukan pola lama
  /// `windowManager.ensureInitialized()` (sekarang legacy.dart
  /// deprecated). Desktop saja: di Android fungsi ini tidak pernah
  /// menyentuh plugin. Fallback getAll() disengaja (usul Hana): di
  /// Windows jendela tersembunyi bukan "current", jadi getCurrent()
  /// bisa null persis di skenario tray ini. Gagal = log saja, tooltip
  /// tray tetap jadi penanda; jangan sampai menjatuhkan alur pairing.
  void bringWindowToFront() {
    if (!Platform.isWindows && !Platform.isLinux) return;
    try {
      final all = WindowManager.instance.getAll();
      final window = WindowManager.instance.getCurrent() ??
          (all.isEmpty ? null : all.first);
      if (window == null) {
        _addLog('Tray: jendela tidak ditemukan, fallback tooltip.');
        return;
      }
      window.show();
      window.focus();
    } catch (error) {
      _addLog('Tray: gagal membawa jendela ke depan ($error), '
          'fallback tooltip.');
    }
  }

  /// Sapu folder staging antrean berumur > 24 jam saat aplikasi
  /// mulai (sisa risiko Poin 5): antrean sesi ini belum ada saat
  /// start(), jadi tidak ada antrean aktif yang ikut terhapus.
  /// Gagal menyapu tidak boleh menggagalkan start.
  Future<void> _sweepStaleStaging(Directory supportDir) async {
    try {
      final root = Directory('${supportDir.path}/staging');
      if (!await root.exists()) return;
      final cutoff = DateTime.now().subtract(const Duration(hours: 24));
      await for (final entry in root.list()) {
        if (entry is! Directory) continue;
        final stat = await entry.stat();
        if (stat.modified.isBefore(cutoff)) {
          await entry.delete(recursive: true);
        }
      }
    } catch (_) {
      // Best-effort: staging lama dibersihkan kesempatan berikutnya.
    }
  }

  Future<String> _loadOrCreateDeviceId(Directory supportDir) async {
    final file = File('${supportDir.path}/device_id.txt');
    if (await file.exists()) {
      final existing = (await file.readAsString()).trim();
      if (existing.isNotEmpty) return existing;
    }
    final created = const Uuid().v4();
    await file.writeAsString(created);
    return created;
  }

  String get _osName {
    if (Platform.isWindows) return 'windows';
    if (Platform.isAndroid) return 'android';
    if (Platform.isLinux) return 'linux';
    return Platform.operatingSystem;
  }

  Future<Directory> _downloadDirectory() async {
    if (Platform.isAndroid) {
      final docs = await getApplicationDocumentsDirectory();
      return Directory('${docs.path}/MeshDrop');
    }
    final downloads = await getDownloadsDirectory();
    final base = downloads?.path ?? Directory.current.path;
    return Directory('$base/MeshDrop');
  }

  File? get _receiveFolderFile => _supportDir == null
      ? null
      : File('${_supportDir!.path}/receive_folder.txt');

  /// Ganti folder terima file (v0.2.7). Berlaku langsung untuk
  /// file berikutnya, tanpa restart, dan tersimpan permanen.
  /// Mengembalikan `null` bila berhasil, atau pesan kesalahan.
  Future<String?> setReceiveFolder(String rawPath) async {
    final path = normalizeReceiveFolderPath(rawPath);
    if (path == null) return 'Isi dulu path foldernya, mis. D:\\MeshDrop.';
    final file = _receiveFolderFile;
    if (file == null) return 'Aplikasi belum siap, coba sebentar lagi.';
    final error = await ensureWritableReceiveFolder(path);
    if (error != null) return error;
    try {
      await file.writeAsString(path, flush: true);
      await _server?.updateDownloadDirectory(Directory(path));
    } catch (e) {
      return 'Gagal menyimpan setting folder: $e';
    }
    receiveFolderPath = path;
    _addLog('Folder terima file diganti ke $path');
    notifyListeners();
    return null;
  }

  /// Kembalikan folder terima ke default (`Downloads/MeshDrop`).
  /// Mengembalikan `null` bila berhasil, atau pesan kesalahan.
  Future<String?> resetReceiveFolder() async {
    final fallback = defaultReceiveFolderPath;
    if (fallback == null) return 'Aplikasi belum siap, coba sebentar lagi.';
    final error = await ensureWritableReceiveFolder(fallback);
    if (error != null) return error;
    try {
      final file = _receiveFolderFile;
      if (file != null && await file.exists()) await file.delete();
      await _server?.updateDownloadDirectory(Directory(fallback));
    } catch (e) {
      return 'Gagal mereset setting folder: $e';
    }
    receiveFolderPath = fallback;
    _addLog('Folder terima file dikembalikan ke default: $fallback');
    notifyListeners();
    return null;
  }

  Future<void> start() async {
    try {
      final supportDir = await getApplicationSupportDirectory();
      _supportDir = supportDir;
      await _sweepStaleStaging(supportDir);
      deviceId = await _loadOrCreateDeviceId(supportDir);
      final defaultDir = await _downloadDirectory();
      defaultReceiveFolderPath = defaultDir.path;
      var downloadDir = defaultDir;
      // Folder terima pilihan pengguna (v0.2.7): dipakai bila
      // masih bisa dibuat/ditulis; bila drive-nya hilang atau
      // tidak bisa ditulis, jatuh ke default dan dicatat di log
      // (jangan sampai aplikasi gagal mulai gara-gara setting).
      final savedFile = _receiveFolderFile;
      if (savedFile != null && await savedFile.exists()) {
        final saved =
            normalizeReceiveFolderPath(await savedFile.readAsString());
        if (saved != null) {
          final error = await ensureWritableReceiveFolder(saved);
          if (error == null) {
            downloadDir = Directory(saved);
          } else {
            _addLog('Folder terima tersimpan tidak bisa dipakai '
                '($error); pakai default ${defaultDir.path}.');
          }
        }
      }
      receiveFolderPath = downloadDir.path;

      // Identitas + trusted list dulu, sebelum server menerima apa pun.
      // Secure storage gagal = gagal mulai (fail-closed).
      final secretStore = FlutterSecureIdentityStore();
      _identity = await DeviceIdentityService(store: secretStore)
          .loadOrCreate(deviceId!);
      ownFingerprint = _identity!.fingerprintSha256;
      _trustedStore =
          TrustedDeviceStore(_SecureTrustedDeviceStorage(secretStore));
      await _trustedStore!.load();
      trustedDevices = _trustedStore!.devices;
      _pairing = PairingService(
        _trustedStore!,
        onPinRegenerated: (session) {
          // Auto-reset/manual regenerate: perbarui PIN yang tampil
          // hanya bila sesi ini memang yang sedang ditampilkan.
          if (incomingPairingFingerprint != session.fingerprint) return;
          incomingPairingCode = session.code;
          incomingPairingPinExpiresAt = session.pinExpiresAt;
          _addLog('PIN pairing ${session.deviceName} diganti '
              '(kode lama hangus, berlaku 5 menit lagi).');
          notifyListeners();
        },
      );
      _subs.add(_trustedStore!.changes.listen((devices) {
        trustedDevices = devices;
        // Pairing masuk selesai: pop-up/kartu PIN tidak boleh
        // tertinggal menampilkan kode yang sudah tidak berlaku.
        if (incomingPairingFingerprint != null &&
            devices.any(
                (d) => d.fingerprint == incomingPairingFingerprint)) {
          _clearIncomingPairing();
          _tray?.clearPairingNotification();
        }
        _syncClipboardConnections();
        if (!_disposed) notifyListeners();
      }));

      _clipboard = ClipboardSyncManager(
        selfId: deviceId!,
        adapter: SuperClipboardAdapter(),
        isTrustedFingerprint: (fingerprint) =>
            _trustedStore?.deviceForFingerprint(fingerprint) != null,
      );
      _subs.add(_clipboard!.events.listen((event) {
        _addLog('Clipboard: ${event.type.name}'
            '${event.detail != null ? ' — ${event.detail}' : ''}');
      }));

      final device = DeviceInfo(
        id: deviceId!,
        name: deviceName,
        os: _osName,
        appVersion: appVersion,
        host: '',
        port: 0,
      );
      _server = LocalTransferServer(
        device: device,
        downloadDirectory: downloadDir,
        ownFingerprint: ownFingerprint!,
        verifier: EcdsaP256IdentityVerifier(),
        trustedPeers: _StoreTrustedPeerLookup(_trustedStore!),
        securityContext: _identity!.serverSecurityContext(),
        pairingService: _pairing,
        // Cap byte per sesi transfer masuk (temuan Rio): tanpa ini
        // offer `size: -1` (ukuran tak diketahui) bisa mengisi disk.
        // 10 GiB per sesi; ubah di sini bila Matt mau lain.
        maxSessionBytes: 10 * 1024 * 1024 * 1024,
        onPairingSession: (session) {
          incomingPairingCode = session.code;
          incomingPairingName = session.deviceName;
          incomingPairingDeviceId = session.deviceId;
          incomingPairingFingerprint = session.fingerprint;
          incomingPairingPinExpiresAt = session.pinExpiresAt;
          // Aplikasi di tray: tanda di tooltip tray (fallback) +
          // bawa jendela ke depan supaya pop-up PIN langsung terlihat
          // (window_manager, keputusan Raphael/Matt).
          _tray?.notifyPairingRequest(session.deviceName);
          bringWindowToFront();
          _addLog('Permintaan pairing dari ${session.deviceName}: '
              'kode ditampilkan di layar ini (5 menit).');
          notifyListeners();
        },
        clipboardHandler: clipboardWebSocketHandler(
          _clipboard!,
          identityOfRequest: (request) {
            final identity = request.context[
                    LocalTransferServer.clipboardIdentityContextKey]
                as VerifiedPeerIdentity?;
            if (identity == null) return null;
            return clipgate.VerifiedPeerIdentity(
              peerId: identity.id,
              fingerprint: identity.fingerprint,
            );
          },
        ),
        onOfferRequest: _handleOfferRequest,
      );
      _subs.add(_server!.progress.listen((progress) {
        lastProgress = progress;
        if (progress.phase == TransferPhase.sessionDone) {
          _addLog('Terima selesai: ${progress.fileName}');
        } else if (progress.phase == TransferPhase.failed) {
          _addLog('Transfer masuk gagal: '
              '${userErrorMessage(progress.error ?? 'unknown', action: 'menerima file')}');
        }
        if (!_disposed) notifyListeners();
      }));
      serverPort = await _server!.start();
      _addLog('Server lokal jalan di port $serverPort, '
          'file masuk ke ${downloadDir.path}');

      _discovery = PeerDiscoveryService(
        localPeer: Peer(
          id: deviceId!,
          name: deviceName,
          os: _osName,
          appVersion: appVersion,
          host: '',
          port: serverPort!,
          lastSeenMs: DateTime.now().millisecondsSinceEpoch,
        ),
        onError: (error, _) => _addLog('Discovery: $error'),
      );
      _subs.add(_discovery!.peersStream.listen((found) {
        peers = found;
        if (selectedPeerId != null &&
            !found.any((peer) => peer.id == selectedPeerId)) {
          selectedPeerId = null;
        }
        _syncClipboardConnections();
        if (!_disposed) notifyListeners();
      }));
      _subs.add(_discovery!.changes.listen((change) {
        final label = switch (change.kind) {
          PeerChangeKind.joined => 'masuk',
          PeerChangeKind.updated => 'berubah',
          PeerChangeKind.left => 'keluar',
        };
        _addLog('Peer ${change.peer.name} $label');
      }));
      await _discovery!.start();

      _tray = TrayService(
        onShowWindow: bringWindowToFront,
        onToggleClipboardMesh: (enabled) =>
            unawaited(setClipboardEnabled(enabled)),
        onExit: () => unawaited(shutdown(exitProcess: true)),
      )..init(clipboardEnabled: clipboardEnabled);

      if (Platform.isAndroid) {
        _shareIntent = ShareIntentService(
          onEntries: handleIncomingEntries,
          onSharedText: (text) => _addLog('Teks dibagikan diterima '
              '(${text.length} karakter); salin manual untuk mesh'),
        );
        await _shareIntent!.start();
      }

      status = 'Online sebagai $deviceName (port $serverPort)';
      _addLog('Siap. Drop file ke area Kirim file, periksa antrean "Siap dikirim", lalu pilih perangkat tujuan dan tekan Kirim.');
      notifyListeners();
    } catch (error) {
      status = 'Gagal mulai: $error';
      _addLog(status);
      notifyListeners();
    }
  }

  Future<bool> _handleOfferRequest(TransferOffer offer) {
    // Satu dialog dalam satu waktu; offer bersamaan ditolak jujur.
    if (_offerCompleter != null) return Future.value(false);
    pendingOffer = offer;
    final completer = Completer<bool>();
    _offerCompleter = completer;
    // Jawab false sendiri sebelum timeout server 60 dtk agar dialog
    // tidak menggantung (review Rio v0.1.0). Timer diikat ke completer
    // offer ini saja: timer offer lama tidak boleh menolak offer
    // berikutnya (catatan Rio v0.1.1).
    Timer(const Duration(seconds: 55), () {
      if (identical(_offerCompleter, completer) && !completer.isCompleted) {
        _addLog('Offer dari ${offer.fromName} kedaluwarsa, ditolak.');
        completer.complete(false);
      }
    });
    _addLog('Offer masuk dari ${offer.fromName} '
        '(fingerprint ${formatFingerprint(offer.fromFingerprint)}): '
        '${offer.files.length} file');
    notifyListeners();
    return completer.future.whenComplete(() {
      pendingOffer = null;
      _offerCompleter = null;
      if (!_disposed) notifyListeners();
    });
  }

  void answerOffer(bool accepted) {
    final completer = _offerCompleter;
    if (completer != null && !completer.isCompleted) {
      completer.complete(accepted);
    }
  }

  void selectPeer(String? peerId) {
    selectedPeerId = peerId;
    notifyListeners();
  }

  /// Akar folder staging antrean di app-support. Hanya path di
  /// bawah akar ini yang boleh dihapus aplikasi; file asli entri
  /// referensi tidak pernah disentuh (guard di [PendingQueue]).
  Future<String> _stagingRoot() async {
    final supportDir = await getApplicationSupportDirectory();
    // Separator platform (bukan '/' paksa): di Windows path
    // app-support ber-'\', dan guard staging membandingkan
    // prefix — PendingQueue.isStagingPath juga menormalisasi
    // separator sebagai pengaman kedua.
    final sep = Platform.pathSeparator;
    return '${supportDir.path}${sep}staging$sep';
  }

  /// Drop desktop / Share Sheet Android masuk sini.
  ///
  /// v0.2.8 (P0 audit UX Aoi, disetujui Raphael): drop TIDAK pernah
  /// langsung terkirim, termasuk bila peer sudah dipilih. Semua
  /// entri masuk antrean "Siap dikirim" dulu supaya pengguna bisa
  /// memeriksa nama/ukuran/tujuan dan menghapus entri yang salah;
  /// pengiriman hanya terjadi lewat [sendPendingToSelected] dari
  /// tombol eksplisit. Satu perilaku untuk semua drop, tidak ada
  /// lagi jalur diam-diam terkirim.
  ///
  /// Keputusan final Raphael (opsi A): entri yang punya `localPath`
  /// diantrekan sebagai referensi file asli, TIDAK disalin ke
  /// staging — file besar tidak digandakan di disk sebelum Kirim.
  /// Staging hanya untuk entri tanpa `localPath`. File asli yang
  /// hilang/berubah sebelum Kirim digagalkan jujur di
  /// [sendPendingToSelected] lewat `userErrorMessage`.
  Future<void> handleIncomingEntries(List<DroppedEntry> entries) async {
    if (entries.isEmpty) return;
    // Drop berikutnya menambah antrean, bukan menimpa yang lama
    // (catatan Aoi v0.1.1).
    final queued = await PendingQueue.queueEntries(
      entries,
      stagingRoot: await _stagingRoot(),
    );
    pendingEntries = [...pendingEntries, ...queued];
    final peer = selectedPeer;
    _addLog(peer == null
        ? '${pendingEntries.length} file siap dikirim — '
            'periksa antreannya, lalu pilih perangkat tujuan.'
        : '${pendingEntries.length} file siap dikirim ke ${peer.name} — '
            'periksa antreannya, lalu tekan Kirim.');
    notifyListeners();
  }

  /// Hapus satu entri dari antrean "Siap dikirim" (tombol x per
  /// file). Salinan staging entri itu saja yang dihapus; file asli
  /// entri referensi dan entri lain dari drop yang sama tidak
  /// disentuh.
  Future<void> removePendingEntry(DroppedEntry entry) async {
    final index = pendingEntries.indexWhere((e) => identical(e, entry));
    if (index < 0) return;
    pendingEntries = [...pendingEntries]..removeAt(index);
    notifyListeners();
    await PendingQueue.deleteQueuedEntryFile(
      entry,
      stagingRoot: await _stagingRoot(),
    );
  }

  /// Kosongkan seluruh antrean "Siap dikirim". Salinan staging
  /// dihapus; file asli entri referensi tidak disentuh.
  Future<void> clearPendingEntries() async {
    if (pendingEntries.isEmpty) return;
    final entries = pendingEntries;
    pendingEntries = const [];
    notifyListeners();
    await PendingQueue.deleteQueuedEntryFiles(
      entries,
      stagingRoot: await _stagingRoot(),
    );
  }

  Future<void> sendPendingToSelected() async {
    final peer = selectedPeer;
    if (peer == null || pendingEntries.isEmpty) return;
    final entries = pendingEntries;
    final stagingRoot = await _stagingRoot();
    try {
      // Entri referensi membaca file asli saat Kirim: pastikan file
      // itu masih ada dan sama dengan yang direview di antrean.
      // Kalau hilang/berubah, gagal jujur dan antrean dibiarkan
      // utuh supaya pengguna bisa menghapus/memasang ulang entri
      // yang bermasalah — jangan diam-diam kirim isi lain.
      await PendingQueue.validateReferences(
        entries,
        stagingRoot: stagingRoot,
      );
    } catch (error) {
      _addLog('Kirim ke ${peer.name} gagal: '
          '${userErrorMessage(error, action: 'mengirim')}');
      notifyListeners();
      return;
    }
    pendingEntries = const [];
    notifyListeners();
    try {
      await sendEntries(peer, entries);
    } finally {
      // Sukses maupun gagal, salinan staging tidak boleh tertinggal
      // (catatan Rio v0.1.1). File asli entri referensi tidak
      // disentuh (guard prefix staging di PendingQueue).
      await PendingQueue.deleteQueuedEntryFiles(
        entries,
        stagingRoot: stagingRoot,
      );
    }
  }

  String _uniqueManifestName(DroppedEntry entry, Set<String> used) {
    // Folder sudah diratakan Aoi dengan relativePath; manifest server
    // menolak pemisah path, jadi struktur dipertahankan sebagai prefiks
    // nama. Zip folder on-the-fly belum dipasang di integrasi ini.
    var name = entry.relativePath.replaceAll('/', ' - ');
    if (name.trim().isEmpty) name = entry.name;
    var candidate = name;
    var counter = 1;
    while (!used.add(candidate.toLowerCase())) {
      final dot = name.lastIndexOf('.');
      candidate = dot > 0
          ? '${name.substring(0, dot)} (${counter++})${name.substring(dot)}'
          : '$name (${counter++})';
    }
    return candidate;
  }

  Future<void> sendEntries(Peer peer, List<DroppedEntry> entries) async {
    if (deviceId == null) return;
    final used = <String>{};
    final sources = <TransferSource>[
      for (final entry in entries)
        StreamTransferSource(
          name: _uniqueManifestName(entry, used),
          mime: entry.mimeType,
          sizeBytes: entry.sizeBytes,
          openStream: entry.openRead,
        ),
    ];
    final identity = _identity;
    if (identity == null) return;
    final client = FileTransferClient(
      selfId: deviceId!,
      selfName: deviceName,
      signer: CallbackIdentitySigner(
        certificateDerBytes: identity.certificateDer,
        signCallback: identity.signPayload,
      ),
    );
    // Trusted: pin persis fingerprint hasil pairing. Asing: sertifikat
    // pertama yang disajikan diikat untuk seluruh sesi kirim ini
    // (tidak boleh berganti di tengah), dan penerima tetap memutuskan
    // lewat pop-up manual di sisinya.
    final trusted = _trustedStore?[peer.id];
    String? capturedFingerprint;
    _addLog('Mengirim ${sources.length} file ke ${peer.name}'
        '${trusted == null ? ' (belum pairing, menunggu persetujuan manual di sana)' : ''}…');
    final cancelToken = TransferCancelToken();
    _sendCancelToken = cancelToken;
    notifyListeners();
    try {
      await for (final progress in client.send(
        host: peer.host,
        port: peer.port,
        sources: sources,
        cancelToken: cancelToken,
        expectedTlsFingerprint: trusted?.fingerprint,
        expectedReceiverFingerprint: trusted?.fingerprint,
        onUnpinnedServerCertificate: trusted != null
            ? null
            : (fingerprint, certificate) {
                if (capturedFingerprint == null) {
                  capturedFingerprint = fingerprint;
                  _addLog('Sertifikat ${peer.name}: '
                      '${formatFingerprint(fingerprint)}');
                  return true;
                }
                return capturedFingerprint == fingerprint;
              },
      )) {
        lastProgress = progress;
        if (progress.phase == TransferPhase.sessionDone) {
          _addLog('Kirim ke ${peer.name} selesai.');
        } else if (progress.phase == TransferPhase.failed) {
          _addLog('Kirim ke ${peer.name} gagal: '
            '${userErrorMessage(progress.error ?? 'unknown', action: 'mengirim')}');
        }
        if (!_disposed) notifyListeners();
      }
    } catch (error) {
      _addLog('Kirim ke ${peer.name} gagal: '
            '${userErrorMessage(error, action: 'mengirim')}');
    } finally {
      if (identical(_sendCancelToken, cancelToken)) {
        _sendCancelToken = null;
        if (!_disposed) notifyListeners();
      }
    }
  }

  Future<void> setClipboardEnabled(bool enabled) async {
    final manager = _clipboard;
    if (manager == null) return;
    final previous = clipboardEnabled;
    clipboardEnabled = enabled;
    try {
      if (enabled && !_clipboardStarted) {
        _clipboardStarted = true;
        await manager.start();
      }
      await manager.setEnabled(enabled);
    } catch (error) {
      clipboardEnabled = previous;
      _clipboardStarted = previous && _clipboardStarted;
      _addLog('Toggle clipboard gagal: '
          '${userErrorMessage(error, action: 'mengubah clipboard mesh')}');
    } finally {
      _tray?.setClipboardEnabled(clipboardEnabled);
    }
    _syncClipboardConnections();
    if (clipboardEnabled == enabled) {
      _addLog('Live Clipboard Mesh ${enabled ? 'menyala' : 'mati'}'
          '${enabled ? ' — hanya antar perangkat trusted' : ''}');
    }
    notifyListeners();
  }

  void _syncClipboardConnections() {
    final manager = _clipboard;
    if (manager == null) return;
    if (!clipboardEnabled) {
      for (final channel in _clipboardChannels.values) {
        unawaited(channel.sink.close());
      }
      _clipboardChannels.clear();
      return;
    }
    // Clipboard hanya ke peer trusted yang sedang terlihat; peer asing
    // tidak pernah dihubungi untuk clipboard.
    final trustedPeers = <Peer, TrustedDevice>{};
    for (final peer in peers) {
      final record = _trustedStore?[peer.id];
      if (record != null && peer.host.isNotEmpty) {
        trustedPeers[peer] = record;
      }
    }
    final currentIds = trustedPeers.keys.map((peer) => peer.id).toSet();
    for (final id in _clipboardChannels.keys.toList()) {
      if (!currentIds.contains(id)) {
        unawaited(_clipboardChannels.remove(id)?.sink.close());
      }
    }
    for (final entry in trustedPeers.entries) {
      if (_clipboardChannels.containsKey(entry.key.id) ||
          _clipboardConnecting.contains(entry.key.id)) {
        continue;
      }
      unawaited(_connectClipboard(entry.key, entry.value));
    }
  }

  /// Koneksi clipboard keluar: handshake nonce bertanda tangan dulu,
  /// lalu WSS terpaku fingerprint pairing dengan bukti di header.
  /// Server memverifikasi bukti + status trusted sebelum upgrade.
  Future<void> _connectClipboard(Peer peer, TrustedDevice record) async {
    final manager = _clipboard;
    final identity = _identity;
    if (manager == null || identity == null) return;
    _clipboardConnecting.add(peer.id);
    try {
      final proof = await _signedProof(
        host: peer.host,
        port: peer.port,
        receiverFingerprint: record.fingerprint,
        payloadFor: (nonce) => clipboardProofPayload(
          receiverFingerprint: record.fingerprint,
          nonceBase64: nonce,
          senderFingerprint: identity.fingerprintSha256,
        ),
      );
      if (!clipboardEnabled || _disposed) return;
      final channel = connectClipboardPeer(
        manager,
        host: peer.host,
        port: peer.port,
        peerIdentity: clipgate.VerifiedPeerIdentity(
          peerId: peer.id,
          fingerprint: record.fingerprint,
        ),
        channelFactory: (uri) => IOWebSocketChannel.connect(
          uri,
          customClient: pinnedHttpClient(record.fingerprint),
          headers: proof,
        ),
      );
      _clipboardChannels[peer.id] = channel;
      _addLog('Clipboard terhubung ke ${peer.name} (trusted).');
    } catch (error) {
      _addLog('Clipboard ke ${peer.name} gagal: '
          '${userErrorMessage(error, action: 'mengirim clipboard')}');
    } finally {
      _clipboardConnecting.remove(peer.id);
    }
  }

  /// POST /peer/handshake ke peer terpaku [receiverFingerprint], lalu
  /// tanda tangani payload kanonik dari nonce-nya. Mengembalikan field
  /// bukti identitas siap kirim (header clipboard / body pairing).
  Future<Map<String, String>> _signedProof({
    required String host,
    required int port,
    required String receiverFingerprint,
    required List<int> Function(String nonce) payloadFor,
  }) async {
    final identity = _identity!;
    final client = pinnedHttpClient(receiverFingerprint);
    try {
      final request = await client.postUrl(
          Uri(scheme: 'https', host: host, port: port, path: '/peer/handshake'));
      request.headers.contentType = ContentType.json;
      request.write(
          jsonEncode({'fromFingerprint': identity.fingerprintSha256}));
      final response = await request.close();
      final body = await response.transform(utf8.decoder).join();
      final decoded = jsonDecode(body);
      if (response.statusCode != 200 ||
          decoded is! Map<String, dynamic> ||
          decoded['nonce'] is! String ||
          decoded['serverFingerprint'] != receiverFingerprint) {
        throw StateError('handshake gagal (${response.statusCode}): $body');
      }
      final nonce = decoded['nonce'] as String;
      final signature = await identity.signPayload(payloadFor(nonce));
      return {
        'x-peer-id': deviceId!,
        'x-peer-name': deviceName,
        'x-peer-fingerprint': identity.fingerprintSha256,
        'x-peer-certificate': base64.encode(identity.certificateDer),
        'x-peer-nonce': nonce,
        'x-peer-signature': base64.encode(signature),
      };
    } finally {
      client.close(force: true);
    }
  }

  Future<Map<String, dynamic>> _postPairing(
    Peer peer,
    String receiverFingerprint,
    String path,
    Map<String, String> proof,
    Map<String, Object?> extra,
  ) async {
    final client = pinnedHttpClient(receiverFingerprint);
    try {
      final request = await client
          .postUrl(Uri(scheme: 'https', host: peer.host, port: peer.port, path: path));
      request.headers.contentType = ContentType.json;
      request.write(jsonEncode({
        'fromId': proof['x-peer-id'],
        'fromName': proof['x-peer-name'],
        'fromFingerprint': proof['x-peer-fingerprint'],
        'certificate': proof['x-peer-certificate'],
        'nonce': proof['x-peer-nonce'],
        'signature': proof['x-peer-signature'],
        ...extra,
      }));
      final response = await request.close();
      final body = await response.transform(utf8.decoder).join();
      final decoded = jsonDecode(body);
      if (decoded is! Map<String, dynamic>) {
        throw StateError('respons pairing tidak valid: $body');
      }
      if (response.statusCode != 200) {
        throw StateError(
            decoded['error']?.toString() ?? 'pairing gagal ($body)');
      }
      return decoded;
    } finally {
      client.close(force: true);
    }
  }

  /// Mulai pairing dengan [peer]: tangkap sertifikat dari handshake
  /// TLS, minta peer menampilkan kode 6 digit di layarnya. Kode tidak
  /// pernah dikirim lewat jaringan; pengguna membacanya di perangkat
  /// peer lalu memasukkannya lewat [completeOutgoingPairing].
  Future<void> requestPairing(Peer peer) async {
    final identity = _identity;
    if (identity == null) return;
    if (_trustedStore?[peer.id] != null) {
      _addLog('${peer.name} sudah trusted.');
      return;
    }
    List<int>? certificateDer;
    String? fingerprint;
    final client = FileTransferClient(
      selfId: deviceId!,
      selfName: deviceName,
      signer: CallbackIdentitySigner(
        certificateDerBytes: identity.certificateDer,
        signCallback: identity.signPayload,
      ),
    );
    await client.fetchHealth(
      peer.host,
      peer.port,
      onUnpinnedServerCertificate: (fp, certificate) {
        fingerprint = fp;
        certificateDer = certificate.der;
        return true;
      },
    );
    if (fingerprint == null || certificateDer == null) {
      throw StateError('sertifikat ${peer.name} tidak terbaca');
    }
    final proof = await _signedProof(
      host: peer.host,
      port: peer.port,
      receiverFingerprint: fingerprint!,
      payloadFor: (nonce) => pairingProofPayload(
        action: 'start',
        receiverFingerprint: fingerprint!,
        nonceBase64: nonce,
        senderFingerprint: identity.fingerprintSha256,
      ),
    );
    final result = await _postPairing(
        peer, fingerprint!, '/pairing/start', proof, const {});
    if (result['alreadyTrusted'] == true) {
      _addLog('${peer.name} sudah mempercayai perangkat ini.');
    }
    final expiresInSeconds = result['expiresInSeconds'];
    outgoingPairingPinExpiresAt = expiresInSeconds is num
        ? DateTime.now().add(Duration(seconds: expiresInSeconds.toInt()))
        : null;
    _outgoingPairing = _OutgoingPairing(
      peer: peer,
      fingerprint: fingerprint!,
      certificateDer: certificateDer!,
    );
    _addLog('Kode pairing ditampilkan di layar ${peer.name} '
        '(fingerprint ${formatFingerprint(fingerprint!)}). '
        'Masukkan kode itu di sini dalam 5 menit.');
    notifyListeners();
  }

  /// Selesaikan pairing keluar dengan kode dari layar peer. Sukses =
  /// peer menyimpan kita sebagai trusted, dan kita menyimpan peer
  /// (sertifikat yang sama dengan yang disajikan handshake TLS tadi).
  Future<void> completeOutgoingPairing(String code) async {
    final outgoing = _outgoingPairing;
    final identity = _identity;
    final store = _trustedStore;
    if (outgoing == null || identity == null || store == null) return;
    final proof = await _signedProof(
      host: outgoing.peer.host,
      port: outgoing.peer.port,
      receiverFingerprint: outgoing.fingerprint,
      payloadFor: (nonce) => pairingProofPayload(
        action: 'complete',
        receiverFingerprint: outgoing.fingerprint,
        nonceBase64: nonce,
        senderFingerprint: identity.fingerprintSha256,
        code: code.trim(),
      ),
    );
    await _postPairing(outgoing.peer, outgoing.fingerprint,
        '/pairing/complete', proof, {'code': code.trim()});
    final now = DateTime.now().millisecondsSinceEpoch;
    final device = TrustedDevice(
      deviceId: outgoing.peer.id,
      name: outgoing.peer.name,
      fingerprint: outgoing.fingerprint,
      certificateDer: outgoing.certificateDer,
      pairedAtMs: now,
      lastSeenMs: now,
    );
    if (store[outgoing.peer.id] != null) {
      await store.replaceAfterRepairing(device);
    } else {
      await store.trust(device);
    }
    _outgoingPairing = null;
    outgoingPairingPinExpiresAt = null;
    _addLog('Pairing dengan ${outgoing.peer.name} selesai — '
        'sekarang trusted (auto-accept + clipboard).');
    notifyListeners();
  }

  void cancelOutgoingPairing() {
    _outgoingPairing = null;
    outgoingPairingPinExpiresAt = null;
    notifyListeners();
  }

  void _clearIncomingPairing() {
    incomingPairingCode = null;
    incomingPairingName = null;
    incomingPairingDeviceId = null;
    incomingPairingFingerprint = null;
    incomingPairingPinExpiresAt = null;
  }

  /// Tombol regenerate manual di pop-up/kartu PIN: kode lama
  /// langsung hangus, UI diperbarui lewat onPinRegenerated.
  void regenerateIncomingPairingPin() {
    _pairing?.regeneratePin();
  }

  void dismissIncomingPairingCode() {
    // Dismiss = batalkan sesi beneran, bukan cuma sembunyikan UI:
    // kode yang sudah ditolak pengguna tidak boleh tetap bisa
    // dipakai dari perangkat lawan (temuan checker Roxy, v0.2.1).
    _pairing?.cancelPairing();
    _clearIncomingPairing();
    _tray?.clearPairingNotification();
    notifyListeners();
  }

  Future<void> revokeTrusted(String deviceId) async {
    await _trustedStore?.revoke(deviceId);
    _addLog('Kepercayaan perangkat dicabut.');
    _syncClipboardConnections();
    notifyListeners();
  }

  bool isTrustedPeer(String peerId) => _trustedStore?[peerId] != null;

  Future<void> shutdown({bool exitProcess = false}) async {
    _pairing?.dispose();
    for (final channel in _clipboardChannels.values) {
      await channel.sink.close();
    }
    _clipboardChannels.clear();
    await _shareIntent?.dispose();
    _tray?.dispose();
    // dispose (bukan stop) agar bye terkirim sebelum server mati (Hana).
    await _discovery?.dispose();
    await _server?.stop();
    await _clipboard?.dispose();
    if (exitProcess) exit(0);
  }

  @override
  void dispose() {
    _disposed = true;
    for (final sub in _subs) {
      unawaited(sub.cancel());
    }
    unawaited(shutdown());
    super.dispose();
  }
}
