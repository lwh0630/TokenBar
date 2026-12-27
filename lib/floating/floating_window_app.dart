import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show MethodChannel;
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:screen_retriever/screen_retriever.dart';

import '../app/theme.dart';
import '../l10n/app_locale.dart';
import '../l10n/app_localizations.dart';
import '../state/settings.dart' show AppLanguage;
import 'floating_channel.dart';
import 'floating_controller.dart';
import 'floating_geometry.dart';
import 'floating_state.dart';
import 'floating_view.dart';

/// Entry point of the floating widget process (`token_bar.exe --floating-widget`
/// plus the port flag, see [floatingPortFlag]): runs nothing but the widget.
///
/// See [FloatingWindowRuntime] for the protocol with the TokenBar process.
Future<void> runFloatingWindow(List<String> args) async {
  final runtime = FloatingWindowRuntime(port: _portFromArgs(args));
  await runtime.prepare();
  runApp(runtime.app);
  await WidgetsBinding.instance.endOfFrame;
  await runtime.start();
}

int? _portFromArgs(List<String> args) {
  for (final a in args) {
    if (a.startsWith(floatingPortFlag)) {
      return int.tryParse(a.substring(floatingPortFlag.length));
    }
  }
  return null;
}

/// Ties the floating widget window to the platform and to the TokenBar process.
///
/// The TokenBar process listens on a loopback port; this process connects to
/// it, receives one JSON state per line (see [FloatingPayload.encode]) and
/// writes one action per line back (`refresh`, `openMain`, `hideWidget`,
/// `place:<code>`, `bye`). The line `off` from the other side means the
/// widget was switched off in the settings: the widget closes itself.
class FloatingWindowRuntime {
  FloatingWindowRuntime({required this.port});

  /// Loopback port of the TokenBar process (null: none given, the widget
  /// still shows but has no data and no actions).
  final int? port;

  final ValueNotifier<FloatingPayload?> payload = ValueNotifier(null);
  final ValueNotifier<DateTime> clock = ValueNotifier(DateTime.now());
  final _window = FloatingNativeWindow();

  Socket? _socket;
  String? _lastState;
  FloatingController? _controller;
  Timer? _clockTimer;
  bool _closing = false;

  Widget get app => ValueListenableBuilder<FloatingPayload?>(
    valueListenable: payload,
    builder: (context, p, _) => MaterialApp(
      title: 'TokenBar',
      debugShowCheckedModeBanner: false,
      scrollBehavior: const GlassScrollBehavior(),
      theme: AppTheme.light(),
      darkTheme: AppTheme.dark(),
      themeMode: p?.themeMode ?? ThemeMode.system,
      locale: resolveAppLocale(
        p?.language ?? AppLanguage.system,
        WidgetsBinding.instance.platformDispatcher.locales,
      ),
      supportedLocales: AppLocalizations.supportedLocales,
      localizationsDelegates: [AppLocalizations.delegate, ...GlobalMaterialLocalizations.delegates],
      home: ValueListenableBuilder<DateTime>(
        valueListenable: clock,
        builder: (context, now, _) {
          final controller = _controller;
          if (controller == null) return const SizedBox.shrink();
          return FloatingView(
            controller: controller,
            payload: p,
            now: now,
            onRefresh: () => _send('refresh'),
            onOpenMain: () => _send('openMain'),
            onHide: () => _send('hideWidget'),
          );
        },
      ),
    ),
  );

  /// Connects to the TokenBar process and reads the initial state. The window
  /// stays hidden until [start].
  Future<void> prepare() async {
    await _window.alwaysOnTop();
    final initial = await _connect() ?? const FloatingPayload(snapshots: []);
    payload.value = initial;
    _controller = FloatingController(
      driver: _FloatingDriver(_window),
      place: parseFloatingPlace(initial.place),
      initialPanelHeight: FloatingPanelMetrics.heightFor(initial.snapshots),
      onPlaceChanged: (code) => _send('place', code),
    );
  }

  /// Places the widget at its resting spot and shows it.
  Future<void> start() async {
    _clockTimer = Timer.periodic(const Duration(seconds: 20), (_) => clock.value = DateTime.now());
    await _controller?.start();
  }

  /// Opens the loopback connection and waits for the first state line.
  Future<FloatingPayload?> _connect() async {
    final port = this.port;
    if (port == null) return null;
    for (var attempt = 0; attempt < 30; attempt++) {
      try {
        final socket = await Socket.connect(InternetAddress.loopbackIPv4, port);
        _attach(socket);
        final first = await _firstState.future.timeout(const Duration(seconds: 3));
        final decoded = FloatingPayload.tryDecode(first);
        if (decoded != null) {
          _lastState = first;
          return decoded;
        }
      } catch (_) {
        // TokenBar is still starting its listener; retry.
      }
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
    return null;
  }

  final _firstState = Completer<String>();
  String _lineBuffer = '';

  void _attach(Socket socket) {
    _socket = socket;
    socket.listen(
      _onData,
      onDone: _onSocketClosed,
      onError: (Object _) => _onSocketClosed(),
      cancelOnError: true,
    );
  }

  void _onData(List<int> bytes) {
    _lineBuffer += utf8.decode(bytes, allowMalformed: true);
    while (true) {
      final nl = _lineBuffer.indexOf('\n');
      if (nl < 0) break;
      final line = _lineBuffer.substring(0, nl).trim();
      _lineBuffer = _lineBuffer.substring(nl + 1);
      if (line.isEmpty) continue;
      _onLine(line);
    }
  }

  void _onLine(String line) {
    if (!_firstState.isCompleted) _firstState.complete(line);
    if (_closing) return;
    if (line == 'off') {
      // Switched off in the main window's settings: close ourselves.
      unawaited(_close());
      return;
    }
    if (line == _lastState) return;
    final next = FloatingPayload.tryDecode(line);
    if (next == null) return;
    _lastState = line;
    payload.value = next;
    _controller?.setPanelHeight(FloatingPanelMetrics.heightFor(next.snapshots));
    clock.value = DateTime.now();
  }

  void _onSocketClosed() {
    // The TokenBar process is gone (quit or restarted): so is the widget.
    if (!_closing) unawaited(_close());
  }

  void _send(String method, [Object? arguments]) {
    final socket = _socket;
    if (socket == null || _closing) return;
    try {
      socket.writeln(arguments == null ? method : '$method:$arguments');
    } catch (e) {
      debugPrint('floating $method failed: $e');
    }
  }

  Future<void> _close() async {
    if (_closing) return;
    _closing = true;
    _clockTimer?.cancel();
    _controller?.dispose();
    try {
      _socket?.writeln('bye');
      await _socket?.flush();
      _socket?.destroy();
    } catch (_) {
      // Nothing to tell the other side any more.
    }
    try {
      await _window.close();
    } catch (e) {
      debugPrint('floating close failed: $e');
      exit(0);
    }
  }
}

/// The native window channel of the floating widget process (windows/runner).
/// Every operation is activation-free: the widget never takes keyboard focus.
class FloatingNativeWindow {
  static const _channel = MethodChannel(floatingNativeChannel);

  Future<void> alwaysOnTop() => _channel.invokeMethod<void>('alwaysOnTop');

  /// [bounds] in logical desktop coordinates.
  Future<void> setBounds(Rect bounds) => _channel.invokeMethod<void>('setBounds', {
    'x': bounds.left,
    'y': bounds.top,
    'w': bounds.width,
    'h': bounds.height,
  });

  Future<void> show() => _channel.invokeMethod<void>('show');

  Future<void> close() => _channel.invokeMethod<void>('close');
}

/// [FloatingWindowDriver] on top of the native window channel and screen_retriever.
class _FloatingDriver implements FloatingWindowDriver {
  _FloatingDriver(this._window);

  final FloatingNativeWindow _window;
  static const _fallbackArea = Rect.fromLTWH(0, 0, 1920, 1040);

  @override
  Future<void> setBounds(Rect bounds) => _window.setBounds(bounds);

  @override
  Future<Offset> cursorPosition() => screenRetriever.getCursorScreenPoint();

  @override
  Future<Rect> workAreaAt(Offset point) async {
    try {
      final displays = await screenRetriever.getAllDisplays();
      if (displays.isEmpty) return _fallbackArea;
      Rect? best;
      var bestDistance = double.infinity;
      for (final d in displays) {
        final area = (d.visiblePosition ?? Offset.zero) & (d.visibleSize ?? d.size);
        final dx = point.dx < area.left
            ? area.left - point.dx
            : (point.dx > area.right ? point.dx - area.right : 0.0);
        final dy = point.dy < area.top
            ? area.top - point.dy
            : (point.dy > area.bottom ? point.dy - area.bottom : 0.0);
        final distance = dx * dx + dy * dy;
        if (distance < bestDistance) {
          bestDistance = distance;
          best = area;
        }
        if (distance == 0) break;
      }
      return best ?? _fallbackArea;
    } catch (e) {
      debugPrint('floating displays failed: $e');
      return _fallbackArea;
    }
  }

  @override
  Future<void> show() => _window.show();

  @override
  Future<void> close() => _window.close();
}
