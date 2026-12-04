#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter/encodable_value.h>
#include <flutter/flutter_view_controller.h>
#include <flutter/method_channel.h>

#include <memory>
#include <string>

#include "win32_window.h"

// A window that hosts a Flutter view, and can go full screen (no title bar,
// no taskbar) on the main screen or on the customer's second screen.
class FlutterWindow : public Win32Window {
 public:
  // Creates a new FlutterWindow hosting a Flutter view running |project|.
  explicit FlutterWindow(const flutter::DartProject& project);
  virtual ~FlutterWindow();

  // target: "primary" (main screen), "secondary" (a screen that is not the main
  // one) or "current" (the screen the window is on). Returns whether the window
  // is full screen afterwards ("secondary" fails when there is only one screen).
  bool SetFullScreen(bool on, const std::string& target);

  // The customer display opens without taking the focus away from the till.
  void SetShowWithoutActivating(bool v) { no_activate_ = v; }

 protected:
  // Win32Window:
  bool OnCreate() override;
  void OnDestroy() override;
  LRESULT MessageHandler(HWND window, UINT const message, WPARAM const wparam,
                         LPARAM const lparam) noexcept override;

 private:
  // Moves and sizes the full-screen window to exactly cover its screen again.
  void Refit();

  // The project to run.
  flutter::DartProject project_;

  // The Flutter instance hosted by this window.
  std::unique_ptr<flutter::FlutterViewController> flutter_controller_;

  // "restopos/window": setFullScreen, screenCount.
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> window_channel_;

  bool no_activate_ = false;
  bool full_screen_ = false;
  std::string full_target_ = "current";
  LONG_PTR saved_style_ = 0;
  WINDOWPLACEMENT saved_placement_{};
};

#endif  // RUNNER_FLUTTER_WINDOW_H_
