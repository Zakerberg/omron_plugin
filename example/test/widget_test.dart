import 'package:flutter_test/flutter_test.dart';
import 'package:omron_plugin_example/main.dart';

void main() {
  testWidgets('shows the OMRON device test controls', (tester) async {
    await tester.pumpWidget(const OmronExampleApp());

    expect(find.text('欧姆龙设备测试'), findsOneWidget);
    expect(find.textContaining('搜索并绑定设备'), findsOneWidget);
  });
}
