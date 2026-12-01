#include "player_pip_window.h"

#include <d2d1_1helper.h>
#include <windowsx.h>

#include <algorithm>
#include <cmath>
#include <cstring>
#include <utility>

namespace {
using Microsoft::WRL::ComPtr;
constexpr auto kClass = L"SPPlayerPictureInPicture";
constexpr UINT_PTR kFrameTimer = 1;

D2D1_RECT_F Contained(float w, float h, float aspect) {
  const auto width = std::min(w, h * aspect);
  const auto height = width / aspect;
  return D2D1::RectF((w - width) / 2, (h - height) / 2,
                     (w + width) / 2, (h + height) / 2);
}
}

PlayerPipWindow::PlayerPipWindow(std::function<void()> on_close,
                                 OpenFrame open_frame)
    : on_close_(std::move(on_close)), open_frame_(open_frame) {}

PlayerPipWindow::~PlayerPipWindow() { Close(); }

bool PlayerPipWindow::Show(HWND owner, int64_t texture, double aspect) {
  if (!std::isfinite(aspect) || aspect < 0.1 || aspect > 10 || texture <= 0) {
    return false;
  }
  if (window_ && texture == texture_id_ && aspect == aspect_) return true;
  if (window_) {
    if (aspect != aspect_) {
      RECT bounds{};
      if (!GetWindowRect(window_, &bounds)) return false;
      const auto dpi = GetDpiForWindow(window_);
      const double scale = dpi ? dpi / 96.0 : 1;
      const int width = static_cast<int>(std::min(360 * scale, 280 * scale * aspect));
      const int height = static_cast<int>(std::round(width / aspect));
      MONITORINFO info{};
      info.cbSize = sizeof(info);
      if (!GetMonitorInfo(MonitorFromWindow(window_, MONITOR_DEFAULTTONEAREST), &info)) return false;
      const int x = std::clamp(static_cast<int>(bounds.left), static_cast<int>(info.rcWork.left),
          std::max(static_cast<int>(info.rcWork.left), static_cast<int>(info.rcWork.right) - width));
      const int y = std::clamp(static_cast<int>(bounds.top), static_cast<int>(info.rcWork.top),
          std::max(static_cast<int>(info.rcWork.top), static_cast<int>(info.rcWork.bottom) - height));
      ReleaseRenderer();
      if (!SetWindowPos(window_, nullptr, x, y, width, height, SWP_NOZORDER | SWP_NOACTIVATE) ||
          !CreateRenderer()) return false;
    }
    if (!OpenTexture(texture)) return false;
    aspect_ = aspect;
    return PaintFrame();
  }
  const auto instance = GetModuleHandle(nullptr);
  WNDCLASSW cls{};
  cls.hInstance = instance;
  cls.lpszClassName = kClass;
  cls.lpfnWndProc = WindowProc;
  cls.hCursor = LoadCursor(nullptr, IDC_ARROW);
  if (!RegisterClassW(&cls) && GetLastError() != ERROR_CLASS_ALREADY_EXISTS) {
    return false;
  }
  MONITORINFO info{};
  info.cbSize = sizeof(info);
  if (!GetMonitorInfo(MonitorFromWindow(owner, MONITOR_DEFAULTTONEAREST),
                      &info)) return false;
  const auto dpi = GetDpiForWindow(owner);
  const double scale = dpi ? dpi / 96.0 : 1;
  const auto gap = static_cast<int>(18 * scale);
  const auto max_width = std::min(360 * scale, (info.rcWork.right - info.rcWork.left) * .6);
  const auto max_height = std::min(280 * scale, (info.rcWork.bottom - info.rcWork.top) * .6);
  const int width = static_cast<int>(std::min(max_width, max_height * aspect));
  const int height = static_cast<int>(std::round(width / aspect));
  aspect_ = aspect;
  window_ = CreateWindowExW(WS_EX_TOPMOST | WS_EX_TOOLWINDOW, kClass,
      L"SP Player - Picture in picture", WS_POPUP | WS_THICKFRAME,
      info.rcWork.right - width - gap, info.rcWork.bottom - height - gap,
      width, height, nullptr, nullptr, instance, this);
  if (!window_ || !CreateRenderer() || !OpenTexture(texture) || !PaintFrame() ||
      !SetTimer(window_, kFrameTimer, 33, nullptr)) {
    Close();
    return false;
  }
  ShowWindow(window_, SW_SHOWNOACTIVATE);
  return true;
}

void PlayerPipWindow::SetCaption(std::wstring text) {
  caption_ = std::move(text);
  if (window_) PaintFrame();
}

void PlayerPipWindow::Close() {
  caption_.clear();
  if (window_) DestroyWindow(window_);
  ReleaseRenderer();
}

bool PlayerPipWindow::CreateRenderer() {
  if (FAILED(D3D11CreateDevice(nullptr, D3D_DRIVER_TYPE_HARDWARE, nullptr,
      D3D11_CREATE_DEVICE_BGRA_SUPPORT, nullptr, 0, D3D11_SDK_VERSION,
      &device_, nullptr, nullptr))) return false;
  ComPtr<IDXGIDevice> dxgi;
  ComPtr<IDXGIAdapter> adapter;
  ComPtr<IDXGIFactory2> factory;
  if (FAILED(device_.As(&dxgi)) || FAILED(dxgi->GetAdapter(&adapter)) ||
      FAILED(adapter->GetParent(IID_PPV_ARGS(&factory)))) return false;
  DXGI_SWAP_CHAIN_DESC1 desc{};
  desc.Format = DXGI_FORMAT_B8G8R8A8_UNORM;
  desc.SampleDesc.Count = 1;
  desc.BufferUsage = DXGI_USAGE_RENDER_TARGET_OUTPUT;
  desc.BufferCount = 2;
  desc.SwapEffect = DXGI_SWAP_EFFECT_FLIP_SEQUENTIAL;
  desc.AlphaMode = DXGI_ALPHA_MODE_IGNORE;
  if (FAILED(factory->CreateSwapChainForHwnd(device_.Get(), window_, &desc,
      nullptr, nullptr, &swap_chain_))) return false;
  factory->MakeWindowAssociation(window_, DXGI_MWA_NO_ALT_ENTER);
  ComPtr<ID2D1Device> d2d;
  if (FAILED(D2D1CreateDevice(dxgi.Get(), nullptr, &d2d)) ||
      FAILED(d2d->CreateDeviceContext(D2D1_DEVICE_CONTEXT_OPTIONS_NONE, &context_))) return false;
  if (!write_factory_) DWriteCreateFactory(DWRITE_FACTORY_TYPE_SHARED,
      __uuidof(IDWriteFactory), reinterpret_cast<IUnknown**>(write_factory_.GetAddressOf()));
  context_->SetUnitMode(D2D1_UNIT_MODE_PIXELS);
  return BindTarget();
}

bool PlayerPipWindow::BindTarget() {
  ComPtr<IDXGISurface> surface;
  if (FAILED(swap_chain_->GetBuffer(0, IID_PPV_ARGS(&surface)))) return false;
  const auto props = D2D1::BitmapProperties1(
      D2D1_BITMAP_OPTIONS_TARGET | D2D1_BITMAP_OPTIONS_CANNOT_DRAW,
      D2D1::PixelFormat(DXGI_FORMAT_B8G8R8A8_UNORM, D2D1_ALPHA_MODE_IGNORE), 96, 96);
  if (FAILED(context_->CreateBitmapFromDxgiSurface(surface.Get(), &props, &target_))) return false;
  context_->SetTarget(target_.Get());
  return true;
}

bool PlayerPipWindow::OpenTexture(int64_t texture) {
  if (!open_frame_) {
    const auto plugin = GetModuleHandleW(L"media_kit_video_plugin.dll");
    const auto entry = plugin ? GetProcAddress(plugin, "SpOpenVideoFrame") : nullptr;
    static_assert(sizeof(entry) == sizeof(open_frame_));
    std::memcpy(&open_frame_, &entry, sizeof(entry));
  }
  if (!open_frame_) return false;
  ComPtr<ID3D11Texture2D> source;
  if (!open_frame_(texture, device_.Get(), source.GetAddressOf())) return false;
  ComPtr<IDXGISurface> surface;
  if (FAILED(source.As(&surface))) return false;
  const auto props = D2D1::BitmapProperties1(D2D1_BITMAP_OPTIONS_NONE,
      D2D1::PixelFormat(DXGI_FORMAT_B8G8R8A8_UNORM, D2D1_ALPHA_MODE_IGNORE), 96, 96);
  ComPtr<ID2D1Bitmap1> bitmap;
  if (FAILED(context_->CreateBitmapFromDxgiSurface(surface.Get(), &props, &bitmap))) return false;
  frame_ = std::move(bitmap);
  texture_id_ = texture;
  return true;
}

void PlayerPipWindow::DrawCaption(const D2D1_RECT_F& dest) {
  if (!write_factory_ || caption_.empty()) return;
  const float width = dest.right - dest.left;
  const float height = dest.bottom - dest.top;
  const float size = std::clamp(std::min(width / 25.f, height / 10.f), 12.f, 27.f);
  if (width <= 18 || height <= 18) return;
  if (!caption_format_ || caption_font_size_ != size) {
    caption_format_.Reset();
    if (FAILED(write_factory_->CreateTextFormat(L"Microsoft YaHei UI", nullptr,
        DWRITE_FONT_WEIGHT_BOLD, DWRITE_FONT_STYLE_NORMAL, DWRITE_FONT_STRETCH_NORMAL,
        size, L"", &caption_format_))) return;
    caption_format_->SetTextAlignment(DWRITE_TEXT_ALIGNMENT_CENTER);
    caption_format_->SetParagraphAlignment(DWRITE_PARAGRAPH_ALIGNMENT_FAR);
    caption_font_size_ = size;
  }
  const auto box = D2D1::RectF(dest.left + 8, dest.top + height * .38f,
      dest.right - 8, dest.bottom - std::max(5.f, height * .045f));
  if (!caption_brush_ && FAILED(context_->CreateSolidColorBrush(
      D2D1::ColorF(D2D1::ColorF::Black), &caption_brush_))) return;
  caption_brush_->SetColor(D2D1::ColorF(D2D1::ColorF::Black));
  const auto length = static_cast<UINT32>(caption_.size());
  for (const float x : {-1.3f, 1.3f}) {
    for (const float y : {-1.3f, 1.3f}) {
      const auto outline = D2D1::RectF(box.left+x, box.top+y, box.right+x, box.bottom+y);
      context_->DrawText(caption_.c_str(), length, caption_format_.Get(), outline, caption_brush_.Get(), D2D1_DRAW_TEXT_OPTIONS_CLIP);
    }
  }
  caption_brush_->SetColor(D2D1::ColorF(D2D1::ColorF::White));
  context_->DrawText(caption_.c_str(), length, caption_format_.Get(), box, caption_brush_.Get(), D2D1_DRAW_TEXT_OPTIONS_CLIP);
}

bool PlayerPipWindow::PaintFrame() {
  if (!context_ || !frame_) return false;
  RECT client{};
  if (!GetClientRect(window_, &client)) return false;
  if (client.right <= 0 || client.bottom <= 0) return true;
  const auto old = target_ ? target_->GetPixelSize() : D2D1_SIZE_U{};
  if (old.width != static_cast<UINT>(client.right) || old.height != static_cast<UINT>(client.bottom)) {
    context_->SetTarget(nullptr);
    target_.Reset();
    if (FAILED(swap_chain_->ResizeBuffers(0, client.right, client.bottom, DXGI_FORMAT_UNKNOWN, 0)) || !BindTarget()) return false;
  }
  const auto size = frame_->GetPixelSize();
  const auto bounds = target_->GetPixelSize();
  const auto a = static_cast<float>(aspect_);
  const auto source = Contained(static_cast<float>(size.width), static_cast<float>(size.height), a);
  const auto dest = Contained(static_cast<float>(bounds.width), static_cast<float>(bounds.height), a);
  context_->BeginDraw();
  context_->Clear(D2D1::ColorF(D2D1::ColorF::Black));
  context_->DrawBitmap(frame_.Get(), &dest, 1, D2D1_INTERPOLATION_MODE_LINEAR, &source);
  DrawCaption(dest);
  if (FAILED(context_->EndDraw())) return false;
  const HRESULT present = swap_chain_->Present(0, DXGI_PRESENT_DO_NOT_WAIT);
  return SUCCEEDED(present) || present == DXGI_ERROR_WAS_STILL_DRAWING;
}

void PlayerPipWindow::ReleaseRenderer() {
  if (context_) context_->SetTarget(nullptr);
  caption_brush_.Reset();
  frame_.Reset();
  target_.Reset();
  context_.Reset();
  swap_chain_.Reset();
  device_.Reset();
  texture_id_ = 0;
}

LRESULT CALLBACK PlayerPipWindow::WindowProc(HWND window, UINT msg,
                                            WPARAM wp, LPARAM lp) {
  if (msg == WM_NCCREATE) {
    const auto* create = reinterpret_cast<const CREATESTRUCTW*>(lp);
    SetWindowLongPtr(window, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(create->lpCreateParams));
    return TRUE;
  }
  auto* pip = reinterpret_cast<PlayerPipWindow*>(GetWindowLongPtr(window, GWLP_USERDATA));
  if (!pip) return DefWindowProc(window, msg, wp, lp);
  switch (msg) {
    case WM_TIMER:
      if (wp == kFrameTimer && !pip->PaintFrame()) PostMessage(window, WM_CLOSE, 0, 0);
      return 0;
    case WM_NCCALCSIZE:
      return 0;
    case WM_NCHITTEST: {
      RECT bounds{};
      GetWindowRect(window, &bounds);
      const int x = GET_X_LPARAM(lp), y = GET_Y_LPARAM(lp);
      const int edge = std::max(5, MulDiv(7, GetDpiForWindow(window), 96));
      const bool l = x < bounds.left + edge, r = x >= bounds.right - edge;
      const bool t = y < bounds.top + edge, b = y >= bounds.bottom - edge;
      if (t) return l ? HTTOPLEFT : r ? HTTOPRIGHT : HTTOP;
      if (b) return l ? HTBOTTOMLEFT : r ? HTBOTTOMRIGHT : HTBOTTOM;
      return l ? HTLEFT : r ? HTRIGHT : HTCAPTION;
    }
    case WM_SIZING: {
      auto& rect = *reinterpret_cast<RECT*>(lp);
      const double aspect = pip->aspect_;
      if (aspect <= 0) break;
      MONITORINFO monitor{sizeof(MONITORINFO)};
      if (!GetMonitorInfo(MonitorFromWindow(window, MONITOR_DEFAULTTONEAREST), &monitor)) break;
      const double scale = GetDpiForWindow(window) / 96.0;
      const double limit = std::min<double>(monitor.rcWork.right - monitor.rcWork.left,
          (monitor.rcWork.bottom - monitor.rcWork.top) * aspect);
      const bool vertical = wp == WMSZ_TOP || wp == WMSZ_BOTTOM;
      const double requested = vertical ? (rect.bottom - rect.top) * aspect : rect.right - rect.left;
      const LONG width = static_cast<LONG>(std::round(std::clamp(requested,
          std::min(limit, 144 * scale), limit)));
      const LONG height = static_cast<LONG>(std::round(width / aspect));
      if (wp == WMSZ_LEFT || wp == WMSZ_TOPLEFT || wp == WMSZ_BOTTOMLEFT) rect.left = rect.right - width;
      else rect.right = rect.left + width;
      if (wp == WMSZ_TOP || wp == WMSZ_TOPLEFT || wp == WMSZ_TOPRIGHT) rect.top = rect.bottom - height;
      else rect.bottom = rect.top + height;
      return TRUE;
    }
    case WM_SIZE:
      if (pip->frame_ && wp != SIZE_MINIMIZED) pip->PaintFrame();
      return 0;
    case WM_NCRBUTTONUP:
    case WM_CLOSE:
      pip->Close();
      if (pip->on_close_) pip->on_close_();
      return 0;
    case WM_KEYDOWN:
      if (wp == VK_ESCAPE) {
        PostMessage(window, WM_CLOSE, 0, 0);
        return 0;
      }
      break;
    case WM_PAINT: {
      PAINTSTRUCT paint{};
      BeginPaint(window, &paint);
      EndPaint(window, &paint);
      return 0;
    }
    case WM_NCDESTROY:
      KillTimer(window, kFrameTimer);
      SetWindowLongPtr(window, GWLP_USERDATA, 0);
      pip->window_ = nullptr;
      break;
  }
  return DefWindowProc(window, msg, wp, lp);
}