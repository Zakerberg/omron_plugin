import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omron_plugin/omron_plugin.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('omron_plugin/methods');
  final plugin = OmronPlugin(methodChannel: channel);

  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'getDeviceTypes') {
            return ['HBF-255T'];
          }
          return null;
        });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  test('requests vendor device models by category', () async {
    final models = await plugin.getDeviceTypes(OmronDeviceCategory.bodyFat);

    expect(models, ['HBF-255T']);
  });
}
