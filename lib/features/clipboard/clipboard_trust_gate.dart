/// Gerbang kepercayaan clipboard — keputusan final Matt (basis v0.1.2):
/// clipboard mati default (opt-in), hanya antar Trusted Devices, dan
/// enkripsi wajib (pinning sertifikat saat pairing), tanpa plaintext.
///
/// PENTING soal sumber fingerprint: fingerprint yang dicek di sini WAJIB
/// berasal dari bukti kriptografis — sertifikat TLS peer yang terpinning
/// saat pairing, atau handshake bertanda tangan kunci perangkat.
/// Fingerprint/ID yang hanya diklaim lewat broadcast UDP/mDNS, header
/// HTTP, atau field `fromId` pesan BUKAN bukti identitas dan tidak boleh
/// diteruskan ke gerbang ini sebagai identitas terverifikasi.
///
/// Murni Dart, tanpa dependensi, supaya mudah diuji dan dipakai ulang
/// modul pairing (Hana) / transfer (Roxy).
library;

/// Normalisasi fingerprint untuk perbandingan: huruf kecil, buang
/// pemisah `:` / spasi / `-` yang biasa dipakai tampilan fingerprint.
String normalizeFingerprint(String fingerprint) =>
    fingerprint.toLowerCase().replaceAll(RegExp(r'[:\s-]'), '');

/// Perbandingan fingerprint yang tidak berhenti di beda pertama
/// (mengurangi kebocoran timing). Panjang beda tetap false.
bool fingerprintsEqual(String a, String b) {
  final na = normalizeFingerprint(a);
  final nb = normalizeFingerprint(b);
  if (na.isEmpty || nb.isEmpty) return false;
  var diff = na.length ^ nb.length;
  final len = na.length > nb.length ? na.length : nb.length;
  for (var i = 0; i < len; i++) {
    final ca = i < na.length ? na.codeUnitAt(i) : 0;
    final cb = i < nb.length ? nb.codeUnitAt(i) : 0;
    diff |= ca ^ cb;
  }
  return diff == 0;
}

/// Lookup ke daftar Trusted Devices (PairingService/TrustedDeviceStore
/// milik Hana). Mengembalikan true hanya bila [fingerprint] ada di daftar
/// dan belum dicabut.
typedef TrustedFingerprintLookup = bool Function(String fingerprint);

/// Identitas peer yang SUDAH terverifikasi kriptografis oleh lapisan
/// transport/handshake, bukan klaim peer sendiri.
class VerifiedPeerIdentity {
  const VerifiedPeerIdentity({required this.peerId, required this.fingerprint});

  final String peerId;
  final String fingerprint;
}

enum ClipboardGateDecision {
  allow,
  deniedDisabled,
  deniedMissingIdentity,
  deniedUntrusted,
}

/// Keputusan terima/tolak satu koneksi atau pesan clipboard.
/// Fail-closed: tanpa lookup trusted, semua ditolak.
class ClipboardTrustGate {
  const ClipboardTrustGate({this.isTrustedFingerprint});

  final TrustedFingerprintLookup? isTrustedFingerprint;

  bool isTrusted(String? fingerprint) {
    final lookup = isTrustedFingerprint;
    if (lookup == null || fingerprint == null || fingerprint.isEmpty) {
      return false;
    }
    // Kontrak lookup disamakan di kedua sisi: daftar trusted boleh
    // menyimpan bentuk kanonis (hasil normalisasi, mis. TrustedDeviceStore
    // yang menormalisasi ulang di dalam) atau bentuk aslinya. Coba
    // keduanya; tetap fail-closed — harus cocok salah satu persis,
    // dan lookup yang melempar (fingerprint tak valid) berarti ditolak,
    // bukan crash.
    try {
      if (lookup(normalizeFingerprint(fingerprint))) return true;
      return lookup(fingerprint);
    } catch (_) {
      return false;
    }
  }

  ClipboardGateDecision evaluate({
    required bool clipboardEnabled,
    VerifiedPeerIdentity? identity,
  }) {
    if (!clipboardEnabled) return ClipboardGateDecision.deniedDisabled;
    if (identity == null ||
        identity.peerId.isEmpty ||
        identity.fingerprint.isEmpty) {
      return ClipboardGateDecision.deniedMissingIdentity;
    }
    if (!isTrusted(identity.fingerprint)) {
      return ClipboardGateDecision.deniedUntrusted;
    }
    return ClipboardGateDecision.allow;
  }
}
