import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';
import 'package:tokenbar_core/tokenbar_core.dart';

UsageCounter remaining(String key, String label, double value, {String? unit}) => UsageCounter(
  key: key,
  label: label,
  kind: UsageCounterKind.remaining,
  value: value,
  unit: unit,
);

UsageCounter used(String key, String label, double value, {String? unit}) => UsageCounter(
  key: key,
  label: label,
  kind: UsageCounterKind.used,
  value: value,
  unit: unit,
);

UsageStatsEntry entry(String account, DateTime at, List<UsageCounter> counters) =>
    UsageStatsEntry(accountId: account, at: at, counters: counters);

void main() {
  group('usageDelta', () {
    test('remaining counters count drops as usage and clamp refills to zero', () {
      const prev = UsageCounter(
        key: 'k',
        label: 'K',
        kind: UsageCounterKind.remaining,
        value: 100,
        unit: 'tokens',
      );
      expect(usageDelta(prev, prev.copyWith(value: 60)), 40);
      expect(usageDelta(prev, prev.copyWith(value: 0)), 100);
      // A window reset or a newly granted package refills the counter: not usage.
      expect(usageDelta(prev, prev.copyWith(value: 100)), 0);
      expect(usageDelta(prev, prev), 0);
    });

    test('used counters count growth as usage and clamp resets to zero', () {
      const prev = UsageCounter(key: 'k', label: 'K', kind: UsageCounterKind.used, value: 10);
      expect(usageDelta(prev, prev.copyWith(value: 35)), 25);
      expect(usageDelta(prev, prev.copyWith(value: 10)), 0);
      expect(usageDelta(prev, prev.copyWith(value: 5)), 0); // counter reset
    });

    test('lanes with a different key, kind or unit are not comparable', () {
      const a = UsageCounter(
        key: 'k',
        label: 'K',
        kind: UsageCounterKind.remaining,
        value: 10,
        unit: 'tokens',
      );
      expect(
        usageDelta(
          a,
          const UsageCounter(
            key: 'x',
            label: 'K',
            kind: UsageCounterKind.remaining,
            value: 5,
            unit: 'tokens',
          ),
        ),
        isNull,
      );
      expect(
        usageDelta(
          a,
          const UsageCounter(key: 'k', label: 'K', kind: UsageCounterKind.used, value: 5),
        ),
        isNull,
      );
      expect(
        usageDelta(
          a,
          const UsageCounter(
            key: 'k',
            label: 'K',
            kind: UsageCounterKind.remaining,
            value: 5,
          ),
        ),
        isNull,
      ); // unit dropped: lane restarted
    });
  });

  group('usageWeekStart / usageDayStart', () {
    // 2026-12-21 is a Monday, 2026-12-27 the Sunday of the same week.
    test('the day starts at local midnight and the week on Monday', () {
      expect(DateTime(2026, 12, 21).weekday, DateTime.monday);
      expect(usageDayStart(DateTime(2026, 12, 27, 8, 15)), DateTime(2026, 12, 27));
      expect(usageWeekStart(DateTime(2026, 12, 27, 23, 59)), DateTime(2026, 12, 21));
      expect(usageWeekStart(DateTime(2026, 12, 21)), DateTime(2026, 12, 21));
      expect(usageWeekStart(DateTime(2026, 12, 20, 12)), DateTime(2026, 12, 14));
    });
  });

  group('summarizeUsageStats', () {
    // Same-week days: 2026-12-26 (Sat) and 2026-12-27 (Sun); the week starts
    // Monday 2026-12-21, so every delta below falls into the same week.
    test('deltas land in the bucket of the later reading', () {
      final entries = [
        entry('a', DateTime(2026, 12, 26, 23), [remaining('k', 'K', 100, unit: 'tokens')]),
        // Yesterday: 20 used.
        entry('a', DateTime(2026, 12, 26, 23, 30), [remaining('k', 'K', 80, unit: 'tokens')]),
        // Today: 30 used.
        entry('a', DateTime(2026, 12, 27, 0, 10), [remaining('k', 'K', 50, unit: 'tokens')]),
        // Refill (new grant): not usage.
        entry('a', DateTime(2026, 12, 27, 1), [remaining('k', 'K', 100, unit: 'tokens')]),
        // Today: 10 more.
        entry('a', DateTime(2026, 12, 27, 1, 30), [remaining('k', 'K', 90, unit: 'tokens')]),
      ];
      final now = DateTime(2026, 12, 27, 2);
      final report = summarizeUsageStats(entries, now);
      expect(report.lanes, hasLength(1));
      final lane = report.lanes.single;
      expect(lane.today, 40);
      expect(lane.week, 60);
      expect(lane.total, 60);
      expect(lane.unit, 'tokens');
      expect(lane.firstSeen, DateTime(2026, 12, 26, 23));
      expect(report.trackingSince, DateTime(2026, 12, 26, 23));
    });

    test('the frozen accumulated total wins over the sum of retained entries', () {
      final entries = [
        entry('a', DateTime(2026, 12, 26, 10), [remaining('k', 'K', 100, unit: 'tokens')]),
        entry('a', DateTime(2026, 12, 27, 10), [remaining('k', 'K', 40, unit: 'tokens')]),
      ];
      final now = DateTime(2026, 12, 27, 11);
      expect(summarizeUsageStats(entries, now).lanes.single.total, 60);
      expect(summarizeUsageStats(entries, now, accumulated: const {'k': 500}).lanes.single.total, 500);
    });

    test('a delta observed exactly at midnight counts into the new day and week', () {
      final entries = [
        entry('a', DateTime(2026, 12, 26, 23, 50), [remaining('k', 'K', 100, unit: 'tokens')]),
        entry('a', DateTime(2026, 12, 27, 0), [remaining('k', 'K', 70, unit: 'tokens')]),
      ];
      final report = summarizeUsageStats(entries, DateTime(2026, 12, 27, 0, 5));
      expect(report.lanes.single.today, 30);
      expect(report.lanes.single.week, 30);
    });

    test('a lane restart (kind change) contributes no delta across the gap', () {
      final entries = [
        entry('a', DateTime(2026, 12, 26, 10), [remaining('k', 'K', 100)]),
        entry('a', DateTime(2026, 12, 26, 11), [used('k', 'K', 100)]),
        entry('a', DateTime(2026, 12, 26, 12), [used('k', 'K', 130)]),
      ];
      final report = summarizeUsageStats(entries, DateTime(2026, 12, 27, 2));
      expect(report.lanes.single.today, 0);
      expect(report.lanes.single.week, 30);
      expect(report.lanes.single.total, 30);
    });

    test('entries are sorted by time before pairing', () {
      final entries = [
        entry('a', DateTime(2026, 12, 27, 2), [remaining('k', 'K', 50, unit: 'tokens')]),
        entry('a', DateTime(2026, 12, 27, 1), [remaining('k', 'K', 80, unit: 'tokens')]),
        entry('a', DateTime(2026, 12, 27, 0), [remaining('k', 'K', 100, unit: 'tokens')]),
      ];
      final report = summarizeUsageStats(entries, DateTime(2026, 12, 27, 3));
      expect(report.lanes.single.today, 50);
    });

    test('accounts never mix: lanes are grouped per account by the caller', () {
      final entries = [
        entry('a', DateTime(2026, 12, 27, 1), [remaining('k', 'K', 100, unit: 'tokens')]),
        entry('a', DateTime(2026, 12, 27, 2), [remaining('k', 'K', 60, unit: 'tokens')]),
      ];
      final report = summarizeUsageStats(entries, DateTime(2026, 12, 27, 3));
      expect(report.lanes, hasLength(1));
      expect(report.lanes.single.today, 40);
    });

    test('no entries → empty report', () {
      expect(summarizeUsageStats(const [], DateTime(2026, 12, 27)), isEmpty);
    });
  });

  group('json round-trips', () {
    test('UsageCounter keeps key, label, kind, value and unit', () {
      const c = UsageCounter(
        key: 'zai-pkg-b1',
        label: '体验包',
        kind: UsageCounterKind.used,
        value: 1234.5,
        unit: 'tokens',
      );
      final back = UsageCounter.fromJson(c.toJson());
      expect(back.key, 'zai-pkg-b1');
      expect(back.label, '体验包');
      expect(back.kind, UsageCounterKind.used);
      expect(back.value, 1234.5);
      expect(back.unit, 'tokens');
      // A unit-less count round-trips as null, never as an empty string.
      const bare = UsageCounter(key: 'k', label: 'K', kind: UsageCounterKind.remaining, value: 1);
      expect(UsageCounter.fromJson(bare.toJson()).unit, isNull);
    });

    test('UsageStatsEntry survives json, including UTC timestamps', () {
      final e = entry('a', DateTime.utc(2026, 12, 27, 6), [remaining('k', 'K', 10)]);
      final back = UsageStatsEntry.fromJson(e.toJson());
      expect(back.accountId, 'a');
      expect(back.at, e.at);
      expect(back.counters.single.key, 'k');
      expect(back.counters.single.value, 10);
    });

    test('UsageSnapshot round-trips usageCounters and stays compatible without them', () {
      final s = UsageSnapshot(
        accountId: 'a',
        providerId: 'zai',
        fetchedAt: DateTime.utc(2026, 12, 27, 6),
        usageCounters: [remaining('k', 'K', 5, unit: 'tokens')],
      );
      final back = UsageSnapshot.fromJson(s.toJson());
      expect(back.usageCounters.single.value, 5);
      expect(back.usageCounters.single.unit, 'tokens');

      // Snapshots stored before the field existed keep working.
      final legacy = UsageSnapshot.fromJson({
        'accountId': 'a',
        'providerId': 'zai',
        'fetchedAt': '2026-12-27T06:00:00.000Z',
        'windows': <Object>[],
      });
      expect(legacy.usageCounters, isEmpty);
    });

    test('retainingDataFrom and copyWith keep the counters', () {
      final withData = UsageSnapshot(
        accountId: 'a',
        providerId: 'zai',
        fetchedAt: DateTime.utc(2026, 12, 27, 6),
        usageCounters: [remaining('k', 'K', 5, unit: 'tokens')],
      );
      final failed = UsageSnapshot.failure(
        accountId: 'a',
        providerId: 'zai',
        fetchedAt: DateTime.utc(2026, 12, 27, 7),
        error: 'boom',
      );
      expect(failed.retainingDataFrom(withData).usageCounters.single.value, 5);
      expect(failed.retainingDataFrom(null).usageCounters, isEmpty);
      expect(withData.copyWith().usageCounters.single.value, 5);
      expect(withData.copyWith(usageCounters: const []).usageCounters, isEmpty);
    });
  });

  group('modelUsageLanes', () {
    ModelUsageSeries series(Map<DateTime, List<ModelUsage>> buckets) => ModelUsageSeries(
      from: DateTime(2026, 12, 26),
      to: DateTime(2026, 12, 27),
      bucket: const Duration(days: 1),
      source: 'test',
      buckets: [
        for (final e in buckets.entries) ModelUsageBucket(start: e.key, usage: e.value),
      ],
    );

    test('sums tokens per model per window; missing windows stay unknown', () {
      final today = series({
        DateTime(2026, 12, 27): const [
          ModelUsage(model: 'm1', tokens: 10),
          ModelUsage(model: 'm2', tokens: 3),
        ],
      });
      final week = series({
        DateTime(2026, 12, 26): const [ModelUsage(model: 'm1', tokens: 100)],
        DateTime(2026, 12, 27): const [
          ModelUsage(model: 'm1', tokens: 10),
          ModelUsage(model: 'm2', tokens: 3),
        ],
      });
      final lanes = modelUsageLanes(today: today, week: week, total: null);
      expect(lanes, hasLength(2));
      final m1 = lanes.firstWhere((l) => l.model == 'm1');
      final m2 = lanes.firstWhere((l) => l.model == 'm2');
      expect(m1.today, 10);
      expect(m1.week, 110);
      expect(m1.total, isNull); // the window could not be read
      expect(m2.today, 3);
      expect(m2.week, 3);
      expect(m2.total, isNull);
      // No window readable at all → no rows, never fabricated zeros.
      expect(modelUsageLanes(today: null, week: null, total: null), isEmpty);
    });
  });

  group('MiniMax usage counters', () {
    test('per-model counters become remaining lanes with a neutral unit', () {
      final base = UsageSnapshot(
        accountId: 'a',
        providerId: 'minimax',
        fetchedAt: DateTime.utc(2026, 12, 27, 6),
      );
      final s = parseMiniMaxRemains(base, {
        'base_resp': {'status_code': 0},
        'data': {
          'model_remains': [
            {
              'model_name': 'general',
              'current_interval_total_count': 500,
              'current_interval_usage_count': 120,
              'current_interval_remaining_percent': 76,
              'current_weekly_total_count': 2000,
              'current_weekly_usage_count': 900,
              'current_weekly_remaining_percent': 55,
            },
            {
              'model_name': 'video',
              'current_interval_total_count': 0,
              'current_interval_usage_count': 0,
              'current_weekly_total_count': 0,
              'current_weekly_usage_count': 0,
            },
          ],
        },
      }, DateTime.utc(2026, 12, 27, 6));
      expect(s.usageCounters.map((c) => c.key), [
        'minimax-usage-general-interval',
        'minimax-usage-general-weekly',
      ]);
      final interval = s.usageCounters.first;
      expect(interval.kind, UsageCounterKind.remaining);
      expect(interval.value, 120);
      expect(interval.unit, isNull); // the API's own count: not documented as tokens
      expect(interval.label, '区间 · general');
      expect(s.usageCounters[1].label, '每周 · general');
      expect(s.usageCounters[1].value, 900);
      // The zeroed M-plan model (counts zeroed out, only percentages) is not
      // recorded at all — no fabricated zeros.
      expect(s.usageCounters.every((c) => !c.key.contains('video')), isTrue);
      // Quota windows keep working as before.
      expect(s.windows, isNotEmpty);
    });
  });

  group('zai usage counters', () {
    test('resource package balances become remaining token lanes', () async {
      final requests = <http.Request>[];
      final client = MockClient((r) async {
        requests.add(r);
        if (r.url.toString().contains('/tokenAccounts/list/my')) {
          return http.Response.bytes(
            utf8.encode(
              jsonEncode({
                'rows': [
                  {
                    'tokenNo': 'bundle_1',
                    'resourcePackageName': '体验包',
                    'suitableModel': 'GLM-5.3-Flash',
                    'status': 'EFFECTIVE',
                    'displayStatus': 'ACTIVE',
                    'tokensMagnitude': 5000000,
                    'availableBalance': 2324340,
                  },
                ],
              }),
            ),
            200,
          );
        }
        return http.Response.bytes(
          utf8.encode('{"success":false,"code":500,"msg":"当前用户不存在coding plan"}'),
          200,
        );
      });
      final provider = ProviderRegistry.instance.byId('zai')!;
      final s = await provider.fetchSafely(
        AccountConfig(
          id: 'a',
          providerId: 'zai',
          label: 'zai',
          sourceType: SourceType.apiKey,
          secret: 'test-key',
        ),
        FetchContext(client: client, clock: () => DateTime.utc(2026, 12, 27, 6)),
      );
      expect(s.error, isNull);
      expect(s.usageCounters, hasLength(1));
      final counter = s.usageCounters.single;
      expect(counter.key, 'zai-pkg-bundle_1');
      expect(counter.kind, UsageCounterKind.remaining);
      expect(counter.value, 2324340);
      expect(counter.unit, 'tokens');
      expect(counter.label, '体验包 · GLM-5.3-Flash');
      expect(s.credits, isNotEmpty); // the package credit row is unchanged
    });
  });
}
