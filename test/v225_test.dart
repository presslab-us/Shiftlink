// 2.25 : en ERG imposé par l'appli (Zwift, MyWhoosh…) via ShiftLink, + et − de la
// manette décalent les watts au lieu de changer une vitesse qui ne sert à rien.
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shiftlink/src/app_state.dart';
import 'package:shiftlink/src/trainer/ftms.dart';
import 'package:shiftlink/src/trainer/proxy.dart';

void main() {
  Future<(AppState, List<Uint8List>)> zwiftErg(WidgetTester tester) async {
    // ignore: invalid_use_of_visible_for_testing_member
    SharedPreferences.setMockInitialValues({'target': 'zwift', 'onboarded': true, 'language': 'fr'});
    final app = AppState(demo: true);
    await tester.runAsync(app.init);
    app.proxy.server.client.value = 'Zwift';
    final sent = <Uint8List>[];
    app.proxy.sendToTrainer = (c) async => sent.add(c);
    app.proxy.handleControlPoint(Ftms.targetPower(200));
    return (app, sent);
  }

  testWidgets('ERG de l’appli : + et − changent la cible, pas la vitesse', (tester) async {
    final (app, sent) = await zwiftErg(tester);
    expect(app.proxy.mode, TrainerMode.erg);
    expect(app.proxy.ergThrough, isTrue);
    expect(app.proxy.ergAlone, isFalse);
    final gear = app.proxy.gear.value;
    final step = app.ergButtonStep;
    app.shift(1);
    expect(app.proxy.gear.value, gear);
    expect(app.proxy.ergOffset.value, step);
    expect(sent.last, Ftms.targetPower(200 + step));
    app.shift(-1);
    app.shift(-1);
    expect(app.proxy.ergOffset.value, -step);
    expect(sent.last, Ftms.targetPower(200 - step));
  });

  testWidgets('le décalage reste quand l’appli change de bloc', (tester) async {
    final (app, sent) = await zwiftErg(tester);
    app.shift(1);
    final step = app.ergButtonStep;
    app.proxy.handleControlPoint(Ftms.targetPower(250));
    expect(sent.last, Ftms.targetPower(250 + step));
  });

  testWidgets('retour en SIM : + et − changent de nouveau les vitesses', (tester) async {
    final (app, _) = await zwiftErg(tester);
    app.proxy.handleControlPoint(Ftms.simulation(gradePercent: 2));
    expect(app.proxy.ergThrough, isFalse);
    final gear = app.proxy.gear.value;
    app.shift(1);
    expect(app.proxy.gear.value, isNot(gear));
  });
}
