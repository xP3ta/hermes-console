// SPDX-License-Identifier: GPL-3.0-only
// The server key check that decides whether a tunnel may open: the same key
// passes, a different one is asked about as "changed" and never replaces the
// saved one unless it is trusted.
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/secure_storage.dart';
import 'package:hermes_android/core/services/ssh_manager.dart';

import '../support/onboarding_fakes.dart';

Uint8List _fp(String canonical) => Uint8List.fromList(canonical.codeUnits);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late SshManager manager;
  late List<String> scopes;
  final asked = <SshHostKeyPrompt>[];

  Future<bool> check(String fp, {required bool trust}) =>
      manager.verifyHostKey(scopes, 'ssh-ed25519', _fp(fp), (prompt) async {
        asked.add(prompt);
        return trust;
      });

  setUp(() async {
    manager = SshManager(SecureStorage(), await onboardingManager());
    scopes = [SshManager.serverScope('srv.example.com', 22)];
    asked.clear();
  });

  test('a new server is asked about once and then remembered', () async {
    expect(await check('SHA256:one', trust: true), isTrue);
    expect(asked.single.isNew, isTrue);
    expect(asked.single.changed, isFalse);
    expect(await manager.knownFingerprint(scopes.single), 'SHA256:one');

    asked.clear();
    expect(await check('SHA256:one', trust: false), isTrue);
    expect(asked, isEmpty, reason: 'the known key passes unasked');
  });

  test('a changed key blocks and keeps the key on record', () async {
    await check('SHA256:one', trust: true);
    asked.clear();

    expect(await check('SHA256:two', trust: false), isFalse);
    expect(asked.single.changed, isTrue);
    expect(asked.single.fingerprint, 'SHA256:two');
    expect(await manager.knownFingerprint(scopes.single), 'SHA256:one');
  });

  test('a changed key confirmed by the person replaces the old one', () async {
    await check('SHA256:one', trust: true);
    expect(await check('SHA256:two', trust: true), isTrue);
    expect(await manager.knownFingerprint(scopes.single), 'SHA256:two');
    asked.clear();
    expect(await check('SHA256:two', trust: false), isTrue);
    expect(asked, isEmpty);
  });

  test('the key belongs to the server, whatever the connection', () async {
    await check('SHA256:one', trust: true);
    final other = [
      SshManager.serverScope('SRV.example.com', 22),
      'another-connection',
    ];
    asked.clear();
    final ok = await manager.verifyHostKey(
      other,
      'ssh-ed25519',
      _fp('SHA256:one'),
      (prompt) async => false,
    );
    expect(ok, isTrue, reason: 'same server, written in capitals');
    final elsewhere = SshManager.serverScope('srv.example.com', 2222);
    expect(await manager.knownFingerprint(elsewhere), isNull);
  });

  group('the tunnel and the terminal of one connection (H19)', () {
    const cfg = SshConfig(
      host: 'srv.example.com',
      port: 22,
      username: 'me',
      method: SshAuthMethod.key,
    );
    final terminal = SshManager.hostKeyScopesOf('conn-1', cfg);

    Future<bool> terminalSees(String fp, {required bool trust}) =>
        manager.verifyHostKey(terminal, 'ssh-ed25519', _fp(fp), (p) async {
          asked.add(p);
          return trust;
        });

    test('a key the tunnel trusted is not asked again', () async {
      // The tunnel trusts the server's key in the server's scope.
      expect(await check('SHA256:one', trust: true), isTrue);
      asked.clear();
      expect(await terminalSees('SHA256:one', trust: false), isTrue);
      expect(asked, isEmpty);
    });

    test('and one the terminal trusted counts for the tunnel', () async {
      expect(await terminalSees('SHA256:one', trust: true), isTrue);
      asked.clear();
      expect(await check('SHA256:one', trust: false), isTrue);
      expect(asked, isEmpty);
    });

    test('another key still asks, as changed, and keeps both', () async {
      await check('SHA256:one', trust: true);
      asked.clear();
      expect(await terminalSees('SHA256:two', trust: false), isFalse);
      expect(asked.single.changed, isTrue);
      expect(await manager.knownFingerprint(scopes.single), 'SHA256:one');
      expect(await manager.knownFingerprint('conn-1'), isNull);
    });

    test('the same key on another port is another server', () async {
      await check('SHA256:one', trust: true);
      asked.clear();
      const other = SshConfig(
        host: 'srv.example.com',
        port: 2222,
        username: 'me',
        method: SshAuthMethod.key,
      );
      final ok = await manager.verifyHostKey(
        SshManager.hostKeyScopesOf('conn-2', other),
        'ssh-ed25519',
        _fp('SHA256:one'),
        (p) async {
          asked.add(p);
          return false;
        },
      );
      expect(ok, isFalse);
      expect(asked.single.isNew, isTrue);
    });

    // Security review finding 10: a key the person accepts replaces any
    // other one the connection's own record still held.
    Future<bool> tunnelSees(String fp, {required bool trust}) =>
        manager.verifyHostKey(scopes, 'ssh-ed25519', _fp(fp), (p) async {
          asked.add(p);
          return trust;
        }, replaceScopes: ['conn-1']);

    test('a changed key accepted in the tunnel ends the old one', () async {
      expect(await terminalSees('SHA256:old', trust: true), isTrue);
      asked.clear();
      expect(await tunnelSees('SHA256:new', trust: true), isTrue);
      expect(asked.single.changed, isTrue);
      expect(await manager.knownFingerprint('conn-1'), 'SHA256:new');
      asked.clear();
      // The old key no longer passes through the connection's record.
      expect(await terminalSees('SHA256:old', trust: false), isFalse);
      expect(asked.single.changed, isTrue);
    });

    test('a refused key replaces nothing', () async {
      expect(await terminalSees('SHA256:old', trust: true), isTrue);
      expect(await tunnelSees('SHA256:new', trust: false), isFalse);
      expect(await manager.knownFingerprint('conn-1'), 'SHA256:old');
      expect(await manager.knownFingerprint(scopes.single), 'SHA256:old');
    });

    test('a new server key replaces an older one of the connection', () async {
      await manager.saveFingerprint('conn-1', 'SHA256:old');
      expect(await tunnelSees('SHA256:new', trust: true), isTrue);
      expect(asked.single.isNew, isTrue);
      expect(await manager.knownFingerprint('conn-1'), 'SHA256:new');
    });

    test('a connection with no key on record stays without one', () async {
      expect(await tunnelSees('SHA256:new', trust: true), isTrue);
      expect(await manager.knownFingerprint('conn-1'), isNull);
    });

    test('an old key of the connection does not hide the server\'s', () async {
      await manager.saveFingerprint('conn-1', 'SHA256:old');
      await check('SHA256:one', trust: true);
      asked.clear();
      expect(await terminalSees('SHA256:one', trust: false), isTrue);
      expect(asked, isEmpty);
    });

    // Security review r2: another saved connection to the same server keeps
    // the key it had when the person accepted a new one elsewhere; the
    // server's record still asks about the old key.
    test('another connection\'s old key is asked about', () async {
      expect(await terminalSees('SHA256:old', trust: true), isTrue);
      final second = SshManager.hostKeyScopesOf('conn-2', cfg);
      expect(
        await manager.verifyHostKey(
          second,
          'ssh-ed25519',
          _fp('SHA256:new'),
          (p) async => true,
        ),
        isTrue,
      );
      expect(await manager.knownFingerprint('conn-1'), 'SHA256:old');
      asked.clear();
      expect(await terminalSees('SHA256:old', trust: false), isFalse);
      expect(asked.single.changed, isTrue);
      expect(asked.single.fingerprint, 'SHA256:old');
      expect(await manager.knownFingerprint(scopes.single), 'SHA256:new');
      asked.clear();
      expect(await terminalSees('SHA256:new', trust: false), isTrue);
      expect(asked, isEmpty, reason: 'the server\'s key passes unasked');
    });

    test('accepting it again makes it the server\'s', () async {
      expect(await terminalSees('SHA256:old', trust: true), isTrue);
      await manager.saveFingerprint(scopes.single, 'SHA256:new');
      expect(await terminalSees('SHA256:old', trust: true), isTrue);
      expect(await manager.knownFingerprint(scopes.single), 'SHA256:old');
    });
  });
}
