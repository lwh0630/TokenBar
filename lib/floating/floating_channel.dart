/// Names shared by the TokenBar process and its floating widget process.
///
/// The desktop floating widget is the same executable started with
/// [floatingWidgetFlag]: a separate process with its own single Flutter engine
/// (a second engine inside one process proved unstable on Windows). The widget
/// process connects back to the main process over a loopback socket whose port
/// is passed as `[floatingPortFlag]<port>`, receives its state there and sends
/// user actions (refresh, open, hide, dock position) the same way.
library;

/// Command-line flag that starts the process as the floating widget.
const floatingWidgetFlag = '--floating-widget';

/// Command-line prefix of the loopback port the widget connects to.
const floatingPortFlag = '--floating-port=';

/// Native channel of the floating widget process (windows/runner): shows and
/// moves its window without ever activating it.
const floatingNativeChannel = 'tokenbar/floating_window';
