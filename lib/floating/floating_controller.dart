import 'dart:async';
import 'dart:ui' show Offset, Rect, Size;

import 'package:flutter/foundation.dart';

import 'floating_geometry.dart';

/// The window operations the [FloatingController] needs from the platform.
/// Abstracted so the interaction logic can be tested without a real window.
abstract class FloatingWindowDriver {
  /// Moves / resizes the widget window (logical desktop coordinates).
  Future<void> setBounds(Rect bounds);

  /// Current mouse cursor position (logical desktop coordinates).
  Future<Offset> cursorPosition();

  /// Work area (screen minus taskbar) of the monitor nearest to [point].
  Future<Rect> workAreaAt(Offset point);

  /// Shows the window without giving it keyboard focus.
  Future<void> show();

  /// Closes the widget window.
  Future<void> close();
}

/// Behaviour of the desktop floating widget:
///
/// - resting, it is a small handle docked to a screen edge (or floating where
///   it was dropped);
/// - hovering the handle expands it into the details panel, leaving collapses it;
/// - dragging (the handle, or the panel's header) moves the window; dropping it
///   within [FloatingGeometry.snapDistance] of a work-area edge docks it again
///   in the collapsed state, otherwise it stays where it was dropped.
///
/// All pointer tracking is done by polling the cursor position (see
/// [pollInterval]) instead of relying on Flutter mouse-enter events, which are
/// unreliable while the native window is being moved or resized under the mouse.
class FloatingController extends ChangeNotifier {
  FloatingController({
    required this.driver,
    FloatingPlace? place,
    double initialPanelHeight = 240,
    this.pollInterval = const Duration(milliseconds: 120),
    this.hoverDelay = const Duration(milliseconds: 240),
    this.leaveDelay = const Duration(milliseconds: 180),
    this.onPlaceChanged,
  }) : _place = place ?? const FloatingDock(FloatingEdge.right, 0.5),
       _panelHeight = initialPanelHeight {
    _reportedPlace = _place.encode();
  }

  final FloatingWindowDriver driver;
  final Duration pollInterval;

  /// How long the cursor has to rest on the handle before the panel expands.
  final Duration hoverDelay;

  /// How long the cursor has to stay away from the panel before it collapses.
  final Duration leaveDelay;

  /// Called when the resting place changed (after a drag), with its encoding.
  final void Function(String place)? onPlaceChanged;

  FloatingPlace _place;
  double _panelHeight;
  Rect? _area;
  Rect? _bounds;
  bool _expanded = false;
  bool _dragging = false;
  bool _pressed = false;
  bool _started = false;
  bool _disposed = false;
  bool _polling = false;

  /// Set after a drop while the cursor is still on the widget: the panel must
  /// not pop open again until the cursor has left once.
  bool _suppressWhileInside = false;

  Timer? _timer;
  Timer? _hoverTimer;
  Timer? _leaveTimer;

  Rect _dragStartBounds = Rect.zero;
  Rect _dragStartArea = Rect.zero;
  Offset? _dragStartCursor;

  late String _reportedPlace;

  /// Where the handle rests when collapsed.
  FloatingPlace get place => _place;

  FloatingEdge? get dockedEdge => _place is FloatingDock ? (_place as FloatingDock).edge : null;

  /// Current window bounds; null before [start].
  Rect? get bounds => _bounds;

  /// Whether the details panel is open.
  bool get expanded => _expanded;

  bool get dragging => _dragging;

  bool get started => _started;

  /// Whether the collapsed handle runs vertically (left/right edge, or free).
  bool get vertical => FloatingGeometry.verticalHandle(_place);

  /// Positions the window at its resting place and shows it.
  Future<void> start() async {
    if (_started) return;
    _started = true;
    final place = _place;
    final reference = place is FloatingFree ? place.position : await driver.cursorPosition();
    final area = await driver.workAreaAt(reference);
    _area = area;
    if (place is FloatingFree) {
      _place = FloatingFree(
        FloatingGeometry.clampTopLeft(place.position, FloatingGeometry.handleSize(place), area),
      );
    }
    _bounds = _collapsedBounds(area);
    _applyBounds();
    try {
      await driver.show();
    } catch (e) {
      debugPrint('floating window show failed: $e');
    }
    _timer = Timer.periodic(pollInterval, (_) => _poll());
    _notify();
  }

  /// Height of the details panel for the current content; refreshed when the
  /// pushed state changes.
  void setPanelHeight(double height) {
    final next = height
        .clamp(FloatingGeometry.minPanelHeight, FloatingGeometry.maxPanelHeight)
        .toDouble();
    if ((next - _panelHeight).abs() < 0.5) return;
    _panelHeight = next;
    final area = _area;
    if (_expanded && !_dragging && area != null) {
      _bounds = _expandedBounds(area);
      _applyBounds();
      _notify();
    }
  }

  // ------------------------------------------------------------------ pointer

  /// A mouse button went down on the handle. While the button is held the
  /// handle does not expand on hover, so pressing and holding it starts a drag
  /// instead of replacing it with the details panel.
  void pointerDown() {
    _pressed = true;
    _hoverTimer?.cancel();
    _hoverTimer = null;
  }

  /// The mouse button was released (or the gesture went away).
  void pointerUp() {
    _pressed = false;
  }

  // ------------------------------------------------------------------ dragging

  /// A press-and-move started on the handle or on the panel header.
  ///
  /// The travel is measured from the cursor's screen position rather than from
  /// the pointer deltas the window receives: while the window itself is being
  /// moved under the cursor, those local deltas under-report the movement.
  void dragStart() {
    if (_dragging || _bounds == null) return;
    _dragging = true;
    _dragStartBounds = _bounds!;
    _dragStartArea = _area!;
    _dragStartCursor = null;
    _cancelHoverTimers();
    _notify();
    unawaited(_captureDragStart());
  }

  Future<void> _captureDragStart() async {
    try {
      final cursor = await driver.cursorPosition();
      if (!_dragging || _dragStartCursor != null) return;
      _dragStartCursor = cursor;
    } catch (e) {
      debugPrint('floating drag start failed: $e');
    }
  }

  /// The pointer moved while dragging: re-read the cursor and follow it.
  Future<void> dragUpdate() async {
    if (!_dragging) return;
    try {
      final cursor = await driver.cursorPosition();
      if (!_dragging) return;
      // The first reading becomes the origin (dragStart's own reading normally
      // has arrived long before).
      final origin = _dragStartCursor ??= cursor;
      final raw = _dragStartBounds.shift(cursor - origin);
      final next = FloatingGeometry.clampWhileDragging(raw.topLeft, raw.size, _dragStartArea);
      final bounds = next & raw.size;
      if (bounds == _bounds) return;
      _bounds = bounds;
      _applyBounds();
      _notify();
    } catch (e) {
      debugPrint('floating drag update failed: $e');
    }
  }

  /// Pointer released: dock when close enough to a work-area edge, otherwise
  /// stay at the dropped position.
  Future<void> dragEnd() async {
    if (!_dragging) return;
    _dragging = false;
    final before = _bounds!;
    final cursor = await driver.cursorPosition();
    final area = await driver.workAreaAt(before.center);
    _area = area;
    final dock = FloatingGeometry.snapTarget(before, area, cursor);
    if (dock != null) {
      _place = dock;
      _expanded = false;
      _bounds = _collapsedBounds(area);
      _suppressWhileInside = _bounds!.contains(cursor);
      _applyBounds();
      _reportPlace();
      _notify();
      return;
    }
    final Size size;
    final Offset topLeft;
    if (_expanded) {
      size = FloatingGeometry.fitPanel(Size(FloatingGeometry.panelWidth, _panelHeight), area);
      topLeft = FloatingGeometry.clampTopLeft(before.topLeft, size, area);
    } else {
      size = FloatingGeometry.handleSize(const FloatingFree(Offset.zero));
      topLeft = FloatingGeometry.clampTopLeft(before.topLeft, size, area);
    }
    _place = FloatingFree(topLeft);
    _bounds = topLeft & size;
    // A panel that stays open after the drop must not need the pointer to leave
    // before it can collapse; a dropped handle waits for the pointer to leave
    // once so it does not pop open right under the cursor.
    _suppressWhileInside = !_expanded && _bounds!.contains(cursor);
    _applyBounds();
    _reportPlace();
    _notify();
  }

  // ------------------------------------------------------------------ hover

  Future<void> _poll() async {
    if (_disposed || _polling || _dragging) return;
    _polling = true;
    try {
      final cursor = await driver.cursorPosition();
      if (_disposed || _dragging) return;
      final bounds = _bounds;
      if (bounds == null) return;
      final inside = bounds.contains(cursor);
      if (_expanded) {
        if (inside) {
          _leaveTimer?.cancel();
          _leaveTimer = null;
        } else {
          _leaveTimer ??= Timer(leaveDelay, () {
            _leaveTimer = null;
            unawaited(_collapseIfAway());
          });
        }
      } else if (inside) {
        if (!_suppressWhileInside && _hoverTimer == null) {
          _hoverTimer = Timer(hoverDelay, () {
            _hoverTimer = null;
            unawaited(_expandIfInside());
          });
        }
      } else {
        _suppressWhileInside = false;
        _hoverTimer?.cancel();
        _hoverTimer = null;
      }
    } catch (e) {
      debugPrint('floating hover poll failed: $e');
    } finally {
      _polling = false;
    }
  }

  Future<void> _expandIfInside() async {
    if (_disposed || _dragging || _pressed || _expanded || _suppressWhileInside) return;
    final bounds = _bounds;
    if (bounds == null) return;
    final cursor = await driver.cursorPosition();
    if (_disposed || _dragging || _pressed || _expanded || !bounds.contains(cursor)) return;
    final area = await driver.workAreaAt(bounds.center);
    _area = area;
    _expanded = true;
    _bounds = _expandedBounds(area);
    _applyBounds();
    _notify();
  }

  Future<void> _collapseIfAway() async {
    if (_disposed || _dragging || !_expanded) return;
    final bounds = _bounds;
    final area = _area;
    if (bounds == null || area == null) return;
    final cursor = await driver.cursorPosition();
    if (_disposed || _dragging || !_expanded || bounds.contains(cursor)) return;
    _expanded = false;
    _bounds = _collapsedBounds(area);
    _applyBounds();
    _notify();
  }

  // ------------------------------------------------------------------ helpers

  Rect _collapsedBounds(Rect area) {
    switch (_place) {
      case FloatingDock dock:
        return FloatingGeometry.dockedHandleRect(dock, area);
      case FloatingFree free:
        final size = FloatingGeometry.handleSize(free);
        return FloatingGeometry.clampTopLeft(free.position, size, area) & size;
    }
  }

  Rect _expandedBounds(Rect area) {
    final panel = Size(FloatingGeometry.panelWidth, _panelHeight);
    switch (_place) {
      case FloatingDock dock:
        return FloatingGeometry.dockedPanelRect(dock, area, panel);
      case FloatingFree free:
        return FloatingGeometry.freePanelRect(free.position, area, panel);
    }
  }

  void _applyBounds() {
    final bounds = _bounds;
    if (bounds == null) return;
    unawaited(
      driver.setBounds(bounds).catchError((Object e) {
        debugPrint('floating setBounds failed: $e');
      }),
    );
  }

  void _reportPlace() {
    final code = _place.encode();
    if (code == _reportedPlace) return;
    _reportedPlace = code;
    onPlaceChanged?.call(code);
  }

  void _cancelHoverTimers() {
    _hoverTimer?.cancel();
    _hoverTimer = null;
    _leaveTimer?.cancel();
    _leaveTimer = null;
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _timer = null;
    _cancelHoverTimers();
    super.dispose();
  }
}
