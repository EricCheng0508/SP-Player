#include "angle_surface_manager.h"
#include "player_pip_window.h"

#include <chrono>
#include <cstdlib>
#include <cstdio>
#include <stdexcept>
#include <thread>

namespace {
using Microsoft::WRL::ComPtr;
HANDLE pip_frame = nullptr;

BOOL WINAPI OpenPipFrame(int64_t id, ID3D11Device* device, ID3D11Texture2D** texture) {
  return id == 42 && SUCCEEDED(device->OpenSharedResource(pip_frame, IID_PPV_ARGS(texture)));
}

void VerifyPip(HWND owner, HANDLE frame) {
  if (!owner) throw std::runtime_error("unable to create hidden test owner");
  pip_frame = frame;
  bool closed = false;
  PlayerPipWindow pip([&] { closed = true; }, OpenPipFrame);
  if (!pip.Show(owner, 42, 16.0 / 9)) throw std::runtime_error("PiP renderer did not open");
  HWND window = pip.handle();
  RECT content{};
  GetClientRect(window, &content);
  if (!(GetWindowLongPtr(window, GWL_EXSTYLE) & WS_EX_TOPMOST) ||
      (GetWindowLongPtr(window, GWL_STYLE) & WS_CAPTION) ||
      GetWindow(window, GW_OWNER) ||
      std::abs(content.right * 9 - content.bottom * 16) > 16 ||
      !IsWindowVisible(window)) {
    throw std::runtime_error("unexpected PiP window style or geometry");
  }
  if (!pip.Show(owner, 42, 9.0 / 16) || pip.handle() != window ||
      !GetClientRect(window, &content) ||
      std::abs(content.right * 16 - content.bottom * 9) > 16) {
    throw std::runtime_error("PiP did not adapt its bounds to the new aspect ratio");
  }
  RECT resized{};
  GetWindowRect(window, &resized);
  resized.right += 70;
  if (!SendMessage(window, WM_SIZING, WMSZ_BOTTOMRIGHT, reinterpret_cast<LPARAM>(&resized)) ||
      std::abs((resized.right - resized.left) * 16 - (resized.bottom - resized.top) * 9) > 16 ||
      !SetWindowPos(window, nullptr, 0, 0, resized.right - resized.left,
                    resized.bottom - resized.top, SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE)) {
    throw std::runtime_error("PiP edge resize did not maintain aspect ratio");
  }
  pip.SetCaption(L"Test subtitle\n\u5b57\u5e55");
  SendMessage(window, WM_TIMER, 1, 0);
  pip.SetCaption(L"");
  MSG msg{};
  if (PeekMessage(&msg, window, WM_CLOSE, WM_CLOSE, PM_NOREMOVE)) {
    throw std::runtime_error("PiP could not present the shared frame");
  }
  SendMessage(window, WM_CLOSE, 0, 0);
  if (!closed || pip.handle() || IsWindow(window)) {
    throw std::runtime_error("PiP close did not release its window");
  }
  std::puts("Native PiP: shared frame, topmost borderless window, and close passed.");
}

void Check(HRESULT result, const char* operation) {
  if (FAILED(result)) {
    std::fprintf(stderr, "%s failed: 0x%08lx\n", operation,
                 static_cast<unsigned long>(result));
    throw std::runtime_error(operation);
  }
}

void VerifyFrame(ANGLESurfaceManager& producer, ID3D11Device* reader,
                 ID3D11DeviceContext* context, int width, int height) {
  producer.SetSize(width, height);
  ComPtr<ID3D11Texture2D> shared;
  Check(reader->OpenSharedResource(producer.handle(), IID_PPV_ARGS(&shared)),
        "OpenSharedResource");
  D3D11_TEXTURE2D_DESC desc{};
  shared->GetDesc(&desc);
  if (desc.Width != static_cast<UINT>(width) ||
      desc.Height != static_cast<UINT>(height)) {
    throw std::runtime_error("unexpected shared texture size");
  }
  desc.Usage = D3D11_USAGE_STAGING;
  desc.BindFlags = 0;
  desc.CPUAccessFlags = D3D11_CPU_ACCESS_READ;
  desc.MiscFlags = 0;
  ComPtr<ID3D11Texture2D> staging;
  Check(reader->CreateTexture2D(&desc, nullptr, &staging), "CreateTexture2D");

  for (int i = 0; i < 80; ++i) {
    const bool red = i % 2 == 0;
    producer.Draw([red] {
      glClearColor(red ? 1.f : 0.f, red ? 0.f : 1.f, 0.f, 1.f);
      glClear(GL_COLOR_BUFFER_BIT);
    });
    bool matches = false;
    for (int attempt = 0; attempt < 30 && !matches; ++attempt) {
      context->CopyResource(staging.Get(), shared.Get());
      D3D11_MAPPED_SUBRESOURCE mapped{};
      Check(context->Map(staging.Get(), 0, D3D11_MAP_READ, 0, &mapped), "Map");
      const auto* pixel = static_cast<const unsigned char*>(mapped.pData) +
                          mapped.RowPitch * (height / 2) + 4 * (width / 2);
      matches = pixel[0] == 0 && pixel[1] == (red ? 0 : 255) &&
                pixel[2] == (red ? 255 : 0) && pixel[3] == 255;
      context->Unmap(staging.Get(), 0);
      if (!matches) std::this_thread::sleep_for(std::chrono::milliseconds(2));
    }
    if (!matches) throw std::runtime_error("published texture has stale pixels");
  }
}
}

int main() {
  try {
    ComPtr<ID3D11Device> reader;
    ComPtr<ID3D11DeviceContext> context;
    Check(D3D11CreateDevice(nullptr, D3D_DRIVER_TYPE_HARDWARE, nullptr, 0,
                            nullptr, 0, D3D11_SDK_VERSION, &reader, nullptr,
                            &context), "D3D11CreateDevice");
    ComPtr<IDXGIDevice> dxgi;
    ComPtr<IDXGIAdapter> adapter;
    DXGI_ADAPTER_DESC desc{};
    Check(reader.As(&dxgi), "Query IDXGIDevice");
    Check(dxgi->GetAdapter(&adapter), "GetAdapter");
    Check(adapter->GetDesc(&desc), "GetDesc");
    ANGLESurfaceManager producer(1920, 1080);
    VerifyFrame(producer, reader.Get(), context.Get(), 1920, 1080);
    VerifyFrame(producer, reader.Get(), context.Get(), 640, 480);
    VerifyFrame(producer, reader.Get(), context.Get(), 1920, 1080);
    HWND owner = CreateWindowExW(0, L"STATIC", L"", WS_POPUP, 0, 0, 80, 80,
                                 nullptr, nullptr, GetModuleHandle(nullptr), nullptr);
    VerifyPip(owner, producer.handle());
    DestroyWindow(owner);
    std::printf("240 shared frames verified on %ls; resize and restore passed.\n", desc.Description);
    return 0;
  } catch (const std::exception& e) {
    std::fprintf(stderr, "%s\n", e.what());
    return 1;
  }
}
