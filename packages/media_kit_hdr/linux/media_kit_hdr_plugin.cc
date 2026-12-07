#include "include/media_kit_hdr/media_kit_hdr_plugin.h"

#include <flutter_linux/flutter_linux.h>

#include "mpv_surface_plugin.h"

namespace {

void OnViewGone(gpointer data, GObject*) {
  media_kit_hdr::MpvSurfacePluginFree(
      static_cast<media_kit_hdr::MpvSurfacePlugin*>(data));
}

}  // namespace

void media_kit_hdr_plugin_register_with_registrar(
    FlPluginRegistrar* registrar) {
  FlView* view = fl_plugin_registrar_get_view(registrar);
  if (view == nullptr) {
    // A headless engine: no window to put a surface in. Dart reads the
    // missing channel as not eligible.
    g_message("[media_kit_hdr] no FlView: the surface plugin is off");
    return;
  }
  // The generated registrant releases the registrar as soon as this returns,
  // so the plugin cannot live on it: it lives as long as the view. The
  // toplevel's `destroy` tears the attachments down before that.
  auto* plugin = media_kit_hdr::MpvSurfacePluginCreate(
      fl_plugin_registrar_get_messenger(registrar), view);
  g_object_weak_ref(G_OBJECT(view), OnViewGone, plugin);
}
