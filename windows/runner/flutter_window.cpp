#include "flutter_window.h"

#include <flutter/standard_method_codec.h>
#include <shellapi.h>
#include <optional>
#include <string>

#include "flutter/generated_plugin_registrant.h"
#include "resource.h"

namespace {
constexpr wchar_t kSettings[] = L"Software\\Nearwire";
constexpr wchar_t kRun[] = L"Software\\Microsoft\\Windows\\CurrentVersion\\Run";
constexpr wchar_t kName[] = L"Nearwire";
constexpr UINT kTrayMessage = WM_APP + 11;
constexpr UINT kShowWindow = WM_APP + 12;

bool BackgroundEnabled() {
  DWORD value = 0;
  DWORD bytes = sizeof(value);
  return RegGetValueW(HKEY_CURRENT_USER, kSettings, L"Background", RRF_RT_REG_DWORD,
                      nullptr, &value, &bytes) == ERROR_SUCCESS && value == 1;
}

std::wstring StartupCommand() {
  std::wstring path(32768, L'\0');
  DWORD length = GetModuleFileNameW(nullptr, path.data(), static_cast<DWORD>(path.size()));
  if (length == 0 || length >= path.size()) return L"";
  path.resize(length);
  return L"\"" + path + L"\" --startup";
}

bool StartupEnabled() {
  std::wstring value(32768, L'\0');
  DWORD bytes = static_cast<DWORD>(value.size() * sizeof(wchar_t));
  if (RegGetValueW(HKEY_CURRENT_USER, kRun, kName, RRF_RT_REG_SZ, nullptr,
                   value.data(), &bytes) != ERROR_SUCCESS) return false;
  value.resize(wcslen(value.c_str()));
  return value == StartupCommand();
}

LSTATUS SetStartup(bool enabled) {
  if (!enabled) {
    const LSTATUS result = RegDeleteKeyValueW(HKEY_CURRENT_USER, kRun, kName);
    return result == ERROR_FILE_NOT_FOUND ? ERROR_SUCCESS : result;
  }
  const std::wstring command = StartupCommand();
  if (command.empty()) return ERROR_FILE_NOT_FOUND;
  return RegSetKeyValueW(HKEY_CURRENT_USER, kRun, kName, REG_SZ, command.c_str(),
                        static_cast<DWORD>((command.size() + 1) * sizeof(wchar_t)));
}

std::wstring Wide(const std::string& text) {
  if (text.empty()) return L"";
  const int length = static_cast<int>(text.size());
  const int count = MultiByteToWideChar(CP_UTF8, 0, text.data(), length, nullptr, 0);
  if (count <= 0) return L"";
  std::wstring result(count, L'\0');
  MultiByteToWideChar(CP_UTF8, 0, text.data(), length, result.data(), count);
  return result;
}
}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project, bool startup)
    : project_(project), startup_(startup) {}

FlutterWindow::~FlutterWindow() = default;

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) return false;
  RECT frame = GetClientArea();
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  if (!flutter_controller_->engine() || !flutter_controller_->view()) return false;
  RegisterPlugins(flutter_controller_->engine());
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  background_ = BackgroundEnabled();
  taskbar_recreated_ = RegisterWindowMessageW(L"TaskbarCreated");
  if (background_) ShowTray();
  runtime_ = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      flutter_controller_->engine()->messenger(), "nearwire/runtime",
      &flutter::StandardMethodCodec::GetInstance());
  runtime_->SetMethodCallHandler([this](const auto& call, auto result) {
    const auto& method = call.method_name();
    if (method == "background") {
      result->Success(flutter::EncodableValue(background_));
    } else if (method == "startup") {
      result->Success(flutter::EncodableValue(StartupEnabled()));
    } else if (method == "notify") {
      if (const auto* text = std::get_if<std::string>(call.arguments());
          text && tray_visible_ && !IsWindowVisible(GetHandle())) {
        NOTIFYICONDATAW info = TrayIcon();
        info.uFlags = NIF_INFO;
        info.dwInfoFlags = NIIF_INFO;
        wcscpy_s(info.szInfoTitle, kName);
        wcsncpy_s(info.szInfo, Wide(*text).c_str(), _TRUNCATE);
        Shell_NotifyIconW(NIM_MODIFY, &info);
      }
      result->Success();
    } else if (method == "setBackground" || method == "setStartup") {
      const auto* enabled = std::get_if<bool>(call.arguments());
      if (!enabled) {
        result->Error("invalid_setting", "Expected an on or off value.");
        return;
      }
      if (method == "setStartup") {
        if (SetStartup(*enabled) != ERROR_SUCCESS) {
          result->Error("startup", "Windows could not change the startup entry.");
          return;
        }
      } else {
        if (*enabled && !ShowTray()) {
          result->Error("tray", "Windows could not add the Nearwire tray icon.");
          return;
        }
        const DWORD value = *enabled ? 1 : 0;
        if (RegSetKeyValueW(HKEY_CURRENT_USER, kSettings, L"Background", REG_DWORD,
                            &value, sizeof(value)) != ERROR_SUCCESS) {
          if (!background_) HideTray();
          result->Error("background", "Windows could not save the background setting.");
          return;
        }
        background_ = *enabled;
        if (!background_) HideTray();
      }
      result->Success(flutter::EncodableValue(*enabled));
    } else {
      result->NotImplemented();
    }
  });

  flutter_controller_->engine()->SetNextFrameCallback([this]() {
    if (!startup_ || !background_ || !tray_visible_) Show();
  });
  flutter_controller_->ForceRedraw();
  return true;
}

NOTIFYICONDATAW FlutterWindow::TrayIcon() {
  NOTIFYICONDATAW info{};
  info.cbSize = sizeof(info);
  info.hWnd = GetHandle();
  info.uID = 1;
  return info;
}

bool FlutterWindow::ShowTray() {
  if (tray_visible_) return true;
  NOTIFYICONDATAW info = TrayIcon();
  info.uFlags = NIF_MESSAGE | NIF_ICON | NIF_TIP;
  info.uCallbackMessage = kTrayMessage;
  info.hIcon = LoadIconW(GetModuleHandleW(nullptr), MAKEINTRESOURCEW(IDI_APP_ICON));
  wcscpy_s(info.szTip, kName);
  tray_visible_ = Shell_NotifyIconW(NIM_ADD, &info) != FALSE;
  return tray_visible_;
}

void FlutterWindow::HideTray() {
  if (!tray_visible_) return;
  NOTIFYICONDATAW info = TrayIcon();
  Shell_NotifyIconW(NIM_DELETE, &info);
  tray_visible_ = false;
}

void FlutterWindow::Restore() {
  ShowWindow(GetHandle(), SW_RESTORE);
  SetForegroundWindow(GetHandle());
}

void FlutterWindow::OnDestroy() {
  HideTray();
  runtime_.reset();
  flutter_controller_.reset();
  Win32Window::OnDestroy();
}

LRESULT FlutterWindow::MessageHandler(HWND hwnd, UINT message, WPARAM wparam,
                                       LPARAM lparam) noexcept {
  if (taskbar_recreated_ != 0 && message == taskbar_recreated_) {
    tray_visible_ = false;
    if (background_ && !ShowTray()) Restore();
    return 0;
  }
  switch (message) {
    case WM_DESTROY:
      HideTray();
      break;
    case WM_CLOSE:
      if (background_ && tray_visible_) {
        ShowWindow(hwnd, SW_HIDE);
        return 0;
      }
      break;
    case kShowWindow:
      Restore();
      return 0;
    case kTrayMessage:
      if (lparam == WM_LBUTTONUP || lparam == NIN_BALLOONUSERCLICK) {
        Restore();
      } else if (lparam == WM_RBUTTONUP) {
        HMENU menu = CreatePopupMenu();
        if (!menu) return 0;
        AppendMenuW(menu, MF_STRING, 1, L"Open Nearwire");
        AppendMenuW(menu, MF_STRING, 2, L"Quit");
        POINT point{};
        GetCursorPos(&point);
        SetForegroundWindow(hwnd);
        const UINT choice = TrackPopupMenu(menu, TPM_RETURNCMD | TPM_NONOTIFY | TPM_RIGHTBUTTON,
                                           point.x, point.y, 0, hwnd, nullptr);
        DestroyMenu(menu);
        if (choice == 1) Restore();
        if (choice == 2) DestroyWindow(hwnd);
      }
      return 0;
    case WM_FONTCHANGE:
      if (flutter_controller_) flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }
  if (flutter_controller_) {
    const auto result = flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam, lparam);
    if (result) return *result;
  }
  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
