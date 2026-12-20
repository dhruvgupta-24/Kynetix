import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:kynetix/services/shared_food_service.dart';

// Settings > Privacy & legal > "Add my new foods to the shared list".
// Saved per account on the phone and on the server (profiles.share_foods);
// whenever the two disagree, off wins.

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final pref = FoodSharingPreference.instance;
  final writes = <(String, bool)>[];

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    writes.clear();
    pref.clear();
    pref.writeOverride = (user, on) async {
      writes.add((user, on));
      return true;
    };
  });

  tearDown(() {
    pref.readOverride = null;
    pref.writeOverride = null;
    pref.clear();
  });

  Future<void> settle() => Future<void>.delayed(Duration.zero);

  test('on by default for a new account', () async {
    pref.readOverride = (_) async => true;
    await pref.loadForUser('u1');
    await settle();
    expect(pref.enabled.value, isTrue);
    expect(writes, isEmpty);
  });

  test('a "no" on the server (e.g. by email) turns it off on the phone', () async {
    pref.readOverride = (_) async => false;
    await pref.loadForUser('u1');
    await settle();
    expect(pref.enabled.value, isFalse);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('share_foods_v1_u1'), isFalse);
  });

  test('a "no" on the phone that never reached the server is sent again', () async {
    SharedPreferences.setMockInitialValues({'share_foods_v1_u1': false});
    pref.readOverride = (_) async => true;
    await pref.loadForUser('u1');
    await settle();
    expect(pref.enabled.value, isFalse);
    expect(writes, [('u1', false)]);
  });

  test('no answer from the server keeps the phone\'s choice', () async {
    SharedPreferences.setMockInitialValues({'share_foods_v1_u1': false});
    pref.readOverride = (_) async => null;
    await pref.loadForUser('u1');
    await settle();
    expect(pref.enabled.value, isFalse);
    expect(writes, isEmpty);
  });

  test('switching saves on the phone and sends it, per account', () async {
    pref.readOverride = (_) async => true;
    await pref.loadForUser('u1');
    await settle();
    expect(await pref.set(false), isTrue);
    expect(pref.enabled.value, isFalse);
    expect(writes.last, ('u1', false));

    pref.clear();
    await pref.loadForUser('u2');
    await settle();
    expect(pref.enabled.value, isTrue, reason: 'another account has its own choice');
  });

  test('signed out: nothing to switch', () async {
    expect(await pref.set(false), isFalse);
    expect(writes, isEmpty);
  });
}
