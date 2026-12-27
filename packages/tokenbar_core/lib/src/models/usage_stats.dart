import 'model_usage.dart';

/// Kind of an absolute usage counter reported by a provider.
enum UsageCounterKind {
  /// Value goes DOWN while the resource is consumed (for example the remaining
  /// tokens of a BigModel resource package). Usage between two readings is
  /// `prev - cur`.
  remaining,

  /// Value goes UP while the resource is consumed (a used-so-far counter).
  /// Usage between two readings is `cur - prev`.
  used;

  String toJson() => this == UsageCounterKind.remaining ? 'r' : 'u';

  static UsageCounterKind fromJson(String? value) =>
      value == 'u' ? UsageCounterKind.used : UsageCounterKind.remaining;
}

/// One absolute counter reading inside a snapshot: the remaining tokens of a
/// BigModel resource package, a per-model request counter of MiniMax, and so
/// on. Names and numbers only — never credentials or prompts.
///
/// The value is what the provider reports right now (an absolute level, not a
/// delta); successive readings are stored by the app and turned into
/// 今日/本周/累计 usage by [summarizeUsageStats].
class UsageCounter {
  const UsageCounter({
    required this.key,
    required this.label,
    required this.kind,
    required this.value,
    this.unit,
  });

  /// Stable lane id within one account, e.g. `zai-pkg-bundle_1`.
  final String key;

  /// Display label exactly as the source reports it (translated by the app the
  /// same way provider window labels are).
  final String label;
  final UsageCounterKind kind;

  /// Absolute counter value at reading time.
  final double value;

  /// Unit when the provider documents one (`tokens`). Null when the unit is the
  /// provider's own count that must not be presented as tokens or money.
  final String? unit;

  UsageCounter copyWith({String? label, double? value}) => UsageCounter(
    key: key,
    label: label ?? this.label,
    kind: kind,
    value: value ?? this.value,
    unit: unit,
  );

  Map<String, Object?> toJson() => {
    'k': key,
    'l': label,
    'd': kind.toJson(),
    'v': value,
    if (unit != null) 'u': unit,
  };

  factory UsageCounter.fromJson(Map<String, Object?> json) => UsageCounter(
    key: json['k'] as String,
    label: (json['l'] as String?) ?? (json['k'] as String),
    kind: UsageCounterKind.fromJson(json['d'] as String?),
    value: (json['v'] as num?)?.toDouble() ?? 0,
    unit: json['u'] as String?,
  );
}

/// One stored poll result for one account: the absolute counters observed at
/// [at]. The app keeps one entry per account per poll.
class UsageStatsEntry {
  const UsageStatsEntry({
    required this.accountId,
    required this.at,
    required this.counters,
  });

  final String accountId;
  final DateTime at;
  final List<UsageCounter> counters;

  Map<String, Object?> toJson() => {
    'a': accountId,
    't': at.toUtc().toIso8601String(),
    'c': [for (final c in counters) c.toJson()],
  };

  factory UsageStatsEntry.fromJson(Map<String, Object?> json) => UsageStatsEntry(
    accountId: json['a'] as String,
    at: DateTime.parse(json['t'] as String),
    counters: ((json['c'] as List?) ?? const [])
        .map((e) => UsageCounter.fromJson((e as Map).cast<String, Object?>()))
        .toList(),
  );
}

/// Local midnight of the day containing [time].
DateTime usageDayStart(DateTime time) {
  final local = time.toLocal();
  return DateTime(local.year, local.month, local.day);
}

/// Local midnight of the Monday starting the week containing [time] (ISO weeks,
/// matching the 中文 "本周" reading). Built through the DateTime constructor so
/// daylight-saving shifts keep the result at midnight of the right day.
DateTime usageWeekStart(DateTime time) {
  final local = time.toLocal();
  return DateTime(local.year, local.month, local.day - (local.weekday - DateTime.monday));
}

/// Consumed amount between two readings of the same lane, or null when they are
/// not comparable (the lane restarted: kind or unit changed between polls).
///
/// Never negative: a window reset or a newly granted package between two polls
/// is not usage, it is simply not counted. Only usage actually observed between
/// two stored readings accumulates — anything before the first stored reading
/// is unknowable and must never be invented.
double? usageDelta(UsageCounter prev, UsageCounter cur) {
  if (prev.key != cur.key || prev.kind != cur.kind || prev.unit != cur.unit) return null;
  final raw = cur.kind == UsageCounterKind.remaining
      ? prev.value - cur.value
      : cur.value - prev.value;
  return raw > 0 ? raw : 0;
}

/// Usage of one counter lane over the three windows the app shows.
class UsageLaneStats {
  const UsageLaneStats({
    required this.key,
    required this.label,
    required this.kind,
    this.unit,
    this.today = 0,
    this.week = 0,
    this.total = 0,
    this.firstSeen,
  });

  final String key;
  final String label;
  final UsageCounterKind kind;
  final String? unit;
  final double today;
  final double week;
  final double total;

  /// When tracking of this lane started (first stored reading). Null for lanes
  /// that never had a reading. Usage before that moment is unknowable.
  final DateTime? firstSeen;
}

/// Per-window usage for the detail page's usage-statistics card.
class UsageStatsReport {
  const UsageStatsReport({required this.lanes, this.trackingSince});

  final List<UsageLaneStats> lanes;

  /// Earliest stored reading across all lanes; null when nothing is stored.
  final DateTime? trackingSince;

  bool get isEmpty => lanes.isEmpty;
}

/// Aggregates stored readings into 今日 / 本周 / 累计 per lane.
///
/// Each delta is attributed to the bucket of the *later* reading (local time).
/// [accumulated] carries the store's frozen cumulative totals per key; when a
/// key is present there it wins over the sum over [entries], because pruning
/// removes old readings whose deltas were already counted into it.
UsageStatsReport summarizeUsageStats(
  Iterable<UsageStatsEntry> entries,
  DateTime now, {
  Map<String, double>? accumulated,
}) {
  final dayStart = usageDayStart(now);
  final weekStart = usageWeekStart(now);
  final lanes = <String, List<(DateTime, UsageCounter)>>{};
  DateTime? trackingSince;
  for (final entry in entries) {
    if (trackingSince == null || entry.at.isBefore(trackingSince)) trackingSince = entry.at;
    for (final counter in entry.counters) {
      lanes.putIfAbsent(counter.key, () => []).add((entry.at, counter));
    }
  }
  final result = <UsageLaneStats>[];
  for (final key in lanes.keys) {
    final readings = lanes[key]!..sort((a, b) => a.$1.compareTo(b.$1));
    double today = 0;
    double week = 0;
    double sumAll = 0;
    for (var i = 1; i < readings.length; i++) {
      final delta = usageDelta(readings[i - 1].$2, readings[i].$2);
      if (delta == null) continue;
      final localAt = readings[i].$1.toLocal();
      if (!localAt.isBefore(dayStart)) today += delta;
      if (!localAt.isBefore(weekStart)) week += delta;
      sumAll += delta;
    }
    final last = readings.last.$2;
    result.add(
      UsageLaneStats(
        key: key,
        label: last.label,
        kind: last.kind,
        unit: last.unit,
        today: today,
        week: week,
        total: accumulated?[key] ?? sumAll,
        firstSeen: readings.first.$1,
      ),
    );
  }
  result.sort((a, b) => a.key.compareTo(b.key));
  return UsageStatsReport(lanes: result, trackingSince: trackingSince);
}

/// Tokens used per model over one [ModelUsageSeries] (the per-model data Cursor /
/// Codex local logs already produce). An absent series yields an empty map: the
/// window is unknown, never zero.
Map<String, double> modelUsageTotals(ModelUsageSeries? series) {
  if (series == null) return const {};
  final totals = <String, double>{};
  for (final bucket in series.buckets) {
    for (final usage in bucket.usage) {
      totals[usage.model] = (totals[usage.model] ?? 0) + usage.tokens;
    }
  }
  return totals;
}

/// One per-model row built from [ModelUsageSeries] data. Values are null when
/// the window could not be read at all — shown as unknown, never as 0.
class ModelUsageLane {
  const ModelUsageLane({required this.model, this.today, this.week, this.total});

  final String model;
  final double? today;
  final double? week;
  final double? total;
}

/// Per-model 今日/本周/累计 rows for sources that report per-model data through
/// [ModelUsageSeries] (Cursor / Codex). Each window is independent: a missing
/// series leaves its column unknown.
List<ModelUsageLane> modelUsageLanes({
  required ModelUsageSeries? today,
  required ModelUsageSeries? week,
  required ModelUsageSeries? total,
}) {
  if (today == null && week == null && total == null) return const [];
  final models = <String>{
    ...modelUsageTotals(today).keys,
    ...modelUsageTotals(week).keys,
    ...modelUsageTotals(total).keys,
  };
  final t = modelUsageTotals(today);
  final w = modelUsageTotals(week);
  final a = modelUsageTotals(total);
  final lanes = [
    for (final model in models)
      ModelUsageLane(
        model: model,
        today: t[model] != null ? t[model] : (today == null ? null : 0),
        week: w[model] != null ? w[model] : (week == null ? null : 0),
        total: a[model] != null ? a[model] : (total == null ? null : 0),
      ),
  ]..sort((x, y) {
    final byTotal = (y.total ?? -1).compareTo(x.total ?? -1);
    return byTotal != 0 ? byTotal : x.model.compareTo(y.model);
  });
  return lanes;
}
