// Cryptographic primitives used by the Quick Share protocol.
//
// Hot paths (AES-256-CBC and HMAC-SHA256, used for every frame and file chunk)
// go through Apple's CommonCrypto via FFI. Elliptic-curve work (P-256 ECDH and
// ECDSA, done a handful of times per connection) uses pointycastle.

import 'dart:ffi';
import 'dart:math';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:pointycastle/ecc/ecc_fp.dart' as fp;
import 'package:pointycastle/export.dart';

final Random _secure = Random.secure();

Uint8List randomBytes(int length) {
  final out = Uint8List(length);
  for (var i = 0; i < length; i++) {
    out[i] = _secure.nextInt(256);
  }
  return out;
}

bool constantTimeEquals(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  var diff = 0;
  for (var i = 0; i < a.length; i++) {
    diff |= a[i] ^ b[i];
  }
  return diff == 0;
}

Uint8List sha256(List<int> data) =>
    SHA256Digest().process(Uint8List.fromList(data));

Uint8List sha512(List<int> data) =>
    SHA512Digest().process(Uint8List.fromList(data));

/// HKDF-SHA256 (RFC 5869).
Uint8List hkdfSha256({
  required List<int> ikm,
  required List<int> salt,
  required List<int> info,
  required int length,
}) {
  final prk = hmacSha256(salt.isEmpty ? Uint8List(32) : salt, ikm);
  final out = BytesBuilder(copy: false);
  var t = Uint8List(0);
  var counter = 1;
  while (out.length < length) {
    t = hmacSha256(prk, [...t, ...info, counter]);
    out.add(t);
    counter++;
  }
  return Uint8List.sublistView(out.toBytes(), 0, length);
}

// ---------------------------------------------------------------------------
// CommonCrypto via FFI
// ---------------------------------------------------------------------------

final DynamicLibrary _libSystem = DynamicLibrary.open('/usr/lib/libSystem.B.dylib');

typedef _CCCryptNative = Int32 Function(
  Uint32 op,
  Uint32 alg,
  Uint32 options,
  Pointer<Uint8> key,
  Size keyLength,
  Pointer<Uint8> iv,
  Pointer<Uint8> dataIn,
  Size dataInLength,
  Pointer<Uint8> dataOut,
  Size dataOutAvailable,
  Pointer<Size> dataOutMoved,
);
typedef _CCCryptDart = int Function(
  int op,
  int alg,
  int options,
  Pointer<Uint8> key,
  int keyLength,
  Pointer<Uint8> iv,
  Pointer<Uint8> dataIn,
  int dataInLength,
  Pointer<Uint8> dataOut,
  int dataOutAvailable,
  Pointer<Size> dataOutMoved,
);
final _CCCryptDart _ccCrypt =
    _libSystem.lookupFunction<_CCCryptNative, _CCCryptDart>('CCCrypt');

typedef _CCHmacNative = Void Function(
  Uint32 alg,
  Pointer<Uint8> key,
  Size keyLength,
  Pointer<Uint8> data,
  Size dataLength,
  Pointer<Uint8> macOut,
);
typedef _CCHmacDart = void Function(
  int alg,
  Pointer<Uint8> key,
  int keyLength,
  Pointer<Uint8> data,
  int dataLength,
  Pointer<Uint8> macOut,
);
final _CCHmacDart _ccHmac =
    _libSystem.lookupFunction<_CCHmacNative, _CCHmacDart>('CCHmac');

const int _kCCEncrypt = 0;
const int _kCCDecrypt = 1;
const int _kCCAlgorithmAES = 0;
const int _kCCOptionPKCS7Padding = 1;
const int _kCCHmacAlgSHA256 = 2;

Pointer<Uint8> _copyIn(Arena arena, List<int> bytes) {
  final p = arena<Uint8>(bytes.isEmpty ? 1 : bytes.length);
  p.asTypedList(bytes.isEmpty ? 1 : bytes.length).setAll(0, bytes);
  return p;
}

Uint8List hmacSha256(List<int> key, List<int> data) {
  return using((arena) {
    final k = _copyIn(arena, key);
    final d = _copyIn(arena, data);
    final out = arena<Uint8>(32);
    _ccHmac(_kCCHmacAlgSHA256, k, key.length, d, data.length, out);
    return Uint8List.fromList(out.asTypedList(32));
  });
}

Uint8List _aesCbc(int op, List<int> key, List<int> iv, List<int> input) {
  if (key.length != 32) throw ArgumentError('AES-256 key must be 32 bytes');
  if (iv.length != 16) throw ArgumentError('IV must be 16 bytes');
  return using((arena) {
    final k = _copyIn(arena, key);
    final v = _copyIn(arena, iv);
    final inp = _copyIn(arena, input);
    final outCap = input.length + 16;
    final out = arena<Uint8>(outCap);
    final moved = arena<Size>();
    final status = _ccCrypt(op, _kCCAlgorithmAES, _kCCOptionPKCS7Padding, k,
        32, v, inp, input.length, out, outCap, moved);
    if (status != 0) {
      throw CryptoException('CCCrypt failed with status $status');
    }
    return Uint8List.fromList(out.asTypedList(moved.value));
  });
}

Uint8List aes256CbcEncrypt(List<int> key, List<int> iv, List<int> plain) =>
    _aesCbc(_kCCEncrypt, key, iv, plain);

Uint8List aes256CbcDecrypt(List<int> key, List<int> iv, List<int> cipher) =>
    _aesCbc(_kCCDecrypt, key, iv, cipher);

class CryptoException implements Exception {
  CryptoException(this.message);
  final String message;
  @override
  String toString() => 'CryptoException: $message';
}

// ---------------------------------------------------------------------------
// AES-GCM (only used to decrypt hidden device names during QR discovery)
// ---------------------------------------------------------------------------

Uint8List aesGcmDecrypt({
  required List<int> key,
  required List<int> iv,
  required List<int> cipherTextAndTag,
  required List<int> aad,
}) {
  final cipher = GCMBlockCipher(AESEngine())
    ..init(
      false,
      AEADParameters(KeyParameter(Uint8List.fromList(key)), 128,
          Uint8List.fromList(iv), Uint8List.fromList(aad)),
    );
  return cipher.process(Uint8List.fromList(cipherTextAndTag));
}

Uint8List aesGcmEncrypt({
  required List<int> key,
  required List<int> iv,
  required List<int> plain,
  required List<int> aad,
}) {
  final cipher = GCMBlockCipher(AESEngine())
    ..init(
      true,
      AEADParameters(KeyParameter(Uint8List.fromList(key)), 128,
          Uint8List.fromList(iv), Uint8List.fromList(aad)),
    );
  return cipher.process(Uint8List.fromList(plain));
}

// ---------------------------------------------------------------------------
// P-256
// ---------------------------------------------------------------------------

final ECDomainParameters p256 = ECCurve_secp256r1();

SecureRandom _pcRandom() {
  final r = FortunaRandom();
  r.seed(KeyParameter(randomBytes(32)));
  return r;
}

BigInt bytesToUnsignedBigInt(List<int> bytes) {
  var result = BigInt.zero;
  for (final b in bytes) {
    result = (result << 8) | BigInt.from(b & 0xff);
  }
  return result;
}

/// Big-endian, left-padded to [length] bytes.
Uint8List bigIntToFixedBytes(BigInt value, int length) {
  final out = Uint8List(length);
  var v = value;
  for (var i = length - 1; i >= 0; i--) {
    out[i] = (v & BigInt.from(0xff)).toInt();
    v = v >> 8;
  }
  if (v != BigInt.zero) throw ArgumentError('value does not fit in $length bytes');
  return out;
}

/// Big-endian two's complement, as used in securemessage.EcP256PublicKey.
Uint8List bigIntToTwosComplement(BigInt value) {
  final fixed = bigIntToFixedBytes(value, 32);
  var start = 0;
  while (start < fixed.length - 1 && fixed[start] == 0 && fixed[start + 1] < 0x80) {
    start++;
  }
  final trimmed = fixed.sublist(start);
  if (trimmed[0] >= 0x80) return Uint8List.fromList([0, ...trimmed]);
  return trimmed;
}

class P256KeyPair {
  P256KeyPair._(this.privateKey, this.publicKey);

  factory P256KeyPair.generate() {
    final gen = ECKeyGenerator()
      ..init(ParametersWithRandom(ECKeyGeneratorParameters(p256), _pcRandom()));
    final pair = gen.generateKeyPair();
    return P256KeyPair._(
        pair.privateKey, pair.publicKey);
  }

  final ECPrivateKey privateKey;
  final ECPublicKey publicKey;

  BigInt get x => publicKey.Q!.x!.toBigInteger()!;
  BigInt get y => publicKey.Q!.y!.toBigInteger()!;

  /// SEC1 compressed point (33 bytes).
  Uint8List get compressedPublicKey => publicKey.Q!.getEncoded(true);

  /// ECDH shared secret: the X coordinate, 32 bytes big-endian.
  Uint8List sharedSecret(ECPublicKey peer) {
    final agreement = ECDHBasicAgreement()..init(privateKey);
    return bigIntToFixedBytes(agreement.calculateAgreement(peer), 32);
  }

  /// ECDSA-SHA256 signature in IEEE P1363 form (r || s, 64 bytes).
  Uint8List signP1363(List<int> message) {
    final signer = ECDSASigner(SHA256Digest(), HMac(SHA256Digest(), 64))
      ..init(true, PrivateKeyParameter<ECPrivateKey>(privateKey));
    final sig = signer.generateSignature(Uint8List.fromList(message)) as ECSignature;
    return Uint8List.fromList([
      ...bigIntToFixedBytes(sig.r, 32),
      ...bigIntToFixedBytes(sig.s, 32),
    ]);
  }
}

/// Builds and validates a P-256 public key from (possibly sign-padded) x/y.
ECPublicKey p256PublicKeyFromXY(List<int> xBytes, List<int> yBytes) {
  final x = bytesToUnsignedBigInt(xBytes);
  final y = bytesToUnsignedBigInt(yBytes);
  final curve = p256.curve as fp.ECCurve;
  final p = curve.q!;
  final a = curve.a!.toBigInteger()!;
  final b = curve.b!.toBigInteger()!;
  if (x >= p || y >= p) throw CryptoException('coordinate out of range');
  // y^2 = x^3 + ax + b (mod p)
  if ((y * y - (x * x * x + a * x + b)) % p != BigInt.zero) {
    throw CryptoException('point is not on the P-256 curve');
  }
  final point = curve.createPoint(x, y);
  if (point.isInfinity) throw CryptoException('point at infinity');
  return ECPublicKey(point, p256);
}
