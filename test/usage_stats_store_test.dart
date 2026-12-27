import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:token_bar/services/usage_stats_file.dart';
import 'package:token_bar/services/usage_stats_store.dart';
import 'package:tokenbar_core/tokenbar_core.dart';

UsageSnapshot snapshot(String id, DateTime at, List<UsageCounter> counters, {String? error}) =>
    UsageSnapshot(
      accountId: id,
      providerId: 'zai',
      fetchedAt: at,
      error: error,
      usageCounters: counters,
    );

UsageCounter pkg(String key, double value) => UsageCounter(
  key: key,
  label: '体验包',
  kind: UsageCounterKind.remaining,
  value: value,
  unit: 'tokens',
);

void main() {
  // 2026-12-23 is a Wednesday, so all three instants share the week that
  // started Monday 2026-12-21; report() receives that date explicitly, so the
  // day/week buckets are deterministic regardless of when the test runs.
  final t1 = DateTime(2026, 12, 23, 10);
  final t2 = DateTime(2026, 12, 23, 11);
  final t3 = DateTime(2026, 12, 23, 12);
  final reportNow = DateTime(2026, 12, 23, 13);

  test('record keeps a baseline, counts drops and answers 今日/本周/累计', () async {
    final store = UsageStatsStore.inMemory();
    await store.record([snapshot('a', t1, [pkg('p1', 1000)])]);
    // The first reading is only a baseline: no usage yet.
    expect(store.report('a', reportNow).lanes.single.total, 0);

    await store.record([snapshot('a', t2, [pkg('p1', 700)])]);
    await store.record([snapshot('a', t3, [pkg('p1', 900)])]); // refill: not usage

    final report = store.report('a', reportNow);
    expect(report.lanes, hasLength(1));
    final lane = report.lanes.single;
    expect(lane.key, 'p1');
    expect(lane.unit, 'tokens');
    expect(lane.today, 300);
    expect(lane.week, 300);
    expect(lane.total, 300);
    expect(lane.firstSeen, t1);
    expect(report.trackingSince, t1);
  });

  test('counters of different accounts are tracked separately', () async {
    final store = UsageStatsStore.inMemory();
    await store.record([
      snapshot('a', t1, [pkg('p1', 1000)]),
      snapshot('b', t1, [pkg('p1', 2000)]),
    ]);
    await store.record([
      snapshot('a', t2, [pkg('p1', 800)]),
      snapshot('b', t2, [pkg('p1', 1500)]),
    ]);
    expect(store.report('a', reportNow).lanes.single.total, 200);
    expect(store.report('b', reportNow).lanes.single.total, 500);
  });

  test('snapshots with errors or without counters observe nothing', () async {
    final store = UsageStatsStore.inMemory();
    await store.record([
      snapshot('a', t1, const [], error: 'boom'),
      snapshot('b', t1, const []),
      snapshot('c', t1, [pkg('p1', 100)]),
    ]);
    expect(store.report('a', reportNow), isEmpty);
    expect(store.report('b', reportNow), isEmpty);
    expect(store.report('c', reportNow).lanes, hasLength(1));
  });

  test('the same poll recorded twice counts once, and stale polls are ignored', () async {
    final store = UsageStatsStore.inMemory();
    final first = snapshot('a', t1, [pkg('p1', 1000)]);
    await store.record([first]);
    await store.record([snapshot('a', t1, [pkg('p1', 500)])]); // same instant: skipped
    expect(store.report('a', reportNow).lanes.single.total, 0);

    await store.record([first.copyWith(origin: 'again')]); // same fetchedAt: skipped
    expect(store.report('a', reportNow).lanes.single.total, 0);

    await store.record([snapshot('a', t2, [pkg('p1', 800)])]); // 200 used
    await store.record([snapshot('a', t1.add(const Duration(seconds: 1)), [pkg('p1', 10)])]);
    final lane = store.report('a', reportNow).lanes.single;
    expect(lane.total, 200);
    expect(lane.firstSeen, t1);
  });

  test('a lane that restarts (kind change) resets its frozen total', () async {
    final store = UsageStatsStore.inMemory();
    await store.record([snapshot('a', t1, [pkg('p1', 1000)])]);
    await store.record([snapshot('a', t2, [pkg('p1', 800)])]); // 200 counted
    expect(store.report('a', reportNow).lanes.single.total, 200);

    // Different semantics from here on: the old totals are meaningless.
    const restarted = UsageCounter(
      key: 'p1',
      label: '体验包',
      kind: UsageCounterKind.used,
      value: 10,
    );
    await store.record([snapshot('a', t3, const [restarted])]);
    expect(store.report('a', reportNow).lanes.single.total, 0);
    await store.record([
      snapshot('a', t3.add(const Duration(minutes: 5)), const [
        UsageCounter(key: 'p1', label: '体验包', kind: UsageCounterKind.used, value: 25),
      ]),
    ]);
    expect(store.report('a', reportNow).lanes.single.total, 15);
  });

  test('removeAccount clears entries and frozen totals', () async {
    final store = UsageStatsStore.inMemory();
    await store.record([snapshot('a', t1, [pkg('p1', 1000)])]);
    await store.record([snapshot('a', t2, [pkg('p1', 700)])]);
    await store.removeAccount('a');
    expect(store.report('a', reportNow), isEmpty);
  });

  test('the store survives a restart and continues from the stored state', () async {
    final dir = await Directory.systemTemp.createTemp('tokenbar-usage-stats');
    addTearDown(() async => dir.delete(recursive: true));
    final path = '${dir.path}${Platform.pathSeparator}usage-stats.json';

    final first = UsageStatsStore(file: await UsageStatsFile.at(path));
    await first.record([snapshot('a', t1, [pkg('p1', 1000)])]);
    await first.record([snapshot('a', t2, [pkg('p1', 700)])]); // 300 frozen

    // A fresh store over the same file continues from the stored state.
    final second = await UsageStatsStore.openFile(await UsageStatsFile.at(path));
    await second.record([snapshot('a', t3, [pkg('p1', 600)])]);
    final report = second.report('a', reportNow);
    expect(report.lanes.single.total, 400);
    expect(report.lanes.single.today, 400);
    // History restored; the loaded instant is UTC after the JSON round-trip.
    expect(report.lanes.single.firstSeen!.isAtSameMomentAs(t1), isTrue);
  });

  test('compaction downsamples old readings hourly and 累计 never shrinks', () async {
    final store = UsageStatsStore.inMemory();
    final now = DateTime.now();
    final base = now.subtract(const Duration(days: 10)); // inside retention, outside full res
    // A day of 5-minute polls, each consuming 10.
    const polls = 288;
    for (var i = 0; i < polls; i++) {
      await store.record([
        snapshot('a', base.add(Duration(minutes: 5 * i)), [pkg('p1', 10000.0 - i * 10)]),
      ]);
    }
    expect(store.entryCount, polls);

    await store.compact(now, force: true);
    // Hourly downsample keeps one reading per hour (~24), not 288.
    expect(store.entryCount, lessThan(40));

    final report = store.report('a', now);
    // The frozen 累计 survives the pruning untouched; the downsampled readings
    // only reduce how much detail remains, never the totals.
    expect(report.lanes.single.total, (polls - 1) * 10);
  });
}
