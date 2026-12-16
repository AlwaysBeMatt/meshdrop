/// Model peer bersama (kontrak ARCHITECTURE.md).
///
/// Dipakai oleh discovery (mDNS + UDP), `GET /health`, dan UI.
/// JSON-nya persis mengikuti kontrak:
/// `{"id","name","os","appVersion","host","port","lastSeenMs"}`.
class Peer {
  const Peer({
    required this.id,
    required this.name,
    required this.os,
    required this.appVersion,
    required this.host,
    required this.port,
    required this.lastSeenMs,
  });

  /// ID perangkat yang stabil (UUID yang disimpan persisten oleh aplikasi).
  final String id;

  /// Hostname / nama tampilan perangkat.
  final String name;

  /// `windows`, `linux`, atau `android` (nilai lain diteruskan apa adanya
  /// supaya peer versi lebih baru tidak langsung ditolak).
  final String os;

  final String appVersion;

  /// Alamat yang bisa dihubungi untuk server lokal peer ini.
  /// Boleh kosong hanya untuk peer lokal sebelum alamatnya diketahui;
  /// peer hasil discovery selalu terisi.
  final String host;

  /// Port dinamis server lokal peer ini (bukan port discovery).
  final int port;

  /// Epoch milliseconds kapan peer ini terakhir terlihat oleh perangkat ini.
  /// Selalu diisi dari jam penerima, bukan jam pengirim, supaya clock skew
  /// antarperangkat tidak membuat peer abadi / langsung kedaluwarsa.
  final int lastSeenMs;

  static const int maxIdLength = 128;
  static const int maxNameLength = 128;
  static const int maxHostLength = 255;

  /// True bila [host] alamat loopback: `127.0.0.0/8`, `::1` (termasuk
  /// bentuk panjang dan berkurung siku / zone id), atau `localhost`.
  ///
  /// Peer hasil discovery dengan host loopback selalu ditolak registry:
  /// alamat itu menunjuk perangkat ini sendiri, bukan perangkat pengirim,
  /// jadi menerimanya berarti UI menampilkan peer yang tidak bisa
  /// dihubungi (atau malah server lokal sendiri).
  static bool isLoopbackHost(String host) {
    var clean = host.trim().toLowerCase();
    final zoneIndex = clean.indexOf('%');
    if (zoneIndex >= 0) clean = clean.substring(0, zoneIndex);
    if (clean.startsWith('[') && clean.endsWith(']')) {
      clean = clean.substring(1, clean.length - 1);
    }
    if (clean == 'localhost' || clean == 'localhost.') return true;
    if (clean == '::1' || clean == '0:0:0:0:0:0:0:1') return true;
    final parts = clean.split('.');
    if (parts.length == 4 && parts.first == '127') {
      return parts.every((p) {
        final value = int.tryParse(p);
        return value != null && value >= 0 && value <= 255;
      });
    }
    return false;
  }

  factory Peer.fromJson(Map<String, dynamic> json) {
    final id = _requireString(json, 'id', maxLength: maxIdLength);
    final name = _requireString(json, 'name', maxLength: maxNameLength);
    final os = _requireString(json, 'os', maxLength: 32);
    final appVersion = _requireString(json, 'appVersion', maxLength: 64);
    final hostValue = json['host'];
    if (hostValue is! String || hostValue.length > maxHostLength) {
      throw const FormatException('Peer.host harus string <= 255 karakter');
    }
    final portValue = json['port'];
    if (portValue is! int || portValue < 1 || portValue > 65535) {
      throw const FormatException('Peer.port harus int 1..65535');
    }
    final lastSeenValue = json['lastSeenMs'];
    if (lastSeenValue is! int || lastSeenValue < 0) {
      throw const FormatException('Peer.lastSeenMs harus int >= 0');
    }
    return Peer(
      id: id,
      name: name,
      os: os,
      appVersion: appVersion,
      host: hostValue.trim(),
      port: portValue,
      lastSeenMs: lastSeenValue,
    );
  }

  static String _requireString(
    Map<String, dynamic> json,
    String key, {
    required int maxLength,
  }) {
    final value = json[key];
    if (value is! String) {
      throw FormatException('Peer.$key harus string');
    }
    final trimmed = value.trim();
    if (trimmed.isEmpty || trimmed.length > maxLength) {
      throw FormatException('Peer.$key harus 1..$maxLength karakter');
    }
    return trimmed;
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'name': name,
        'os': os,
        'appVersion': appVersion,
        'host': host,
        'port': port,
        'lastSeenMs': lastSeenMs,
      };

  /// Base URI server lokal peer ini, mis. `https://192.168.1.10:54321`.
  ///
  /// Zone id IPv6 link-local (`fe80::1%eth0`) dibuang karena tidak valid
  /// sebagai authority URI; alamat seperti itu sebaiknya memang tidak
  /// dipilih discovery bila ada alamat lain.
  Uri get baseUri {
    if (host.isEmpty) {
      throw StateError('Peer $id belum punya host');
    }
    final zoneIndex = host.indexOf('%');
    final cleanHost = zoneIndex >= 0 ? host.substring(0, zoneIndex) : host;
    return Uri(scheme: 'https', host: cleanHost, port: port);
  }

  bool isFreshAt(int nowMs, Duration timeout) =>
      nowMs - lastSeenMs <= timeout.inMilliseconds;

  /// Kesamaan material: semua field kecuali [lastSeenMs].
  /// Dipakai registry untuk memutuskan perlu emit perubahan ke UI atau tidak,
  /// supaya heartbeat berkala tidak membanjiri stream.
  bool sameMaterialFields(Peer other) =>
      id == other.id &&
      name == other.name &&
      os == other.os &&
      appVersion == other.appVersion &&
      host == other.host &&
      port == other.port;

  Peer copyWith({
    String? name,
    String? os,
    String? appVersion,
    String? host,
    int? port,
    int? lastSeenMs,
  }) {
    return Peer(
      id: id,
      name: name ?? this.name,
      os: os ?? this.os,
      appVersion: appVersion ?? this.appVersion,
      host: host ?? this.host,
      port: port ?? this.port,
      lastSeenMs: lastSeenMs ?? this.lastSeenMs,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is Peer &&
      sameMaterialFields(other) &&
      lastSeenMs == other.lastSeenMs;

  @override
  int get hashCode =>
      Object.hash(id, name, os, appVersion, host, port, lastSeenMs);

  @override
  String toString() => 'Peer($id, $name, $os, $host:$port, v$appVersion)';
}
