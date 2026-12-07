// Which method calls wait for the toplevel, kept free of GTK so it is unit
// tested (test/call_queue_test.cc).
#ifndef MEDIA_KIT_HDR_CALL_QUEUE_H_
#define MEDIA_KIT_HDR_CALL_QUEUE_H_

namespace media_kit_hdr {

// Whether a call waits in the plugin's queue instead of running now.
// `needs_window`: `eligibility` and `attach`, which need the realized
// toplevel. `window_ready`: the toplevel is resolved. `window_gone`: it was
// destroyed (calls then answer at once). `queue_empty`: nothing waits yet.
//
// Once anything waits, every call waits behind it, whatever its method, so
// calls keep the order Dart sent them in: a `detach` sent after an `attach`
// that is still waiting runs after that attach, and tears it down.
inline bool ShouldQueue(bool needs_window, bool window_ready, bool window_gone,
                        bool queue_empty) {
  if (!queue_empty) return true;
  return needs_window && !window_gone && !window_ready;
}

}  // namespace media_kit_hdr

#endif  // MEDIA_KIT_HDR_CALL_QUEUE_H_
