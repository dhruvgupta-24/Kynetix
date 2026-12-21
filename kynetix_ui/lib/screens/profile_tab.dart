import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import '../config/app_theme.dart';
import '../ui/k_toast.dart';
import '../models/day_log.dart';
import '../models/user_profile.dart';
import '../services/adaptive_expenditure_service.dart';
import '../services/avatar_service.dart';
import '../services/body_metrics_service.dart';
import '../services/insights_report_service.dart';
import '../services/nutrition_target_engine.dart';
import '../services/persistence_service.dart';
import '../services/profile_service.dart';
import '../services/workout_service.dart';
import '../ui/k_rolling.dart';
import '../widgets/consistency_heatmap.dart';
import '../widgets/k_avatar.dart';
import '../widgets/feedback_sheet.dart';
import '../widgets/k_equal_height_row.dart';
import 'connect_chatgpt_screen.dart';
import 'insights_screen.dart';
import 'nutrition_intelligence_screen.dart';
import 'profile_screen.dart';
import 'workout_history_screen.dart';
import 'app_shell.dart';

/// The Profile tab's record numbers: the daily targets line, days logged and
/// meals. The tab rebuilds every time it comes into view and these walk every
/// logged day, so they are worked out again only when an input changes: the
/// profile (immutable; a save swaps the object), the adaptive expenditure in
/// use, today's date (teen rules follow the birthday), and the day logs'
/// change counter, last cloud hydration, session and size.
class ProfileRecordStats {
  const ProfileRecordStats._(this.plan, this.daysLogged, this.meals);
  final WeeklyTargetPlan plan;
  final int daysLogged;
  final int meals;

  static Object? _key;
  static ProfileRecordStats? _last;

  /// How many times the numbers were worked out (for tests).
  @visibleForTesting
  static int computeCount = 0;

  static ProfileRecordStats of(UserProfile profile) {
    final key = (
      profile,
      AdaptiveExpenditureService.instance.appliedKcal,
      DateUtils.dateOnly(DateTime.now()),
      PersistenceService.dayLogNotifier.value,
      PersistenceService.lastDayLogsHydratedAt,
      PersistenceService.sessionEpoch,
      dayLogStore.length,
    );
    final last = _last;
    if (last != null && key == _key) return last;
    computeCount++;
    final logs = dayLogStore.values;
    final stats = ProfileRecordStats._(
      NutritionTargetEngine().weeklyPlan(profile),
      logs.where((d) => !d.isEmpty).length,
      logs.fold<int>(0, (s, d) => s + d.allEntries.length),
    );
    _key = key;
    _last = stats;
    return stats;
  }
}

/// The Profile tab: who you are in Kynetix, your record so far, and the way
/// into everything personal. Settings sit behind the gear, top right.
class ProfileTab extends StatefulWidget {
  const ProfileTab({super.key});

  @override
  State<ProfileTab> createState() => _ProfileTabState();
}

class _ProfileTabState extends State<ProfileTab> {
  final _picker = ImagePicker();
  final ScrollController _scrollController = ScrollController();

  @override
  void initState() {
    super.initState();
    AppShell.tabReselected.addListener(_onTabReselected);
  }

  @override
  void dispose() {
    AppShell.tabReselected.removeListener(_onTabReselected);
    _scrollController.dispose();
    super.dispose();
  }

  void _onTabReselected() {
    if (AppShell.tabReselected.value == 3 && mounted) {
      AppShell.scrollControllerToTop(context, _scrollController);
    }
  }

  Future<void> _push(Widget page) async {
    KHaptics.select();
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => page));
    if (mounted) setState(() {});
  }

  Future<void> _pick(ImageSource source) async {
    try {
      final file = await _picker.pickImage(
        source: source,
        maxWidth: 512,
        maxHeight: 512,
        imageQuality: 85,
        preferredCameraDevice: CameraDevice.front,
      );
      if (file == null) return;
      // The pick is the commit: acknowledge it now, not after the upload.
      KHaptics.commit();
      await AvatarService.instance.setPhoto(await file.readAsBytes());
    } catch (_) {
      if (!mounted) return;
      showKToast(context, "Couldn't open that photo. Try another one.", kind: KToastKind.error);
    }
  }

  void _changePhoto() {
    KHaptics.select();
    final hasPhoto = AvatarService.instance.photo.value != null;
    showKSheet<void>(
      context: context,
      builder: (ctx) {
        Widget option(IconData icon, String label, VoidCallback onTap, {bool danger = false}) => ListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: KSpacing.p),
              leading: Icon(icon, color: danger ? KColor.danger : KColor.textPrimary),
              title: Text(label, style: KText.bodyMedium.copyWith(fontSize: 15, color: danger ? KColor.danger : KColor.textPrimary)),
              onTap: () {
                Navigator.of(ctx).pop();
                onTap();
              },
            );
        return SafeArea(
          top: false,
          child: SingleChildScrollView(
            padding: const EdgeInsets.only(top: KSpacing.sm, bottom: KSpacing.lg),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Center(child: KDragHandle()),
                Padding(
                  padding: const EdgeInsets.fromLTRB(KSpacing.p, KSpacing.md, KSpacing.p, KSpacing.sm),
                  child: Text('Profile photo', style: KText.h2),
                ),
                option(Icons.photo_library_outlined, 'Choose from gallery', () => _pick(ImageSource.gallery)),
                option(Icons.photo_camera_outlined, 'Take a photo', () => _pick(ImageSource.camera)),
                if (hasPhoto)
                  option(Icons.delete_outline_rounded, 'Remove photo', () => AvatarService.instance.removePhoto(), danger: true),
              ],
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    // The shell keeps this tab alive; depending on TickerMode rebuilds it
    // when it comes back into view, so the counts roll to what changed.
    TickerMode.valuesOf(context);
    final profile = ProfileService.instance.currentUserProfile;
    final bottom = MediaQuery.paddingOf(context).bottom;
    if (profile == null) return const SizedBox.shrink();
    final record = ProfileRecordStats.of(profile);
    final plan = record.plan;
    final daysLogged = record.daysLogged;
    final meals = record.meals;
    final workouts = WorkoutService.instance.sessions.length;
    final weight = BodyMetricsService.instance.trend().latest?.trendKg ?? profile.weight;

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: SafeArea(
        bottom: false,
        child: ListView(
          controller: _scrollController,
          padding: EdgeInsets.fromLTRB(KSpacing.p, KSpacing.md, KSpacing.p, KSpacing.dockClearance + bottom),
          children: [
            Row(
              children: [
                Expanded(
                  child: Semantics(header: true, child: Text('Profile', style: KText.display.copyWith(fontSize: 28))),
                ),
                _GearButton(onTap: () => _push(const ProfileScreen())),
              ],
            ),
            const SizedBox(height: KSpacing.xl),
            Center(
              child: Pressable(
                onTap: _changePhoto,
                semanticLabel: 'Change profile photo',
                borderRadius: BorderRadius.circular(60),
                child: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    // Today's rings around the picture, as in the dock.
                    KFuelAvatar(size: 120, stroke: 3, face: (s) => _AvatarCrossFade(size: s)),
                    Positioned(
                      right: 0,
                      bottom: 2,
                      child: Container(
                        width: 32,
                        height: 32,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          gradient: KShade.convex(KColor.ink),
                          border: Border.all(color: KColor.bg, width: 3),
                          boxShadow: KShadow.lifted,
                        ),
                        child: Icon(Icons.photo_camera_rounded, size: 15, color: KColor.onInk),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: KSpacing.lg),
            Text(
              profile.name.trim().isEmpty ? 'You' : profile.name.trim(),
              textAlign: TextAlign.center,
              style: KText.h1,
            ),
            const SizedBox(height: 4),
            Text(
              '${profile.goal}, ${thousands(plan.avgDailyCalories)} kcal and ${plan.avgDailyProtein.round()} g protein a day',
              textAlign: TextAlign.center,
              style: KText.body.copyWith(color: KColor.textSecondary),
            ),
            const SizedBox(height: KSpacing.xl),
            KCard(
              padding: const EdgeInsets.symmetric(vertical: KSpacing.lg),
              // Three equal columns with hairline rules, no intrinsic pass.
              child: KEqualHeightRow(
                gap: 1,
                ruleColor: KColor.divider,
                children: [
                  _Stat(value: thousands(daysLogged), label: daysLogged == 1 ? 'day logged' : 'days logged'),
                  _Stat(value: thousands(meals), label: meals == 1 ? 'meal' : 'meals'),
                  _Stat(value: thousands(workouts), label: workouts == 1 ? 'workout' : 'workouts'),
                ],
              ),
            ),
            const SizedBox(height: KSpacing.md),
            _BodyTiles(
              tiles: [
                _BodyTile(label: 'Weight', value: weight.toStringAsFixed(1), unit: 'kg'),
                _BodyTile(label: 'Height', value: profile.height.round().toString(), unit: 'cm'),
                _BodyTile(label: 'BMI', value: profile.bmi.toStringAsFixed(1)),
              ],
            ),
            const SizedBox(height: KSpacing.xl),
            // ── Consistency: the last sixteen weeks, one square a day.
            Padding(
              padding: const EdgeInsets.only(left: 4, bottom: KSpacing.sm),
              child: Semantics(
                header: true,
                child: Text('Consistency', style: KText.h3.copyWith(fontSize: 16, fontWeight: FontWeight.w700)),
              ),
            ),
            KCard(
              padding: const EdgeInsets.all(KSpacing.lg),
              child: ConsistencyHeatmap(avgTarget: plan.avgDailyCalories),
            ),
            const SizedBox(height: KSpacing.xl),
            _TalkToUsCard(onTap: () => showFeedbackSheet(context)),
            const SizedBox(height: KSpacing.md),
            KCard(
              padding: const EdgeInsets.symmetric(vertical: KSpacing.xs),
              child: ListenableBuilder(
                listenable: InsightsReportService.instance,
                builder: (context, _) {
                  final fresh = InsightsReportService.instance.newAchievementCount;
                  return Column(
                    children: [
                      _MenuRow(
                        icon: Icons.insights_rounded,
                        label: 'Insights and reports',
                        trailing: fresh > 0 ? '$fresh new' : null,
                        onTap: () => _push(const InsightsScreen()),
                      ),
                      const KHairline(indent: 56),
                      _MenuRow(
                        icon: KIcons.train,
                        label: 'Workout history',
                        onTap: () => _push(const WorkoutHistoryScreen()),
                      ),
                      const KHairline(indent: 56),
                      _MenuRow(
                        icon: Icons.menu_book_outlined,
                        label: 'Food library',
                        onTap: () => _push(const NutritionIntelligenceScreen()),
                      ),
                      const KHairline(indent: 56),
                      _MenuRow(
                        icon: Icons.bolt_outlined,
                        label: 'Run Kyno on ChatGPT',
                        onTap: () => _push(const ConnectChatGptScreen()),
                      ),
                    ],
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The settings gear. A tap turns it a sixth of a turn (60 degrees) as the
/// settings open; each tap keeps turning the same way.
class _GearButton extends StatefulWidget {
  const _GearButton({required this.onTap});
  final VoidCallback onTap;

  @override
  State<_GearButton> createState() => _GearButtonState();
}

class _GearButtonState extends State<_GearButton> {
  double _turns = 0;

  @override
  Widget build(BuildContext context) => Pressable(
        onTap: () {
          setState(() => _turns += 1 / 6);
          widget.onTap();
        },
        semanticLabel: 'Settings',
        borderRadius: BorderRadius.circular(24),
        child: Container(
          width: 48,
          height: 48,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            gradient: KShade.raised(KColor.card),
            border: Border.all(color: KColor.hairline),
          ),
          child: AnimatedRotation(
            turns: _turns,
            duration: KMotion.of(context, KMotion.standard),
            curve: Curves.easeOutCubic,
            child: Icon(Icons.settings_outlined, size: 21, color: KColor.textPrimary),
          ),
        ),
      );
}

/// The profile picture, cross-fading when the photo changes or is removed.
/// The outgoing face keeps the bytes it was built with, so the fade really
/// goes from the old photo to the new one.
class _AvatarCrossFade extends StatelessWidget {
  const _AvatarCrossFade({required this.size});
  final double size;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<Uint8List?>(
        valueListenable: AvatarService.instance.photo,
        builder: (context, bytes, _) {
          final dpr = MediaQuery.devicePixelRatioOf(context);
          final Widget face = bytes == null
              // No photo: KAvatar picks the account picture or the initial.
              ? KAvatar(key: const ValueKey('avatar-none'), size: size)
              : SizedBox.square(
                  key: ObjectKey(bytes),
                  dimension: size,
                  child: ClipOval(
                    child: ColoredBox(
                      color: KColor.cardHigh,
                      child: SizedBox.expand(
                        child: Image.memory(
                          bytes,
                          fit: BoxFit.cover,
                          cacheWidth: (size * dpr).round(),
                          gaplessPlayback: true,
                        ),
                      ),
                    ),
                  ),
                );
          return AnimatedSwitcher(
            duration: KMotion.of(context, KMotion.standard),
            switchInCurve: Curves.easeOut,
            switchOutCurve: Curves.easeIn,
            child: face,
          );
        },
      );
}

class _Stat extends StatelessWidget {
  const _Stat({required this.value, required this.label});
  final String value;
  final String label;

  @override
  Widget build(BuildContext context) => Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          // Odometer roll when a count changes (a new meal, a new workout).
          KRollingNumber(value, style: KText.numMedium.copyWith(fontSize: 24), alignment: Alignment.center),
          const SizedBox(height: 2),
          Text(label, textAlign: TextAlign.center, style: KText.caption.copyWith(fontSize: 12.5, color: KColor.textMuted)),
        ],
      );
}

/// Weight, height and BMI: three across, or two columns once the text is
/// set larger than 1.3x, so the numbers keep their size instead of shrinking.
class _BodyTiles extends StatelessWidget {
  const _BodyTiles({required this.tiles});
  final List<Widget> tiles;

  @override
  Widget build(BuildContext context) {
    final large = MediaQuery.textScalerOf(context).scale(14) / 14 > 1.3;
    if (!large) {
      return Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (var i = 0; i < tiles.length; i++) ...[
            if (i > 0) const SizedBox(width: KSpacing.md),
            Expanded(child: tiles[i]),
          ],
        ],
      );
    }
    return LayoutBuilder(
      builder: (context, box) {
        final w = (box.maxWidth - KSpacing.md) / 2;
        return Wrap(
          spacing: KSpacing.md,
          runSpacing: KSpacing.md,
          children: [for (final t in tiles) SizedBox(width: w, child: t)],
        );
      },
    );
  }
}

class _BodyTile extends StatelessWidget {
  const _BodyTile({required this.label, required this.value, this.unit});
  final String label;
  final String value;
  final String? unit;

  @override
  Widget build(BuildContext context) => KCard(
        padding: const EdgeInsets.fromLTRB(KSpacing.md, KSpacing.md, KSpacing.sm, KSpacing.md),
        borderRadius: KRadius.md,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Labels wrap; nothing here shrinks to fit.
            Text(label, style: KText.caption.copyWith(fontSize: 12, color: KColor.textMuted)),
            const SizedBox(height: 6),
            Row(
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                Flexible(
                  child: KRollingNumber(value, style: KText.numMedium.copyWith(fontSize: 20), alignment: AlignmentDirectional.centerStart),
                ),
                if (unit != null) ...[
                  const SizedBox(width: 3),
                  Text(unit!, style: KText.caption.copyWith(fontSize: 12, color: KColor.textMuted)),
                ],
              ],
            ),
          ],
        ),
      );
}

/// The way to reach the team: its own card with an ink mark, set apart from
/// the menu below so it reads as an invitation, not a setting. No accent
/// tint: ember is for calories, the log action and what needs attention.
class _TalkToUsCard extends StatelessWidget {
  const _TalkToUsCard({required this.onTap});
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Pressable(
        onTap: onTap,
        scale: 0.98,
        semanticLabel: 'Talk to us. Ideas, bugs, love letters. We read every one.',
        borderRadius: KRadius.lg,
        child: KCard(
          padding: const EdgeInsets.fromLTRB(KSpacing.lg, KSpacing.lg, KSpacing.md, KSpacing.lg),
          child: Row(
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(shape: BoxShape.circle, gradient: KShade.convex(KColor.ink)),
                child: Icon(Icons.chat_bubble_outline_rounded, size: 18, color: KColor.onInk),
              ),
              const SizedBox(width: KSpacing.lg),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Talk to us', style: KText.h3.copyWith(fontSize: 16, fontWeight: FontWeight.w700)),
                    const SizedBox(height: 2),
                    Text(
                      'Ideas, bugs, love letters. We read every one.',
                      style: KText.caption.copyWith(fontSize: 12.5, color: KColor.textSecondary),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: KSpacing.sm),
              Icon(Icons.arrow_forward_rounded, size: 20, color: KColor.textPrimary),
            ],
          ),
        ),
      );
}

class _MenuRow extends StatelessWidget {
  const _MenuRow({required this.icon, required this.label, required this.onTap, this.trailing});
  final IconData icon;
  final String label;
  final String? trailing;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Pressable(
        onTap: onTap,
        scale: 0.98,
        semanticLabel: trailing == null ? label : '$label, $trailing',
        borderRadius: KRadius.md,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: KSpacing.lg, vertical: 15),
          child: Row(
            children: [
              Icon(icon, size: 20, color: KColor.textSecondary),
              const SizedBox(width: KSpacing.lg),
              Expanded(child: Text(label, style: KText.bodyMedium.copyWith(fontSize: 15))),
              if (trailing != null) ...[
                Text(trailing!, style: KText.caption.copyWith(fontSize: 12.5, color: KColor.textPrimary)),
                const SizedBox(width: KSpacing.sm),
              ],
              Icon(Icons.chevron_right_rounded, size: 20, color: KColor.textMuted),
            ],
          ),
        ),
      );
}
