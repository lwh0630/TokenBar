import 'dart:async';
import 'dart:math';
import 'dart:ui' show Locale, PlatformDispatcher;

import 'package:flutter/foundation.dart';
import 'package:tokenbar_core/tokenbar_core.dart';

import '../demo/demo_data.dart';
import '../floating/floating_state.dart';
import '../l10n/app_locale.dart';
import '../l10n/app_localizations.dart';
import '../services/desktop.dart';
import '../services/history_store.dart';
import '../services/home_widget_bridge.dart';
import '../services/notifier.dart';
import '../services/persistence.dart';
import '../services/quota_alerts.dart';
import '../services/system_proxy.dart';
import '../services/usage_stats_store.dart';
import 'codex_reset_credits_controller.dart';
import 'settings.dart';

class AppController extends ChangeNotifier {
  AppController({
    required this.persistence,
    required this.historyStore,
    UsageStatsStore? usageStatsStore,
    required this.desktop,
    required this.notifier,
    required this.homeWidget,
    UsageProvider? Function(String providerId)? providerLookup,
    DateTime Function()? clock,
    this._codexResetService = const CodexResetService(createClient: createProviderClient),
  }) : _providerLookup = providerLookup ?? ProviderRegistry.instance.byId,
       _clock = clock ?? DateTime.now,
       usageStatsStore = usageStatsStore ?? UsageStatsStore.inMemory(),
       _trayAccountOrder = persistence.loadTrayAccountOrder();

  /// Resolves a provider by id (injectable for tests).
  final UsageProvider? Function(String providerId) _providerLookup;
  final DateTime Function() _clock;
  final CodexResetService _codexResetService;

  final Persistence persistence;
  final HistoryStore historyStore;
  final UsageStatsStore usageStatsStore;
  final DesktopIntegration desktop;
  final Notifier notifier;
  final HomeWidgetBridge homeWidget;

  AppSettings settings = AppSettings.defaults();
  List<AccountConfig> accounts = [];
  final Map<String, UsageSnapshot> _snapshots = {};
  bool refreshing = false;
  DateTime? lastRefresh;
  String? syncError;

  /// Ticks for countdown labels.
  final ValueNotifier<DateTime> now = ValueNotifier(DateTime.now());

  /// Locale in effect for the current language setting and device languages.
  Locale get locale => resolveAppLocale(settings.language, PlatformDispatcher.instance.locales);

  /// Localized strings for code that runs outside the widget tree.
  AppLocalizations get l10n => lookupAppLocalizations(locale);

  /// Browser-cookie access for provider fetches: desktop only, and only while the setting is on.
  BrowserCookieEnvironment? get _browserCookies =>
      settings.allowBrowserCookies && canUseLocalLogins ? const BrowserCookieEnvironment() : null;

  Timer? _refreshTimer;
  Timer? _clockTimer;
  int _consecutiveFailures = 0;
  late QuotaAlertEngine _alerts;
  final _random = Random();
  bool _disposed = false;

  /// notifyListeners that tolerates a refresh finishing after [dispose]
  /// (refreshes are unawaited; disposal must not turn that into an error).
  void _notify() {
    if (!_disposed) notifyListeners();
  }

  /// Demo mode: fictional accounts and data, no network, no real storage.
  bool demo = false;
  DemoData? _demoData;

  void initDemo(DemoData data) {
    demo = true;
    _demoData = data;
    settings = AppSettings.defaults().copyWith(
      language: demoLanguage,
      notificationsEnabled: false,
      autoCheckUpdates: false,
      minimizeToTray: true,
    );
    accounts = data.accounts;
    _snapshots.addAll(data.snapshots);
    _alerts = QuotaAlertEngine({});
    lastRefresh = DateTime.now();
    _clockTimer = Timer.periodic(const Duration(seconds: 15), (_) => now.value = DateTime.now());
    notifyListeners();
    unawaited(desktop.update(snapshots, l10n));
  }

  Future<void> init() async {
    settings = await persistence.loadSettings();
    accounts = await persistence.loadAccounts();
    final localIds = accounts.map((a) => a.id).toSet();
    for (final s in persistence.loadCachedSnapshots()) {
      _snapshots[s.accountId] = s;
      if (!localIds.contains(s.accountId)) _remoteIds.add(s.accountId);
    }
    _alerts = QuotaAlertEngine(persistence.loadNotifyState());

    if (accounts.isEmpty) await addDetectedAccounts();

    _clockTimer = Timer.periodic(const Duration(seconds: 15), (_) => now.value = DateTime.now());
    notifyListeners();
    unawaited(refresh());
  }

  /// Adds one account for each provider logged in on this machine that has
  /// no default-login account yet. Returns the providers added.
  Future<List<String>> addDetectedAccounts() async {
    if (demo || !canUseLocalLogins) return const [];
    final added = <AccountConfig>[];
    for (final p in ProviderRegistry.instance.all) {
      final candidate = AccountConfig(id: _newId(p.id), providerId: p.id, label: p.displayName);
      final source = await p.detectLocalSetup(candidate);
      if (source == null) continue;
      final exists = accounts.any(
        (a) =>
            a.providerId == p.id && a.sourceType == source && a.homeDir == null && a.secret == null,
      );
      if (!exists) added.add(candidate.copyWith(sourceType: source));
    }
    if (added.isNotEmpty) {
      accounts = [...accounts, ...added];
      await persistence.saveAccounts(accounts);
      notifyListeners();
    }
    return added.map((a) => ProviderRegistry.instance.byId(a.providerId)!.displayName).toList();
  }

  String _newId(String provider) =>
      '$provider-${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}${_random.nextInt(1 << 20).toRadixString(36)}';

  /// Snapshots to display: local accounts in configured order, then remote.
  List<UsageSnapshot> get snapshots {
    final result = <UsageSnapshot>[];
    final localIds = <String>{};
    if (settings.syncMode.fetchesLocally) {
      for (final a in accounts.where((a) => a.enabled)) {
        localIds.add(a.id);
        final s = _snapshots[a.id];
        if (s != null) result.add(s.copyWith(accountLabel: a.label));
      }
    }
    if (settings.syncMode.usesServer) {
      final remote =
          _snapshots.values.where((s) => !localIds.contains(s.accountId) && _isRemote(s)).toList()
            ..sort(
              (a, b) => (a.accountLabel ?? a.accountId).compareTo(b.accountLabel ?? b.accountId),
            );
      result.addAll(remote);
    }
    return result;
  }

  List<String> _trayAccountOrder;

  List<UsageSnapshot> get traySnapshots {
    final visible = snapshots;
    if (_trayAccountOrder.isEmpty) return visible;
    final byId = {for (final snapshot in visible) snapshot.accountId: snapshot};
    return [for (final id in _trayAccountOrder) ?byId.remove(id), ...byId.values];
  }

  /// Use account IDs so sorting visible cards also works with filtered and synced accounts.
  Future<void> moveTrayAccount(String id, String anchorId, {required bool after}) async {
    final visible = traySnapshots.map((snapshot) => snapshot.accountId).toSet();
    if (id == anchorId || !visible.contains(id) || !visible.contains(anchorId)) return;
    final order = {..._trayAccountOrder, ...visible}.toList()..remove(id);
    order.insert(order.indexOf(anchorId) + (after ? 1 : 0), id);
    _trayAccountOrder = order;
    notifyListeners();
    _pushFloating();
    await persistence.saveTrayAccountOrder(order);
  }

  final Set<String> _remoteIds = {};
  bool _isRemote(UsageSnapshot s) => _remoteIds.contains(s.accountId);

  bool isLocalAccount(String accountId) =>
      settings.syncMode.fetchesLocally && accounts.any((a) => a.id == accountId);

  UsageSnapshot? snapshot(String accountId) => _snapshots[accountId];

  AccountConfig? account(String accountId) {
    for (final a in accounts) {
      if (a.id == accountId) return a;
    }
    return null;
  }

  // ---------------------------------------------------------------- refresh

  bool _refreshQueued = false;

  Future<void> refresh({bool queueIfBusy = false}) async {
    if (refreshing) {
      if (queueIfBusy) _refreshQueued = true;
      return;
    }
    if (demo) {
      lastRefresh = DateTime.now();
      notifyListeners();
      return;
    }
    refreshing = true;
    notifyListeners();
    var anySuccess = false;
    try {
      final fresh = <UsageSnapshot>[];
      if (settings.syncMode.fetchesLocally) {
        final local = await _fetchLocal();
        fresh.addAll(local);
        anySuccess = local.any((s) => !s.hasError) || local.isEmpty;
      }
      _refreshCodexResetCredits();
      if (settings.syncMode.usesServer && settings.serverConfigured) {
        anySuccess = await _sync(fresh) || anySuccess;
      } else if (settings.syncMode.usesServer) {
        syncError = l10n.syncNeedsServerConfig;
      } else {
        syncError = null;
      }
      await historyStore.add(fresh.where((s) => isLocalAccount(s.accountId)));
      await usageStatsStore.record(fresh.where((s) => isLocalAccount(s.accountId)));
      _evaluateAlerts(fresh);
      lastRefresh = DateTime.now();
      await persistence.saveCachedSnapshots(_snapshots.values.toList());
    } catch (e) {
      debugPrint('refresh failed: $e');
    } finally {
      refreshing = false;
      _consecutiveFailures = anySuccess ? 0 : _consecutiveFailures + 1;
      _scheduleNext();
      _notify();
      final shown = snapshots;
      unawaited(desktop.update(shown, l10n));
      unawaited(homeWidget.publish(shown, l10n));
      _pushFloating();
      if (_refreshQueued) {
        _refreshQueued = false;
        unawaited(refresh());
      }
    }
  }

  Future<List<UsageSnapshot>> _fetchLocal() async {
    final ctx = FetchContext(
      client: await createProviderClient(),
      allowClaudeTokenRefresh: settings.allowClaudeRefresh,
      allowCliFallback: settings.allowCliFallback,
      browserCookies: _browserCookies,
      userAgent: 'TokenBar/0.1',
    );
    final origin = settings.deviceName.isEmpty ? null : settings.deviceName;
    final futures = accounts.where((a) => a.enabled).map((a) async {
      final provider = _providerLookup(a.providerId);
      if (provider == null) {
        return UsageSnapshot.failure(
          accountId: a.id,
          providerId: a.providerId,
          fetchedAt: DateTime.now(),
          accountLabel: a.label,
          error: l10n.unsupportedProvider(a.providerId),
        );
      }
      final s = await provider.fetchSafely(a, ctx);
      return origin == null ? s : s.copyWith(origin: origin);
    });
    final results = await Future.wait(futures);
    for (final s in results) {
      _snapshots[s.accountId] = s.retainingDataFrom(_snapshots[s.accountId]);
    }
    ctx.client.close();
    return results;
  }

  TokenBarApiClient _api() =>
      TokenBarApiClient(baseUrl: settings.serverUrl.trim(), token: settings.serverToken.trim());

  /// Pushes local results (localPush) and pulls everything from the server.
  Future<bool> _sync(List<UsageSnapshot> local) async {
    final api = _api();
    try {
      if (settings.syncMode == SyncMode.localPush && local.isNotEmpty) {
        await api.push(
          local,
          origin: settings.deviceName.isEmpty ? 'desktop' : settings.deviceName,
        );
      }
      final remote = await api.latest();
      final localIds = settings.syncMode.fetchesLocally
          ? accounts.map((a) => a.id).toSet()
          : <String>{};
      _remoteIds
        ..clear()
        ..addAll(remote.map((s) => s.accountId).where((id) => !localIds.contains(id)));
      for (final s in remote) {
        if (!localIds.contains(s.accountId)) _snapshots[s.accountId] = s;
      }
      _snapshots.removeWhere((id, _) => !_remoteIds.contains(id) && !localIds.contains(id));
      syncError = null;
      return true;
    } catch (e) {
      syncError = l10n.syncFailed('$e');
      return false;
    } finally {
      api.close();
    }
  }

  void _scheduleNext() {
    _refreshTimer?.cancel();
    final base = Duration(minutes: settings.refreshMinutes);
    // Exponential backoff on repeated total failure, capped at 30 minutes.
    final factor = pow(2, min(_consecutiveFailures, 3)).toInt();
    var delay = base * factor;
    if (delay > const Duration(minutes: 30) && base < const Duration(minutes: 30)) {
      delay = const Duration(minutes: 30);
    }
    final jitter = (delay.inMilliseconds * 0.1 * (_random.nextDouble() * 2 - 1)).round();
    _refreshTimer = Timer(delay + Duration(milliseconds: jitter), refresh);
  }

  void _evaluateAlerts(List<UsageSnapshot> fresh) {
    if (!settings.notificationsEnabled) return;
    final candidates = [...fresh, ..._snapshots.values.where(_isRemote)];
    final seen = <String>{};
    for (final s in candidates) {
      if (!seen.add(s.accountId)) continue;
      final provider = ProviderRegistry.instance.byId(s.providerId);
      final alerts = _alerts.evaluate(
        s.copyWith(accountLabel: account(s.accountId)?.label),
        thresholds: settings.thresholds,
        notifyOnReset: settings.notifyOnReset,
        providerName: provider?.displayName ?? s.providerId,
        l10n: l10n,
      );
      for (final a in alerts) {
        unawaited(notifier.show(a.title, a.body, l10n));
      }
    }
    unawaited(persistence.saveNotifyState(_alerts.state));
  }

  // ---------------------------------------------------------------- Codex reset credits

  final _codexResetCredits = <String, CodexResetCreditsController>{};

  CodexResetCreditsController? codexResetCreditsFor(String accountId) =>
      _codexResetCredits[accountId];

  CodexResetTarget? _codexResetTarget(AccountConfig account) {
    if (!account.enabled ||
        account.providerId != 'codex' ||
        account.sourceType != SourceType.localCli) {
      return null;
    }
    final home = resolveCodexHome(account.homeDir);
    if (home == null) return null;
    final email = _snapshots[account.id]?.email?.trim();
    return (home: home, email: email == null || email.isEmpty ? null : email.toLowerCase());
  }

  void _refreshCodexResetCredits() {
    if (!canUseLocalLogins || !settings.syncMode.fetchesLocally) return;
    final targets = {for (final account in accounts) account.id: ?_codexResetTarget(account)};
    _codexResetCredits.removeWhere((id, credits) {
      if (targets[id] == credits.target) return false;
      credits.dispose();
      return true;
    });
    for (final entry in targets.entries) {
      final credits = _codexResetCredits.putIfAbsent(
        entry.key,
        () => CodexResetCreditsController(
          target: entry.value,
          onQuotaChanged: () => refresh(queueIfBusy: true),
          service: _codexResetService,
        ),
      );
      unawaited(credits.refresh());
    }
  }

  // ---------------------------------------------------------------- history

  Future<List<UsagePoint>> history(String accountId, DateTime since) async {
    if (isLocalAccount(accountId)) return historyStore.query(accountId, since);
    if (!settings.serverConfigured) return const [];
    final api = _api();
    try {
      return await api.history(accountId: accountId, since: since);
    } finally {
      api.close();
    }
  }

  /// 今日/本周/累计 usage from the locally stored counter readings (empty in
  /// demo mode and for accounts whose provider reports no absolute counters).
  UsageStatsReport usageReport(String accountId) {
    if (demo) return const UsageStatsReport(lanes: []);
    return usageStatsStore.report(accountId, _clock());
  }

  static const _modelUsageTtl = Duration(minutes: 2);
  static const _modelUsageTimeout = Duration(minutes: 2);
  final Map<String, ({DateTime at, ModelUsageSeries series})> _modelUsageCache = {};
  final Map<String, Future<ModelUsageSeries?>> _modelUsageInflight = {};

  /// Per-model usage over `[since, now]` for the account, or null when the
  /// service has no per-model data (or it cannot be read on this device).
  ///
  /// Only local accounts are answered: they are read straight from the service
  /// (Cursor events API, Codex session logs on desktop). Accounts that only exist
  /// on the sync server have no per-model data. Results are cached for two
  /// minutes (key: account + `since` rounded down to the hour) so switching the
  /// range back and forth does not re-read disks or re-request. Never throws.
  Future<ModelUsageSeries?> modelUsage(String accountId, DateTime since) async {
    try {
      if (demo) return _demoData?.modelUsage(accountId, since, _clock());
      if (!isLocalAccount(accountId)) return null;
      final account = this.account(accountId);
      final provider = account == null ? null : _providerLookup(account.providerId);
      if (account == null || provider == null) return null;
      // Local logins (Codex logs, Cursor app login) only exist on desktop.
      if (account.sourceType == SourceType.localCli && !canUseLocalLogins) return null;

      final now = _clock();
      final hour = DateTime(since.year, since.month, since.day, since.hour);
      final key = '$accountId|${hour.millisecondsSinceEpoch}';
      _modelUsageCache.removeWhere((_, v) => now.difference(v.at) >= _modelUsageTtl);
      final cached = _modelUsageCache[key];
      if (cached != null) return cached.series;

      return await (_modelUsageInflight[key] ??= _loadModelUsage(
        key,
        account,
        provider,
        since,
        now,
      ));
    } catch (e) {
      debugPrint('modelUsage failed: $e');
      return null;
    }
  }

  Future<ModelUsageSeries?> _loadModelUsage(
    String key,
    AccountConfig account,
    UsageProvider provider,
    DateTime since,
    DateTime now,
  ) async {
    final ctx = FetchContext(
      client: await createProviderClient(),
      allowCliFallback: false,
      browserCookies: _browserCookies,
      userAgent: 'TokenBar/0.1',
      clock: _clock,
    );
    try {
      final series = await provider
          .fetchModelUsage(account, ctx, from: since, to: now)
          .timeout(_modelUsageTimeout);
      // Failures (null) are not cached so the next attempt can succeed.
      if (series != null) _modelUsageCache[key] = (at: _clock(), series: series);
      return series;
    } catch (e) {
      debugPrint('modelUsage ${provider.id} failed: ${e.runtimeType}');
      return null;
    } finally {
      _modelUsageInflight.remove(key);
      ctx.client.close();
    }
  }

  void _dropModelUsageCache(String accountId) =>
      _modelUsageCache.removeWhere((key, _) => key.startsWith('$accountId|'));

  // ---------------------------------------------------------------- accounts

  Future<void> addAccount({
    required String providerId,
    required String label,
    SourceType sourceType = SourceType.localCli,
    String? homeDir,
    String? secret,
    Map<String, String> options = const {},
  }) async {
    accounts = [
      ...accounts,
      AccountConfig(
        id: _newId(providerId),
        providerId: providerId,
        label: label,
        sourceType: sourceType,
        homeDir: (homeDir == null || homeDir.trim().isEmpty) ? null : homeDir.trim(),
        secret: secret,
        options: options,
      ),
    ];
    await persistence.saveAccounts(accounts);
    notifyListeners();
    unawaited(refresh(queueIfBusy: true));
  }

  Future<void> updateAccount(AccountConfig updated) async {
    accounts = [for (final a in accounts) a.id == updated.id ? updated : a];
    _dropModelUsageCache(updated.id);
    if (_codexResetCredits[updated.id]?.target != _codexResetTarget(updated)) {
      _codexResetCredits.remove(updated.id)?.dispose();
    }
    await persistence.saveAccounts(accounts);
    notifyListeners();
    unawaited(refresh(queueIfBusy: true));
  }

  Future<void> removeAccount(String id) async {
    accounts = accounts.where((a) => a.id != id).toList();
    _snapshots.remove(id);
    _dropModelUsageCache(id);
    _codexResetCredits.remove(id)?.dispose();
    await persistence.saveAccounts(accounts);
    await persistence.deleteAccountSecret(id);
    await historyStore.removeAccount(id);
    await usageStatsStore.removeAccount(id);
    await persistence.saveCachedSnapshots(_snapshots.values.toList());
    notifyListeners();
    unawaited(desktop.update(snapshots, l10n));
    _pushFloating();
  }

  /// [newIndex] is already adjusted for the removed item (onReorderItem).
  Future<void> moveAccount(int oldIndex, int newIndex) async {
    final list = [...accounts];
    final item = list.removeAt(oldIndex);
    list.insert(newIndex.clamp(0, list.length), item);
    accounts = list;
    await persistence.saveAccounts(accounts);
    notifyListeners();
  }

  // ---------------------------------------------------------------- floating widget

  FloatingPayload _floatingPayload() => FloatingPayload(
    snapshots: traySnapshots,
    language: settings.language,
    themeMode: settings.themeMode,
    background: settings.background,
    backgroundDim: settings.backgroundDim,
    updatedAt: lastRefresh,
    place: settings.floatingDock,
  );

  /// Mirrors the current state to the desktop floating widget (if enabled).
  void _pushFloating() {
    if (demo) return;
    unawaited(desktop.updateFloatingState(_floatingPayload()));
  }

  /// Starts the floating widget process (if enabled) once the app is up and
  /// running: after the main window has had time to show its first frames.
  Future<void> startFloatingWidget() async {
    if (demo) return;
    await Future<void>.delayed(const Duration(milliseconds: 600));
    _pushFloating();
  }

  // ---------------------------------------------------------------- settings

  Future<void> updateSettings(AppSettings next) async {
    final prev = settings;
    settings = next;
    await persistence.saveSettings(next);
    notifyListeners();
    if (prev.language != next.language) {
      // Tray menu, tooltip and widget text are rebuilt in the new language.
      unawaited(desktop.update(snapshots, l10n));
      unawaited(homeWidget.publish(snapshots, l10n));
    }
    if (prev.minimizeToTray != next.minimizeToTray) {
      await desktop.setMinimizeToTray(next.minimizeToTray);
    }
    if (prev.hideDockIcon != next.hideDockIcon) {
      await desktop.setHideDockIcon(next.hideDockIcon);
    }
    if (prev.trayAccountId != next.trayAccountId) {
      await desktop.setTrayAccount(next.trayAccountId);
    }
    if (prev.launchAtStartup != next.launchAtStartup) {
      await desktop.setLaunchAtStartup(next.launchAtStartup);
    }
    if (prev.floatingWidgetEnabled != next.floatingWidgetEnabled) {
      await desktop.setFloatingWidgetEnabled(next.floatingWidgetEnabled);
    } else if (prev.themeMode != next.themeMode ||
        prev.background != next.background ||
        prev.backgroundDim != next.backgroundDim ||
        prev.language != next.language) {
      _pushFloating();
    }
    final dataSourceChanged =
        prev.syncMode != next.syncMode ||
        prev.serverUrl != next.serverUrl ||
        prev.serverToken != next.serverToken ||
        prev.allowClaudeRefresh != next.allowClaudeRefresh ||
        prev.allowCliFallback != next.allowCliFallback ||
        prev.allowBrowserCookies != next.allowBrowserCookies;
    if (dataSourceChanged) {
      if (prev.syncMode != next.syncMode) _remoteIds.clear();
      unawaited(refresh());
    } else if (prev.refreshMinutes != next.refreshMinutes) {
      _scheduleNext();
    }
  }

  /// Checks server reachability + token; returns null on success.
  Future<String?> testServer(String url, String token) async {
    final api = TokenBarApiClient(baseUrl: url.trim(), token: token.trim());
    try {
      final health = await api.health();
      if (health['authenticated'] != true) return l10n.serverTokenInvalid;
      await api.latest();
      return null;
    } catch (e) {
      return '$e';
    } finally {
      api.close();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _refreshTimer?.cancel();
    _clockTimer?.cancel();
    for (final credits in _codexResetCredits.values) {
      credits.dispose();
    }
    _codexResetCredits.clear();
    now.dispose();
    super.dispose();
  }
}
