import 'dart:async';

import 'package:flutter/material.dart';
import 'package:tokenbar_core/tokenbar_core.dart';

import '../app/design/background.dart';
import '../app/design/glass.dart';
import '../app/design/tokens.dart';
import '../app/theme.dart';
import '../l10n/app_localizations.dart';
import '../ui/format.dart';
import '../ui/widgets/provider_badge.dart';
import '../ui/widgets/usage_bar.dart';
import 'floating_controller.dart';
import 'floating_geometry.dart';
import 'floating_state.dart';

/// Panel metrics: the window is sized before the first frame, so the height of
/// the panel for a given state must be known without laying widgets out
/// (mirrors the layout of the widgets below; the list scrolls if it is off).
abstract final class FloatingPanelMetrics {
  static double heightFor(List<UsageSnapshot> snapshots) {
    if (snapshots.isEmpty) return FloatingGeometry.minPanelHeight;
    const header = 46.0, listPadding = 10.0, border = 2.0, gap = 8.0;
    var tiles = 0.0;
    for (final s in snapshots) {
      final windows = s.windows.take(2).toList();
      final credits = s.credits.take(windows.isEmpty ? 2 : 1).length;
      var h = 37.0 + credits * 23.0;
      for (final w in windows) {
        h += w.resetsAt == null ? 36.0 : 54.0;
      }
      if (s.hasError) h += (windows.isEmpty && credits == 0) ? 38.0 : 20.0;
      tiles += h;
    }
    tiles += gap * (snapshots.length - 1);
    final total = header + listPadding + tiles + border;
    return total.clamp(FloatingGeometry.minPanelHeight, FloatingGeometry.maxPanelHeight).toDouble();
  }
}

/// Content of the floating widget window: the small handle while collapsed,
/// the details panel while expanded.
class FloatingView extends StatelessWidget {
  const FloatingView({
    super.key,
    required this.controller,
    required this.payload,
    required this.now,
    required this.onRefresh,
    required this.onOpenMain,
    required this.onHide,
  });

  final FloatingController controller;
  final FloatingPayload? payload;
  final DateTime now;
  final VoidCallback onRefresh;
  final VoidCallback onOpenMain;
  final VoidCallback onHide;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) {
        if (controller.bounds == null) return const SizedBox.shrink();
        if (controller.expanded) {
          return _DetailsPanel(
            controller: controller,
            payload: payload,
            now: now,
            onRefresh: onRefresh,
            onOpenMain: onOpenMain,
            onHide: onHide,
          );
        }
        return _Handle(controller: controller, payload: payload);
      },
    );
  }
}

/// Remaining quota of the most constrained window across all snapshots, or
/// null when there is no quota data (drives the handle's status colour).
double? tightestRemaining(FloatingPayload? payload) {
  double? best;
  for (final s in payload?.snapshots ?? const <UsageSnapshot>[]) {
    for (final w in s.windows) {
      final r = w.remainingPercent;
      if (best == null || r < best) best = r;
    }
  }
  return best;
}

class _Handle extends StatelessWidget {
  const _Handle({required this.controller, required this.payload});

  final FloatingController controller;
  final FloatingPayload? payload;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final g = context.glass;
    final remaining = tightestRemaining(payload);
    final accent = remaining == null
        ? theme.colorScheme.onSurfaceVariant
        : quotaColor(remaining, theme.brightness);
    return MouseRegion(
      cursor: SystemMouseCursors.grab,
      child: Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: (_) => controller.pointerDown(),
        onPointerUp: (_) => controller.pointerUp(),
        onPointerCancel: (_) => controller.pointerUp(),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onPanStart: (_) => controller.dragStart(),
          onPanUpdate: (_) => unawaited(controller.dragUpdate()),
          onPanEnd: (_) => unawaited(controller.dragEnd()),
          onPanCancel: () => unawaited(controller.dragEnd()),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: g.panel,
              border: Border.all(color: g.hairline),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Center(
              child: _GripDots(vertical: controller.vertical, color: accent),
            ),
          ),
        ),
      ),
    );
  }
}

/// The three dots that make the collapsed widget read as a grip handle.
class _GripDots extends StatelessWidget {
  const _GripDots({required this.vertical, required this.color});

  final bool vertical;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final dot = Container(
      width: 4,
      height: 4,
      decoration: BoxDecoration(color: color, shape: BoxShape.circle),
    );
    return Flex(
      direction: vertical ? Axis.vertical : Axis.horizontal,
      mainAxisSize: MainAxisSize.min,
      children: [
        dot,
        SizedBox(width: vertical ? 0 : 4, height: vertical ? 4 : 0),
        dot,
        SizedBox(width: vertical ? 0 : 4, height: vertical ? 4 : 0),
        dot,
      ],
    );
  }
}

class _DetailsPanel extends StatelessWidget {
  const _DetailsPanel({
    required this.controller,
    required this.payload,
    required this.now,
    required this.onRefresh,
    required this.onOpenMain,
    required this.onHide,
  });

  final FloatingController controller;
  final FloatingPayload? payload;
  final DateTime now;
  final VoidCallback onRefresh;
  final VoidCallback onOpenMain;
  final VoidCallback onHide;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final g = context.glass;
    final radius = BorderRadius.circular(8);
    final snapshots = payload?.snapshots ?? const <UsageSnapshot>[];
    final palette = BackgroundPalette.of(payload?.background ?? BackgroundStyle.aurora, g);
    final base = palette.base;
    final glow = g.isDark ? 0.34 : 0.42;
    final gradient = LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [
        Color.alphaBlend(palette.a.withValues(alpha: glow), base),
        base,
        Color.alphaBlend(palette.c.withValues(alpha: glow * 0.8), base),
      ],
    );
    return ClipRRect(
      borderRadius: radius,
      child: Material(
        type: MaterialType.transparency,
        child: DecoratedBox(
          decoration: BoxDecoration(
            gradient: gradient,
            borderRadius: radius,
            border: Border.all(color: g.hairline),
          ),
          child: Column(
            children: [
              _PanelHeader(
                controller: controller,
                payload: payload,
                now: now,
                onRefresh: onRefresh,
                onOpenMain: onOpenMain,
                onHide: onHide,
              ),
              Expanded(
                child: snapshots.isEmpty
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.all(20),
                          child: Text(
                            l.noAccountsYetPanel,
                            textAlign: TextAlign.center,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                      )
                    : ListView.separated(
                        padding: const EdgeInsets.fromLTRB(10, 2, 10, 8),
                        itemCount: snapshots.length,
                        separatorBuilder: (_, _) => const SizedBox(height: 8),
                        itemBuilder: (_, i) => _AccountTile(snapshot: snapshots[i], now: now),
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _PanelHeader extends StatelessWidget {
  const _PanelHeader({
    required this.controller,
    required this.payload,
    required this.now,
    required this.onRefresh,
    required this.onOpenMain,
    required this.onHide,
  });

  final FloatingController controller;
  final FloatingPayload? payload;
  final DateTime now;
  final VoidCallback onRefresh;
  final VoidCallback onOpenMain;
  final VoidCallback onHide;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurfaceVariant;
    final updatedAt = payload?.updatedAt;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onPanStart: (_) => controller.dragStart(),
      onPanUpdate: (_) => unawaited(controller.dragUpdate()),
      onPanEnd: (_) => unawaited(controller.dragEnd()),
      onPanCancel: () => unawaited(controller.dragEnd()),
      child: MouseRegion(
        cursor: SystemMouseCursors.grab,
        child: SizedBox(
          height: 46,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(10, 4, 6, 0),
            child: Row(
              children: [
                Icon(Icons.drag_indicator, size: 16, color: muted),
                const SizedBox(width: 2),
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'TokenBar',
                        style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      if (updatedAt != null)
                        Text(
                          l.updatedAgo(agoLabel(l, updatedAt, now)),
                          style: theme.textTheme.labelSmall?.copyWith(color: muted),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                    ],
                  ),
                ),
                Tooltip(
                  message: l.refresh,
                  child: GlassButton(
                    kind: GlassButtonKind.ghost,
                    compact: true,
                    icon: Icons.refresh,
                    onPressed: onRefresh,
                  ),
                ),
                Tooltip(
                  message: l.openTokenBar,
                  child: GlassButton(
                    kind: GlassButtonKind.ghost,
                    compact: true,
                    icon: Icons.open_in_new,
                    onPressed: onOpenMain,
                  ),
                ),
                Tooltip(
                  message: l.floatingHide,
                  child: GlassButton(
                    kind: GlassButtonKind.ghost,
                    compact: true,
                    icon: Icons.close,
                    onPressed: onHide,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _AccountTile extends StatelessWidget {
  const _AccountTile({required this.snapshot, required this.now});

  final UsageSnapshot snapshot;
  final DateTime now;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurfaceVariant;
    final s = snapshot;
    final provider = ProviderRegistry.instance.byId(s.providerId);
    final windows = s.windows.take(2).toList();
    final credits = s.credits.take(windows.isEmpty ? 2 : 1).toList();
    return GlassCard(
      blur: 0,
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 9),
      radius: Rd.md,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              ProviderBadge(providerId: s.providerId, size: 20),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  s.accountLabel ?? provider?.displayName ?? s.providerId,
                  style: theme.textTheme.titleSmall,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (s.plan != null) ...[
                const SizedBox(width: 6),
                Text(planLabel(s.plan), style: theme.textTheme.labelSmall?.copyWith(color: muted)),
              ],
            ],
          ),
          if (s.hasError && windows.isEmpty && credits.isEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                s.error!,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.error),
              ),
            ),
          for (final w in windows) ...[
            const SizedBox(height: 7),
            Row(
              children: [
                Expanded(
                  child: Text(
                    windowLabel(l, w),
                    style: theme.textTheme.bodySmall?.copyWith(color: muted),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                Text(
                  formatPercent(w.remainingPercent),
                  style: theme.textTheme.bodySmall?.copyWith(
                    fontWeight: FontWeight.w700,
                    color: quotaColor(w.remainingPercent, theme.brightness),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 3),
            UsageBar(remaining: w.remainingPercent, height: 5),
            if (w.timeUntilReset(now) case final reset?)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(
                  resetsInLabel(l, reset),
                  style: theme.textTheme.labelSmall?.copyWith(color: muted),
                ),
              ),
          ],
          for (final credit in credits)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      creditsLabel(l, credit),
                      style: theme.textTheme.bodySmall?.copyWith(color: muted),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Text(
                    creditsValue(l, credit),
                    style: theme.textTheme.bodySmall?.copyWith(fontWeight: FontWeight.w600),
                  ),
                ],
              ),
            ),
          if (s.hasError && (windows.isNotEmpty || credits.isNotEmpty))
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                l.staleDataNotice(s.error!),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelSmall?.copyWith(color: theme.colorScheme.tertiary),
              ),
            ),
        ],
      ),
    );
  }
}
