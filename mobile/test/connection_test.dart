import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:turnspan_mobile/connection.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const fingerprint = 'SHA256:abcdefghijklmnopqrstuvwxyzABCDEFGH123456789';

  test('pairing validates the Mac and its pinned fingerprint', () {
    final settings = StudioSettings.parse(
      'studio.example.ts.net',
      'macuser',
      '256 $fingerprint studio (ED25519)',
    );
    expect(settings.fingerprint, fingerprint);
    expect(
      () => StudioSettings.parse('host; command', 'macuser', fingerprint),
      throwsFormatException,
    );
    expect(
      () => StudioSettings.parse('100.90.0.1', 'macuser', ''),
      throwsFormatException,
    );
  });

  test(
    'pairing reuses a device key and exports only a restricted public entry',
    () async {
      FlutterSecureStorage.setMockInitialValues({});
      final first = await PairingStore(checkLinuxKeyring: false)
          .authorization();
      final second = await PairingStore(checkLinuxKeyring: false)
          .authorization();
      expect(second, first);
      expect(
        first,
        startsWith(
          r'restrict,command="$HOME/.local/bin/turnspan mobile-host" ssh-ed25519 ',
        ),
      );
      expect(first, endsWith(' turnspan-mobile'));
      expect(first, isNot(contains('PRIVATE KEY')));
    },
  );

  test('a QR invitation is separate from the phone’s permanent key', () async {
    FlutterSecureStorage.setMockInitialValues({});
    final invitation = await PairingStore(checkLinuxKeyring: false).identity();
    FlutterSecureStorage.setMockInitialValues({});
    final phone = await PairingStore(checkLinuxKeyring: false).identity();
    final payload = jsonEncode({
      'host': 'studio.example.ts.net',
      'username': 'macuser',
      'fingerprint': fingerprint,
      'identity': invitation.toPem(),
      'expires': 1800000000,
    });
    final code = 'turnspan-pair-v1:${base64Encode(utf8.encode(payload))}';
    final offer = MobilePairingOffer.parse(code);
    expect(offer.settings.host, 'studio.example.ts.net');
    expect(offer.settings.fingerprint, fingerprint);
    expect(offer.expires.millisecondsSinceEpoch, 1800000000000);
    expect(
      MobilePairingOffer.publicKey(offer.identity) ==
          MobilePairingOffer.publicKey(invitation),
      isTrue,
    );
    expect(
      MobilePairingOffer.publicKey(offer.identity) ==
          MobilePairingOffer.publicKey(phone),
      isFalse,
    );
    expect(MobilePairingOffer.fingerprintSuffix(phone), hasLength(8));
    expect(
      () => MobilePairingOffer.parse('turnspan-pair-v1:invalid'),
      throwsFormatException,
    );
  });

  test('decodes host responses and surfaces a denied request', () {
    final result = Uint8List.fromList(
      utf8.encode(
        jsonEncode({'value': base64Encode(utf8.encode('{"host":"Studio"}'))}),
      ),
    );
    expect(SSHStudio.decodeResponse(result), {'host': 'Studio'});
    expect(
      () => SSHStudio.decodeResponse(
        Uint8List.fromList(utf8.encode('{"error":"Unavailable"}')),
      ),
      throwsA(isA<StudioException>()),
    );
  });
}
