import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit_hdr_example/main.dart';

void main() {
  testWidgets('shows the source field before anything is opened', (
    tester,
  ) async {
    await tester.pumpWidget(const ExampleApp());
    expect(find.text('Open'), findsOneWidget);
    expect(find.text('Pick a file or URL.'), findsOneWidget);
  });
}
