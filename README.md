# omron_plugin

Flutter bridge for the OMRON BLE Communication SDK on Android and iOS.

## Supported capabilities

| Capability | Blood pressure | Blood glucose | Body fat | Blood oxygen |
| --- | --- | --- | --- | --- |
| Device model list | Yes | Yes | Yes | Yes |
| Scan and binding | Yes | Yes | Yes, including user index | Yes |
| Offline measurement sync | Yes | Yes | Yes | Yes |
| Realtime monitoring | Yes | Yes | Yes | Yes |
| Stop connection | Yes | Yes | Yes | Yes |

The plugin also supports OMRON registration, registration cleanup, SDK status events, registration/monitoring status, and iOS offline-device deletion. `deleteOfflineDevice` throws `UnsupportedError` on Android because that vendor SDK has no corresponding public API.

## Install

```yaml
dependencies:
  omron_plugin:
    path: ../omron_plugin
```

The OMRON Android JAR and iOS Framework are bundled with this plugin. Do not replace them with a different vendor SDK version without rebuilding both platform bridges.

## Configure at runtime

Do not store the app secret in Dart source, Git, logs, or a public release configuration. Supply it only from your app's protected runtime configuration.

```dart
final omron = OmronPlugin();

final registration = await omron.register(
  OmronRegistrationConfig(
    appKey: appKey,
    appSecret: appSecret,
    thirdUserId: currentUserId,
    license: license,
  ),
);

if (!registration.registered) {
  throw StateError('OMRON registration failed: ${registration.status}');
}
```

The native bridge derives `packageName` from Android `applicationId` and iOS `Bundle Identifier`. Both values must exactly match the application registered on the OMRON Open Platform. `thirdUserId` must be a stable, unique identifier for the signed-in app user. `license` is optional only when the OMRON platform configuration permits it.

## Device workflow

Subscribe to events before starting an operation. Every async event carries an `operationId`, event `type`, optional device `category`, and payload.

```dart
final events = omron.events.listen((event) async {
  switch (event.type) {
    case 'deviceDiscovered':
      final device = event.device!;
      await omron.bind(
        device: device,
        bodyProfile: device.category == OmronDeviceCategory.bodyFat
            ? OmronBodyProfile(
                birthday: DateTime(1990, 1, 1),
                heightCentimeters: 170,
                isMale: true,
              )
            : null,
      );
    case 'bodyFatUserIndexRequested':
      await omron.completeBodyFatBinding(1);
    case 'measurementData':
      final records = event.payload['data'];
      // Persist records in the app.
  }
});

await omron.startBindingScan(
  category: OmronDeviceCategory.bloodPressure,
);
```

For general discovery, call `startDeviceScan`. On iOS, blood-glucose binding must use a device returned by the current general scan because the OMRON SDK requires the live `CBPeripheral` instance.

Use saved `OmronDevice` values for synchronization and monitoring:

```dart
await omron.syncDevices(
  devices: [savedDevice],
  bodyProfile: savedDevice.category == OmronDeviceCategory.bodyFat
      ? bodyProfile
      : null,
);

await omron.startMonitoring(
  devices: [savedDevice],
  bodyProfile: savedDevice.category == OmronDeviceCategory.bodyFat
      ? bodyProfile
      : null,
);
```

Synchronization is processed sequentially because the OMRON SDK owns a global Bluetooth scan. Start only one scan, bind, or synchronization operation at a time. Monitoring accepts devices from exactly one device category. Use `stopScan`, `stopConnection`, and `stopMonitoring` to cancel the applicable operation.

## Event types and data

- `deviceDiscovered`, `syncDeviceFound`, `deviceBound`
- `bindingProgress`, `bodyFatUserIndexRequested`
- `measurementData`
- `sdkStatus`, `operationStarted`, `operationCompleted`, `error`, `registrationFailed`

Measurement payloads are maps containing the vendor data fields. Blood-pressure records include systolic/diastolic pressure, pulse, irregular heartbeat, body movement, cuff wrap, AFib flags, user slot, and time. Blood-glucose records include sequence, time, value, unit, and meal. Body-fat records include weight, BMI, fat rate, skeletal muscle, visceral fat, basal metabolism, body age, and user index. Blood-oxygen records include oxygen saturation and pulse.

## Host configuration

### Android

The plugin manifest declares the OMRON networking and Bluetooth permissions. The host app must request runtime permission before scanning:

- Android 12+: `BLUETOOTH_SCAN` and `BLUETOOTH_CONNECT`
- Android 11 and lower: location permission required for BLE scan

The plugin has `minSdk 24` and compiles with Android SDK 36. The bundled vendor SDK itself was distributed with a lower minimum SDK, but this plugin follows the current Flutter Android template baseline.

### iOS

Add these entries to the consuming app's `Info.plist`:

```xml
<key>NSBluetoothAlwaysUsageDescription</key>
<string>Bluetooth is used to connect OMRON health devices.</string>
<key>NSBluetoothPeripheralUsageDescription</key>
<string>Bluetooth is used to connect OMRON health devices.</string>
```

The bundled `OMRONLib.framework` is arm64 device-only. Use a physical iPhone or iPad for OMRON BLE integration; iOS Simulator builds are not supported by this vendor binary. The plugin deployment target is iOS 15.

## Platform differences

- Android offers Bluetooth state and cleanup registration, but no public OMRON API for offline-device deletion, device fingerprint, or sync-state query.
- iOS provides offline-device deletion and `getDeviceFingerprint()`. Its `bluetoothEnabled` status is `null` because the vendor framework exposes no synchronous Bluetooth-state API; `getStatus()` reports plugin-owned monitoring/sync operation state without calling the vendor framework's unsafe synchronous status selectors.
- A body-fat bind may emit `bodyFatUserIndexRequested`. Call `completeBodyFatBinding` with the selected positive user index to continue.
- The plugin does not manage your app's persistent device list or health-data storage. Persist `OmronDevice` and received measurement payloads in the host app.

## Validation

Run:

```bash
flutter analyze
flutter test
flutter build aar
cd example && flutter build ios --no-codesign
```

Hardware validation still requires a platform-registered build, granted Bluetooth permission, a network connection for registration, and each OMRON device type used by the app.
