import 'package:flutter/animation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kynetix/ui/k_theme_reveal.dart';

// The theme switch uncovers the new theme along the logo's cut: the old
// frame splits at the touch's height, the top half slides out left and the
// bottom half right. (It used to be a generic circle reveal.)

void main() {
  testWidgets('the old frame splits at the cut and the halves part', (tester) async {
    final image = (await tester.runAsync(() => createTestImage(width: 100, height: 200)))!;
    addTearDown(image.dispose);
    final half = AnimationController(vsync: const TestVSync(), value: 0.5);
    addTearDown(half.dispose);
    final painter = debugShearPainter(image: image, cutY: 80, t: half);
    const src = Rect.fromLTWH(0, 0, 100, 200);

    expect(
      (Canvas canvas) => painter.paint(canvas, const Size(100, 200)),
      paints
        ..save()
        ..clipRect(rect: const Rect.fromLTWH(0, 0, 100, 80))
        ..drawImageRect(image: image, source: src, destination: const Rect.fromLTWH(-50, 0, 100, 200))
        ..restore()
        ..save()
        ..clipRect(rect: const Rect.fromLTWH(0, 80, 100, 120))
        ..drawImageRect(image: image, source: src, destination: const Rect.fromLTWH(50, 0, 100, 200))
        ..restore(),
    );
  });
}
