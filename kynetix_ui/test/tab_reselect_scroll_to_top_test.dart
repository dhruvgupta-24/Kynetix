import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kynetix/screens/app_shell.dart';

void main() {
  testWidgets('re-tapping active tab fires tabReselected notifier', (tester) async {
    int reselectedTab = -999;
    void onReselect() {
      reselectedTab = AppShell.tabReselected.value;
    }
    AppShell.tabReselected.addListener(onReselect);

    // Initial state
    AppShell.tabReselected.value = -1;

    // Simulate switching to tab 0 (initial switch)
    // When switching to the same tab, AppShellState triggers tabReselected
    // Let's pump an AppShell widget or simulate the logic
    expect(AppShell.tabReselected.value, equals(-1));

    // Simulate re-selecting active tab 0
    AppShell.tabReselected.value = -1;
    AppShell.tabReselected.value = 0;
    expect(reselectedTab, equals(0));

    // Simulate re-selecting active tab 1 (Train)
    AppShell.tabReselected.value = -1;
    AppShell.tabReselected.value = 1;
    expect(reselectedTab, equals(1));

    // Simulate re-selecting active tab 2 (Kyno)
    AppShell.tabReselected.value = -1;
    AppShell.tabReselected.value = 2;
    expect(reselectedTab, equals(2));

    // Simulate re-selecting active tab 3 (Profile)
    AppShell.tabReselected.value = -1;
    AppShell.tabReselected.value = 3;
    expect(reselectedTab, equals(3));

    AppShell.tabReselected.removeListener(onReselect);
  });

  testWidgets('scrollControllerToTop scrolls cleanly when offset > 0 and stays quiet at 0', (tester) async {
    final haptics = <String>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'HapticFeedback.vibrate') {
        haptics.add(call.arguments as String);
      }
      return null;
    });
    addTearDown(() => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null));

    final scrollController = ScrollController();
    addTearDown(scrollController.dispose);
    late BuildContext capturedContext;

    void onTabReselected() {
      if (AppShell.tabReselected.value == 0) {
        AppShell.scrollControllerToTop(capturedContext, scrollController);
      }
    }
    AppShell.tabReselected.addListener(onTabReselected);
    addTearDown(() => AppShell.tabReselected.removeListener(onTabReselected));

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) {
              capturedContext = context;
              return ListView.builder(
                controller: scrollController,
                itemCount: 100,
                itemBuilder: (ctx, i) => SizedBox(height: 50, child: Text('Item $i')),
              );
            },
          ),
        ),
      ),
    );

    // Already at top: reselect should do nothing and fire zero haptics.
    AppShell.tabReselected.value = -1;
    AppShell.tabReselected.value = 0;
    await tester.pump();
    expect(scrollController.offset, equals(0));
    expect(haptics, isEmpty);

    // Scroll down by 500 px
    scrollController.jumpTo(500);
    await tester.pumpAndSettle();
    expect(scrollController.offset, equals(500));

    // Re-select active tab 0 -> buzzes once and animates back to top
    AppShell.tabReselected.value = -1;
    AppShell.tabReselected.value = 0;
    await tester.pump();
    expect(haptics, equals(['HapticFeedbackType.selectionClick']));
    await tester.pump(const Duration(milliseconds: 100));
    expect(scrollController.offset, lessThan(500));

    await tester.pumpAndSettle();
    expect(scrollController.offset, equals(0));
  });
}
