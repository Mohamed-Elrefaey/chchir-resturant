#include "flutter_window.h"

#include <flutter/standard_method_codec.h>

#include <optional>

#include "flutter/generated_plugin_registrant.h"
#include "usb_monitor.h"

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

void FlutterWindow::OnDestroy() {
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

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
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

  // ── Register USB monitor method channel ─────────────────────────────
  {
    usb_monitor_channel_ = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
        flutter_controller_->engine()->messenger(), "com.quickserve.pos/usb_monitor",
        &flutter::StandardMethodCodec::GetInstance());

    usb_monitor_channel_->SetMethodCallHandler(
        [](const flutter::MethodCall<flutter::EncodableValue>& call,
           std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
          const auto& method = call.method_name();
          const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());

          auto get_string = [&args](const std::string& key) -> const std::string* {
            if (!args) return nullptr;
            auto it = args->find(flutter::EncodableValue(key));
            if (it != args->end()) {
              return std::get_if<std::string>(&it->second);
            }
            return nullptr;
          };

          if (method == "enumerateAll") {
            auto devices = UsbMonitor::EnumerateAll();
            flutter::EncodableList list;
            for (const auto& d : devices) {
              flutter::EncodableMap map;
              map[flutter::EncodableValue("name")] = flutter::EncodableValue(d.name);
              map[flutter::EncodableValue("vid")] = flutter::EncodableValue(d.vid);
              map[flutter::EncodableValue("pid")] = flutter::EncodableValue(d.pid);
              map[flutter::EncodableValue("instanceId")] = flutter::EncodableValue(d.instanceId);
              list.push_back(flutter::EncodableValue(map));
            }
            result->Success(flutter::EncodableValue(list));

          } else if (method == "isVidPidPresent") {
            auto* vid = get_string("vid");
            auto* pid = get_string("pid");
            if (!vid) {
              result->Error("INVALID_ARGS", "Missing vid");
              return;
            }
            bool present = UsbMonitor::IsVidPidPresent(*vid, pid ? *pid : "");
            result->Success(flutter::EncodableValue(present));

          } else if (method == "isVidPresent") {
            auto* vid = get_string("vid");
            if (!vid) {
              result->Error("INVALID_ARGS", "Missing vid");
              return;
            }
            bool present = UsbMonitor::IsVidPresent(*vid);
            result->Success(flutter::EncodableValue(present));

          } else {
            result->NotImplemented();
          }
        });
  }

  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}
