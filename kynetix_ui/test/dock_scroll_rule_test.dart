import 'package:flutter_test/flutter_test.dart';
import 'package:kynetix/screens/app_shell.dart';

// The dock shrinks after 16 px of scrolling down and grows after 12 px back
// up, measured since the last change of direction. It used to compare each
// scroll update to 6 px, so at 144 Hz (2.8 px per frame at 400 px/s) a
// normal scroll never shrank it while the same scroll at 60 Hz did.

/// Scrolls at [speed] px/s for [ms] at [hz] updates per second (negative
/// speed scrolls up) and returns the dock's state.
bool _scroll(
  DockScrollRule rule, {
  required double speed,
  required double hz,
  required double ms,
  bool compact = false,
  double from = 600,
}) {
  final step = speed / hz;
  var px = from;
  for (var i = 0; i < (ms / 1000 * hz).round(); i++) {
    px += step;
    compact = rule.next(compact: compact, delta: step, pixels: px);
  }
  return compact;
}

void main() {
  test('a calm scroll shrinks the dock at 60 Hz and at 144 Hz alike', () {
    expect(_scroll(DockScrollRule(), speed: 400, hz: 60, ms: 100), isTrue);
    expect(_scroll(DockScrollRule(), speed: 400, hz: 144, ms: 100), isTrue);
    expect(_scroll(DockScrollRule(), speed: 400, hz: 120, ms: 100), isTrue);
  });

  test('distance decides, not the size of each update', () {
    final rule = DockScrollRule();
    var compact = false;
    for (var i = 0; i < 15; i++) {
      compact = rule.next(compact: compact, delta: 1, pixels: 600.0 + i);
    }
    expect(compact, isFalse, reason: '15 px is under the threshold');
    compact = rule.next(compact: compact, delta: 1, pixels: 616);
    expect(compact, isTrue);
  });

  test('a change of direction starts a new run; 12 px back up grows it', () {
    final rule = DockScrollRule();
    var compact = _scroll(rule, speed: 600, hz: 144, ms: 200);
    expect(compact, isTrue);
    // 11 px up: still shrunk.
    for (var i = 0; i < 11; i++) {
      compact = rule.next(compact: compact, delta: -1, pixels: 700.0 - i);
    }
    expect(compact, isTrue);
    compact = rule.next(compact: compact, delta: -1, pixels: 688);
    expect(compact, isFalse);
    // Turning back down needs a fresh 16 px.
    compact = rule.next(compact: compact, delta: 10, pixels: 698);
    expect(compact, isFalse);
    compact = rule.next(compact: compact, delta: 6, pixels: 704);
    expect(compact, isTrue);
  });

  test('near the top the dock is always full', () {
    final rule = DockScrollRule();
    expect(_scroll(rule, speed: 2000, hz: 60, ms: 30, from: 0), isFalse);
  });

  test('a reset forgets the run', () {
    final rule = DockScrollRule();
    var compact = rule.next(compact: false, delta: 10, pixels: 600);
    rule.reset();
    compact = rule.next(compact: compact, delta: 10, pixels: 610);
    expect(compact, isFalse, reason: 'only 10 px since the reset');
  });
}
