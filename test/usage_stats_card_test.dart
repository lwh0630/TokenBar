import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:token_bar/app/theme.dart';
import 'package:token_bar/l10n/app_localizations.dart';
import 'package:token_bar/services/history_store.dart';
import 'package:token_bar/services/usage_stats_store.dart';
import 'package:token_bar/services/desktop.dart';
import 'package:token_bar/services/home_widget_bridge.dart';
import 'package:token_bar/services/notifier.dart';
import 'package:token_bar/services/persistence.dart';
import 'package:token_bar/state/app_controller.dart';
import 'package:token_bar/ui/widgets/usage_stats_card.dart';
import 'package:tokenbar_core/tokenbar_core.dart';

const _zh = Locale('zh', 'CN');
const _en = Locale('en', 'US');

// Wednesday afternoon; all readings fall into the same day and week.
final _now = DateTime(2026, 12, 23, 15);

UsageCounter tokens(String key, String label, double value) => UsageCounter(
  key: key,
  label: label,
  kind: UsageCounterKind.remaining,
  value: value,
  unit: 'tokens',
);

UsageCounter counts(double value) => UsageCounter(
  key: 'minimax-usage-general-interval',
  label: '区间 · general',
  kind: UsageCounterKind.remaining,
  value: value,
);

UsageSnapshot snapshot(String providerId, DateTime at, List<UsageCounter> counters) =>
    UsageSnapshot(accountId: 'a', providerId: providerId, fetchedAt: at, usageCounters: counters);

Future<AppController> _controller(UsageStatsStore store) async => AppController(
  persistence: await Persistence.openDemo(),
  historyStore: HistoryStore.demo(const []),
  usageStatsStore: store,
  desktop: DesktopIntegration(),
  notifier: Notifier(),
  homeWidget: HomeWidgetBridge(),
  clock: () => _now,
);

Future<void> _pump(WidgetTester tester, {required Widget card, Locale locale = _zh}) async {
  tester.view.physicalSize = const Size(900, 1200);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      theme: AppTheme.light(),
      locale: locale,
      supportedLocales: AppLocalizations.supportedLocales,
      localizationsDelegates: [AppLocalizations.delegate, ...GlobalMaterialLocalizations.delegates],
      home: Scaffold(
        body: SingleChildScrollView(padding: const EdgeInsets.all(16), child: card),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('counter lanes show 今日/本周/累计 with their unit (zh)', (tester) async {
    final store = UsageStatsStore.inMemory();
    await store.record([
      snapshot('zai', _now.subtract(const Duration(hours: 2)), [
        tokens('p1', '体验包', 10000),
        counts(80),
      ]),
      snapshot('zai', _now.subtract(const Duration(hours: 1)), [
        tokens('p1', '体验包', 7000),
        counts(60),
      ]),
      snapshot('zai', _now.subtract(const Duration(minutes: 30)), [
        tokens('p1', '体验包', 6500),
        counts(55),
      ]),
    ]);
    final controller = await _controller(store);
    addTearDown(controller.dispose);
    final latest = snapshot('zai', _now.subtract(const Duration(minutes: 30)), [
      tokens('p1', '体验包', 6500),
      counts(55),
    ]);

    await _pump(
      tester,
      card: UsageStatsCard(controller: controller, snapshot: latest, now: _now),
    );

    expect(find.text('用量统计'), findsOneWidget);
    expect(find.text('今日'), findsOneWidget);
    expect(find.text('本周'), findsOneWidget);
    expect(find.text('累计'), findsOneWidget);
    // Package tokens: 10000 → 7000 → 6500, i.e. 3,000 + 500.
    expect(find.text('3,500'), findsNWidgets(3));
    expect(find.text('tokens'), findsOneWidget); // lane unit caption
    // The MiniMax count lane: 80 → 60 → 55 = 25, with the neutral unit.
    expect(find.text('区间 · general'), findsOneWidget);
    expect(find.text('25'), findsNWidgets(3));
    expect(find.text('计数'), findsOneWidget);
    // Tracking note with the first-snapshot date.
    expect(find.textContaining('自本地首次快照起累计'), findsOneWidget);
    expect(find.textContaining('12-23'), findsOneWidget);
  });

  testWidgets('english labels, neutral unit and translated lane labels', (tester) async {
    final store = UsageStatsStore.inMemory();
    await store.record([
      snapshot('minimax', _now.subtract(const Duration(hours: 2)), [counts(80)]),
      snapshot('minimax', _now.subtract(const Duration(hours: 1)), [counts(30)]),
    ]);
    final controller = await _controller(store);
    addTearDown(controller.dispose);
    final latest = snapshot('minimax', _now.subtract(const Duration(hours: 1)), [counts(30)]);

    await _pump(
      tester,
      locale: _en,
      card: UsageStatsCard(controller: controller, snapshot: latest, now: _now),
    );

    expect(find.text('Usage stats'), findsOneWidget);
    expect(find.text('Today'), findsOneWidget);
    expect(find.text('This week'), findsOneWidget);
    expect(find.text('All time'), findsOneWidget);
    expect(find.text('Interval · general'), findsOneWidget);
    expect(find.text('count'), findsOneWidget); // neutral unit, never "tokens"
    expect(find.text('50'), findsNWidgets(3));
  });

  testWidgets('a provider without counters or per-model data says so honestly', (tester) async {
    final store = UsageStatsStore.inMemory();
    final controller = await _controller(store);
    addTearDown(controller.dispose);
    // DeepSeek reports a money balance only — no token statistics exist.
    final snapshot = UsageSnapshot(
      accountId: 'a',
      providerId: 'deepseek',
      fetchedAt: _now,
    );

    await _pump(
      tester,
      card: UsageStatsCard(controller: controller, snapshot: snapshot, now: _now),
    );

    expect(find.text('无 token 用量统计（未获取到绝对计数或分模型数据）'), findsOneWidget);
    expect(find.text('今日'), findsNothing);
  });
}
