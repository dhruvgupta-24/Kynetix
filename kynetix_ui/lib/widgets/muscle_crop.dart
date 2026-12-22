import 'package:flutter/material.dart';

import '../config/app_theme.dart';
import 'muscle_body_map.dart';
import 'muscle_regions.dart';

/// [MuscleThumb], framed close on the muscle itself. A whole body at row
/// height is a sliver with a speck lit on it; a third of one, in a small
/// tile, reads at a glance even on Graphite.
///
/// Draws nothing for a group with no muscle on the map: check
/// [MuscleThumb.canShow] first to skip the gap too.
class MuscleCrop extends StatelessWidget {
  const MuscleCrop(this.group, {super.key, this.size = 44, this.radius = KRadius.sm});

  final String group;
  final double size;
  final BorderRadius radius;

  /// How tall the body is, in tiles: about a third of it shows.
  static const double _zoom = 2.7;

  /// Where each region sits down the body, 0 at the top to 1 at the feet
  /// (the middle of its paths in body_paths.json).
  static const Map<String, double> _centre = {
    'trapezius': 0.22, 'deltoids': 0.21, 'chest': 0.22, 'serratus': 0.30,
    'upper-back': 0.28, 'biceps': 0.28, 'triceps': 0.28, 'obliques': 0.35,
    'abs': 0.37, 'lower-back': 0.37, 'forearm': 0.39, 'hip-flexors': 0.46,
    'gluteal': 0.47, 'adductors': 0.53, 'quadriceps': 0.56, 'hamstring': 0.61,
    'tibialis': 0.78, 'calves': 0.80,
  };

  @override
  Widget build(BuildContext context) {
    final target = muscleTargetFor(group);
    if (target == null) return const SizedBox.shrink();
    final body = size * _zoom;
    final centre = _centre[target.regions.first] ?? 0.3;
    return SizedBox.square(
      dimension: size,
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: KShade.sunken(KColor.isDark ? KColor.bg : KColor.inset),
          borderRadius: radius,
        ),
        child: ClipRRect(
          borderRadius: radius,
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              Positioned(
                left: 0,
                right: 0,
                top: (size / 2 - centre * body).clamp(size - body, 0.0),
                height: body,
                child: OverflowBox(
                  maxWidth: double.infinity,
                  child: MuscleThumb(group, height: body),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// The groups worth a tile, one per muscle on the map: "Back" and "Lats"
  /// light the same region, so only the first of them shows.
  static List<String> distinct(Iterable<String> groups) {
    final seen = <MuscleTarget>{};
    return [
      for (final g in groups)
        if (muscleTargetFor(g) case final t? when seen.add(t)) g,
    ];
  }
}
