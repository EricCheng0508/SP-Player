#include "flutter_window.h"

#include <optional>
#include <flutter/standard_method_codec.h>

#include "flutter/generated_plugin_registrant.h"

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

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
  pip_channel_ = std::make_unique<flutter::MethodChannel<>>(
      flutter_controller_->engine()->messenger(), "sp_player/video_pip",
      &flutter::StandardMethodCodec::GetInstance());
  pip_window_ = std::make_unique<PlayerPipWindow>([this] {
    if (pip_channel_) pip_channel_->InvokeMethod("closed", nullptr);
  });
  pip_channel_->SetMethodCallHandler([this](const auto& call, auto result) {
    if (call.method_name() == "close") {
      pip_window_->Close();
      result->Success();
      return;
    }
    if (call.method_name() == "caption") {
      const auto* text = call.arguments() ? std::get_if<std::string>(call.arguments()) : nullptr;
      if (!text || text->size() > 32768) {
        result->Error("invalid_pip_caption");
        return;
      }
      const int size = static_cast<int>(text->size());
      const int length = MultiByteToWideChar(CP_UTF8, 0, text->data(), size, nullptr, 0);
      std::wstring caption(length, L'\0');
      if (length) MultiByteToWideChar(CP_UTF8, 0, text->data(), size, caption.data(), length);
      pip_window_->SetCaption(std::move(caption));
      result->Success();
      return;
    }
    if (call.method_name() != "show") {
      result->NotImplemented();
      return;
    }
    const auto* args = call.arguments()
        ? std::get_if<flutter::EncodableList>(call.arguments()) : nullptr;
    if (!args || args->size() != 2 || !std::holds_alternative<double>((*args)[1])) {
      result->Error("invalid_pip_args");
      return;
    }
    const auto* id64 = std::get_if<int64_t>(&(*args)[0]);
    const auto* id32 = std::get_if<int32_t>(&(*args)[0]);
    const int64_t id = id64 ? *id64 : (id32 ? *id32 : 0);
    const bool shown = pip_window_->Show(GetHandle(), id, std::get<double>((*args)[1]));
    if (!shown) pip_window_->Close();
    result->Success(flutter::EncodableValue(shown));
  });
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  // NOTE: window visibility is owned by window_manager (Dart): the window
  // stays hidden until the real router UI is ready. The template's
  // SetNextFrameCallback -> Show() displayed the engine's FIRST frame here,
  // which is the dark boot skeleton, causing a cover flash on every launch.

  return true;
}

void FlutterWindow::OnDestroy() {
  if (pip_channel_) pip_channel_->SetMethodCallHandler(nullptr);
  pip_window_.reset();
  pip_channel_.reset();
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
