import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:token_bar/app/theme.dart';
import 'package:token_bar/demo/demo_data.dart';
import 'package:token_bar/floating/floating_state.dart';
import 'package:token_bar/l10n/app_localizations.dart';
import 'package:token_bar/services/desktop.dart';
import 'package:token_bar/services/history_store.dart';
import 'package:token_bar/services/home_widget_bridge.dart';
import 'package:token_bar/services/notifier.dart';
import 'package:token_bar/services/persistence.dart';
import 'package:token_bar/state/app_controller.dart';
import 'package:token_bar/state/settings.dart';
import 'package:token_bar/state/update_controller.dart';
import 'package:token_bar/ui/pages/settings_page.dart';
import 'package:tokenbar_core/tokenbar_core.dart';

class _SpyDesktop extends DesktopIntegration {
  final toggles = <bool>[];
  final states = <FloatingPayload>[];

  @override
  Future<void> setFloatingWidgetEnabled(bool enabled) async => toggles.add(enabled);

  @override
  Future<void> updateFloatingState(FloatingPayload payload) async => states.add(payload);
}

void main() {
  test('floating widget settings default to on, round-trip and tolerate older files', () {
    expect(AppSettings.defaults().floatingWidgetEnabled, isTrue);
    expect(AppSettings.defaults().floatingDock, '');
    expect(AppSettings.fromJson(const {}).floatingWidgetEnabled, isTrue);

    final off = AppSettings.defaults().copyWith(
      floatingWidgetEnabled: false,
      floatingDock: 'left@0.25',
    );
    final decoded = AppSettings.fromJson(off.toJson());
    expect(decoded.floatingWidgetEnabled, isFalse);
    expect(decoded.floatingDock, 'left@0.25');

    final garbage = AppSettings.fromJson(const {
      'floatingWidgetEnabled': 'yes',
      'floatingDock': 42,
    });
    expect(garbage.floatingWidgetEnabled, isTrue);
    expect(garbage.floatingDock, '');
  });

  test('FloatingPayload survives encode/decode', () {
    final payload = FloatingPayload(
      snapshots: [
        UsageSnapshot(
          accountId: 'a1',
          providerId: 'zai',
          fetchedAt: DateTime.utc(2026, 12, 27, 8),
          accountLabel: 'GLM',
          windows: [
            RateWindow(
              id: 'session',
              label: '5-hour',
              usedPercent: 46,
              resetsAt: DateTime.utc(2026, 12, 27, 12),
            ),
          ],
          credits: const [
            Credits(id: 'zai-pkg-1', label: '体验包', used: 2675660, limit: 5000000, unit: 'tokens'),
          ],
        ),
      ],
      language: AppLanguage.zh,
      themeMode: ThemeMode.dark,
      updatedAt: DateTime.utc(2026, 12, 27, 8, 5),
      place: 'right@0.5',
    );
    final decoded = FloatingPayload.tryDecode(payload.encode())!;
    expect(decoded.language, AppLanguage.zh);
    expect(decoded.themeMode, ThemeMode.dark);
    expect(decoded.place, 'right@0.5');
    expect(decoded.updatedAt, DateTime.utc(2026, 12, 27, 8, 5));
    expect(decoded.snapshots.single.accountLabel, 'GLM');
    expect(decoded.snapshots.single.windows.single.remainingPercent, 54);
    expect(decoded.snapshots.single.credits.single.unit, 'tokens');

    expect(FloatingPayload.tryDecode(null), isNull);
    expect(FloatingPayload.tryDecode(''), isNull);
    expect(FloatingPayload.tryDecode('{not json'), isNull);
    expect(FloatingPayload.tryDecode('{"snapshots": 3}'), isNull);
  });

  test('toggling the setting tells the desktop layer; dock moves are pushed back', () async {
    final demo = DemoData(DateTime(2026, 12, 24, 12));
    final desktop = _SpyDesktop();
    final controller = AppController(
      persistence: await Persistence.openDemo(),
      historyStore: HistoryStore.demo(demo.history),
      desktop: desktop,
      notifier: Notifier(),
      homeWidget: HomeWidgetBridge(),
    )..initDemo(demo);
    addTearDown(controller.dispose);

    // Demo mode never mirrors state to a floating window.
    expect(desktop.states, isEmpty);

    await controller.updateSettings(controller.settings.copyWith(floatingWidgetEnabled: false));
    expect(desktop.toggles, [false]);
    await controller.updateSettings(
      controller.settings.copyWith(floatingWidgetEnabled: false, themeMode: ThemeMode.dark),
    );
    expect(desktop.toggles, [false]);
  });

  Future<(AppController, _SpyDesktop)> pumpSettings(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1200, 1800) * 2;
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);

    final demo = DemoData(DateTime(2026, 10, 24, 12));
    final desktop = _SpyDesktop();
    final controller = AppController(
      persistence: await Persistence.openDemo(),
      historyStore: HistoryStore.demo(demo.history),
      desktop: desktop,
      notifier: Notifier(),
      homeWidget: HomeWidgetBridge(),
    )..initDemo(demo);
    final updates = UpdateController(
      readSettings: AppSettings.defaults,
      saveSettings: (_) async {},
      versionLoader: () async => '1.0.0',
    );
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<AppController>.value(value: controller),
          ChangeNotifierProvider<UpdateController>.value(value: updates),
        ],
        child: MaterialApp(
          theme: AppTheme.light(),
          locale: const Locale('en'),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: [
            AppLocalizations.delegate,
            ...GlobalMaterialLocalizations.delegates,
          ],
          home: const SettingsPage(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return (controller, desktop);
  }

  testWidgets('Windows settings offer the desktop floating widget switch', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    final (controller, desktop) = await pumpSettings(tester);

    final tile = find.text('Desktop floating widget');
    await tester.ensureVisible(tile);
    expect(controller.settings.floatingWidgetEnabled, isTrue);

    await tester.tap(tile);
    await tester.pumpAndSettle();
    expect(controller.settings.floatingWidgetEnabled, isFalse);
    expect(desktop.toggles, [false]);

    await tester.tap(tile);
    await tester.pumpAndSettle();
    expect(controller.settings.floatingWidgetEnabled, isTrue);
    expect(desktop.toggles, [false, true]);

    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('the floating widget switch is Windows-only', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    final (controller, _) = await pumpSettings(tester);
    expect(find.text('Desktop floating widget'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
    debugDefaultTargetPlatformOverride = null;
  });
}
