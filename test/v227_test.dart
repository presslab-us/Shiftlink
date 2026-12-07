// 2.27 : cibles ERG sur un bouton, arrêt de sécurité des répétitions.
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shiftlink/src/actions.dart';
import 'package:shiftlink/src/app_state.dart';
import 'package:shiftlink/src/controllers/driver.dart';
import 'package:shiftlink/src/gestures.dart';
import 'package:shiftlink/src/trainer/ftms.dart';
import 'package:shiftlink/src/trainer/gears.dart';
import 'package:shiftlink/src/trainer/proxy.dart';

void main() {
  group('cibles ERG : réglages', () {
    test('valeurs par défaut, encodage et relecture', () {
      const d = ShiftingConfig();
      expect(d.ergPreset1, 300);
      expect(d.ergPreset2, 150);
      final c = ShiftingConfig.decode(d.copyWith(ergPreset1: 420, ergPreset2: 120).encode());
      expect(c.ergPreset1, 420);
      expect(c.ergPreset2, 120);
    });

    test('anciens réglages sans cibles : valeurs par défaut', () {
      final c = ShiftingConfig.decode('{"ergStep":5}');
      expect(c.ergStep, 5);
      expect(c.ergPreset1, 300);
      expect(c.ergPreset2, 150);
    });

    test('valeurs hors bornes ou invalides : ramenées ou ignorées', () {
      final c = ShiftingConfig.decode('{"ergPreset1":5000,"ergPreset2":-3}');
      expect(c.ergPreset1, ShiftingConfig.maxErgPreset);
      expect(c.ergPreset2, ShiftingConfig.minErgPreset);
      final bad = ShiftingConfig.decode('{"ergPreset1":"abc","ergPreset2":null}');
      expect(bad.ergPreset1, 300);
      expect(bad.ergPreset2, 150);
    });

    test('pas de 10 W, dans les bornes', () {
      expect(ShiftingConfig.ergPresetStep(300, 1), 310);
      expect(ShiftingConfig.ergPresetStep(300, -1), 290);
      expect(ShiftingConfig.ergPresetStep(305, 1), 310);
      expect(ShiftingConfig.ergPresetStep(305, -1), 300);
      expect(ShiftingConfig.ergPresetStep(ShiftingConfig.maxErgPreset, 1), ShiftingConfig.maxErgPreset);
      expect(ShiftingConfig.ergPresetStep(ShiftingConfig.minErgPreset, -1), ShiftingConfig.minErgPreset);
    });

    test('deux nouvelles actions dans le groupe Entraînement', () {
      expect(ShiftAction.byName('ergPreset1'), ShiftAction.ergPreset1);
      expect(ShiftAction.ergPreset2.group, ActionGroup.training);
      expect(ShiftAction.ergPreset1.repeat, isFalse);
    });
  });

  group('cibles ERG : sur le trainer', () {
    Future<(AppState, List<Uint8List>)> setUp(WidgetTester tester) async {
      // ignore: invalid_use_of_visible_for_testing_member
      SharedPreferences.setMockInitialValues({'target': 'zwift', 'onboarded': true, 'language': 'fr'});
      final app = AppState(demo: true);
      await tester.runAsync(app.init);
      app.proxy.server.client.value = null;
      app.proxy.ble.client.value = null;
      final sent = <Uint8List>[];
      app.proxy.sendToTrainer = (c) async => sent.add(c);
      await app.setShifting(app.shifting.copyWith(ergPreset1: 450, ergPreset2: 140));
      return (app, sent);
    }

    testWidgets('proposées seulement quand ShiftLink pilote le trainer', (tester) async {
      final (app, _) = await setUp(tester);
      expect(app.supportedActions, containsAll([ShiftAction.ergPreset1, ShiftAction.ergPreset2]));
      await app.setTarget(TargetApp.rouvy);
      expect(app.supportedActions, isNot(contains(ShiftAction.ergPreset1)));
    });

    testWidgets('depuis la SIM sans appli : ERG aux watts de la cible', (tester) async {
      final (app, sent) = await setUp(tester);
      expect(app.proxy.active, isTrue);
      expect(app.proxy.mode, isNot(TrainerMode.erg));
      expect(app.perform(ShiftAction.ergPreset1), isTrue);
      expect(app.proxy.mode, TrainerMode.erg);
      expect(app.proxy.ergTarget, 450);
      expect(sent.last, Ftms.targetPower(450));
      // L'autre cible, puis + : on part bien de la cible.
      expect(app.perform(ShiftAction.ergPreset2), isTrue);
      expect(sent.last, Ftms.targetPower(140));
      app.perform(ShiftAction.ergUp);
      expect(app.proxy.ergTarget, 140 + app.shifting.ergStep);
      // Le relâchement ne refait rien.
      final n = sent.length;
      expect(app.perform(ShiftAction.ergPreset1, Phase.end), isTrue);
      expect(sent.length, n);
    });

    testWidgets('ERG fixe de l’onglet Séances : la cible change ses watts', (tester) async {
      final (app, sent) = await setUp(tester);
      expect(app.proxy.startFixedErg(200), isTrue);
      expect(app.perform(ShiftAction.ergPreset1), isTrue);
      expect(app.proxy.fixedErg.value, 450);
    });

    testWidgets('Power Lock : ce sont les watts tenus qui changent', (tester) async {
      final (app, sent) = await setUp(tester);
      app.proxy.powerLock.value = 220;
      expect(app.perform(ShiftAction.ergPreset2), isTrue);
      expect(app.proxy.powerLock.value, 140);
      expect(sent.last, Ftms.targetPower(140));
    });

    testWidgets('appli reliée : refusé, l’appli garde la main', (tester) async {
      final (app, sent) = await setUp(tester);
      app.proxy.server.client.value = 'Zwift';
      app.proxy.handleControlPoint(Ftms.targetPower(200));
      final n = sent.length;
      expect(app.perform(ShiftAction.ergPreset1), isFalse);
      expect(sent.length, n);
      expect(app.proxy.ergTarget, 200);
      expect(app.ergPresetRefusal(), contains('une appli pilote'));
    });

    testWidgets('sans trainer : refusé', (tester) async {
      final (app, _) = await setUp(tester);
      expect(app.proxy.ergSet(300), isTrue);
      await app.proxy.trainer.disconnect();
      expect(app.proxy.active, isFalse);
      expect(app.proxy.ergSet(300), isFalse);
      expect(app.ergPresetRefusal(), contains('non connecté'));
    });
  });

  group('répétition tenue sans relâchement', () {
    testWidgets('s’arrête après 15 s, et le bouton remarche ensuite', (tester) async {
      final fired = <ShiftAction>[];
      final stopped = <String>[];
      final e = GestureEngine(
        reportsRelease: true,
        resolve: (id, g) => g == Gesture.click ? ShiftAction.shiftUp : null,
        fire: (id, g, a, p) => fired.add(a),
        onRepeatStopped: stopped.add,
      );
      e.onEvent(const ButtonEvent('up', true));
      expect(fired.length, 1);
      await tester.pump(const Duration(seconds: 5));
      expect(fired.length, greaterThan(10));
      await tester.pump(const Duration(seconds: 15));
      final afterStop = fired.length;
      // 1 appui + au plus 60 répétitions (15 s / 250 ms).
      expect(afterStop, lessThanOrEqualTo(1 + 60));
      expect(stopped, ['up']);
      await tester.pump(const Duration(seconds: 10));
      expect(fired.length, afterStop);
      // Le relâchement tardif ne fait rien de plus, le bouton remarche ensuite.
      e.onEvent(const ButtonEvent('up', false));
      expect(fired.length, afterStop);
      e.onEvent(const ButtonEvent('up', true));
      e.onEvent(const ButtonEvent('up', false));
      expect(fired.length, afterStop + 1);
      e.dispose();
    });

    testWidgets('relâché avant : rien d’anormal, pas de message', (tester) async {
      final fired = <ShiftAction>[];
      final stopped = <String>[];
      final e = GestureEngine(
        reportsRelease: true,
        resolve: (id, g) => g == Gesture.click ? ShiftAction.ergUp : null,
        fire: (id, g, a, p) => fired.add(a),
        onRepeatStopped: stopped.add,
      );
      e.onEvent(const ButtonEvent('b', true));
      await tester.pump(const Duration(seconds: 3));
      e.onEvent(const ButtonEvent('b', false));
      final n = fired.length;
      await tester.pump(const Duration(seconds: 20));
      expect(fired.length, n);
      expect(stopped, isEmpty);
      e.dispose();
    });

    testWidgets('appui long qui répète : même limite', (tester) async {
      final fired = <ShiftAction>[];
      final stopped = <String>[];
      final e = GestureEngine(
        reportsRelease: true,
        resolve: (id, g) => switch (g) {
          Gesture.click => ShiftAction.select,
          Gesture.long => ShiftAction.shiftDown,
          _ => null,
        },
        fire: (id, g, a, p) => fired.add(a),
        onRepeatStopped: stopped.add,
      );
      e.onEvent(const ButtonEvent('x', true));
      await tester.pump(const Duration(seconds: 30));
      expect(stopped, ['x']);
      expect(fired.where((a) => a == ShiftAction.shiftDown).length, lessThanOrEqualTo(1 + 60));
      expect(fired, isNot(contains(ShiftAction.select)));
      e.dispose();
    });
  });
}
