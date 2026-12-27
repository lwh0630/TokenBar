import 'dart:ui' show Offset, Rect;

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:token_bar/floating/floating_controller.dart';
import 'package:token_bar/floating/floating_geometry.dart';

class _FakeDriver implements FloatingWindowDriver {
  Rect area = const Rect.fromLTWH(0, 0, 1920, 1040);
  Offset cursor = const Offset(-500, -500);
  final bounds = <Rect>[];
  bool shown = false;
  bool closed = false;

  @override
  Future<void> setBounds(Rect bounds) async {
    this.bounds.add(bounds);
  }

  @override
  Future<Offset> cursorPosition() async => cursor;

  @override
  Future<Rect> workAreaAt(Offset point) async => area;

  @override
  Future<void> show() async {
    shown = true;
  }

  @override
  Future<void> close() async {
    closed = true;
  }
}

void main() {
  const rightHandle = Rect.fromLTWH(1900, 488, 20, 64);

  FloatingController create(
    _FakeDriver driver, {
    FloatingPlace? place,
    double panelHeight = 240,
    void Function(String place)? onPlaceChanged,
  }) => FloatingController(
    driver: driver,
    place: place,
    initialPanelHeight: panelHeight,
    onPlaceChanged: onPlaceChanged,
  );

  /// Press at [start], move the cursor to [end] (one drag update).
  void dragTo(FakeAsync async, FloatingController c, _FakeDriver driver, Offset start, Offset end) {
    driver.cursor = start;
    c.dragStart();
    async.flushMicrotasks();
    driver.cursor = end;
    c.dragUpdate();
    async.flushMicrotasks();
  }

  /// Let the poll tick run, then the hover delay, then a tick to apply.
  void hoverExpand(FakeAsync async, FloatingController c, _FakeDriver driver) {
    async.elapse(const Duration(milliseconds: 130));
    async.elapse(const Duration(milliseconds: 250));
    async.elapse(const Duration(milliseconds: 130));
  }

  test('start docks the handle on the right edge and shows the window', () {
    fakeAsync((async) {
      final driver = _FakeDriver();
      final c = create(driver);
      c.start();
      async.flushMicrotasks();
      expect(driver.shown, isTrue);
      expect(c.expanded, isFalse);
      expect(c.bounds, rightHandle);
      expect(driver.bounds.last, rightHandle);
      expect(c.dockedEdge, FloatingEdge.right);
      c.dispose();
    });
  });

  test('a saved place is restored (free positions clamped to the screen)', () {
    fakeAsync((async) {
      final driver = _FakeDriver();
      final c = create(driver, place: const FloatingFree(Offset(5000, -50)));
      c.start();
      async.flushMicrotasks();
      expect(c.bounds, const Rect.fromLTWH(1900, 0, 20, 64));
      expect(c.place, const FloatingFree(Offset(1900, 0)));
      c.dispose();
    });
  });

  test('hovering the handle expands the panel, leaving collapses it', () {
    fakeAsync((async) {
      final driver = _FakeDriver();
      final c = create(driver);
      c.start();
      async.flushMicrotasks();

      driver.cursor = const Offset(1910, 520); // on the handle
      async.elapse(const Duration(milliseconds: 130));
      expect(c.expanded, isFalse, reason: 'hover delay has not passed yet');
      async.elapse(const Duration(milliseconds: 200));
      expect(c.expanded, isFalse, reason: 'hover delay has not passed yet');
      async.elapse(const Duration(milliseconds: 140));
      expect(c.expanded, isTrue);
      expect(c.bounds, const Rect.fromLTWH(1604, 400, 316, 240));
      expect(driver.bounds.last, c.bounds);

      // The cursor is still on the panel: it stays open.
      async.elapse(const Duration(seconds: 1));
      expect(c.expanded, isTrue);

      driver.cursor = const Offset(100, 100); // away from the panel
      async.elapse(const Duration(milliseconds: 130));
      expect(c.expanded, isTrue, reason: 'leave delay has not passed yet');
      async.elapse(const Duration(milliseconds: 200));
      expect(c.expanded, isFalse);
      expect(c.bounds, rightHandle);
      expect(driver.bounds.last, rightHandle);
      c.dispose();
    });
  });

  test('the expanded panel follows the content height', () {
    fakeAsync((async) {
      final driver = _FakeDriver();
      final c = create(driver);
      c.start();
      async.flushMicrotasks();
      driver.cursor = const Offset(1910, 520);
      hoverExpand(async, c, driver);
      expect(c.expanded, isTrue);

      c.setPanelHeight(320);
      expect(c.bounds, const Rect.fromLTWH(1604, 360, 316, 320));
      c.setPanelHeight(9999); // clamped to the maximum
      expect(c.bounds, const Rect.fromLTWH(1604, 240, 316, 560));
      c.setPanelHeight(10); // clamped to the minimum
      expect(c.bounds!.height, FloatingGeometry.minPanelHeight);
      c.dispose();
    });
  });

  test('a handle docked to the top edge is horizontal and opens downward', () {
    fakeAsync((async) {
      final driver = _FakeDriver();
      final c = create(driver, place: const FloatingDock(FloatingEdge.top, 0.5));
      c.start();
      async.flushMicrotasks();
      expect(c.vertical, isFalse);
      expect(c.bounds, const Rect.fromLTWH(928, 0, 64, 20));

      driver.cursor = const Offset(960, 10);
      hoverExpand(async, c, driver);
      expect(c.expanded, isTrue);
      expect(c.bounds, const Rect.fromLTWH(802, 0, 316, 240));
      c.dispose();
    });
  });

  test('drag moves the window; dropping away from the edges leaves it free', () {
    fakeAsync((async) {
      final places = <String>[];
      final driver = _FakeDriver();
      final c = create(driver, onPlaceChanged: places.add);
      c.start();
      async.flushMicrotasks();

      dragTo(async, c, driver, const Offset(1910, 520), const Offset(710, 420));
      expect(c.dragging, isTrue);
      expect(c.bounds, const Rect.fromLTWH(700, 388, 20, 64));
      expect(driver.bounds.last, c.bounds);

      c.dragEnd();
      async.flushMicrotasks();
      expect(c.dragging, isFalse);
      expect(c.place, const FloatingFree(Offset(700, 388)));
      expect(c.bounds, const Rect.fromLTWH(700, 388, 20, 64));
      expect(places, ['free@700,388']);
      c.dispose();
    });
  });

  test('dropping near an edge docks the handle and collapses it', () {
    fakeAsync((async) {
      final places = <String>[];
      final driver = _FakeDriver();
      final c = create(
        driver,
        place: const FloatingFree(Offset(700, 388)),
        onPlaceChanged: places.add,
      );
      c.start();
      async.flushMicrotasks();

      // The cursor moved 684px left: that puts the handle 16px from the edge,
      // the closest the drag clamp lets the kept-visible sliver (36px) go.
      dragTo(async, c, driver, const Offset(710, 420), const Offset(26, 620));
      expect(c.bounds!.topLeft, const Offset(16, 588));
      driver.cursor = const Offset(8, 600);
      c.dragEnd();
      async.flushMicrotasks();

      final dock = c.place as FloatingDock;
      expect(dock.edge, FloatingEdge.left);
      expect(dock.offset, closeTo(600 / 1040, 1e-3));
      expect(c.expanded, isFalse);
      expect(c.bounds, const Rect.fromLTWH(0, 568, 20, 64));
      expect(places.single, startsWith('left@'));
      c.dispose();
    });
  });

  test('after docking, the panel waits for the pointer to leave before reopening', () {
    fakeAsync((async) {
      final driver = _FakeDriver();
      final c = create(driver);
      c.start();
      async.flushMicrotasks();

      // From the right edge to just inside the left edge: handle at (16, 568).
      dragTo(async, c, driver, const Offset(1910, 520), const Offset(30, 600));
      driver.cursor = const Offset(8, 600); // inside the docked handle
      c.dragEnd();
      async.flushMicrotasks();
      expect((c.place as FloatingDock).edge, FloatingEdge.left);
      expect(c.bounds, const Rect.fromLTWH(0, 568, 20, 64));

      // Cursor still on the handle: must stay collapsed.
      async.elapse(const Duration(milliseconds: 600));
      expect(c.expanded, isFalse);

      // Leave, then come back: now hover opens the panel.
      driver.cursor = const Offset(300, 300);
      async.elapse(const Duration(milliseconds: 130));
      driver.cursor = const Offset(8, 600);
      hoverExpand(async, c, driver);
      expect(c.expanded, isTrue);
      expect(c.bounds!.left, 0);
      expect(c.bounds!.width, 316);
      c.dispose();
    });
  });

  test('dragging the expanded panel to an edge docks and collapses it', () {
    fakeAsync((async) {
      final driver = _FakeDriver();
      final c = create(driver);
      c.start();
      async.flushMicrotasks();
      driver.cursor = const Offset(1910, 520);
      hoverExpand(async, c, driver);
      expect(c.expanded, isTrue);

      // Panel bottom runs past the work area and is clamped.
      dragTo(async, c, driver, const Offset(1810, 520), const Offset(1710, 1020));
      expect(c.bounds, const Rect.fromLTWH(1504, 900, 316, 240));
      driver.cursor = const Offset(1600, 1000);
      c.dragEnd();
      async.flushMicrotasks();
      final dock = c.place as FloatingDock;
      expect(dock.edge, FloatingEdge.bottom);
      expect(c.expanded, isFalse);
      expect(c.bounds, FloatingGeometry.dockedHandleRect(dock, driver.area));
      expect(c.bounds!.height, 20);
      c.dispose();
    });
  });

  test('an expanded panel dropped mid-screen stays open there; collapsing leaves the handle in its corner', () {
    fakeAsync((async) {
      final driver = _FakeDriver();
      final c = create(driver);
      c.start();
      async.flushMicrotasks();
      driver.cursor = const Offset(1910, 520);
      hoverExpand(async, c, driver);

      // Panel top-left moves to (804, 200).
      dragTo(async, c, driver, const Offset(1810, 520), const Offset(1010, 320));
      driver.cursor = const Offset(900, 300);
      c.dragEnd();
      async.flushMicrotasks();
      expect(c.expanded, isTrue);
      expect(c.place, const FloatingFree(Offset(804, 200)));
      expect(c.bounds, const Rect.fromLTWH(804, 200, 316, 240));

      // Leaving collapses the panel into a handle at the panel's top-left corner.
      driver.cursor = const Offset(100, 900);
      async.elapse(const Duration(milliseconds: 130));
      async.elapse(const Duration(milliseconds: 200));
      expect(c.expanded, isFalse);
      expect(c.bounds, const Rect.fromLTWH(804, 200, 20, 64));

      // Hovering that handle expands from the same corner.
      driver.cursor = const Offset(814, 230);
      hoverExpand(async, c, driver);
      expect(c.expanded, isTrue);
      expect(c.bounds, const Rect.fromLTWH(804, 200, 316, 240));
      c.dispose();
    });
  });

  test('dragging keeps part of the widget inside the work area', () {
    fakeAsync((async) {
      final driver = _FakeDriver();
      final c = create(driver);
      c.start();
      async.flushMicrotasks();
      dragTo(async, c, driver, const Offset(1910, 520), const Offset(6910, -4480));
      expect(c.bounds!.left, 1920 - FloatingGeometry.keepVisible);
      expect(c.bounds!.bottom, FloatingGeometry.keepVisible);
      c.dispose();
    });
  });

  test('holding the handle does not expand it; releasing and hovering does', () {
    fakeAsync((async) {
      final driver = _FakeDriver();
      final c = create(driver);
      c.start();
      async.flushMicrotasks();

      driver.cursor = const Offset(1910, 520); // on the handle
      c.pointerDown();
      async.elapse(const Duration(milliseconds: 800));
      expect(c.expanded, isFalse, reason: 'a held handle must not turn into the panel');

      c.pointerUp();
      hoverExpand(async, c, driver);
      expect(c.expanded, isTrue);
      c.dispose();
    });
  });

  test('dispose stops the hover polling', () {
    fakeAsync((async) {
      final driver = _FakeDriver();
      final c = create(driver);
      c.start();
      async.flushMicrotasks();
      c.dispose();
      driver.cursor = const Offset(1910, 520);
      async.elapse(const Duration(seconds: 1));
      expect(c.expanded, isFalse);
    });
  });
}
