#include "mpv_surface_plugin.h"

#include <EGL/egl.h>
#include <EGL/eglext.h>
#include <gdk/gdkwayland.h>
#include <locale.h>
#include <mpv/client.h>
#include <mpv/render.h>
#include <mpv/render_gl.h>

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <map>
#include <memory>
#include <optional>
#include <string>
#include <thread>
#include <utility>
#include <vector>

#include "call_queue.h"
#include "color_target.h"
#include "mpv_renderer_param.h"
#include "mpv_wayland_surface.h"
#include "wayland_display.h"

namespace media_kit_hdr {

namespace {

constexpr char kMethodChannel[] = "media_kit_hdr/surface";
constexpr char kDisplayChannel[] = "media_kit_hdr/surface/events";
constexpr char kVideoStyleClass[] = "media-kit-hdr-video";
constexpr char kHintOption[] = "target-colorspace-hint";

// On the toplevel while a surface is alive: the subsurface sits below the
// toplevel's own wl_surface, so an opaque window background would hide it. A
// transparent background also makes GTK drop the opaque region it otherwise
// sets. GTK3 resolves a property from the highest-priority provider that sets
// it, whatever the selector specificity in lower ones, so one above
// APPLICATION wins over an app's own window CSS.
constexpr char kVideoCss[] =
    "window.media-kit-hdr-video { background-color: transparent; }\n";
constexpr guint kVideoCssPriority = GTK_STYLE_PROVIDER_PRIORITY_APPLICATION + 1;

#ifndef NDEBUG
// Debug builds only: fails every attach before anything is created, to drive
// an app's texture fallback by hand. Any value but empty or "0".
constexpr char kForceAttachFailEnv[] = "MEDIA_KIT_HDR_FORCE_ATTACH_FAIL";
#endif

// As on macOS: awaitVideoOutput polls for 2 s. detach waits for the output
// to go for 2 s, which keeps its reply inside 3 s with the teardown.
constexpr gint64 kStartTimeoutUs = 2 * G_USEC_PER_SEC;
constexpr gint64 kDetachWaitUs = 2 * G_USEC_PER_SEC;
constexpr guint kPollIntervalMs = 50;

// ---- arguments ----------------------------------------------------------

FlValue* Arg(FlValue* args, const char* key) {
  if (!args || fl_value_get_type(args) != FL_VALUE_TYPE_MAP) return nullptr;
  return fl_value_lookup_string(args, key);
}

bool ToDouble(FlValue* v, double* out) {
  if (!v) return false;
  switch (fl_value_get_type(v)) {
    case FL_VALUE_TYPE_INT:
      *out = static_cast<double>(fl_value_get_int(v));
      return true;
    case FL_VALUE_TYPE_FLOAT:
      *out = fl_value_get_float(v);
      return true;
    default:
      return false;
  }
}

const char* ToString(FlValue* v) {
  return v && fl_value_get_type(v) == FL_VALUE_TYPE_STRING
             ? fl_value_get_string(v)
             : nullptr;
}

bool HandleArg(FlValue* args, int64_t* out) {
  FlValue* v = Arg(args, "handle");
  if (!v || fl_value_get_type(v) != FL_VALUE_TYPE_INT) return false;
  *out = fl_value_get_int(v);
  return *out != 0;
}

mpv_handle* ToMpv(int64_t handle) {
  return reinterpret_cast<mpv_handle*>(static_cast<intptr_t>(handle));
}

struct Rect {
  double x, y, w, h;
};

bool RectArg(FlValue* args, Rect* out) {
  FlValue* v = Arg(args, "rect");
  if (!v) return false;
  double n[4];
  switch (fl_value_get_type(v)) {
    case FL_VALUE_TYPE_LIST:
      if (fl_value_get_length(v) != 4) return false;
      for (size_t i = 0; i < 4; i++)
        if (!ToDouble(fl_value_get_list_value(v, i), &n[i])) return false;
      break;
    case FL_VALUE_TYPE_FLOAT_LIST:
      if (fl_value_get_length(v) != 4) return false;
      for (size_t i = 0; i < 4; i++) n[i] = fl_value_get_float_list(v)[i];
      break;
    default:
      return false;
  }
  *out = {n[0], n[1], n[2], n[3]};
  return true;
}

using Options = std::vector<std::pair<std::string, std::string>>;

bool OptionsArg(FlValue* args, Options* out) {
  FlValue* v = Arg(args, "options");
  if (!v || fl_value_get_type(v) == FL_VALUE_TYPE_NULL) return true;
  if (fl_value_get_type(v) != FL_VALUE_TYPE_LIST) return false;
  for (size_t i = 0; i < fl_value_get_length(v); i++) {
    FlValue* pair = fl_value_get_list_value(v, i);
    if (fl_value_get_type(pair) != FL_VALUE_TYPE_LIST ||
        fl_value_get_length(pair) != 2)
      return false;
    const char* name = ToString(fl_value_get_list_value(pair, 0));
    const char* value = ToString(fl_value_get_list_value(pair, 1));
    if (!name || !value) return false;
    out->emplace_back(name, value);
  }
  return true;
}

// ---- responses ----------------------------------------------------------

void Respond(FlMethodCall* call, FlMethodResponse* response) {
  g_autoptr(GError) error = nullptr;
  if (!fl_method_call_respond(call, response, &error))
    g_warning("[media_kit_hdr] reply to %s failed: %s",
              fl_method_call_get_name(call), error->message);
}

void RespondValue(FlMethodCall* call, FlValue* value) {
  g_autoptr(FlMethodResponse) r =
      FL_METHOD_RESPONSE(fl_method_success_response_new(value));
  Respond(call, r);
}

void RespondError(FlMethodCall* call, const char* code,
                  const std::string& message) {
  g_autoptr(FlMethodResponse) r = FL_METHOD_RESPONSE(
      fl_method_error_response_new(code, message.c_str(), nullptr));
  Respond(call, r);
}

// ---- mpv ----------------------------------------------------------------

bool SetMpv(mpv_handle* mpv, const char* name, const char* value) {
  int r = mpv_set_property_string(mpv, name, value);
  if (r < 0)
    g_warning("[media_kit_hdr] set %s=%s failed: %s", name, value,
              mpv_error_string(r));
  return r >= 0;
}

std::string GetMpv(mpv_handle* mpv, const char* name) {
  char* s = mpv_get_property_string(mpv, name);
  std::string out = s ? s : "";
  mpv_free(s);
  return out;
}

struct TrackState {
  bool readable = false;
  bool any = false;
  bool video = false;
  bool video_selected = false;
};

// `track-list` through mpv's node API, so no JSON parser is needed.
TrackState ReadTracks(mpv_handle* mpv) {
  TrackState state;
  mpv_node node;
  if (mpv_get_property(mpv, "track-list", MPV_FORMAT_NODE, &node) < 0)
    return state;
  if (node.format == MPV_FORMAT_NODE_ARRAY) {
    state.readable = true;
    mpv_node_list* list = node.u.list;
    state.any = list->num > 0;
    for (int i = 0; i < list->num; i++) {
      mpv_node& track = list->values[i];
      if (track.format != MPV_FORMAT_NODE_MAP) continue;
      bool is_video = false, selected = false;
      for (int k = 0; k < track.u.list->num; k++) {
        const char* key = track.u.list->keys[k];
        mpv_node& v = track.u.list->values[k];
        if (std::strcmp(key, "type") == 0 && v.format == MPV_FORMAT_STRING)
          is_video = std::strcmp(v.u.string, "video") == 0;
        if (std::strcmp(key, "selected") == 0 && v.format == MPV_FORMAT_FLAG)
          selected = v.u.flag != 0;
      }
      if (is_video) {
        state.video = true;
        state.video_selected |= selected;
      }
    }
  }
  mpv_free_node_contents(&node);
  return state;
}

// ---- gpu-next probe -----------------------------------------------------

bool HasExtension(const char* list, const char* name) {
  if (!list) return false;
  const size_t n = std::strlen(name);
  for (const char* p = list; (p = std::strstr(p, name)); p += n)
    if ((p == list || p[-1] == ' ') && (p[n] == ' ' || p[n] == '\0'))
      return true;
  return false;
}

// A display to make a throwaway GL context on: the Wayland one when there is
// one, otherwise Mesa's surfaceless platform, otherwise EGL's default.
// Never terminated: the Wayland one is GDK's, and the others cost nothing.
EGLDisplay ProbeEglDisplay(wl_display* wayland) {
  if (wayland)
    return eglGetPlatformDisplay(EGL_PLATFORM_WAYLAND_KHR, wayland, nullptr);
  const char* client = eglQueryString(EGL_NO_DISPLAY, EGL_EXTENSIONS);
  if (HasExtension(client, "EGL_MESA_platform_surfaceless"))
    return eglGetPlatformDisplay(EGL_PLATFORM_SURFACELESS_MESA,
                                 EGL_DEFAULT_DISPLAY, nullptr);
  return eglGetDisplay(EGL_DEFAULT_DISPLAY);
}

// Runs on its own thread, so no GL context is made current on GTK's.
bool ProbeGpuNextOnThisThread(wl_display* wayland) {
  EGLDisplay egl = ProbeEglDisplay(wayland);
  if (egl == EGL_NO_DISPLAY || !eglInitialize(egl, nullptr, nullptr)) {
    g_message("[media_kit_hdr] gpu-next probe: no EGL display");
    return false;
  }
  if (!eglBindAPI(EGL_OPENGL_API)) return false;
  const EGLint config_attribs[] = {EGL_RENDERABLE_TYPE, EGL_OPENGL_BIT,
                                   EGL_SURFACE_TYPE, EGL_PBUFFER_BIT, EGL_NONE};
  EGLConfig config = nullptr;
  EGLint count = 0;
  if (!eglChooseConfig(egl, config_attribs, &config, 1, &count) || count < 1) {
    g_message("[media_kit_hdr] gpu-next probe: no OpenGL EGL config");
    return false;
  }
  EGLContext context = eglCreateContext(egl, config, EGL_NO_CONTEXT, nullptr);
  if (context == EGL_NO_CONTEXT) return false;
  // A 1x1 pbuffer rather than relying on EGL_KHR_surfaceless_context.
  const EGLint pbuffer_attribs[] = {EGL_WIDTH, 1, EGL_HEIGHT, 1, EGL_NONE};
  EGLSurface pbuffer = eglCreatePbufferSurface(egl, config, pbuffer_attribs);
  bool ok = false;
  if (pbuffer != EGL_NO_SURFACE &&
      eglMakeCurrent(egl, pbuffer, pbuffer, context)) {
    mpv_handle* mpv = mpv_create();
    if (mpv) {
      // Nothing that opens a window, a device or the config directory.
      mpv_set_option_string(mpv, "config", "no");
      mpv_set_option_string(mpv, "terminal", "no");
      mpv_set_option_string(mpv, "vo", "libmpv");
      mpv_set_option_string(mpv, "ao", "null");
      mpv_set_option_string(mpv, "idle", "yes");
      mpv_set_option_string(mpv, "input-default-bindings", "no");
      mpv_set_option_string(mpv, "clipboard-backends", "");
      if (mpv_initialize(mpv) >= 0) {
        mpv_opengl_init_params gl = {
            [](void*, const char* name) {
              return reinterpret_cast<void*>(eglGetProcAddress(name));
            },
            nullptr};
        mpv_render_param params[] = {
            {MPV_RENDER_PARAM_API_TYPE,
             const_cast<char*>(MPV_RENDER_API_TYPE_OPENGL)},
            {MPV_RENDER_PARAM_OPENGL_INIT_PARAMS, &gl},
            {static_cast<mpv_render_param_type>(kRenderParamRenderer),
             const_cast<char*>(kRendererGpuNext)},
            {MPV_RENDER_PARAM_INVALID, nullptr},
        };
        mpv_render_context* render = nullptr;
        int r = mpv_render_context_create(&render, mpv, params);
        ok = r >= 0;
        if (ok)
          mpv_render_context_free(render);
        else
          g_message("[media_kit_hdr] libmpv refused the gpu-next renderer: %s",
                    mpv_error_string(r));
      }
      mpv_terminate_destroy(mpv);
    }
  }
  eglMakeCurrent(egl, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
  if (pbuffer != EGL_NO_SURFACE) eglDestroySurface(egl, pbuffer);
  eglDestroyContext(egl, context);
  eglReleaseThread();
  return ok;
}

bool ProbeGpuNextRenderer(wl_display* wayland) {
  const unsigned long api = mpv_client_api_version();
  if (api < kRendererApiVersion) {
    g_message("[media_kit_hdr] libmpv client API %lu.%lu predates the renderer "
              "parameter: no gpu-next render API",
              api >> 16, api & 0xffff);
    return false;
  }
  // mpv_create refuses any LC_NUMERIC but C.
  setlocale(LC_NUMERIC, "C");
  bool ok = false;
  std::thread([&] { ok = ProbeGpuNextOnThisThread(wayland); }).join();
  return ok;
}

// ---- display event ------------------------------------------------------

const char* PrimariesName(Primaries p) {
  switch (p) {
    case Primaries::kBt2020:
      return "bt2020";
    case Primaries::kSrgb:
      return "srgb";
    default:
      return "unknown";
  }
}

const char* TransferName(Transfer t) {
  switch (t) {
    case Transfer::kPq:
      return "pq";
    case Transfer::kHlg:
      return "hlg";
    case Transfer::kSrgb:
      return "srgb";
    case Transfer::kGamma22:
      return "gamma22";
    case Transfer::kBt1886:
      return "bt1886";
    case Transfer::kLinear:
      return "linear";
    default:
      return "unknown";
  }
}

std::string OptionValue(const ColorTarget& t, const char* name) {
  for (const auto& [k, v] : t.mpv_options)
    if (k == name) return v;
  return "auto";
}

bool SameTarget(const ColorTarget& a, const ColorTarget& b) {
  return a.tag.tagged == b.tag.tagged && a.mpv_options == b.mpv_options;
}

}  // namespace

// ---- plugin -------------------------------------------------------------

class MpvSurfacePlugin {
 public:
  MpvSurfacePlugin(FlBinaryMessenger* messenger, FlView* view);
  ~MpvSurfacePlugin();

 private:
  struct Attachment {
    uint64_t id = 0;
    int64_t handle = 0;
    mpv_handle* mpv = nullptr;
    std::unique_ptr<MpvWaylandSurface> surface;
    bool hint = false;
    bool has_applied = false;
    ColorTarget applied;
    // The last rect Dart sent, kept so an allocation change (maximize,
    // unmaximize: the CSD margin moves the FlView) can re-place the
    // subsurface without a setRect.
    Rect rect{};
    double dpr = 0;
    MpvWaylandSurface::Geometry geometry{};
  };

  struct Eligibility {
    bool surface = false;
    bool gpu_next = false;
    const char* reason = nullptr;
  };

  // An awaitVideoOutput or detach in progress, polled from the main loop so
  // GTK and Flutter keep drawing while it waits.
  struct Poll {
    MpvSurfacePlugin* plugin = nullptr;
    FlMethodCall* call = nullptr;  // owned reference
    int64_t handle = 0;
    gint64 deadline = 0;
    guint source = 0;
    // Set for a detach: the attachment being taken down.
    std::unique_ptr<Attachment> detaching;
  };

  static void OnMethodCall(FlMethodChannel*, FlMethodCall* call,
                           gpointer data);
  static FlMethodErrorResponse* OnListen(FlEventChannel*, FlValue*,
                                         gpointer data);
  static FlMethodErrorResponse* OnCancel(FlEventChannel*, FlValue*,
                                         gpointer data);
  static void OnWindowDestroy(GtkWidget*, gpointer data);
  static void OnViewSizeAllocate(GtkWidget*, GdkRectangle*, gpointer data);
  static void OnViewHierarchyChanged(GtkWidget*, GtkWidget*, gpointer data);
  static void OnRealize(GtkWidget*, gpointer data);
  static void OnWatchedToplevelDestroy(GtkWidget*, gpointer data);
  static gboolean OnFlushPending(gpointer data);
  static gboolean OnPollTick(gpointer data);

  bool ResolveWindow();
  void WatchForWindow();
  void StopWatching();
  void FlushPending();
  void HandleMethodCall(FlMethodCall* call);
  void HandleEligibility(FlMethodCall* call);
  void HandleAttach(FlMethodCall* call, int64_t handle, FlValue* args);
  void HandleSetRect(FlMethodCall* call, int64_t handle, FlValue* args);
  void HandleSetOption(FlMethodCall* call, int64_t handle, FlValue* args);
  void HandleAppliedTarget(FlMethodCall* call, int64_t handle);
  void StartPoll(FlMethodCall* call, int64_t handle,
                 std::unique_ptr<Attachment> detaching, gint64 timeout_us);
  bool TickAwait(Poll* poll, bool expired);
  void FinishPoll(Poll* poll);

  const Eligibility& GetEligibility();
  void EnsureDisplay();
  bool ComputeGeometry(const Rect& rect, double dpr,
                       MpvWaylandSurface::Geometry* out);
  Attachment* Find(int64_t handle);
  std::unique_ptr<Attachment> Take(int64_t handle);
  void Destroy(std::unique_ptr<Attachment> attachment);
  void Retrack();
  void ApplyColor(Attachment* a);
  void OnOutputChanged(const OutputDescription& description);
  void OnSurfaceLost(int64_t handle, uint64_t id);
  void SendDisplay();
  void SendEvent(FlValue* event);
  void TeardownAll();
  void Place(Attachment* a, const Rect& rect, double dpr);
  void PlaceAll();
  void SetVideoShowing(bool showing);
  void AnswerWindowGone(FlMethodCall* call);

  // The toplevel, once resolved: a realized GtkWindow holding view_.
  GtkWindow* window_ = nullptr;
  GtkWidget* view_;
  FlMethodChannel* methods_ = nullptr;
  FlEventChannel* display_channel_ = nullptr;
  bool listening_ = false;
  gulong destroy_handler_ = 0;
  gulong allocate_handler_ = 0;
  bool window_gone_ = false;
  GtkCssProvider* css_ = nullptr;
  GdkScreen* css_screen_ = nullptr;

  // `eligibility` and `attach` calls (owned references) that arrived before
  // the toplevel was realized, answered in order once it is.
  std::vector<FlMethodCall*> pending_;
  gulong hierarchy_handler_ = 0;
  gulong view_realize_handler_ = 0;
  // The unrealized toplevel being watched, held through a weak pointer.
  GtkWidget* watched_toplevel_ = nullptr;
  gulong toplevel_realize_handler_ = 0;
  gulong toplevel_destroy_handler_ = 0;
  guint flush_source_ = 0;
  // Set once the FlView is being disposed: no more calls on it.
  bool view_gone_ = false;

  bool display_tried_ = false;
  std::unique_ptr<WaylandDisplay> display_;
  std::optional<Eligibility> eligibility_;

  uint64_t next_id_ = 1;
  std::map<int64_t, std::unique_ptr<Attachment>> attachments_;
  std::vector<Poll*> polls_;
  // Surfaces alive, attached or still detaching: the style class stays while
  // any is.
  int live_surfaces_ = 0;
  uint64_t tracked_id_ = 0;
  // Only once the compositor said which output the video is on.
  std::optional<OutputDescription> output_;
  std::string output_name_;
};

MpvSurfacePlugin::MpvSurfacePlugin(FlBinaryMessenger* messenger, FlView* view)
    : view_(GTK_WIDGET(view)) {
  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  methods_ =
      fl_method_channel_new(messenger, kMethodChannel, FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(methods_, OnMethodCall, this,
                                            nullptr);
  display_channel_ =
      fl_event_channel_new(messenger, kDisplayChannel, FL_METHOD_CODEC(codec));
  fl_event_channel_set_stream_handlers(display_channel_, OnListen, OnCancel,
                                       this, nullptr);
  allocate_handler_ = g_signal_connect(view_, "size-allocate",
                                       G_CALLBACK(OnViewSizeAllocate), this);
}

// Runs from the FlView's weak-reference notification, when the view's own
// signal handlers may already be gone: every disconnect checks first.
MpvSurfacePlugin::~MpvSurfacePlugin() {
  view_gone_ = true;
  // Calls still waiting for a realized toplevel will not get one.
  for (FlMethodCall* call : pending_) {
    AnswerWindowGone(call);
    g_object_unref(call);
  }
  pending_.clear();
  StopWatching();
  if (flush_source_) g_source_remove(flush_source_);
  TeardownAll();
  if (window_ && !window_gone_ && destroy_handler_)
    g_signal_handler_disconnect(window_, destroy_handler_);
  if (allocate_handler_ && g_signal_handler_is_connected(view_, allocate_handler_))
    g_signal_handler_disconnect(view_, allocate_handler_);
  if (css_) {
    gtk_style_context_remove_provider_for_screen(css_screen_,
                                                 GTK_STYLE_PROVIDER(css_));
    g_clear_object(&css_);
  }
  fl_method_channel_set_method_call_handler(methods_, nullptr, nullptr,
                                            nullptr);
  fl_event_channel_set_stream_handlers(display_channel_, nullptr, nullptr,
                                       nullptr, nullptr);
  g_clear_object(&methods_);
  g_clear_object(&display_channel_);
  display_.reset();
}

// ---- the window ---------------------------------------------------------

// The toplevel GtkWindow holding the view, once it is realized: then it has
// its wl_surface, the subsurfaces' parent. The CSS goes on its screen.
bool MpvSurfacePlugin::ResolveWindow() {
  if (window_) return true;
  GtkWidget* top = gtk_widget_get_toplevel(view_);
  if (!GTK_IS_WINDOW(top) || !gtk_widget_get_realized(top)) return false;
  window_ = GTK_WINDOW(top);
  destroy_handler_ = g_signal_connect(window_, "destroy",
                                      G_CALLBACK(OnWindowDestroy), this);
  css_ = gtk_css_provider_new();
  gtk_css_provider_load_from_data(css_, kVideoCss, -1, nullptr);
  css_screen_ = gtk_widget_get_screen(top);
  gtk_style_context_add_provider_for_screen(
      css_screen_, GTK_STYLE_PROVIDER(css_), kVideoCssPriority);
  StopWatching();
  return true;
}

// Waits for the view to land in a toplevel and for that toplevel to realize.
void MpvSurfacePlugin::WatchForWindow() {
  if (!hierarchy_handler_)
    hierarchy_handler_ = g_signal_connect(
        view_, "hierarchy-changed", G_CALLBACK(OnViewHierarchyChanged), this);
  if (!view_realize_handler_)
    view_realize_handler_ =
        g_signal_connect(view_, "realize", G_CALLBACK(OnRealize), this);
  GtkWidget* top = gtk_widget_get_toplevel(view_);
  if (!GTK_IS_WINDOW(top) || top == watched_toplevel_) return;
  if (watched_toplevel_) {
    g_signal_handler_disconnect(watched_toplevel_, toplevel_realize_handler_);
    g_signal_handler_disconnect(watched_toplevel_, toplevel_destroy_handler_);
    g_object_remove_weak_pointer(G_OBJECT(watched_toplevel_),
                                 reinterpret_cast<gpointer*>(&watched_toplevel_));
  }
  watched_toplevel_ = top;
  g_object_add_weak_pointer(G_OBJECT(watched_toplevel_),
                            reinterpret_cast<gpointer*>(&watched_toplevel_));
  toplevel_realize_handler_ =
      g_signal_connect(watched_toplevel_, "realize", G_CALLBACK(OnRealize), this);
  toplevel_destroy_handler_ = g_signal_connect(
      watched_toplevel_, "destroy", G_CALLBACK(OnWatchedToplevelDestroy), this);
}

void MpvSurfacePlugin::StopWatching() {
  if (hierarchy_handler_ && g_signal_handler_is_connected(view_, hierarchy_handler_))
    g_signal_handler_disconnect(view_, hierarchy_handler_);
  hierarchy_handler_ = 0;
  if (view_realize_handler_ &&
      g_signal_handler_is_connected(view_, view_realize_handler_))
    g_signal_handler_disconnect(view_, view_realize_handler_);
  view_realize_handler_ = 0;
  if (watched_toplevel_) {
    g_signal_handler_disconnect(watched_toplevel_, toplevel_realize_handler_);
    g_signal_handler_disconnect(watched_toplevel_, toplevel_destroy_handler_);
    g_object_remove_weak_pointer(G_OBJECT(watched_toplevel_),
                                 reinterpret_cast<gpointer*>(&watched_toplevel_));
    watched_toplevel_ = nullptr;
  }
  toplevel_realize_handler_ = 0;
  toplevel_destroy_handler_ = 0;
}

// The toplevel being waited on died before it realized: the queued calls
// get the answers a destroyed window gives. A later toplevel (the view
// re-parented) is watched afresh on the next call or hierarchy change.
void MpvSurfacePlugin::OnWatchedToplevelDestroy(GtkWidget*, gpointer data) {
  auto* self = static_cast<MpvSurfacePlugin*>(data);
  g_signal_handler_disconnect(self->watched_toplevel_,
                              self->toplevel_realize_handler_);
  g_signal_handler_disconnect(self->watched_toplevel_,
                              self->toplevel_destroy_handler_);
  g_object_remove_weak_pointer(
      G_OBJECT(self->watched_toplevel_),
      reinterpret_cast<gpointer*>(&self->watched_toplevel_));
  self->watched_toplevel_ = nullptr;
  self->toplevel_realize_handler_ = 0;
  self->toplevel_destroy_handler_ = 0;
  if (self->flush_source_) {
    g_source_remove(self->flush_source_);
    self->flush_source_ = 0;
  }
  std::vector<FlMethodCall*> calls;
  calls.swap(self->pending_);
  for (FlMethodCall* call : calls) {
    self->AnswerWindowGone(call);
    g_object_unref(call);
  }
}

// The answer a call gets once its window is gone: `window-gone` for attach
// (which says nothing about this machine's surface), `no-window` otherwise.
void MpvSurfacePlugin::AnswerWindowGone(FlMethodCall* call) {
  const char* method = fl_method_call_get_name(call);
  RespondError(call,
               std::strcmp(method, "attach") == 0 ? "window-gone" : "no-window",
               std::string(method) + ": the window is gone");
}

void MpvSurfacePlugin::OnViewHierarchyChanged(GtkWidget*, GtkWidget*,
                                              gpointer data) {
  auto* self = static_cast<MpvSurfacePlugin*>(data);
  if (self->window_) return;
  if (self->ResolveWindow())
    self->FlushPending();
  else
    self->WatchForWindow();
}

void MpvSurfacePlugin::OnRealize(GtkWidget*, gpointer data) {
  auto* self = static_cast<MpvSurfacePlugin*>(data);
  if (!self->window_ && self->ResolveWindow()) self->FlushPending();
}

// From the idle source: the waiting calls run outside the realize emission,
// once GTK is done setting the toplevel up.
void MpvSurfacePlugin::FlushPending() {
  if (pending_.empty() || flush_source_) return;
  flush_source_ = g_idle_add(OnFlushPending, this);
}

gboolean MpvSurfacePlugin::OnFlushPending(gpointer data) {
  auto* self = static_cast<MpvSurfacePlugin*>(data);
  self->flush_source_ = 0;
  std::vector<FlMethodCall*> calls;
  calls.swap(self->pending_);
  for (FlMethodCall* call : calls) {
    self->HandleMethodCall(call);
    g_object_unref(call);
  }
  return G_SOURCE_REMOVE;
}

// ---- channel plumbing ---------------------------------------------------

void MpvSurfacePlugin::OnMethodCall(FlMethodChannel*, FlMethodCall* call,
                                    gpointer data) {
  static_cast<MpvSurfacePlugin*>(data)->HandleMethodCall(call);
}

FlMethodErrorResponse* MpvSurfacePlugin::OnListen(FlEventChannel*, FlValue*,
                                                  gpointer data) {
  auto* self = static_cast<MpvSurfacePlugin*>(data);
  self->listening_ = true;
  self->SendDisplay();
  return nullptr;
}

FlMethodErrorResponse* MpvSurfacePlugin::OnCancel(FlEventChannel*, FlValue*,
                                                  gpointer data) {
  static_cast<MpvSurfacePlugin*>(data)->listening_ = false;
  return nullptr;
}

void MpvSurfacePlugin::OnWindowDestroy(GtkWidget*, gpointer data) {
  auto* self = static_cast<MpvSurfacePlugin*>(data);
  // Hot restart, an error path or quitting without a detach: the surfaces
  // are children of a wl_surface about to go.
  self->TeardownAll();
  self->window_gone_ = true;
}

void MpvSurfacePlugin::OnViewSizeAllocate(GtkWidget*, GdkRectangle*,
                                          gpointer data) {
  auto* self = static_cast<MpvSurfacePlugin*>(data);
  if (!self->window_gone_) self->PlaceAll();
}

void MpvSurfacePlugin::HandleMethodCall(FlMethodCall* call) {
  const gchar* method = fl_method_call_get_name(call);
  FlValue* args = fl_method_call_get_args(call);
  const bool needs_window = std::strcmp(method, "eligibility") == 0 ||
                            std::strcmp(method, "attach") == 0;
  // Before the toplevel is realized (an app that registers plugins early, or
  // a call before the first frame), eligibility and attach wait for it, and
  // every later call waits behind them, so a detach queued after a queued
  // attach still tears it down (call_queue.h).
  const bool resolved = needs_window && !window_gone_ && ResolveWindow();
  if (ShouldQueue(needs_window, resolved, window_gone_, pending_.empty())) {
    pending_.push_back(FL_METHOD_CALL(g_object_ref(call)));
    if (window_)
      FlushPending();
    else
      WatchForWindow();
    return;
  }
  if (std::strcmp(method, "eligibility") == 0) {
    HandleEligibility(call);
    return;
  }
  int64_t handle = 0;
  const bool known =
      std::strcmp(method, "attach") == 0 ||
      std::strcmp(method, "setRect") == 0 ||
      std::strcmp(method, "setOption") == 0 ||
      std::strcmp(method, "awaitVideoOutput") == 0 ||
      std::strcmp(method, "appliedTarget") == 0 ||
      std::strcmp(method, "detach") == 0;
  if (!known) {
    g_autoptr(FlMethodResponse) r =
        FL_METHOD_RESPONSE(fl_method_not_implemented_response_new());
    Respond(call, r);
    return;
  }
  if (!HandleArg(args, &handle)) {
    RespondError(call, "bad-args", std::string(method) + ": missing handle");
    return;
  }
  if (window_gone_) {
    // Not attach-failed: the window going says nothing about this machine's
    // surface, so Dart falls back to the texture without recording it.
    RespondError(call, std::strcmp(method, "attach") == 0 ? "window-gone"
                                                          : "no-window",
                 std::string(method) + ": the window is gone");
    return;
  }
  if (std::strcmp(method, "attach") == 0) {
    HandleAttach(call, handle, args);
  } else if (std::strcmp(method, "setRect") == 0) {
    HandleSetRect(call, handle, args);
  } else if (std::strcmp(method, "setOption") == 0) {
    HandleSetOption(call, handle, args);
  } else if (std::strcmp(method, "awaitVideoOutput") == 0) {
    StartPoll(call, handle, nullptr, kStartTimeoutUs);
  } else if (std::strcmp(method, "appliedTarget") == 0) {
    HandleAppliedTarget(call, handle);
  } else {  // detach
    std::unique_ptr<Attachment> a = Take(handle);
    // Nothing attached (never, or already lost): leave mpv alone. After a
    // surfaceLost or attach-failed the player has fallen back to the
    // texture, and a vid=no here would blank it.
    if (!a) {
      RespondValue(call, nullptr);
      return;
    }
    // As on macOS, vid=no first; the render thread keeps serving mpv while
    // the output winds down, then the teardown frees the render context.
    SetMpv(a->mpv, "vid", "no");
    StartPoll(call, handle, std::move(a), kDetachWaitUs);
  }
}

// ---- eligibility --------------------------------------------------------

void MpvSurfacePlugin::EnsureDisplay() {
  if (display_tried_) return;
  display_tried_ = true;
  display_ = WaylandDisplay::FromGdk(gtk_widget_get_display(view_));
}

const MpvSurfacePlugin::Eligibility& MpvSurfacePlugin::GetEligibility() {
  if (eligibility_) return *eligibility_;
  EnsureDisplay();
  Eligibility e;
  e.gpu_next = ProbeGpuNextRenderer(display_ ? display_->display() : nullptr);
  if (!display_) {
    e.reason = "notWayland";
  } else {
    WaylandDisplay::Probe p = display_->probe();
    if (!p.color_manager || !p.parametric || !p.pq || !p.bt2020 ||
        !display_->compositor() || !display_->subcompositor())
      e.reason = "noColorManagement";
    else if (!p.egl_10bit)
      e.reason = "no10BitEgl";
    else
      e.surface = true;
  }
  g_message("[media_kit_hdr] eligibility surface=%d gpuNextRenderer=%d reason=%s",
            e.surface, e.gpu_next, e.reason ? e.reason : "none");
  eligibility_ = e;
  return *eligibility_;
}

// `{eligible, reason?}`: the surface's own reason first, then
// `rendererUnavailable` for a libmpv without the gpu-next render API.
void MpvSurfacePlugin::HandleEligibility(FlMethodCall* call) {
  const Eligibility& e = GetEligibility();
  const char* reason = e.reason;
  if (!reason && !e.gpu_next) reason = "rendererUnavailable";
  g_autoptr(FlValue) map = fl_value_new_map();
  fl_value_set_string_take(map, "eligible",
                           fl_value_new_bool(e.surface && e.gpu_next));
  if (reason)
    fl_value_set_string_take(map, "reason", fl_value_new_string(reason));
  RespondValue(call, map);
}

// ---- attach -------------------------------------------------------------

bool MpvSurfacePlugin::ComputeGeometry(const Rect& rect, double dpr,
                                       MpvWaylandSurface::Geometry* out) {
  GdkWindow* window = gtk_widget_get_window(GTK_WIDGET(window_));
  if (!window || !(dpr > 0)) return false;
  const int scale = std::max(1, gdk_window_get_scale_factor(window));
  // FlView's origin inside the toplevel surface: the CSD shadow margin while
  // floating, (0, 0) maximized or fullscreen. Re-read every time.
  gint ox = 0, oy = 0;
  if (!gtk_widget_translate_coordinates(view_, GTK_WIDGET(window_), 0, 0, &ox,
                                        &oy))
    return false;
  // Flutter logical pixels to device pixels, then to the surface's logical
  // pixels. Each edge is rounded on its own so neighbouring boxes neither
  // gap nor overlap.
  const double k = dpr / scale;
  const long left = std::lround(rect.x * k);
  const long top = std::lround(rect.y * k);
  const long right = std::lround((rect.x + rect.w) * k);
  const long bottom = std::lround((rect.y + rect.h) * k);
  out->x = ox + static_cast<int>(left);
  out->y = oy + static_cast<int>(top);
  out->width = std::max(1, static_cast<int>(right - left));
  out->height = std::max(1, static_cast<int>(bottom - top));
  out->scale = scale;
  return true;
}

void MpvSurfacePlugin::HandleAttach(FlMethodCall* call, int64_t handle,
                                    FlValue* args) {
  Options options;
  Rect rect{};
  double dpr = 0;
  if (!OptionsArg(args, &options) || !RectArg(args, &rect) ||
      !ToDouble(Arg(args, "devicePixelRatio"), &dpr)) {
    RespondError(call, "bad-args", "attach: options, rect, devicePixelRatio");
    return;
  }
  auto failed = [&](const std::string& step) {
    g_warning("[media_kit_hdr] attach failed: %s", step.c_str());
    RespondError(call, "attach-failed", "attach: " + step);
  };
#ifndef NDEBUG
  if (const char* force = getenv(kForceAttachFailEnv);
      force && *force && std::strcmp(force, "0") != 0) {
    failed(std::string("forced by ") + kForceAttachFailEnv);
    return;
  }
#endif
  if (Find(handle)) {
    failed("already attached");
    return;
  }
  const Eligibility& e = GetEligibility();
  if (!e.surface) {
    failed(std::string("not eligible: ") + e.reason);
    return;
  }
  if (!e.gpu_next) {
    failed("libmpv has no gpu-next render API");
    return;
  }
  MpvWaylandSurface::Geometry geometry;
  if (!ComputeGeometry(rect, dpr, &geometry)) {
    failed("window geometry");
    return;
  }
  GdkWindow* gdk_window = gtk_widget_get_window(GTK_WIDGET(window_));
  wl_surface* parent = gdk_wayland_window_get_wl_surface(gdk_window);
  if (!parent) {
    failed("toplevel wl_surface");
    return;
  }

  auto a = std::make_unique<Attachment>();
  a->id = next_id_++;
  a->handle = handle;
  a->mpv = ToMpv(handle);
  a->rect = rect;
  a->dpr = dpr;
  a->geometry = geometry;
  // libmpv's Wayland clipboard opens a second connection to the compositor
  // and binds wl_seat on it. The player never uses mpv's clipboard.
  SetMpv(a->mpv, "clipboard-backends", "");
  for (const auto& [name, value] : options) {
    if (name == kHintOption)
      a->hint = value == "yes";
    else
      SetMpv(a->mpv, name.c_str(), value.c_str());
  }

  MpvWaylandSurface::Config config;
  config.display = display_.get();
  config.mpv = a->mpv;
  config.parent = parent;
  config.geometry = geometry;
  const uint64_t id = a->id;
  config.on_lost = [this, handle, id] { OnSurfaceLost(handle, id); };
  std::string step;
  a->surface = MpvWaylandSurface::Create(config, &step);
  if (!a->surface) {
    gtk_widget_queue_draw(GTK_WIDGET(window_));
    failed(step);
    return;
  }

  if (live_surfaces_++ == 0) SetVideoShowing(true);
  Attachment* raw = a.get();
  attachments_[handle] = std::move(a);
  Retrack();
  ApplyColor(raw);
  // The subsurface position and the transparent style land with GTK's next
  // commit of the toplevel.
  gtk_widget_queue_draw(GTK_WIDGET(window_));

  if (!SetMpv(raw->mpv, "vid", "auto")) {
    Destroy(Take(handle));
    failed("vid=auto");
    return;
  }
  RespondValue(call, nullptr);
}

// ---- setRect / setOption / appliedTarget --------------------------------

void MpvSurfacePlugin::HandleSetRect(FlMethodCall* call, int64_t handle,
                                     FlValue* args) {
  Rect rect{};
  double dpr = 0;
  if (!RectArg(args, &rect) ||
      !ToDouble(Arg(args, "devicePixelRatio"), &dpr)) {
    RespondError(call, "bad-args", "setRect: rect, devicePixelRatio");
    return;
  }
  if (Attachment* a = Find(handle)) Place(a, rect, dpr);
  RespondValue(call, nullptr);
}

void MpvSurfacePlugin::Place(Attachment* a, const Rect& rect, double dpr) {
  a->rect = rect;
  a->dpr = dpr;
  MpvWaylandSurface::Geometry g;
  if (!ComputeGeometry(rect, dpr, &g)) return;
  const MpvWaylandSurface::Geometry& old = a->geometry;
  // Unchanged: no forced redraw, and no queue_draw that would allocate
  // again and land back here.
  if (g.x == old.x && g.y == old.y && g.width == old.width &&
      g.height == old.height && g.scale == old.scale)
    return;
  a->geometry = g;
  a->surface->SetGeometry(g);
  // The position is the parent's state: make GTK commit it.
  gtk_widget_queue_draw(GTK_WIDGET(window_));
}

// The FlView moved inside the toplevel (the CSD margin appears or goes on
// maximize, unmaximize, fullscreen) or the scale changed, with no setRect
// from Dart: re-place every subsurface from its last rect.
void MpvSurfacePlugin::PlaceAll() {
  for (auto& entry : attachments_) {
    Attachment* a = entry.second.get();
    Place(a, a->rect, a->dpr);
  }
}

void MpvSurfacePlugin::HandleSetOption(FlMethodCall* call, int64_t handle,
                                       FlValue* args) {
  const char* name = ToString(Arg(args, "name"));
  const char* value = ToString(Arg(args, "value"));
  if (!name || !value) {
    RespondError(call, "bad-args", "setOption: name and value");
    return;
  }
  // No live attachment (never attached, detached or lost): succeed without
  // touching mpv, which may be drawing the texture fallback by now.
  Attachment* a = Find(handle);
  if (a && std::strcmp(name, kHintOption) == 0) {
    // mpv's own hint does nothing through the render API: the plugin turns
    // it into a colour target and a surface tag.
    a->hint = std::strcmp(value, "yes") == 0;
    ApplyColor(a);
  } else if (a) {
    SetMpv(a->mpv, name, value);
  }
  RespondValue(call, nullptr);
}

void MpvSurfacePlugin::HandleAppliedTarget(FlMethodCall* call,
                                           int64_t handle) {
  Attachment* a = Find(handle);
  ColorTarget t = a && a->has_applied ? a->applied : ResetTarget();
  // The mpv options as set, in mpv's spelling ("bt.2020", "pq", a whole
  // number of nits), the way the Color row names the source side; "auto"
  // while mpv picks the target itself.
  g_autoptr(FlValue) map = fl_value_new_map();
  fl_value_set_string_take(
      map, "primaries",
      fl_value_new_string(OptionValue(t, "target-prim").c_str()));
  fl_value_set_string_take(
      map, "transfer",
      fl_value_new_string(OptionValue(t, "target-trc").c_str()));
  const std::string peak = OptionValue(t, "target-peak");
  fl_value_set_string_take(map, "peak",
                           peak == "auto"
                               ? fl_value_new_null()
                               : fl_value_new_float(
                                     g_ascii_strtod(peak.c_str(), nullptr)));
  fl_value_set_string_take(map, "tagged", fl_value_new_bool(t.tag.tagged));
  RespondValue(call, map);
}

// ---- awaitVideoOutput and detach ----------------------------------------

void MpvSurfacePlugin::StartPoll(FlMethodCall* call, int64_t handle,
                                 std::unique_ptr<Attachment> detaching,
                                 gint64 timeout_us) {
  auto* poll = new Poll();
  poll->plugin = this;
  poll->call = FL_METHOD_CALL(g_object_ref(call));
  poll->handle = handle;
  poll->deadline = g_get_monotonic_time() + timeout_us;
  poll->detaching = std::move(detaching);
  polls_.push_back(poll);
  // Check at once: an output that is already up (or gone) replies now.
  if (!OnPollTick(poll)) return;
  poll->source = g_timeout_add(kPollIntervalMs, OnPollTick, poll);
}

gboolean MpvSurfacePlugin::OnPollTick(gpointer data) {
  auto* poll = static_cast<Poll*>(data);
  MpvSurfacePlugin* self = poll->plugin;
  const bool expired = g_get_monotonic_time() >= poll->deadline;
  bool done;
  if (poll->detaching) {
    done = expired || GetMpv(poll->detaching->mpv, "current-vo").empty();
    if (done && expired)
      g_warning("[media_kit_hdr] detach: the output did not go within 2 s");
  } else {
    done = self->TickAwait(poll, expired);
  }
  if (!done) return G_SOURCE_CONTINUE;
  poll->source = 0;  // removed by returning G_SOURCE_REMOVE
  self->FinishPoll(poll);
  return G_SOURCE_REMOVE;
}

// macOS's start check, with a presented frame as well as current-vo.
bool MpvSurfacePlugin::TickAwait(Poll* poll, bool expired) {
  g_autoptr(FlValue) reply = fl_value_new_map();
  bool started = false, failed = false;
  Attachment* a = Find(poll->handle);
  if (!a) {
    // No live attachment (never attached, detached or lost meanwhile): a
    // failure, answered without touching mpv, which may be drawing the
    // texture fallback by now.
    fl_value_set_string_take(reply, "started", fl_value_new_bool(false));
    fl_value_set_string_take(reply, "failed", fl_value_new_bool(true));
    RespondValue(poll->call, reply);
    return true;
  }
  mpv_handle* mpv = a->mpv;
  TrackState tracks = ReadTracks(mpv);
  if (tracks.readable && tracks.any && !tracks.video) {
    started = true;  // nothing to show
  } else if (tracks.readable && tracks.any) {
    if (!GetMpv(mpv, "current-vo").empty() &&
        a->surface->frames_presented() > 0)
      started = true;
    else if (GetMpv(mpv, "vid") == "no" || !tracks.video_selected)
      failed = true;
  }
  if (!started && !failed && !expired) return false;
  if (failed)
    g_warning("[media_kit_hdr] mpv deselected the video track: the output failed");
  else if (!started)
    g_warning("[media_kit_hdr] video output did not start within 2 s");
  fl_value_set_string_take(reply, "started", fl_value_new_bool(started));
  fl_value_set_string_take(reply, "failed", fl_value_new_bool(failed));
  RespondValue(poll->call, reply);
  return true;
}

void MpvSurfacePlugin::FinishPoll(Poll* poll) {
  if (poll->source) g_source_remove(poll->source);
  polls_.erase(std::remove(polls_.begin(), polls_.end(), poll), polls_.end());
  if (poll->detaching) {
    Destroy(std::move(poll->detaching));
    RespondValue(poll->call, nullptr);
  }
  g_object_unref(poll->call);
  delete poll;
}

// ---- attachments --------------------------------------------------------

MpvSurfacePlugin::Attachment* MpvSurfacePlugin::Find(int64_t handle) {
  auto it = attachments_.find(handle);
  return it == attachments_.end() ? nullptr : it->second.get();
}

std::unique_ptr<MpvSurfacePlugin::Attachment> MpvSurfacePlugin::Take(
    int64_t handle) {
  auto it = attachments_.find(handle);
  if (it == attachments_.end()) return nullptr;
  std::unique_ptr<Attachment> a = std::move(it->second);
  attachments_.erase(it);
  if (a->id == tracked_id_ && display_) {
    // Before its surface goes: WaylandDisplay holds the listener on it.
    display_->StopTracking();
    tracked_id_ = 0;
  }
  Retrack();
  return a;
}

void MpvSurfacePlugin::Destroy(std::unique_ptr<Attachment> a) {
  if (!a) return;
  a->surface.reset();  // the teardown, in the Global Constraints order
  a.reset();
  if (--live_surfaces_ == 0 && !window_gone_) SetVideoShowing(false);
  // The parent commit: GTK's next frame drops the subsurface and, with the
  // class gone, paints the black frame again.
  if (!window_gone_) gtk_widget_queue_draw(GTK_WIDGET(window_));
}

// The toplevel and the FlView both go transparent while a surface is alive,
// or the video below them would not show: the toplevel through the style
// class, the view through its background colour, which Flutter's template
// paints opaque black. The view goes transparent on the first attach and is
// never restored: FlView has no getter for the colour, and an app may keep
// the view transparent for its own reasons. With the class removed, the
// window's background covers the unpainted areas.
void MpvSurfacePlugin::SetVideoShowing(bool showing) {
  GtkStyleContext* style = gtk_widget_get_style_context(GTK_WIDGET(window_));
  if (showing)
    gtk_style_context_add_class(style, kVideoStyleClass);
  else
    gtk_style_context_remove_class(style, kVideoStyleClass);
  if (!showing || view_gone_) return;
  const GdkRGBA background = {0, 0, 0, 0.0};
  fl_view_set_background_color(FL_VIEW(view_), &background);
  g_debug("[media_kit_hdr] video showing: view background alpha %.0f",
          background.alpha);
}

// WaylandDisplay follows one surface; the newest attachment's stands for the
// window. With none left, the output is forgotten, so the next attach starts
// untagged until its own surface enters an output.
void MpvSurfacePlugin::Retrack() {
  if (tracked_id_ != 0 || !display_) return;
  Attachment* newest = nullptr;
  for (auto& [handle, a] : attachments_)
    if (!newest || a->id > newest->id) newest = a.get();
  if (!newest) {
    output_.reset();
    output_name_.clear();
    return;
  }
  tracked_id_ = newest->id;
  display_->TrackOutputs(newest->surface->surface(),
                         [this](const OutputDescription& d) {
                           OnOutputChanged(d);
                         });
}

// Spec section 3's order: mpv's target options first, then the surface tag,
// whether the tag is going on or coming off.
void MpvSurfacePlugin::ApplyColor(Attachment* a) {
  ColorTarget t = output_ ? ColorTargetFor(a->hint, *output_) : ResetTarget();
  if (a->has_applied && SameTarget(t, a->applied)) return;
  for (const auto& [name, value] : t.mpv_options)
    SetMpv(a->mpv, name.c_str(), value.c_str());
  a->surface->SetTag(t.tag);
  a->applied = t;
  a->has_applied = true;
  g_message("[media_kit_hdr] target prim=%s trc=%s peak=%s tagged=%d",
            OptionValue(t, "target-prim").c_str(),
            OptionValue(t, "target-trc").c_str(),
            OptionValue(t, "target-peak").c_str(), t.tag.tagged);
}

// From WaylandDisplay's dispatch: never destroys the display here.
void MpvSurfacePlugin::OnOutputChanged(const OutputDescription& d) {
  output_ = d;
  output_name_ = display_->current_output_name();
  for (auto& [handle, a] : attachments_) ApplyColor(a.get());
  SendDisplay();
}

void MpvSurfacePlugin::OnSurfaceLost(int64_t handle, uint64_t id) {
  Attachment* a = Find(handle);
  if (!a || a->id != id) return;  // already detaching or replaced
  Destroy(Take(handle));
  g_autoptr(FlValue) event = fl_value_new_map();
  fl_value_set_string_take(event, "event", fl_value_new_string("surfaceLost"));
  fl_value_set_string_take(event, "handle", fl_value_new_int(handle));
  SendEvent(event);
}

void MpvSurfacePlugin::SendDisplay() {
  if (!output_) return;
  const OutputDescription& d = *output_;
  g_autoptr(FlValue) event = fl_value_new_map();
  fl_value_set_string_take(event, "screenName",
                           fl_value_new_string(output_name_.c_str()));
  fl_value_set_string_take(event, "hdr", fl_value_new_bool(IsHdrOutput(d)));
  fl_value_set_string_take(event, "primaries",
                           fl_value_new_string(PrimariesName(d.primaries)));
  fl_value_set_string_take(event, "transfer",
                           fl_value_new_string(TransferName(d.transfer)));
  // The panel's peak when the compositor knows it, else the description's.
  fl_value_set_string_take(
      event, "maxLuminance",
      fl_value_new_float(d.target_max_lum != 0 ? d.target_max_lum
                                               : d.max_lum));
  fl_value_set_string_take(event, "referenceLuminance",
                           fl_value_new_float(d.reference_lum));
  SendEvent(event);
}

void MpvSurfacePlugin::SendEvent(FlValue* event) {
  if (!listening_) return;
  g_autoptr(GError) error = nullptr;
  if (!fl_event_channel_send(display_channel_, event, nullptr, &error))
    g_warning("[media_kit_hdr] display event failed: %s", error->message);
}

void MpvSurfacePlugin::TeardownAll() {
  // Pending checks answer now; pending detaches finish their teardown.
  while (!polls_.empty()) {
    Poll* poll = polls_.back();
    if (!poll->detaching) {
      g_autoptr(FlValue) reply = fl_value_new_map();
      fl_value_set_string_take(reply, "started", fl_value_new_bool(false));
      fl_value_set_string_take(reply, "failed", fl_value_new_bool(false));
      RespondValue(poll->call, reply);
    }
    FinishPoll(poll);
  }
  while (!attachments_.empty())
    Destroy(Take(attachments_.begin()->first));
}

// ---- registration -------------------------------------------------------

MpvSurfacePlugin* MpvSurfacePluginCreate(FlBinaryMessenger* messenger,
                                         FlView* view) {
  return new MpvSurfacePlugin(messenger, view);
}

void MpvSurfacePluginFree(MpvSurfacePlugin* plugin) { delete plugin; }

}  // namespace media_kit_hdr
