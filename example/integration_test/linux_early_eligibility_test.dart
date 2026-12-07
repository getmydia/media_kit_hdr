// Linux: the plugin answers `eligibility` even when Dart asks before the
// first frame, while the toplevel may not be realized yet (the plugin waits
// for its `realize`). Run on a Wayland desktop:
//   flutter test integration_test/linux_early_eligibility_test.dart -d linux
import 'dart:io' show Platform;

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:media_kit_hdr/media_kit_hdr.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  // Before any runApp or pumpWidget: no frame has been drawn yet.
  final early = hdrSurfaceEligibility();

  testWidgets('eligibility called before the first frame answers', (
    tester,
  ) async {
    final eligibility = await early.timeout(const Duration(seconds: 5));
    // The plugin answered: a missing or failing plugin reads as
    // unsupportedPlatform.
    expect(
      eligibility.reason,
      isNot(HdrIneligibleReason.unsupportedPlatform),
      reason: '$eligibility',
    );
    if (eligibility.eligible) expect(eligibility.reason, isNull);
  }, skip: !Platform.isLinux);
}
