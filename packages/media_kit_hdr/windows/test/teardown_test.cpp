#include "teardown.h"

#include <gtest/gtest.h>

#include <memory>
#include <optional>
#include <vector>

namespace {

// Records what teardown did to it; |destroyed| outlives the fake.
struct FakeHost {
  explicit FakeHost(std::shared_ptr<bool> destroyed)
      : destroyed(std::move(destroyed)) {}
  ~FakeHost() { *destroyed = true; }

  void Show(bool visible) { shown = visible; }

  std::shared_ptr<bool> destroyed;
  bool shown = true;
};

TEST(Teardown, DestroyKeepsTimedOutHostAlive) {
  auto destroyed = std::make_shared<bool>(false);
  auto current = std::make_unique<FakeHost>(destroyed);
  FakeHost* host = current.get();
  std::vector<std::unique_ptr<FakeHost>> kept;

  std::vector<FakeHost*> released =
      ReleaseHostsAtShutdown<FakeHost>(false, current, kept);

  EXPECT_FALSE(*destroyed);
  EXPECT_FALSE(host->shown);
  EXPECT_EQ(current, nullptr);
  EXPECT_TRUE(kept.empty());
  ASSERT_EQ(released, std::vector<FakeHost*>{host});
  delete host;
}

TEST(Teardown, AWorkerThatNeverFinishedAlsoKeepsTheHost) {
  auto destroyed = std::make_shared<bool>(false);
  auto current = std::make_unique<FakeHost>(destroyed);
  std::vector<std::unique_ptr<FakeHost>> kept;

  std::vector<FakeHost*> released =
      ReleaseHostsAtShutdown<FakeHost>(std::nullopt, current, kept);

  EXPECT_FALSE(*destroyed);
  ASSERT_EQ(released.size(), 1u);
  delete released[0];
}

TEST(Teardown, AClearedOutputDestroysTheHost) {
  auto destroyed = std::make_shared<bool>(false);
  auto current = std::make_unique<FakeHost>(destroyed);
  std::vector<std::unique_ptr<FakeHost>> kept;

  std::vector<FakeHost*> released =
      ReleaseHostsAtShutdown<FakeHost>(true, current, kept);

  EXPECT_TRUE(*destroyed);
  EXPECT_TRUE(released.empty());
}

TEST(Teardown, HostsKeptByEarlierDetachesAreHiddenAndReleased) {
  auto destroyed = std::make_shared<bool>(false);
  std::unique_ptr<FakeHost> current;
  std::vector<std::unique_ptr<FakeHost>> kept;
  kept.push_back(std::make_unique<FakeHost>(destroyed));
  FakeHost* host = kept.back().get();

  std::vector<FakeHost*> released =
      ReleaseHostsAtShutdown<FakeHost>(true, current, kept);

  EXPECT_FALSE(*destroyed);
  EXPECT_FALSE(host->shown);
  EXPECT_TRUE(kept.empty());
  ASSERT_EQ(released, std::vector<FakeHost*>{host});
  delete host;
}

}  // namespace
