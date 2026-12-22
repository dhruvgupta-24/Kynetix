import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kynetix/config/app_theme.dart';
import 'package:kynetix/screens/auth_screen.dart';
import 'package:kynetix/services/consent_service.dart';
import 'package:kynetix/ui/k_brand_intro.dart';
import 'package:kynetix/ui/k_segmented.dart';
import 'package:kynetix/widgets/sign_in_film.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/real_render.dart';

// The sign-in page with the app's real fonts: it fits a normal phone whole, the
// keyboard never hides what you are typing into, and its words suit whoever is
// holding the phone.

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await loadRealFonts();
  });
  setUp(() => SharedPreferences.setMockInitialValues({}));

  Future<void> show(
    WidgetTester tester, {
    Size size = const Size(412, 915),
    double textScale = 1,
    bool light = false,
    FakeViewPadding padding = const FakeViewPadding(top: 40, bottom: 24),
  }) async {
    tester.view.padding = padding;
    await pumpReal(tester, AuthScreen(key: UniqueKey()), size: size, textScale: textScale, light: light);
  }

  testWidgets('fits 412x915 without scrolling, legal line included, in both modes and themes', (tester) async {
    for (final light in [false, true]) {
      await show(tester, light: light);
      const bottom = 915 - 24.0;
      expect(tester.getRect(find.byType(KShearWordmark)).top, greaterThanOrEqualTo(40));
      expect(tester.getRect(find.text('Privacy policy')).bottom, lessThan(bottom));

      final tabs = tester.getRect(find.byType(KSegmented<bool>));
      await tester.tap(find.text('Sign up'));
      await settleReal(tester);
      expect(find.text('Create account'), findsOneWidget);
      expect(tester.getRect(find.text('Privacy policy')).bottom, lessThan(bottom));
      expect(tester.getRect(find.byType(KSegmented<bool>)).top, moreOrLessEquals(tabs.top, epsilon: 0.5),
          reason: 'the switch stays under the finger');
    }
  });

  testWidgets('still whole above a three-button navigation bar', (tester) async {
    for (final bars in [const FakeViewPadding(top: 40, bottom: 48), const FakeViewPadding(top: 52, bottom: 48)]) {
      tester.view.viewPadding = bars;
      await show(tester, padding: bars);
      expect(tester.getRect(find.text('Privacy policy')).bottom, lessThan(915 - 48.0), reason: '$bars');
    }
  });

  testWidgets('on a short phone the fields and the button are on the first screen', (tester) async {
    await show(tester, size: const Size(360, 640), padding: const FakeViewPadding(top: 24));
    expect(tester.getRect(find.byType(KButton)).bottom, lessThanOrEqualTo(640));
  });

  testWidgets('the keyboard takes the film\'s place, and the form sits above it', (tester) async {
    await show(tester);
    final film = tester.getSize(find.byType(SignInFilm)).height;
    final headline = find.text('Real food. Real lifts.');
    final before = tester.getRect(headline).top;

    tester.view.padding = const FakeViewPadding(top: 40);
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await tester.tap(find.byKey(const ValueKey('password_field')));
    await settleReal(tester);
    expect(tester.widget<SignInFilm>(find.byType(SignInFilm)).paused, isTrue);
    expect(tester.getSize(find.byType(SignInFilm)).height, film, reason: 'it folds away, it is not squashed');
    expect(tester.getRect(headline).top, lessThan(before - 150));
    expect(tester.getRect(find.byType(KButton)).bottom, lessThan(915 - 300));
    expect(tester.getRect(find.byKey(const ValueKey('email_field'))).top, greaterThan(40));

    tester.view.padding = const FakeViewPadding(top: 40, bottom: 24);
    tester.view.viewInsets = FakeViewPadding.zero;
    FocusManager.instance.primaryFocus?.unfocus();
    await settleReal(tester);
    expect(tester.widget<SignInFilm>(find.byType(SignInFilm)).paused, isFalse);
    expect(tester.getRect(headline).top, moreOrLessEquals(before, epsilon: 0.5));
  });

  testWidgets('small, large text, and both with the keyboard up: nothing overflows and all of it scrolls into view', (tester) async {
    for (final size in [const Size(360, 640), const Size(412, 915)]) {
      for (final scale in [1.0, 1.5, 2.0]) {
        for (final keyboard in [0.0, 260.0]) {
          tester.view.viewInsets = FakeViewPadding(bottom: keyboard);
          await show(tester, size: size, textScale: scale);
          expect(tester.takeException(), isNull, reason: '$size x$scale keyboard $keyboard');
          await tester.ensureVisible(find.text('Privacy policy'));
          await settleReal(tester);
          expect(tester.getRect(find.text('Privacy policy')).bottom, lessThanOrEqualTo(size.height - keyboard));
        }
      }
    }
  });

  testWidgets('a new phone is not told "Welcome back."; one that has had an account is', (tester) async {
    await show(tester);
    expect(find.text('Welcome back.'), findsNothing);
    expect(find.text('Real food. Real lifts.'), findsOneWidget);

    SharedPreferences.setMockInitialValues({ConsentService.prefsKey('someone'): '{}'});
    await show(tester);
    expect(find.text('Welcome back.'), findsOneWidget);
    await tester.tap(find.text('Sign up'));
    await settleReal(tester);
    expect(find.text('Make it official.'), findsOneWidget);
  });

  testWidgets('reduced motion: the switch and the notice still work', (tester) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await show(tester);
    await tester.tap(find.byType(KButton));
    await tester.pump();
    await tester.pump();
    expect(find.text('Add your email and password to continue.'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
