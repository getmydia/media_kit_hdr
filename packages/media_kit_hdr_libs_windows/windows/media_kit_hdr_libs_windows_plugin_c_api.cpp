#include "include/media_kit_hdr_libs_windows/media_kit_hdr_libs_windows_plugin_c_api.h"

#include <iostream>

#include <flutter/plugin_registrar_windows.h>

void MediaKitHdrLibsWindowsPluginCApiRegisterWithRegistrar(FlutterDesktopPluginRegistrarRef registrar) {
  std::cout << "package:media_kit_hdr_libs_windows registered." << std::endl;
}
