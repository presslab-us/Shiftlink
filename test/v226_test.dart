// 2.26 : télécommande Android TV en Wi-Fi (protocole Android TV Remote v2).
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:basic_utils/basic_utils.dart' show CryptoUtils;
import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter/foundation.dart' show ValueNotifier, listEquals;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shiftlink/src/actions.dart';
import 'package:shiftlink/src/app_state.dart';
import 'package:shiftlink/src/controller_manager.dart' show LinkState;
import 'package:shiftlink/src/outputs/tv_remote.dart';

import 'tv_remote_ref.dart';

List<int> hex(String s) => [for (var i = 0; i < s.length; i += 2) int.parse(s.substring(i, i + 2), radix: 16)];
BigInt big(String s) => BigInt.parse(s, radix: 16);

/// Lit les messages (longueur varint + message) d'un flux.
Stream<List<int>> frames(Stream<List<int>> s) async* {
  var buf = <int>[];
  await for (final chunk in s) {
    buf = [...buf, ...chunk];
    while (buf.isNotEmpty) {
      var len = 0, shift = 0, i = 0;
      var complete = false;
      while (i < buf.length) {
        final b = buf[i++];
        len |= (b & 0x7F) << shift;
        if (b < 0x80) {
          complete = true;
          break;
        }
        shift += 7;
      }
      if (!complete || buf.length < i + len) break;
      yield buf.sublist(i, i + len);
      buf = buf.sublist(i + len);
    }
  }
}

void main() {
  group('messages identiques à la référence', () {
    test('appairage', () {
      expect(TvProto.pairingRequest('ShiftLink'), hex(atvRef['pairingRequest']!));
      expect(TvProto.options(), hex(atvRef['options']!));
      expect(TvProto.configuration(), hex(atvRef['configuration']!));
      expect(TvProto.secret(List.generate(32, (i) => i)), hex(atvRef['secret']!));
    });

    test('télécommande', () {
      expect(TvProto.configure(611), hex(atvRef['configure']!));
      expect(TvProto.setActive(611), hex(atvRef['setActive']!));
      expect(TvProto.pingResponse(7), hex(atvRef['ping']!));
      expect(TvProto.key(TvKey.up, TvPress.short), hex(atvRef['key']!));
    });

    test('réponses de la TV pendant l’appairage', () {
      expect(TvProto.pairingStep(hex(atvRef['ack']!)), 11);
      expect(TvProto.pairingStep(hex(atvRef['configAck']!)), 31);
      expect(TvProto.pairingStep(hex(atvRef['secretAck']!)), 41);
      expect(TvProto.pairingStep(hex(atvRef['bad']!)), isNull);
      expect(TvProto.pairingStep(TvProto.options()), 20);
    });

    test('longueur en varint au-delà de 127 octets', () {
      final f = TvProto.frame(List.filled(300, 1));
      expect(f.sublist(0, 2), [0xAC, 0x02]);
      expect(f.length, 302);
    });
  });

  group('secret d’appairage', () {
    final clientDer = Uint8List.fromList(hex(atvRef['clientCertDer']!));
    final serverDer = Uint8List.fromList(hex(atvRef['serverCertDer']!));

    test('clé RSA lue dans le certificat', () {
      expect(rsaOfCertificate(clientDer), (big(atvRef['clientN']!), big(atvRef['clientE']!)));
      expect(rsaOfCertificate(serverDer), (big(atvRef['serverN']!), big(atvRef['serverE']!)));
    });

    Uint8List? secretFor(String code) {
      final (cn, ce) = rsaOfCertificate(clientDer);
      final (sn, se) = rsaOfCertificate(serverDer);
      return TvProto.pairingSecret(
        clientModulus: cn,
        clientExponent: ce,
        serverModulus: sn,
        serverExponent: se,
        code: code,
      );
    }

    test('le bon code donne le même secret que la référence', () {
      expect(secretFor(atvRef['code']!), hex(atvRef['hash']!));
      expect(secretFor(atvRef['code']!.toLowerCase()), hex(atvRef['hash']!));
    });

    test('un code faux ou mal formé est refusé', () {
      final code = atvRef['code']!;
      final wrong = ((int.parse(code.substring(0, 2), radix: 16) + 1) & 0xFF).toRadixString(16).padLeft(2, '0');
      expect(secretFor('$wrong${code.substring(2)}'), isNull);
      expect(secretFor('12345'), isNull);
      expect(secretFor('GGGGGG'), isNull);
    });
  });

  testWidgets('actions « TV » : proposées une fois la TV appairée, refusées sans liaison', (tester) async {
    // ignore: invalid_use_of_visible_for_testing_member
    SharedPreferences.setMockInitialValues({'target': 'zwift', 'onboarded': true, 'language': 'fr'});
    final app = AppState(demo: true);
    await tester.runAsync(app.init);
    expect(app.supportedActions.where((a) => a.isTv), isEmpty);
    await app.prefs!.setString('tv.host', '192.168.1.20');
    expect(app.supportedActions.where((a) => a.isTv), hasLength(11));
    expect(app.perform(ShiftAction.tvSelect), isFalse);
  });

  test('appairage puis touches avec une TV simulée en TLS', () async {
    // La TV : son propre certificat, et elle exige celui du téléphone.
    final (tvCert, tvKey) = await createTvCertificate();
    // Le certificat du téléphone, créé d'avance pour que la TV simulée l'accepte
    // (une vraie TV accepte n'importe quel certificat et vérifie le code).
    final (phoneCert, phoneKey) = await createTvCertificate();
    final ctx = SecurityContext()
      ..useCertificateChainBytes(utf8.encode(tvCert))
      ..usePrivateKeyBytes(utf8.encode(tvKey))
      ..setTrustedCertificatesBytes(utf8.encode(phoneCert));
    final pairingServer = await SecureServerSocket.bind(
      InternetAddress.loopbackIPv4,
      TvProto.pairingPort,
      ctx,
      requestClientCertificate: true,
    );
    final remoteServer = await SecureServerSocket.bind(
      InternetAddress.loopbackIPv4,
      TvProto.remotePort,
      ctx,
      requestClientCertificate: true,
    );
    addTearDown(pairingServer.close);
    addTearDown(remoteServer.close);

    final shownCode = Completer<String>();
    final paired = Completer<bool>();
    pairingServer.listen((s) async {
      final (cn, ce) = rsaOfCertificate(s.peerCertificate!.der);
      final (sn, se) = rsaOfCertificate(CryptoUtils.getBytesFromPEMString(tvCert));
      List<int> unsigned(BigInt v) {
        var h = v.toRadixString(16);
        if (h.length.isOdd) h = '0$h';
        return hex(h);
      }

      await for (final m in frames(s)) {
        final f = TvProto.parse(m);
        if (f.containsKey(10)) {
          s.add(TvProto.frame(hex(atvRef['ack']!)));
        } else if (f.containsKey(20)) {
          s.add(TvProto.frame(TvProto.options()));
        } else if (f.containsKey(30)) {
          // La TV tire un code et l'affiche.
          final digest = crypto.sha256.convert([
            ...unsigned(cn),
            ...unsigned(ce),
            ...unsigned(sn),
            ...unsigned(se),
            0xBE,
            0xEF,
          ]).bytes;
          shownCode.complete('${digest[0].toRadixString(16).padLeft(2, '0')}BEEF');
          s.add(TvProto.frame(hex(atvRef['configAck']!)));
        } else if (f.containsKey(40)) {
          final secret = TvProto.msgField(TvProto.parse(TvProto.msgField(f, 40)!), 1)!;
          final expected = crypto.sha256.convert([
            ...unsigned(cn),
            ...unsigned(ce),
            ...unsigned(sn),
            ...unsigned(se),
            0xBE,
            0xEF,
          ]).bytes;
          final ok = listEquals(secret, expected);
          paired.complete(ok);
          s.add(TvProto.frame(ok ? hex(atvRef['secretAck']!) : hex(atvRef['bad']!)));
        }
      }
    });

    final keys = StreamController<List<int>>();
    addTearDown(keys.close);
    final answers = <String>[];
    remoteServer.listen((s) async {
      s.add(TvProto.frame(hex(atvRef['tvConfigure']!)));
      await for (final m in frames(s)) {
        final f = TvProto.parse(m);
        if (f.containsKey(1)) {
          answers.add('configure');
          s.add(TvProto.frame(hex(atvRef['tvSetActive']!)));
        } else if (f.containsKey(2)) {
          answers.add('setActive');
          s.add(TvProto.frame(hex(atvRef['tvPing']!)));
        } else if (f.containsKey(9)) {
          answers.add('ping ${TvProto.intField(TvProto.parse(TvProto.msgField(f, 9)!), 1)}');
          s.add(TvProto.frame(hex(atvRef['tvStart']!)));
        } else if (f.containsKey(10)) {
          keys.add(m);
        }
      }
    });

    final prefs = <String, String>{'tv.cert': phoneCert, 'tv.key': phoneKey};
    final remote = TvRemote(
      log: (_) {},
      read: (k) => prefs[k],
      write: (k, v) async => v == null ? prefs.remove(k) : prefs[k] = v,
    );
    const tv = TvCandidate('127.0.0.1', 'SHIELD');
    expect(await remote.startPairing(tv), isNull);
    final code = await shownCode.future;

    // Mauvais code : refusé sur place, l'appairage reste ouvert.
    final wrong = ((int.parse(code.substring(0, 2), radix: 16) + 1) & 0xFF).toRadixString(16).padLeft(2, '0');
    expect(await remote.finishPairing(tv, '${wrong}BEEF'), isNotNull);

    expect(await remote.finishPairing(tv, code), isNull);
    expect(await paired.future, isTrue);
    expect(prefs['tv.host'], '127.0.0.1');
    expect(prefs['tv.name'], 'SHIELD');

    // Liaison : configure, actif, ping, puis la TV dit qu'elle est prête.
    await remote.state.waitFor(LinkState.connected);
    expect(answers, ['configure', 'setActive', 'ping 42']);

    expect(remote.press(TvKey.center), isTrue);
    expect(await keys.stream.first, TvProto.key(TvKey.center, TvPress.short));
    await remote.disconnect();
    expect(remote.press(TvKey.center), isFalse);
  }, timeout: const Timeout(Duration(minutes: 2)));
}

extension on ValueNotifier<LinkState> {
  Future<void> waitFor(LinkState s) {
    if (value == s) return Future.value();
    final c = Completer<void>();
    void check() {
      if (value == s && !c.isCompleted) {
        removeListener(check);
        c.complete();
      }
    }

    addListener(check);
    return c.future.timeout(const Duration(seconds: 15));
  }
}
