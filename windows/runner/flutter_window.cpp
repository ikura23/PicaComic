#pragma comment(lib, "winhttp.lib")
#include "flutter_window.h"
#include "utils.h"
#include <dwmapi.h>
#include <flutter/method_channel.h>
#include <flutter/event_channel.h>
#include <flutter/event_sink.h>
#include <flutter/event_stream_handler_functions.h>
#include <optional>
#include "flutter/generated_plugin_registrant.h"
#include <flutter/standard_method_codec.h>
#include <winhttp.h>
#include <Windows.h>
#include <winbase.h>
#define _CRT_SECURE_NO_WARNINGS

namespace {
std::unique_ptr<flutter::EventSink<flutter::EncodableValue>> mouseEvents;

std::string getProxy() {
    WINHTTP_CURRENT_USER_IE_PROXY_CONFIG net{};
    if (!WinHttpGetIEProxyConfigForCurrentUser(&net)) {
        return "No Proxy";
    }
    const auto proxy = Utf8FromUtf16(net.lpszProxy);
    if (net.lpszAutoConfigUrl) GlobalFree(net.lpszAutoConfigUrl);
    if (net.lpszProxyBypass) GlobalFree(net.lpszProxyBypass);
    if (net.lpszProxy) GlobalFree(net.lpszProxy);
    return proxy.empty() ? "No Proxy" : proxy;
}
}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
    if (!Win32Window::OnCreate())
    {
        return false;
    }

    const RECT frame = GetClientArea();

    // The size here must match the window dimensions to avoid unnecessary surface
    // creation / destruction in the startup path.
    flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
        frame.right - frame.left, frame.bottom - frame.top, project_);
    // Ensure that basic setup of the controller was successful.
    if (!flutter_controller_->engine() || !flutter_controller_->view()) {
        return false;
    }
    RegisterPlugins(flutter_controller_->engine());

    //检查系统代理的MethodChannel
    const flutter::MethodChannel<> channel(
        flutter_controller_->engine()->messenger(), "com.github.pacalini.pica_comic/proxy",
        &flutter::StandardMethodCodec::GetInstance()
    );
    channel.SetMethodCallHandler(
      [](const flutter::MethodCall<>& call,const std::unique_ptr<flutter::MethodResult<>>& result) {
          result->Success(flutter::EncodableValue(getProxy()));
    });

    //监听鼠标侧键的EventChannel
    const auto channelName = "com.github.pacalini.pica_comic/mouse";
    flutter::EventChannel<> channel2(
        flutter_controller_->engine()->messenger(), channelName, 
        &flutter::StandardMethodCodec::GetInstance()
    );

    auto eventHandler = std::make_unique<
        flutter::StreamHandlerFunctions<flutter::EncodableValue>>(
    [](
        const flutter::EncodableValue* arguments,
        std::unique_ptr<flutter::EventSink<flutter::EncodableValue>>&& events){
            mouseEvents = std::move(events);
            return nullptr;
    },
    [](const flutter::EncodableValue* arguments)
        -> std::unique_ptr<flutter::StreamHandlerError<flutter::EncodableValue>> {
            mouseEvents = nullptr;
            return nullptr;
    });
    
    channel2.SetStreamHandler(std::move(eventHandler));

    const flutter::MethodChannel<> channel3(
        flutter_controller_->engine()->messenger(), "pica_comic/title_bar",
        &flutter::StandardMethodCodec::GetInstance()
    );
    channel3.SetMethodCallHandler(
        [this](const flutter::MethodCall<>& call, const std::unique_ptr<flutter::MethodResult<>>& result) {
            const auto* args = call.arguments();
            const auto* color64 = std::get_if<int64_t>(args);
            const auto* color32 = std::get_if<int32_t>(args);
            if (!color64 && !color32) {
                result->Error("invalid_color", "Expected an integer color");
                return;
            }
            const auto value = static_cast<COLORREF>(color64 ? *color64 : *color32);
            COLORREF color = RGB(GetRValue(value), GetGValue(value), GetBValue(value));
            DwmSetWindowAttribute(GetHandle(), DWMWA_CAPTION_COLOR,
            &color, sizeof(color));
            RedrawWindow(GetHandle(), NULL, 0, RDW_FRAME | RDW_INVALIDATE | RDW_ALLCHILDREN);
            result->Success();
        });

    const flutter::MethodChannel<> channel4(
        flutter_controller_->engine()->messenger(), "pica_comic/full_screen",
        &flutter::StandardMethodCodec::GetInstance()
    );
    channel4.SetMethodCallHandler(
        [this](const flutter::MethodCall<>& call, const std::unique_ptr<flutter::MethodResult<>>& result) {
            const auto* enabled = std::get_if<bool>(call.arguments());
            if (!enabled) {
                result->Error("invalid_mode", "Expected a boolean");
                return;
            }
            if (*enabled == fullscreen_) {
                result->Success();
                return;
            }
            if (*enabled) {
                GetWindowRect(GetHandle(), &windowRect);
                int screenWidth = GetSystemMetrics(SM_CXSCREEN);
                int screenHeight = GetSystemMetrics(SM_CYSCREEN);
                SetWindowLong(GetHandle(), GWL_STYLE, WS_POPUP);
                SetWindowPos(GetHandle(), HWND_TOP, 0, 0, screenWidth, screenHeight, SWP_SHOWWINDOW);
            }
            else {
                SetWindowLong(GetHandle(), GWL_STYLE, WS_OVERLAPPEDWINDOW);
                SetWindowPos(GetHandle(), HWND_TOP, windowRect.left, windowRect.top, windowRect.right - windowRect.left, windowRect.bottom - windowRect.top, SWP_SHOWWINDOW);
            }
            fullscreen_ = *enabled;
            result->Success();
        });
    
    SetChildContent(flutter_controller_->view()->GetNativeWindow());

    flutter_controller_->engine()->SetNextFrameCallback([&]() {
        //this->Show();
    });

    return true;
}

void FlutterWindow::OnDestroy() {
  mouseEvents.reset();
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

void mouse_side_button_listener(unsigned int input)
{
    if(mouseEvents != nullptr)
    {
        mouseEvents->Success(static_cast<int>(input));
    }
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  // Give Flutter, including plugins, an opportunity to handle window messages.
    const UINT button = LOWORD(wparam) == WM_XBUTTONDOWN ? HIWORD(wparam) : 0;
    if (button == XBUTTON1 && message == WM_PARENTNOTIFY)
    {
        mouse_side_button_listener(0);
    }
    else if (button == XBUTTON2 && message == WM_PARENTNOTIFY)
    {
        mouse_side_button_listener(1);
    }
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
          if (flutter_controller_) flutter_controller_->engine()->ReloadSystemFonts();
          break;
    }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}