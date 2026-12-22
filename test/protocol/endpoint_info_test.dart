import 'dart:convert';
import 'dart:typed_data';

import 'package:quick_drop/src/protocol/crypto.dart';
import 'package:quick_drop/src/protocol/endpoint_info.dart';
import 'package:quick_drop/src/protocol/qr_code.dart';
import 'package:quick_drop/src/protocol/session.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('service instance name round trips', () {
    final name = serviceInstanceName('AB12');
    expect(name.contains('='), isFalse);
    expect(endpointIdFromServiceName(name), 'AB12');
    expect(endpointIdFromServiceName('not-a-quickshare-name'), isNull);
  });

  test('endpoint info round trips name, type and TLVs', () {
    final info = EndpointInfo(
        deviceType: DeviceType.laptop, name: 'Usama’s MacBook Pro', qrCodeData: Uint8List.fromList([9, 9]), vendorId: 1);
    final decoded = EndpointInfo.decode(info.encode());
    expect(decoded.deviceType, DeviceType.laptop);
    expect(decoded.name, 'Usama’s MacBook Pro');
    expect(decoded.hidden, isFalse);
    expect(decoded.qrCodeData, [9, 9]);
    expect(decoded.vendorId, 1);
  });

  test('long names are truncated on a character boundary', () {
    final info = EndpointInfo(deviceType: DeviceType.laptop, name: '😀' * 100);
    final decoded = EndpointInfo.decode(info.encode());
    expect(utf8.encode(decoded.name!).length, lessThanOrEqualTo(255));
    expect(decoded.name!.runes.every((r) => r == '😀'.runes.first), isTrue);
  });

  test('QR code matches visible and hidden advertisements', () {
    final qr = QrCodeSession.generate();
    expect(qr.url, startsWith('https://quickshare.google/qrcode#key='));
    expect(qr.keyBytes.length, 35);

    final visible = EndpointInfo(deviceType: DeviceType.phone, name: 'Pixel 9', qrCodeData: qr.advertisingToken);
    expect(qr.match(EndpointInfo.decode(visible.encode())), 'Pixel 9');

    final iv = randomBytes(12);
    final enc = aesGcmEncrypt(key: qr.nameEncryptionKey, iv: iv, plain: utf8.encode('Galaxy S25'), aad: qr.advertisingToken);
    final hidden = EndpointInfo(
        deviceType: DeviceType.phone, name: null, hidden: true, qrCodeData: Uint8List.fromList([...iv, ...enc]));
    expect(qr.match(EndpointInfo.decode(hidden.encode())), 'Galaxy S25');

    final other = EndpointInfo(deviceType: DeviceType.phone, name: 'x', qrCodeData: randomBytes(16));
    expect(qr.match(other), isNull);
  });

  test('file names from the network are sanitized', () {
    expect(sanitizeFileName('../../etc/passwd'), 'passwd');
    expect(sanitizeFileName('..\\..\\evil.txt'), 'evil.txt');
    expect(sanitizeFileName('.hidden'), 'hidden');
    expect(sanitizeFileName(''), 'File');
    expect(sanitizeFileName('a:b\u0000c.jpg'), 'a_b_c.jpg');
  });
}
