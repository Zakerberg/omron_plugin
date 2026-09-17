import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:omron_plugin/omron_plugin.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('builds a serializable OMRON device request', (tester) async {
    const device = OmronDevice(
      category: OmronDeviceCategory.bloodPressure,
      deviceType: 'HEM-7600T',
      name: 'OMRON',
      identifier: 'AA:BB:CC:DD:EE:FF',
      token: 'device-token',
    );

    expect(device.toMap()['category'], 1);
    expect(device.toMap()['token'], 'device-token');
  });
}
