import 'package:flutter_test/flutter_test.dart';
import 'package:in_app_update/in_app_update.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:kynetix/services/play_update_service.dart';

// Play in-app updates: the decision table, and the run against a fake Play.

AppUpdateInfo info({
  UpdateAvailability availability = UpdateAvailability.updateAvailable,
  bool immediate = true,
  bool flexible = true,
  int code = 18,
  InstallStatus status = InstallStatus.unknown,
  int priority = 0,
  int? staleDays,
}) =>
    AppUpdateInfo(
      updateAvailability: availability,
      immediateUpdateAllowed: immediate,
      immediateAllowedPreconditions: null,
      flexibleUpdateAllowed: flexible,
      flexibleAllowedPreconditions: null,
      availableVersionCode: code,
      installStatus: status,
      packageName: 'com.kynetix.app',
      clientVersionStalenessDays: staleDays,
      updatePriority: priority,
    );

class FakePlay implements PlayUpdateApi {
  FakePlay(this.answer);
  AppUpdateInfo answer;
  AppUpdateResult flexibleResult = AppUpdateResult.success;
  AppUpdateResult immediateResult = AppUpdateResult.success;
  bool throwOnCheck = false;
  final calls = <String>[];

  @override
  Future<AppUpdateInfo> check() async {
    calls.add('check');
    if (throwOnCheck) throw Exception('Play unavailable');
    return answer;
  }

  @override
  Future<AppUpdateResult> flexible() async {
    calls.add('flexible');
    return flexibleResult;
  }

  @override
  Future<AppUpdateResult> immediate() async {
    calls.add('immediate');
    return immediateResult;
  }

  @override
  Future<void> complete() async => calls.add('complete');
}

void main() {
  final now = DateTime(2026, 12, 22, 12);

  group('decide', () {
    PlayUpdateAction d(AppUpdateInfo i, {int? declinedCode, DateTime? declinedAt, bool started = false}) =>
        PlayUpdateService.decide(i, declinedCode: declinedCode, declinedAt: declinedAt, startedImmediate: started, now: now);

    test('nothing new: nothing', () {
      expect(d(info(availability: UpdateAvailability.updateNotAvailable)), PlayUpdateAction.none);
      expect(d(info(availability: UpdateAvailability.unknown)), PlayUpdateAction.none);
    });

    test('an ordinary update is flexible', () {
      expect(d(info()), PlayUpdateAction.flexible);
      expect(d(info(priority: 3, staleDays: 20)), PlayUpdateAction.flexible);
    });

    test('high priority or long stale is immediate, when Play allows it', () {
      expect(d(info(priority: 4)), PlayUpdateAction.immediate);
      expect(d(info(priority: 5)), PlayUpdateAction.immediate);
      expect(d(info(staleDays: 21)), PlayUpdateAction.immediate);
      expect(d(info(priority: 5, immediate: false)), PlayUpdateAction.flexible);
      expect(d(info(priority: 5, immediate: false, flexible: false)), PlayUpdateAction.none);
    });

    test('a finished download only needs a restart', () {
      expect(d(info(status: InstallStatus.downloaded)), PlayUpdateAction.restart);
      expect(d(info(availability: UpdateAvailability.developerTriggeredUpdateInProgress, status: InstallStatus.downloaded)),
          PlayUpdateAction.restart);
    });

    test('an update under way: resume only an immediate one we started', () {
      final inProgress = info(availability: UpdateAvailability.developerTriggeredUpdateInProgress, status: InstallStatus.downloading);
      expect(d(inProgress), PlayUpdateAction.none, reason: 'a flexible download carries on by itself');
      expect(d(inProgress, started: true), PlayUpdateAction.immediate);
      expect(d(info(availability: UpdateAvailability.developerTriggeredUpdateInProgress, immediate: false), started: true), PlayUpdateAction.none);
    });

    test('"Not now" holds that version back for three days', () {
      expect(d(info(), declinedCode: 18, declinedAt: now.subtract(const Duration(days: 2))), PlayUpdateAction.none);
      expect(d(info(), declinedCode: 18, declinedAt: now.subtract(const Duration(days: 3))), PlayUpdateAction.flexible);
      expect(d(info(), declinedCode: 17, declinedAt: now.subtract(const Duration(hours: 1))), PlayUpdateAction.flexible,
          reason: 'a newer version asks again');
      expect(d(info(), declinedCode: 18, declinedAt: now.add(const Duration(days: 1))), PlayUpdateAction.flexible,
          reason: 'a clock that went backwards does not snooze forever');
      expect(d(info(priority: 5), declinedCode: 18, declinedAt: now), PlayUpdateAction.immediate,
          reason: 'urgent ignores the snooze');
    });
  });

  group('run', () {
    setUp(() => SharedPreferences.setMockInitialValues({}));

    PlayUpdateService service(FakePlay play, {String? installer = 'com.android.vending', bool playBuild = true, DateTime Function()? clock}) =>
        PlayUpdateService(api: play, installer: () async => installer, now: clock ?? () => now, playBuild: playBuild);

    test('only on Play builds that Google Play installed', () async {
      for (final (installer, playBuild) in [('com.android.vending', false), ('com.android.packageinstaller', true), (null, true)]) {
        final play = FakePlay(info());
        var ready = 0;
        await service(play, installer: installer, playBuild: playBuild).run(onReady: () => ready++);
        expect(play.calls, isEmpty, reason: '$installer / $playBuild');
        expect(ready, 0);
      }
    });

    test('flexible: Play downloads, then the app offers a restart', () async {
      final play = FakePlay(info());
      var ready = 0;
      final s = service(play);
      await s.run(onReady: () => ready++);
      expect(play.calls, ['check', 'flexible']);
      expect(ready, 1);
      await s.restart();
      expect(play.calls.last, 'complete');
    });

    test('"Not now" is remembered for that version', () async {
      final play = FakePlay(info())..flexibleResult = AppUpdateResult.userDeniedUpdate;
      var ready = 0;
      await service(play).run(onReady: () => ready++);
      expect(ready, 0);
      play.calls.clear();
      await service(play, clock: () => now.add(const Duration(days: 1))).run(onReady: () => ready++);
      expect(play.calls, ['check'], reason: 'asked Play, did not prompt again');
      play.calls.clear();
      await service(play, clock: () => now.add(const Duration(days: 4))).run(onReady: () => ready++);
      expect(play.calls, ['check', 'flexible']);
    });

    test('an immediate update started and left half way is resumed next time', () async {
      final play = FakePlay(info(priority: 5))..immediateResult = AppUpdateResult.userDeniedUpdate;
      await service(play).run(onReady: () {});
      expect(play.calls, ['check', 'immediate']);
      play
        ..answer = info(availability: UpdateAvailability.developerTriggeredUpdateInProgress, status: InstallStatus.downloading)
        ..calls.clear();
      await service(play).run(onReady: () {});
      expect(play.calls, ['check', 'immediate']);
    });

    test('a download that finished in the background offers a restart', () async {
      final play = FakePlay(info(status: InstallStatus.downloaded));
      var ready = 0;
      await service(play).run(onReady: () => ready++);
      expect(play.calls, ['check']);
      expect(ready, 1);
    });

    test('Play errors are swallowed; runs respect the minimum gap and never overlap', () async {
      final play = FakePlay(info())..throwOnCheck = true;
      var t = now;
      final s = service(play, clock: () => t);
      await s.run(onReady: () {});
      expect(play.calls, ['check']);
      play.throwOnCheck = false;
      t = now.add(const Duration(minutes: 10));
      await s.run(onReady: () {}, minGap: const Duration(minutes: 30));
      expect(play.calls, ['check'], reason: 'within the gap');
      t = now.add(const Duration(minutes: 31));
      await Future.wait([s.run(onReady: () {}, minGap: const Duration(minutes: 30)), s.run(onReady: () {})]);
      expect(play.calls.where((c) => c == 'check'), hasLength(2), reason: 'the overlapping second run is skipped');
    });
  });
}
