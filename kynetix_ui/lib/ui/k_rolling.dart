import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../config/app_theme.dart';

/// A number whose digits roll like an odometer when it changes.
///
/// Each digit is its own clipped column sliding under a window, so only the
/// digits that changed move, with an ease-out over KMotion.emphasized. Like
/// a real odometer, every changed digit rolls the way the number moved (up
/// for an increase, down for a decrease), on a strip that holds 0-9 twice,
/// so 9 to 0 on the way up is one step, never a spin back through every
/// digit. Tabular figures keep every digit the same width; when the digit
/// count changes the box eases to its new width instead of jumping, and a
/// new leading digit rolls up from 0. The number scales with the user's
/// text size (no FittedBox): give it room. A rebuild with the same text
/// does nothing. Under reduced motion the new value just appears. Screen
/// readers get the whole number once, never the rolling glyphs.
class KRollingNumber extends StatefulWidget {
  final String text;
  final TextStyle style;
  final Duration? duration;
  final String? semanticsLabel;

  /// Roll up from 0 the first time it shows (a reveal), not only on change.
  final bool fromZero;

  /// Where the digits sit while the box eases to a new width. Right keeps
  /// the units column still, the way an odometer reads.
  final AlignmentGeometry alignment;

  const KRollingNumber(
    this.text, {
    super.key,
    required this.style,
    this.duration,
    this.semanticsLabel,
    this.fromZero = false,
    this.alignment = AlignmentDirectional.centerEnd,
  });

  /// Formats an int with thousands commas, e.g. 2,350.
  KRollingNumber.int(
    int value, {
    Key? key,
    required TextStyle style,
    Duration? duration,
    String? semanticsLabel,
    bool fromZero = false,
    AlignmentGeometry alignment = AlignmentDirectional.centerEnd,
  }) : this(
          thousandsOf(value),
          key: key,
          style: style,
          duration: duration,
          semanticsLabel: semanticsLabel,
          fromZero: fromZero,
          alignment: alignment,
        );

  /// The roll: long enough to read the digits pass, short enough to feel
  /// like an answer to the tap that changed it.
  static const Duration rollDuration = KMotion.emphasized;
  static const Curve rollCurve = Curves.easeOutCubic;

  static String thousandsOf(int v) {
    final neg = v < 0;
    final s = v.abs().toString();
    final b = StringBuffer();
    for (var i = 0; i < s.length; i++) {
      if (i > 0 && (s.length - i) % 3 == 0) b.write(',');
      b.write(s[i]);
    }
    return neg ? '-$b' : b.toString();
  }

  /// True when [s] is something worth rolling: it has a digit and nothing
  /// but digits, separators, signs and short unit letters (h, m).
  static bool isRollable(String s) =>
      s.isNotEmpty && _hasDigit.hasMatch(s) && _rollable.hasMatch(s);
  static final RegExp _hasDigit = RegExp(r'\d');
  static final RegExp _rollable = RegExp(r'^[-+]?[\d.,]+(?:[hm]?(?: \d+[hm])?)?$');

  @override
  State<KRollingNumber> createState() => _KRollingNumberState();
}

class _KRollingNumberState extends State<KRollingNumber> {
  // After the first frame, a column that appears (999 to 1,000) rolls up
  // from 0 rather than popping in.
  bool _shown = false;

  // Which way the last change went: +1 up (or unknown), -1 down.
  int _direction = 1;

  static final RegExp _notNumber = RegExp(r'[^0-9.\-]');
  static num? _valueOf(String s) => num.tryParse(s.replaceAll(_notNumber, ''));

  @override
  void didUpdateWidget(covariant KRollingNumber old) {
    super.didUpdateWidget(old);
    if (old.text == widget.text) return;
    final from = _valueOf(old.text);
    final to = _valueOf(widget.text);
    _direction = from != null && to != null && to < from ? -1 : 1;
  }

  @override
  Widget build(BuildContext context) {
    // Measure and draw with the same, fully resolved style.
    final st = DefaultTextStyle.of(context).style.merge(
          widget.style.copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
        );
    final d = KMotion.of(context, widget.duration ?? KRollingNumber.rollDuration);
    final text = widget.text;
    final n = text.length;
    final newFromZero = widget.fromZero || _shown;
    _shown = true;
    final scaled = _scaledMetrics(text, st, MediaQuery.textScalerOf(context));
    return RepaintBoundary(
      child: Semantics(
        label: widget.semanticsLabel ?? text,
        excludeSemantics: true,
        // The LayoutBuilder below can't answer size questions asked before
        // layout (IntrinsicHeight, a baseline Row's dry layout); the number's
        // own measured text answers them instead.
        child: _MeasuredBox(
          size: scaled.$1,
          baseline: scaled.$2,
          child: LayoutBuilder(
          builder: (context, box) {
            // The number scales with the user's text size, never shrinks
            // below its normal size and is never cut. A hero number may cap
            // its own growth: in a slot too narrow for the full scale it
            // grows as far as the slot allows; in a slot too narrow even at
            // its normal size it overhangs the slot instead of breaking the
            // layout.
            final scaler = MediaQuery.textScalerOf(context);
            final size = st.fontSize ?? 14;
            final want = scaler.scale(size) / size;
            var fitted = scaler;
            if (want > 1 && box.maxWidth.isFinite) {
              final natural = _naturalWidth(text, st);
              if (natural * want > box.maxWidth) {
                fitted = TextScaler.linear(math.max(1.0, box.maxWidth / natural));
              }
            }
            return OverflowBox(
              fit: OverflowBoxFit.deferToChild,
              maxWidth: double.infinity,
              alignment: widget.alignment,
              child: MediaQuery(
                data: MediaQuery.of(context).copyWith(textScaler: fitted),
                child: KEaseSize(
                  duration: widget.duration ?? KRollingNumber.rollDuration,
                  curve: KRollingNumber.rollCurve,
                  alignment: widget.alignment,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.baseline,
                    textBaseline: TextBaseline.alphabetic,
                    children: [
                      for (var i = 0; i < n; i++)
                        // Keyed from the right so adding a digit on the left
                        // doesn't make every other column roll.
                        _isDigit(text.codeUnitAt(i))
                            ? _DigitColumn(
                                key: ValueKey('d${n - i}'),
                                digit: text.codeUnitAt(i) - 48,
                                style: st,
                                duration: d,
                                fromZero: newFromZero,
                                direction: _direction,
                              )
                            : Text(text[i], key: ValueKey('c${n - i}${text[i]}'), style: st),
                    ],
                  ),
                ),
              ),
            );
          },
        ),
        ),
      ),
    );
  }

  // Size and baseline of [text] at the user's text size: what the number
  // takes when nothing limits it.
  String? _scaledText;
  TextStyle? _scaledStyle;
  TextScaler? _scaledScaler;
  (Size, double) _scaled = (Size.zero, 0);

  (Size, double) _scaledMetrics(String text, TextStyle style, TextScaler scaler) {
    if (text == _scaledText && style == _scaledStyle && scaler == _scaledScaler) return _scaled;
    final tp = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: TextDirection.ltr,
      textScaler: scaler,
      maxLines: 1,
    )..layout();
    _scaled = (tp.size, tp.computeDistanceToActualBaseline(TextBaseline.alphabetic));
    tp.dispose();
    _scaledText = text;
    _scaledStyle = style;
    _scaledScaler = scaler;
    return _scaled;
  }

  // Width of [text] at its normal size (tabular digits, no text scaling).
  String? _measuredText;
  TextStyle? _measuredStyle;
  double _natural = 0;

  double _naturalWidth(String text, TextStyle style) {
    if (text == _measuredText && style == _measuredStyle) return _natural;
    final tp = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: TextDirection.ltr,
      textScaler: TextScaler.noScaling,
      maxLines: 1,
    )..layout();
    _natural = tp.width;
    tp.dispose();
    _measuredText = text;
    _measuredStyle = style;
    return _natural;
  }

  static bool _isDigit(int c) => c >= 48 && c <= 57;
}

class _DigitColumn extends StatefulWidget {
  final int digit;
  final TextStyle style;
  final Duration duration;
  final bool fromZero;

  /// +1 rolls up (toward higher digits), -1 rolls down.
  final int direction;
  const _DigitColumn({
    super.key,
    required this.digit,
    required this.style,
    required this.duration,
    this.fromZero = false,
    this.direction = 1,
  });

  @override
  State<_DigitColumn> createState() => _DigitColumnState();
}

class _DigitColumnState extends State<_DigitColumn> with SingleTickerProviderStateMixin {
  // Glyph metrics, measured once per style / text scale, not every build.
  TextStyle? _measuredStyle;
  TextScaler? _measuredScaler;
  double _w = 0, _h = 0, _baseline = 0;
  Widget? _strip;

  // Where the strip sits, in cells: 0-9 then 0-9 again, so a roll can pass
  // 9 -> 0 going up, or 0 -> 9 going down, without reversing. At rest it is
  // the digit itself (0-9).
  late final AnimationController _pos;

  @override
  void initState() {
    super.initState();
    _pos = AnimationController.unbounded(vsync: this, value: widget.fromZero ? 0 : widget.digit.toDouble());
    if (widget.fromZero && widget.digit != 0) _roll(widget.digit, 1);
  }

  @override
  void didUpdateWidget(covariant _DigitColumn old) {
    super.didUpdateWidget(old);
    if (old.digit != widget.digit) _roll(widget.digit, widget.direction);
  }

  @override
  void dispose() {
    _pos.dispose();
    super.dispose();
  }

  void _roll(int digit, int direction) {
    if (widget.duration == Duration.zero) {
      _pos.value = digit.toDouble();
      return;
    }
    // Re-centre on the copy of the current glyph that leaves room to roll
    // the chosen way (cell k and k + 10 show the same digit), then roll
    // forward or back to the new one.
    final double start;
    final double target;
    if (direction >= 0) {
      start = _pos.value % 10;
      target = start + (digit - start) % 10;
    } else {
      start = _pos.value % 10 + 10;
      target = start - (start - digit) % 10;
    }
    _pos.value = start;
    if (target == start) return;
    _pos.animateTo(target, duration: widget.duration, curve: KRollingNumber.rollCurve).then((_) {
      if (mounted) _pos.value = target % 10;
    });
  }

  void _measure(TextScaler scaler) {
    if (_measuredStyle == widget.style && _measuredScaler == scaler) return;
    final tp = TextPainter(
      text: TextSpan(text: '0', style: widget.style),
      textDirection: TextDirection.ltr,
      textScaler: scaler,
      maxLines: 1,
    )..layout();
    _w = tp.width;
    _h = tp.height;
    _baseline = tp.computeDistanceToActualBaseline(TextBaseline.alphabetic);
    tp.dispose();
    _measuredStyle = widget.style;
    _measuredScaler = scaler;
    // The doubled 0 to 9 strip is laid out once and only translated.
    _strip = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var n = 0; n < 20; n++)
          SizedBox(width: _w, height: _h, child: Text('${n % 10}', style: widget.style, maxLines: 1, softWrap: false)),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    _measure(MediaQuery.textScalerOf(context));
    final h = _h;
    return _Baseline(
      baseline: _baseline,
      child: SizedBox(
        width: _w,
        height: h,
        child: ClipRect(
          child: OverflowBox(
            alignment: Alignment.topCenter,
            minHeight: 0,
            maxHeight: double.infinity,
            child: AnimatedBuilder(
              animation: _pos,
              child: _strip,
              builder: (context, strip) => Transform.translate(
                offset: Offset(0, -_pos.value * h),
                child: strip,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Lets a fixed-size box take part in a baseline-aligned Row.
class _Baseline extends SingleChildRenderObjectWidget {
  final double baseline;
  const _Baseline({required this.baseline, required Widget super.child});

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderBaseline(baseline);

  @override
  void updateRenderObject(BuildContext context, _RenderBaseline renderObject) => renderObject.value = baseline;
}

class _RenderBaseline extends RenderProxyBox {
  _RenderBaseline(this._value);
  double _value;
  set value(double v) {
    if (v == _value) return;
    _value = v;
    markNeedsLayout();
  }

  @override
  double? computeDistanceToActualBaseline(TextBaseline baseline) => _value;
}

/// Answers intrinsic and dry-layout questions from a measured size, and lays
/// its child out normally. Lets a widget built by a LayoutBuilder sit under
/// IntrinsicHeight, IntrinsicWidth or a baseline-aligned Row.
class _MeasuredBox extends SingleChildRenderObjectWidget {
  const _MeasuredBox({required this.size, required this.baseline, required super.child});

  final Size size;
  final double baseline;

  @override
  _RenderMeasuredBox createRenderObject(BuildContext context) => _RenderMeasuredBox(size, baseline);

  @override
  void updateRenderObject(BuildContext context, _RenderMeasuredBox renderObject) => renderObject
    ..measured = size
    ..measuredBaseline = baseline;
}

class _RenderMeasuredBox extends RenderProxyBox {
  _RenderMeasuredBox(this._measured, this._baseline);

  Size _measured;
  double _baseline;

  set measured(Size v) {
    if (v == _measured) return;
    _measured = v;
    markNeedsLayout();
  }

  set measuredBaseline(double v) {
    if (v == _baseline) return;
    _baseline = v;
    markNeedsLayout();
  }

  @override
  double computeMinIntrinsicWidth(double height) => _measured.width;
  @override
  double computeMaxIntrinsicWidth(double height) => _measured.width;
  @override
  double computeMinIntrinsicHeight(double width) => _measured.height;
  @override
  double computeMaxIntrinsicHeight(double width) => _measured.height;

  @override
  Size computeDryLayout(covariant BoxConstraints constraints) => constraints.constrain(_measured);

  @override
  double? computeDryBaseline(covariant BoxConstraints constraints, TextBaseline baseline) => _baseline;
}
