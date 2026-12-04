#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>

#include "flutter_window.h"
#include "utils.h"



int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  flutter::DartProject project(L"data");

  std::vector<std::string> command_line_arguments =
      GetCommandLineArguments();

  // The customer display is this same program started with --customer-display.
  bool customer_display = false;
  for (const auto& arg : command_line_arguments) {
    if (arg == "--customer-display") customer_display = true;
  }

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project);
  // The customer display must never take the focus (and the keyboard) away from the till.
  if (customer_display) window.SetShowWithoutActivating(true);
  Win32Window::Point origin(10, 10);
  Win32Window::Size size(customer_display ? 1024 : 1280, customer_display ? 640 : 720);
  if (!window.Create(customer_display ? L"Customer display" : L"restaurant_pos",
                     origin, size)) {
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);

  if (customer_display) {
    // Fill the second screen without a title bar. With only one screen the
    // customer window stays an ordinary small window.
    window.SetFullScreen(true, "secondary");
  }

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  ::CoUninitialize();
  return EXIT_SUCCESS;
}
