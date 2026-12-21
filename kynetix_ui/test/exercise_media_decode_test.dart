import 'package:flutter_test/flutter_test.dart';
import 'package:kynetix/services/exercise_media_service.dart';
import 'package:kynetix/widgets/exercise_media_widget.dart';

// Exercise media is decoded for the slot it fills, and a still slot never
// falls back to decoding a whole GIF.
void main() {
  group('decode width', () {
    test('a fixed-size thumbnail decodes at its own size times the pixel ratio', () {
      expect(
        ExerciseMediaWidget.decodeWidthFor(width: 46, height: 46, devicePixelRatio: 3),
        138,
      );
      expect(
        ExerciseMediaWidget.decodeWidthFor(width: 46, height: 46, devicePixelRatio: 2.75),
        127,
      );
    });

    test('without a width the slot height stands in, not the screen width', () {
      expect(
        ExerciseMediaWidget.decodeWidthFor(height: 190, devicePixelRatio: 2),
        380,
      );
      expect(
        ExerciseMediaWidget.decodeWidthFor(width: double.infinity, height: 190, devicePixelRatio: 2),
        380,
      );
    });

    test('stays within the sanity cap', () {
      expect(
        ExerciseMediaWidget.decodeWidthFor(width: 900, height: 900, devicePixelRatio: 4),
        1440,
      );
    });
  });

  group('demo url', () {
    const videos = ExerciseMediaService.cdnBaseVideos;
    const images = ExerciseMediaService.cdnBaseImages;

    test('an animated slot plays the GIF', () {
      expect(
        ExerciseMediaWidget.demoUrlFor(image: 'a.jpg', gif: 'a.gif', preferAnimation: true),
        '$videos/a.gif',
      );
      expect(
        ExerciseMediaWidget.demoUrlFor(image: 'a.jpg', preferAnimation: true),
        '$images/a.jpg',
      );
    });

    test('a still slot shows the still', () {
      expect(
        ExerciseMediaWidget.demoUrlFor(image: 'a.jpg', gif: 'a.gif', preferAnimation: false),
        '$images/a.jpg',
      );
    });

    test('a still slot with no still shows its fallback, never the GIF', () {
      expect(
        ExerciseMediaWidget.demoUrlFor(gif: 'a.gif', preferAnimation: false),
        isNull,
      );
      expect(
        ExerciseMediaWidget.demoUrlFor(image: '', gif: 'a.gif', preferAnimation: false),
        isNull,
      );
    });

    test('no media, no url', () {
      expect(ExerciseMediaWidget.demoUrlFor(preferAnimation: true), isNull);
    });
  });
}
