#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <flutter/method_channel.h>
#include <windows.h>
#include <shellapi.h>
#include <memory>

#include "win32_window.h"

class FlutterWindow : public Win32Window {
 public:
  FlutterWindow(const flutter::DartProject& project, bool startup);
  ~FlutterWindow() override;

 protected:
  bool OnCreate() override;
  void OnDestroy() override;
  LRESULT MessageHandler(HWND window, UINT message, WPARAM wparam,
                         LPARAM lparam) noexcept override;

 private:
  NOTIFYICONDATAW TrayIcon();
  bool ShowTray();
  void HideTray();
  void Restore();

  flutter::DartProject project_;
  const bool startup_;
  bool background_ = false;
  bool tray_visible_ = false;
  UINT taskbar_recreated_ = 0;
  std::unique_ptr<flutter::FlutterViewController> flutter_controller_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> runtime_;
};

#endif  // RUNNER_FLUTTER_WINDOW_H_
