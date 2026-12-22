import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:in_app_update/in_app_update.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../config/distribution.dart';
import 'analytics_service.dart';
import 'update_check_service.dart';

// ─── PlayUpdateService ────────────────────────────────────────────────────────
// Play builds that Google Play installed: asks Play whether a newer version
// is out and offers it through Play's own in-app update flow. Website APKs
// use UpdateCheckService instead; installs from anywhere else get nothing,
// because Play can't update them.
//
// What happens (decide, below):
// - Usually a flexible update: Play's own "Update available" dialog, the
//   download runs in the background, and when it is done the app offers
//   "Restart to update".
// - An urgent one (Play update priority 4 or 5, set per release with
//   tool/play/publish.py --priority, or 21+ days behind): Play's full-screen
//   immediate update.
// - "Not now" holds that version back for 3 days.
// - A download that finished earlier is offered for restart on the next
//   launch, and an immediate update cut off half way is resumed.

/// What to do about what Play reported.
enum PlayUpdateAction { none, flexible, immediate, restart }

/// The Play in-app update calls, behind an interface so tests can fake Play.
abstract class PlayUpdateApi {
  Future<AppUpdateInfo> check();
  Future<AppUpdateResult> immediate();
  Future<AppUpdateResult> flexible();
  Future<void> complete();
}

class _PlayApi implements PlayUpdateApi {
  const _PlayApi();
  @override
  Future<AppUpdateInfo> check() => InAppUpdate.checkForUpdate();
  @override
  Future<AppUpdateResult> immediate() => InAppUpdate.performImmediateUpdate();
  @override
  Future<AppUpdateResult> flexible() => InAppUpdate.startFlexibleUpdate();
  @override
  Future<void> complete() => InAppUpdate.completeFlexibleUpdate();
}

class PlayUpdateService {
  PlayUpdateService({
    PlayUpdateApi? api,
    Future<String?> Function()? installer,
    DateTime Function()? now,
    bool? playBuild,
  })  : _api = api ?? const _PlayApi(),
        _installer = installer ?? UpdateCheckService.installerPackage,
        _now = now ?? DateTime.now,
        _playBuild = playBuild ?? (!kSideload && !kIsWeb && defaultTargetPlatform == TargetPlatform.android);

  static final PlayUpdateService instance = PlayUpdateService();

  /// Play's update priority (0 to 5) at or above which the update is
  /// immediate.
  static const urgentPriority = 4;

  /// Days Play has known about an update after which it is immediate.
  static const staleDays = 21;

  /// How long "Not now" holds a version back.
  static const remindAfter = Duration(days: 3);

  static const _declinedKey = 'play_update_declined';
  static const _immediateKey = 'play_update_immediate';

  final PlayUpdateApi _api;
  final Future<String?> Function() _installer;
  final DateTime Function() _now;
  final bool _playBuild;
  Future<bool>? _active;
  bool _running = false;
  DateTime? _lastRun;

  /// A Play build that Google Play installed. Asked once.
  Future<bool> isActive() => _active ??= () async {
        if (!_playBuild) return false;
        try {
          return await _installer() == UpdateCheckService.playStore;
        } catch (_) {
          return false;
        }
      }();

  /// The decision, pure. [declinedCode] and [declinedAt] are the version the
  /// person last turned down and when; [startedImmediate] says the app
  /// itself started an immediate update that has not finished.
  static PlayUpdateAction decide(
    AppUpdateInfo info, {
    int? declinedCode,
    DateTime? declinedAt,
    bool startedImmediate = false,
    required DateTime now,
  }) {
    if (info.installStatus == InstallStatus.downloaded) return PlayUpdateAction.restart;
    // An update already under way. Play requires resuming an immediate one
    // the person left half way; a flexible download just carries on (Play
    // reports both the same way, so only resume what we started).
    if (info.updateAvailability == UpdateAvailability.developerTriggeredUpdateInProgress) {
      return startedImmediate && info.immediateUpdateAllowed ? PlayUpdateAction.immediate : PlayUpdateAction.none;
    }
    if (info.updateAvailability != UpdateAvailability.updateAvailable) return PlayUpdateAction.none;
    final urgent = info.updatePriority >= urgentPriority || (info.clientVersionStalenessDays ?? 0) >= staleDays;
    if (urgent && info.immediateUpdateAllowed) return PlayUpdateAction.immediate;
    if (!info.flexibleUpdateAllowed) return PlayUpdateAction.none;
    final snoozed = declinedAt != null &&
        declinedCode == info.availableVersionCode &&
        !now.isBefore(declinedAt) &&
        now.difference(declinedAt) < remindAfter;
    return snoozed ? PlayUpdateAction.none : PlayUpdateAction.flexible;
  }

  /// Asks Play and acts. [onReady] runs when an update has downloaded and
  /// only a restart is left; show the person a way to call [restart].
  /// Skipped when the last run was under [minGap] ago. Never throws; at most
  /// one run at a time.
  Future<void> run({required void Function() onReady, Duration minGap = Duration.zero}) async {
    final last = _lastRun;
    if (_running || (last != null && _now().difference(last) < minGap)) return;
    _running = true;
    _lastRun = _now();
    try {
      if (!await isActive()) return;
      final info = await _api.check();
      final prefs = await SharedPreferences.getInstance();
      if (info.updateAvailability == UpdateAvailability.updateNotAvailable) await prefs.remove(_immediateKey);
      final declined = (prefs.getString(_declinedKey) ?? '').split('@');
      final declinedCode = declined.length == 2 ? int.tryParse(declined[0]) : null;
      final declinedMs = declined.length == 2 ? int.tryParse(declined[1]) : null;
      final action = decide(
        info,
        declinedCode: declinedCode,
        declinedAt: declinedMs == null ? null : DateTime.fromMillisecondsSinceEpoch(declinedMs),
        startedImmediate: prefs.getBool(_immediateKey) ?? false,
        now: _now(),
      );
      final code = info.availableVersionCode ?? 0;
      switch (action) {
        case PlayUpdateAction.none:
          return;
        case PlayUpdateAction.restart:
          onReady();
        case PlayUpdateAction.immediate:
          AnalyticsService.instance.track('update_prompt_shown', {'kind': 'play_immediate', 'version_code': code});
          await prefs.setBool(_immediateKey, true);
          final r = await _api.immediate();
          if (r == AppUpdateResult.success) {
            AnalyticsService.instance.track('update_clicked', {'kind': 'play_immediate', 'version_code': code});
          }
        case PlayUpdateAction.flexible:
          AnalyticsService.instance.track('update_prompt_shown', {'kind': 'play_flexible', 'version_code': code});
          final r = await _api.flexible();
          if (r == AppUpdateResult.userDeniedUpdate) {
            await prefs.setString(_declinedKey, '$code@${_now().millisecondsSinceEpoch}');
          } else if (r == AppUpdateResult.success) {
            // The download has finished when the flexible flow returns.
            AnalyticsService.instance.track('update_clicked', {'kind': 'play_flexible', 'version_code': code});
            onReady();
          }
      }
    } catch (e) {
      debugPrint('[PLAY_UPDATE] skipped: $e');
    } finally {
      _running = false;
    }
  }

  /// Installs the downloaded update; Play restarts the app.
  Future<void> restart() async {
    try {
      await _api.complete();
    } catch (e) {
      debugPrint('[PLAY_UPDATE] restart failed: $e');
    }
  }
}
