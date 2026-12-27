import 'dart:math' as math;
import 'dart:ui' show Offset, Rect, Size;

/// Screen edge the floating widget docks to.
enum FloatingEdge { left, right, top, bottom }

/// Resting position of the floating widget.
sealed class FloatingPlace {
  const FloatingPlace();

  /// Compact, settings-safe encoding (see [parseFloatingPlace]).
  String encode();
}

/// Docked to a screen [edge]; [offset] (0..1) is the handle's centre along
/// that edge (the work area's height for left/right, width for top/bottom).
class FloatingDock extends FloatingPlace {
  const FloatingDock(this.edge, this.offset);

  final FloatingEdge edge;
  final double offset;

  @override
  String encode() => '${edge.name}@${offset.toStringAsFixed(4)}';

  @override
  bool operator ==(Object other) =>
      other is FloatingDock && other.edge == edge && (other.offset - offset).abs() < 1e-6;

  @override
  int get hashCode => Object.hash(edge, offset.toStringAsFixed(4));

  @override
  String toString() => 'FloatingDock(${edge.name}, $offset)';
}

/// Free on the desktop: top-left corner of the resting handle in logical
/// desktop coordinates.
class FloatingFree extends FloatingPlace {
  const FloatingFree(this.position);

  final Offset position;

  @override
  String encode() => 'free@${position.dx.round()},${position.dy.round()}';

  @override
  bool operator ==(Object other) => other is FloatingFree && other.position == position;

  @override
  int get hashCode => position.hashCode;

  @override
  String toString() => 'FloatingFree($position)';
}

/// Parses [FloatingPlace.encode]; null for empty or malformed input.
FloatingPlace? parseFloatingPlace(String? code) {
  if (code == null || code.isEmpty) return null;
  final at = code.indexOf('@');
  if (at <= 0) return null;
  final kind = code.substring(0, at);
  final value = code.substring(at + 1);
  if (kind == 'free') {
    final parts = value.split(',');
    if (parts.length != 2) return null;
    final x = double.tryParse(parts[0]);
    final y = double.tryParse(parts[1]);
    if (x == null || y == null || !x.isFinite || !y.isFinite) return null;
    return FloatingFree(Offset(x, y));
  }
  for (final edge in FloatingEdge.values) {
    if (edge.name == kind) {
      final offset = double.tryParse(value);
      if (offset == null || !offset.isFinite) return null;
      return FloatingDock(edge, offset.clamp(0.0, 1.0).toDouble());
    }
  }
  return null;
}

/// Pure geometry of the floating widget: where the collapsed handle and the
/// expanded panel sit for a given [FloatingPlace], and where a drop docks.
abstract final class FloatingGeometry {
  /// Thickness of the handle pill (its side across the screen edge).
  static const handleThickness = 20.0;

  /// Length of the handle pill along the screen edge.
  static const handleLength = 64.0;

  /// Width of the expanded details panel.
  static const panelWidth = 316.0;

  /// Bounds of the expanded panel height.
  static const minPanelHeight = 132.0;
  static const maxPanelHeight = 560.0;

  /// How close (logical px) a dropped window has to be to a work-area edge to dock.
  static const snapDistance = 24.0;

  /// Part of the widget that must stay on screen while it is being dragged.
  static const keepVisible = 36.0;

  static const _freeHandleSize = Size(handleThickness, handleLength);

  /// Whether the handle runs vertically (docked to the left or right edge, or
  /// floating freely).
  static bool verticalHandle(FloatingPlace place) =>
      place is! FloatingDock || place.edge == FloatingEdge.left || place.edge == FloatingEdge.right;

  static Size handleSize(FloatingPlace place) =>
      verticalHandle(place) ? _freeHandleSize : const Size(handleLength, handleThickness);

  /// Clamped handle offset so the whole handle stays inside the work area.
  static double clampOffset(FloatingEdge edge, double offset, Rect area) {
    final along = edge == FloatingEdge.left || edge == FloatingEdge.right
        ? area.height
        : area.width;
    final half = along <= 0 ? 0.5 : (handleLength / 2 / along).clamp(0.0, 0.5);
    return offset.clamp(half, 1 - half).toDouble();
  }

  /// Collapsed handle rect for a docked place: flush with the screen edge,
  /// centred at [FloatingDock.offset].
  static Rect dockedHandleRect(FloatingDock dock, Rect area) {
    final o = clampOffset(dock.edge, dock.offset, area);
    switch (dock.edge) {
      case FloatingEdge.left:
        return Rect.fromLTWH(
          area.left,
          area.top + o * area.height - handleLength / 2,
          handleThickness,
          handleLength,
        );
      case FloatingEdge.right:
        return Rect.fromLTWH(
          area.right - handleThickness,
          area.top + o * area.height - handleLength / 2,
          handleThickness,
          handleLength,
        );
      case FloatingEdge.top:
        return Rect.fromLTWH(
          area.left + o * area.width - handleLength / 2,
          area.top,
          handleLength,
          handleThickness,
        );
      case FloatingEdge.bottom:
        return Rect.fromLTWH(
          area.left + o * area.width - handleLength / 2,
          area.bottom - handleThickness,
          handleLength,
          handleThickness,
        );
    }
  }

  /// Clamps the panel size to the work area (tiny screens).
  static Size fitPanel(Size panel, Rect area) => Size(
    math.min(panel.width, area.width),
    panel.height.clamp(minPanelHeight, maxPanelHeight).clamp(0.0, math.max(0.0, area.height)),
  );

  /// Expanded panel rect for a docked place: the panel opens inward from the
  /// edge, centred on the handle and kept on screen; it always covers the handle.
  static Rect dockedPanelRect(FloatingDock dock, Rect area, Size panel) {
    final size = fitPanel(panel, area);
    final handle = dockedHandleRect(dock, area);
    final double x;
    final double y;
    switch (dock.edge) {
      case FloatingEdge.left:
        x = area.left;
        y = handle.center.dy - size.height / 2;
      case FloatingEdge.right:
        x = area.right - size.width;
        y = handle.center.dy - size.height / 2;
      case FloatingEdge.top:
        y = area.top;
        x = handle.center.dx - size.width / 2;
      case FloatingEdge.bottom:
        y = area.bottom - size.height;
        x = handle.center.dx - size.width / 2;
    }
    return Rect.fromLTWH(
      _clamp(x, area.left, area.right - size.width),
      _clamp(y, area.top, area.bottom - size.height),
      size.width,
      size.height,
    );
  }

  /// Top-left corner for a rectangle of [size] that starts at [topLeft] and
  /// stays inside [area].
  static Offset clampTopLeft(Offset topLeft, Size size, Rect area) => Offset(
    _clamp(topLeft.dx, area.left, area.right - size.width),
    _clamp(topLeft.dy, area.top, area.bottom - size.height),
  );

  /// Expanded panel rect for a free place: grows from the handle's corner and
  /// shifts left/up as needed so the panel fits on screen (still covering the
  /// handle).
  static Rect freePanelRect(Offset anchor, Rect area, Size panel) {
    final size = fitPanel(panel, area);
    return clampTopLeft(anchor, size, area) & size;
  }

  /// Where a window dropped with [bounds] docks, or null when it is not within
  /// [threshold] of a work-area edge. The handle lands at [pointer] along that edge.
  static FloatingDock? snapTarget(
    Rect bounds,
    Rect area,
    Offset pointer, {
    double threshold = snapDistance,
  }) {
    final gaps = <FloatingEdge, double>{
      FloatingEdge.left: bounds.left - area.left,
      FloatingEdge.right: area.right - bounds.right,
      FloatingEdge.top: bounds.top - area.top,
      FloatingEdge.bottom: area.bottom - bounds.bottom,
    };
    var edge = FloatingEdge.left;
    var best = double.infinity;
    gaps.forEach((e, gap) {
      if (gap < best) {
        best = gap;
        edge = e;
      }
    });
    if (best > threshold) return null;
    final offset = switch (edge) {
      FloatingEdge.left || FloatingEdge.right => (pointer.dy - area.top) / area.height,
      FloatingEdge.top || FloatingEdge.bottom => (pointer.dx - area.left) / area.width,
    };
    return FloatingDock(edge, clampOffset(edge, offset, area));
  }

  /// Keeps a window being dragged from disappearing: at least [keepVisible]
  /// pixels stay inside [area] on each axis.
  static Offset clampWhileDragging(Offset topLeft, Size size, Rect area) => Offset(
    _clamp(topLeft.dx, area.left - size.width + keepVisible, area.right - keepVisible),
    _clamp(topLeft.dy, area.top - size.height + keepVisible, area.bottom - keepVisible),
  );

  static double _clamp(double value, double lo, double hi) {
    if (hi < lo) return lo;
    return value.clamp(lo, hi).toDouble();
  }
}
