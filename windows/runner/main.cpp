#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>
#include <algorithm>
#include <filesystem>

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

  auto instance_lock = std::unique_ptr<void, decltype(&CloseHandle)>(
      CreateMutexW(nullptr, FALSE, L"Local\\NearwireDesktop"), &CloseHandle);
  if (instance_lock && GetLastError() == ERROR_ALREADY_EXISTS) {
    if (HWND existing = FindWindowW(nullptr, L"Nearwire")) {
      PostMessageW(existing, WM_APP + 12, 0, 0);
    }
    CoUninitialize();
    return EXIT_SUCCESS;
  }

  std::wstring module_path(32768, L'\0');
  const DWORD length = GetModuleFileNameW(nullptr, module_path.data(),
                                          static_cast<DWORD>(module_path.size()));
  if (length == 0 || length >= module_path.size()) {
    CoUninitialize();
    return EXIT_FAILURE;
  }
  module_path.resize(length);
  const auto data = std::filesystem::path(module_path).parent_path() / L"data";
  flutter::DartProject project(data.wstring());

  std::vector<std::string> command_line_arguments =
      GetCommandLineArguments();

  const bool startup = std::find(command_line_arguments.begin(),
      command_line_arguments.end(), "--startup") != command_line_arguments.end();
  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project, startup);
  Win32Window::Point origin(10, 10);
  Win32Window::Size size(1060, 780);
  if (!window.Create(L"Nearwire", origin, size)) {
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  ::CoUninitialize();
  return EXIT_SUCCESS;
}
