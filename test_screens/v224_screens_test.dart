// Captures des nouveautés 2.24 : flutter test test_screens/v224_screens_test.dart --update-goldens
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shiftlink/src/app_state.dart';
import 'package:shiftlink/src/controller_manager.dart' show LinkState;
import 'package:shiftlink/src/i18n.dart';
import 'package:shiftlink/src/trainer/gears.dart';
import 'package:shiftlink/src/ui/brand.dart';
import 'package:shiftlink/src/ui/ride_extras.dart';
import 'package:shiftlink/src/ui/shifting_page.dart';

Future<void> loadFont(String family, List<String> files) async {
  final loader = FontLoader(family);
  for (final f in files) {
    loader.addFont(Future.value(ByteData.sublistView(File(f).readAsBytesSync())));
  }
  await loader.load();
}

void main() {
  final fonts =
      '${Platform.environment['FLUTTER_ROOT'] ?? '${Platform.environment['HOME']}/sdk/flutter'}/bin/cache/artifacts/material_fonts';
  setUpAll(() async {
    // ignore: invalid_use_of_visible_for_testing_member
    PackageInfo.setMockInitialValues(
      appName: 'ShiftLink',
      packageName: 'app.shiftlink',
      version: '2.24.0',
      buildNumber: '102',
      buildSignature: '',
    );
    await loadFont('Barlow', [
      for (final w in ['Regular', 'Medium', 'SemiBold', 'Bold', 'ExtraBold']) 'assets/fonts/Barlow-$w.ttf',
    ]);
    await loadFont('MaterialIcons', ['$fonts/MaterialIcons-Regular.otf']);
  });
  tearDown(() => setLanguage('fr', 'fr'));

  Future<AppState> setUp(WidgetTester tester, String lang, double scale) async {
    setLanguage(lang, lang);
    final bike = ShiftingConfig.fromBike(
      cranksets.firstWhere((k) => k.id == '50_34'),
      cassettes.firstWhere((k) => k.id == 'sh12_1134'),
    );
    // ignore: invalid_use_of_visible_for_testing_member
    SharedPreferences.setMockInitialValues({
      'onboarded': true,
      'voice': false,
      'target': 'zwift',
      'language': lang,
      'shifting': bike.encode(),
    });
    tester.view.physicalSize = const Size(412 * 2, 1100 * 2);
    tester.view.devicePixelRatio = 2;
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    addTearDown(tester.view.reset);
    final app = AppState(demo: true);
    await app.init();
    return app;
  }

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  for (final (lang, scale) in [('fr', 1.0), ('de', 1.6)]) {
    testWidgets('vitesses « Comme mon vélo » $lang', (tester) async {
      final app = await setUp(tester, lang, scale);
      await tester.pumpWidget(
        MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: shiftLinkTheme(Brightness.dark),
          home: ShiftingPage(app: app),
        ),
      );
      await settle(tester);
      final row = find.text(tr('Comme mon vélo'));
      await tester.scrollUntilVisible(row, 300, scrollable: find.byType(Scrollable).first);
      await Scrollable.ensureVisible(tester.element(row), alignment: 0.3);
      await settle(tester);
      expect(tester.takeException(), isNull);
      expect(find.text('50/34 × 11-34 (${tr('{0} {1} v', ['Shimano', 12])})'), findsOneWidget);
      await expectLater(find.byType(MaterialApp), matchesGoldenFile('out/my_bike_row_$lang.png'));

      await tester.tap(find.byIcon(Icons.edit_rounded));
      await settle(tester);
      expect(tester.takeException(), isNull);
      expect(find.byType(MyBikeSheet), findsOneWidget);
      await expectLater(find.byType(MaterialApp), matchesGoldenFile('out/my_bike_sheet_$lang.png'));
    });

    testWidgets('trainer pris par une autre appli $lang', (tester) async {
      final app = await setUp(tester, lang, scale);
      final t = app.proxy.trainer;
      t.name.value = 'KICKR CORE 5A2F';
      t.state.value = LinkState.disconnected;
      t.unreachable.value = true;
      await tester.pumpWidget(
        MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: shiftLinkTheme(Brightness.dark),
          home: Scaffold(
            body: ListenableBuilder(
              listenable: app.healthListenable,
              builder: (_, _) => ListView(
                padding: const EdgeInsets.all(16),
                children: [TrainerForWorkoutCard(app: app)],
              ),
            ),
          ),
        ),
      );
      await settle(tester);
      expect(tester.takeException(), isNull);
      expect(find.text(tr('{0} ne répond pas', ['KICKR CORE 5A2F'])), findsOneWidget);
      await expectLater(find.byType(MaterialApp), matchesGoldenFile('out/trainer_unreachable_$lang.png'));
    });
  }
}
