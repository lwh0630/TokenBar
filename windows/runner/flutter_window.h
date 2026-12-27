#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter/encodable_value.h>
#include <flutter/flutter_view_controller.h>
#include <flutter/method_channel.h>

#include <memory>

#include "win32_window.h"

// A window that does nothing but host a Flutter view.
class FlutterWindow : public Win32Window {
 public:
  // Creates a new FlutterWindow hosting a Flutter view running |project|.
  // |floating_widget| is the desktop floating widget process (token_bar.exe
  // --floating-widget): a borderless, never-activated popup window.
  explicit FlutterWindow(const flutter::DartProject& project, bool floating_widget = false);
  virtual ~FlutterWindow();

 protected:
  // Win32Window:
  bool OnCreate() override;
  void OnDestroy() override;
  LRESULT MessageHandler(HWND window, UINT const message, WPARAM const wparam,
                         LPARAM const lparam) noexcept override;

 private:
  // A second launch asked this (already running) instance to come forward.
  void HandleActivateRequest();

  // Makes this window the desktop floating widget: borderless popup that never
  // takes focus, plus the native window channel the widget engine drives it by.
  void SetUpFloatingWindow(HWND hwnd);

  // The project to run.
  flutter::DartProject project_;

  // This process runs only the desktop floating widget.
  bool floating_widget_;

  // The Flutter instance hosted by this window.
  std::unique_ptr<flutter::FlutterViewController> flutter_controller_;

  // Native -> Dart channel used to bring the window forward (the Dart side
  // knows about tray-panel mode and restores the right layout).
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> instance_channel_;

  // Dart -> native channel for window styling the window_manager plugin does
  // not offer (rounded corners of the tray panel).
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> window_channel_;

  // The current user's system proxy for Dart provider requests.
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> proxy_channel_;

  // Registered window message sent by a second launch (see main.cpp).
  UINT activate_message_;
};

#endif  // RUNNER_FLUTTER_WINDOW_H_
