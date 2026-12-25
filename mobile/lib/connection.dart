import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dartssh2/dartssh2.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:pinenacl/ed25519.dart';

typedef Json = Map<String, dynamic>;

class MobilePairingOffer {
  const MobilePairingOffer(this.settings, this.identity, this.expires);

  final StudioSettings settings;
  final SSHKeyPair identity;
  final DateTime expires;

  static MobilePairingOffer parse(String code) {
    const prefix = 'turnspan-pair-v1:';
    try {
      if (!code.startsWith(prefix) || code.length > 4096) {
        throw const FormatException();
      }
      final data = jsonDecode(
        utf8.decode(base64Decode(code.substring(prefix.length))),
      ) as Json;
      final settings = StudioSettings.parse(
        data['host'] as String,
        data['username'] as String,
        data['fingerprint'] as String,
      );
      final identity = SSHKeyPair.fromPem(data['identity'] as String).single;
      if (identity is! OpenSSHEd25519KeyPair) throw const FormatException();
      return MobilePairingOffer(
        settings,
        identity,
        DateTime.fromMillisecondsSinceEpoch((data['expires'] as int) * 1000),
      );
    } catch (_) {
      throw const FormatException(
        'Scan the pairing code shown in Turnspan on your Mac.',
      );
    }
  }

  static String publicKey(SSHKeyPair key) =>
      base64Encode(key.toPublicKey().encode());

  static String fingerprintSuffix(SSHKeyPair key) {
    final fingerprint = base64Encode(
      sha256.convert(key.toPublicKey().encode()).bytes,
    ).replaceAll('=', '');
    return fingerprint.substring(fingerprint.length - 8);
  }
}

class StudioSettings {
  const StudioSettings(this.host, this.username, this.fingerprint);

  final String host;
  final String username;
  final String fingerprint;

  static StudioSettings parse(
    String host,
    String username,
    String fingerprint,
  ) {
    host = host.trim();
    username = username.trim();
    final match = RegExp(r'\bSHA256:[A-Za-z0-9+/]{43}(?![A-Za-z0-9+/])')
        .firstMatch(fingerprint);
    if (!RegExp(r'^[a-zA-Z0-9][a-zA-Z0-9.-]{0,252}$').hasMatch(host) ||
        !RegExp(r'^[a-zA-Z0-9_][a-zA-Z0-9_.-]{0,63}$').hasMatch(username) ||
        match == null) {
      throw const FormatException(
        'Enter a Tailscale name or IPv4 address, Mac username, and SHA256 fingerprint.',
      );
    }
    return StudioSettings(host, username, match[0]!);
  }

  Json get json => {
    'host': host,
    'username': username,
    'fingerprint': fingerprint,
  };
}

class PairingStore {
  static const _storage = FlutterSecureStorage(
    iOptions: IOSOptions(
      accessibility: KeychainAccessibility.unlocked_this_device,
    ),
  );
  static const _key = 'turnspan-ssh-identity-v1';
  static const _studio = 'turnspan-studio-v1';
  Future<SSHKeyPair>? _identity;

  PairingStore({bool? checkLinuxKeyring})
    : _needsLinuxKeyring = checkLinuxKeyring ?? Platform.isLinux;

  final bool _needsLinuxKeyring;

  Future<SSHKeyPair> identity() => _identity ??= _loadOrCreate();

  Future<SSHKeyPair> _loadOrCreate() async {
    await _checkLinuxKeyring();
    final saved = await _storage.read(key: _key);
    if (saved != null) return SSHKeyPair.fromPem(saved).single;
    final key = SigningKey.generate();
    final identity = OpenSSHEd25519KeyPair(
      key.verifyKey.asTypedList,
      key.asTypedList,
      'turnspan-mobile',
    );
    await _storage.write(key: _key, value: identity.toPem());
    return identity;
  }

  Future<String> authorization() async {
    final key = (await identity()).toPublicKey().encode();
    const command = r'$HOME/.local/bin/turnspan mobile-host';
    return 'restrict,command="$command" ssh-ed25519 ${base64Encode(key)} turnspan-mobile';
  }

  Future<StudioSettings?> read() async {
    await _checkLinuxKeyring();
    final raw = await _storage.read(key: _studio);
    if (raw == null) return null;
    final value = jsonDecode(raw) as Json;
    return StudioSettings.parse(
      value['host'] as String,
      value['username'] as String,
      value['fingerprint'] as String,
    );
  }

  Future<void> save(StudioSettings settings) async {
    await _checkLinuxKeyring();
    await _storage.write(key: _studio, value: jsonEncode(settings.json));
  }

  Future<void> _checkLinuxKeyring() async {
    if (!_needsLinuxKeyring) return;
    try {
      // Offer recovery before opening the native storage plugin on desktops
      // without a Secret Service provider.
      final probe = await Process.run('gdbus', [
        'call',
        '--session',
        '--timeout',
        '3',
        '--dest',
        'org.freedesktop.secrets',
        '--object-path',
        '/org/freedesktop/secrets',
        '--method',
        'org.freedesktop.Secret.Service.ReadAlias',
        'default',
      ]);
      if (probe.exitCode == 0) return;
    } on ProcessException {
      // A minimal desktop may be missing the D-Bus tool as well.
    }
    throw const StudioException(
      'Start and unlock your desktop’s Secret Service keyring, then reopen Turnspan.',
    );
  }
}

abstract interface class StudioConnection {
  Future<Json> snapshot({bool scan = false});
  Future<Json> activity(Json session);
  Future<void> reply(Json session, String text);
}

class SSHStudio implements StudioConnection {
  SSHStudio(this.settings, this.keys);

  final StudioSettings settings;
  final PairingStore keys;

  Future<bool> requestPairing(MobilePairingOffer offer) async {
    final accepted = await _request({
      'action': 'pair',
      'publicKey': MobilePairingOffer.publicKey(await keys.identity()),
    }, invitation: offer.identity);
    if (accepted is! bool) {
      throw const StudioException(
        'The Mac did not accept the pairing request.',
      );
    }
    return accepted;
  }

  @override
  Future<Json> snapshot({bool scan = false}) async =>
      await _request({'action': scan ? 'scan' : 'snapshot'}) as Json;

  Future<Json> startConversation(String accountID, String text) async =>
      await _request({
        'action': 'start-conversation',
        'accountID': accountID,
        'text': text,
      }, responseTimeout: const Duration(seconds: 120)) as Json;

  Future<Json> refreshUsage() async =>
      await _request({'action': 'refresh-usage'}) as Json;

  @override
  Future<Json> activity(Json session) async =>
      await _request(_sessionRequest('activity', session)) as Json;

  @override
  Future<void> reply(Json session, String text) async {
    final request = _sessionRequest('reply', session)..['text'] = text;
    if (await _request(
          request,
          responseTimeout: Duration(
            seconds: session['isConversation'] == true ? 120 : 32,
          ),
        ) !=
        true) {
      throw const StudioException('The Mac did not confirm the follow-up.');
    }
  }

  Json _sessionRequest(String action, Json session) => {
    'action': action,
    'accountID': session['accountID'],
    'reference': session['reference'],
  };

  Future<Object?> _request(
    Json request, {
    SSHKeyPair? invitation,
    Duration responseTimeout = const Duration(seconds: 55),
  }) async {
    const connectTimeout = Duration(seconds: 8);
    final identity = invitation ?? await keys.identity();
    final SSHSocket socket;
    try {
      socket = await SSHSocket.connect(
        settings.host,
        22,
        timeout: connectTimeout,
      );
    } catch (_) {
      throw const StudioException(
        'Can’t reach the Mac. Check Tailscale and Remote Login.',
      );
    }
    var verified = false;
    var mismatched = false;
    final client = SSHClient(
      socket,
      username: settings.username,
      identities: [identity],
      algorithms: const SSHAlgorithms(hostkey: [SSHHostkeyType.ed25519]),
      handshakeTimeout: connectTimeout,
      authTimeout: connectTimeout,
      onVerifyHostKey: (algorithm, fingerprint) {
        verified = utf8.decode(fingerprint) == settings.fingerprint;
        mismatched = !verified;
        return verified;
      },
    );
    // Preserve the request error even when the same disconnect also closes the client.
    unawaited(client.done.catchError((Object _) {}));
    try {
      final bytes = await _exchange(client, request).timeout(responseTimeout);
      return decodeResponse(bytes);
    } on StudioException {
      rethrow;
    } catch (_) {
      if (mismatched) {
        throw const StudioException(
          'The Mac’s SSH fingerprint does not match. Verify it on the Mac before changing the saved value.',
        );
      }
      final message = switch (request['action']) {
        'pair' when verified =>
          'The invitation is unavailable. Show a new pairing code on the Mac.',
        'start-conversation' => 'The Mac did not confirm the launch. Refresh sessions before starting again.',
        'reply' =>
          'Delivery was not confirmed. Check the conversation before retrying.',
        _ when verified => 'The Mac did not respond. Check that the phone’s key is authorized for Turnspan.',
        _ => 'Can’t reach the Mac. Check Tailscale, Remote Login, and the Mac’s address.',
      };
      throw StudioException(message);
    } finally {
      client.close();
    }
  }

  Future<Uint8List> _exchange(SSHClient client, Json request) async {
    // The forced command on the Mac is bound to the phone's public key.
    final session = await client.execute('turnspan mobile-host');
    final output = BytesBuilder(copy: false);
    final result = session.stdout.drainAvailable((chunk) {
      if (output.length + chunk.length > 4 * 1024 * 1024) {
        throw const StudioException('The session response is too large.');
      }
      output.add(chunk);
    });
    final drained = session.stderr.drain<void>();
    final response = Future.wait<void>([result, drained, session.done]);
    final sent = () async {
      session.stdin.add(
        Uint8List.fromList(utf8.encode(jsonEncode({'version': 1, ...request}))),
      );
      await session.stdin.close();
    }();
    await Future.wait<void>([
      response.then<void>((_) {}),
      sent,
    ], eagerError: true);
    if (session.exitCode != 0) {
      throw const StudioException(
        'The Mac’s Turnspan mobile helper could not start.',
      );
    }
    return output.takeBytes();
  }

  static Object? decodeResponse(Uint8List bytes) {
    try {
      final response = jsonDecode(utf8.decode(bytes)) as Json;
      if (response['error'] case final String message) {
        throw StudioException(message);
      }
      return jsonDecode(utf8.decode(base64Decode(response['value'] as String)));
    } on StudioException {
      rethrow;
    } catch (_) {
      throw const StudioException(
        'Update Turnspan on the Mac to use this mobile build.',
      );
    }
  }
}

extension on Stream<Uint8List> {
  Future<void> drainAvailable(void Function(Uint8List) append) async {
    await for (final chunk in this) {
      append(chunk);
    }
  }
}

class StudioException implements Exception {
  const StudioException(this.message);
  final String message;
  @override
  String toString() => message;
}
