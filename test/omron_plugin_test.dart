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
          switch (call.method) {
            case 'register':
              return {'registered': true, 'status': 1};
            case 'getDeviceTypes':
              return ['HEM-7600T', 'HEM-7156T'];
            default:
              return null;
          }
        });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  test('registers with runtime-only configuration', () async {
    final registration = await plugin.register(
      const OmronRegistrationConfig(
        appKey: 'app-key',
        appSecret: 'app-secret',
        thirdUserId: 'user-1',
      ),
    );

    expect(registration.registered, isTrue);
    expect(registration.status, 1);
  });

  test('maps discovered device fields', () {
    final device = OmronDevice.fromMap({
      'category': 1,
      'deviceType': 'HEM-7600T',
      'name': 'OMRON',
      'identifier': 'AA:BB:CC:DD:EE:FF',
      'serialNumber': 'serial-1',
      'token': 'token-1',
    });

    expect(device.category, OmronDeviceCategory.bloodPressure);
    expect(device.identifier, 'AA:BB:CC:DD:EE:FF');
    expect(device.toMap()['token'], 'token-1');
  });

  test('formats body profile date for native SDKs', () {
    final profile = OmronBodyProfile(
      birthday: DateTime(1990, 2, 3),
      heightCentimeters: 172.5,
      isMale: false,
    );

    expect(profile.toMap()['birthday'], '1990-02-03');
    expect(profile.toMap()['isMale'], isFalse);
  });
}
