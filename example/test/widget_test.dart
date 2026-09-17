import 'package:flutter_test/flutter_test.dart';
import 'package:omron_plugin_example/main.dart';

void main() {
  testWidgets('shows the runtime credential guidance', (tester) async {
    await tester.pumpWidget(const OmronExampleApp());

    expect(
      find.textContaining('No app key or secret is embedded'),
      findsOneWidget,
    );
    expect(find.text('Refresh SDK status'), findsOneWidget);
  });
}
