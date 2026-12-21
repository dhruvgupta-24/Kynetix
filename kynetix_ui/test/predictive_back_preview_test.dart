import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kynetix/ui/k_transitions.dart';

// Android 14+ predictive back, as the engine delivers it on the
// flutter/backgesture channel. Two bugs: the commit called
// route.handleCommitBackGesture(), which in Flutter 3.41 restarts the pop
// from fully shown (a snap back, then the whole pop again); and there was
// no preview. Now the page shrinks toward 90%, moves with the finger,
// rounds its corners, the page below stays fully opaque, and a release
// commits from where the finger let go.

double _opacityOf(WidgetTester tester, Finder finder) {
  var o = 1.0;
  RenderObject? r = tester.renderObject(finder);
  while (r != null) {
    if (r is RenderAnimatedOpacity) o *= r.opacity.value;
    if (r is RenderOpacity) o *= r.opacity;
    r = r.parent;
  }
  return o;
}

Future<void> _send(WidgetTester tester, String method, [Map<String, Object?>? args]) async {
  await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
    SystemChannels.backGesture.name,
    SystemChannels.backGesture.codec.encodeMethodCall(MethodCall(method, args)),
    (_) {},
  );
}

Map<String, Object?> _event(double progress, {int edge = 0, bool button = false}) => {
      'touchOffset': button ? null : <double>[4, 300],
      'progress': progress,
      'swipeEdge': edge, // 0 left, 1 right
    };

const _secondKey = ValueKey('second-page');

Future<(NavigatorState, ModalRoute<void>)> _open(WidgetTester tester) async {
  final nav = GlobalKey<NavigatorState>();
  await tester.pumpWidget(MaterialApp(
    navigatorKey: nav,
    theme: ThemeData(pageTransitionsTheme: kPageTransitions),
    home: const Scaffold(body: Center(child: Text('First'))),
  ));
  final route = MaterialPageRoute<void>(
    builder: (_) => const Scaffold(key: _secondKey, body: Center(child: Text('Second'))),
  );
  nav.currentState!.push(route);
  await tester.pumpAndSettle();
  return (nav.currentState!, route as ModalRoute<void>);
}

void main() {
  testWidgets('a live system back swipe shows the preview over an opaque page below', (tester) async {
    final (nav, _) = await _open(tester);
    final rest = tester.getRect(find.byKey(_secondKey));

    await _send(tester, 'startBackGesture', _event(0));
    await _send(tester, 'updateBackGestureProgress', _event(0.5));
    await tester.pump();
    expect(nav.userGestureInProgress, isTrue);

    final r = tester.getRect(find.byKey(_secondKey));
    // Scale 1 - 0.1 x 0.5 = 0.95, moved (800 / 20 - 8) x 0.5 = 16 px right.
    expect(r.width / rest.width, closeTo(0.95, 0.002));
    expect(r.center.dx - rest.center.dx, closeTo(16, 0.5));
    // Corners rounded to the full 28 by now.
    final clip = tester.widget<ClipRRect>(
      find.ancestor(of: find.byKey(_secondKey), matching: find.byType(ClipRRect)).first,
    );
    expect(clip.borderRadius, BorderRadius.circular(28));
    expect(clip.clipBehavior, isNot(Clip.none));
    // The page is not faded mid-gesture, and the page below is fully there.
    expect(_opacityOf(tester, find.text('Second')), 1.0);
    expect(_opacityOf(tester, find.text('First')), 1.0);

    await _send(tester, 'cancelBackGesture');
    await tester.pumpAndSettle();
  });

  testWidgets('releasing commits from where the finger let go, no snap back', (tester) async {
    final (nav, route) = await _open(tester);
    await _send(tester, 'startBackGesture', _event(0));
    await _send(tester, 'updateBackGestureProgress', _event(0.4));
    await tester.pump();
    final atRelease = route.animation!.value;
    expect(atRelease, closeTo(0.6, 0.001));

    await _send(tester, 'commitBackGesture');
    var previous = atRelease;
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      final v = route.animation!.value;
      expect(v, lessThanOrEqualTo(previous + 1e-9), reason: 'the page jumped back toward fully shown');
      previous = v;
    }
    expect(_opacityOf(tester, find.text('Second')), lessThan(1.0));
    await tester.pumpAndSettle();
    expect(find.text('Second'), findsNothing);
    expect(nav.userGestureInProgress, isFalse);
    expect(_opacityOf(tester, find.text('First')), 1.0);
  });

  testWidgets('cancelling eases the page back to normal', (tester) async {
    final (nav, route) = await _open(tester);
    final rest = tester.getRect(find.byKey(_secondKey));
    await _send(tester, 'startBackGesture', _event(0, edge: 1));
    await _send(tester, 'updateBackGestureProgress', _event(0.3, edge: 1));
    await tester.pump();
    // From the right edge the page moves left.
    expect(tester.getRect(find.byKey(_secondKey)).center.dx, lessThan(rest.center.dx));

    await _send(tester, 'cancelBackGesture');
    await tester.pumpAndSettle();
    expect(route.animation!.value, 1.0);
    expect(nav.userGestureInProgress, isFalse);
    expect(tester.getRect(find.byKey(_secondKey)), rest);
    final clip = tester.widget<ClipRRect>(
      find.ancestor(of: find.byKey(_secondKey), matching: find.byType(ClipRRect)).first,
    );
    expect(clip.clipBehavior, Clip.none);
  });

  testWidgets('a button back press still pops normally', (tester) async {
    await _open(tester);
    await _send(tester, 'startBackGesture', _event(0, button: true));
    await _send(tester, 'commitBackGesture');
    await tester.pumpAndSettle();
    expect(find.text('Second'), findsNothing);
    expect(find.text('First'), findsOneWidget);
  });
}
