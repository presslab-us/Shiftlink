// 2.28 : action « TV : marche / arrêt » de la télécommande Android TV.
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shiftlink/src/actions.dart';
import 'package:shiftlink/src/app_state.dart';
import 'package:shiftlink/src/i18n.dart';
import 'package:shiftlink/src/outputs/tv_remote.dart';

void main() {
  test('la touche marche / arrêt est KEYCODE_POWER (26), appui court', () {
    expect(TvKey.power, 26);
    // remote_key_inject { key_code: 26, direction: SHORT }
    expect(TvProto.key(TvKey.power, TvPress.short), [0x52, 0x04, 0x08, 0x1A, 0x10, 0x03]);
  });

  test('libellé traduit', () {
    setLanguage('en', 'fr');
    expect(ShiftAction.tvPower.label, 'TV: power');
    setLanguage('fr', 'fr');
    expect(ShiftAction.tvPower.label, 'TV : marche / arrêt');
  });

  testWidgets('proposée avec les autres actions TV une fois la TV appairée', (tester) async {
    // ignore: invalid_use_of_visible_for_testing_member
    SharedPreferences.setMockInitialValues({
      'target': 'zwift',
      'onboarded': true,
      'language': 'fr',
      'tv.host': '10.0.0.5',
    });
    final app = AppState(demo: true);
    await tester.runAsync(app.init);
    expect(app.supportedActions, contains(ShiftAction.tvPower));
    expect(ShiftAction.tvPower.repeat, isFalse);
    expect(app.perform(ShiftAction.tvPower), isFalse);
  });
}
