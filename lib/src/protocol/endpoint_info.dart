import 'dart:convert';
import 'dart:typed_data';

import 'crypto.dart';

/// Bonjour service type used by Quick Share over Wi-Fi LAN.
/// "FC9F5ED42C8A" is the start of SHA-256("NearbySharing").
const String serviceType = '_FC9F5ED42C8A._tcp';
const List<int> serviceIdHash = [0xFC, 0x9F, 0x5E];

enum DeviceType {
  unknown(0),
  phone(1),
  tablet(2),
  laptop(3),
  car(4),
  foldable(5),
  xr(6);

  const DeviceType(this.code);
  final int code;

  static DeviceType fromCode(int code) => DeviceType.values
      .firstWhere((t) => t.code == code, orElse: () => DeviceType.unknown);
}

String base64UrlNoPad(List<int> bytes) =>
    base64Url.encode(bytes).replaceAll('=', '');

Uint8List base64UrlDecodeLenient(String s) {
  var t = s.trim().replaceAll('+', '-').replaceAll('/', '_');
  while (t.length % 4 != 0) {
    t += '=';
  }
  return base64Url.decode(t);
}

const String _endpointAlphabet =
    'ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789';

String randomEndpointId() {
  final r = randomBytes(4);
  return String.fromCharCodes(
      r.map((b) => _endpointAlphabet.codeUnitAt(b % _endpointAlphabet.length)));
}

/// The Bonjour instance name: base64url of
/// [0x23, endpointId(4), serviceIdHash(3), 0x00, 0x00].
String serviceInstanceName(String endpointId) {
  final id = ascii.encode(endpointId);
  if (id.length != 4) throw ArgumentError('endpoint id must be 4 ASCII chars');
  return base64UrlNoPad([0x23, ...id, ...serviceIdHash, 0, 0]);
}

/// Parses a Bonjour instance name. Returns the endpoint id, or null if the
/// name does not belong to a Quick Share endpoint.
String? endpointIdFromServiceName(String name) {
  try {
    final b = base64UrlDecodeLenient(name);
    if (b.length < 8 || b[0] != 0x23) return null;
    if (b[5] != serviceIdHash[0] || b[6] != serviceIdHash[1] || b[7] != serviceIdHash[2]) {
      return null;
    }
    return ascii.decode(b.sublist(1, 5), allowInvalid: true);
  } catch (_) {
    return null;
  }
}

class EndpointInfo {
  EndpointInfo({
    required this.deviceType,
    required this.name,
    this.hidden = false,
    this.qrCodeData,
    this.vendorId,
    Uint8List? metadata,
  }) : metadata = metadata ?? randomBytes(16);

  final DeviceType deviceType;

  /// Plain-text device name; null when the device is hidden.
  final String? name;
  final bool hidden;

  /// TLV type 1: either the QR advertising token or the encrypted name.
  final Uint8List? qrCodeData;
  final int? vendorId;
  final Uint8List metadata;

  Uint8List encode() {
    final out = BytesBuilder();
    final visibilityBit = hidden ? 1 : 0;
    out.addByte(((0 & 0x7) << 5) | (visibilityBit << 4) | ((deviceType.code & 0x7) << 1));
    out.add(metadata);
    if (!hidden) {
      final nameBytes = truncateUtf8(name ?? '', 255);
      out.addByte(nameBytes.length);
      out.add(nameBytes);
    }
    if (qrCodeData != null) {
      out.addByte(1);
      out.addByte(qrCodeData!.length);
      out.add(qrCodeData!);
    }
    if (vendorId != null) {
      out.add([2, 1, vendorId!]);
    }
    return out.toBytes();
  }

  static EndpointInfo decode(List<int> data) {
    if (data.length < 17) throw const FormatException('endpoint info too short');
    final first = data[0];
    final hidden = ((first >> 4) & 1) == 1;
    final type = DeviceType.fromCode((first >> 1) & 0x7);
    final metadata = Uint8List.fromList(data.sublist(1, 17));
    var pos = 17;
    String? name;
    if (!hidden) {
      if (pos >= data.length) throw const FormatException('missing name length');
      final len = data[pos++];
      if (pos + len > data.length) throw const FormatException('name truncated');
      name = utf8.decode(data.sublist(pos, pos + len), allowMalformed: true);
      pos += len;
    }
    Uint8List? qr;
    int? vendor;
    while (pos + 2 <= data.length) {
      final t = data[pos];
      final l = data[pos + 1];
      pos += 2;
      if (pos + l > data.length) break;
      final v = Uint8List.fromList(data.sublist(pos, pos + l));
      pos += l;
      if (t == 1) qr = v;
      if (t == 2 && l >= 1) vendor = v[0];
    }
    return EndpointInfo(
      deviceType: type,
      name: name,
      hidden: hidden,
      qrCodeData: qr,
      vendorId: vendor,
      metadata: metadata,
    );
  }
}

/// UTF-8 encodes [s], truncating on a character boundary to at most [max] bytes.
Uint8List truncateUtf8(String s, int max) {
  final out = BytesBuilder();
  for (final rune in s.runes) {
    final enc = utf8.encode(String.fromCharCode(rune));
    if (out.length + enc.length > max) break;
    out.add(enc);
  }
  return out.toBytes();
}
