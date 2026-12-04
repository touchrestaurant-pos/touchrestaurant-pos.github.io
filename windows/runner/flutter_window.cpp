#include "flutter_window.h"

#include <flutter/standard_method_codec.h>

#include <optional>

#include "flutter/generated_plugin_registrant.h"

namespace {

struct ScreenSearch {
  RECT other{};
  bool found = false;
  int count = 0;
};

BOOL CALLBACK VisitScreen(HMONITOR monitor, HDC, LPRECT, LPARAM data) {
  auto* search = reinterpret_cast<ScreenSearch*>(data);
  MONITORINFO info{};
  info.cbSize = sizeof(info);
  if (!GetMonitorInfo(monitor, &info)) return TRUE;
  search->count++;
  if (!(info.dwFlags & MONITORINFOF_PRIMARY) && !search->found) {
    search->other = info.rcMonitor;
    search->found = true;
  }
  return TRUE;
}

ScreenSearch FindScreens() {
  ScreenSearch search;
  ::EnumDisplayMonitors(nullptr, nullptr, VisitScreen,
                        reinterpret_cast<LPARAM>(&search));
  return search;
}

// The whole area of the screen to cover (including where the taskbar is).
bool ScreenRect(const std::string& target, HWND hwnd, RECT* out) {
  if (target == "secondary") {
    ScreenSearch search = FindScreens();
    if (!search.found) return false;
    *out = search.other;
    return true;
  }
  HMONITOR monitor = target == "primary"
                         ? ::MonitorFromPoint(POINT{0, 0}, MONITOR_DEFAULTTOPRIMARY)
                         : ::MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST);
  MONITORINFO info{};
  info.cbSize = sizeof(info);
  if (!::GetMonitorInfo(monitor, &info)) return false;
  *out = info.rcMonitor;
  return true;
}

}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {
  saved_placement_.length = sizeof(WINDOWPLACEMENT);
}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::SetFullScreen(bool on, const std::string& target) {
  HWND hwnd = GetHandle();
  if (!hwnd) return false;
  if (on) {
    RECT rect;
    if (!ScreenRect(target, hwnd, &rect)) return full_screen_;
    if (!full_screen_) {
      saved_style_ = ::GetWindowLongPtr(hwnd, GWL_STYLE);
      saved_placement_.length = sizeof(WINDOWPLACEMENT);
      ::GetWindowPlacement(hwnd, &saved_placement_);
    }
    // Keep WS_VISIBLE as it was, so a window that is not shown yet does not flash.
    LONG_PTR style = (saved_style_ & ~WS_OVERLAPPEDWINDOW) | WS_POPUP;
    ::SetWindowLongPtr(hwnd, GWL_STYLE, style);
    UINT flags = SWP_FRAMECHANGED | SWP_NOOWNERZORDER;
    if (target == "secondary") flags |= SWP_NOACTIVATE;
    ::SetWindowPos(hwnd, HWND_TOP, rect.left, rect.top, rect.right - rect.left,
                   rect.bottom - rect.top, flags);
    full_screen_ = true;
    full_target_ = target == "primary" || target == "secondary" ? target : "current";
  } else if (full_screen_) {
    LONG_PTR style = saved_style_;
    if (!(style & WS_CAPTION)) {
      style = (style & WS_VISIBLE) | WS_OVERLAPPEDWINDOW;
    }
    style |= (::GetWindowLongPtr(hwnd, GWL_STYLE) & WS_VISIBLE);
    ::SetWindowLongPtr(hwnd, GWL_STYLE, style);
    ::SetWindowPlacement(hwnd, &saved_placement_);
    ::SetWindowPos(hwnd, nullptr, 0, 0, 0, 0,
                   SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOOWNERZORDER |
                       SWP_FRAMECHANGED);
    full_screen_ = false;
  }
  return full_screen_;
}

void FlutterWindow::Refit() {
  if (!full_screen_) return;
  HWND hwnd = GetHandle();
  if (full_target_ == "secondary" && !FindScreens().found) {
    // The customer's screen was unplugged: never cover the till's screen.
    SetFullScreen(false, "current");
    return;
  }
  RECT rect;
  if (!ScreenRect(full_target_ == "secondary" ? "secondary" : "current", hwnd, &rect)) return;
  ::SetWindowPos(hwnd, nullptr, rect.left, rect.top, rect.right - rect.left,
                 rect.bottom - rect.top,
                 SWP_NOZORDER | SWP_NOOWNERZORDER | SWP_NOACTIVATE);
}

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

  window_channel_ = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      flutter_controller_->engine()->messenger(), "restopos/window",
      &flutter::StandardMethodCodec::GetInstance());
  window_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
        if (call.method_name() == "setFullScreen") {
          bool on = false;
          std::string target = "current";
          if (const auto* args = std::get_if<flutter::EncodableMap>(call.arguments())) {
            auto it = args->find(flutter::EncodableValue("on"));
            if (it != args->end()) {
              if (const auto* b = std::get_if<bool>(&it->second)) on = *b;
            }
            auto t = args->find(flutter::EncodableValue("target"));
            if (t != args->end()) {
              if (const auto* s = std::get_if<std::string>(&t->second)) target = *s;
            }
          }
          result->Success(flutter::EncodableValue(SetFullScreen(on, target)));
        } else if (call.method_name() == "screenCount") {
          result->Success(flutter::EncodableValue(FindScreens().count));
        } else {
          result->NotImplemented();
        }
      });

  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    if (no_activate_) {
      ::ShowWindow(GetHandle(), SW_SHOWNOACTIVATE);
    } else {
      this->Show();
    }
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  window_channel_ = nullptr;
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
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

  LRESULT handled = Win32Window::MessageHandler(hwnd, message, wparam, lparam);
  // A screen changed size or scaling, or the window moved to a screen with
  // different scaling: cover the whole screen again.
  if (full_screen_ && (message == WM_DPICHANGED || message == WM_DISPLAYCHANGE)) {
    Refit();
  }
  return handled;
}
