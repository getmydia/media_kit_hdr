#ifndef FLUTTER_PLUGIN_MEDIA_KIT_HDR_PLUGIN_H_
#define FLUTTER_PLUGIN_MEDIA_KIT_HDR_PLUGIN_H_

#include <flutter_linux/flutter_linux.h>

G_BEGIN_DECLS

#ifdef FLUTTER_PLUGIN_IMPL
#define FLUTTER_PLUGIN_EXPORT __attribute__((visibility("default")))
#else
#define FLUTTER_PLUGIN_EXPORT
#endif

// Called by the app's generated plugin registrant. Registers the
// `media_kit_hdr/surface` channels for the registrar's FlView; the plugin
// lives as long as that view. Does nothing for a registrar without a view.
FLUTTER_PLUGIN_EXPORT void media_kit_hdr_plugin_register_with_registrar(
    FlPluginRegistrar* registrar);

G_END_DECLS

#endif  // FLUTTER_PLUGIN_MEDIA_KIT_HDR_PLUGIN_H_
