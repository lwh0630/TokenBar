import 'dart:ui' show Offset, Rect, Size;

import 'package:flutter_test/flutter_test.dart';
import 'package:token_bar/floating/floating_geometry.dart';

void main() {
  const area = Rect.fromLTWH(0, 0, 1920, 1040);

  group('FloatingPlace encoding', () {
    test('docked and free places round-trip', () {
      const dock = FloatingDock(FloatingEdge.left, 0.25);
      expect(dock.encode(), 'left@0.2500');
      expect(parseFloatingPlace('left@0.2500'), dock);

      const free = FloatingFree(Offset(120, 300));
      expect(free.encode(), 'free@120,300');
      expect(parseFloatingPlace('free@120,300'), free);
    });

    test('malformed or empty input parses to null', () {
      expect(parseFloatingPlace(null), isNull);
      expect(parseFloatingPlace(''), isNull);
      expect(parseFloatingPlace('left'), isNull);
      expect(parseFloatingPlace('middle@0.5'), isNull);
      expect(parseFloatingPlace('left@nope'), isNull);
      expect(parseFloatingPlace('free@10'), isNull);
      expect(parseFloatingPlace('free@a,b'), isNull);
      expect(parseFloatingPlace('top@NaN'), isNull);
    });

    test('offsets are clamped to 0..1', () {
      expect(parseFloatingPlace('bottom@2')!.encode(), 'bottom@1.0000');
      expect((parseFloatingPlace('bottom@-1')! as FloatingDock).offset, 0.0);
    });
  });

  group('docked handle rect', () {
    test('sits flush with each edge, centred at the offset', () {
      expect(
        FloatingGeometry.dockedHandleRect(const FloatingDock(FloatingEdge.left, 0.5), area),
        const Rect.fromLTWH(0, 488, 20, 64),
      );
      expect(
        FloatingGeometry.dockedHandleRect(const FloatingDock(FloatingEdge.right, 0.5), area),
        const Rect.fromLTWH(1900, 488, 20, 64),
      );
      expect(
        FloatingGeometry.dockedHandleRect(const FloatingDock(FloatingEdge.top, 0.5), area),
        const Rect.fromLTWH(928, 0, 64, 20),
      );
      expect(
        FloatingGeometry.dockedHandleRect(const FloatingDock(FloatingEdge.bottom, 0.5), area),
        const Rect.fromLTWH(928, 1020, 64, 20),
      );
    });

    test('the handle never hangs off the work area', () {
      expect(
        FloatingGeometry.dockedHandleRect(const FloatingDock(FloatingEdge.left, 0), area).top,
        0,
      );
      expect(
        FloatingGeometry.dockedHandleRect(const FloatingDock(FloatingEdge.left, 1), area).bottom,
        1040,
      );
      expect(
        FloatingGeometry.dockedHandleRect(const FloatingDock(FloatingEdge.top, 0), area).left,
        0,
      );
      expect(
        FloatingGeometry.dockedHandleRect(const FloatingDock(FloatingEdge.bottom, 1), area).right,
        1920,
      );
    });

    test('a taskbar-shifted work area moves the handle with it', () {
      const shifted = Rect.fromLTWH(0, 0, 1920, 1000);
      expect(
        FloatingGeometry.dockedHandleRect(const FloatingDock(FloatingEdge.bottom, 0.5), shifted),
        Rect.fromLTWH(928, 980, 64, 20),
      );
    });
  });

  group('docked panel rect', () {
    const panel = Size(316, 300);

    test('opens inward from the edge, centred on the handle', () {
      expect(
        FloatingGeometry.dockedPanelRect(const FloatingDock(FloatingEdge.left, 0.5), area, panel),
        const Rect.fromLTWH(0, 370, 316, 300),
      );
      expect(
        FloatingGeometry.dockedPanelRect(const FloatingDock(FloatingEdge.right, 0.5), area, panel),
        const Rect.fromLTWH(1604, 370, 316, 300),
      );
      expect(
        FloatingGeometry.dockedPanelRect(const FloatingDock(FloatingEdge.top, 0.5), area, panel),
        const Rect.fromLTWH(802, 0, 316, 300),
      );
      expect(
        FloatingGeometry.dockedPanelRect(const FloatingDock(FloatingEdge.bottom, 0.5), area, panel),
        const Rect.fromLTWH(802, 740, 316, 300),
      );
    });

    test('stays on screen and always covers the handle', () {
      for (final edge in FloatingEdge.values) {
        for (final offset in [0.0, 0.02, 0.5, 0.98, 1.0]) {
          final dock = FloatingDock(edge, offset);
          final rect = FloatingGeometry.dockedPanelRect(dock, area, panel);
          final handle = FloatingGeometry.dockedHandleRect(dock, area);
          expect(area.contains(rect.topLeft), isTrue, reason: '$dock topLeft');
          expect(
            area.contains(rect.bottomRight - const Offset(0.01, 0.01)),
            isTrue,
            reason: '$dock',
          );
          expect(rect.left <= handle.left && rect.top <= handle.top, isTrue, reason: '$dock');
          expect(
            rect.right >= handle.right && rect.bottom >= handle.bottom,
            isTrue,
            reason: '$dock',
          );
        }
      }
    });

    test('panel height is clamped to its bounds and the work area', () {
      expect(FloatingGeometry.fitPanel(const Size(316, 20), area), const Size(316, 132));
      expect(FloatingGeometry.fitPanel(const Size(316, 9999), area), const Size(316, 560));
      expect(
        FloatingGeometry.fitPanel(const Size(316, 400), const Rect.fromLTWH(0, 0, 1920, 300)),
        const Size(316, 300),
      );
    });
  });

  group('free placement', () {
    test('clamps the handle and the panel into the work area', () {
      expect(
        FloatingGeometry.clampTopLeft(const Offset(-50, 2000), const Size(20, 64), area),
        const Offset(0, 976),
      );
      final rect = FloatingGeometry.freePanelRect(
        const Offset(1800, 900),
        area,
        const Size(316, 300),
      );
      expect(rect, const Rect.fromLTWH(1604, 740, 316, 300));
      final handle = const Rect.fromLTWH(1800, 900, 20, 64);
      expect(rect.left <= handle.left && rect.top <= handle.top, isTrue);
      expect(rect.right >= handle.right && rect.bottom >= handle.bottom, isTrue);
    });

    test('dragging keeps a sliver of the widget inside the work area', () {
      final topLeft = FloatingGeometry.clampWhileDragging(
        const Offset(5000, -5000),
        const Size(20, 64),
        area,
      );
      expect(topLeft, const Offset(1920 - 36, 0 - 64 + 36));
    });
  });

  group('snap target', () {
    test('null when the window was dropped away from every edge', () {
      expect(
        FloatingGeometry.snapTarget(
          const Rect.fromLTWH(400, 300, 316, 300),
          area,
          const Offset(500, 400),
        ),
        isNull,
      );
    });

    test('docks to the nearest edge the drop is within reach of', () {
      final left = FloatingGeometry.snapTarget(
        const Rect.fromLTWH(20, 300, 316, 300),
        area,
        const Offset(30, 400),
      );
      expect(left!.edge, FloatingEdge.left);
      expect(left.offset, closeTo(400 / 1040, 1e-9));

      final bottom = FloatingGeometry.snapTarget(
        const Rect.fromLTWH(500, 800, 316, 220),
        area,
        const Offset(700, 990),
      );
      expect(bottom!.edge, FloatingEdge.bottom);
      expect(bottom.offset, closeTo(700 / 1920, 1e-9));
    });

    test('a window flung past the edge still docks, its handle on screen', () {
      final dock = FloatingGeometry.snapTarget(
        const Rect.fromLTWH(2000, -40, 316, 300),
        area,
        const Offset(2200, 10),
      );
      expect(dock!.edge, FloatingEdge.right);
      final handle = FloatingGeometry.dockedHandleRect(dock, area);
      expect(handle.left, 1900);
      expect(handle.top, 0);
    });

    test('the threshold can be tuned', () {
      const bounds = Rect.fromLTWH(25, 300, 316, 300);
      expect(FloatingGeometry.snapTarget(bounds, area, const Offset(30, 400)), isNull);
      expect(
        FloatingGeometry.snapTarget(bounds, area, const Offset(30, 400), threshold: 30)!.edge,
        FloatingEdge.left,
      );
    });
  });
}
