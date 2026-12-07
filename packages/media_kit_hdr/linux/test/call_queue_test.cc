// Plain-assert unit test for call_queue.h. Built and run by ctest from
// linux/CMakeLists.txt with -DBUILD_TESTING=ON.
#undef NDEBUG
#include <cassert>
#include <cstdio>
#include <string>
#include <vector>

#include "call_queue.h"

using namespace media_kit_hdr;

namespace {

// The plugin's dispatch, reduced to its order: a call either runs (appended
// to `ran`) or waits; the realize flushes the waiting calls in order.
struct Model {
  bool window_ready = false;
  bool window_gone = false;
  std::vector<std::string> queue;
  std::vector<std::string> ran;

  void Call(const std::string& method) {
    const bool needs_window = method == "eligibility" || method == "attach";
    if (ShouldQueue(needs_window, window_ready, window_gone, queue.empty()))
      queue.push_back(method);
    else
      ran.push_back(method);
  }

  void Realize() {
    window_ready = true;
    std::vector<std::string> calls;
    calls.swap(queue);
    for (const auto& c : calls) Call(c);
  }
};

void TestRunsAtOnceWhenReady() {
  assert(!ShouldQueue(true, true, false, true));
  assert(!ShouldQueue(false, true, false, true));
  assert(!ShouldQueue(false, false, false, true));
}

void TestWindowCallsWaitForTheToplevel() {
  assert(ShouldQueue(true, false, false, true));
}

void TestGoneWindowAnswersAtOnce() {
  assert(!ShouldQueue(true, false, true, true));
}

void TestEverythingWaitsBehindAQueuedCall() {
  for (bool needs : {false, true})
    for (bool ready : {false, true}) assert(ShouldQueue(needs, ready, false, false));
}

void TestDetachAfterQueuedAttachKeepsOrder() {
  Model m;
  m.Call("attach");
  m.Call("setRect");
  m.Call("awaitVideoOutput");
  m.Call("detach");
  assert(m.ran.empty());
  m.Realize();
  const std::vector<std::string> want = {"attach", "setRect",
                                         "awaitVideoOutput", "detach"};
  assert(m.ran == want);
  assert(m.queue.empty());
}

void TestNoQueueNoWait() {
  Model m;
  m.Call("setOption");
  m.Call("detach");
  const std::vector<std::string> want = {"setOption", "detach"};
  assert(m.ran == want);
}

}  // namespace

int main() {
  TestRunsAtOnceWhenReady();
  TestWindowCallsWaitForTheToplevel();
  TestGoneWindowAnswersAtOnce();
  TestEverythingWaitsBehindAQueuedCall();
  TestDetachAfterQueuedAttachKeepsOrder();
  TestNoQueueNoWait();
  std::puts("call_queue_test: all passed");
  return 0;
}
