import 'dart:async';
import 'package:flutter/material.dart';
import '../config/app_theme.dart';
import '../models/exercise_definition.dart';
import '../models/workout_split.dart' show Exercise;
import '../services/exercise_library_service.dart';
import '../services/exercise_media_service.dart';
import 'muscle_body_map.dart';

/// Controller governing exercise demonstration loop playback and observation.
///
/// Decouples loop completion detection from arbitrary asynchronous GIF timers.
/// In production, GIF frame decoders or the media player report loops to this controller.
/// In tests, this controller allows deterministic, instantaneous loop simulation.
class ExerciseDemoPlaybackController extends ChangeNotifier {
  final int targetLoops;
  int _completedLoops = 0;
  bool _isCompleted = false;

  ExerciseDemoPlaybackController({this.targetLoops = 2});

  int get completedLoops => _completedLoops;
  bool get isCompleted => _isCompleted;

  /// Simulates or reports that 1 loop finished.
  void recordLoop() {
    if (_isCompleted) return;
    _completedLoops++;
    if (_completedLoops >= targetLoops) {
      _isCompleted = true;
    }
    notifyListeners();
  }

  /// Instantly completes all target loops.
  void completeLoops() {
    if (_isCompleted) return;
    _completedLoops = targetLoops;
    _isCompleted = true;
    notifyListeners();
  }

  /// Resets loop count back to 0.
  void reset() {
    _completedLoops = 0;
    _isCompleted = false;
    notifyListeners();
  }
}

/// Offline-safe, license-compliant Exercise Media & Demonstration Widget.
/// Supports animated GIFs, thumbnail previews, GymVisual attribution,
/// graceful anatomical vector fallbacks, and 2-loop completion callbacks
/// for smooth progression reveals without frame-rate thrashing.
class ExerciseMediaWidget extends StatefulWidget {
  /// Static testing flag to disable network GIF downloads in widget tests.
  static bool disableNetworkForTesting = false;

  final ExerciseDefinition? definition;
  final Exercise? exercise;
  final String? exerciseId;
  final String? exerciseName;
  final String? mediaUrl;
  final double height;
  final double? width;
  final BorderRadius? borderRadius;
  final bool showMuscleMapFallback;
  final bool interactiveZoom;
  final bool preferAnimation;
  final bool showAttribution;
  final BoxFit fit;
  final VoidCallback? onTwoLoopsCompleted;
  final int targetLoops;
  final Duration? singleLoopDuration;
  final bool disableNetwork;
  final ExerciseDemoPlaybackController? playbackController;

  const ExerciseMediaWidget({
    super.key,
    this.definition,
    this.exercise,
    this.exerciseId,
    this.exerciseName,
    this.mediaUrl,
    this.height = 180,
    this.width,
    this.borderRadius,
    this.showMuscleMapFallback = true,
    this.interactiveZoom = true,
    this.preferAnimation = true,
    this.showAttribution = true,
    this.fit = BoxFit.contain,
    this.onTwoLoopsCompleted,
    this.targetLoops = 2,
    this.singleLoopDuration,
    this.disableNetwork = false,
    this.playbackController,
  });

  @override
  State<ExerciseMediaWidget> createState() => _ExerciseMediaWidgetState();

  /// Decode width for the card: the slot it is drawn in, at the screen's
  /// pixel density, so a 46 dp thumbnail decodes at 46 dp and not at the
  /// source's size. Without a fixed width the slot's height stands in. Only
  /// the zoom view decodes at the screen's width.
  @visibleForTesting
  static int decodeWidthFor({
    double? width,
    required double height,
    required double devicePixelRatio,
  }) {
    final slot = (width != null && width.isFinite && width > 0) ? width : height;
    return (slot * devicePixelRatio).round().clamp(1, 1440);
  }

  /// The demo to load for resolved media. A still slot ([preferAnimation]
  /// off) takes the still or nothing (its fallback shows), never a GIF whose
  /// every frame would be decoded for one picture.
  @visibleForTesting
  static String? demoUrlFor({
    String? image,
    String? gif,
    required bool preferAnimation,
  }) {
    final hasGif = gif != null && gif.isNotEmpty;
    final hasImage = image != null && image.isNotEmpty;
    if (preferAnimation && hasGif) return '${ExerciseMediaService.cdnBaseVideos}/$gif';
    if (hasImage) return '${ExerciseMediaService.cdnBaseImages}/$image';
    return null;
  }
}

class _ExerciseMediaWidgetState extends State<ExerciseMediaWidget> {
  /// On Graphite the white photo plate is dimmed to 86% so it doesn't glare
  /// against the dark page (applied as the image's own colour filter, so
  /// there is no extra layer per photo).
  static const Color _photoDim = Color.from(alpha: 1, red: 0.86, green: 0.86, blue: 0.86);

  Timer? _loopCountdownTimer;
  Timer? _watchdogTimer;
  Timer? _loadTimeoutTimer;
  bool _loopsCompleted = false;
  // True once the demo could not be shown (missing file, offline, or no
  // first frame in time). The card then shows the anatomy fallback and
  // drops the attribution and zoom affordances.
  bool _loadFailed = false;
  // The CDN is tried first; the raw GitHub copy is the one retry.
  bool _usingMirror = false;

  /// How long a demo may take to show its first frame before the card gives
  /// up and shows the anatomy fallback instead of a skeleton forever.
  static const Duration _loadTimeout = Duration(seconds: 15);
  bool _firstFrameRendered = false;
  String? _resolvedUrl;
  ExerciseDefinition? _resolvedDefinition;

  /// This card's shared-element tag for the zoom view.
  final Object _heroTag = Object();

  @override
  void initState() {
    super.initState();
    _resolveMedia();
    _attachPlaybackController(widget.playbackController);
    _checkInitialTrigger();
  }

  @override
  void didUpdateWidget(ExerciseMediaWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.playbackController != widget.playbackController) {
      _detachPlaybackController(oldWidget.playbackController);
      _attachPlaybackController(widget.playbackController);
    }
    if (oldWidget.exercise?.id != widget.exercise?.id ||
        oldWidget.definition?.id != widget.definition?.id ||
        oldWidget.exerciseId != widget.exerciseId ||
        oldWidget.exerciseName != widget.exerciseName ||
        oldWidget.mediaUrl != widget.mediaUrl) {
      _resetLoopTracking();
      _resolveMedia();
      _checkInitialTrigger();
    }
  }

  bool get _isTestEnvironment =>
      widget.disableNetwork ||
      ExerciseMediaWidget.disableNetworkForTesting ||
      WidgetsBinding.instance.runtimeType.toString().contains('Test');

  void _armLoadTimeout() {
    _loadTimeoutTimer?.cancel();
    _loadTimeoutTimer = null;
    if (_isTestEnvironment || _resolvedUrl == null || _resolvedUrl!.isEmpty) {
      return;
    }
    _loadTimeoutTimer = Timer(_loadTimeout, () {
      if (mounted && !_firstFrameRendered && !_loadFailed) {
        _markLoadFailed();
      }
    });
  }

  /// Swaps a failed CDN url for the raw GitHub mirror once, then gives up.
  void _onImageError(String failedUrl) {
    // Ignore late reports for a url that has already been replaced.
    if (_loadFailed || failedUrl != _resolvedUrl) return;
    final url = _resolvedUrl;
    if (!_usingMirror && url != null) {
      final mirror = ExerciseMediaService.mirrorUrlFor(url);
      if (mirror != null) {
        setState(() {
          _usingMirror = true;
          _resolvedUrl = mirror;
        });
        _armLoadTimeout();
        return;
      }
    }
    _markLoadFailed();
  }

  void _markLoadFailed() {
    _loadTimeoutTimer?.cancel();
    _loadTimeoutTimer = null;
    setState(() => _loadFailed = true);
    if (!_loopsCompleted && _loopCountdownTimer == null) {
      _scheduleGracefulFallbackTrigger();
    }
  }

  @override
  void dispose() {
    _detachPlaybackController(widget.playbackController);
    _loopCountdownTimer?.cancel();
    _watchdogTimer?.cancel();
    _loadTimeoutTimer?.cancel();
    super.dispose();
  }

  void _attachPlaybackController(ExerciseDemoPlaybackController? controller) {
    controller?.addListener(_onPlaybackControllerChanged);
    if (controller != null && controller.isCompleted && !_loopsCompleted) {
      _loopsCompleted = true;
      widget.onTwoLoopsCompleted?.call();
    }
  }

  void _detachPlaybackController(ExerciseDemoPlaybackController? controller) {
    controller?.removeListener(_onPlaybackControllerChanged);
  }

  void _onPlaybackControllerChanged() {
    if (!mounted) return;
    final controller = widget.playbackController;
    if (controller != null && controller.isCompleted && !_loopsCompleted) {
      _loopsCompleted = true;
      widget.onTwoLoopsCompleted?.call();
    }
  }

  void _resetLoopTracking() {
    _loopCountdownTimer?.cancel();
    _loopCountdownTimer = null;
    _watchdogTimer?.cancel();
    _watchdogTimer = null;
    _loopsCompleted = false;
    _firstFrameRendered = false;
  }

  /// True when a demo url is set and has not failed.
  bool get _hasLiveMedia =>
      !_loadFailed && _resolvedUrl != null && _resolvedUrl!.isNotEmpty;

  void _resolveMedia() {
    _loadFailed = false;
    _usingMirror = false;
    _resolveMediaUrl();
    _armLoadTimeout();
  }

  void _resolveMediaUrl() {
    _resolvedDefinition = widget.definition ??
        (widget.exercise != null
            ? ExerciseLibraryService.instance.getById(widget.exercise!.id)
            : widget.exerciseId != null
                ? ExerciseLibraryService.instance.getById(widget.exerciseId!)
                : null);

    if (widget.mediaUrl != null && widget.mediaUrl!.isNotEmpty) {
      _resolvedUrl = widget.mediaUrl;
      return;
    }

    final resolved = ExerciseMediaService.instance.resolveMedia(
      definition: widget.definition,
      exercise: widget.exercise,
      id: widget.exerciseId,
      name: widget.exerciseName,
    );

    _resolvedUrl = ExerciseMediaWidget.demoUrlFor(
      image: resolved.image,
      gif: resolved.gif,
      preferAnimation: widget.preferAnimation,
    );
  }

  void _checkInitialTrigger() {
    if (widget.playbackController != null) {
      return;
    }

    if (widget.onTwoLoopsCompleted == null) return;

    final isTest = widget.disableNetwork ||
        ExerciseMediaWidget.disableNetworkForTesting ||
        WidgetsBinding.instance.runtimeType.toString().contains('Test');

    if (isTest) {
      _scheduleGracefulFallbackTrigger();
      return;
    }

    if (_resolvedUrl == null || _resolvedUrl!.isEmpty) {
      _scheduleGracefulFallbackTrigger();
      return;
    }

    final loopMs = widget.singleLoopDuration?.inMilliseconds ?? 3000;
    _watchdogTimer?.cancel();
    _watchdogTimer = Timer(Duration(milliseconds: widget.targetLoops * loopMs + 1000), () {
      if (mounted && !_loopsCompleted) {
        _loopsCompleted = true;
        widget.onTwoLoopsCompleted?.call();
      }
    });
  }

  void _scheduleGracefulFallbackTrigger() {
    if (_loopsCompleted) return;
    _loopCountdownTimer?.cancel();
    _watchdogTimer?.cancel();
    final delay = widget.singleLoopDuration != null || ExerciseMediaWidget.disableNetworkForTesting
        ? const Duration(milliseconds: 20)
        : const Duration(milliseconds: 600);
    _loopCountdownTimer = Timer(delay, () {
      if (mounted && !_loopsCompleted) {
        _loopsCompleted = true;
        widget.onTwoLoopsCompleted?.call();
      }
    });
  }

  void _onFirstFrameDecoded() {
    if (_firstFrameRendered || _loopsCompleted) return;
    _firstFrameRendered = true;
    _watchdogTimer?.cancel();
    _loadTimeoutTimer?.cancel();
    _loadTimeoutTimer = null;

    if (widget.onTwoLoopsCompleted == null) return;

    final loopMs = widget.singleLoopDuration?.inMilliseconds ??
        (ExerciseMediaWidget.disableNetworkForTesting ? 20 : 3000);

    final durationMs = widget.targetLoops * loopMs;
    _loopCountdownTimer?.cancel();
    _loopCountdownTimer = Timer(Duration(milliseconds: durationMs), () {
      if (mounted && !_loopsCompleted) {
        _loopsCompleted = true;
        widget.onTwoLoopsCompleted?.call();
      }
    });
  }


  @override
  Widget build(BuildContext context) {
    final effectiveRadius = widget.borderRadius ?? KRadius.md;
    Widget mediaContent;
    // True when a real demo image is on screen (not the anatomy fallback).
    var showsPhoto = false;
    final isTest = _isTestEnvironment;
    if (isTest) {
      mediaContent = _buildAnatomicalFallback();
    } else if (_hasLiveMedia) {
      final dim = KColor.isDark;
      final image = Image.network(
        _resolvedUrl!,
        fit: widget.fit,
        // Decoded for the slot it fills (every GIF frame is decoded at this
        // size), not at the source's size or the screen's width.
        cacheWidth: ExerciseMediaWidget.decodeWidthFor(
          width: widget.width,
          height: widget.height,
          devicePixelRatio: MediaQuery.devicePixelRatioOf(context),
        ),
        gaplessPlayback: true,
        color: dim ? _photoDim : null,
        colorBlendMode: dim ? BlendMode.modulate : null,
        frameBuilder: (context, child, frame, wasSynchronouslyLoaded) {
          if (frame != null && !_firstFrameRendered) {
            _onFirstFrameDecoded();
          }
          // From the cache (a row scrolled back, a sheet opened again) it
          // shows at once; only a picture arriving from the network fades.
          if (wasSynchronouslyLoaded) return child;
          return _MediaFadeIn(shown: frame != null, child: child);
        },
        loadingBuilder: (context, child, loadingProgress) =>
            loadingProgress == null ? child : _buildLoadingPlaceholder(),
        errorBuilder: (context, error, stackTrace) {
          final failedUrl = _resolvedUrl!;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _onImageError(failedUrl);
          });
          // Paint over the photo matte so the fallback sits on the card.
          return ColoredBox(
            color: KColor.isDark ? KColor.card : KColor.cardHigh,
            child: _buildAnatomicalFallback(),
          );
        },
      );
      // Demo images are drawn on white. Give them a white matte that fills the
      // frame, so the picture reads as one plate rather than a white box
      // inside a cream one. On Graphite the plate and the photo are dimmed
      // together (the matte's colour and the image's own filter).
      showsPhoto = true;
      mediaContent = ColoredBox(color: dim ? _photoDim : Colors.white, child: image);
    } else {
      mediaContent = _buildAnatomicalFallback();
    }

    final zoomable = widget.interactiveZoom && _hasLiveMedia && widget.height >= 100;
    // The photo flies into the zoom view and back. The tag is this card's
    // own: the same exercise can show twice on one screen.
    if (zoomable && showsPhoto) {
      mediaContent = Hero(
        tag: _heroTag,
        flightShuttleBuilder: _zoomShuttle,
        child: mediaContent,
      );
    }

    final dark = KColor.isDark;
    final mediaCard = Container(
      height: widget.height,
      width: widget.width,
      decoration: BoxDecoration(
        color: showsPhoto ? null : (dark ? KColor.card : KColor.cardHigh),
        borderRadius: effectiveRadius,
        border: Border.all(
          color: dark ? KColor.fg.withValues(alpha: 0.08) : KColor.border,
          width: 1,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        children: [
          Positioned.fill(child: mediaContent),

          if (widget.showAttribution && _hasLiveMedia && widget.height >= 100)
            Positioned(
              left: KSpacing.sm,
              bottom: 6,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
                decoration: BoxDecoration(
                  color: KColor.surface.withValues(alpha: 0.82),
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: KColor.fg.withValues(alpha: dark ? 0.08 : 0.10), width: 0.6),
                ),
                child: Text(
                  ExerciseMediaService.attribution,
                  style: KText.caption.copyWith(
                    color: KColor.textSecondary,
                    fontSize: 10,
                    height: 1.2,
                  ),
                ),
              ),
            ),
        ],
      ),
    );

    if (zoomable) {
      // Squashes under the finger like every other tappable card; the
      // Pressable speaks as a button and keeps its tap for screen readers.
      return Pressable(
        onTap: () => _openZoom(context, _resolvedUrl!),
        semanticLabel: 'Expand exercise demonstration',
        borderRadius: effectiveRadius,
        scale: 0.98,
        child: Stack(
          children: [
            mediaCard,
            Positioned(
              right: KSpacing.sm,
              top: KSpacing.sm,
              child: ExcludeSemantics(
                child: Container(
                  padding: const EdgeInsets.all(6),
                  decoration: BoxDecoration(
                    color: KColor.surface.withValues(alpha: 0.82),
                    shape: BoxShape.circle,
                    border: Border.all(color: KColor.fg.withValues(alpha: dark ? 0.12 : 0.10), width: 0.8),
                  ),
                  child: Icon(
                    Icons.fullscreen_rounded,
                    size: 18,
                    color: KColor.textPrimary,
                  ),
                ),
              ),
            ),
          ],
        ),
      );
    }

    return mediaCard;
  }

  /// Both ways the zoom view's face flies (clipped to its corners, with the
  /// card's own decode under it while the larger one arrives), so the photo
  /// never shows square corners mid-flight.
  static Widget _zoomShuttle(
    BuildContext flightContext,
    Animation<double> animation,
    HeroFlightDirection direction,
    BuildContext fromContext,
    BuildContext toContext,
  ) {
    final zoom = direction == HeroFlightDirection.push ? toContext.widget : fromContext.widget;
    return (zoom as Hero).child;
  }

  Widget _buildLoadingPlaceholder() {
    if (widget.height < 70) {
      return ColoredBox(
        color: KColor.cardHigh,
        child: Center(
          child: Icon(
            Icons.fitness_center_rounded,
            size: 16,
            color: KColor.textDisabled,
          ),
        ),
      );
    }
    // Skeleton shaped like the media slot; the label keeps "loading" legible
    // even when the shimmer is static (reduced motion).
    return Stack(
      children: [
        Positioned.fill(
          child: KShimmer(
            child: ColoredBox(color: KColor.cardHigh),
          ),
        ),
        Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.fitness_center_rounded, size: 22, color: KColor.textMuted),
              const SizedBox(height: KSpacing.sm),
              Text(
                'Loading the demo…',
                style: KText.caption.copyWith(color: KColor.textMuted, fontSize: 12),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildAnatomicalFallback() {
    if (!widget.showMuscleMapFallback ||
        widget.disableNetwork ||
        ExerciseMediaWidget.disableNetworkForTesting) {
      return Center(
        child: ExcludeSemantics(
          child: Icon(
            Icons.fitness_center_rounded,
            size: (widget.height * 0.4).clamp(16.0, 40.0),
            color: KColor.textDisabled,
          ),
        ),
      );
    }

    final primary = _resolvedDefinition?.targetMuscle ?? widget.exercise?.muscleGroup ?? '';
    final secondary = _resolvedDefinition?.secondaryMuscles ?? [];
    final targetMuscles = <String>{
      if (primary.isNotEmpty) primary,
      ...secondary,
    };

    if (widget.height < 70) {
      return Center(
        child: ExcludeSemantics(
          child: Icon(
            Icons.fitness_center_rounded,
            size: 20,
            color: KColor.textMuted,
          ),
        ),
      );
    }

    return Stack(
      children: [
        Center(
          child: Padding(
            padding: const EdgeInsets.all(KSpacing.sm),
            child: MuscleBodyMap(
              view: BodyView.sideBySide,
              highlightedMuscles: targetMuscles,
              // Primary = full ink, secondary = set-back ink, so the two
              // read apart by weight without a new hue.
              muscleColorMap: {
                if (primary.isNotEmpty) primary: KColor.ink,
                for (final s in secondary) s: KColor.fat,
              },
              height: widget.height - 16,
            ),
          ),
        ),
        Positioned(
          bottom: 6,
          right: KSpacing.sm,
          child: Text(
            'Target anatomy',
            style: KText.caption.copyWith(
              color: KColor.textMuted,
              fontSize: 11,
            ),
          ),
        ),
      ],
    );
  }

  // Moment declaration: demo zoom
  //   trigger: tapping a zoomable demo card
  //   change:  the photo flies from the card into a large frame (Hero) while
  //            the frame's chrome and the scrim fade in; back on Close, a tap
  //            outside, or system back
  //   duration role: KMotion.page in, 40 ms less out
  //   haptic:  none (opening a view is not a commit)
  //   reduced motion: the route is instant, so nothing flies
  void _openZoom(BuildContext context, String url) {
    final reduced = KMotion.reduced(context);
    final title = _resolvedDefinition?.displayName ??
        widget.exercise?.name ??
        widget.exerciseName ??
        'Visual demonstration';
    final preview = ExerciseMediaWidget.decodeWidthFor(
      width: widget.width,
      height: widget.height,
      devicePixelRatio: MediaQuery.devicePixelRatioOf(context),
    );
    final full = _decodeWidth(context);
    Navigator.of(context).push(
      PageRouteBuilder<void>(
        opaque: false,
        barrierDismissible: true,
        barrierLabel: 'Close the demonstration',
        barrierColor: KColor.bg.withValues(alpha: 0.9),
        transitionDuration: reduced ? Duration.zero : KMotion.page,
        reverseTransitionDuration: reduced
            ? Duration.zero
            : KMotion.page - const Duration(milliseconds: 40),
        pageBuilder: (context, animation, secondaryAnimation) => _MediaZoomPage(
          heroTag: _heroTag,
          url: url,
          title: title,
          previewDecodeWidth: preview,
          decodeWidth: full,
        ),
        // The chrome fades (easing out on the way in; run backwards it
        // speeds up as it leaves); the photo itself flies as the Hero.
        transitionsBuilder: (context, animation, secondaryAnimation, child) =>
            FadeTransition(
              opacity: animation.drive(CurveTween(curve: KMotion.easeOut)),
              child: child,
            ),
      ),
    );
  }
}

/// The demo, large. Pinch and pan move the picture only; the title, Close
/// and the credit stay put. Until the screen-width decode arrives, the
/// card's own (already cached) picture stands in, so it is never blank.
class _MediaZoomPage extends StatelessWidget {
  const _MediaZoomPage({
    required this.heroTag,
    required this.url,
    required this.title,
    required this.previewDecodeWidth,
    required this.decodeWidth,
  });

  final Object heroTag;
  final String url;
  final String title;
  final int previewDecodeWidth;
  final int decodeWidth;

  @override
  Widget build(BuildContext context) {
    final dark = KColor.isDark;
    final hairline = dark ? KColor.fg.withValues(alpha: 0.08) : KColor.border;
    final matte = dark ? _ExerciseMediaWidgetState._photoDim : Colors.white;

    Widget picture(int decode, {ImageFrameBuilder? frameBuilder}) => Image.network(
          url,
          fit: BoxFit.contain,
          cacheWidth: decode,
          gaplessPlayback: true,
          color: dark ? _ExerciseMediaWidgetState._photoDim : null,
          colorBlendMode: dark ? BlendMode.modulate : null,
          frameBuilder: frameBuilder,
          errorBuilder: (context, error, stackTrace) => Center(
            child: Padding(
              padding: const EdgeInsets.all(KSpacing.lg),
              child: Text(
                'The demo could not load right now.',
                textAlign: TextAlign.center,
                style: KText.body.copyWith(color: KColor.textSecondary),
              ),
            ),
          ),
        );

    return SafeArea(
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(KSpacing.lg),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 450),
            child: Semantics(
              scopesRoute: true,
              namesRoute: true,
              explicitChildNodes: true,
              label: title,
              child: Material(
                type: MaterialType.transparency,
                child: Container(
                  decoration: BoxDecoration(
                    color: KColor.surface,
                    borderRadius: KRadius.xl,
                    border: Border.all(color: hairline),
                    boxShadow: KShadow.card,
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(KSpacing.lg, KSpacing.md, KSpacing.xs, KSpacing.sm),
                        child: Row(
                          children: [
                            Container(
                              width: 3,
                              height: 16,
                              margin: const EdgeInsetsDirectional.only(end: KSpacing.sm),
                              decoration: BoxDecoration(
                                borderRadius: KRadius.pill,
                                color: KColor.ink,
                              ),
                            ),
                            Expanded(
                              child: Text(title, style: KText.h3),
                            ),
                            IconButton(
                              tooltip: 'Close',
                              onPressed: () => Navigator.of(context).pop(),
                              icon: Icon(Icons.close_rounded, color: KColor.textSecondary),
                            ),
                          ],
                        ),
                      ),
                      Divider(height: 1, color: hairline),
                      Flexible(
                        child: Padding(
                          padding: const EdgeInsets.all(KSpacing.md),
                          // A square frame: both decodes fill the same box,
                          // so nothing jumps when the larger one lands.
                          child: AspectRatio(
                            aspectRatio: 1,
                            child: InteractiveViewer(
                              minScale: 1,
                              maxScale: 3.5,
                              child: Hero(
                                tag: heroTag,
                                child: ClipRRect(
                                  borderRadius: KRadius.md,
                                  child: ColoredBox(
                                    color: matte,
                                    child: SizedBox.expand(
                                      child: picture(
                                        decodeWidth,
                                        frameBuilder: (context, child, frame, sync) =>
                                            sync || frame != null ? child : picture(previewDecodeWidth),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.all(KSpacing.sm),
                        child: Text(
                          ExerciseMediaService.attribution,
                          textAlign: TextAlign.center,
                          style: KText.caption.copyWith(color: KColor.textMuted, fontSize: 11),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Fades a picture in once its first frame has arrived from the network,
/// instead of popping it onto the card. Opacity only (a FadeTransition on the
/// compositor); a cached picture never comes through here. Instant under
/// reduced motion.
class _MediaFadeIn extends StatefulWidget {
  const _MediaFadeIn({required this.shown, required this.child});

  /// True once the first frame is decoded.
  final bool shown;
  final Widget child;

  @override
  State<_MediaFadeIn> createState() => _MediaFadeInState();
}

class _MediaFadeInState extends State<_MediaFadeIn>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl = AnimationController(vsync: this);
  late final Animation<double> _opacity =
      _ctrl.drive(CurveTween(curve: KMotion.easeOut));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _ctrl.duration = KMotion.of(context, KMotion.quick);
    _show();
  }

  @override
  void didUpdateWidget(covariant _MediaFadeIn oldWidget) {
    super.didUpdateWidget(oldWidget);
    _show();
  }

  void _show() {
    if (!widget.shown || _ctrl.value == 1 || _ctrl.isAnimating) return;
    if (_ctrl.duration == Duration.zero) {
      _ctrl.value = 1;
    } else {
      _ctrl.forward();
    }
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      FadeTransition(opacity: _opacity, child: widget.child);
}

/// Decode width for the zoom view only: the screen's physical width. Cards
/// decode for their own slot ([ExerciseMediaWidget.decodeWidthFor]).
int _decodeWidth(BuildContext context) =>
    (MediaQuery.sizeOf(context).width * MediaQuery.devicePixelRatioOf(context))
        .round()
        .clamp(1, 1440);
