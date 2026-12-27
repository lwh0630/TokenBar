import 'package:tokenbar_core/tokenbar_core.dart';

import 'usage_stats_file.dart';

/// Local per-account usage statistics, derived from the absolute counters some
/// providers report (BigModel resource package balances, MiniMax plan counters).
///
/// Every poll appends one [UsageStatsEntry] per account and turns the delta to
/// the previous reading into consumed usage (今日/本周/累计). 累计 totals are
/// frozen in `_accumulated` at record time, so aggressively pruning old
/// readings never shrinks them; 今日/本周 are computed from the retained
/// readings on demand. Nothing before the first stored reading is known, so
/// nothing before it is ever counted — the numbers simply start at the first
/// snapshot this device has seen.
class UsageStatsStore {
  UsageStatsStore._(this._file, this._entries, this._accumulated, this._lastCompaction);

  /// Store over an explicit file (tests pass a temp path); without one the
  /// store is memory-only.
  UsageStatsStore({UsageStatsFile? file})
    : this._(file, [], {}, DateTime.fromMillisecondsSinceEpoch(0));

  /// Memory-only store (demo mode and tests); nothing is written to disk.
  factory UsageStatsStore.inMemory() =>
      UsageStatsStore._(null, [], {}, DateTime.fromMillisecondsSinceEpoch(0));

  static const retention = Duration(days: 90);
  static const fullResolution = Duration(days: 3);
  static const _compactionInterval = Duration(hours: 6);

  final UsageStatsFile? _file;
  final List<UsageStatsEntry> _entries;
  final Map<String, Map<String, double>> _accumulated;
  DateTime _lastCompaction;

  static Future<UsageStatsStore> open() async {
    final store = await openFile(await UsageStatsFile.open());
    await store.compact(DateTime.now());
    return store;
  }

  /// Store over an explicit file, loading its previous contents (tests).
  static Future<UsageStatsStore> openFile(UsageStatsFile file) async {
    final data = await file.read();
    final entries = <UsageStatsEntry>[];
    final accumulated = <String, Map<String, double>>{};
    var lastCompaction = DateTime.fromMillisecondsSinceEpoch(0);
    if (data != null) {
      for (final raw in (data['entries'] as List?) ?? const []) {
        try {
          entries.add(UsageStatsEntry.fromJson((raw as Map).cast<String, Object?>()));
        } catch (_) {
          // A damaged line must not lose the rest of the history.
        }
      }
      final rawAccumulated = (data['accumulated'] as Map?) ?? const {};
      for (final account in rawAccumulated.entries) {
        final totals = <String, double>{};
        for (final lane in ((account.value as Map?) ?? const {}).entries) {
          final value = (lane.value as num?)?.toDouble();
          if (value != null) totals[lane.key.toString()] = value;
        }
        accumulated[account.key.toString()] = totals;
      }
      lastCompaction = DateTime.tryParse(data['lastCompaction'] as String? ?? '') ?? lastCompaction;
    }
    return UsageStatsStore._(file, entries, accumulated, lastCompaction);
  }

  /// 今日 / 本周 / 累计 usage for one account; empty when nothing is stored yet.
  UsageStatsReport report(String accountId, DateTime now) => summarizeUsageStats(
    _entries.where((e) => e.accountId == accountId),
    now,
    accumulated: _accumulated[accountId],
  );

  /// Records one poll's results. Snapshots with errors or without usage
  /// counters observe nothing and are skipped. Recording the same poll twice
  /// (same account, same [UsageSnapshot.fetchedAt]) is a no-op.
  Future<void> record(Iterable<UsageSnapshot> snapshots) async {
    var changed = false;
    for (final s in snapshots) {
      if (s.hasError || s.usageCounters.isEmpty) continue;
      final latest = _latest(s.accountId);
      // Stale or duplicate poll: never count a reading twice, never go back in
      // time (a replaced value would silently change already-counted deltas).
      if (latest != null && !s.fetchedAt.isAfter(latest.at)) continue;
      final totals = _accumulated.putIfAbsent(s.accountId, () => {});
      final previous = {
        for (final c in latest?.counters ?? const <UsageCounter>[]) c.key: c,
      };
      for (final counter in s.usageCounters) {
        final prev = previous[counter.key];
        if (prev == null) continue; // First reading ever: baseline only.
        final delta = usageDelta(prev, counter);
        // Null delta means the lane restarted (kind or unit changed); the old
        // totals are meaningless then and restart from this reading.
        totals[counter.key] = delta == null ? 0 : (totals[counter.key] ?? 0) + delta;
      }
      _entries.add(
        UsageStatsEntry(accountId: s.accountId, at: s.fetchedAt, counters: s.usageCounters),
      );
      changed = true;
    }
    if (changed) await _save();
    await compact(DateTime.now(), force: false);
  }

  UsageStatsEntry? _latest(String accountId) {
    UsageStatsEntry? latest;
    for (final e in _entries) {
      if (e.accountId == accountId && (latest == null || e.at.isAfter(latest.at))) latest = e;
    }
    return latest;
  }

  Future<void> removeAccount(String accountId) async {
    final before = _entries.length;
    _entries.removeWhere((e) => e.accountId == accountId);
    _accumulated.remove(accountId);
    if (_entries.length != before) await _save();
  }

  /// Number of stored readings (test introspection).
  int get entryCount => _entries.length;

  /// Keeps 3 days at full resolution, hourly samples up to [retention], drops
  /// the rest. The frozen 累计 totals are untouched, so dropping old readings
  /// never changes the displayed totals. [record] triggers this at most every
  /// [_compactionInterval]; tests pass [force] to run it deterministically.
  Future<void> compact(DateTime now, {bool force = false}) async {
    if (!force && now.difference(_lastCompaction) < _compactionInterval) return;
    _lastCompaction = now;
    final cutoff = now.subtract(retention);
    final recentCutoff = now.subtract(fullResolution);
    final old = _entries
        .where((e) => e.at.isBefore(recentCutoff) && !e.at.isBefore(cutoff))
        .toList()
      ..sort((a, b) => a.at.compareTo(b.at));
    final hourly = <String, UsageStatsEntry>{};
    for (final e in old) {
      hourly['${e.accountId}|${e.at.millisecondsSinceEpoch ~/ Duration.millisecondsPerHour}'] = e;
    }
    final kept = [
      ..._entries.where((e) => !e.at.isBefore(recentCutoff)),
      ...hourly.values,
    ]..sort((a, b) => a.at.compareTo(b.at));
    if (kept.length == _entries.length) {
      await _save(); // Still persist the compaction timestamp.
      return;
    }
    _entries
      ..clear()
      ..addAll(kept);
    await _save();
  }

  Future<void> _save() async {
    await _file?.write({
      'entries': [for (final e in _entries) e.toJson()],
      'accumulated': {
        for (final e in _accumulated.entries) e.key: {for (final c in e.value.entries) c.key: c.value},
      },
      'lastCompaction': _lastCompaction.toUtc().toIso8601String(),
    });
  }
}
