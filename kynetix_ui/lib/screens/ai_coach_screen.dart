import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderEditable, ScrollDirection;
import 'package:flutter/services.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:image_picker/image_picker.dart';
import 'package:url_launcher/url_launcher.dart';
import '../config/app_theme.dart';
import '../ui/k_toast.dart';
import '../services/ai_coach_service.dart';
import '../services/meal_photo_logger.dart';
import '../services/meal_photo_service.dart';
import '../services/chatgpt_link_service.dart';
import '../models/day_log.dart';
import '../services/health_service.dart' show WeightContext;
import '../services/kyno_assistant_service.dart';
import '../services/kyno_brief_service.dart';
import '../services/kyno_coaching_insight_service.dart';
import '../services/kyno_context_service.dart' show KynoInsightItem;
import '../services/kyno_fuel_planner.dart';
import '../services/kyno_reply.dart';
import '../services/nutrition_pipeline.dart';
import '../services/persistence_service.dart';
import '../services/profile_service.dart';
import '../services/user_session_coordinator.dart';
import '../services/workout_service.dart';
import '../widgets/kyno_avatar.dart';
import '../widgets/kyno_insight_copy.dart';
import '../widgets/kyno_log_card.dart';
import '../widgets/kyno_notes_sheet.dart';
import '../services/kyno_notes_service.dart';
import '../services/kyno_report_service.dart';
import '../widgets/kyno_presence.dart';
import '../widgets/k_typing_dots.dart';
import '../widgets/settling_text.dart';
import 'app_shell.dart';
import 'add_meal_screen.dart';
import 'day_detail_screen.dart';
import '../services/analytics_service.dart';

// ─── Chat message model ───────────────────────────────────────────────────────

enum _Role { user, assistant }

class _ChatMessage {
  final _Role      role;
  final String     text;
  final List<Uint8List>? imagesBytes;

  /// Food options that fit the day, shown under a "what should I eat" answer.
  final FuelPlan?  fuel;

  /// The meal this answer is about, one tap from the diary.
  final KynoMealOffer? meal;

  /// Answered on the phone because there was no connection.
  final bool       offline;

  const _ChatMessage({
    required this.role,
    required this.text,
    this.imagesBytes,
    this.fuel,
    this.meal,
    this.offline = false,
  });
}

// ─── AiCoachScreen ────────────────────────────────────────────────────────────
// Motion moments (all through KMotion; reduced motion = end state):
// • Bubble entrance — each NEW message slides in from its own side once.
//   History that already existed when the screen opened appears in place.
// • Kyno tail       — typing dots then the live streaming bubble share ONE
//   entrance; token updates only rebuild the markdown, never the entrance.
//   When the stream commits, the final message is pre-marked as entered.
// • Kyno speaking   — new words come up to full ink as they arrive
//   (SettlingText), and Kyno's face talks with its eyes on the words.
// • Kyno listening  — with the composer focused, Kyno leans in and its eyes
//   follow the cursor as you type.
// • Thinking        — the tail's typing dots and one truthful line, nothing
//   else (no face change, no header line, no antenna pulse).
// • Plan status     — "Using ChatGPT plan" chip, or a calm fallback notice,
//   swapped above the composer with AnimatedSwitcher + AnimatedSize.
// • Send            — the 0.96 press and one KHaptics.commit() on a real send.
// • Empty state     — one orchestrated stagger; Kyno stands on the page and
//   waves. The first message cross-fades it into the thread, and Kyno takes
//   its place in the header.
// • Reading         — scrolled up while a reply arrives: the thread holds
//   still and "Jump to latest" appears above the composer. A finished
//   reply's food card and options row reveal once; the scroll to it eases.

class AiCoachScreen extends StatefulWidget {
  final String  dateKey;    // YYYY-MM-DD
  final bool?   isGymDay;   // real-time gym state from DayDetailScreen
  final String? workoutType; // e.g. 'Push', 'Pull'
  final double? targetCaloriesOverride; // active manual calorie override for this day
  final WeightContext? weightContext;   // compact weight summary from Health Connect

  /// True when this is the Kyno tab inside the app shell: no back button,
  /// transparent so the aurora shows, composer above the dock, and "today"
  /// is always the current day.
  final bool embedded;

  /// Test seam: a thread to open with when this one is empty
  /// (`fromUser` true for the person, false for Kyno).
  @visibleForTesting
  final List<({bool fromUser, String text})> debugThread;

  /// Test seam: photos already attached to the composer.
  @visibleForTesting
  final List<Uint8List> debugPhotos;

  const AiCoachScreen({
    super.key,
    required this.dateKey,
    this.isGymDay,
    this.workoutType,
    this.targetCaloriesOverride,
    this.weightContext,
    this.embedded = false,
    this.debugThread = const [],
    this.debugPhotos = const [],
  });

  /// The Kyno tab.
  factory AiCoachScreen.tab({Key? key}) =>
      AiCoachScreen(key: key, dateKey: '', embedded: true);

  @override
  State<AiCoachScreen> createState() => _AiCoachScreenState();
}

class _AiCoachScreenState extends State<AiCoachScreen>
    with WidgetsBindingObserver {
  final _controller    = TextEditingController();
  final _scrollCtrl    = ScrollController();
  // The empty state has its own, so it can cross-fade with the thread.
  final _emptyScrollCtrl = ScrollController();
  final _imagePicker   = ImagePicker();
  final _inputFocusNode = FocusNode();

  // Composer focus drives only the composer border and Kyno's listening face,
  // so it rebuilds just those, not the screen. [_cursorX] is where the cursor
  // stands across the screen, for Kyno's eyes.
  final ValueNotifier<bool> _composerFocused = ValueNotifier<bool>(false);
  final ValueNotifier<double?> _cursorX = ValueNotifier<double?>(null);
  late final Listenable _moodInputs = Listenable.merge([_composerFocused, _cursorX]);
  final _composerKey = GlobalKey();

  /// "Jump to latest": content arrived while the reader was scrolled up.
  final ValueNotifier<bool> _showJump = ValueNotifier<bool>(false);

  // Per account, so a second account on the phone never sees the first one's
  // chat. Static so the chat survives tab switches and navigation.
  static final Map<String, List<_ChatMessage>> _historyByUser = {};
  // Today's chat is shared by the tab and the day screen; a past day has
  // its own thread.
  String get _threadKey {
    final user = UserSessionCoordinator.instance.currentUserId ?? '_signed_out';
    return _isToday ? user : '$user:${widget.dateKey}';
  }
  List<_ChatMessage> get _messages =>
      _historyByUser.putIfAbsent(_threadKey, () => <_ChatMessage>[]);

  bool        _loading      = false;
  bool        _isStreaming  = false;
  final ValueNotifier<String> _streamingTextNotifier = ValueNotifier<String>('');

  /// Kyno has named the foods and their numbers are being added up.
  final ValueNotifier<bool> _counting = ValueNotifier<bool>(false);
  final List<Uint8List> _pendingImages = [];

  // Messages whose entrance already played (or that pre-date this screen).
  final Set<_ChatMessage> _entered = Set<_ChatMessage>.identity();
  // Replies that just finished streaming: their food card and options row
  // reveal once instead of popping in.
  final Set<_ChatMessage> _revealExtras = Set<_ChatMessage>.identity();
  // One entrance per Kyno reply "tail" (typing → streaming).
  int _tailSeq = 0;
  final Set<int> _enteredTails = {};

  // ChatGPT plan status (OpenAI UI rules): a chip while the plan answers, a
  // one-line notice when the server fell back to the standard model.
  ChatGptLinkStatus? _planStatus;
  String? _planNotice;
  bool _sawReply = false;

  // Kyno's face: a short wave when the screen first opens, then it follows
  // what's happening (listening, thinking, talking).
  bool _greeting = true;
  Timer? _greetTimer;
  KynoBrief? _brief;

  String get _dateKey => widget.embedded ? dateKey(DateTime.now()) : widget.dateKey;
  bool get _isToday => _dateKey == dateKey(DateTime.now());

  @override
  void initState() {
    super.initState();
    if (_messages.isEmpty && widget.debugThread.isNotEmpty) {
      _messages.addAll([
        for (final m in widget.debugThread)
          _ChatMessage(role: m.fromUser ? _Role.user : _Role.assistant, text: m.text),
      ]);
    }
    _pendingImages.addAll(widget.debugPhotos);
    _entered.addAll(_messages);
    WidgetsBinding.instance.addObserver(this);
    _planNotice = AiCoachService.instance.planFallbackReason.value;
    AiCoachService.instance.planFallbackReason.addListener(_onPlanReason);
    _loadPlanStatus();
    _inputFocusNode.addListener(_onComposerFocus);
    _controller.addListener(_watchCursor);
    AppShell.tabReselected.addListener(_onTabReselected);
    PersistenceService.dayLogNotifier.addListener(_invalidateBrief);
    _greetTimer = Timer(const Duration(milliseconds: 1600), () {
      if (mounted) setState(() => _greeting = false);
    });
  }

  void _onComposerFocus() {
    final focused = _inputFocusNode.hasFocus;
    // On the tab, tapping the box is an answer to the wave: Kyno listens.
    // (The day screen opens focused, so there the wave plays out first.)
    if (focused && widget.embedded) _greeting = false;
    _composerFocused.value = focused;
    _watchCursor();
  }

  /// Finds the cursor after this frame's layout, at most once a frame.
  bool _cursorQueued = false;
  void _watchCursor() {
    if (_cursorQueued) return;
    _cursorQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _cursorQueued = false;
      if (mounted) _cursorX.value = _inputFocusNode.hasFocus ? _findCursor() : null;
    });
  }

  double? _findCursor() {
    RenderEditable? field;
    void visit(RenderObject o) {
      if (field != null) return;
      if (o is RenderEditable) {
        field = o;
      } else {
        o.visitChildren(visit);
      }
    }

    _composerKey.currentContext?.findRenderObject()?.visitChildren(visit);
    final f = field;
    if (f == null || !f.attached || !f.hasSize) return null;
    final at = _controller.selection.isValid ? _controller.selection.extentOffset : _controller.text.length;
    return f.localToGlobal(f.getLocalRectForCaret(TextPosition(offset: at)).center).dx;
  }

  /// Kyno's face, wherever it is drawn: [x] is its centre across the screen.
  /// It looks down at the cursor while you type, and at its own words while
  /// it answers.
  Widget _kyno(double size, {required double Function(double width) x}) => ListenableBuilder(
        listenable: _moodInputs,
        builder: (context, _) {
          final width = MediaQuery.sizeOf(context).width;
          final cursor = _cursorX.value;
          final gaze = _isStreaming
              ? const Offset(0.35, 0.7)
              : cursor == null || _mood != KynoMood.listening
                  ? null
                  : Offset(((cursor - x(width)) / (width * 0.55)).clamp(-1.0, 1.0), 0.9);
          return KynoAvatar(size: size, mood: _mood, gaze: gaze);
        },
      );

  void _invalidateBrief() {
    if (!mounted) return;
    setState(() => _brief = null);
  }

  DateTime? _briefAt;
  Object? _briefStamp;

  /// The app brief for today, rebuilt when logs or workouts change (some
  /// save paths don't notify), or when it's more than 20 s old.
  KynoBrief? get _todayBrief {
    if (!_isToday) return null;
    final stamp = (
      PersistenceService.lastLogsChangedAt,
      WorkoutService.instance.lastWorkoutsChangedAt,
      dayLogStore[dateKey(DateTime.now())]?.allEntries.length ?? 0,
    );
    final stale = _brief == null ||
        _briefStamp != stamp ||
        _briefAt == null ||
        DateTime.now().difference(_briefAt!) > const Duration(seconds: 20);
    try {
      if (stale) {
        _brief = KynoBriefService.instance.build();
        _briefAt = DateTime.now();
        _briefStamp = stamp;
      }
      return _brief;
    } catch (e) {
      debugPrint('[KYNO] Brief unavailable: $e');
      return null;
    }
  }

  // While Kyno waits on the model, the tail's dots and one line are the only
  // signal: the face and the header line stay as they were.
  KynoMood get _mood {
    if (_isStreaming) return KynoMood.talking;
    // Hello is a short wave; celebrate is kept for records.
    if (_greeting && _messages.isEmpty && _controller.text.isEmpty) return KynoMood.wave;
    if (_composerFocused.value) return KynoMood.listening;
    return KynoMood.idle;
  }

  @override
  void didChangeMetrics() {
    // Keyboard opened/closed — scroll to bottom so last message stays visible
    final kb = WidgetsBinding.instance.platformDispatcher.views.first.viewInsets.bottom;
    // Follows the keyboard frame by frame with jumps (only when the reader
    // is at the end); restarting an eased scroll every frame would stutter.
    if (kb > 50) _scrollToBottom(follow: true);
  }

  Future<void> _loadPlanStatus() async {
    try {
      final status = await ChatGptLinkService.getStatus();
      if (!mounted) return;
      setState(() {
        _planStatus = status;
        // Until a reply says otherwise, a paused, ineligible or expired plan
        // means Kyno is already on the standard model.
        if (!_sawReply && _planNotice == null && status.usesChatGptPlan) {
          final paused = status.planPausedUntil?.isAfter(DateTime.now()) ?? false;
          if (paused) {
            _planNotice = status.fallbackReason ?? 'usage_limit';
          } else if (status.fallbackReason == 'not_eligible') {
            _planNotice = 'not_eligible';
          } else if (status.tokenExpired) {
            _planNotice = 'expired';
          }
        }
      });
    } catch (e) {
      debugPrint('[AI_COACH_SCREEN] Plan status unavailable: $e');
    }
  }

  void _onPlanReason() {
    if (!mounted) return;
    setState(() {
      _sawReply = true;
      _planNotice = AiCoachService.instance.planFallbackReason.value;
    });
  }

  Future<void> _openManageUsage() async {
    final toaster = KToaster.of(context);
    var opened = false;
    try {
      opened = await launchUrl(
        Uri.parse(ChatGptLinkService.manageUsageUrl),
        mode: LaunchMode.externalApplication,
      );
    } catch (e) {
      debugPrint('[AI_COACH_SCREEN] Could not open usage settings: $e');
    }
    if (!opened) {
      _showToast(toaster, 'Couldn\'t open ChatGPT settings. Try again in a moment.', error: true);
    }
  }

  @override
  void dispose() {
    _greetTimer?.cancel();
    PersistenceService.dayLogNotifier.removeListener(_invalidateBrief);
    AppShell.tabReselected.removeListener(_onTabReselected);
    AiCoachService.instance.planFallbackReason.removeListener(_onPlanReason);
    WidgetsBinding.instance.removeObserver(this);
    _controller.dispose();
    _scrollCtrl.dispose();
    _emptyScrollCtrl.dispose();
    _inputFocusNode.dispose();
    _streamingTextNotifier.dispose();
    _counting.dispose();
    _composerFocused.dispose();
    _cursorX.dispose();
    _showJump.dispose();
    super.dispose();
  }

  /// Re-tapping the Kyno tab goes to the latest message first; once there,
  /// another tap goes to the start of the chat.
  void _onTabReselected() {
    if (AppShell.tabReselected.value != 2 || !mounted) return;
    if (_messages.isEmpty && !_isStreaming) {
      AppShell.scrollControllerToTop(context, _emptyScrollCtrl);
      return;
    }
    final c = _scrollCtrl;
    if (!c.hasClients || c.positions.length != 1) return;
    final atLatest = c.position.maxScrollExtent - c.offset < 48;
    if (atLatest) {
      AppShell.scrollControllerToTop(context, c);
    } else {
      KHaptics.select();
      _jumpToLatest();
    }
  }

  /// The reader asked for the newest message: ease down and follow again.
  void _jumpToLatest() {
    _showJump.value = false;
    _scrollToBottom();
  }

  /// New content at the end of the thread (a token, a finished reply). A
  /// reader at the end is carried along; one who scrolled up keeps their
  /// place and gets "Jump to latest" instead. [ease]: one eased scroll (a
  /// reply landed) rather than holding the end with jumps (tokens).
  void _onContent({bool ease = false}) {
    if (_pinned && !_userDragging) {
      _scrollToBottom(follow: !ease);
    } else {
      _showJump.value = true;
    }
  }

  /// Coalesces scroll requests: streaming calls this once per token, so a
  /// frame runs at most one scroll, after layout (when the new extent is known).
  /// An eased request wins over jumps queued in the same frame.
  bool _scrollQueued = false;
  bool _queuedEase = false;

  /// True while the reader is at the end of the thread. A drag away from the
  /// end clears it (Kyno stops pulling them down mid-read); coming back to
  /// the end, or sending, sets it again.
  bool _pinned = true;
  bool _userDragging = false;
  bool _easing = false;

  /// [follow]: content is growing under the reader (streaming tokens, the
  /// keyboard opening). The end is held with a jump each frame, and only
  /// when pinned: the growth itself is the motion. Otherwise one eased
  /// scroll to the end (a new message).
  void _scrollToBottom({bool follow = false}) {
    if (!follow) _queuedEase = true;
    if (_scrollQueued) return;
    _scrollQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scrollQueued = false;
      final ease = _queuedEase;
      _queuedEase = false;
      if (!mounted || !_scrollCtrl.hasClients || _scrollCtrl.positions.length != 1) return;
      final pos = _scrollCtrl.position;
      final target = pos.maxScrollExtent;
      if ((target - pos.pixels).abs() < 0.5) {
        if (ease) _pinned = true;
        return;
      }
      if (!ease) {
        // An eased scroll in flight lands first, then catches up (below).
        if (!_pinned || _easing || _userDragging) return;
        _scrollCtrl.jumpTo(target);
        return;
      }
      _pinned = true;
      final d = KMotion.of(context, KMotion.standard);
      if (d == Duration.zero) {
        _scrollCtrl.jumpTo(target);
        return;
      }
      _easing = true;
      _scrollCtrl.animateTo(target, duration: d, curve: KMotion.easeOut).whenComplete(() {
        _easing = false;
        if (mounted) _scrollToBottom(follow: true);
      });
    });
  }

  bool _onScrollNotification(ScrollNotification n) {
    if (n.depth != 0) return false;
    if (n is ScrollStartNotification && n.dragDetails != null) {
      _userDragging = true;
    } else if (n is ScrollUpdateNotification && n.dragDetails != null) {
      _userDragging = true;
      _pinned = false;
    } else if (n is ScrollEndNotification && _userDragging) {
      _userDragging = false;
      _settleAt(n.metrics);
    } else if (n is UserScrollNotification && n.direction == ScrollDirection.idle) {
      // A fling settled after the finger lifted.
      _settleAt(n.metrics);
    }
    return false;
  }

  /// The reader stopped scrolling here: back at the end means back with
  /// the thread (following again, no "Jump to latest").
  void _settleAt(ScrollMetrics m) {
    _pinned = m.maxScrollExtent - m.pixels < 48;
    if (_pinned) _showJump.value = false;
  }

  /// The coach backend accepts at most this many photos per message.
  static const int maxPhotosPerMessage = 6;

  /// ...and rejects any single photo over about 2 MB.
  static const int maxPhotoBytes = 2 * 1024 * 1024;

  static const String photoCapMessage =
      'Kyno can look at 6 photos per message. Send these first, then add more.';
  static const String photoTooLargeMessage =
      "That photo's too large for Kyno. Try a smaller one.";

  Future<void> _pickImage() async {
    final toaster = KToaster.of(context);
    if (_pendingImages.length >= maxPhotosPerMessage) {
      KHaptics.reject();
      _showToast(toaster, photoCapMessage);
      return;
    }
    final source = await showKSheet<ImageSource>(
      context: context,
      builder: (context) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.only(bottom: KSpacing.md),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const KSheetHeader('Add a photo', subtitle: 'Menus, plates or delivery screenshots'),
              _SheetOption(
                icon: Icons.camera_alt_rounded,
                label: 'Take photo',
                onTap: () => Navigator.of(context).pop(ImageSource.camera),
              ),
              _SheetOption(
                icon: Icons.photo_library_rounded,
                label: 'Choose from gallery',
                onTap: () => Navigator.of(context).pop(ImageSource.gallery),
              ),
            ],
          ),
        ),
      ),
    );

    if (source == null || !mounted) return;

    final remaining = maxPhotosPerMessage - _pendingImages.length;
    if (remaining <= 0) return;

    final List<XFile> xFiles;
    if (source == ImageSource.camera || remaining == 1) {
      // pickMultiImage needs a limit of at least 2, so one free slot picks one.
      final xFile = await _imagePicker.pickImage(
        source: source,
        imageQuality: 75,
        maxWidth: 1024,
      );
      xFiles = xFile == null ? const [] : [xFile];
    } else {
      xFiles = await _imagePicker.pickMultiImage(
        imageQuality: 75,
        maxWidth: 1024,
        limit: remaining,
      );
    }
    if (xFiles.isEmpty || !mounted) return;

    final accepted = <Uint8List>[];
    var tooLarge = 0;
    var overCap = 0;
    for (final xFile in xFiles) {
      if (_pendingImages.length + accepted.length >= maxPhotosPerMessage) {
        overCap++;
        continue;
      }
      final bytes = await xFile.readAsBytes();
      if (!mounted) return;
      if (bytes.length > maxPhotoBytes) {
        tooLarge++;
        continue;
      }
      accepted.add(bytes);
    }
    if (accepted.isNotEmpty) {
      setState(() {
        // Re-check: the cap holds even if another pick landed meanwhile.
        for (final b in accepted) {
          if (_pendingImages.length >= maxPhotosPerMessage) {
            overCap++;
            break;
          }
          _pendingImages.add(b);
        }
      });
    }
    if (overCap > 0) {
      _showToast(toaster, photoCapMessage);
    } else if (tooLarge > 0) {
      _showToast(toaster, photoTooLargeMessage, error: true);
    }
  }

  bool get _canSend =>
      (_controller.text.trim().isNotEmpty || _pendingImages.isNotEmpty) &&
      !_loading &&
      !_isStreaming;

  /// "What should I eat…", "how do I hit my protein", "dinner ideas"…
  static final RegExp _foodQuestion = RegExp(
    r'\b(eat|eating|food|foods|meal|meals|snack|dinner|lunch|breakfast|macro|macros|'
    r'protein left|hit my|hungry|khana|khaana|order|recipe|calories left)\b',
    caseSensitive: false,
  );

  Future<void> _send([String? overrideText]) async {
    final text = (overrideText ?? _controller.text).trim();
    if ((text.isEmpty && _pendingImages.isEmpty) || _loading || _isStreaming) return;

    final imageList = List<Uint8List>.from(_pendingImages);
    AnalyticsService.instance.track('kyno_message_sent', {'has_photo': imageList.isNotEmpty});
    setState(() {
      _messages.add(_ChatMessage(role: _Role.user, text: text, imagesBytes: imageList));
      _loading       = true;
      _isStreaming   = false;
      _streamingTextNotifier.value = '';
      _pendingImages.clear();
      _tailSeq++;
      _greeting = false;
    });
    _controller.clear();
    // Sending brings the reader back to the end of the thread.
    _showJump.value = false;
    _scrollToBottom();
    if (imageList.isEmpty && _logOnSay(text)) return;

    // Fresh brief for every question: it reads the log as it is right now.
    _brief = null;
    final brief = _todayBrief;
    final plan = brief?.fuelPlan;
    final wantsFood = imageList.isEmpty && _foodQuestion.hasMatch(text);
    final today = brief?.json['today'];
    final remaining = today is Map ? (today['remaining'] as Map?)?.cast<String, dynamic>() : null;
    KynoMealOffer? meal;
    MealMarks? marks;

    try {
      // A photo of food is read by the app's own plate reader first (better
      // at portions, and it gets no personal data). Kyno then answers about
      // the priced meal in words. Anything else on the photo, a menu or a
      // machine, goes to Kyno as it is.
      if (imageList.length == 1) {
        meal = await _readPlate(imageList.single, _pastDay);
        if (!mounted) return;
      } else if (imageList.isEmpty) {
        // "How many calories in 2 roti": the app knows how to price that, so
        // the answer never hangs on what the model makes of it.
        meal = await _priceNamed(foodToPrice(text), _pastDay);
        if (!mounted) return;
      }
      final plate = meal;
      if (plate != null) {
        marks = MealMarks.of(plate.result, remaining: remaining);
        _counting.value = true;
      }
      // Everything before this question. Photos stay in the thread as a note
      // (Kyno's reply already describes them); answers written on the phone
      // while the AI was down aren't the model's words, so they're left out.
      // Only the latest [maxHistoryMessages] go up, oldest first, so a long
      // chat never grows the request without bound.
      final thread = _messages
          .take(_messages.length - 1)
          .where((m) => !m.offline)
          .map((m) {
            final photos = m.imagesBytes?.length ?? 0;
            final note = photos == 0 ? '' : (photos == 1 ? '[sent a photo]' : '[sent $photos photos]');
            final content = [
              if (note.isNotEmpty) note,
              if (m.text.isNotEmpty) m.text,
              // So "make it 3 rotis" has something to refer to.
              if (m.meal case final meal?) meal.note,
            ].join(' ');
            return {
              'role': m.role == _Role.user ? 'user' : 'assistant',
              'content': content,
            };
          })
          .where((h) => (h['content'] as String).isNotEmpty)
          .toList();
      final history = recentHistory(thread);

      final dayPlan = widget.embedded ? WorkoutService.instance.planFor(DateTime.now()) : null;
      final stream = AiCoachService.instance.streamMessage(
        message:                plate == null ? text : plateMessage(plate.result, marks!, text, photo: imageList.isNotEmpty),
        imagesBytes:            plate == null ? imageList : const [],
        logCard:                plate == null,
        dateKey:                _dateKey,
        isGymDay:               widget.isGymDay ?? dayPlan?.isTraining,
        workoutType:            widget.workoutType ?? dayPlan?.name,
        targetCaloriesOverride: widget.targetCaloriesOverride,
        conversationHistory:    history,
        weightContext:          widget.weightContext,
        appContext:             plate != null ? brief?.aboutAMeal : brief?.json,
      );

      // What arrives, and what of it can be shown yet (see kyno_reply.dart):
      // the meal block stays hidden, and a sentence waits for the app's
      // numbers.
      var raw = '';
      Future<void>? pricing;
      var priced = false;
      void show({bool done = false}) {
        final parts = splitKynoReply(raw, done: done);
        if (parts.meal case final foods? when pricing == null && plate == null) {
          pricing = foods.estimate().then((r) {
            if (r.items.isEmpty) return;
            meal = KynoMealOffer.of(foods, r, photo: imageList.firstOrNull, day: _pastDay);
            marks = MealMarks.of(r, remaining: remaining);
          }).catchError((Object e) {
            debugPrint('[AI_COACH_SCREEN] pricing the meal failed: ${e.runtimeType}');
          }).then((_) {
            priced = true;
            if (mounted && (_loading || _isStreaming)) show();
          });
        }
        // Until the numbers are in, a sentence waits rather than losing them.
        var text = fillMealMarks(parts.text, marks, done: done && (pricing == null || priced));
        if (parts.meal != null && marks != null) text = alignTotals(text, parts.meal!, marks!, done: done);
        _counting.value = plate != null || parts.counting || (parts.meal != null && marks == null);
        if (!done && text.trim().isNotEmpty && !_isStreaming) {
          setState(() {
            _loading     = false;   // hide typing dots
            _isStreaming = true;    // show live bubble
          });
        }
        _streamingTextNotifier.value = text;
      }

      await for (final token in stream) {
        if (!mounted) return;
        raw += token;
        show();
        _onContent();
      }

      // Stream completed — commit to history
      if (!mounted) return;
      show(done: true);
      if (pricing != null) await pricing;
      if (!mounted) return;
      show(done: true);
      _counting.value = false;
      if (imageList.isEmpty && asksForIdeas(text)) meal = null;
      final finalResponseText = _streamingTextNotifier.value.trim().isEmpty && meal != null
          ? "Here's what I'd log."
          : _streamingTextNotifier.value;
      setState(() {
        _isStreaming = false;
        _loading     = false;
        if (finalResponseText.isNotEmpty) {
          final committed = _ChatMessage(
            role: _Role.assistant,
            text: finalResponseText,
            fuel: meal == null && wantsFood && plan != null && !plan.isEmpty ? plan : null,
            meal: meal,
          );
          // The live bubble already entered; the committed copy must not
          // replay the entrance. Its food card and options row are new, so
          // they reveal once.
          _entered.add(committed);
          _revealExtras.add(committed);
          _messages.add(committed);
        }
        _streamingTextNotifier.value = '';
      });
      _onContent(ease: true);

    } catch (e) {
      if (!mounted) return;
      debugPrint('[AI_COACH_SCREEN] Stream failed: $e');
      _counting.value = false;
      // The food was priced; only Kyno's words are missing. The numbers and
      // the button are what was asked for.
      if (meal != null) {
        final n = marks!;
        setState(() {
          _loading = false;
          _isStreaming = false;
          _messages.add(_ChatMessage(
            role: _Role.assistant,
            text: "That's about **${thousands(n.kcal)} kcal** and **${n.protein} g protein**."
                '${(n.kcalLeft ?? -1) >= 0 ? ' You\'d still have ${thousands(n.kcalLeft!)} kcal left today.' : ''}',
            meal: meal,
          ));
          _streamingTextNotifier.value = '';
        });
        _onContent(ease: true);
        return;
      }
      // No connection, or the AI service is down (5xx): answer from the
      // phone instead of a dead end.
      final serverDown = (_aiCoachStatusOf(e) ?? 0) >= 500;
      if ((_isOffline(e) || serverDown) && imageList.isEmpty && text.isNotEmpty) {
        final local = await _localAnswer(text, wantsFood ? plan : null, serverDown: serverDown);
        if (!mounted) return;
        setState(() {
          _loading = false;
          _isStreaming = false;
          _messages.add(local);
          _streamingTextNotifier.value = '';
        });
        _onContent(ease: true);
        return;
      }
      // Keep the question (and photos) so the user can retry without retyping.
      if (_controller.text.isEmpty && text.isNotEmpty) {
        _controller.value = TextEditingValue(
          text: text,
          selection: TextSelection.collapsed(offset: text.length),
        );
      }
      setState(() {
        _loading     = false;
        _isStreaming = false;
        if (_pendingImages.isEmpty) _pendingImages.addAll(imageList);
        _messages.add(_ChatMessage(
          role: _Role.assistant,
          text: '${_friendlyError(e)}\n\n'
              'Your question\'s back in the box, so just tap send.',
        ));
        _streamingTextNotifier.value = '';
      });
      _onContent(ease: true);
    }
  }

  /// The food named in a question, priced by the app; null when none is named
  /// or the app could only guess.
  static Future<KynoMealOffer?> _priceNamed(String? food, DateTime? day) async {
    if (food == null) return null;
    try {
      final r = await NutritionPipeline.instance.estimateMeal(food).timeout(const Duration(seconds: 20));
      return r.items.isEmpty || r.calories.mid <= 0 || r.fallbackReason != null
          ? null
          : KynoMealOffer(text: food, result: r, day: day);
    } catch (e) {
      debugPrint('[AI_COACH_SCREEN] food not priced: ${e.runtimeType}');
      return null;
    }
  }

  /// The meal on a photo, read and priced, or null when it shows no food the
  /// app can make out (Kyno then looks at the photo itself). Only the photo
  /// goes: the plate reader may be Google's free tier, and the privacy policy
  /// keeps what people write to Kyno away from it.
  static Future<KynoMealOffer?> _readPlate(Uint8List photo, DateTime? day) async {
    try {
      final foods = await MealPhotoService.instance.read(photo).timeout(const Duration(seconds: 30));
      final r = await foods.estimate();
      return r.items.isEmpty ? null : KynoMealOffer.of(foods, r, photo: photo, day: day);
    } catch (e) {
      debugPrint('[AI_COACH_SCREEN] plate not read: ${e is MealPhotoException ? e.kind.name : e.runtimeType}');
      return null;
    }
  }

  static final RegExp _sayLog = RegExp(
    r'^(?:(?:yes|yeah|yep|ok|okay|haan|sure)[,\s]*)?(?:please\s+)?(?:log|add)(?:\s+(?:it|this|that))?'
    r'(?:\s+(?:to|for|as|in)\s+(?:my\s+)?(breakfast|lunch|(?:evening\s+)?snacks?|dinner|late\s+night))?[.!\s]*$',
    caseSensitive: false,
  );

  /// "Log it", said to a meal still waiting on the page: done here, at once.
  bool _logOnSay(String text) {
    final said = _sayLog.firstMatch(text);
    if (said == null) return false;
    final offer = _messages.reversed.where((m) => m.role == _Role.assistant).firstOrNull?.meal;
    if (offer == null || offer.logged) return false;
    final to = switch (said[1]?.toLowerCase()) {
      'breakfast' => MealSection.breakfast,
      'lunch' => MealSection.lunch,
      'dinner' => MealSection.dinner,
      final s? when s.contains('snack') => MealSection.eveningSnack,
      final s? when s.contains('late') => MealSection.lateNight,
      _ => null,
    };
    KHaptics.commit();
    final entry = offer.log(to: to);
    setState(() {
      _loading = false;
      _messages.add(_ChatMessage(role: _Role.assistant, text: MealPhotoLogger.toastFor(entry)));
    });
    _onContent(ease: true);
    return true;
  }

  static bool _isOffline(Object e) {
    final raw = e.toString().toLowerCase();
    return raw.contains('socket') ||
        raw.contains('failed host lookup') ||
        raw.contains('clientexception') ||
        raw.contains('connection');
  }

  /// Kyno's on-device answer: the rule-based reader plus today's food plan.
  Future<_ChatMessage> _localAnswer(String text, FuelPlan? plan, {bool serverDown = false}) async {
    final buf = StringBuffer(serverDown
        ? "_Kyno's AI is unavailable right now, so this is from your logs on the phone._\n\n"
        : '_No connection, so this is from your logs on the phone._\n\n');
    // A food's numbers do not need the AI: the app has its own table.
    if (foodAskedAbout(text) case final food?) {
      try {
        final r = await NutritionPipeline.instance.estimateMeal(food);
        if (r.items.isNotEmpty && r.calories.mid > 0) {
          final guess = r.fallbackReason != null;
          return _ChatMessage(
            role: _Role.assistant,
            text: '${guess ? 'My rough guess' : 'From the food list on your phone'}: '
                '**${thousands(r.calories.mid)} kcal** and **${r.protein.mid.round()} g protein**.',
            meal: KynoMealOffer(text: food, result: r, day: _pastDay),
            offline: true,
          );
        }
      } catch (_) {/* the general answer below */}
    }
    try {
      final reply = await KynoAssistantService.instance.processQuery(text);
      buf.writeln(reply.text);
      for (final i in reply.structuredInsights ?? const <KynoInsightItem>[]) {
        buf.writeln('\n**${i.title}**  \n${i.detail}');
      }
    } catch (_) {
      buf.writeln(plan?.headline ?? "I can't read your logs right now.");
    }
    return _ChatMessage(role: _Role.assistant, text: buf.toString().trim(), fuel: plan, offline: true);
  }

  /// Logs a suggested food or combo: the meal screen opens with it typed in
  /// and estimates it, so the numbers are confirmed before anything is saved.
  Future<void> _logSuggestion(String text) async {
    KHaptics.select();
    final now = DateTime.now();
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => AddMealScreen(
          section: DayDetailScreen.getSectionForTimeAndDate(now, now),
          date: now,
          initialText: text,
        ),
      ),
    );
    if (mounted) _invalidateBrief();
  }

  void _newChat() {
    KHaptics.select();
    _showJump.value = false;
    setState(() {
      _messages.clear();
      _entered.clear();
      _revealExtras.clear();
      _greeting = true;
    });
    _greetTimer?.cancel();
    _greetTimer = Timer(const Duration(milliseconds: 1400), () {
      if (mounted) setState(() => _greeting = false);
    });
  }

  /// Calm, actionable copy for a failed reply. Never raw exception text.
  static String _friendlyError(Object e) => aiCoachFriendlyError(e);

  // ── Build ──────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    // On the tab: depend on TickerMode so coming back to Kyno rebuilds it
    // (the shell keeps the same widget instance), refreshing today's numbers.
    if (widget.embedded) TickerMode.valuesOf(context);
    final empty = _messages.isEmpty && !_isStreaming;
    final body = Column(
      children: [
        if (widget.embedded) _buildTabHeader(empty),
        Expanded(
          child: Stack(
            children: [
              // The first message cross-fades the empty state into the
              // thread (and New chat back); each has its own scroll view.
              Positioned.fill(
                child: AnimatedSwitcher(
                  duration: KMotion.of(context, KMotion.standard),
                  switchInCurve: KMotion.easeOut,
                  switchOutCurve: KMotion.accelerate,
                  layoutBuilder: (current, previous) => Stack(
                    fit: StackFit.expand,
                    children: [...previous, ?current],
                  ),
                  child: empty
                      ? KeyedSubtree(key: const ValueKey('kyno_empty'), child: _buildEmptyState())
                      : KeyedSubtree(key: const ValueKey('kyno_thread'), child: _buildMessageList()),
                ),
              ),
              PositionedDirectional(
                end: KSpacing.lg,
                bottom: KSpacing.sm,
                child: _JumpToLatest(visible: _showJump, onTap: _jumpToLatest),
              ),
            ],
          ),
        ),
        if (_pendingImages.isNotEmpty) _buildImagePreview(),
        _buildInputBar(),
      ],
    );
    if (widget.embedded) {
      return Scaffold(
        backgroundColor: Colors.transparent,
        resizeToAvoidBottomInset: false,
        body: SafeArea(bottom: false, child: body),
      );
    }
    return KPage(
      tone: KTone.kyno,
      resizeToAvoidBottomInset: true,
      appBar: _buildAppBar(empty),
      body: body,
    );
  }

  String get _status {
    if (_isStreaming) return 'Answering…';
    if (!_isToday) return 'Looking at ${_prettyDate(_dateKey)}';
    // Shorter beside Kyno's face and "New chat", so it stays on one line.
    return _messages.isEmpty ? 'Your coach for food, training and recovery' : 'Food, training and recovery';
  }

  /// The day this chat looks at, when it is not today: a meal logged from it
  /// belongs there.
  DateTime? get _pastDay => _isToday ? null : DateTime.tryParse(_dateKey);

  static String _prettyDate(String key) {
    final d = DateTime.tryParse(key);
    if (d == null) return key;
    const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    return '${d.day} ${months[d.month - 1]}';
  }

  Widget _buildTabHeader(bool empty) {
    // One Kyno on the screen at a time: on a blank chat it stands on the
    // page, and it takes this place once there is a conversation.
    return Padding(
      padding: const EdgeInsets.fromLTRB(KSpacing.lg, KSpacing.sm, KSpacing.sm, KSpacing.xs),
      child: Row(
        children: [
          KEaseSize(
            alignment: AlignmentDirectional.centerStart,
            child: empty
                ? const SizedBox(width: KSpacing.xs, height: 46)
                : Padding(
                    padding: const EdgeInsets.only(right: KSpacing.md),
                    child: KReveal(rise: 6, child: _kyno(46, x: (_) => 38)),
                  ),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('Kyno', style: KText.h2),
                AnimatedSwitcher(
                  duration: KMotion.of(context, KMotion.quick),
                  child: Text(
                    _status,
                    key: ValueKey(_status),
                    style: KText.caption.copyWith(color: KColor.textSecondary),
                  ),
                ),
              ],
            ),
          ),
          ValueListenableBuilder<List<String>>(
            valueListenable: KynoNotesService.instance.notes,
            builder: (context, notes, _) => IconButton(
              tooltip: notes.isEmpty ? 'What Kyno remembers' : 'What Kyno remembers, ${notes.length}',
              onPressed: () => showKynoNotesSheet(context),
              icon: Badge(
                isLabelVisible: notes.isNotEmpty,
                backgroundColor: KColor.ember,
                smallSize: 7,
                child: Icon(Icons.bookmark_border_rounded, color: KColor.textSecondary),
              ),
            ),
          ),
          if (_messages.isNotEmpty)
            IconButton(
              tooltip: 'New chat',
              onPressed: (_loading || _isStreaming) ? null : _newChat,
              icon: Icon(Icons.edit_note_rounded, color: KColor.textSecondary),
            ),
        ],
      ),
    );
  }

  /// One-tap coaching modes: each asks a fuller question than a chip could.
  static const _focusModes = <(String, IconData, String)>[
    ('Check-in', Icons.wb_twilight_rounded,
        "Give me today's check-in: where I stand on calories, protein and training, and the one thing to do next."),
    ('Week review', Icons.calendar_view_week_rounded,
        'Review my last 7 days against the 7 before: eating, protein, training volume, steps and weight. What improved, what slipped, and one change for next week.'),
    ('Meal idea', Icons.restaurant_rounded,
        'Suggest my next meal from foods I usually eat so I land close to my targets today. Exact quantities please.'),
    ('Training', Icons.fitness_center_rounded,
        'How is my training going? Which lifts are moving, which are stuck, and why, using my eating and sets per muscle.'),
    ('Body', Icons.monitor_weight_outlined,
        'Is my weight trend on pace for my goal? Use the smoothed trend, not single weigh-ins, and tell me if my calories need to change.'),
  ];

  Widget _buildFocusModes() {
    return SizedBox(
      // A full 48dp touch target, taller with the reader's text size.
      height: MediaQuery.textScalerOf(context).scale(48).clamp(48.0, 96.0),
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        itemCount: _focusModes.length,
        separatorBuilder: (_, _) => const SizedBox(width: KSpacing.sm),
        itemBuilder: (context, i) {
          final (label, icon, prompt) = _focusModes[i];
          return Pressable(
            onTap: () {
              kHapticSelect();
              _send(prompt);
            },
            borderRadius: KRadius.pill,
            semanticLabel: 'Ask Kyno: $label',
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 14),
              decoration: BoxDecoration(
                gradient: KShade.raised(KColor.card),
                borderRadius: KRadius.pill,
                border: Border.all(color: KColor.border),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(icon, size: 16, color: KColor.textPrimary),
                  const SizedBox(width: 6),
                  Text(label, style: KText.bodyMedium.copyWith(fontSize: 14, fontWeight: FontWeight.w600)),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  AppBar _buildAppBar(bool empty) {
    return AppBar(
      backgroundColor: Colors.transparent,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      scrolledUnderElevation: 0,
      titleSpacing: 0,
      leading: IconButton(
        icon: Icon(Icons.arrow_back_rounded, color: KColor.textPrimary),
        tooltip: 'Back',
        onPressed: () => Navigator.of(context).pop(),
      ),
      title: Row(
        children: [
          // The page below has Kyno on it until the first message.
          if (!empty) ...[
            _kyno(38, x: (_) => 74),
            const SizedBox(width: KSpacing.md),
          ],
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('Kyno', style: KText.h2),
                Text(
                  _status,
                  style: KText.caption.copyWith(color: KColor.textSecondary),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// Questions worth asking right now, from the user's own data.
  List<String> _suggestions(KynoBrief? brief) {
    final out = <String>[];
    final today = brief?.json['today'] as Map<String, dynamic>?;
    final remaining = today?['remaining'] as Map<String, dynamic>?;
    final proteinLeft = (remaining?['protein_g'] as num?) ?? 0;
    final kcalLeft = (remaining?['kcal'] as num?) ?? 0;
    if (proteinLeft > 10 || kcalLeft > 200) {
      out.add('What should I eat to hit my macros today?');
    }
    final training = brief?.json['training'] as Map<String, dynamic>?;
    final lifts = (training?['lifts'] as List?)?.cast<Map<String, dynamic>>() ?? const [];
    for (final l in lifts) {
      final trend = l['trend'];
      final name = (l['exercise'] as String?)?.toLowerCase();
      if (name == null) continue;
      if (trend == 'up') {
        out.add('Why is my $name going up?');
        break;
      }
      if (trend == 'down' || trend == 'flat') {
        out.add('Why is my $name stuck?');
        break;
      }
    }
    out.add('Is my diet slipping this week?');
    out.add("Plan tomorrow's food around my training");
    out.add('How is my recovery looking?');
    if (out.length < 5) out.add('Give me a cheaper high-protein swap for what I eat');
    return out.take(5).toList();
  }

  Widget _buildEmptyState() {
    var i = 0;
    final brief = _todayBrief;
    final name = ProfileService.instance.currentUserProfile?.name.trim();
    final first = (name == null || name.isEmpty) ? null : name.split(' ').first;
    final hour = DateTime.now().hour;
    final hello = hour < 12 ? 'Morning' : (hour < 17 ? 'Afternoon' : 'Evening');
    final insights = _isToday
        ? KynoCoachingInsightService.instance.getActiveInsights()
        : const <KynoCoachingInsight>[];
    return _emptyList(i, brief, first, hello, insights);
  }

  /// Kyno beside its greeting, standing on whatever comes next. The two share
  /// a row, so at any text size the words wrap beside it, never behind it.
  Widget _greetingStage(Widget Function(Widget child, {double rise}) reveal, String greeting) {
    final hello = reveal(
      Semantics(
        header: true,
        child: Text(greeting, style: KText.display.copyWith(fontSize: 32, height: 1.08)),
      ),
    );
    final intro = reveal(
      Text(
        _isToday
            ? "I've read your last two weeks: meals, lifts, steps and weight. Ask me anything, "
                "or start with one of these."
            : 'Ask about what you ate on ${_prettyDate(_dateKey)}.',
        style: KText.body.copyWith(color: KColor.textSecondary, fontSize: 15, height: 1.5),
      ),
    );
    final kyno = reveal(
      // Its feet sit just behind the card's top edge.
      Transform.translate(
        offset: const Offset(0, 5),
        child: _kyno(_stageKyno, x: (width) => width - KSpacing.p - _stageKyno / 2),
      ),
    );
    // Large text needs the full width for the paragraph, so only the
    // greeting shares Kyno's row.
    final large = MediaQuery.textScalerOf(context).scale(16) > 16 * 1.2;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Expanded(
              child: Padding(
                padding: EdgeInsets.only(bottom: large ? KSpacing.xs : KSpacing.xl),
                child: large
                    ? hello
                    : Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [hello, const SizedBox(height: KSpacing.sm), intro],
                      ),
              ),
            ),
            const SizedBox(width: KSpacing.sm),
            kyno,
          ],
        ),
        if (large) ...[
          const SizedBox(height: KSpacing.md),
          intro,
          const SizedBox(height: KSpacing.xl),
        ],
      ],
    );
  }

  static const _stageKyno = 112.0;

  Widget _emptyList(int i, KynoBrief? brief, String? first, String hello, List<KynoCoachingInsight> insights) {
    // One entrance, capped: steps 45 ms apart, no more than five, each a
    // 12 px rise over standard, so the cascade lands well inside half a second.
    Widget reveal(Widget child, {double rise = 12}) => KReveal(
          index: i++,
          maxIndex: 5,
          stagger: const Duration(milliseconds: 45),
          rise: rise,
          duration: KMotion.standard,
          curve: KMotion.easeOut,
          child: child,
        );

    return ListView(
      controller: _emptyScrollCtrl,
      padding: const EdgeInsets.fromLTRB(KSpacing.p, KSpacing.lg, KSpacing.p, KSpacing.xxl),
      children: [
        _greetingStage(reveal, first == null ? '$hello.' : '$hello, $first.'),
        if (brief != null) reveal(_TodayBand(brief: brief)),
        if (_isToday) ...[
          const SizedBox(height: KSpacing.lg),
          reveal(_buildFocusModes()),
        ],
        if (insights.isNotEmpty) ...[
          const SizedBox(height: KSpacing.lg),
          reveal(
            _CheckInCard(
              insight: insights.first,
              onAsk: () => _send('Tell me more about this: ${insights.first.title}'),
              onDismiss: () => setState(() {
                KynoCoachingInsightService.instance.dismissInsight(insights.first.id);
              }),
            ),
          ),
        ],
        const SizedBox(height: KSpacing.xl),
        reveal(
          Semantics(
            header: true,
            child: Text(
              'Try asking',
              style: KText.caption.copyWith(color: KColor.textMuted, fontWeight: FontWeight.w600),
            ),
          ),
        ),
        const SizedBox(height: KSpacing.xs),
        for (final s in _suggestions(brief))
          reveal(_QuickChip(label: s, onTap: () => _send(s)), rise: 8),
        Container(height: 1, color: _hairline()),
        const SizedBox(height: KSpacing.xl),
        // Image upload hint: a quiet note, not a card.
        reveal(
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: KIcon(Icons.add_photo_alternate_outlined, size: KIcons.md),
              ),
              const SizedBox(width: KSpacing.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Snap a menu or your plate', style: KText.bodyMedium.copyWith(fontWeight: FontWeight.w600)),
                    const SizedBox(height: 2),
                    Text(
                      'Swiggy and Zomato screenshots work too. Numbers from a photo are Kyno\'s estimate.',
                      style: KText.caption.copyWith(color: KColor.textMuted, height: 1.45),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildMessageList() {
    final hasTail = _loading || _isStreaming;
    // Lazily built; every row keyed by its message (the tail by its reply
    // number), so rows keep their element and entrance state as the
    // thread grows.
    return NotificationListener<ScrollNotification>(
      onNotification: _onScrollNotification,
      child: ListView.builder(
        controller: _scrollCtrl,
        padding: const EdgeInsets.fromLTRB(KSpacing.lg, KSpacing.sm, KSpacing.lg, KSpacing.lg),
        itemCount: _messages.length + (hasTail ? 1 : 0),
        itemBuilder: (_, i) {
          if (i == _messages.length) {
            // Typing dots, then the live streaming bubble — one entrance.
            return _Entrance(
              key: ValueKey('kyno_tail_$_tailSeq'),
              animate: _enteredTails.add(_tailSeq),
              child: _KynoTail(
                streaming: _isStreaming,
                textListenable: _streamingTextNotifier,
                counting: _counting,
                lookingAtPhoto: _messages.isNotEmpty &&
                    _messages.last.role == _Role.user &&
                    (_messages.last.imagesBytes?.isNotEmpty ?? false),
              ),
            );
          }
          final msg = _messages[i];
          return _Entrance(
            key: ObjectKey(msg),
            animate: _entered.add(msg),
            fromUser: msg.role == _Role.user,
            child: _ChatBubble(
              message: msg,
              role: msg.role,
              imagesBytes: msg.imagesBytes,
              onLog: _logSuggestion,
              prompt: msg.role == _Role.assistant ? _promptBefore(i) : null,
              // True only on the first build after the reply finished.
              revealExtras: _revealExtras.remove(msg),
            ),
          );
        },
      ),
    );
  }

  /// The user's question just before the reply at [index], for a report.
  String? _promptBefore(int index) {
    for (var j = index - 1; j >= 0; j--) {
      final m = _messages[j];
      if (m.role == _Role.user) return m.text;
    }
    return null;
  }

  Widget _buildImagePreview() {
    final dpr = MediaQuery.devicePixelRatioOf(context);
    return SizedBox(
      height: 92,
      child: ListView.builder(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(KSpacing.lg, KSpacing.md, KSpacing.lg, KSpacing.xs),
        itemCount: _pendingImages.length,
        itemBuilder: (context, index) {
          final bytes = _pendingImages[index];
          void remove() {
            KHaptics.select();
            setState(() {
              _pendingImages.removeAt(index);
            });
          }

          return Padding(
            padding: const EdgeInsets.only(right: KSpacing.sm),
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                Container(
                  decoration: BoxDecoration(
                    borderRadius: KRadius.md,
                    border: Border.all(color: _hairline()),
                  ),
                  child: ClipRRect(
                    borderRadius: KRadius.md,
                    child: Image.memory(
                      bytes,
                      width: 72,
                      height: 72,
                      cacheWidth: (72 * dpr).round(),
                      fit: BoxFit.cover,
                      semanticLabel: 'Attached photo ${index + 1}',
                    ),
                  ),
                ),
                // The 48dp target sits inside the photo (taps outside a
                // parent's bounds never land); only the disc is drawn
                // hanging off the corner.
                Positioned(
                  top: 0,
                  right: 0,
                  child: Semantics(
                    container: true,
                    button: true,
                    label: 'Remove photo ${index + 1}',
                    // excludeSemantics drops the detector's tap: re-expose it.
                    onTap: remove,
                    excludeSemantics: true,
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: remove,
                      child: SizedBox.square(
                        dimension: 48,
                        child: Align(
                          alignment: Alignment.topRight,
                          child: Transform.translate(
                            offset: const Offset(2, -2),
                            child: Container(
                              decoration: BoxDecoration(
                                gradient: KShade.convex(KColor.ink),
                                shape: BoxShape.circle,
                                border: Border.all(color: KColor.bg, width: 1.5),
                              ),
                              padding: const EdgeInsets.all(4),
                              child: Icon(
                                Icons.close_rounded,
                                color: KColor.onInk,
                                size: 13,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  /// "Using ChatGPT plan" chip, or the fallback notice, above the composer.
  Widget _buildPlanStrip() {
    final notice = _planNotice;
    final onPlan = notice == null &&
        (_planStatus?.isConnected ?? false) &&
        (_planStatus?.usesChatGptPlan ?? false);
    final Widget child;
    if (notice != null) {
      child = Padding(
        key: ValueKey('plan_notice_$notice'),
        padding: const EdgeInsets.only(bottom: KSpacing.sm),
        child: _PlanNotice(reason: notice, onManageUsage: _openManageUsage),
      );
    } else if (onPlan) {
      child = Padding(
        key: const ValueKey('plan_chip'),
        padding: const EdgeInsets.only(bottom: KSpacing.xs),
        child: _PlanChip(onManageUsage: _openManageUsage),
      );
    } else {
      child = const SizedBox(key: ValueKey('plan_none'), width: double.infinity, height: KSpacing.xs);
    }
    return AnimatedSize(
      duration: KMotion.of(context, KMotion.standard),
      curve: KMotion.emphasizedCurve,
      alignment: Alignment.bottomCenter,
      child: AnimatedSwitcher(
        duration: KMotion.of(context, KMotion.standard),
        switchInCurve: KMotion.decelerate,
        switchOutCurve: KMotion.accelerate,
        layoutBuilder: (current, previous) => Stack(
          alignment: Alignment.bottomCenter,
          children: [...previous, ?current],
        ),
        child: child,
      ),
    );
  }

  Widget _buildInputBar() {
    final disabled = _loading || _isStreaming;
    // On the tab, the padding already carries the floating dock and the
    // keyboard arrives as a view inset (the tab's Scaffold doesn't resize).
    final bottom = MediaQuery.paddingOf(context).bottom +
        (widget.embedded ? MediaQuery.viewInsetsOf(context).bottom : 0);
    return Padding(
      padding: EdgeInsets.fromLTRB(KSpacing.md, KSpacing.xs, KSpacing.md, bottom + KSpacing.sm),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _buildPlanStrip(),
          // Focus only redraws the border, not the screen.
          ValueListenableBuilder<bool>(
            valueListenable: _composerFocused,
            builder: (context, focused, glass) => AnimatedContainer(
              duration: KMotion.of(context, KMotion.quick),
              curve: KMotion.easeOut,
              decoration: BoxDecoration(
                borderRadius: KRadius.xl,
                border: Border.all(
                  color: focused
                      ? KColor.fg.withValues(alpha: KColor.isDark ? 0.32 : 0.38)
                      : Colors.transparent,
                  width: 1.2,
                ),
                boxShadow: KShadow.card,
              ),
              child: glass,
            ),
            child: KGlass(
              borderRadius: KRadius.xl,
              tint: KColor.surface.withValues(alpha: KColor.isDark ? 0.84 : 0.92),
              padding: const EdgeInsets.all(KSpacing.xs),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  AnimatedOpacity(
                    duration: KMotion.of(context, KMotion.quick),
                    opacity: disabled ? 0.4 : 1.0,
                    child: _IconBtn(
                      icon: Icons.add_photo_alternate_rounded,
                      color: _pendingImages.isNotEmpty ? KColor.textPrimary : KColor.textSecondary,
                      semanticLabel: 'Attach photo',
                      onTap: disabled ? () {} : _pickImage,
                    ),
                  ),
                  const SizedBox(width: KSpacing.xs),
                  Expanded(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxHeight: 120),
                      child: TextField(
                        key: _composerKey,
                        controller: _controller,
                        focusNode: _inputFocusNode,
                        enabled: !disabled,
                        autofocus: !widget.embedded,
                        cursorColor: KColor.ink,
                        style: KText.body.copyWith(
                          color: disabled ? KColor.textDisabled : KColor.textPrimary,
                          fontSize: 15,
                          height: 1.45,
                        ),
                        maxLines:   null,
                        minLines:   1,
                        textInputAction: TextInputAction.newline,
                        decoration: InputDecoration(
                          hintText:       'Ask Kyno anything',
                          hintStyle:      KText.body.copyWith(color: KColor.textMuted),
                          border:         InputBorder.none,
                          enabledBorder:  InputBorder.none,
                          focusedBorder:  InputBorder.none,
                          disabledBorder: InputBorder.none,
                          filled:         false,
                          contentPadding: const EdgeInsets.symmetric(horizontal: KSpacing.sm, vertical: 11),
                        ),
                        onSubmitted: (_) => _send(),
                      ),
                    ),
                  ),
                  const SizedBox(width: KSpacing.xs),
                  _SendBtn(
                    loading: disabled,
                    text: _controller,
                    hasImages: _pendingImages.isNotEmpty,
                    canSend: () => _canSend,
                    onTap: _send,
                  ),
                ],
              ),
            ),
          ),
          // Always there, never in the way: one quiet line under the box.
          const SizedBox(height: 6),
          Semantics(
            label: _kDisclaimer,
            excludeSemantics: true,
            child: Text(
              _kDisclaimer,
              textAlign: TextAlign.center,
              style: KText.caption.copyWith(color: KColor.textMuted, fontSize: 11.5, height: 1.3),
            ),
          ),
        ],
      ),
    );
  }
}

const _kDisclaimer = 'Kyno can be wrong. Not medical advice.';

// ─── _Entrance: a row arrives from its speaker, decided once at mount ────────
// The person's bubble slides 12 px in from its own side with a 6 px rise and
// a hair of scale (quick); Kyno's reply rises 6 px (standard). Both ease out.
// Reduced motion: it is simply there.

class _Entrance extends StatefulWidget {
  final Widget child;
  final bool animate;
  final bool fromUser;
  const _Entrance({
    super.key,
    required this.child,
    required this.animate,
    this.fromUser = false,
  });

  @override
  State<_Entrance> createState() => _EntranceState();
}

class _EntranceState extends State<_Entrance> {
  // Fixed at mount: later rebuilds (streaming tokens, focus changes) keep the
  // same tree shape and never replay the entrance.
  late final bool _animate = widget.animate;

  @override
  Widget build(BuildContext context) {
    if (!_animate) return widget.child;
    if (widget.fromUser) {
      // The bubble sits on the trailing side, so it comes in from there.
      final rtl = Directionality.of(context) == TextDirection.rtl;
      return KReveal(
        slideX: rtl ? -12 : 12,
        rise: 6,
        fromScale: 0.98,
        duration: KMotion.quick,
        curve: KMotion.easeOut,
        child: widget.child,
      );
    }
    return KReveal(
      rise: 6,
      duration: KMotion.standard,
      curve: KMotion.easeOut,
      child: widget.child,
    );
  }
}

// ─── Jump to latest ───────────────────────────────────────────────────────────
// A 48dp ink button above the composer, shown when Kyno's reply keeps coming
// while the reader is scrolled up. It fades in with an 8 px rise (quick),
// leaves at once, and a tap eases the thread to its newest line.

class _JumpToLatest extends StatelessWidget {
  const _JumpToLatest({required this.visible, required this.onTap});
  final ValueListenable<bool> visible;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: visible,
      builder: (context, show, _) {
        if (!show) return const SizedBox.shrink();
        return KReveal(
          rise: 8,
          duration: KMotion.quick,
          curve: KMotion.easeOut,
          child: Pressable(
            onTap: onTap,
            haptic: true,
            borderRadius: KRadius.pill,
            semanticLabel: 'Jump to latest',
            child: Container(
              width: 48,
              height: 48,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: KShade.convex(KColor.ink),
                boxShadow: KShadow.float,
              ),
              child: Icon(Icons.arrow_downward_rounded, size: 20, color: KColor.onInk),
            ),
          ),
        );
      },
    );
  }
}

// ─── Surfaces ─────────────────────────────────────────────────────────────────

/// Hairline that follows the active theme (white-on-black on Carbon, warm
/// border on Paper). A function, never cached.
Color _hairline() =>
    KColor.isDark ? KColor.fg.withValues(alpha: 0.08) : KColor.border;

const _kUserBubbleRadius = BorderRadius.only(
  topLeft:     Radius.circular(18),
  topRight:    Radius.circular(18),
  bottomLeft:  Radius.circular(18),
  bottomRight: Radius.circular(4),
);

void _copyToClipboard(BuildContext context, String textToCopy) {
  if (textToCopy.isEmpty) return;
  Clipboard.setData(ClipboardData(text: textToCopy));
  kHapticMedium();
  _showToast(KToaster.of(context), 'Copied.', success: true);
}

// ─── Reply actions: Copy / Report this reply ──────────────────────────────────
// Every Kyno reply can be reported in the app (Google Play generative AI
// policy). Long-press or the options button opens this sheet.

Future<void> _showReplyActions(BuildContext context, {required String text, String? prompt}) async {
  if (text.isEmpty) return;
  KHaptics.select();
  final action = await showKSheet<String>(
    context: context,
    builder: (sheet) => SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.only(bottom: KSpacing.md),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const KSheetHeader("Kyno's reply"),
            _SheetOption(
              icon: Icons.copy_rounded,
              label: 'Copy',
              onTap: () => Navigator.of(sheet).pop('copy'),
            ),
            _SheetOption(
              icon: Icons.flag_outlined,
              label: 'Report this reply',
              onTap: () => Navigator.of(sheet).pop('report'),
            ),
          ],
        ),
      ),
    ),
  );
  if (!context.mounted) return;
  if (action == 'copy') _copyToClipboard(context, text);
  if (action == 'report') {
    await showKSheet<void>(
      context: context,
      builder: (_) => _ReportReplySheet(message: text, prompt: prompt),
    );
  }
}

class _ReportReplySheet extends StatefulWidget {
  const _ReportReplySheet({required this.message, this.prompt});
  final String message;
  final String? prompt;

  @override
  State<_ReportReplySheet> createState() => _ReportReplySheetState();
}

class _ReportReplySheetState extends State<_ReportReplySheet> {
  final _note = TextEditingController();
  KynoReportReason? _reason;
  bool _sending = false;

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final reason = _reason;
    if (reason == null || _sending) return;
    final toaster = KToaster.of(context);
    final navigator = Navigator.of(context);
    setState(() => _sending = true);
    try {
      await KynoReportService.instance.report(
        reason: reason,
        message: widget.message,
        prompt: widget.prompt,
        note: _note.text,
      );
      AnalyticsService.instance.track('kyno_reply_reported', {'reason': reason.code});
      KHaptics.success();
      if (navigator.mounted) navigator.pop();
      _showToast(toaster, "Thanks. Kyno's team will review it.", success: true);
    } catch (e) {
      debugPrint('[AI_COACH_SCREEN] Report failed: $e');
      if (mounted) setState(() => _sending = false);
      final signedOut = e.toString().contains('not authenticated');
      _showToast(
        toaster,
        signedOut
            ? 'Sign in again to send a report.'
            : "Couldn't send the report. Check your connection and try again.",
        error: true,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final keyboard = MediaQuery.viewInsetsOf(context).bottom;
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.only(bottom: keyboard),
        child: SingleChildScrollView(
          padding: const EdgeInsets.only(bottom: KSpacing.lg),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const KSheetHeader(
                'Report this reply',
                subtitle: 'Tell us what went wrong. The reply and your question are sent with it.',
              ),
              const SizedBox(height: KSpacing.sm),
              for (final r in KynoReportReason.values)
                _ReasonRow(
                  label: r.label,
                  selected: _reason == r,
                  onTap: _sending
                      ? null
                      : () {
                          KHaptics.select();
                          setState(() => _reason = r);
                        },
                ),
              Padding(
                padding: const EdgeInsets.fromLTRB(KSpacing.p, KSpacing.md, KSpacing.p, 0),
                child: TextField(
                  controller: _note,
                  enabled: !_sending,
                  maxLength: KynoReportService.maxNoteLength,
                  minLines: 2,
                  maxLines: 4,
                  textCapitalization: TextCapitalization.sentences,
                  style: KText.body.copyWith(fontSize: 15, height: 1.4),
                  decoration: InputDecoration(
                    hintText: 'Add a note (optional)',
                    hintStyle: KText.body.copyWith(color: KColor.textMuted),
                    filled: true,
                    fillColor: KColor.card,
                    contentPadding: const EdgeInsets.all(KSpacing.md),
                    border: OutlineInputBorder(borderRadius: KRadius.md, borderSide: BorderSide(color: _hairline())),
                    enabledBorder: OutlineInputBorder(borderRadius: KRadius.md, borderSide: BorderSide(color: _hairline())),
                    focusedBorder: OutlineInputBorder(borderRadius: KRadius.md, borderSide: BorderSide(color: KColor.textSecondary)),
                    disabledBorder: OutlineInputBorder(borderRadius: KRadius.md, borderSide: BorderSide(color: _hairline())),
                  ),
                ),
              ),
              const SizedBox(height: KSpacing.sm),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: KSpacing.p),
                child: KButton(
                  label: 'Send report',
                  loading: _sending,
                  onTap: _reason == null ? null : _submit,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// One reason in the report sheet: a radio mark (shape, not colour, says
/// which is picked) and the label.
class _ReasonRow extends StatelessWidget {
  const _ReasonRow({required this.label, required this.selected, required this.onTap});
  final String label;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      container: true,
      inMutuallyExclusiveGroup: true,
      checked: selected,
      button: true,
      enabled: onTap != null,
      label: label,
      // excludeSemantics drops the InkWell's tap: the node carries it.
      onTap: onTap,
      excludeSemantics: true,
      child: InkWell(
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 52),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: KSpacing.p, vertical: KSpacing.sm),
            child: Row(
              children: [
                Icon(
                  selected ? Icons.radio_button_checked_rounded : Icons.radio_button_unchecked_rounded,
                  size: 22,
                  color: selected ? KColor.textPrimary : KColor.textMuted,
                ),
                const SizedBox(width: KSpacing.md),
                Expanded(child: Text(label, style: KText.bodyMedium)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// HTTP status of a failed coach reply. Reads an `int statusCode` when the
/// service throws a typed error, else the `ai-meal-coach <status>:` prefix
/// the service throws today.
int? _aiCoachStatusOf(Object e) {
  try {
    final code = (e as dynamic).statusCode;
    if (code is int) return code;
  } catch (_) {}
  final m = RegExp(r'ai-meal-coach (\d{3})').firstMatch(e.toString());
  return m == null ? null : int.tryParse(m.group(1)!);
}

/// Calm copy for a failed coach reply (429 rate limits, 413 too long or too
/// many photos, auth, network). Never raw exception text.
@visibleForTesting
String aiCoachFriendlyError(Object e) {
  final raw = e.toString().toLowerCase();
  final status = _aiCoachStatusOf(e);
  if (status == 429) {
    // The per-minute limit wins when the body names both windows.
    final daily = !raw.contains('minute') && raw.contains('day');
    return daily
        ? "You've reached today's limit with Kyno. It resets tomorrow."
        : "That's a lot of questions in a minute. Give it a moment, then send again.";
  }
  if (status == 413) {
    if (raw.contains('image') || raw.contains('photo')) {
      return "That's more photos than Kyno can take at once. Remove a few, or use smaller ones.";
    }
    return 'That message is too long for Kyno. Try a shorter one.';
  }
  if (raw.contains('not authenticated')) {
    return 'You\'re signed out. Sign in again to chat with Kyno.';
  }
  if (raw.contains('socket') ||
      raw.contains('clientexception') ||
      raw.contains('failed host lookup') ||
      raw.contains('connection')) {
    return 'Couldn\'t reach Kyno. Check your connection and try again.';
  }
  return 'That didn\'t go through. Try again in a moment.';
}

/// Most messages sent to the AI as context with each question.
const maxHistoryMessages = 20;

/// The latest [max] entries of [thread], in their original order.
@visibleForTesting
List<T> recentHistory<T>(List<T> thread, {int max = maxHistoryMessages}) =>
    thread.length <= max ? thread : thread.sublist(thread.length - max);

/// The screen's toasts: the shared KToast, a shorter stay for one-liners.
void _showToast(KToaster toaster, String message, {bool success = false, bool error = false}) {
  toaster.show(
    message,
    kind: success
        ? KToastKind.success
        : error
            ? KToastKind.error
            : KToastKind.info,
    duration: const Duration(seconds: 3),
  );
}

// ─── Chat bubble ──────────────────────────────────────────────────────────────

class _ChatBubble extends StatelessWidget {
  final _ChatMessage? message;
  final _Role role;
  final List<Uint8List>? imagesBytes;
  final ValueChanged<String>? onLog;

  /// The user's question this reply answers, sent along with a report.
  final String? prompt;

  /// The reply just finished streaming: its food card and options row
  /// reveal once (6 px rise) instead of popping in. Read at mount only.
  final bool revealExtras;

  const _ChatBubble({
    this.message,
    required this.role,
    this.imagesBytes,
    this.onLog,
    this.prompt,
    this.revealExtras = false,
  });

  @override
  Widget build(BuildContext context) {
    final isUser = role == _Role.user;
    final text = message?.text ?? '';

    if (isUser) {
      final images = imagesBytes;
      final dpr = MediaQuery.devicePixelRatioOf(context);
      return Padding(
        padding: const EdgeInsets.only(left: 48, top: 4, bottom: 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            if (images != null && images.isNotEmpty)
              Padding(
                padding: EdgeInsets.only(bottom: text.isEmpty ? 0 : 6),
                child: Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  alignment: WrapAlignment.end,
                  children: [
                    for (final bytes in images)
                      ClipRRect(
                        borderRadius: KRadius.md,
                        child: Image.memory(
                          bytes,
                          width: images.length == 1 ? 180 : 120,
                          height: images.length == 1 ? 180 : 120,
                          cacheWidth: ((images.length == 1 ? 180 : 120) * dpr).round(),
                          fit: BoxFit.cover,
                          semanticLabel: 'Photo you sent',
                        ),
                      ),
                  ],
                ),
              ),
            if (text.isNotEmpty || images == null || images.isEmpty)
              GestureDetector(
                // Long-press copies the message text to clipboard
                onLongPress: () => _copyToClipboard(context, text),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: KSpacing.lg, vertical: KSpacing.md),
                  decoration: BoxDecoration(
                    borderRadius: _kUserBubbleRadius,
                    color: KColor.ink,
                  ),
                  child: Text(
                    text,
                    style: KText.bodyMedium.copyWith(color: KColor.onInk, fontSize: 15, height: 1.45),
                  ),
                ),
              ),
          ],
        ),
      );
    }

    // Kyno writes on the page: a byline, then the answer as prose. The
    // options button below a reply takes up most of the gap after it.
    return Padding(
      padding: EdgeInsets.only(right: KSpacing.xs, top: 8, bottom: text.isEmpty ? KSpacing.xl : KSpacing.xs),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const KynoByline(),
          const SizedBox(height: KSpacing.sm),
          GestureDetector(
            // Long-press opens Copy / Report this reply
            onLongPress: () => _showReplyActions(context, text: text, prompt: prompt),
            child: _MarkdownText(text),
          ),
          // Always wrapped (enabled or not) so the tree keeps its shape and a
          // rebuild never cuts the reveal short.
          KReveal(
            enabled: revealExtras,
            rise: 6,
            duration: KMotion.standard,
            curve: KMotion.easeOut,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (message?.meal case final meal?) KynoLogCard(offer: meal),
                if (message?.fuel != null && onLog != null)
                  _FuelPlanCard(plan: message!.fuel!, onLog: onLog!),
                // The same actions, findable without knowing about long-press.
                if (text.isNotEmpty)
                  Transform.translate(
                    // Line the dots up with the text, not the 48 dp target's edge.
                    offset: const Offset(-15, 0),
                    child: IconButton(
                      tooltip: 'Reply options',
                      visualDensity: VisualDensity.compact,
                      style: IconButton.styleFrom(
                        minimumSize: const Size(48, 48),
                        padding: EdgeInsets.zero,
                      ),
                      onPressed: () => _showReplyActions(context, text: text, prompt: prompt),
                      icon: Icon(Icons.more_horiz_rounded, size: 18, color: KColor.textMuted),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Three dots breathing in turn (opacity only, no bounce) and one truthful
/// line about what Kyno is doing.
class _Waiting extends StatelessWidget {
  const _Waiting(this.line);
  final String line;

  @override
  Widget build(BuildContext context) => Semantics(
        label: line,
        liveRegion: true,
        excludeSemantics: true,
        child: Row(
          children: [
            KTypingDots(color: KColor.textSecondary),
            const SizedBox(width: KSpacing.md),
            Flexible(
              child: Text(line, style: KText.body.copyWith(color: KColor.textSecondary, fontSize: 15)),
            ),
          ],
        ),
      );
}

// ─── Kyno tail: typing dots → live streaming bubble ──────────────────────────

class _KynoTail extends StatelessWidget {
  final bool streaming;
  final ValueListenable<String> textListenable;
  final ValueListenable<bool> counting;
  final bool lookingAtPhoto;
  const _KynoTail({
    required this.streaming,
    required this.textListenable,
    required this.counting,
    this.lookingAtPhoto = false,
  });

  @override
  Widget build(BuildContext context) {
    // One truthful line while waiting: what Kyno is actually doing.
    // Naming the foods is done by then; their numbers are being added up.
    const addingLine = 'Adding it up…';
    final waiting = lookingAtPhoto ? 'Looking at your photo…' : 'Reading your logs…';
    return Padding(
      // The bottom holds room for the options row the finished reply gets
      // (4 + 48 dp), so the gap below doesn't jump when the reply lands.
      padding: const EdgeInsets.only(right: KSpacing.xs, top: 8, bottom: KSpacing.xs + 48),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const KynoByline(),
          const SizedBox(height: KSpacing.sm),
          GestureDetector(
              // Long-press copies the message text to clipboard
              onLongPress: () => _copyToClipboard(context, textListenable.value),
              child: SizedBox(
                width: double.infinity,
                child: AnimatedSize(
                  duration: KMotion.of(context, KMotion.quick),
                  curve: KMotion.emphasizedCurve,
                  alignment: AlignmentDirectional.topStart,
                  child: AnimatedSwitcher(
                    duration: KMotion.of(context, KMotion.quick),
                    switchInCurve: KMotion.decelerate,
                    switchOutCurve: KMotion.accelerate,
                    layoutBuilder: (current, previous) => Stack(
                      alignment: AlignmentDirectional.topStart,
                      children: [...previous, ?current],
                    ),
                    child: streaming
                        ? ValueListenableBuilder<String>(
                            key: const ValueKey('streaming'),
                            valueListenable: textListenable,
                            builder: (context, val, _) => _StreamingMarkdown(text: val),
                          )
                        : Padding(
                            key: const ValueKey('typing'),
                            padding: const EdgeInsets.symmetric(vertical: 2),
                            child: ValueListenableBuilder<bool>(
                              valueListenable: counting,
                              builder: (context, adding, _) => _Waiting(adding ? addingLine : waiting),
                            ),
                          ),
                  ),
                ),
              ),
          ),
        ],
      ),
    );
  }
}

// ─── Markdown renderer ────────────────────────────────────────────────────────
// Geist throughout, comfortable list rhythm, quiet monochrome bullets, inline
// code on a neutral fg-tinted pill with tabular figures. Every colour is read
// from the active palette, so it reads on Carbon and on Paper alike.
//
// The sheet is built once per theme and shared: every bubble gets the same
// instance, so a rebuild never builds or deep-compares ~50 styles per reply.

MarkdownStyleSheet? _markdownSheetCache;
Object? _markdownSheetKey;

MarkdownStyleSheet _markdownSheet() {
  final key = (KColor.isDark, KColor.textPrimary, KColor.card, KColor.fg);
  final cached = _markdownSheetCache;
  if (cached != null && key == _markdownSheetKey) return cached;
  _markdownSheetKey = key;
  return _markdownSheetCache = _buildMarkdownSheet();
}

MarkdownStyleSheet _buildMarkdownSheet() {
  final p = KText.body.copyWith(fontSize: 15, height: 1.58);
  final codeFill = Color.alphaBlend(
    KColor.fg.withValues(alpha: KColor.isDark ? 0.09 : 0.06),
    KColor.card,
  );
  return MarkdownStyleSheet(
    p: p,
    pPadding: EdgeInsets.zero,
    a: p.copyWith(
      color: KColor.textPrimary,
      decoration: TextDecoration.underline,
      decorationColor: KColor.textMuted,
    ),
    strong: p.copyWith(fontWeight: FontWeight.w700, color: KColor.textPrimary),
    em: p.copyWith(fontStyle: FontStyle.italic),
    del: p.copyWith(decoration: TextDecoration.lineThrough, color: KColor.textMuted),
    code: KText.numSmall.copyWith(
      color: KColor.textPrimary,
      fontSize: 13.5,
      fontWeight: FontWeight.w600,
      height: 1.5,
      backgroundColor: codeFill,
    ),
    codeblockPadding: const EdgeInsets.all(KSpacing.md),
    codeblockDecoration: BoxDecoration(
      color: codeFill,
      borderRadius: KRadius.sm,
      border: Border.all(color: _hairline()),
    ),
    h1: KText.h1.copyWith(fontSize: 20),
    h1Padding: const EdgeInsets.only(top: 6, bottom: 2),
    h2: KText.h2.copyWith(fontSize: 17.5),
    h2Padding: const EdgeInsets.only(top: 6, bottom: 2),
    h3: KText.h2.copyWith(fontSize: 15.5, fontWeight: FontWeight.w600),
    h3Padding: const EdgeInsets.only(top: 4),
    h4: KText.h3,
    h5: KText.h3.copyWith(fontSize: 14),
    h6: KText.caption.copyWith(color: KColor.textSecondary, fontWeight: FontWeight.w600),
    blockSpacing: 10,
    listIndent: 22,
    listBullet: p.copyWith(color: KColor.textMuted, fontWeight: FontWeight.w700),
    listBulletPadding: const EdgeInsets.only(right: 6),
    blockquote: p.copyWith(color: KColor.textSecondary, fontStyle: FontStyle.italic),
    blockquotePadding: const EdgeInsets.fromLTRB(KSpacing.md, KSpacing.sm, KSpacing.sm, KSpacing.sm),
    blockquoteDecoration: BoxDecoration(
      color: KColor.fg.withValues(alpha: KColor.isDark ? 0.04 : 0.035),
      border: Border(
        left: BorderSide(color: KColor.fg.withValues(alpha: KColor.isDark ? 0.3 : 0.25), width: 2),
      ),
    ),
    tableColumnWidth: const IntrinsicColumnWidth(),
    tableHead: KText.caption.copyWith(color: KColor.textPrimary, fontWeight: FontWeight.w700),
    tableBody: KText.caption.copyWith(fontWeight: FontWeight.w400),
    tableBorder: TableBorder.all(color: _hairline(), width: 1),
    tableCellsPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: KSpacing.sm),
    horizontalRuleDecoration: BoxDecoration(
      border: Border(top: BorderSide(color: _hairline())),
    ),
  );
}

Widget _noImage(Uri uri, String? title, String? alt) => const SizedBox.shrink();

class _MarkdownText extends StatelessWidget {
  final String text;
  const _MarkdownText(this.text);

  @override
  Widget build(BuildContext context) {
    return MarkdownBody(
      data: phoneTables(tightBold(commaThousands(noEmDash(text)))),
      styleSheet: _markdownSheet(),
      // Never fetch images from model output: a planted instruction (e.g. in
      // a crowd-sourced product name) could put the user's data in an image
      // URL and leak it with zero taps. Links stay inert too (no onTapLink).
      imageBuilder: _noImage,
    );
  }
}


// ─── Quick chip ───────────────────────────────────────────────────────────────

class _QuickChip extends StatelessWidget {
  final String       label;
  final VoidCallback onTap;
  const _QuickChip({required this.label, required this.onTap});

  @override
  Widget build(BuildContext context) {
    // A ruled row: the question in full, an arrow that says "ask this".
    return Pressable(
      onTap: () { kHapticSelect(); onTap(); },
      borderRadius: KRadius.sm,
      scale: 0.98,
      semanticLabel: label,
      child: Container(
        constraints: const BoxConstraints(minHeight: 52),
        padding: const EdgeInsets.symmetric(vertical: 12),
        decoration: BoxDecoration(
          border: Border(top: BorderSide(color: _hairline())),
        ),
        child: Row(
          children: [
            Expanded(
              child: Text(
                label,
                style: KText.bodyMedium.copyWith(fontSize: 15.5, height: 1.35),
              ),
            ),
            const SizedBox(width: KSpacing.md),
            KIcon(Icons.arrow_forward_rounded, size: KIcons.sm, color: KColor.textMuted),
          ],
        ),
      ),
    );
  }
}

// ─── Sheet option ─────────────────────────────────────────────────────────────

class _SheetOption extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  const _SheetOption({required this.icon, required this.label, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return ListTile(
      minTileHeight: 56,
      contentPadding: const EdgeInsets.symmetric(horizontal: KSpacing.p),
      leading: Container(
        width: 40, height: 40,
        decoration: BoxDecoration(
          gradient: KShade.raised(KColor.cardHigh),
          borderRadius: KRadius.sm,
          border: Border.all(color: _hairline()),
        ),
        child: Icon(icon, color: KColor.textPrimary, size: 20),
      ),
      title: Text(label, style: KText.bodyMedium),
      onTap: onTap,
    );
  }
}

// ─── Icon button ──────────────────────────────────────────────────────────────

class _IconBtn extends StatelessWidget {
  final IconData     icon;
  final Color        color;
  final String       semanticLabel;
  final VoidCallback onTap;
  const _IconBtn({
    required this.icon,
    required this.color,
    required this.semanticLabel,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Pressable(
      onTap: onTap,
      borderRadius: KRadius.pill,
      scale: 0.96,
      semanticLabel: semanticLabel,
      child: Container(
        width: 48, height: 48,
        decoration: BoxDecoration(
          gradient: KShade.raised(KColor.cardHigh),
          shape: BoxShape.circle,
        ),
        child: Icon(icon, color: color, size: 21),
      ),
    );
  }
}

// ─── Send button ──────────────────────────────────────────────────────────────
// The app-wide press (0.96 squash, spring release) and one commit haptic on a
// real send. No pop: sending is routine, not a celebration.

class _SendBtn extends StatelessWidget {
  final bool         loading;
  final ValueListenable<TextEditingValue> text;
  final bool         hasImages;
  final bool Function() canSend;
  final VoidCallback onTap;
  const _SendBtn({
    required this.loading,
    required this.text,
    required this.hasImages,
    required this.canSend,
    required this.onTap,
  });

  void _handleTap() {
    if (canSend()) KHaptics.commit();
    onTap();
  }

  @override
  Widget build(BuildContext context) {
    return Pressable(
      onTap: loading ? null : _handleTap,
      borderRadius: KRadius.pill,
      scale: 0.96,
      semanticLabel: loading ? 'Kyno is replying' : 'Send message',
      child: ValueListenableBuilder<TextEditingValue>(
        valueListenable: text,
        builder: (context, value, _) {
          final ready = !loading &&
              (value.text.trim().isNotEmpty || hasImages);
          // Disabled to enabled as one morph: fill, arrow colour and a
          // small settle of the arrow move on the same eased value.
          // Keystrokes that keep the same state don't restart it.
          final idleArrow = KColor.textMuted.withValues(alpha: loading ? 0.5 : 1);
          return TweenAnimationBuilder<double>(
            tween: Tween(end: ready ? 1.0 : 0.0),
            duration: KMotion.of(context, KMotion.quick),
            curve: KMotion.easeOut,
            builder: (context, t, _) => DecoratedBox(
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                // Convex and lifted only as it turns ready; idle stays flat.
                gradient: KShade.convex(Color.lerp(KColor.cardHigh, KColor.ink, t)!, strength: t),
                boxShadow: BoxShadow.lerpList(const [], KShadow.lifted, t),
              ),
              child: SizedBox.square(
                dimension: 48,
                child: Center(
                  child: Transform.scale(
                    scale: 0.88 + 0.12 * t,
                    child: Icon(
                      Icons.arrow_upward_rounded,
                      color: Color.lerp(idleArrow, KColor.onInk, t),
                      size: 20,
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

// ─── Streaming markdown ───────────────────────────────────────────────────────
// The reply as it streams. Blocks that can no longer change are parsed once
// and their widgets reused as-is; only the block still being written is
// parsed again per token. Laid out exactly like one MarkdownBody (the same
// gap between top-level blocks), so nothing moves when the finished reply
// replaces it. No cursor: the growing text and "Answering…" show progress.

class _StreamingMarkdown extends StatefulWidget {
  final String text;
  const _StreamingMarkdown({required this.text});

  @override
  State<_StreamingMarkdown> createState() => _StreamingMarkdownState();
}

class _StreamingMarkdownState extends State<_StreamingMarkdown> {
  /// Finished blocks, built once.
  final List<Widget> _done = [];

  /// Where the finished blocks end in the text.
  int _doneEnd = 0;
  String _seen = '';

  @override
  void initState() {
    super.initState();
    _advance(widget.text);
  }

  @override
  void didUpdateWidget(covariant _StreamingMarkdown old) {
    super.didUpdateWidget(old);
    if (old.text != widget.text) _advance(widget.text);
  }

  void _advance(String text) {
    if (!text.startsWith(_seen)) {
      // Not a continuation (a new reply): start over.
      _done.clear();
      _doneEnd = 0;
    }
    _seen = text;
    final split = splitFinishedMarkdown(text, from: _doneEnd);
    for (final block in split.blocks) {
      _done.add(_MarkdownText(block));
    }
    _doneEnd = split.end;
  }

  @override
  Widget build(BuildContext context) {
    final tail = widget.text.substring(_doneEnd);
    final gap = _markdownSheet().blockSpacing ?? 8;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 0; i < _done.length; i++) ...[
          if (i > 0) SizedBox(height: gap),
          _done[i],
        ],
        if (tail.trim().isNotEmpty) ...[
          if (_done.isNotEmpty) SizedBox(height: gap),
          SettlingText(key: const ValueKey('tail'), child: _MarkdownText(tail)),
        ],
      ],
    );
  }
}

final RegExp _mdFence = RegExp(r'^\s{0,3}(```|~~~)');
final RegExp _mdListItem = RegExp(r'^\s{0,3}([-*+]|\d{1,9}[.)])(\s|$)');

/// Splits streamed markdown into blocks that can no longer change, and
/// where the block still being written starts ([end]). A block is finished
/// once a blank line follows it outside a code fence and the next block has
/// begun. A list stays whole while the next block could still be one of its
/// items. Scanning starts at [from], the [end] of an earlier call (or 0);
/// a line counts only once its newline has arrived.
@visibleForTesting
({List<String> blocks, int end}) splitFinishedMarkdown(String text, {int from = 0}) {
  final blocks = <String>[];
  var blockStart = from;
  var blockEnd = -1; // set when a blank line closes the current block
  var hasContent = false;
  var inFence = false;
  var lineStart = from;
  while (true) {
    final nl = text.indexOf('\n', lineStart);
    if (nl == -1) break;
    final line = text.substring(lineStart, nl);
    if (_mdFence.hasMatch(line)) inFence = !inFence;
    final blank = line.trim().isEmpty;
    if (blank && !inFence) {
      if (hasContent && blockEnd == -1) blockEnd = lineStart;
    } else {
      if (blockEnd != -1) {
        // The next block begins here.
        final prev = text.substring(blockStart, blockEnd).trimRight();
        final joinsList = _mdListItem.hasMatch(line) || line.startsWith(' ') || line.startsWith('\t');
        if (!(joinsList && prev.split('\n').any(_mdListItem.hasMatch))) {
          blocks.add(prev);
          blockStart = lineStart;
        }
        blockEnd = -1;
      }
      hasContent = true;
    }
    lineStart = nl + 1;
  }
  return (blocks: blocks, end: blockStart);
}

// ─── ChatGPT plan status ──────────────────────────────────────────────────────
// Quiet, monochrome: a small chip while the user's ChatGPT plan answers, and a
// calm one-line notice (Manage usage as the action) when the server fell back
// to the standard model. Colour isn't the signal: icon + words carry it.

String _planNoticeText(String reason) => switch (reason) {
      'usage_limit' =>
        'Your ChatGPT limit\'s tapped out, so Kyno\'s using the standard model for now.',
      'not_eligible' =>
        'Your ChatGPT plan can\'t be used here, so Kyno\'s using the standard model.',
      'plan_unavailable' =>
        'ChatGPT\'s busy right now, so Kyno\'s using the standard model for now.',
      'expired' || 'token_expired' || 'refresh_failed' =>
        'Your ChatGPT sign-in expired, so Kyno\'s using the standard model for now.',
      _ => 'Couldn\'t reach your ChatGPT plan, so Kyno\'s using the standard model for now.',
    };

IconData _planNoticeIcon(String reason) => switch (reason) {
      'usage_limit' => Icons.hourglass_bottom_rounded,
      'not_eligible' => Icons.block_rounded,
      'expired' || 'token_expired' || 'refresh_failed' => Icons.lock_clock_rounded,
      _ => Icons.info_outline_rounded,
    };

class _ManageUsageLink extends StatelessWidget {
  const _ManageUsageLink({required this.onTap});
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return TextButton(
      onPressed: () {
        KHaptics.select();
        onTap();
      },
      style: TextButton.styleFrom(
        minimumSize: const Size(48, 48),
        padding: const EdgeInsets.symmetric(horizontal: KSpacing.sm),
        foregroundColor: KColor.textPrimary,
      ),
      child: Semantics(
        link: true,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              'Manage usage',
              style: KText.caption.copyWith(
                color: KColor.textPrimary,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(width: 3),
            Icon(Icons.north_east_rounded, size: 13, color: KColor.textPrimary),
          ],
        ),
      ),
    );
  }
}

class _PlanChip extends StatelessWidget {
  const _PlanChip({required this.onManageUsage});
  final VoidCallback onManageUsage;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        const SizedBox(width: KSpacing.sm),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          decoration: BoxDecoration(
            color: KColor.fg.withValues(alpha: KColor.isDark ? 0.06 : 0.045),
            borderRadius: KRadius.pill,
            border: Border.all(color: _hairline()),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.link_rounded, size: 13, color: KColor.textSecondary),
              const SizedBox(width: 5),
              Text(
                'Using ChatGPT plan',
                style: KText.caption.copyWith(
                  color: KColor.textSecondary,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
        const Spacer(),
        _ManageUsageLink(onTap: onManageUsage),
      ],
    );
  }
}

class _PlanNotice extends StatelessWidget {
  const _PlanNotice({required this.reason, required this.onManageUsage});
  final String reason;
  final VoidCallback onManageUsage;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      liveRegion: true,
      container: true,
      child: Container(
        padding: const EdgeInsets.fromLTRB(KSpacing.md, KSpacing.xs, KSpacing.xs, KSpacing.xs),
        decoration: BoxDecoration(
          gradient: KShade.raised(KColor.card),
          borderRadius: KRadius.md,
          border: Border.all(color: _hairline()),
          boxShadow: KShadow.card,
        ),
        child: Row(
          children: [
            Icon(_planNoticeIcon(reason), size: 16, color: KColor.textSecondary),
            const SizedBox(width: KSpacing.sm),
            Expanded(
              child: Text(
                _planNoticeText(reason),
                style: KText.caption.copyWith(color: KColor.textPrimary, height: 1.35),
              ),
            ),
            const SizedBox(width: KSpacing.xs),
            _ManageUsageLink(onTap: onManageUsage),
          ],
        ),
      ),
    );
  }
}

// ─── Today band ───────────────────────────────────────────────────────────────
// What Kyno is reading from, set as a ruled band: the day type, calories and
// protein left. Colour only on the numbers it describes.

class _TodayBand extends StatelessWidget {
  const _TodayBand({required this.brief});
  final KynoBrief brief;

  @override
  Widget build(BuildContext context) {
    final today = brief.json['today'] as Map<String, dynamic>?;
    if (today == null) return const SizedBox.shrink();
    final remaining = today['remaining'] as Map<String, dynamic>;
    final target = today['target'] as Map<String, dynamic>;
    final kcalLeft = (remaining['kcal'] as num).round();
    final proLeft = (remaining['protein_g'] as num).round();
    final dayType = today['day_type'] as String? ?? '';
    final isRest = dayType.toLowerCase().startsWith('rest');

    Widget stat(String value, String label, Color dot) => Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(value, style: KText.numMedium.copyWith(fontSize: 24, height: 1.1, color: KHeroInk.primary)),
              const SizedBox(height: 4),
              Row(
                children: [
                  KDot(color: dot, size: 7),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      label,
                      style: KText.caption.copyWith(color: KHeroInk.muted),
                    ),
                  ),
                ],
              ),
            ],
          ),
        );

    // Kyno's lead card: flat surface, calories in the accent, protein in ink.
    return KHeroSurface(
      tone: KTone.kyno,
      radius: KRadius.lg,
      padding: const EdgeInsets.fromLTRB(KSpacing.lg, KSpacing.md, KSpacing.lg, KSpacing.lg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(isRest ? Icons.bedtime_outlined : Icons.fitness_center_rounded, size: 14, color: KColor.textSecondary),
              const SizedBox(width: 6),
              Text(
                isRest ? 'Today, rest day' : 'Today, $dayType',
                style: KText.caption.copyWith(color: KHeroInk.secondary, fontWeight: FontWeight.w600),
              ),
            ],
          ),
          const SizedBox(height: KSpacing.md),
          Row(
            children: [
              stat(
                kcalLeft >= 0 ? thousands(kcalLeft) : '+${thousands(-kcalLeft)}',
                kcalLeft >= 0 ? 'kcal left of ${thousands((target['kcal'] as num).round())}' : 'kcal over',
                KRingColors.calories.first,
              ),
              const SizedBox(width: KSpacing.md),
              stat('$proLeft g', 'protein left', KRingColors.protein.first),
            ],
          ),
        ],
      ),
    );
  }
}

// ─── Check-in card ────────────────────────────────────────────────────────────

class _CheckInCard extends StatelessWidget {
  const _CheckInCard({required this.insight, required this.onAsk, required this.onDismiss});
  final KynoCoachingInsight insight;
  final VoidCallback onAsk;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final (color, icon) = switch (insight.severity) {
      KynoInsightSeverity.needsAttention => (KColor.ember, Icons.error_outline_rounded),
      KynoInsightSeverity.coaching => (KColor.textSecondary, Icons.lightbulb_outline_rounded),
      KynoInsightSeverity.progress => (KColor.ink, Icons.trending_up_rounded),
      KynoInsightSeverity.resolved => (KColor.ink, Icons.check_circle_outline_rounded),
    };
    return Container(
      decoration: BoxDecoration(
        gradient: KShade.raised(Color.alphaBlend(color.withValues(alpha: KColor.isDark ? 0.07 : 0.05), KColor.card)),
        borderRadius: KRadius.lg,
        border: Border.all(color: color.withValues(alpha: 0.28)),
      ),
      padding: const EdgeInsets.fromLTRB(KSpacing.lg, KSpacing.xs, KSpacing.xs, KSpacing.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, color: color, size: KIcons.sm),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  'Kyno noticed',
                  style: KText.caption.copyWith(color: color, fontWeight: FontWeight.w600),
                ),
              ),
              IconButton(
                tooltip: 'Dismiss',
                onPressed: () {
                  KHaptics.select();
                  onDismiss();
                },
                icon: Icon(Icons.close_rounded, size: 18, color: KColor.textMuted),
              ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.only(right: KSpacing.md),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(insight.title, style: KText.h3.copyWith(fontSize: 17, height: 1.25)),
                const SizedBox(height: 6),
                Text(
                  plainInsightEvidence(title: insight.title, evidence: insight.evidence),
                  style: KText.body.copyWith(color: KColor.textSecondary, fontSize: 14, height: 1.5),
                ),
                const SizedBox(height: KSpacing.sm),
                KTextAction('Ask Kyno why', onTap: onAsk),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

// ─── Food plan card ───────────────────────────────────────────────────────────
// Under a "what should I eat" answer: ready-made combos and single foods, each
// one tap from the meal screen (which estimates before anything is saved).

class _FuelPlanCard extends StatelessWidget {
  const _FuelPlanCard({required this.plan, required this.onLog});
  final FuelPlan plan;
  final ValueChanged<String> onLog;

  @override
  Widget build(BuildContext context) {
    Widget row({
      required String title,
      required String meta,
      required String logText,
      bool fromLog = false,
    }) {
      return Pressable(
        onTap: () => onLog(logText),
        borderRadius: KRadius.md,
        scale: 0.98,
        semanticLabel: 'Log $title',
        child: Container(
          constraints: const BoxConstraints(minHeight: 56),
          padding: const EdgeInsets.symmetric(vertical: 10),
          decoration: BoxDecoration(border: Border(top: BorderSide(color: _hairline()))),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: KText.bodyMedium.copyWith(fontSize: 14.5, height: 1.3)),
                    const SizedBox(height: 2),
                    Text(
                      fromLog ? '$meta · from your log' : meta,
                      style: KText.caption.copyWith(color: KColor.textMuted),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: KSpacing.sm),
              // The whole row logs it; a quiet add mark says so, instead of
              // a stack of raised pills.
              KIcon(Icons.add_rounded, size: KIcons.md, color: KColor.textSecondary),
            ],
          ),
        ),
      );
    }

    String macro(num kcal, num p) => '${thousands(kcal.round())} kcal · ${p.round()} g protein';

    final picks = [...plan.yours.take(2), ...plan.newIdeas.take(2)];
    return Container(
      margin: const EdgeInsets.only(top: KSpacing.md),
      padding: const EdgeInsets.fromLTRB(KSpacing.lg, KSpacing.md, KSpacing.lg, KSpacing.xs),
      decoration: BoxDecoration(
        gradient: KShade.raised(Color.alphaBlend(KColor.ink.withValues(alpha: KColor.isDark ? 0.05 : 0.04), KColor.card)),
        borderRadius: KRadius.lg,
        border: Border.all(color: KColor.ink.withValues(alpha: 0.25)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.restaurant_outlined, size: 14, color: KColor.ink),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  'Fits what you have left',
                  style: KText.caption.copyWith(color: KColor.ink, fontWeight: FontWeight.w700),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(plan.headline, style: KText.body.copyWith(fontSize: 14, color: KColor.textSecondary, height: 1.45)),
          const SizedBox(height: KSpacing.sm),
          for (final c in plan.combos.take(2))
            row(
              title: c.items.map((f) => f.logText).join(' + '),
              meta: macro(c.kcal, c.protein),
              logText: c.items.map((f) => f.logText).join(', '),
              fromLog: c.items.every((f) => f.fromHistory),
            ),
          for (final p in picks)
            row(
              title: p.food.fromHistory ? p.food.name : '${p.food.name}, ${p.food.serving}',
              meta: macro(p.food.kcal, p.food.protein),
              logText: p.food.logText,
              fromLog: p.food.fromHistory,
            ),
        ],
      ),
    );
  }
}
