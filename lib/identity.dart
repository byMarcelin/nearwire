import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:asn1lib/asn1lib.dart';
import 'package:crypto/crypto.dart' as crypto;
import 'package:pointycastle/export.dart';

final _random = Random.secure();

Uint8List _randomBytes(int length) =>
    Uint8List.fromList(List.generate(length, (_) => _random.nextInt(256)));

String secret() => base64UrlEncode(_randomBytes(24));

String pairingCode(
  String senderPin,
  String receiverPin,
  String senderNonce,
  String receiverNonce,
) {
  final bytes = crypto.sha256
      .convert(
        utf8.encode(
          'nearwire-pair-v1:$senderPin:$receiverPin:$senderNonce:$receiverNonce',
        ),
      )
      .bytes;
  return (ByteData.sublistView(Uint8List.fromList(bytes)).getUint32(0) %
          1000000)
      .toString()
      .padLeft(6, '0');
}

String fingerprint(List<int> der) => crypto.sha256.convert(der).toString();

bool sameSecret(String a, String b) {
  if (a.length != b.length) return false;
  var difference = 0;
  for (var i = 0; i < a.length; i++) {
    difference |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
  }
  return difference == 0;
}

ASN1Sequence _sequence(List<ASN1Object> elements) {
  final sequence = ASN1Sequence();
  elements.forEach(sequence.add);
  return sequence;
}

ASN1ObjectIdentifier _oid(String identifier) =>
    ASN1ObjectIdentifier.fromComponentString(identifier);

/// An ephemeral P-256 TLS identity. Peers trust its SHA-256 pin from the invite
/// or discovery and never use the platform root store for this connection.
({Uint8List certificate, Uint8List privateKey}) createIdentity() {
  final curve = ECDomainParameters('prime256v1');
  final random = FortunaRandom()..seed(KeyParameter(_randomBytes(32)));
  final generator = ECKeyGenerator()
    ..init(ParametersWithRandom(ECKeyGeneratorParameters(curve), random));
  final pair = generator.generateKeyPair();
  final publicKey = pair.publicKey;
  final privateKey = pair.privateKey;
  final point = publicKey.Q!.getEncoded(false);
  final publicAlgorithm = _sequence([
    _oid('1.2.840.10045.2.1'),
    _oid('1.2.840.10045.3.1.7'),
  ]);
  final signatureAlgorithm = _sequence([_oid('1.2.840.10045.4.3.2')]);
  final name = _sequence([
    ASN1Set()..add(_sequence([_oid('2.5.4.3'), ASN1UTF8String('Nearwire')])),
  ]);
  final now = DateTime.now().toUtc();
  final serial =
      BigInt.parse(
        _randomBytes(16).map((b) => b.toRadixString(16).padLeft(2, '0')).join(),
        radix: 16,
      ) +
      BigInt.one;
  final body = _sequence([
    ASN1Integer(serial),
    signatureAlgorithm,
    name,
    _sequence([
      ASN1UtcTime(now.subtract(const Duration(days: 1))),
      ASN1UtcTime(now.add(const Duration(days: 30))),
    ]),
    name,
    _sequence([publicAlgorithm, ASN1BitString(point)]),
  ]);
  final signer = ECDSASigner(SHA256Digest(), HMac(SHA256Digest(), 64))
    ..init(true, PrivateKeyParameter<ECPrivateKey>(privateKey));
  final signature = signer.generateSignature(body.encodedBytes) as ECSignature;
  final certificate = _sequence([
    body,
    signatureAlgorithm,
    ASN1BitString(
      _sequence([ASN1Integer(signature.r), ASN1Integer(signature.s)])
          .encodedBytes,
    ),
  ]).encodedBytes;

  final scalarHex = privateKey.d!.toRadixString(16).padLeft(64, '0');
  final scalar = List.generate(
    32,
    (i) => int.parse(scalarHex.substring(i * 2, i * 2 + 2), radix: 16),
  );
  final privateKeyDer = _sequence([
    ASN1Integer(BigInt.zero),
    publicAlgorithm,
    ASN1OctetString(
      _sequence([ASN1Integer(BigInt.one), ASN1OctetString(scalar)])
          .encodedBytes,
    ),
  ]).encodedBytes;
  return (certificate: certificate, privateKey: privateKeyDer);
}

SecurityContext serverContext(Uint8List certificate, Uint8List privateKey) =>
    SecurityContext(withTrustedRoots: false)
      ..minimumTlsProtocolVersion = TlsProtocolVersion.tls1_2
      ..useCertificateChainBytes(_pem('CERTIFICATE', certificate))
      ..usePrivateKeyBytes(_pem('PRIVATE KEY', privateKey));

List<int> _pem(String type, Uint8List bytes) {
  final base64 = base64Encode(bytes);
  final content = RegExp(r'.{1,64}')
      .allMatches(base64)
      .map((line) => line[0])
      .join('\n');
  return ascii.encode('-----BEGIN $type-----\n$content\n-----END $type-----\n');
}
