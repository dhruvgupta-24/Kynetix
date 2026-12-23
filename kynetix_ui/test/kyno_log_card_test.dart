import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kynetix/models/day_log.dart';
import 'package:kynetix/models/user_profile.dart';
import 'package:kynetix/screens/ai_coach_screen.dart';
import 'package:kynetix/screens/day_detail_screen.dart';
import 'package:kynetix/services/ai_coach_service.dart';
import 'package:kynetix/services/meal_photo_service.dart';
import 'package:kynetix/services/profile_service.dart';
import 'package:kynetix/services/user_session_coordinator.dart';
import 'package:kynetix/widgets/kyno_log_card.dart';
import 'package:image/image.dart' as img;
import 'package:shared_preferences/shared_preferences.dart';

import 'support/real_render.dart';

// Ask Kyno about food, get the answer, tap once, and it is in the diary for
// the meal it is time for, with the very numbers the answer gave.

const _reply = '```meal\n'
    '{"is_food": true, "title": "roti with dal", "items": ['
    '{"name": "roti", "count": 2, "unit": "piece", "grams": 70, "kcal": 999, "protein_g": 1, "carbs_g": 40, "fat_g": 2, "fiber_g": 5, "confidence": 0.9},'
    '{"name": "zorble stew", "count": null, "unit": "g", "grams": 150, "kcal": 160, "protein_g": 8, "carbs_g": 20, "fat_g": 5, "fiber_g": 4, "confidence": 0.4}]}\n'
    '```\n\n'
    "About **{{kcal}} kcal** and **{{protein}} g protein**. You'd still have {{kcal_left}} kcal left for dinner.";

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await loadRealFonts();
  });
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await UserSessionCoordinator.instance.clearAllUserServices();
    dayLogStore.clear();
    ProfileService.instance.currentUserProfile = const UserProfile(
      name: 'Dhruv',
      age: 25,
      gender: 'Male',
      height: 175,
      weight: 70,
      workoutDaysMin: 4,
      workoutDaysMax: 5,
      goal: kMaintenance,
    );
  });
  tearDown(() async {
    AiCoachService.debugReply = null;
    dayLogStore.clear();
    await UserSessionCoordinator.instance.clearAllUserServices();
  });

  MealSection now() => DayDetailScreen.getSectionForTimeAndDate(DateTime.now(), DateTime.now());
  List<MealEntry> logged() => logFor(DateTime.now()).allEntries.toList();

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 8; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
      await tester.pump(const Duration(milliseconds: 250));
    }
  }

  Future<void> ask(WidgetTester tester, String text) async {
    await tester.enterText(find.byType(TextField).first, text);
    await tester.pump();
    await tester.tap(find.bySemanticsLabel('Send message'));
    await tester.pump();
  }

  Future<void> open(WidgetTester tester, {double scale = 1, Uint8List? photo}) async {
    await pumpReal(
      tester,
      AiCoachScreen(key: UniqueKey(), dateKey: '', embedded: true, debugPhotos: [?photo]),
      textScale: scale,
      settle: false,
    );
    // The thread outlives the screen; each test starts a new one.
    final fresh = find.byTooltip('New chat');
    if (fresh.evaluate().isNotEmpty) await tester.tap(fresh);
    await tester.pump(const Duration(seconds: 2));
    await tester.pump(const Duration(seconds: 1));
  }

  String page(WidgetTester tester) => [
        for (final t in tester.widgetList<RichText>(find.byType(RichText))) t.text.toPlainText(),
      ].join('\n');

  testWidgets('one tap logs it with the numbers in the answer, and Undo takes it back', (tester) async {
    final pieces = StreamController<String>();
    AiCoachService.debugReply = (_, _, _) => pieces.stream;
    await open(tester);
    await ask(tester, 'how many calories in this, 2 roti and zorble stew');

    // The hidden part streams: dots and a truthful line, never the block.
    for (var i = 0; i < _reply.length; i += 40) {
      pieces.add(_reply.substring(i, (i + 40).clamp(0, _reply.length)));
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump(const Duration(milliseconds: 30));
      expect(page(tester), isNot(contains('is_food')));
      expect(page(tester), isNot(contains('{{')));
      if (i == 80) expect(find.text('Adding it up…'), findsOneWidget);
    }
    await tester.runAsync(pieces.close);
    await settle(tester);

    final card = tester.widget<KynoLogCard>(find.byType(KynoLogCard));
    final kcal = card.offer.result.calories.mid.round();
    expect(kcal, lessThan(500), reason: 'the app priced the roti itself, not with the 999 Kyno sent');
    expect(page(tester), contains('About $kcal kcal'));

    await tester.ensureVisible(find.text('Log to ${now().displayName}'));
    await tester.tap(find.text('Log to ${now().displayName}'));
    await settle(tester);
    expect(logged(), hasLength(1));
    expect(logged().single.section, now());
    expect(logged().single.calMid.round(), kcal);
    expect(find.text('Logged to ${now().displayName}'), findsOneWidget);
    expect(find.text('Log to ${now().displayName}'), findsNothing, reason: 'a second tap cannot log it twice');

    await tester.tap(find.text('Undo'));
    await settle(tester);
    expect(logged(), isEmpty);
    expect(find.text('Log to ${now().displayName}'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('another meal can be picked, and "log it" works said out loud', (tester) async {
    final heard = <List<Map<String, String>>>[];
    AiCoachService.debugReply = (_, history, _) {
      heard.add(history);
      return Stream.fromIterable([_reply]);
    };
    await open(tester);
    await ask(tester, '2 roti and zorble stew kitna hoga');
    await settle(tester);
    await ask(tester, 'yes, log it to breakfast');
    await settle(tester);
    expect(heard, hasLength(1), reason: 'no need to ask the AI for that');
    expect(logged().single.section, MealSection.breakfast);
    expect(find.textContaining('Logged to Breakfast,'), findsOneWidget);

    await ask(tester, 'make it 3 roti');
    await settle(tester);
    expect(heard.last.map((h) => h['content']).join(), contains('meal card: 2 roti, 150 g zorble stew'));
    expect(heard.last.map((h) => h['content']).join(), contains('logged to Breakfast'));

    await tester.ensureVisible(find.text('Other meal').last);
    await tester.tap(find.text('Other meal').last);
    await settle(tester);
    await tester.tap(find.bySemanticsLabel('Late night'));
    await settle(tester);
    expect(find.text('Log to Late night'), findsOneWidget);
  });

  group('a photo', () {
    final photo = Uint8List.fromList(img.encodeJpg(img.Image(width: 8, height: 8)));
    late List<String> asked;
    late List<int> photosToKyno;

    setUp(() {
      asked = [];
      photosToKyno = [];
    });
    tearDown(() => MealPhotoService.instance.invokeOverride = null);

    void plateReader(Object Function() answer) =>
        MealPhotoService.instance.invokeOverride = (body) async {
          // What the person wrote to Kyno never leaves with the photo.
          final said = ((body['messages'] as List).single['content'] as List).first as Map;
          expect(said['text'], MealPhotoService.userText);
          return answer();
        };
    void kyno(Stream<String> Function() answer) => AiCoachService.debugReply = (m, _, photos) {
          asked.add(m);
          photosToKyno.add(photos);
          return answer();
        };
    Map<String, Object> plate() => {
          'success': true,
          'response': _reply.substring(_reply.indexOf('{'), _reply.indexOf('\n```\n')),
        };

    Future<void> send(WidgetTester tester, String text) async {
      await open(tester, photo: photo);
      await ask(tester, text);
      await settle(tester);
    }

    testWidgets('of food is read and priced first; Kyno only adds the words', (tester) async {
      plateReader(plate);
      kyno(() => Stream.value('Fits well today.'));
      await send(tester, 'what do I log for this');
      final offer = tester.widget<KynoLogCard>(find.byType(KynoLogCard)).offer;
      expect(asked.single, contains("Total: ${offer.result.calories.mid.round()} kcal"));
      expect(asked.single, endsWith('what do I log for this'));
      expect(photosToKyno, [0], reason: 'the photo went to the plate reader, not along with the diary');
      expect(page(tester), contains('Fits well today.'));
      await tester.ensureVisible(find.text('Log to ${now().displayName}'));
      await tester.tap(find.text('Log to ${now().displayName}'));
      await settle(tester);
      expect(logged(), hasLength(1));
    });

    testWidgets('still gives the numbers and the button when Kyno is busy', (tester) async {
      plateReader(plate);
      kyno(() => Stream.error(Exception('busy')));
      await send(tester, '');
      expect(find.byType(KynoLogCard), findsOneWidget);
      expect(page(tester), contains("That's about"));
      expect(find.textContaining('back in the box'), findsNothing);
    });

    testWidgets('of anything else goes to Kyno as it is', (tester) async {
      plateReader(() => {'success': false, 'error': 'not_food'});
      kyno(() => Stream.value('That is a cable machine.'));
      await send(tester, 'what is this');
      expect(photosToKyno, [1]);
      expect(asked.single, 'what is this');
      expect(find.byType(KynoLogCard), findsNothing);
    });
  });

  testWidgets('a chat about a past day logs to that day', (tester) async {
    final day = DateTime.now().subtract(const Duration(days: 3));
    AiCoachService.debugReply = (_, _, _) => Stream.fromIterable([_reply]);
    await pumpReal(tester, AiCoachScreen(key: UniqueKey(), dateKey: dateKey(day)), settle: false);
    await ask(tester, '2 roti and zorble stew');
    await settle(tester);
    final button = find.textContaining(RegExp(r'^Log to .+, \d+ \w+$'));
    expect(button, findsOneWidget);
    await tester.ensureVisible(button);
    await tester.tap(button);
    await settle(tester);
    expect(logged(), isEmpty);
    expect(logFor(day).allEntries, hasLength(1));
  });

  testWidgets('no connection: the phone answers from its own table', (tester) async {
    AiCoachService.debugReply = (_, _, _) => Stream.error(const SocketException('offline'));
    await open(tester);
    await ask(tester, 'how many calories in 2 roti');
    await settle(tester);
    expect(find.byType(KynoLogCard), findsOneWidget);
    expect(page(tester), contains("That's about"));
    await ask(tester, 'I had 2 egg');
    await settle(tester);
    expect(page(tester), contains('From the food list on your phone'));
  });

  testWidgets('a food asked for by name is priced by the app, whatever the AI does', (tester) async {
    final sent = <String>[];
    AiCoachService.debugReply = (m, _, _) {
      sent.add(m);
      return Stream.value('Light and easy.'); // no block at all
    };
    await open(tester);
    await ask(tester, 'how many calories in 2 roti?');
    await settle(tester);
    final offer = tester.widget<KynoLogCard>(find.byType(KynoLogCard)).offer;
    expect(sent.single, contains('Total: ${offer.result.calories.mid.round()} kcal'));
    expect(sent.single, contains('looked up the food I ask about'));
    expect(offer.text, '2 roti');
  });

  testWidgets('an ordinary answer has no card, and big text fits', (tester) async {
    AiCoachService.debugReply = (m, _, _) => Stream.fromIterable([m.contains('roti') ? _reply : 'Sleep more.']);
    await open(tester, scale: 2);
    await ask(tester, 'why am I tired');
    await settle(tester);
    expect(find.byType(KynoLogCard), findsNothing);
    await ask(tester, '2 roti and zorble stew');
    await settle(tester);
    expect(find.byType(KynoLogCard), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
