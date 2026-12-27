import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:token_bar/app/theme.dart';
import 'package:token_bar/floating/floating_controller.dart';
import 'package:token_bar/floating/floating_geometry.dart';
import 'package:token_bar/floating/floating_state.dart';
import 'package:token_bar/floating/floating_view.dart';
import 'package:token_bar/l10n/app_localizations.dart';
import 'package:token_bar/state/settings.dart' show AppLanguage;
import 'package:tokenbar_core/tokenbar_core.dart';

class _FakeDriver implements FloatingWindowDriver {
  Rect area = const Rect.fromLTWH(0, 0, 1920, 1040);
  Offset cursor = const Offset(-500, -500);
  final bounds = <Rect>[];

  @override
  Future<void> setBounds(Rect bounds) async => this.bounds.add(bounds);

  @override
  Future<Offset> cursorPosition() async => cursor;

  @override
  Future<Rect> workAreaAt(Offset point) async => area;

  @override
  Future<void> show() async {}

  @override
  Future<void> close() async {}
}

void main() {
  final now = DateTime(2026, 12, 27, 16, 0);
  final snapshots = [
    UsageSnapshot(
      accountId: 'a1',
      providerId: 'claude',
      fetchedAt: now.subtract(const Duration(minutes: 5)),
      accountLabel: 'Claude work',
      plan: 'pro',
      windows: [
        RateWindow(
          id: RateWindow.sessionId,
          label: '5-hour',
          usedPercent: 30,
          resetsAt: now.add(const Duration(hours: 2, minutes: 5)),
        ),
        RateWindow(
          id: RateWindow.weeklyId,
          label: 'Weekly',
          usedPercent: 92,
          resetsAt: now.add(const Duration(days: 2)),
        ),
      ],
      credits: const [
        Credits(id: 'codex-credits', label: 'Credits', balance: 12.5, currency: 'USD'),
      ],
    ),
  ];
  final payload = FloatingPayload(
    snapshots: snapshots,
    language: AppLanguage.en,
    themeMode: ThemeMode.dark,
    updatedAt: now.subtract(const Duration(minutes: 5)),
  );

  Future<void> pumpView(
    WidgetTester tester,
    FloatingController controller, {
    required VoidCallback onRefresh,
    required VoidCallback onOpenMain,
    required VoidCallback onHide,
  }) async {
    tester.view.physicalSize = const Size(340, 460);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.dark(),
        locale: const Locale('en'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: [
          AppLocalizations.delegate,
          ...GlobalMaterialLocalizations.delegates,
        ],
        home: Scaffold(
          body: FloatingView(
            controller: controller,
            payload: payload,
            now: now,
            onRefresh: onRefresh,
            onOpenMain: onOpenMain,
            onHide: onHide,
          ),
        ),
      ),
    );
  }

  testWidgets('handle stays a handle until hovered, then shows quota details', (tester) async {
    final driver = _FakeDriver();
    var refresh = 0;
    var open = 0;
    var hide = 0;
    final controller = FloatingController(
      driver: driver,
      initialPanelHeight: FloatingPanelMetrics.heightFor(snapshots),
    );
    addTearDown(controller.dispose);
    await controller.start();
    await pumpView(
      tester,
      controller,
      onRefresh: () => refresh++,
      onOpenMain: () => open++,
      onHide: () => hide++,
    );
    await tester.pump();

    // Collapsed: no account details are mounted.
    expect(find.text('Claude work'), findsNothing);

    // Cursor over the handle: the panel opens after the hover delay.
    driver.cursor = const Offset(1910, 520);
    await tester.pump(const Duration(milliseconds: 130));
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pump(const Duration(milliseconds: 130));
    await tester.pump();
    expect(controller.expanded, isTrue);
    expect(find.text('Claude work'), findsOneWidget);
    expect(find.text('70%'), findsOneWidget);
    expect(find.text('8%'), findsOneWidget);
    expect(find.text('5-hour'), findsOneWidget);
    expect(find.text('Weekly'), findsOneWidget);
    expect(find.textContaining('Resets in 2h 5m'), findsOneWidget);

    await tester.tap(find.byIcon(Icons.refresh));
    await tester.pump();
    await tester.tap(find.byIcon(Icons.open_in_new));
    await tester.pump();
    await tester.tap(find.byIcon(Icons.close));
    await tester.pump();
    expect(refresh, 1);
    expect(open, 1);
    expect(hide, 1);

    // Cursor leaves: the panel collapses back into the handle.
    driver.cursor = const Offset(100, 100);
    await tester.pump(const Duration(milliseconds: 130));
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pumpAndSettle();
    expect(controller.expanded, isFalse);
    expect(find.text('Claude work'), findsNothing);
  });

  testWidgets('dragging the handle moves the widget and reports the new place', (tester) async {
    final driver = _FakeDriver();
    final places = <String>[];
    final controller = FloatingController(
      driver: driver,
      initialPanelHeight: FloatingPanelMetrics.heightFor(snapshots),
      onPlaceChanged: places.add,
    );
    addTearDown(controller.dispose);
    await controller.start();
    await pumpView(tester, controller, onRefresh: () {}, onOpenMain: () {}, onHide: () {});
    await tester.pump();
    expect(controller.bounds, const Rect.fromLTWH(1900, 488, 20, 64));

    // The cursor rests on the handle, then travels 1000px left and 50px up.
    driver.cursor = const Offset(1910, 520);
    final gesture = await tester.startGesture(tester.getCenter(find.byType(FloatingView)));
    await tester.pump();
    driver.cursor = const Offset(910, 470);
    await gesture.moveBy(const Offset(-10, 0));
    await tester.pump();
    await tester.pump();
    expect(controller.dragging, isTrue);
    expect(controller.expanded, isFalse);
    expect(controller.bounds, const Rect.fromLTWH(900, 438, 20, 64));

    await gesture.up();
    await tester.pump();
    await tester.pump();

    expect(controller.dragging, isFalse);
    expect(controller.place, const FloatingFree(Offset(900, 438)));
    expect(places, ['free@900,438']);
  });
}
