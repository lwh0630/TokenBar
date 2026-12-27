#include "flutter_window.h"

#include <flutter/method_result_functions.h>
#include <flutter/standard_method_codec.h>

#include <dwmapi.h>
#include <winhttp.h>

#include <algorithm>
#include <cmath>
#include <memory>
#include <optional>
#include <vector>

#include "flutter/generated_plugin_registrant.h"
#include "utils.h"

namespace {

// Read the interactive user's manual proxy. WinHTTP owns the returned strings
// until the caller frees them with GlobalFree.
flutter::EncodableValue SystemProxySettings() {
  WINHTTP_CURRENT_USER_IE_PROXY_CONFIG config = {};
  if (!::WinHttpGetIEProxyConfigForCurrentUser(&config)) {
    return flutter::EncodableValue();
  }
  const std::string proxy = Utf8FromUtf16(config.lpszProxy);
  const std::string bypass = Utf8FromUtf16(config.lpszProxyBypass);
  ::GlobalFree(config.lpszProxy);
  ::GlobalFree(config.lpszProxyBypass);
  ::GlobalFree(config.lpszAutoConfigUrl);
  return flutter::EncodableValue(flutter::EncodableMap{
      {flutter::EncodableValue("proxy"), flutter::EncodableValue(proxy)},
      {flutter::EncodableValue("bypass"), flutter::EncodableValue(bypass)},
  });
}

}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project, bool floating_widget)
    : project_(project),
      floating_widget_(floating_widget),
      activate_message_(::RegisterWindowMessageW(L"TokenBar.ActivateInstance")) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  if (floating_widget_) {
    SetUpFloatingWindow(GetHandle());
  }
  instance_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "tokenbar/instance",
          &flutter::StandardMethodCodec::GetInstance());
  window_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "tokenbar/window",
          &flutter::StandardMethodCodec::GetInstance());
  window_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
        if (call.method_name() != "setRoundedCorners") {
          result->NotImplemented();
          return;
        }
        const auto* round = call.arguments() ? std::get_if<bool>(call.arguments()) : nullptr;
        HWND hwnd = GetHandle();
        if (!round || !hwnd) {
          result->Success(flutter::EncodableValue(false));
          return;
        }
        // Windows 11 only (DWMWA_WINDOW_CORNER_PREFERENCE = 33): a frameless
        // popup is square unless it opts in. Older Windows rejects the
        // attribute; the reply tells Dart whether the corners really are round
        // so it only draws a rounded outline when the window is clipped to match.
        const DWORD preference = *round ? 2 /* DWMWCP_ROUND */ : 0 /* DWMWCP_DEFAULT */;
        const HRESULT hr = ::DwmSetWindowAttribute(hwnd, 33, &preference, sizeof(preference));
        result->Success(flutter::EncodableValue(SUCCEEDED(hr) && *round));
      });
  proxy_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "dev.tokenbar.app/system_proxy",
          &flutter::StandardMethodCodec::GetInstance());
  proxy_channel_->SetMethodCallHandler(
      [](const flutter::MethodCall<flutter::EncodableValue>& call,
         std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
        if (call.method_name() == "get") {
          result->Success(SystemProxySettings());
        } else {
          result->NotImplemented();
        }
      });
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    // The floating widget shows itself (without activation) once it has placed
    // its window at the screen edge.
    if (!floating_widget_) {
      this->Show();
    }
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

// The desktop floating widget runs as its own process (token_bar.exe
// --floating-widget). That process is a normal single-engine TokenBar with one
// difference: its window is a borderless popup that can never be activated, so
// hovering the widget never takes keyboard focus away from the app the user is
// working in. The widget's Dart code moves, shows and closes the window
// through the channel registered here; every call is activation-free.
void FlutterWindow::SetUpFloatingWindow(HWND hwnd) {
  if (hwnd == nullptr) {
    return;
  }
  // The runner creates a regular overlapped window. Its caption and thick frame
  // put a floor of about 50 px on the window size, and the collapsed handle is
  // only 20 logical px thick; they also add resize borders. Turn it into a
  // plain borderless popup instead.
  LONG_PTR style = ::GetWindowLongPtr(hwnd, GWL_STYLE);
  style &= ~static_cast<LONG_PTR>(WS_CAPTION | WS_THICKFRAME | WS_MINIMIZEBOX |
                                  WS_MAXIMIZEBOX | WS_SYSMENU | WS_BORDER | WS_DLGFRAME);
  style |= WS_POPUP | WS_CLIPSIBLINGS;
  ::SetWindowLongPtr(hwnd, GWL_STYLE, style);
  // Tool window: no taskbar button, no Alt+Tab entry. WS_EX_NOACTIVATE: the
  // window never becomes the foreground window.
  LONG_PTR ex_style = ::GetWindowLongPtr(hwnd, GWL_EXSTYLE);
  ex_style = (ex_style & ~static_cast<LONG_PTR>(WS_EX_APPWINDOW)) | WS_EX_TOOLWINDOW |
             WS_EX_NOACTIVATE;
  ::SetWindowLongPtr(hwnd, GWL_EXSTYLE, ex_style);
  ::SetWindowPos(hwnd, nullptr, 0, 0, 0, 0,
                 SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE | SWP_FRAMECHANGED);
  // Windows 11: round the corners like the tray panel
  // (DWMWA_WINDOW_CORNER_PREFERENCE = 33, DWMWCP_ROUND = 2).
  const DWORD preference = 2;
  ::DwmSetWindowAttribute(hwnd, 33, &preference, sizeof(preference));

  auto channel = std::make_shared<flutter::MethodChannel<flutter::EncodableValue>>(
      flutter_controller_->engine()->messenger(), "tokenbar/floating_window",
      &flutter::StandardMethodCodec::GetInstance());
  channel->SetMethodCallHandler(
      [hwnd](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
        if (hwnd == nullptr || !::IsWindow(hwnd)) {
          result->Error("NO_WINDOW", "floating window is gone");
          return;
        }
        const std::string& method = call.method_name();
        if (method == "show") {
          ::ShowWindow(hwnd, SW_SHOWNOACTIVATE);
          result->Success(flutter::EncodableValue(true));
        } else if (method == "hide") {
          ::ShowWindow(hwnd, SW_HIDE);
          result->Success(flutter::EncodableValue(true));
        } else if (method == "close") {
          ::PostMessage(hwnd, WM_CLOSE, 0, 0);
          result->Success(flutter::EncodableValue(true));
        } else if (method == "alwaysOnTop") {
          ::SetWindowPos(hwnd, HWND_TOPMOST, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
          result->Success(flutter::EncodableValue(true));
        } else if (method == "setBounds") {
          // Logical (device-independent) desktop coordinates -> physical pixels
          // for the monitor the window is on.
          const auto* args =
              call.arguments() ? std::get_if<flutter::EncodableMap>(call.arguments()) : nullptr;
          auto number = [args](const char* key) -> double {
            if (args == nullptr) return 0;
            auto it = args->find(flutter::EncodableValue(key));
            if (it == args->end()) return 0;
            if (const auto* d = std::get_if<double>(&it->second)) return *d;
            if (const auto* i = std::get_if<int32_t>(&it->second)) return static_cast<double>(*i);
            if (const auto* l = std::get_if<int64_t>(&it->second)) return static_cast<double>(*l);
            return 0;
          };
          const UINT dpi = ::GetDpiForWindow(hwnd);
          const double scale = dpi == 0 ? 1.0 : static_cast<double>(dpi) / 96.0;
          const int x = static_cast<int>(std::lround(number("x") * scale));
          const int y = static_cast<int>(std::lround(number("y") * scale));
          const int w = std::max(1, static_cast<int>(std::lround(number("w") * scale)));
          const int h = std::max(1, static_cast<int>(std::lround(number("h") * scale)));
          ::SetWindowPos(hwnd, nullptr, x, y, w, h, SWP_NOZORDER | SWP_NOACTIVATE);
          result->Success(flutter::EncodableValue(true));
        } else {
          result->NotImplemented();
        }
      });
  // Keep the channel alive for the lifetime of the window.
  static std::vector<std::shared_ptr<flutter::MethodChannel<flutter::EncodableValue>>> channels;
  channels.push_back(std::move(channel));
}

void FlutterWindow::HandleActivateRequest() {
  HWND hwnd = GetHandle();
  if (!hwnd) {
    return;
  }
  // Preferred: let Dart restore the window, so tray-panel mode is left properly.
  // If Dart is not listening yet (still starting up), fall back to a plain
  // native restore.
  auto fallback = [hwnd]() {
    if (::IsIconic(hwnd)) {
      ::ShowWindow(hwnd, SW_RESTORE);
    } else {
      ::ShowWindow(hwnd, SW_SHOW);
    }
    ::SetForegroundWindow(hwnd);
  };
  if (!instance_channel_) {
    fallback();
    return;
  }
  instance_channel_->InvokeMethod(
      "activate", nullptr,
      std::make_unique<flutter::MethodResultFunctions<flutter::EncodableValue>>(
          nullptr, nullptr, fallback));
}

void FlutterWindow::OnDestroy() {
  instance_channel_ = nullptr;
  window_channel_ = nullptr;
  proxy_channel_ = nullptr;
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  if (message == activate_message_) {
    HandleActivateRequest();
    return 0;
  }

  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
