#pragma once

#include <d2d1_1.h>
#include <d3d11.h>
#include <dxgi1_2.h>
#include <dwrite.h>
#include <string>
#include <wrl/client.h>

#include <cstdint>
#include <functional>

class PlayerPipWindow {
 public:
  using OpenFrame = BOOL(WINAPI*)(int64_t, ID3D11Device*, ID3D11Texture2D**);
  explicit PlayerPipWindow(std::function<void()> on_close,
                           OpenFrame open_frame = nullptr);
  ~PlayerPipWindow();
  bool Show(HWND owner, int64_t texture, double aspect);
  void Close();
  void SetCaption(std::wstring text);
  HWND handle() const { return window_; }

 private:
  static LRESULT CALLBACK WindowProc(HWND, UINT, WPARAM, LPARAM);
  bool OpenTexture(int64_t texture);
  bool CreateRenderer();
  bool PaintFrame();
  bool BindTarget();
  void DrawCaption(const D2D1_RECT_F& dest);
  void ReleaseRenderer();

  std::function<void()> on_close_;
  OpenFrame open_frame_;
  HWND window_ = nullptr;
  int64_t texture_id_ = 0;
  double aspect_ = 0;
  std::wstring caption_;
  Microsoft::WRL::ComPtr<IDWriteFactory> write_factory_;
  Microsoft::WRL::ComPtr<IDWriteTextFormat> caption_format_;
  Microsoft::WRL::ComPtr<ID2D1SolidColorBrush> caption_brush_;
  float caption_font_size_ = 0;
  Microsoft::WRL::ComPtr<ID3D11Device> device_;
  Microsoft::WRL::ComPtr<IDXGISwapChain1> swap_chain_;
  Microsoft::WRL::ComPtr<ID2D1DeviceContext> context_;
  Microsoft::WRL::ComPtr<ID2D1Bitmap1> frame_;
  Microsoft::WRL::ComPtr<ID2D1Bitmap1> target_;
};