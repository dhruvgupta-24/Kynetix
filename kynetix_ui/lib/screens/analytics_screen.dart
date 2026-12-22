import 'package:flutter/material.dart';

import '../config/app_theme.dart';
import '../services/admin_analytics.dart';
import '../services/feedback_service.dart';
import '../ui/k_segmented.dart';
import '../widgets/analytics_charts.dart';

// ─── Analytics (curators only) ────────────────────────────────────────────────
// The owner's view of how Kynetix is doing: who is active and coming back,
// what they use, and what is breaking. Every number comes from the
// curator-only SQL functions in admin_analytics.dart, which raise for anyone
// else, so this screen shows nothing to other accounts even if reached.
//
// One time range (top right) scopes every figure below it. A refresh keeps
// the current numbers on screen, faded, until the new ones arrive.

enum _View {
  overview('Overview'),
  usage('Usage'),
  health('Health'),
  users('Users');

  const _View(this.label);
  final String label;
}

enum _Filter { all, fresh, active, quiet, gone }

enum _Sort {
  lastSeen('Last seen'),
  mostActive('Most active'),
  newest('Newest');

  const _Sort(this.label);
  final String label;
}

String _seen(DateTime? t) => t == null ? 'never' : FeedbackService.relativeTime(t);

/// `21 Oct to 22 Dec`, or one date when both fall on the same day.
String _span(DateTime? from, DateTime? to) {
  final a = from == null ? null : shortDate(from);
  final b = to == null ? null : shortDate(to);
  if (a == null || b == null || a == b) return a ?? b ?? '';
  return '$a to $b';
}

String _versionLabel(String? v) {
  if (v == null || v.isEmpty) return 'unknown version';
  final parts = v.split('+');
  return parts.length == 2 ? '${parts[0]} (${parts[1]})' : v;
}

class AnalyticsScreen extends StatefulWidget {
  const AnalyticsScreen({super.key, this.source = const SupabaseAdminAnalytics(), this.clock});

  final AdminAnalyticsSource source;

  /// Now, for tests.
  final DateTime Function()? clock;

  @override
  State<AnalyticsScreen> createState() => _AnalyticsScreenState();
}

class _AnalyticsScreenState extends State<AnalyticsScreen> {
  _View _view = _View.overview;
  int _days = 30;
  Dashboard? _dash;
  List<AdminUser>? _users;
  bool _loading = false;
  bool _failed = false;
  int _generation = 0;

  String _query = '';
  _Filter _filter = _Filter.all;
  _Sort _sort = _Sort.lastSeen;

  DateTime get _now => widget.clock?.call() ?? DateTime.now();
  // Wording follows the numbers on screen, which can lag the picked range
  // while a refresh is out or after one failed.
  int get _shownDays => _dash?.days ?? _days;
  String get _period => 'last $_shownDays days';
  String get _previous => 'previous $_shownDays days';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final gen = ++_generation;
    setState(() => _loading = true);
    try {
      final results = await Future.wait<Object>([widget.source.dashboard(_days), widget.source.users(_days)]);
      if (!mounted || gen != _generation) return;
      setState(() {
        _dash = results[0] as Dashboard;
        _users = results[1] as List<AdminUser>;
        _failed = false;
        _loading = false;
      });
    } catch (e) {
      debugPrint('[ANALYTICS] load failed: $e');
      if (!mounted || gen != _generation) return;
      // A failed refresh keeps whatever was already on screen, and the
      // range control goes back to the range those numbers are for.
      setState(() {
        _failed = true;
        _loading = false;
        if (_dash != null) _days = _dash!.days;
      });
    }
  }

  Future<void> _pickRange() async {
    final picked = await showKSheet<int>(
      context: context,
      builder: (context) => SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const KDragHandle(),
            const KSheetHeader('Time range', subtitle: 'Every number on every tab uses it.'),
            for (final d in const [7, 30, 90, 365])
              Pressable(
                onTap: () => Navigator.of(context).pop(d),
                haptic: true,
                borderRadius: KRadius.md,
                semanticLabel: 'Last $d days${d == _days ? ', selected' : ''}',
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: KSpacing.p, vertical: 14),
                  child: Row(
                    children: [
                      Expanded(child: Text(d == 365 ? 'Last 365 days' : 'Last $d days', style: KText.bodyMedium.copyWith(fontSize: 16))),
                      if (d == _days) Icon(Icons.check_rounded, size: 20, color: KColor.textPrimary),
                    ],
                  ),
                ),
              ),
            const SizedBox(height: KSpacing.md),
          ],
        ),
      ),
    );
    if (picked == null || picked == _days || !mounted) return;
    setState(() => _days = picked);
    _load();
  }

  @override
  Widget build(BuildContext context) {
    final loaded = _dash != null && _users != null;
    final bottom = MediaQuery.paddingOf(context).bottom;
    final pad = EdgeInsets.fromLTRB(KSpacing.p, KSpacing.sm, KSpacing.p, KSpacing.xxxl + bottom);

    final Widget body;
    if (!loaded && !_failed) {
      body = const Center(child: KSpinner(size: 22));
    } else if (!loaded) {
      body = ListView(
        padding: const EdgeInsets.fromLTRB(KSpacing.p, 64, KSpacing.p, KSpacing.xxxl),
        children: [
          KErrorCard(
            title: "Couldn't load the numbers",
            message: 'Check your connection and try again.',
            onRetry: _load,
          ),
        ],
      );
    } else {
      final Widget list = switch (_view) {
        _View.overview => _overview(pad),
        _View.usage => _usage(pad),
        _View.health => _health(pad),
        _View.users => _userList(pad),
      };
      body = RefreshIndicator(
        onRefresh: _load,
        color: KColor.ink,
        backgroundColor: KColor.surface,
        child: AnimatedOpacity(
          opacity: _loading ? 0.5 : 1,
          duration: KMotion.of(context, KMotion.quick),
          child: AnimatedSwitcher(
            duration: KMotion.of(context, KMotion.tab),
            child: KeyedSubtree(key: ValueKey(_view), child: list),
          ),
        ),
      );
    }

    return KPage(
      tone: KTone.neutral,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        scrolledUnderElevation: 0,
        elevation: 0,
        leading: IconButton(
          tooltip: 'Back',
          icon: Icon(Icons.arrow_back_rounded, color: KColor.textPrimary),
          onPressed: () => Navigator.of(context).pop(),
        ),
        title: Text('Analytics', style: KText.h2),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: KSpacing.sm),
            child: Pressable(
              onTap: _pickRange,
              haptic: true,
              borderRadius: KRadius.pill,
              semanticLabel: 'Time range, last $_days days. Change',
              child: Container(
                constraints: const BoxConstraints(minHeight: 40),
                padding: const EdgeInsets.symmetric(horizontal: 12),
                decoration: BoxDecoration(borderRadius: KRadius.pill, border: Border.all(color: KColor.hairline)),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text('${_days}d', style: KText.bodyMedium.copyWith(fontSize: 14, fontWeight: FontWeight.w600)),
                    const SizedBox(width: 2),
                    Icon(Icons.expand_more_rounded, size: 18, color: KColor.textSecondary),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(KSpacing.p, KSpacing.xs, KSpacing.p, 0),
            child: KSegmented<_View>(
              dense: true,
              segments: [for (final v in _View.values) KSegment(v, v.label)],
              value: _view,
              onChanged: (v) => setState(() => _view = v),
            ),
          ),
          if (_failed && loaded)
            Padding(
              padding: const EdgeInsets.fromLTRB(KSpacing.p, KSpacing.sm, KSpacing.p, 0),
              child: Text("Couldn't refresh. Showing what we had.", style: KText.caption.copyWith(color: KColor.textMuted)),
            ),
          Expanded(child: body),
        ],
      ),
    );
  }

  // ── Overview ───────────────────────────────────────────────────────────────

  Widget _overview(EdgeInsets pad) {
    final d = _dash!;
    final h = d.headline;
    final f = d.funnel;
    final stick = h.stickiness;
    final series = d.series;
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: pad,
      children: [
        AHero(
          label: 'Active people, $_period',
          value: thousands(h.active),
          caption: 'of ${thousands(h.totalUsers)} accounts · ${h.dau} in the last 24 hours',
          delta: ADelta(now: h.active, before: h.activePrev, against: _previous),
        ),
        const SizedBox(height: KSpacing.md),
        AStatGrid(tiles: [
          AStatTile(label: 'This week', value: '${h.wau}', caption: 'active in 7 days'),
          AStatTile(label: 'This month', value: '${h.mau}', caption: 'active in 30 days'),
          AStatTile(
            label: 'Stickiness',
            value: stick == null ? '-' : '${(stick * 100).round()}%',
            caption: stick == null ? 'nobody active this month' : 'of this month\'s people open it on a typical day',
          ),
          AStatTile(
            label: 'New sign-ups',
            value: '${h.newUsers}',
            delta: ADelta(now: h.newUsers, before: h.newPrev, against: 'before', size: 11.5),
          ),
          AStatTile(
            label: 'Went quiet',
            value: '${h.wentQuiet}',
            caption: 'active the $_shownDays days before, not since',
          ),
          AStatTile(label: 'Accounts', value: thousands(h.totalUsers), caption: 'everyone who ever signed up'),
        ]),
        const ASection('Active people per day', caption: 'Tap or drag across the chart to read a day.'),
        KCard(
          child: ADailyBars(
            title: 'Active people per day',
            days: [for (final p in series) p.day],
            values: [for (final p in series) p.active],
            unit: 'person',
            unitPlural: 'people',
            average: true,
            perDay: true,
            readout: (i) {
              final p = series[i];
              return '${p.active} active · ${p.newUsers} new · ${p.meals} ${p.meals == 1 ? 'meal' : 'meals'}';
            },
          ),
        ),
        const ASection('Sign-ups per day'),
        KCard(
          child: ADailyBars(
            title: 'Sign-ups per day',
            days: [for (final p in series) p.day],
            values: [for (final p in series) p.newUsers],
            unit: 'sign-up',
          ),
        ),
        ASection('How new people get on', caption: '${f.joined} joined in the $_period.'),
        KCard(
          padding: const EdgeInsets.fromLTRB(KSpacing.lg, KSpacing.sm, KSpacing.lg, KSpacing.sm),
          child: f.joined == 0
              ? Padding(
                  padding: const EdgeInsets.symmetric(vertical: KSpacing.md),
                  child: Text('Nobody joined in the $_period.', style: KText.caption.copyWith(color: KColor.textMuted)),
                )
              : Column(
                  children: [
                    AMeterRow(label: 'Joined', value: f.joined, of: f.joined),
                    AMeterRow(label: 'Finished setup', value: f.onboarded, of: f.joined),
                    AMeterRow(label: 'Logged a meal', value: f.loggedMeal, of: f.joined),
                    AMeterRow(label: 'Finished a workout', value: f.trained, of: f.joined),
                    AMeterRow(label: 'Came back another day', value: f.cameBack, of: f.joined),
                    AMeterRow(label: 'Active in the last 7 days', value: f.active7d, of: f.joined, emphasis: true),
                  ],
                ),
        ),
        const ASection('Who comes back', caption: 'People grouped by the week they joined. W1 is their second week.'),
        KCard(
          padding: const EdgeInsets.fromLTRB(KSpacing.md, KSpacing.md, KSpacing.md, KSpacing.md),
          child: d.retention.isEmpty
              ? Padding(
                  padding: const EdgeInsets.symmetric(vertical: KSpacing.sm),
                  child: Text('Nobody joined in the last 8 weeks.', style: KText.caption.copyWith(color: KColor.textMuted)),
                )
              : ARetentionGrid(
                  rows: [
                    for (final c in d.retention)
                      (
                        c.week,
                        c.users,
                        [
                          for (var k = 1; k <= 6; k++)
                            switch (c.cell(k)) {
                              final RetentionCell x => (x.retained, x.eligible),
                              null => null,
                            },
                        ],
                      ),
                  ],
                ),
        ),
        const ASection('Who they are', caption: 'Every account.'),
        KCard(
          padding: const EdgeInsets.fromLTRB(KSpacing.lg, KSpacing.md, KSpacing.lg, KSpacing.sm),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const _SubHead('Signs in with'),
              ARankBars(entries: [for (final e in d.audience.signIn.entries) (Audience.signInLabel(e.key), e.value)]),
              const _SubHead('Age'),
              ARankBars(entries: [for (final e in d.audience.ages.entries) (Audience.ageLabel(e.key), e.value)]),
              const _SubHead('Goal'),
              ARankBars(entries: [for (final e in d.audience.goals.entries) (e.key, e.value)]),
            ],
          ),
        ),
        _Footnote(d.generatedAt),
      ],
    );
  }

  // ── Usage ──────────────────────────────────────────────────────────────────

  Widget _usage(EdgeInsets pad) {
    final d = _dash!;
    final u = d.usage;
    final series = d.series;
    final days = [for (final p in series) p.day];
    final features = [...u.items]..sort((a, b) {
        final byUsers = b.users.compareTo(a.users);
        return byUsers != 0 ? byUsers : b.events.compareTo(a.events);
      });
    final w = u.workout;
    final scans = u.feature('barcode_scanned')?.events ?? 0;
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: pad,
      children: [
        ASection('What people do', caption: 'Per day, $_period.'),
        _ChartCard(
          title: 'Meals logged',
          child: ADailyBars(
            title: 'Meals logged per day',
            days: days,
            values: [for (final p in series) p.meals],
            unit: 'meal',
            average: true,
          ),
        ),
        const SizedBox(height: KSpacing.md),
        _ChartCard(
          title: 'Workouts finished',
          child: ADailyBars(
            title: 'Workouts finished per day',
            days: days,
            values: [for (final p in series) p.workouts],
            unit: 'workout',
          ),
        ),
        const SizedBox(height: KSpacing.md),
        _ChartCard(
          title: 'Kyno messages',
          child: ADailyBars(
            title: 'Kyno messages per day',
            days: days,
            values: [for (final p in series) p.kyno],
            unit: 'message',
          ),
        ),
        ASection('Feature use', caption: 'Of the ${u.active} people active in the $_period.'),
        KCard(
          padding: const EdgeInsets.fromLTRB(KSpacing.lg, KSpacing.sm, KSpacing.lg, KSpacing.sm),
          child: u.active == 0
              ? Padding(
                  padding: const EdgeInsets.symmetric(vertical: KSpacing.md),
                  child: Text('Nobody used the app in the $_period.', style: KText.caption.copyWith(color: KColor.textMuted)),
                )
              : Column(
                  children: [
                    for (final f in features)
                      AMeterRow(
                        label: f.label,
                        value: f.users,
                        of: u.active,
                        figure: f.users == 0 ? 'nobody' : '${f.users} of ${u.active} · ${thousands(f.events)}×',
                      ),
                  ],
                ),
        ),
        const ASection('How meals get logged'),
        KCard(
          padding: const EdgeInsets.fromLTRB(KSpacing.lg, KSpacing.sm, KSpacing.lg, KSpacing.sm),
          child: u.mealMethods.isEmpty
              ? _None('No meals logged in the $_period.')
              : ARankBars(entries: [for (final e in u.mealMethods.entries) (Usage.methodLabel(e.key), e.value)]),
        ),
        const ASection('Where time goes', caption: 'Times each tab was opened.'),
        KCard(
          padding: const EdgeInsets.fromLTRB(KSpacing.lg, KSpacing.sm, KSpacing.lg, KSpacing.sm),
          child: u.tabs.isEmpty
              ? _None('No tab opens in the $_period.')
              : ARankBars(entries: [for (final e in u.tabs.entries) (Usage.tabLabel(e.key), e.value)]),
        ),
        const ASection('Workouts'),
        AStatGrid(tiles: [
          AStatTile(label: 'Finished', value: thousands(w.finished)),
          AStatTile(label: 'New bests', value: thousands(w.prs), caption: 'PRs set'),
          AStatTile(label: 'Sets each', value: w.avgSets == null ? '-' : w.avgSets!.toStringAsFixed(w.avgSets! % 1 == 0 ? 0 : 1), caption: 'on average'),
          AStatTile(label: 'Length', value: w.avgMinutes == null ? '-' : '${w.avgMinutes!.round()} min', caption: 'on average'),
        ]),
        const ASection('Food data'),
        AStatGrid(tiles: [
          AStatTile(
            label: 'Barcode scans',
            value: thousands(scans),
            caption: scans == 0 ? 'none yet' : '${u.barcodeFound} found (${percent(u.barcodeFound, scans)})',
          ),
          AStatTile(
            label: 'Shared food list',
            value: thousands(d.audience.sharedFoods),
            caption: '${thousands(d.audience.sharedFoodsNew)} added in the $_period',
          ),
          AStatTile(
            label: 'Not sharing foods',
            value: '${d.audience.shareFoodsOff}',
            caption: 'turned off adding to the shared list',
          ),
        ]),
        _Footnote(d.generatedAt),
      ],
    );
  }

  // ── Health ─────────────────────────────────────────────────────────────────

  Widget _health(EdgeInsets pad) {
    final d = _dash!;
    final q = d.quality;
    final active = d.headline.active;
    final clean = (active - q.errorUsers).clamp(0, active);
    final series = d.series;
    final latest = d.latestStoreCode;
    // Play builds first, newest at the top; website and test builds after.
    final versions = [...d.versions]..sort((a, b) {
        if (a.isStore != b.isStore) return a.isStore ? -1 : 1;
        if (a.isStore) return b.code!.compareTo(a.code!);
        return b.users.compareTo(a.users);
      });
    final versionTotal = versions.fold<int>(0, (s, v) => s + v.users);
    final old = d.onOldStoreBuild;
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: pad,
      children: [
        AHero(
          label: 'People with no errors, $_period',
          value: active == 0 ? '-' : percent(clean, active),
          caption: '$clean of $active active · ${thousands(q.errors)} error ${q.errors == 1 ? 'report' : 'reports'}',
          delta: ADelta(now: q.errors, before: q.errorsPrev, against: _previous, upIsGood: false),
        ),
        const ASection('Errors per day'),
        KCard(
          child: ADailyBars(
            title: 'Error reports per day',
            days: [for (final p in series) p.day],
            values: [for (final p in series) p.errors],
            unit: 'error',
            accent: true,
          ),
        ),
        ASection('Top errors', caption: 'Grouped by message, $_period.'),
        KCard(
          padding: const EdgeInsets.symmetric(horizontal: KSpacing.lg, vertical: KSpacing.xs),
          child: q.topErrors.isEmpty
              ? _None('No errors in the $_period.')
              : Column(
                  children: [
                    for (var i = 0; i < q.topErrors.length; i++) ...[
                      if (i > 0) const KHairline(),
                      _ErrorRow(error: q.topErrors[i]),
                    ],
                  ],
                ),
        ),
        ASection(
          'App versions',
          caption: old > 0
              ? '$old of $versionTotal ${versionTotal == 1 ? 'person is' : 'people are'} on an older Play build.'
              : 'The newest build each active person used.',
        ),
        KCard(
          padding: const EdgeInsets.fromLTRB(KSpacing.lg, KSpacing.sm, KSpacing.lg, KSpacing.sm),
          child: versions.isEmpty
              ? _None('No versions reported in the $_period.')
              : Column(
                  children: [
                    for (final v in versions)
                      AMeterRow(
                        label: _versionLabel(v.version),
                        tag: !v.isStore ? 'Not from Play' : (v.code == latest ? 'Latest' : 'Older'),
                        value: v.users,
                        of: versionTotal,
                        figure: '${v.users} · ${percent(v.users, versionTotal)}',
                        emphasis: v.isStore && latest != null && v.code! < latest,
                      ),
                  ],
                ),
        ),
        const ASection('Start-up time', caption: 'From launch to the first screen.'),
        AStatGrid(tiles: [
          AStatTile(label: 'Typical', value: q.coldStartP50 == null ? '-' : '${q.coldStartP50} ms', caption: 'half start faster'),
          AStatTile(label: 'Slowest 10%', value: q.coldStartP90 == null ? '-' : '${q.coldStartP90} ms', caption: '${thousands(q.coldStarts)} launches'),
        ]),
        const ASection('AI'),
        AStatGrid(tiles: [
          AStatTile(
            label: 'Requests',
            value: thousands(d.ai.requests),
            delta: ADelta(now: d.ai.requests, before: d.ai.requestsPrev, against: 'before', size: 11.5),
          ),
          AStatTile(label: 'Photos read', value: thousands(d.ai.images)),
          AStatTile(label: 'People using AI', value: '${d.ai.users}', caption: _period),
          AStatTile(label: 'ChatGPT linked', value: '${d.ai.chatgptLinked}', caption: 'use their own plan'),
        ]),
        const SizedBox(height: KSpacing.md),
        _ChartCard(
          title: 'AI requests per day',
          child: ADailyBars(
            title: 'AI requests per day',
            days: [for (final p in series) p.day],
            values: [for (final p in series) p.ai],
            unit: 'request',
          ),
        ),
        const ASection('Inbox'),
        AStatGrid(tiles: [
          AStatTile(label: 'Feedback', value: '${q.feedback}', caption: _period),
          AStatTile(label: 'Kyno reports', value: '${q.kynoReports}', caption: _period),
        ]),
        _Footnote(d.generatedAt),
      ],
    );
  }

  // ── Users ──────────────────────────────────────────────────────────────────

  bool _matches(AdminUser u, _Filter f, DateTime now) => switch (f) {
        _Filter.all => true,
        _Filter.fresh => u.joinedWithin(now, 7),
        _Filter.active => u.seenWithin(now, 7),
        _Filter.quiet => !u.seenWithin(now, 7) && u.seenWithin(now, 30),
        _Filter.gone => !u.seenWithin(now, 30),
      };

  String _filterLabel(_Filter f) => switch (f) {
        _Filter.all => 'All',
        _Filter.fresh => 'New',
        _Filter.active => 'Active',
        _Filter.quiet => 'Quiet',
        _Filter.gone => 'Gone',
      };

  Widget _userList(EdgeInsets pad) {
    final now = _now;
    final all = _users ?? const <AdminUser>[];
    final q = _query.trim().toLowerCase();
    final users = [
      for (final u in all)
        if (_matches(u, _filter, now) && (q.isEmpty || u.email.toLowerCase().contains(q) || u.name.toLowerCase().contains(q))) u,
    ];
    switch (_sort) {
      case _Sort.lastSeen:
        users.sort((a, b) => (b.lastSeen ?? DateTime(1970)).compareTo(a.lastSeen ?? DateTime(1970)));
      case _Sort.mostActive:
        users.sort((a, b) => b.engagement.compareTo(a.engagement));
      case _Sort.newest:
        users.sort((a, b) => (b.signedUp ?? DateTime(1970)).compareTo(a.signedUp ?? DateTime(1970)));
    }
    final header = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          onChanged: (v) => setState(() => _query = v),
          style: KText.body.copyWith(fontSize: 15),
          decoration: InputDecoration(
            hintText: 'Search name or email',
            hintStyle: KText.body.copyWith(color: KColor.textMuted),
            prefixIcon: Icon(Icons.search_rounded, color: KColor.textMuted),
            filled: true,
            fillColor: KColor.card,
            contentPadding: const EdgeInsets.symmetric(vertical: KSpacing.md),
            border: OutlineInputBorder(borderRadius: KRadius.md, borderSide: BorderSide(color: KColor.hairline)),
            enabledBorder: OutlineInputBorder(borderRadius: KRadius.md, borderSide: BorderSide(color: KColor.hairline)),
            focusedBorder: OutlineInputBorder(borderRadius: KRadius.md, borderSide: BorderSide(color: KColor.textSecondary)),
          ),
        ),
        const SizedBox(height: KSpacing.sm),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              for (final f in _Filter.values) ...[
                _FilterPill(
                  label: '${_filterLabel(f)} ${all.where((u) => _matches(u, f, now)).length}',
                  selected: _filter == f,
                  onTap: () => setState(() => _filter = f),
                ),
                const SizedBox(width: KSpacing.xs),
              ],
            ],
          ),
        ),
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              '${users.length} ${users.length == 1 ? 'person' : 'people'}',
              style: KText.caption.copyWith(fontSize: 12.5, color: KColor.textMuted),
            ),
            KTextAction(
              'Sorted by ${_sort.label.toLowerCase()}',
              haptic: false,
              onTap: () => setState(() => _sort = _Sort.values[(_sort.index + 1) % _Sort.values.length]),
            ),
          ],
        ),
      ],
    );
    return ListView.builder(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: pad,
      itemCount: users.length + 1 + (users.isEmpty ? 1 : 0),
      itemBuilder: (context, i) {
        if (i == 0) return Padding(padding: const EdgeInsets.only(bottom: KSpacing.sm), child: header);
        if (users.isEmpty) return _None(q.isEmpty ? 'Nobody here.' : 'Nobody matches "$_query".');
        final u = users[i - 1];
        return Padding(
          padding: const EdgeInsets.only(bottom: KSpacing.sm),
          child: _UserRow(
            user: u,
            now: now,
            onTap: () => Navigator.of(context).push(MaterialPageRoute(
              builder: (_) => _UserScreen(user: u, days: _days, source: widget.source, now: now),
            )),
          ),
        );
      },
    );
  }
}

// ─── Pieces ───────────────────────────────────────────────────────────────────

class _SubHead extends StatelessWidget {
  const _SubHead(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(top: KSpacing.sm, bottom: 2),
        child: Text(text, style: KText.caption.copyWith(fontSize: 12, fontWeight: FontWeight.w600, color: KColor.textMuted)),
      );
}

class _None extends StatelessWidget {
  const _None(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: KSpacing.md),
        child: Text(text, style: KText.caption.copyWith(color: KColor.textMuted)),
      );
}

class _ChartCard extends StatelessWidget {
  const _ChartCard({required this.title, required this.child});
  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) => KCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(title, style: KText.bodyMedium.copyWith(fontSize: 14, fontWeight: FontWeight.w600)),
            const SizedBox(height: KSpacing.xs),
            child,
          ],
        ),
      );
}

class _Footnote extends StatelessWidget {
  const _Footnote(this.at);
  final DateTime? at;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(top: KSpacing.xl, left: 4, right: 4),
        child: Text(
          [
            if (at != null) 'Numbers as of ${TimeOfDay.fromDateTime(at!).format(context)}.',
            'Days are UTC days. Activity counts from 20 Oct 2026, when tracking began.',
          ].join(' '),
          style: KText.caption.copyWith(fontSize: 11.5, color: KColor.textMuted),
        ),
      );
}

class _FilterPill extends StatelessWidget {
  const _FilterPill({required this.label, required this.selected, required this.onTap});
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Semantics(
        selected: selected,
        button: true,
        label: label,
        excludeSemantics: true,
        child: Pressable(
          onTap: () {
            KHaptics.select();
            onTap();
          },
          borderRadius: KRadius.pill,
          child: Container(
            constraints: const BoxConstraints(minHeight: 40),
            padding: const EdgeInsets.symmetric(horizontal: 14),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: selected ? KColor.ink : Colors.transparent,
              borderRadius: KRadius.pill,
              border: Border.all(color: selected ? KColor.ink : KColor.hairline),
            ),
            child: Text(
              label,
              style: KText.caption.copyWith(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: selected ? KColor.onInk : KColor.textSecondary,
              ),
            ),
          ),
        ),
      );
}

class _ErrorRow extends StatelessWidget {
  const _ErrorRow({required this.error});
  final TopError error;

  @override
  Widget build(BuildContext context) {
    final e = error;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: MergeSemantics(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.error_outline_rounded, size: 16, color: KColor.ember),
                const SizedBox(width: 6),
                Expanded(child: Text(e.shortType, style: KText.bodyMedium.copyWith(fontSize: 14, fontWeight: FontWeight.w600))),
                Text('${e.hits}×', style: KText.bodyMedium.copyWith(fontSize: 14, fontFeatures: const [FontFeature.tabularFigures()])),
              ],
            ),
            const SizedBox(height: 4),
            Text(e.message, maxLines: 3, overflow: TextOverflow.ellipsis, style: KText.caption.copyWith(fontSize: 12.5, color: KColor.textSecondary)),
            const SizedBox(height: 4),
            Text(
              [
                '${e.users} ${e.users == 1 ? 'person' : 'people'}',
                if (e.lastAt != null) 'last ${_seen(e.lastAt)}',
                if (e.versions.isNotEmpty) e.versions.map(_versionLabel).join(', '),
              ].join(' · '),
              style: KText.caption.copyWith(fontSize: 12, color: KColor.textMuted),
            ),
          ],
        ),
      ),
    );
  }
}

class _UserRow extends StatelessWidget {
  const _UserRow({required this.user, required this.now, required this.onTap});
  final AdminUser user;
  final DateTime now;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final u = user;
    final segment = u.segment(now);
    return Pressable(
      onTap: () {
        KHaptics.select();
        onTap();
      },
      scale: 0.98,
      borderRadius: KRadius.lg,
      semanticLabel: '${u.title}, ${segment.label}, seen ${_seen(u.lastSeen)}, ${u.activeDays} active days',
      child: KCard(
        padding: const EdgeInsets.fromLTRB(KSpacing.lg, KSpacing.md, KSpacing.md, KSpacing.md),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(u.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: KText.bodyMedium.copyWith(fontSize: 15, fontWeight: FontWeight.w600)),
                  if (u.name.isNotEmpty && u.email.isNotEmpty)
                    Text(u.email, maxLines: 1, overflow: TextOverflow.ellipsis, style: KText.caption.copyWith(fontSize: 12, color: KColor.textMuted)),
                  const SizedBox(height: 4),
                  Text(
                    '${u.activeDays} active ${u.activeDays == 1 ? 'day' : 'days'} · ${u.meals} ${u.meals == 1 ? 'meal' : 'meals'} · ${u.workouts} ${u.workouts == 1 ? 'workout' : 'workouts'}',
                    style: KText.caption.copyWith(fontSize: 12, color: KColor.textSecondary),
                  ),
                ],
              ),
            ),
            const SizedBox(width: KSpacing.sm),
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                if (u.strip.isNotEmpty) AActivityStrip(counts: u.strip, cell: 5),
                const SizedBox(height: 6),
                Text(
                  '${segment.label} · ${_seen(u.lastSeen)}',
                  style: KText.caption.copyWith(fontSize: 11.5, color: KColor.textMuted),
                ),
              ],
            ),
            Icon(Icons.chevron_right_rounded, size: 20, color: KColor.textMuted),
          ],
        ),
      ),
    );
  }
}

// ─── One user ─────────────────────────────────────────────────────────────────

class _UserScreen extends StatefulWidget {
  const _UserScreen({required this.user, required this.days, required this.source, required this.now});
  final AdminUser user;
  final int days;
  final AdminAnalyticsSource source;
  final DateTime now;

  @override
  State<_UserScreen> createState() => _UserScreenState();
}

class _UserScreenState extends State<_UserScreen> {
  UserDetail? _detail;
  bool _missing = false;
  bool _failed = false;
  bool _everything = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final d = await widget.source.userDetail(widget.user.id, widget.days);
      if (!mounted) return;
      setState(() {
        _detail = d;
        _missing = d == null;
        _failed = false;
      });
    } catch (e) {
      debugPrint('[ANALYTICS] user detail failed: $e');
      if (mounted) setState(() => _failed = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final u = widget.user;
    final bottom = MediaQuery.paddingOf(context).bottom;
    final d = _detail;
    final Widget body;
    if (d == null && !_failed && !_missing) {
      body = const Center(child: KSpinner(size: 22));
    } else if (_missing) {
      body = Center(child: _None('This account no longer exists.'));
    } else if (d == null) {
      body = ListView(
        padding: const EdgeInsets.fromLTRB(KSpacing.p, 64, KSpacing.p, KSpacing.xxxl),
        children: [KErrorCard(title: "Couldn't load this person", message: 'Check your connection and try again.', onRetry: _load)],
      );
    } else {
      body = RefreshIndicator(
        onRefresh: _load,
        color: KColor.ink,
        backgroundColor: KColor.surface,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: EdgeInsets.fromLTRB(KSpacing.p, KSpacing.sm, KSpacing.p, KSpacing.xxxl + bottom),
          children: _detailChildren(d),
        ),
      );
    }
    return KPage(
      tone: KTone.neutral,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        scrolledUnderElevation: 0,
        elevation: 0,
        leading: IconButton(
          tooltip: 'Back',
          icon: Icon(Icons.arrow_back_rounded, color: KColor.textPrimary),
          onPressed: () => Navigator.of(context).pop(),
        ),
        title: Text(u.title, style: KText.h2, maxLines: 1, overflow: TextOverflow.ellipsis),
      ),
      body: body,
    );
  }

  List<Widget> _detailChildren(UserDetail d) {
    final u = widget.user;
    final now = widget.now;
    final period = 'last ${widget.days} days';
    final series = d.series;
    int sum(int Function(DayPoint p) f) => series.fold(0, (s, p) => s + f(p));
    final activeDays = series.where((p) => p.events > 0).length;
    final ageLabel = d.age == null ? 'Age not given' : (d.age! < 18 ? 'Teen' : 'Adult');
    final events = _everything ? d.timeline : d.timeline.where((e) => !e.isRoutine).toList();
    return [
      if (d.email.isNotEmpty) SelectableText(d.email, style: KText.body.copyWith(color: KColor.textSecondary)),
      const SizedBox(height: 2),
      Text(
        [
          if (d.signedUp != null) 'Joined ${shortDate(d.signedUp!)} ${d.signedUp!.year}',
          'seen ${_seen(u.lastSeen)}',
          if (u.appVersion != null) _versionLabel(u.appVersion),
        ].join(' · '),
        style: KText.caption.copyWith(color: KColor.textMuted),
      ),
      const SizedBox(height: KSpacing.md),
      Wrap(
        spacing: KSpacing.xs,
        runSpacing: KSpacing.xs,
        children: [
          KChip(u.segment(now).label),
          for (final p in d.providers) KChip(Audience.signInLabel(p)),
          KChip(ageLabel),
          if (d.goal != null && d.goal!.isNotEmpty) KChip(d.goal!),
          if (d.chatgpt) const KChip('ChatGPT linked'),
          if (d.shareFoods == false) const KChip('Not sharing foods'),
        ],
      ),
      ASection('This period', caption: period),
      AStatGrid(columns: 3, tiles: [
        AStatTile(label: 'Active days', value: '$activeDays'),
        AStatTile(label: 'Meals', value: thousands(sum((p) => p.meals))),
        AStatTile(label: 'Workouts', value: thousands(sum((p) => p.workouts))),
        AStatTile(label: 'Kyno', value: thousands(sum((p) => p.kyno))),
        AStatTile(label: 'AI requests', value: thousands(sum((p) => p.ai))),
        AStatTile(label: 'Errors', value: '${u.errors}'),
      ]),
      const SizedBox(height: KSpacing.md),
      _ChartCard(
        title: 'Activity per day',
        child: ADailyBars(
          title: 'Events per day',
          days: [for (final p in series) p.day],
          values: [for (final p in series) p.events],
          unit: 'event',
          readout: (i) {
            final p = series[i];
            return '${p.meals} ${p.meals == 1 ? 'meal' : 'meals'} · ${p.workouts} ${p.workouts == 1 ? 'workout' : 'workouts'} · ${p.kyno} Kyno';
          },
        ),
      ),
      const ASection('All time'),
      AStatGrid(columns: 3, tiles: [
        AStatTile(label: 'Days logged', value: thousands(d.daysLogged)),
        AStatTile(label: 'Workouts', value: thousands(d.workouts)),
        AStatTile(label: 'Achievements', value: thousands(d.achievements)),
        AStatTile(label: 'Kyno messages', value: thousands(d.kyno)),
        AStatTile(label: 'AI requests', value: thousands(d.aiRequests)),
        AStatTile(label: 'Foods shared', value: thousands(d.sharedFoods)),
      ]),
      if (d.firstEvent != null)
        Padding(
          padding: const EdgeInsets.only(top: KSpacing.sm, left: 4),
          child: Text(
            'First tracked ${shortDate(d.firstEvent!)} ${d.firstEvent!.year} · ${thousands(d.events)} events',
            style: KText.caption.copyWith(fontSize: 12, color: KColor.textMuted),
          ),
        ),
      const ASection('Builds and devices'),
      KCard(
        padding: const EdgeInsets.symmetric(horizontal: KSpacing.lg, vertical: KSpacing.xs),
        child: Column(
          children: [
            for (var i = 0; i < d.versions.length && i < 6; i++) ...[
              if (i > 0) const KHairline(),
              _KeyValueRow(
                _versionLabel(d.versions[i].label),
                _span(d.versions[i].firstAt, d.versions[i].lastAt),
              ),
            ],
            for (final dev in d.devices) ...[
              const KHairline(),
              _KeyValueRow(dev.label, dev.lastAt == null ? '' : 'last ${_seen(dev.lastAt)}'),
            ],
            if (d.versions.isEmpty && d.devices.isEmpty) _None('Nothing reported yet.'),
          ],
        ),
      ),
      const ASection('Errors'),
      KCard(
        padding: const EdgeInsets.symmetric(horizontal: KSpacing.lg, vertical: KSpacing.xs),
        child: d.errors.isEmpty
            ? _None('No errors from this person.')
            : Column(
                children: [
                  for (var i = 0; i < d.errors.length; i++) ...[
                    if (i > 0) const KHairline(),
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 10),
                      child: MergeSemantics(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              d.errors[i].type.contains(':') ? d.errors[i].type.split(':').last : d.errors[i].type,
                              style: KText.bodyMedium.copyWith(fontSize: 14, fontWeight: FontWeight.w600),
                            ),
                            const SizedBox(height: 2),
                            Text(d.errors[i].message, maxLines: 3, overflow: TextOverflow.ellipsis, style: KText.caption.copyWith(fontSize: 12.5, color: KColor.textSecondary)),
                            const SizedBox(height: 2),
                            Text(
                              '${_seen(d.errors[i].at)} · ${_versionLabel(d.errors[i].version)}',
                              style: KText.caption.copyWith(fontSize: 12, color: KColor.textMuted),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ],
              ),
      ),
      ASection(
        'Timeline',
        caption: _everything ? 'Every event, newest first.' : 'What they did, without app opens and tab switches.',
        trailing: KTextAction(
          _everything ? 'Key actions' : 'Everything',
          haptic: false,
          onTap: () => setState(() => _everything = !_everything),
        ),
      ),
      if (events.isEmpty)
        _None(_everything ? 'No events yet.' : 'Only app opens so far. Tap Everything to see them.')
      else
        ..._timeline(events),
    ];
  }

  List<Widget> _timeline(List<AppEvent> events) {
    final out = <Widget>[];
    final today = DateUtils.dateOnly(widget.now);
    DateTime? day;
    var group = <AppEvent>[];
    void flush() {
      if (day == null || group.isEmpty) return;
      final d = day;
      final label = d == today
          ? 'Today'
          : d == today.subtract(const Duration(days: 1))
              ? 'Yesterday'
              : dayDate(d);
      out
        ..add(Padding(
          padding: const EdgeInsets.only(left: 4, top: KSpacing.md, bottom: KSpacing.xs),
          child: Semantics(header: true, child: Text(label, style: KText.caption.copyWith(fontSize: 12.5, fontWeight: FontWeight.w600, color: KColor.textMuted))),
        ))
        ..add(KCard(
          padding: const EdgeInsets.symmetric(horizontal: KSpacing.lg, vertical: KSpacing.xs),
          child: Column(
            children: [
              for (var i = 0; i < group.length; i++) ...[
                if (i > 0) const KHairline(),
                _EventRow(event: group[i]),
              ],
            ],
          ),
        ));
    }

    for (final e in events) {
      final d = DateUtils.dateOnly(e.at);
      if (day != d) {
        flush();
        day = d;
        group = [];
      }
      group.add(e);
    }
    flush();
    return out;
  }
}

class _KeyValueRow extends StatelessWidget {
  const _KeyValueRow(this.label, this.value);
  final String label, value;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: MergeSemantics(
          child: Row(
            children: [
              Expanded(child: Text(label, maxLines: 2, overflow: TextOverflow.ellipsis, style: KText.body.copyWith(fontSize: 14))),
              const SizedBox(width: KSpacing.sm),
              Text(value, style: KText.caption.copyWith(fontSize: 12.5, color: KColor.textMuted)),
            ],
          ),
        ),
      );
}

class _EventRow extends StatelessWidget {
  const _EventRow({required this.event});
  final AppEvent event;

  static IconData _icon(String name) => switch (name) {
        'meal_logged' => Icons.restaurant_rounded,
        'meal_edited' => Icons.edit_rounded,
        'workout_started' || 'workout_finished' => Icons.fitness_center_rounded,
        'kyno_message_sent' || 'kyno_reply_reported' => Icons.chat_bubble_outline_rounded,
        'barcode_scanned' => Icons.qr_code_scanner_rounded,
        'share_opened' || 'share_exported' => Icons.ios_share_rounded,
        'widget_pinned' => Icons.widgets_outlined,
        'health_connected' => Icons.favorite_border_rounded,
        'targets_changed' => Icons.tune_rounded,
        'feedback_sent' => Icons.feedback_outlined,
        'sign_in' => Icons.login_rounded,
        'sign_out' => Icons.logout_rounded,
        'onboarding_step' || 'onboarding_done' => Icons.flag_outlined,
        'update_prompt_shown' || 'update_clicked' => Icons.system_update_rounded,
        'app_open' => Icons.power_settings_new_rounded,
        'screen_view' => Icons.tab_rounded,
        _ => Icons.circle_outlined,
      };

  @override
  Widget build(BuildContext context) {
    final e = event;
    final detail = e.detail;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: MergeSemantics(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 1),
              child: Icon(_icon(e.name), size: 16, color: KColor.textMuted),
            ),
            const SizedBox(width: KSpacing.sm),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(e.title, style: KText.bodyMedium.copyWith(fontSize: 14)),
                  if (detail != null) ...[
                    const SizedBox(height: 2),
                    Text(detail, style: KText.caption.copyWith(fontSize: 12, color: KColor.textMuted)),
                  ],
                ],
              ),
            ),
            const SizedBox(width: KSpacing.sm),
            Text(
              TimeOfDay.fromDateTime(e.at).format(context),
              style: KText.caption.copyWith(fontSize: 12, color: KColor.textMuted, fontFeatures: const [FontFeature.tabularFigures()]),
            ),
          ],
        ),
      ),
    );
  }
}
