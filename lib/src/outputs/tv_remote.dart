// Télécommande Android TV / Google TV en Wi-Fi : ShiftLink se présente comme
// l'appli « Google TV » du téléphone et envoie les touches de la télécommande
// (flèches, OK, retour, accueil, lecture, volume) à la box où tourne l'appli
// d'entraînement (NVIDIA Shield, Chromecast avec Google TV, téléviseurs Android…).
//
// Code écrit pour ShiftLink d'après la description publique du protocole
// « Android TV Remote v2 » (projets androidtvremote2 et androidtv-remote) :
// - annonce mDNS `_androidtvremote2._tcp` ;
// - appairage en TLS sur le port 6467 (messages « polo ») : la box affiche un code
//   de 6 caractères hexadécimaux, le secret envoyé est un SHA-256 des clés RSA
//   des deux certificats et du code ;
// - télécommande en TLS sur le port 6466 avec le même certificat client ;
// - messages protobuf précédés de leur longueur (varint).
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:basic_utils/basic_utils.dart';
import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter/foundation.dart';
import 'package:nsd/nsd.dart' as nsd;
import 'package:pointycastle/asn1.dart' show ASN1Parser, ASN1Sequence;

import '../controller_manager.dart' show LinkState;
import '../i18n.dart';

/// Touches Android (KeyEvent) envoyées à la box.
class TvKey {
  static const home = 3;
  static const back = 4;
  static const up = 19;
  static const down = 20;
  static const left = 21;
  static const right = 22;
  static const center = 23;
  static const volumeUp = 24;
  static const volumeDown = 25;
  static const power = 26;
  static const menu = 82;
  static const playPause = 85;
  static const next = 87;
  static const previous = 88;
}

/// Appui court, début ou fin d'un appui long.
enum TvPress {
  startLong(1),
  endLong(2),
  short(3);

  final int code;
  const TvPress(this.code);
}

/// Une box trouvée sur le réseau.
class TvCandidate {
  final String host;
  final String name;
  const TvCandidate(this.host, this.name);
}

/// Écriture et lecture du protobuf, juste ce qu'il faut pour ce protocole.
class TvProto {
  static const pairingPort = 6467;
  static const remotePort = 6466;
  static const serviceType = '_androidtvremote2._tcp';

  // Fonctions de la télécommande : ping, touches, marche/arrêt, volume, liens d'applis.
  static const features = 1 | 2 | 32 | 64 | 512;

  static const _statusOk = 200;
  static const _hex = 3;
  static const _roleInput = 1;

  static List<int> varint(int v) {
    final out = <int>[];
    var x = v;
    while (x >= 0x80) {
      out.add((x & 0x7F) | 0x80);
      x >>= 7;
    }
    out.add(x);
    return out;
  }

  static List<int> _int(int field, int v) => [...varint(field << 3), ...varint(v)];
  static List<int> _bytes(int field, List<int> v) => [...varint((field << 3) | 2), ...varint(v.length), ...v];
  static List<int> _str(int field, String v) => _bytes(field, utf8.encode(v));

  /// Message précédé de sa longueur.
  static Uint8List frame(List<int> msg) => Uint8List.fromList([...varint(msg.length), ...msg]);

  /// Champs d'un message : numéro → valeurs (entier ou octets).
  static Map<int, List<Object>> parse(List<int> data) {
    final out = <int, List<Object>>{};
    var i = 0;
    (int, int) readVarint() {
      var v = 0, shift = 0;
      while (true) {
        if (i >= data.length) throw const FormatException('varint tronqué');
        final b = data[i++];
        v |= (b & 0x7F) << shift;
        if (b < 0x80) return (v, i);
        shift += 7;
        if (shift > 63) throw const FormatException('varint trop long');
      }
    }

    while (i < data.length) {
      final (key, _) = readVarint();
      final field = key >> 3;
      switch (key & 7) {
        case 0:
          out.putIfAbsent(field, () => []).add(readVarint().$1);
        case 2:
          final (len, _) = readVarint();
          if (i + len > data.length) throw const FormatException('champ tronqué');
          out.putIfAbsent(field, () => []).add(Uint8List.fromList(data.sublist(i, i + len)));
          i += len;
        case 1:
          i += 8;
        case 5:
          i += 4;
        default:
          throw const FormatException('type de champ inconnu');
      }
    }
    return out;
  }

  static int? intField(Map<int, List<Object>> m, int field) => m[field]?.whereType<int>().firstOrNull;
  static Uint8List? msgField(Map<int, List<Object>> m, int field) => m[field]?.whereType<Uint8List>().firstOrNull;

  // --- Appairage (port 6467) ---

  static List<int> _outer(List<int> body) => [..._int(1, 2), ..._int(2, _statusOk), ...body];
  static List<int> get _encoding => [..._int(1, _hex), ..._int(2, 6)];

  static List<int> pairingRequest(String clientName) =>
      _outer(_bytes(10, [..._str(1, 'atvremote'), ..._str(2, clientName)]));
  static List<int> options() => _outer(_bytes(20, [..._bytes(1, _encoding), ..._int(3, _roleInput)]));
  static List<int> configuration() => _outer(_bytes(30, [..._bytes(1, _encoding), ..._int(2, _roleInput)]));
  static List<int> secret(List<int> hash) => _outer(_bytes(40, _bytes(1, hash)));

  /// Étape annoncée par la box : 11 accusé de la demande, 20 options, 31 accusé de
  /// la configuration, 41 accusé du secret. Null si la box répond une erreur.
  static int? pairingStep(List<int> msg) {
    final m = parse(msg);
    if (intField(m, 2) != _statusOk) return null;
    for (final f in const [11, 20, 31, 41]) {
      if (m.containsKey(f)) return f;
    }
    return 0;
  }

  /// Secret de l'appairage, ou null si le code ne correspond pas (premier octet).
  static Uint8List? pairingSecret({
    required BigInt clientModulus,
    required BigInt clientExponent,
    required BigInt serverModulus,
    required BigInt serverExponent,
    required String code,
  }) {
    final c = code.trim().toUpperCase();
    if (!RegExp(r'^[0-9A-F]{6}$').hasMatch(c)) return null;
    final digest = crypto.sha256.convert([
      ..._unsigned(clientModulus),
      ..._unsigned(clientExponent),
      ..._unsigned(serverModulus),
      ..._unsigned(serverExponent),
      ..._hexBytes(c.substring(2)),
    ]).bytes;
    if (digest[0] != int.parse(c.substring(0, 2), radix: 16)) return null;
    return Uint8List.fromList(digest);
  }

  static List<int> _hexBytes(String hex) => [
    for (var i = 0; i < hex.length; i += 2) int.parse(hex.substring(i, i + 2), radix: 16),
  ];

  /// Entier positif en octets, poids fort d'abord, sans zéro devant.
  static List<int> _unsigned(BigInt v) {
    var hex = v.toRadixString(16);
    if (hex.length.isOdd) hex = '0$hex';
    return _hexBytes(hex);
  }

  // --- Télécommande (port 6466) ---

  static List<int> configure(int features) => _bytes(1, [
    ..._int(1, features),
    ..._bytes(2, [
      ..._str(1, 'ShiftLink'),
      ..._str(2, 'ShiftLink'),
      ..._int(3, 1),
      ..._str(4, '1'),
      ..._str(5, 'atvremote'),
      ..._str(6, '1.0.0'),
    ]),
  ]);
  static List<int> setActive(int features) => _bytes(2, _int(1, features));
  static List<int> pingResponse(int val) => _bytes(9, _int(1, val));
  static List<int> key(int code, TvPress press) => _bytes(10, [..._int(1, code), ..._int(2, press.code)]);
}

/// Clé RSA publique (module, exposant) d'un certificat X.509 en DER.
(BigInt, BigInt) rsaOfCertificate(Uint8List der) {
  final cert = ASN1Parser(der).nextObject() as ASN1Sequence;
  final tbs = cert.elements![0] as ASN1Sequence;
  // version [0] facultative, puis numéro, algorithme, émetteur, validité, sujet, clé.
  final hasVersion = tbs.elements![0].tag == 0xA0;
  final spki = tbs.elements![hasVersion ? 6 : 5];
  final key = CryptoUtils.rsaPublicKeyFromDERBytes(spki.encodedBytes!);
  return (key.modulus!, key.publicExponent!);
}

/// Certificat client et clé privée (PEM), créés une fois pour toutes.
Future<(String, String)> createTvCertificate() => Isolate.run(() {
  final pair = CryptoUtils.generateRSAKeyPair();
  final priv = pair.privateKey as RSAPrivateKey;
  final pub = pair.publicKey as RSAPublicKey;
  final csr = X509Utils.generateRsaCsrPem({'CN': 'atvremote'}, priv, pub);
  final cert = X509Utils.generateSelfSignedCertificate(
    priv,
    csr,
    3650,
    serialNumber: '1000',
    sans: ['atvremote'],
    cA: true,
    pathLenConstraint: 0,
  );
  return (cert, CryptoUtils.encodeRSAPrivateKeyToPem(priv));
});

/// Lit les messages (longueur varint + message) d'un flux TLS.
class _Framer {
  final _buf = BytesBuilder(copy: false);
  Uint8List _pending = Uint8List(0);

  List<Uint8List> add(List<int> data) {
    _buf.add(_pending);
    _buf.add(data);
    var bytes = _buf.takeBytes();
    final out = <Uint8List>[];
    while (bytes.isNotEmpty) {
      var len = 0, shift = 0, i = 0;
      var complete = false;
      while (i < bytes.length) {
        final b = bytes[i++];
        len |= (b & 0x7F) << shift;
        if (b < 0x80) {
          complete = true;
          break;
        }
        shift += 7;
      }
      if (!complete || bytes.length < i + len) break;
      out.add(Uint8List.sublistView(bytes, i, i + len));
      bytes = Uint8List.sublistView(bytes, i + len);
    }
    _pending = Uint8List.fromList(bytes);
    return out;
  }
}

class TvRemote {
  final void Function(String) log;

  /// Préférences : certificat, box appairée.
  final String? Function(String) read;
  final Future<void> Function(String, String?) write;

  TvRemote({required this.log, required this.read, required this.write});

  final ValueNotifier<LinkState> state = ValueNotifier(LinkState.disconnected);
  final ValueNotifier<String?> name = ValueNotifier(null);
  final ValueNotifier<List<TvCandidate>> candidates = ValueNotifier(const []);
  final ValueNotifier<bool> scanning = ValueNotifier(false);

  bool get isConnected => state.value == LinkState.connected;
  String? get host => read('tv.host');

  SecureSocket? _socket;
  bool _keep = false;
  Timer? _idle;
  Timer? _retry;
  int _failures = 0;
  int _features = TvProto.features;

  // Appairage en cours.
  SecureSocket? _pairing;
  Completer<int?>? _pairingStep;

  Future<SecurityContext> _context() async {
    var cert = read('tv.cert');
    var key = read('tv.key');
    if (cert == null || key == null) {
      log('Télécommande TV : création du certificat…');
      (cert, key) = await createTvCertificate();
      await write('tv.cert', cert);
      await write('tv.key', key);
    }
    return SecurityContext()
      ..useCertificateChainBytes(utf8.encode(cert))
      ..usePrivateKeyBytes(utf8.encode(key));
  }

  Future<SecureSocket> _open(String host, int port, SecurityContext ctx) => SecureSocket.connect(
    host,
    port,
    context: ctx,
    // La box a son propre certificat, signé par elle-même.
    onBadCertificate: (_) => true,
    timeout: const Duration(seconds: 6),
  );

  /// Cherche les box Android TV / Google TV du réseau Wi-Fi.
  Future<void> scan() async {
    if (scanning.value) return;
    scanning.value = true;
    candidates.value = const [];
    nsd.Discovery? discovery;
    try {
      nsd.disableServiceTypeValidation(true);
      discovery = await nsd.startDiscovery(TvProto.serviceType, ipLookupType: nsd.IpLookupType.v4);
      void onFound() {
        final found = <TvCandidate>[];
        for (final s in discovery!.services) {
          final ip = s.addresses?.firstOrNull?.address ?? s.host;
          if (ip == null || found.any((c) => c.host == ip)) continue;
          found.add(TvCandidate(ip, s.name ?? ip));
        }
        candidates.value = found;
      }

      discovery.addListener(onFound);
      await Future<void>.delayed(const Duration(seconds: 8));
    } catch (e) {
      log('Télécommande TV : recherche impossible ($e)');
    }
    if (discovery != null) {
      try {
        await nsd.stopDiscovery(discovery);
      } catch (_) {}
    }
    scanning.value = false;
  }

  /// Ouvre l'appairage : la box affiche un code. Renvoie un message d'erreur, ou null.
  Future<String?> startPairing(TvCandidate tv) async {
    await cancelPairing();
    await disconnect();
    try {
      final ctx = await _context();
      // ignore: close_sinks
      final s = await _open(tv.host, TvProto.pairingPort, ctx);
      _pairing = s;
      final framer = _Framer();
      s.listen(
        (data) {
          try {
            for (final m in framer.add(data)) {
              final step = TvProto.pairingStep(m);
              if (step == 11) {
                s.add(TvProto.frame(TvProto.options()));
              } else if (step == 20) {
                s.add(TvProto.frame(TvProto.configuration()));
              } else {
                _pairingStep?.complete(step);
                _pairingStep = null;
              }
            }
          } catch (_) {
            _pairingStep?.complete(null);
            _pairingStep = null;
          }
        },
        onError: (_) {
          _pairingStep?.complete(null);
          _pairingStep = null;
        },
        onDone: () {
          _pairingStep?.complete(null);
          _pairingStep = null;
        },
        cancelOnError: true,
      );
      final step = await _waitPairing(() => s.add(TvProto.frame(TvProto.pairingRequest('ShiftLink'))));
      if (step != 31) {
        await cancelPairing();
        return tr('La TV a refusé l’appairage. Réessaie.');
      }
      log('Télécommande TV : code affiché sur ${tv.name}');
      return null;
    } catch (e) {
      await cancelPairing();
      log('Télécommande TV : appairage impossible ($e)');
      return tr('Impossible de joindre la TV. Elle doit être allumée, sur le même Wi-Fi.');
    }
  }

  Future<int?> _waitPairing(void Function() send) {
    final c = Completer<int?>();
    _pairingStep = c;
    send();
    return c.future.timeout(const Duration(seconds: 12), onTimeout: () => null);
  }

  /// Termine l'appairage avec le code affiché par la box. Renvoie un message d'erreur, ou null.
  Future<String?> finishPairing(TvCandidate tv, String code) async {
    final s = _pairing;
    final cert = read('tv.cert');
    if (s == null || cert == null) return tr('L’appairage a expiré. Recommence.');
    final peer = s.peerCertificate;
    if (peer == null) return tr('L’appairage a expiré. Recommence.');
    final (cn, ce) = rsaOfCertificate(CryptoUtils.getBytesFromPEMString(cert));
    final (sn, se) = rsaOfCertificate(peer.der);
    final secret = TvProto.pairingSecret(
      clientModulus: cn,
      clientExponent: ce,
      serverModulus: sn,
      serverExponent: se,
      code: code,
    );
    if (secret == null) return tr('Ce n’est pas le bon code. Regarde bien l’écran de la TV.');
    final step = await _waitPairing(() => s.add(TvProto.frame(TvProto.secret(secret))));
    await cancelPairing();
    if (step != 41) return tr('La TV a refusé le code. Recommence l’appairage.');
    await write('tv.host', tv.host);
    await write('tv.name', tv.name);
    log('Télécommande TV : appairée avec ${tv.name}');
    unawaited(connect());
    return null;
  }

  Future<void> cancelPairing() async {
    final s = _pairing;
    _pairing = null;
    _pairingStep?.complete(null);
    _pairingStep = null;
    try {
      await s?.close();
    } catch (_) {}
    s?.destroy();
  }

  /// Se relie à la box appairée, et s'y relie de nouveau si la liaison tombe.
  Future<void> connect() async {
    final h = host;
    if (h == null) return;
    name.value = read('tv.name') ?? h;
    _keep = true;
    _retry?.cancel();
    if (_socket != null) return;
    state.value = LinkState.connecting;
    var gotMessage = false;
    try {
      final ctx = await _context();
      // ignore: close_sinks
      final s = await _open(h, TvProto.remotePort, ctx);
      if (!_keep) {
        s.destroy();
        return;
      }
      _socket = s;
      final framer = _Framer();
      _resetIdle();
      s.listen(
        (data) {
          _resetIdle();
          try {
            for (final m in framer.add(data)) {
              gotMessage = true;
              _handle(s, m);
            }
          } catch (e) {
            log('Télécommande TV : message illisible ($e)');
          }
        },
        onError: (_) => _lost(s, gotMessage),
        onDone: () => _lost(s, gotMessage),
        cancelOnError: true,
      );
    } catch (e) {
      _socket = null;
      _failures++;
      if (_failures == 1) log('Télécommande TV : ${name.value} injoignable ($e)');
      _scheduleRetry();
    }
  }

  void _handle(SecureSocket s, Uint8List msg) {
    final m = TvProto.parse(msg);
    if (TvProto.msgField(m, 1) case final cfg?) {
      final supported = TvProto.intField(TvProto.parse(cfg), 1) ?? TvProto.features;
      _features = TvProto.features & supported;
      s.add(TvProto.frame(TvProto.configure(_features)));
    } else if (m.containsKey(2)) {
      s.add(TvProto.frame(TvProto.setActive(_features)));
    } else if (TvProto.msgField(m, 8) case final ping?) {
      s.add(TvProto.frame(TvProto.pingResponse(TvProto.intField(TvProto.parse(ping), 1) ?? 0)));
    } else if (m.containsKey(40)) {
      if (!isConnected) log('Télécommande TV : reliée à ${name.value}');
      _failures = 0;
      state.value = LinkState.connected;
    }
  }

  void _resetIdle() {
    _idle?.cancel();
    // La box envoie un ping toutes les 5 s : sans nouvelles, la liaison est morte.
    _idle = Timer(const Duration(seconds: 16), () => _socket?.destroy());
  }

  void _lost(SecureSocket s, bool gotMessage) {
    if (_socket != s) return;
    _socket = null;
    _idle?.cancel();
    s.destroy();
    if (state.value == LinkState.connected) log('Télécommande TV : liaison perdue avec ${name.value}');
    if (!gotMessage) {
      _failures++;
      // Coupé avant le moindre message : la box ne reconnaît plus le certificat.
      if (_failures == 2) {
        log('Télécommande TV : ${name.value} refuse la liaison. Oublie-la puis appaire-la de nouveau.');
      }
    }
    _scheduleRetry();
  }

  void _scheduleRetry() {
    if (!_keep) {
      state.value = LinkState.disconnected;
      return;
    }
    state.value = LinkState.connecting;
    final wait = Duration(seconds: (2 << _failures.clamp(0, 4)).clamp(2, 30));
    _retry?.cancel();
    _retry = Timer(wait, connect);
  }

  /// Envoie une touche. False si la box n'est pas reliée.
  bool press(int keyCode, [TvPress press = TvPress.short]) {
    final s = _socket;
    if (s == null || !isConnected) return false;
    try {
      s.add(TvProto.frame(TvProto.key(keyCode, press)));
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> disconnect() async {
    _keep = false;
    _retry?.cancel();
    _idle?.cancel();
    final s = _socket;
    _socket = null;
    s?.destroy();
    state.value = LinkState.disconnected;
  }

  /// Oublie la box (le certificat reste : la box le reconnaîtra si on la rappaire).
  Future<void> forget() async {
    await disconnect();
    await write('tv.host', null);
    await write('tv.name', null);
    name.value = null;
  }
}
