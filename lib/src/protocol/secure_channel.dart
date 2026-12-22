// SecureMessage wrapping (AES-256-CBC + HMAC-SHA256) of DeviceToDeviceMessages.

import 'dart:typed_data';

import '../proto/device_to_device_messages.pb.dart' as d2d;
import '../proto/securegcm.pb.dart' as gcm;
import '../proto/securegcm.pbenum.dart' as gcm_enum;
import '../proto/securemessage.pb.dart' as sm;
import 'crypto.dart';
import 'frame_io.dart';
import 'ukey2.dart';

class SecureChannel {
  SecureChannel(this.keys);

  final SessionKeys keys;
  int _sendSeq = 0;
  int _recvSeq = 0;

  static final Uint8List _publicMetadata = (gcm.GcmMetadata()
        ..type = gcm_enum.Type.DEVICE_TO_DEVICE_MESSAGE
        ..version = 1)
      .writeToBuffer();

  Uint8List seal(List<int> plaintextMessage) {
    _sendSeq++;
    final inner = (d2d.DeviceToDeviceMessage()
          ..sequenceNumber = _sendSeq
          ..message = plaintextMessage)
        .writeToBuffer();
    final iv = randomBytes(16);
    final body = aes256CbcEncrypt(keys.encryptKey, iv, inner);
    final headerAndBody = (sm.HeaderAndBody()
          ..header = (sm.Header()
            ..encryptionScheme = sm.EncScheme.AES_256_CBC
            ..signatureScheme = sm.SigScheme.HMAC_SHA256
            ..iv = iv
            ..publicMetadata = _publicMetadata)
          ..body = body)
        .writeToBuffer();
    return (sm.SecureMessage()
          ..headerAndBody = headerAndBody
          ..signature = hmacSha256(keys.sendHmacKey, headerAndBody))
        .writeToBuffer();
  }

  Uint8List open(List<int> frame) {
    final msg = sm.SecureMessage.fromBuffer(frame);
    if (!msg.hasHeaderAndBody() || !msg.hasSignature()) {
      throw ProtocolException('malformed secure message');
    }
    final expected = hmacSha256(keys.receiveHmacKey, msg.headerAndBody);
    if (!constantTimeEquals(expected, msg.signature)) {
      throw ProtocolException('message signature mismatch');
    }
    final hb = sm.HeaderAndBody.fromBuffer(msg.headerAndBody);
    if (hb.header.encryptionScheme != sm.EncScheme.AES_256_CBC ||
        hb.header.signatureScheme != sm.SigScheme.HMAC_SHA256) {
      throw ProtocolException('unexpected secure message scheme');
    }
    final plain = aes256CbcDecrypt(keys.decryptKey, hb.header.iv, hb.body);
    final inner = d2d.DeviceToDeviceMessage.fromBuffer(plain);
    _recvSeq++;
    if (inner.sequenceNumber != _recvSeq) {
      throw ProtocolException(
          'unexpected sequence number ${inner.sequenceNumber}, wanted $_recvSeq');
    }
    return Uint8List.fromList(inner.message);
  }
}
