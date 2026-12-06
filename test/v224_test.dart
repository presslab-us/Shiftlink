import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shiftlink/src/actions.dart';
import 'package:shiftlink/src/app_state.dart';
import 'package:shiftlink/src/controller_manager.dart' show LinkState;
import 'package:shiftlink/src/i18n.dart';
import 'package:shiftlink/src/trainer/gears.dart';
import 'package:shiftlink/src/trainer/trainer_client.dart';
import 'package:shiftlink/src/ui/shifting_page.dart';

void main() {
  group('Comme mon vélo', () {
    test('catalogue : ids uniques, pignons croissants, plateaux cohérents', () {
      expect(cranksets.map((k) => k.id).toSet().length, cranksets.length);
      expect(cassettes.map((k) => k.id).toSet().length, cassettes.length);
      for (final k in cassettes) {
        for (var i = 1; i < k.teeth.length; i++) {
          expect(k.teeth[i], greaterThan(k.teeth[i - 1]), reason: k.id);
        }
        expect(k.teeth.length, inInclusiveRange(10, 12), reason: k.id);
        // L'id dit la plage : « sh11_1128 » = 11-28.
        expect(k.id.endsWith('${k.teeth.first}${k.teeth.last}'), isTrue, reason: k.id);
        // Le nombre de vitesses est celui de la marque : « 11 v » = 11 pignons.
        expect(k.title, '${k.brand} ${k.teeth.length} v', reason: k.id);
        expect(k.teeth.length, lessThanOrEqualTo(ShiftingConfig.maxGears));
      }
      for (final k in cranksets) {
        if (k.isDouble) expect(k.small, lessThan(k.big), reason: k.id);
        expect(k.id, k.isDouble ? '${k.big}_${k.small}' : '1x${k.big}');
      }
    });

    test('cassettes connues : dents exactes', () {
      List<int> t(String id) => cassettes.firstWhere((k) => k.id == id).teeth;
      expect(t('sh11_1128'), [11, 12, 13, 14, 15, 17, 19, 21, 23, 25, 28]);
      expect(t('sh12_1134'), [11, 12, 13, 14, 15, 17, 19, 21, 24, 27, 30, 34]);
      expect(t('sram12_1033'), [10, 11, 12, 13, 14, 15, 17, 19, 21, 24, 28, 33]);
      expect(t('eagle_1052'), [10, 12, 14, 16, 18, 21, 24, 28, 32, 36, 42, 52]);
      // Même cassette que le réglage tout prêt « Route 2×12 ».
      final road12 = gearPresets.firstWhere((p) => p.id == 'road12');
      expect(cassettes.firstWhere((k) => k.id == 'sh12_1134').easyFirst, road12.cogs);
    });

    test('double plateau : une vitesse par pignon, double plateau allumé', () {
      final crank = cranksets.firstWhere((k) => k.id == '50_34');
      final cassette = cassettes.firstWhere((k) => k.id == 'sh11_1128');
      const base = ShiftingConfig(difficulty: 0.8);
      final c = ShiftingConfig.fromBike(crank, cassette, base);
      expect(c.presetId, myBikePresetId);
      expect(c.cogs, [28, 25, 23, 21, 19, 17, 15, 14, 13, 12, 11]);
      expect(c.ring, 50);
      expect(c.smallRing, 34);
      expect(c.doubleRing, isTrue);
      expect(c.custom, isFalse);
      expect(c.classic, isFalse);
      // Les autres réglages ne bougent pas.
      expect(c.difficulty, 0.8);
      expect(c.realCog, 17);

      final g = VirtualGears(config: c);
      expect(g.count, 11);
      expect(g.label(1), '50×28');
      expect(g.label(11), '50×11');
      // Braquet réel 50×17 : la vitesse neutre est le pignon de 17.
      expect(g.cog(g.neutralGear), 17);
      expect(g.ratio(g.neutralGear), closeTo(1, 1e-9));
      expect(g.frontShift(), isTrue);
      expect(g.label(1), '34×28');
      expect(g.gearRatio(1), closeTo(34 / 28, 1e-9));
    });

    test('mono-plateau : pas de petit plateau, l’action plateau est refusée', () {
      final c = ShiftingConfig.fromBike(
        cranksets.firstWhere((k) => k.id == '1x40'),
        cassettes.firstWhere((k) => k.id == 'xplr_1044'),
        const ShiftingConfig(doubleRing: true, smallRing: 34),
      );
      expect(c.smallRing, 0);
      expect(c.doubleRing, isFalse);
      final g = VirtualGears(config: c);
      expect(g.count, 12);
      expect(g.frontShift(), isFalse);
      expect(g.label(1), '40×44');
    });

    test('depuis des vitesses personnalisées : on repasse sur la cassette', () {
      const custom = ShiftingConfig(presetId: 'custom', ratios: [1.0, 2.0, 3.0]);
      final c = ShiftingConfig.fromBike(cranksets.first, cassettes.first, custom);
      expect(c.custom, isFalse);
      expect(c.ratios, isEmpty);
      expect(myBikeOf(c), isNotNull);
    });

    test('retrouve le pédalier et la cassette, gardés après encodage', () {
      final crank = cranksets.firstWhere((k) => k.id == '52_36');
      final cassette = cassettes.firstWhere((k) => k.id == 'campa12_1129');
      final c = ShiftingConfig.decode(ShiftingConfig.fromBike(crank, cassette).encode());
      final mine = myBikeOf(c)!;
      expect(mine.$1, same(crank));
      expect(mine.$2, same(cassette));
      expect('${mine.$1.label} × ${mine.$2.range}', '52/36 × 11-29');
    });

    test('réglages hors catalogue ou autre type : rien de retrouvé', () {
      final c = ShiftingConfig.fromBike(cranksets.first, cassettes.first);
      expect(myBikeOf(c.copyWith(ring: 51)), isNull);
      expect(myBikeOf(c.copyWith(cogs: [30, 20, 11])), isNull);
      expect(myBikeOf(c.copyWith(cogs: const [])), isNull);
      expect(myBikeOf(ShiftingConfig.fromPreset(gearPresets[1])), isNull);
      expect(myBikeOf(c.copyWith(ratios: [1.0])), isNull);
      expect(myBikeOf(const ShiftingConfig()), isNull);
    });

    for (final lang in ['fr', 'de']) {
      testWidgets('fenêtre de choix : valide le pédalier et la cassette touchés ($lang)', (tester) async {
        setLanguage(lang, lang);
        tester.view.physicalSize = const Size(400, 900);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        (Crankset, Cassette)? picked;
        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: Center(
                  child: TextButton(
                    onPressed: () async {
                      picked = await showModalBottomSheet<(Crankset, Cassette)>(
                        context: context,
                        isScrollControlled: true,
                        builder: (_) => const MyBikeSheet(),
                      );
                    },
                    child: const Text('open'),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('open'));
        await tester.pumpAndSettle();
        // Par défaut : 50/34 × 11-28.
        expect(find.text(tr('Choisir {0} × {1}', ['50/34', '11-28'])), findsOneWidget);
        await tester.ensureVisible(find.text('46/30'));
        await tester.tap(find.text('46/30'));
        await tester.pump();
        final chip = find.widgetWithText(ChoiceChip, '11-34');
        // 11-34 existe en 11 et 12 vitesses : on prend celle de Shimano 12 v (la première).
        await tester.ensureVisible(chip.first);
        await tester.tap(chip.first);
        await tester.pump();
        final ok = find.text(tr('Choisir {0} × {1}', ['46/30', '11-34']));
        await tester.ensureVisible(ok);
        await tester.pumpAndSettle();
        await tester.tap(ok);
        await tester.pumpAndSettle();
        expect(picked!.$1.id, '46_30');
        expect(picked!.$2.id, 'sh12_1134');
        setLanguage('fr', 'fr');
      });
    }
  });

  group('trainer pris par une autre appli', () {
    test('attente : 5 s, puis 30 s à partir du 3e échec', () {
      expect(TrainerClient.unreachableAfter, 3);
      expect(TrainerClient.retryDelay(0), const Duration(seconds: 5));
      expect(TrainerClient.retryDelay(2), const Duration(seconds: 5));
      expect(TrainerClient.retryDelay(3), const Duration(seconds: 30));
      expect(TrainerClient.retryDelay(10), const Duration(seconds: 30));
    });

    test('3 échecs d’affilée : injoignable, une seule ligne de conseil ; arrêter remet à zéro', () async {
      // Un port fermé : la connexion Wi-Fi échoue tout de suite.
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final port = server.port;
      await server.close();
      final lines = <String>[];
      final t = TrainerClient(log: lines.add, onBikeData: (_) {});
      for (var i = 1; i <= 2; i++) {
        await t.connectById('wifi:127.0.0.1:$port', 'KICKR');
        expect(t.unreachable.value, isFalse, reason: 'essai $i');
      }
      await t.connectById('wifi:127.0.0.1:$port', 'KICKR');
      expect(t.unreachable.value, isTrue);
      await t.connectById('wifi:127.0.0.1:$port', 'KICKR');
      expect(lines.where((l) => l.contains('toujours injoignable')).length, 1);
      expect(t.state.value, LinkState.disconnected);

      await t.disconnect();
      expect(t.unreachable.value, isFalse);
    });

    test('un autre trainer repart de zéro', () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final port = server.port;
      await server.close();
      final t = TrainerClient(log: (_) {}, onBikeData: (_) {});
      for (var i = 0; i < 3; i++) {
        await t.connectById('wifi:127.0.0.1:$port', 'KICKR');
      }
      expect(t.unreachable.value, isTrue);
      await t.connectById('wifi:127.0.0.2:$port', 'NEO');
      expect(t.unreachable.value, isFalse);
      await t.disconnect();
    });
  });

  group('action sans touche en clavier Bluetooth', () {
    test('le journal dit pourquoi', () async {
      // ignore: invalid_use_of_visible_for_testing_member
      SharedPreferences.setMockInitialValues({});
      final app = AppState(demo: true);
      await app.init();
      await app.setTarget(TargetApp.rouvy);
      await app.setSameDevice(false);
      // Une action sans touche dans le jeu de touches de Rouvy.
      final noKey = ShiftAction.values.firstWhere((a) => !keyPresetFor('rouvy', app.prefs).keys.containsKey(a));
      expect(app.unsentReason(noKey), contains('pas de touche'));
      expect(app.unsentReason(noKey), contains('Rouvy'));
      // Une action qui a sa touche, clavier relié (mode démo) : message d'avant.
      expect(app.keyboard.connectedHost.value, isNotNull);
      expect(app.unsentReason(ShiftAction.shiftUp), contains('non envoyé à Rouvy'));
      // Clavier pas relié.
      app.keyboard.connectedHost.value = null;
      expect(app.unsentReason(ShiftAction.shiftUp), contains('pas relié'));
      expect(app.unsentReason(noKey), contains('pas de touche'));
      // Même appareil (appuis sur l'écran) : message d'avant.
      await app.setSameDevice(true);
      expect(app.unsentReason(noKey), contains('non envoyé à'));
      await app.setSameDevice(false);
      // Autre mode : message d'avant.
      await app.setTarget(TargetApp.obc);
      expect(app.unsentReason(ShiftAction.shiftUp), startsWith('« '));
      expect(app.unsentReason(ShiftAction.shiftUp), contains('non envoyé à'));
    });
  });
}
