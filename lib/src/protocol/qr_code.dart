import 'dart:convert';
import 'dart:typed_data';

import 'crypto.dart';
import 'endpoint_info.dart';

/// A QR code that a phone scans with its camera. Scanning makes the phone
/// advertise itself with a token derived from this key, so we can find it and
/// connect without the BLE trigger macOS cannot send.
class QrCodeSession {
  QrCodeSession._(this.keyPair, this.keyBytes)
      : advertisingToken = hkdfSha256(
            ikm: keyBytes,
            salt: const [],
            info: utf8.encode('advertisingContext'),
            length: 16),
        nameEncryptionKey = hkdfSha256(
            ikm: keyBytes,
            salt: const [],
            info: utf8.encode('encryptionKey'),
            length: 16);

  factory QrCodeSession.generate() {
    final kp = P256KeyPair.generate();
    return QrCodeSession._(kp, Uint8List.fromList([0, 0, ...kp.compressedPublicKey]));
  }

  final P256KeyPair keyPair;
  final Uint8List keyBytes;
  final Uint8List advertisingToken;
  final Uint8List nameEncryptionKey;

  String get url => 'https://quickshare.google/qrcode#key=${base64UrlNoPad(keyBytes)}';

  /// Whether [info] was advertised in response to this QR code. Returns the
  /// device name (decrypting it for hidden devices), or null if no match.
  String? match(EndpointInfo info) {
    final data = info.qrCodeData;
    if (data == null) return null;
    if (constantTimeEquals(data, advertisingToken)) {
      return info.name ?? 'Android device';
    }
    if (data.length > 12 + 16) {
      try {
        final plain = aesGcmDecrypt(
          key: nameEncryptionKey,
          iv: data.sublist(0, 12),
          cipherTextAndTag: data.sublist(12),
          aad: advertisingToken,
        );
        return utf8.decode(plain, allowMalformed: true);
      } catch (_) {
        return null;
      }
    }
    return null;
  }

  /// Signature that lets the phone skip its own confirmation prompt.
  Uint8List handshakeSignature(List<int> authKey) => keyPair.signP1363(authKey);
}
