function(sp_replace_media_kit_block variable before after)
  string(FIND "${${variable}}" "${before}" first)
  if(first EQUAL -1)
    message(FATAL_ERROR "media_kit_video Windows source changed; recheck the frame handoff patch")
  endif()
  string(LENGTH "${before}" length)
  math(EXPR tail_start "${first} + ${length}")
  string(SUBSTRING "${${variable}}" ${tail_start} -1 tail)
  string(FIND "${tail}" "${before}" duplicate)
  if(NOT duplicate EQUAL -1)
    message(FATAL_ERROR "Ambiguous media_kit_video frame handoff patch")
  endif()
  string(REPLACE "${before}" "${after}" patched "${${variable}}")
  set(${variable} "${patched}" PARENT_SCOPE)
endfunction()

function(sp_patch_media_kit_frame_handoff target)
  get_target_property(plugin_dir ${target} SOURCE_DIR)
  get_target_property(sources ${target} SOURCES)
  set(generated_dir "${CMAKE_CURRENT_BINARY_DIR}/media_kit_frame_handoff")

  foreach(name IN ITEMS angle_surface_manager.cc video_output.cc)
    list(FIND sources "${name}" index)
    if(index EQUAL -1)
      message(FATAL_ERROR "${target} does not contain ${name}")
    endif()
    set(original "${plugin_dir}/${name}")
    set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${original}")
    file(READ "${original}" source)
    string(REPLACE "\r\n" "\n" source "${source}")

    if(name STREQUAL "angle_surface_manager.cc")
      sp_replace_media_kit_block(source [=[#include <iostream>]=] [=[#include <iostream>
#include <memory>]=])
      sp_replace_media_kit_block(source [=[  ::WaitForSingleObject(mutex_, INFINITE);
  MakeCurrent(true);
  callback();
  SwapBuffers();
  MakeCurrent(false);
  ::ReleaseMutex(mutex_);
}

void ANGLESurfaceManager::Read() {
  ::WaitForSingleObject(mutex_, INFINITE);
  if (d3d_11_device_context_ != nullptr) {
    d3d_11_device_context_->CopyResource(d3d_11_texture_2D_.Get(),
                                         internal_d3d_11_texture_2D_.Get());
    d3d_11_device_context_->Flush();
  }
  ::ReleaseMutex(mutex_);
}]=] [=[  const auto acquired = ::WaitForSingleObject(mutex_, INFINITE);
  if (acquired != WAIT_OBJECT_0 && acquired != WAIT_ABANDONED) {
    throw std::runtime_error("Unable to lock the ANGLE video surface");
  }
  std::unique_ptr<void, decltype(&::ReleaseMutex)> lock(mutex_, ::ReleaseMutex);
  MakeCurrent(true);
  callback();
  SwapBuffers();
  MakeCurrent(false);
  d3d_11_device_context_->CopyResource(d3d_11_texture_2D_.Get(),
                                       internal_d3d_11_texture_2D_.Get());
  d3d_11_device_context_->Flush();
}]=])
      sp_replace_media_kit_block(source [=[#include <memory>]=] [=[#include <memory>
#include <stdexcept>]=])
    else()
      sp_replace_media_kit_block(source [=[#include <algorithm>]=] [=[#include <algorithm>

namespace {
std::mutex sp_frames_mutex;
std::unordered_map<int64_t, HANDLE> sp_video_frames;

void SpForgetVideoFrame(int64_t texture_id) {
  std::lock_guard<std::mutex> lock(sp_frames_mutex);
  sp_video_frames.erase(texture_id);
}
}

extern "C" __declspec(dllexport) BOOL WINAPI SpOpenVideoFrame(
    int64_t texture_id, ID3D11Device* device, ID3D11Texture2D** texture) {
  if (!device || !texture) return FALSE;
  try {
    std::lock_guard<std::mutex> lock(sp_frames_mutex);
    const auto frame = sp_video_frames.find(texture_id);
    return frame != sp_video_frames.end() && SUCCEEDED(
        device->OpenSharedResource(frame->second, IID_PPV_ARGS(texture)));
  } catch (...) {
    return FALSE;
  }
}]=])
      sp_replace_media_kit_block(source [=[VideoOutput::~VideoOutput() {
  destroyed_ = true;]=] [=[VideoOutput::~VideoOutput() {
  SpForgetVideoFrame(texture_id_);
  destroyed_ = true;]=])
      sp_replace_media_kit_block(source [=[  // Unregister previously registered texture & delete underlying objects.
  if (texture_id_) {]=] [=[  // Unregister previously registered texture & delete underlying objects.
  if (texture_id_) {
    SpForgetVideoFrame(texture_id_);]=])
      sp_replace_media_kit_block(source [=[    textures_.emplace(std::make_pair(texture_id_, std::move(texture)));]=] [=[    {
      std::lock_guard<std::mutex> frames_lock(sp_frames_mutex);
      if (texture_id_) sp_video_frames[texture_id_] = static_cast<HANDLE>(const_cast<void*>(texture->handle));
    }
    textures_.emplace(std::make_pair(texture_id_, std::move(texture)));]=])
      sp_replace_media_kit_block(source [=[            kFlutterDesktopGpuSurfaceTypeDxgiSharedHandle, [&](auto, auto) {
              std::lock_guard<std::mutex> lock(textures_mutex_);
              if (texture_id_) {
                surface_manager_->Read();
                return textures_.at(texture_id_).get();
              } else {
                return (FlutterDesktopGpuSurfaceDescriptor*)nullptr;
              }
            }));]=] [=[            kFlutterDesktopGpuSurfaceTypeDxgiSharedHandle,
            [descriptor = texture.get()](auto, auto) noexcept {
              return descriptor;
            }));]=])
    endif()

    set(destination "${generated_dir}/${name}")
    unset(previous)
    if(EXISTS "${destination}")
      file(READ "${destination}" previous)
    endif()
    if(NOT "${previous}" STREQUAL "${source}")
      file(MAKE_DIRECTORY "${generated_dir}")
      file(WRITE "${destination}" "${source}")
    endif()
    list(REMOVE_AT sources ${index})
    list(INSERT sources ${index} "${destination}")
  endforeach()

  set_property(TARGET ${target} PROPERTY SOURCES "${sources}")
  target_include_directories(${target} PRIVATE "${plugin_dir}")
  if(SP_BUILD_VIDEO_HANDOFF_TEST)
    add_executable(sp_video_handoff_test EXCLUDE_FROM_ALL
      "${CMAKE_CURRENT_SOURCE_DIR}/tests/video_handoff_test.cpp"
      "${CMAKE_CURRENT_SOURCE_DIR}/runner/player_pip_window.cpp"
      "${generated_dir}/angle_surface_manager.cc"
      "${plugin_dir}/utils.cc")
    target_compile_features(sp_video_handoff_test PRIVATE cxx_std_17)
    target_compile_options(sp_video_handoff_test PRIVATE /EHsc)
    target_compile_definitions(sp_video_handoff_test PRIVATE NOMINMAX)
    target_include_directories(sp_video_handoff_test PRIVATE
      "${plugin_dir}" "${CMAKE_BINARY_DIR}/ANGLE/include" "${CMAKE_CURRENT_SOURCE_DIR}/runner")
    target_link_libraries(sp_video_handoff_test PRIVATE d3d11 dxgi d2d1 dwrite
      "${CMAKE_BINARY_DIR}/ANGLE/lib/libEGL.dll.lib"
      "${CMAKE_BINARY_DIR}/ANGLE/lib/libGLESv2.dll.lib")
  endif()
endfunction()
