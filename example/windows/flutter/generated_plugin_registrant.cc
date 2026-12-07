//
//  Generated file. Do not edit.
//

// clang-format off

#include "generated_plugin_registrant.h"

#include <media_kit_hdr_libs_windows/media_kit_hdr_libs_windows_plugin_c_api.h>
#include <media_kit_hdr/media_kit_hdr_plugin_c_api.h>
#include <media_kit_video/media_kit_video_plugin_c_api.h>

void RegisterPlugins(flutter::PluginRegistry* registry) {
  MediaKitHdrLibsWindowsPluginCApiRegisterWithRegistrar(
      registry->GetRegistrarForPlugin("MediaKitHdrLibsWindowsPluginCApi"));
  MediaKitHdrPluginCApiRegisterWithRegistrar(
      registry->GetRegistrarForPlugin("MediaKitHdrPluginCApi"));
  MediaKitVideoPluginCApiRegisterWithRegistrar(
      registry->GetRegistrarForPlugin("MediaKitVideoPluginCApi"));
}
