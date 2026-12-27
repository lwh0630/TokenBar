import 'package:flutter/material.dart';
import 'package:tokenbar_core/tokenbar_core.dart';

import '../../app/design/glass.dart';
import '../../l10n/app_localizations.dart';
import '../../state/app_controller.dart';
import '../format.dart';

/// 今日 / 本周 / 累计 usage of one account, in the account detail page.
///
/// Two data sources, both strictly "show what was observed, invent nothing":
/// - absolute counters the provider reports every poll (BigModel resource
///   packages, MiniMax plan counters). The app stores successive readings and
///   shows the deltas; usage only accumulates from the first stored snapshot on.
/// - per-model [ModelUsageSeries] data for sources that already produce it
///   (Cursor / Codex). A window that could not be read shows "—", never 0.
///
/// Accounts whose provider has neither (DeepSeek: money balance only, Kimi,
/// OpenRouter, ...) state that plainly instead of showing numbers.
class UsageStatsCard extends StatefulWidget {
  const UsageStatsCard({
    super.key,
    required this.controller,
    required this.snapshot,
    required this.now,
  });

  final AppController controller;
  final UsageSnapshot snapshot;
  final DateTime now;

  @override
  State<UsageStatsCard> createState() => _UsageStatsCardState();
}

class _UsageRow {
  const _UsageRow(this.label, this.unit, this.today, this.week, this.total);

  final String label;

  /// `tokens` or null (provider count → shown as the neutral localized unit).
  final String? unit;
  final double? today;
  final double? week;
  final double? total;
}

class _UsageStatsCardState extends State<UsageStatsCard> {
  Future<List<ModelUsageLane>>? _series;
  DateTime? _loadedFor;

  void _load(AppController c, UsageProvider? provider) {
    _loadedFor = c.lastRefresh;
    _series = provider?.hasModelUsage != true
        ? Future.value(const [])
        : _fetchSeries(c);
  }

  /// 今日 / 本周 / 累计 per model from the source's own [ModelUsageSeries].
  /// Every range is independent; a range that cannot be read stays unknown.
  Future<List<ModelUsageLane>> _fetchSeries(AppController c) async {
    final now = widget.now;
    final ranges = [
      usageDayStart(now),
      usageWeekStart(now),
      DateTime(2000),
    ];
    final series = await Future.wait([
      for (final since in ranges)
        c.modelUsage(widget.snapshot.accountId, since).catchError((_) => null),
    ]);
    return modelUsageLanes(today: series[0], week: series[1], total: series[2]);
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final provider = ProviderRegistry.instance.byId(widget.snapshot.providerId);
    // Recompute on every poll (the controller notifies after each refresh).
    final report = c.usageReport(widget.snapshot.accountId);
    if (_series == null || _loadedFor != c.lastRefresh) _load(c, provider);

    final rows = [
      for (final lane in report.lanes)
        _UsageRow(usageLaneLabel(l, lane.label), lane.unit, lane.today, lane.week, lane.total),
    ];

    return GlassCard(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(l.usageStatsTitle, style: theme.textTheme.titleMedium),
            if (report.trackingSince != null) ...[
              const SizedBox(height: 2),
              Text(
                '${l.usageTrackingNote} · '
                '${l.usageSince(_date(report.trackingSince!, widget.now))}',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
            const SizedBox(height: 12),
            FutureBuilder<List<ModelUsageLane>>(
              future: _series,
              builder: (context, snap) {
                final modelLanes = snap.connectionState != ConnectionState.done
                    ? null // still loading: decided below
                    : snap.data ?? const <ModelUsageLane>[];
                final allRows = [
                  ...rows,
                  for (final lane in modelLanes ?? const <ModelUsageLane>[])
                    _UsageRow(lane.model, 'tokens', lane.today, lane.week, lane.total),
                ];
                if (allRows.isEmpty) {
                  if (modelLanes == null) {
                    return const Center(
                      child: Padding(
                        padding: EdgeInsets.symmetric(vertical: 8),
                        child: SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ),
                      ),
                    );
                  }
                  return Text(
                    l.usageNoTokenStats,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  );
                }
                return _table(context, allRows);
              },
            ),
          ],
        ),
      ),
    );
  }

  Widget _table(BuildContext context, List<_UsageRow> rows) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final caption = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    final number = theme.textTheme.bodyMedium;
    Widget cell(String text) => SizedBox(
      width: 92,
      child: Text(text, textAlign: TextAlign.right, style: number),
    );
    Widget headerCell(String text) => SizedBox(
      width: 92,
      child: Text(text, textAlign: TextAlign.right, style: caption),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const Expanded(child: SizedBox()),
            headerCell(l.usageToday),
            headerCell(l.usageWeek),
            headerCell(l.usageTotal),
          ],
        ),
        const SizedBox(height: 4),
        for (final row in rows) ...[
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      row.label,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyMedium,
                    ),
                    Text(row.unit ?? l.usageCountUnit, style: caption),
                  ],
                ),
              ),
              cell(_value(row.today)),
              cell(_value(row.week)),
              cell(_value(row.total)),
            ],
          ),
          const SizedBox(height: 10),
        ],
      ],
    );
  }

  /// Numbers are counts/tokens: thousand separators. Null means "unknown"
  /// (the window could not be read) and never collapses into 0.
  String _value(double? v) => v == null ? '—' : formatCount(v);

  String _date(DateTime at, DateTime now) {
    final local = at.toLocal();
    String two(int v) => v.toString().padLeft(2, '0');
    final date = '${two(local.month)}-${two(local.day)}';
    return local.year == now.toLocal().year ? date : '${local.year}-$date';
  }
}
